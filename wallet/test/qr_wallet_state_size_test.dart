// The wallet file does not grow with the square of the chain (C-1170, C-1172). A wallet keeps a
// state to go back to every few blocks, as deep as a reorg may reach. Each of them used to hold
// its own copy of every mining credit on the chain, of every claim nullifier and of the wallet's
// shares: at block 895 of the public testnet a wallet with nothing in it wrote 181 MB at every
// new block, and a phone never finished the write. A state to go back to now holds the lengths
// of those lists, and the wallet file holds each list once.
// Against crypto/vectors/qr_wallet_notes.json.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_header_check.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';
import 'package:shear_wallet/qr/qr_wire.dart';

Uint8List _b(Object? h) {
  final s = h as String;
  return Uint8List.fromList(List<int>.generate(s.length ~/ 2, (i) => int.parse(s.substring(2 * i, 2 * i + 2), radix: 16)));
}

Uint8List _sha(Uint8List header) => Uint8List.fromList(c.sha256.convert(header).bytes);

late BigInt _start;

class _Node implements QrWalletSource {
  _Node(this.blocks, {int? tip}) : tip = tip ?? blocks.length;
  final List<Map<String, dynamic>> blocks;
  final int tip;
  int _end(int from) => from + qrWalletRange - 1 < tip ? from + qrWalletRange - 1 : tip;
  @override
  Future<QrWalletStatus> hello() async => QrWalletStatus(tip, qrWalletRange, _start);
  @override
  Future<List<Uint8List>> headers(int from) async => [for (var h = from; h <= _end(from); h++) _b(blocks[h - 1]['header'])];
  @override
  Future<List<QrWalletBlock>> scan(int from) async =>
      [for (var h = from; h <= _end(from); h++) QrWalletBlock(h, qrWireDecode(_b(blocks[h - 1]['served'])), null)];
  @override
  void close([String reason = 'done']) {}
}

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
  final privateAt = wallets['alice']!['privateAt'] as int;

  QrWalletSync fresh() => QrWalletSync(ledger: QrWalletLedger(keys: alice, codes: QrPrivateCodes.fresh(birth: 0)), genesis: genesis, hash: _sha, nowMs: () => now);
  Map<String, dynamic> text(Map<String, Object?> state) => jsonDecode(jsonEncode(state)) as Map<String, dynamic>;
  QrWalletSync load(Map<String, dynamic> state) => QrWalletSync.resume(text(state), keys: alice, genesis: genesis, hash: _sha, nowMs: () => now);
  Future<QrWalletSync> at(List<Map<String, dynamic>> chain, int tip, [QrWalletSync? from]) async {
    final s = from ?? fresh();
    if (s.ledger.height < privateAt && tip >= privateAt) {
      expect((await s.follow(_Node(chain, tip: privateAt - 1), work: QrWorkPolicy.every())).ok, isTrue);
      s.ledger.codes.make(s.ledger.keys, height: privateAt);
    }
    final r = await s.follow(_Node(chain, tip: tip), work: QrWorkPolicy.every());
    expect(r.ok, isTrue, reason: r.reason);
    return s;
  }

  // The lists that grow with the chain, or with what a wallet mined.
  const lists = ['credits', 'shares', 'claimNullifiers'];

  test('a state to go back to holds the lengths of the chain-wide lists, not the lists', () async {
    final s = await at(main, main.length);
    final state = text(s.toJson());
    final ledger = state['ledger'] as Map<String, dynamic>;
    // The wallet file's own state has each list, once.
    for (final k in lists) {
      expect(ledger[k], isA<List>(), reason: k);
    }
    final snaps = state['snaps'] as Map<String, dynamic>;
    expect(snaps.length, greaterThan(main.length ~/ qrWalletRange - 1));
    for (final e in snaps.entries) {
      final snap = e.value as Map<String, dynamic>;
      final h = int.parse(e.key);
      for (final k in lists) {
        expect(snap.containsKey(k), isFalse, reason: 'the state at $h holds its own $k');
      }
      final credits = [for (final c in ledger['credits'] as List) if ((c as Map)['height'] as int <= h) c];
      expect(snap['creditCount'], credits.length, reason: 'the state at $h');
      expect(snap['claimNullifierCount'], isA<int>());
    }
  }, skip: skip);

  test('the states to go back to do not grow with the lists the wallet file holds', () async {
    final s = await at(main, main.length);
    final state = text(s.toJson());
    final ledger = state['ledger'] as Map<String, dynamic>;
    // What a state to go back to weighs is its trees and the wallet's own notes: no part of it
    // is a copy of a list the wallet file already has. So the file is the ledger, the headers
    // and the states, and each state is no heavier than the ledger without its lists.
    final bare = Map<String, dynamic>.of(ledger)..removeWhere((k, _) => lists.contains(k));
    final bound = jsonEncode(bare).length + 200;
    for (final e in (state['snaps'] as Map<String, dynamic>).entries) {
      expect(jsonEncode(e.value).length, lessThanOrEqualTo(bound), reason: 'the state at ${e.key}');
    }
  }, skip: skip);

  test('a wallet file with whole states to go back to is read, and written light from then on', () async {
    final straight = await at(main, 112);
    final state = text(straight.toJson());
    // The form an earlier wallet wrote: each state to go back to as a whole ledger state.
    final whole = Map<String, dynamic>.of(state);
    whole['snaps'] = <String, dynamic>{};
    for (final key in (state['snaps'] as Map<String, dynamic>).keys) {
      final h = int.parse(key);
      (whole['snaps'] as Map<String, dynamic>)[key] = h == 0 ? text(fresh().toJson())['ledger'] : text((await at(main, h)).toJson())['ledger'];
      expect(((whole['snaps'] as Map)[key] as Map).containsKey('credits'), isTrue);
    }
    final loaded = load(whole);
    expect(loaded.ledger.height, 112);
    // Written again it is the light file, the same as a wallet that never had the old form.
    expect(jsonEncode(loaded.toJson()), jsonEncode(straight.toJson()));
    // And it still goes over to a heavier branch that leaves below where it stopped.
    expect(fork, lessThan(112));
    final r = await loaded.follow(_Node(branch), work: QrWorkPolicy.every());
    expect(r.ok, isTrue, reason: r.reason);
    expect(r.fork, fork);
    final onBranch = await at(branch, branch.length);
    expect(jsonEncode(text(loaded.toJson())['ledger']), jsonEncode(text(onBranch.toJson())['ledger']));
  }, skip: skip);

  test('a state to go back to that is not an earlier block of the ledger is refused', () async {
    final s = await at(main, 80);
    final state = text(s.toJson());
    Map<String, dynamic> withSnap(String key, void Function(Map<String, dynamic> snap) change) {
      final out = text(state);
      change((out['snaps'] as Map<String, dynamic>)[key] as Map<String, dynamic>);
      return out;
    }

    Matcher refused(String reason) => throwsA(isA<QrError>().having((e) => e.reason, 'reason', reason));
    final total = ((state['ledger'] as Map)['credits'] as List).length;
    // More credits than the ledger has, or a length that is not a number.
    expect(() => load(withSnap('64', (m) => m['creditCount'] = total + 1)), refused('qr_state_shape'));
    expect(() => load(withSnap('64', (m) => m['creditCount'] = -1)), refused('qr_state_shape'));
    expect(() => load(withSnap('64', (m) => m['creditCount'] = '3')), refused('qr_state_shape'));
    expect(() => load(withSnap('64', (m) => m.remove('claimNullifierCount'))), refused('qr_state_shape'));
    expect(() => load(withSnap('64', (m) => m['claimNullifierCount'] = 1 << 20)), refused('qr_state_shape'));
    // A light state with a list beside its length.
    expect(() => load(withSnap('64', (m) => m['credits'] = <Object?>[])), refused('qr_state_shape'));
    expect(() => load(withSnap('64', (m) => m['shares'] = <Object?>[])), refused('qr_state_shape'));
    expect(() => load(withSnap('64', (m) => m['claimNullifiers'] = <Object?>[])), refused('qr_state_shape'));
    // The untouched state loads.
    expect(load(state).ledger.height, 80);
  }, skip: skip);

  test('every state a follow offers for saving on the way opens as a wallet, also across a branch change', () async {
    final s = await at(main, main.length);
    final heights = <int>[];
    var calls = 0;
    final r = await s.follow(_Node(branch), work: QrWorkPolicy.every(), onRead: () async {
      calls += 1;
      // The state is whole here: it loads, at the height the ledger stands on.
      final loaded = load(text(s.toJson()));
      expect(loaded.ledger.height, s.ledger.height);
      heights.add(s.ledger.height);
    });
    expect(r.ok, isTrue, reason: r.reason);
    expect(r.fork, fork);
    expect(calls, greaterThan(0));
    // Nothing was offered while the wallet could still turn back to the chain it left: the first
    // state offered is already at or past the old tip, on the new branch.
    expect(heights.first, greaterThanOrEqualTo(main.length));
    expect(heights.last, branch.length);

    // A first follow from block 1 offers a state after each range.
    final fromStart = fresh();
    final seen = <int>[];
    final ok = await fromStart.follow(_Node(main, tip: privateAt - 1), work: QrWorkPolicy.every(), onRead: () async => seen.add(fromStart.ledger.height));
    expect(ok.ok, isTrue);
    expect(seen.length, ((privateAt - 1) / qrWalletRange).ceil());
    expect(seen.last, privateAt - 1);
  }, skip: skip);
}
