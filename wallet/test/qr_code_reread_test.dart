// The chain read again for the wallet's private codes (P0, 25 Dec 2026; qr_private_codes.dart).
// A wallet whose blocks were not all tried with every key of its seed reads its chain again from
// the start, once, and ends with what a restore from the seed alone finds (C-519).
//
// Against crypto/vectors/qr_wallet_notes.json: Alice is paid on her first private code. The
// wallet files test/fixtures/qr_wallet_file_11_3_0_<state>.json were written by the wallet of
// v11.3.0 itself (commit df8a3297d225), one for each state a wallet already hit can be in (Owner,
// 25 Dec 2026: such wallets get their SHE with the update, with nothing pressed). In each, Alice's
// wallet read to the tip without that code, as a device restored from a backup saved before the
// code was made, and the note paid to the code is not in the file:
//   restored: nothing more was done; its record names no code;
//   entered:  the code was then entered at the tip; its record says "tried from block 0";
//   made:     the code was then made again at the tip; its record says "tried from block 115".
// No block was read with the code's key in any of them.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_networks.dart';
import 'package:shear_wallet/qr/qr_note_seal.dart';
import 'package:shear_wallet/qr/qr_open_off_ui.dart';
import 'package:shear_wallet/qr/qr_open_wallet.dart';
import 'package:shear_wallet/qr/qr_tree.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';
import 'package:shear_wallet/qr/qr_wire.dart';

Uint8List _b(Object? h) {
  final s = h as String;
  return Uint8List.fromList(List<int>.generate(s.length ~/ 2, (i) => int.parse(s.substring(2 * i, 2 * i + 2), radix: 16)));
}

