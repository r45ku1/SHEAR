// Round 12 of the review lanes (qr_hold_r12_test.dart), the rules that need names the code did not have
// then: the root a claim's hold names, what an earlier hand-in was, and the words of a press that failed
// while an earlier one may still land.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_keys.dart' show QrWalletKeys;
import 'package:shear_wallet/qr/qr_open_wallet.dart' show qrOpenWallet;
import 'package:shear_wallet/qr/qr_send_panel.dart' show kQrNoNodeReached, qrParseShe;
import 'package:shear_wallet/qr/qr_suite.dart' show QrError;
import 'package:shear_wallet/qr/qr_vortex_panel.dart' show kQrVortexFileFault, kQrVortexNodeTakesNone, kQrVortexProofFailed, qrNotSaidUnsent;
import 'package:shear_wallet/qr/qr_wallet_client.dart' show QrSubmitAnswer;
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ffi.dart' show qrWalletOpenLibrary;
import 'package:shear_wallet/qr/qr_wallet_ledger.dart' show QrAnchorHold;
import 'package:shear_wallet/qr/qr_wallet_sync.dart' show QrNodeAddress;

import 'support/qr_test_chain.dart';

/// Has the first hand-in after the lock (number 1), but its answer never gets back.
class _LostNode extends TestNode {
  _LostNode(super.chain);

  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) async {
    if (asked.length != 1) return super.submit(item);
    asked.add(item);
    handed.add(item);
    throw QrError('qr_wallet_timeout');
  }
}

typedef _Wallet = ({int seed, _LostNode node, QrWalletController c, List<Map<String, Object?>> saves});

