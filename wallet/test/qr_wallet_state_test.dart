// The new chain's part of the wallet file: an open wallet starts where it stopped, with the same
// notes and Spendable as before it closed (no network needed to show them), follows on from there,
// and can still go over to a heavier branch that leaves the chain below where it stopped. A state
// is loaded only when each note is the one its own fields commit to, with the nullifier these keys
// give it and a path to the tree's root, and when it is of this chain; anything else is refused
// (the wallet then reads the chain again from the start). Against crypto/vectors/qr_wallet_notes.json.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_header_check.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_tree.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';
import 'package:shear_wallet/qr/qr_wire.dart';

Uint8List _b(Object? h) {
  final s = h as String;
  return Uint8List.fromList(List<int>.generate(s.length ~/ 2, (i) => int.parse(s.substring(2 * i, 2 * i + 2), radix: 16)));
}

String _h(Uint8List b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
Uint8List _sha(Uint8List header) => Uint8List.fromList(c.sha256.convert(header).bytes);

class _Node implements QrWalletSource {
  /// The chain's start the node says (PL-11 B); the vector's unless a test gives another.
  BigInt? start;
  _Node(this.blocks, {int? tip}) : tip = tip ?? blocks.length;
  final List<Map<String, dynamic>> blocks;
  final int tip;
  int _end(int from) => from + qrWalletRange - 1 < tip ? from + qrWalletRange - 1 : tip;
  @override
  Future<QrWalletStatus> hello() async => QrWalletStatus(tip, qrWalletRange, start ?? _start);
  @override
  Future<List<Uint8List>> headers(int from) async => [for (var h = from; h <= _end(from); h++) _b(blocks[h - 1]['header'])];
  @override
  Future<List<QrWalletBlock>> scan(int from) async =>
      [for (var h = from; h <= _end(from); h++) QrWalletBlock(h, qrWireDecode(_b(blocks[h - 1]['served'])), null)];
  @override
  void close([String reason = 'done']) {}
}

late BigInt _start;

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  final v = jsonDecode(File('../crypto/vectors/qr_wallet_notes.json').readAsStringSync()) as Map<String, dynamic>;
  final main = (v['blocks'] as List).cast<Map<String, dynamic>>();
  final fork = v['fork'] as int;
  final branch = [...main.take(fork), ...(v['branch'] as List).cast<Map<String, dynamic>>()];
  final wallets = (v['wallets'] as Map).cast<String, Map<String, dynamic>>();
  final g = v['genesis'] as Map<String, dynamic>;
  _start = BigInt.parse(g['timeMs'] as String);
  final genesis = QrChainPoint(id: _b(g['id']), height: g['height'] as int, bits: g['bits'] as int, timeMs: BigInt.parse(g['timeMs'] as String));
  final now = BigInt.parse('9000000000000');
  final alice = QrWalletKeys.fromSeed(_b(wallets['alice']!['seed']));
  final bob = QrWalletKeys.fromSeed(_b(wallets['bob']!['seed']));
  final view = wallets['alice']!['view'] as Map<String, dynamic>;
  final privateAt = wallets['alice']!['privateAt'] as int;

  QrWalletSync fresh(QrWalletKeys keys) =>
      QrWalletSync(ledger: QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0)), genesis: genesis, hash: _sha, nowMs: () => now);
  // Through the wallet file's own form: JSON text.
  QrWalletSync load(Map<String, Object?> state, QrWalletKeys keys) =>
      QrWalletSync.resume(jsonDecode(jsonEncode(state)) as Map<String, dynamic>, keys: keys, genesis: genesis, hash: _sha, nowMs: () => now);
  Future<void> follow(QrWalletSync s, List<Map<String, dynamic>> chain, int tip) async {
    if (s.ledger.height < privateAt && tip >= privateAt) {
      // Alice makes her private code at the block the vector names.
      expect((await s.follow(_Node(chain, tip: privateAt - 1), work: QrWorkPolicy.every())).ok, isTrue);
      s.ledger.codes.make(s.ledger.keys, height: privateAt);
    }
    final r = await s.follow(_Node(chain, tip: tip), work: QrWorkPolicy.every());
    expect(r.ok, isTrue, reason: r.reason);
  }

  List<Map<String, Object?>> notesOf(QrWalletLedger l) => [
        for (final n in l.notes) {'height': n.height, 'position': n.position, 'nf': _h(n.nf), 'value': n.value.toString(), 'slot': n.slot, 'spentAt': n.spentAt},
      ];
  List<Map<String, Object?>> want(Map<String, dynamic> view, [int? upTo]) => [
        for (final n in (view['notes'] as List).cast<Map<String, dynamic>>())
          if (upTo == null || (n['height'] as int) <= upTo)
            {
              'height': n['height'],
              'position': n['position'],
              'nf': n['nf'],
              'value': n['value'],
              'slot': n['slot'],
              'spentAt': upTo != null && n['spentAt'] != null && (n['spentAt'] as int) > upTo ? null : n['spentAt'],
            },
      ];

  test('a wallet saved at any height opens with the same notes and Spendable, then follows on', () async {
    for (final at in [16, 40, 66, 96, 105]) {
      final s = fresh(alice);
      await follow(s, main, at);
      final loaded = load(s.toJson(), alice);
      // Before any network: the figure it closed with.
      expect(loaded.ledger.height, at);
      expect(notesOf(loaded.ledger), want(view, at), reason: '$at');
      expect(loaded.ledger.spendable.toString(), (view['spendable'] as List)[at - 1], reason: '$at');
      expect(loaded.ledger.codes.list(alice).length, at >= privateAt ? 1 : 0);
      await follow(loaded, main, main.length);
      expect(notesOf(loaded.ledger), want(view), reason: '$at');
      expect(loaded.ledger.spendable.toString(), (view['spendable'] as List).last);
      for (final n in loaded.ledger.notes.where((n) => n.spentAt == null)) {
        expect(_h(qrPathRoot(n.cm, n.position, loaded.ledger.tree.path(n.position))), _h(loaded.ledger.tree.root()));
      }
    }
  }, skip: skip);

  test('after a reload it still goes over to a heavier branch that leaves below where it stopped', () async {
    final s = fresh(alice);
    await follow(s, main, 105);
    final loaded = load(s.toJson(), alice);
    final r = await loaded.follow(_Node(branch), work: QrWorkPolicy.every());
    expect(r.ok, isTrue, reason: r.reason);
    expect(r.fork, fork);
    final branchView = wallets['alice']!['branchView'] as Map<String, dynamic>;
    expect(notesOf(loaded.ledger), want(branchView));
    expect(loaded.ledger.spendable.toString(), (branchView['spendable'] as List).last);
  }, skip: skip);

  test('a state that is not this wallet\'s own on this chain is refused', () async {
    final s = fresh(alice);
    await follow(s, main, main.length);
    final good = jsonDecode(jsonEncode(s.toJson())) as Map<String, dynamic>;
    Matcher refused(String reason) => throwsA(isA<QrError>().having((e) => e.reason, 'reason', reason));
    Map<String, dynamic> copy() => jsonDecode(jsonEncode(good)) as Map<String, dynamic>;

    // Another wallet's keys.
    expect(() => load(good, bob), refused('qr_state_note'));
    // Another chain.
    expect(() => QrWalletSync.resume(copy(), keys: alice, genesis: QrChainPoint(id: Uint8List(48), height: 0, bits: genesis.bits, timeMs: genesis.timeMs), hash: _sha, nowMs: () => now),
        refused('qr_state_chain'));
    // Another developer chain: every regtest chain has the same genesis id and differs only in
    // its start time, so the time is the chain too.
    expect(() => QrWalletSync.resume(copy(), keys: alice, genesis: QrChainPoint(id: genesis.id, height: 0, bits: genesis.bits, timeMs: genesis.timeMs + BigInt.one), hash: _sha, nowMs: () => now),
        refused('qr_state_chain'));
    // A note worth one more than it is.
    final more = copy();
    final note = ((more['ledger'] as Map)['notes'] as List).first as Map;
    note['value'] = (BigInt.parse(note['value'] as String) + BigInt.one).toString();
    expect(() => load(more, alice), refused('qr_state_note'));
    // A path that does not lead to the tree's root (a stored sibling of an unspent note changed).
    // A wrong frontier is caught by the next block instead: its note root (scan_note_root).
    final tree = copy();
    final unspent = s.ledger.notes.firstWhere((n) => n.spentAt == null).position;
    final sibs = (((tree['ledger'] as Map)['tree'] as Map)['marks'] as Map)['$unspent'] as List;
    sibs[sibs.indexWhere((x) => x != null)] = _h(Uint8List(48));
    expect(() => load(tree, alice), refused('qr_state_tree'));
    // Not a state at all.
    expect(() => load({'v': 1}, alice), refused('qr_state_shape'));
    expect(() => load({...copy(), 'v': 2}, alice), refused('qr_state_shape'));
    // The good one still loads.
    expect(load(good, alice).ledger.spendable.toString(), (view['spendable'] as List).last);
  }, skip: skip);
}