String _h(Uint8List b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

Uint8List _sha(Uint8List header) => Uint8List.fromList(c.sha256.convert(header).bytes);

Map<String, Object?> _note(QrOwnNote n) => {
      'height': n.height,
      'position': n.position,
      'value': n.value.toString(),
      'asset': _h(n.asset),
      'd': _h(n.d),
      'rho': _h(n.rho),
      'nf': _h(n.nf),
      'slot': n.slot,
      'spentAt': n.spentAt,
    };

/// A node that serves `blocks`, says which ranges it was asked to read, and can go away.
class _Node implements QrWalletSource {
  _Node(this.blocks, this.start);
  List<Map<String, dynamic>> blocks;
  final BigInt start;

  /// The first block of each range of blocks the wallet asked for, in order.
  final List<int> scans = [];

  /// When set, the node goes away at the read of the range that starts here.
  int? dropAt;

  /// Called before a range of blocks is served.
  void Function(int from)? onScan;
  int get tip => blocks.length;
  int _end(int from) => from + qrWalletRange - 1 < tip ? from + qrWalletRange - 1 : tip;
  @override
  Future<QrWalletStatus> hello() async => QrWalletStatus(tip, qrWalletRange, start);
  @override
  Future<List<Uint8List>> headers(int from) async => [for (var h = from; h <= _end(from); h++) _b(blocks[h - 1]['header'])];
  @override
  Future<List<QrWalletBlock>> scan(int from) async {
    scans.add(from);
    onScan?.call(from);
    if (dropAt == from) throw const SocketException('gone');
    return [for (var h = from; h <= _end(from); h++) QrWalletBlock(h, qrWireDecode(_b(blocks[h - 1]['served'])), null)];
  }

  @override
  void close([String reason = 'done']) {}
}

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  final v = jsonDecode(File('../crypto/vectors/qr_wallet_notes.json').readAsStringSync()) as Map<String, dynamic>;
  final main = (v['blocks'] as List).cast<Map<String, dynamic>>();
  final fork = v['fork'] as int;
  final branch = [...main.take(fork), ...(v['branch'] as List).cast<Map<String, dynamic>>()];
  final timeMs = BigInt.parse((v['genesis'] as Map)['timeMs'] as String);
  final alice = (v['wallets'] as Map)['alice'] as Map<String, dynamic>;
  final seed = _b(alice['seed']);
  final view = alice['view'] as Map<String, dynamic>;
  final net = QrNetwork.regtest(genesisTimeMs: timeMs);
  const hitStates = ['restored', 'entered', 'made'];
  Map<String, dynamic> hitFile([String state = 'entered']) =>
      jsonDecode(File('test/fixtures/qr_wallet_file_11_3_0_$state.json').readAsStringSync()) as Map<String, dynamic>;

  Map<String, dynamic>? kept;
  setUp(() => kept = null);
  QrOpenWallet open(Map<String, dynamic>? saved, _Node node, {Future<QrBlockOpened> Function(QrOpenJob job)? openOff}) => qrOpenWallet(
        seed: seed,
        network: net,
        saved: saved,
        nodes: () => [QrNodeAddress('127.0.0.1', net.walletPort, ownMachine: true)],
        save: (s) async => kept = jsonDecode(jsonEncode(s)) as Map<String, dynamic>,
        connect: (_) async => node,
        hash: _sha,
        nowMs: () => BigInt.parse('9000000000000'),
        openOff: openOff,
      );

  void expectView(QrOpenWallet w, Map<String, dynamic> want, String why) {
    expect(w.controller.phase, QrWalletPhase.atTip, reason: why);
    expect(w.controller.sync.ledger.notes.map(_note).toList(), (want['notes'] as List).cast<Map<String, dynamic>>(), reason: why);
    expect(w.controller.spendable.toString(), (want['spendable'] as List).last, reason: why);
  }

  for (final state in hitStates) {
    test('$state: the file of v11.3.0 opens as it is, and lacks the note paid to the private code', () {
      final file = hitFile(state);
      expect(file.containsKey('tried'), isFalse);
      expect(((file['ledger'] as Map)['notes'] as List).length, (view['notes'] as List).length - 1);
      final w = open(file, _Node(main, timeMs));
      expect(w.startedAgain, isNull, reason: 'the file is taken as it is');
      expect(w.controller.sync.ledger.height, main.length);
      expect(w.controller.sync.ledger.codes.list(w.keys).length, state == 'restored' ? 0 : 1);
      expect(w.controller.sync.ledger.codesWhole, isFalse, reason: 'which keys its blocks were tried with is not known');
      expect(w.controller.spendable, isNull, reason: 'no figure before the chain is read again');
    }, skip: skip);

    test('$state: healed by itself, nothing pressed: the chain is read again once, the SHE shows and can be spent, the sum is the chain\'s', () async {
      final node = _Node(main, timeMs);
      final w = open(hitFile(state), node);
      await w.controller.round();
      expect(node.scans.first, 1, reason: 'read again from the first block');
      expectView(w, view, 'what a restore from the seed finds');
      final ledger = w.controller.sync.ledger;
      expect(ledger.codesWhole, isTrue);
      // The note paid to the private code: held, unspent, in Spendable, and with its path to the
      // root of the note tree, which is what a send proves it with.
      final paid = ledger.notes.where((n) => n.slot == 1).single;
      expect(paid.spentAt, isNull);
      expect(_h(qrPathRoot(paid.cm, paid.position, ledger.tree.path(paid.position))), _h(ledger.tree.root()));
      final without = BigInt.parse((((v['wallets'] as Map)['aliceNeverMade']['view'] as Map)['spendable'] as List).last as String);
      expect(w.controller.spendable! - without, paid.value, reason: 'Spendable is higher by exactly that note');
      expect(ledger.codes.list(w.keys).map((c) => '${c.slot}@${c.fromHeight}'), ['1@0'], reason: 'the code that was paid is listed as made, in every state');
      expect(kept!['tried'], [1, 2, 3, 4, 5, 6, 7, 8]);

      // Opened again from the file it saved: nothing is read again.
      final again = _Node(main, timeMs);
      final w2 = open(kept, again);
      expect(w2.controller.sync.ledger.codesWhole, isTrue);
      await w2.controller.round();
      expect(again.scans, isEmpty, reason: 'the reading again happens once, not at each start');
      expectView(w2, view, 'opened again');
    }, skip: skip);
  }

  test('a file whose blocks were tried with some of the keys only, or that says so in no way that reads: read again', () async {
    final node = _Node(main, timeMs);
    final w = open(null, node);
    await w.controller.round();
    await w.controller.saveState();
    final whole = kept!;
    expect(open(whole, node).controller.sync.ledger.codesWhole, isTrue, reason: 'control');
    for (final tried in [<Object?>[], [1], [1, 2, 3, 4, 5, 6, 7], [1, 2, 3, 4, 5, 6, 7, 9], '12345678', null]) {
      final again = _Node(main, timeMs);
      final w2 = open({...whole, 'tried': tried}, again);
      expect(w2.controller.sync.ledger.codesWhole, isFalse, reason: '$tried');
      expect(w2.controller.spendable, isNull, reason: '$tried');
      await w2.controller.round();
      expect(again.scans.first, 1, reason: '$tried');
      expectView(w2, view, '$tried');
      expect(kept!['tried'], [1, 2, 3, 4, 5, 6, 7, 8]);
    }
  }, skip: skip);

  test('closed in the middle of the reading: it goes on from where it stopped, and no figure is shown until it is done', () async {
    final node = _Node(main, timeMs)..dropAt = 49;
    final w = open(hitFile(), node);
    await w.controller.round();
    expect(w.controller.phase, isNot(QrWalletPhase.atTip));
    expect(w.controller.spendable, isNull, reason: 'no figure of a chain read in part');
    await w.controller.saveState();
    final half = kept!;
    expect((half['ledger'] as Map)['height'], 48);
    expect(half['tried'], [1, 2, 3, 4, 5, 6, 7, 8]);

    final rest = _Node(main, timeMs);
    final w2 = open(half, rest);
    await w2.controller.round();
    expect(rest.scans.first, 49, reason: 'not from the first block again');
    expectView(w2, view, 'read on to the tip');
  }, skip: skip);

  test('the node goes over to a heavier branch while the chain is read again: the wallet ends on that branch with the seed\'s sum there', () async {
    final node = _Node(main, timeMs);
    // Once the reading again has passed the fork, the node's chain is the branch.
    node.onScan = (from) {
      if (from > fork + qrWalletRange && identical(node.blocks, main)) node.blocks = branch;
    };
    final w = open(hitFile(), node);
    for (var i = 0; i < 6 && w.controller.sync.ledger.height != branch.length; i++) {
      await w.controller.round();
    }
    expect(w.controller.sync.ledger.height, branch.length);
    expectView(w, alice['branchView'] as Map<String, dynamic>, 'the branch, as a restore from the seed reads it');
  }, skip: skip);

  test('the keys are tried off this isolate when the app gives the way: the same notes, and no try here', () async {
    final before = qrNoteOpensOnThisIsolate;
    final w = open(hitFile(), _Node(main, timeMs), openOff: qrOpenNotesOffUi);
    await w.controller.round();
    expectView(w, view, 'tried off the UI isolate');
    expect(qrNoteOpensOnThisIsolate, before, reason: 'no key was tried on a note on this isolate');

    // Control: without it the keys are tried here, 9 on every note.
    final w2 = open(hitFile(), _Node(main, timeMs));
    await w2.controller.round();
    expectView(w2, view, 'tried in place');
    expect(qrNoteOpensOnThisIsolate, greaterThan(before));
  }, skip: skip);
}