void main() {
  setUpAll(() {
    expect(Platform.environment['SHEAR_QR_WALLET_LIB'], isNotNull,
        reason: 'SHEAR_QR_WALLET_LIB is not set: point it at the wallet native library. These cases do not skip without it.');
    qrWalletOpenLibrary();
  });

  Map<String, Object?> copy(Map<String, Object?> j) => jsonDecode(jsonEncode(j)) as Map<String, Object?>;

  // A wallet whose lock of `unit` an anchor holds at block `height`.
  Future<_Wallet> locked(int seed, {required int height, int unit = 0}) async {
    final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = seed);
    final two = qrParseShe('2')!;
    final node = _LostNode(testChainWith(keys, [qrParseShe('8')!, two, two]));
    final saves = <Map<String, Object?>>[];
    final c = testController(testSync(keys), node, pick: (_) => 0, save: (s) async => saves.add(s));
    addTearDown(c.dispose);
    await c.round();
    await c.lock(locks: 1, unit: unit, fee: testLevy, book: testBook, prove: testProve);
    node.mine();
    node.chain.empty(height);
    await c.round();
    return (seed: seed, node: node, c: c, saves: saves);
  }

  Future<QrWalletController> reopen(_Wallet w, Map<String, Object?> file) async {
    final open = qrOpenWallet(
      seed: Uint8List(32)..[0] = w.seed,
      network: testRegtest,
      saved: copy(file),
      nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
      connect: (_) async => w.node,
      save: (_) async {},
      hash: (_) => null,
      nowMs: () => testNow,
      prove: testProve,
    );
    expect(open.startedAgain, isNull, reason: 'control: the file was taken');
    addTearDown(open.controller.dispose);
    return open.controller;
  }

  Future<void> claimLost(_Wallet w) => expectLater(
      w.c.reserve(mode: 'claim', lock: w.c.sync.ledger.locks.live.single.position, fee: testLevy, book: testBook, prove: testProve),
      throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_wallet_timeout')));

  // Fails when the root is left out of the wallet file (QrAnchorHold.toJson or fromJson).
  test('WH-R12-1: the hold of a claim keeps the root it names in the wallet file; a file of before it was kept still reads', () {
    QrAnchorHold again(QrAnchorHold h) => QrAnchorHold.fromJson(copy(h.toJson()))!;
    final root = 'ab' * 48;
    expect(again(QrAnchorHold(at: 50, anchor: 50, size: 3, claim: true, root: root)).root, root);
    expect(QrAnchorHold.fromJson({'at': 50, 'anchor': 50, 'size': 3, 'claim': 1})!.root, isNull);
    expect(QrAnchorHold.fromJson({'at': 50, 'claim': 1, 'root': 'no root'})!.root, isNull);
  });

  test('WH-R12-1: a claim whose hold names no root is held as one whose root stands', () async {
    final w = await locked(0x84, height: 50);
    final ledger = w.c.sync.ledger;
    final now = ledger.claimHold();
    expect(now.root, isNotNull);
    expect(ledger.claimRootStands(now), isTrue);
    expect(ledger.claimRootStands(QrAnchorHold(at: now.at, anchor: now.anchor, size: now.size, claim: true)), isTrue);
    expect(ledger.claimRootStands(QrAnchorHold(at: now.at, anchor: now.anchor, size: now.size, claim: true, root: 'ab' * 48)), isFalse);
  });

  test('VS-R12-2: a wallet file of before the choice of an earlier hand-in was kept: whichever of the two lands, it was made', () async {
    final w = await locked(0x86, height: 72);
    await claimLost(w);
    await w.c.reserve(mode: 'claim', lock: w.c.sync.ledger.locks.live.single.position, fee: testLevy, book: testBook, prove: testProve);
    await w.c.saveState();
    final file = copy(w.saves.last);
    // The lock's own record is still in the file before it: no block is past the last that could hold it.
    final record = (file['handed'] as List).last as Map<String, Object?>;
    final also = record['also'] as List;
    expect(also, hasLength(1), reason: 'control');
    record
      ..remove('act')
      ..['also'] = [(also.single as Map)['digest']];
    final c = await reopen(w, testSealed(file));
    w.node.handed.removeLast();
    w.node.mine();
    await c.round();
    expect(c.handedTxs, isEmpty);
    expect(c.waitingLost, 0);
    expect(qrHoldLine(c), isNull);
  });

  // Fails when the order of a lock's two tags is drawn and not fixed by the wallet's key (qrVoteSecondFirst).
  // The file here is one that does not say what the vote was (`act`) nor which tag the lock's leaf was shown
  // with (`shownTags`), so nothing but the key gives the tag;
  // a drawn order passes one time in 256.
  test('PA-R12-2: a wallet opened again casts a vote with no answer under the ballot tag it showed first', () async {
    for (var seed = 0x88; seed < 0x98; seed += 2) {
      final w = await locked(seed, height: 50, unit: 1);
      final lock = w.c.sync.ledger.locks.live.single.position;
      expect(await w.c.vote(lock: lock, choice: 'hold', fee: testLevy, book: testBook, prove: testProve), 0, reason: 'control');
      await w.c.saveState();
      final file = copy(w.saves.last)..remove('votes');
      expect(((file['handed'] as List).last as Map<String, Object?>).remove('act'), isNotNull, reason: 'control');
      expect(file.remove('shownTags'), isNotNull, reason: 'control');
      final c = await reopen(w, testSealed(file));
      await c.round();
      expect(await c.vote(lock: lock, choice: 'up', fee: testLevy, book: testBook, prove: testProve), 1, reason: 'control');
      Uint8List tag(int n) => (w.node.asked[n]['core'] as Uint8List).sublist(292, 340);
      expect(tag(2), tag(1));
    }
  });

  test('VS-R12-4 / FUX-R12-2: only the lock and the action with no answer may still land', () async {
    final w = await locked(0x7a, height: 72);
    final lock = w.c.sync.ledger.locks.live.single;
    expect(w.c.mayLand('claim', lock), isFalse);
    await claimLost(w);
    expect(w.c.mayLand('claim', lock), isTrue);
    expect(w.c.mayLand('withdraw', lock), isFalse);
    expect(w.c.mayLand('vote', lock), isFalse);
  });

  test('VS-R12-4 / FUX-R12-2: no fault line says that nothing was sent once an earlier try may still land', () {
    for (final line in const [kQrVortexProofFailed, kQrVortexNodeTakesNone, kQrVortexFileFault, kQrNoNodeReached]) {
      expect(line.toLowerCase(), contains('nothing was sent'), reason: 'control');
      final left = qrNotSaidUnsent(line);
      expect(left.toLowerCase(), isNot(contains('nothing was sent')));
      expect(left, isNotEmpty);
    }
    expect(qrNotSaidUnsent(kQrNoNodeReached), 'No node could be reached. Try again once the wallet is back at the tip.');
  });
}
