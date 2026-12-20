// Shearview History, what waits for its block (Owner addendum C-1269): a transaction the wallet
// handed in is a row at once, waiting for its block, with its kind and amount and a raw Tx detail
// built from what was handed in; once its block is read the landed row takes its place in the
// same build: never both, never neither. The waiting list is wallet memory (the controller's
// record of what a node took), given here as a stand-in list.
//
// Over the shared vector chain (crypto/vectors/qr_wallet_lock.json): the four Reserve actions
// built at block 104, three of which the next block mines.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_history.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_reserve.dart';
import 'package:shear_wallet/qr/qr_reserve_build.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wire.dart';
import 'package:shear_wallet/shear_units.dart';

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  final v = jsonDecode(File('../crypto/vectors/qr_wallet_lock.json').readAsStringSync()) as Map<String, dynamic>;
  final blocks = (v['blocks'] as List).cast<Map<String, dynamic>>();
  final stages = (v['stages'] as List).cast<Map<String, dynamic>>();
  final seed = qrHexBytes(v['seed']);
  final book = qrHexBytes(v['book']);
  // Every build of the vector, by name, with the height of the stage it was built at.
  final builds = <String, ({int at, Map<String, dynamic> b})>{
    for (final s in stages)
      for (final b in ((s['builds'] as List?) ?? const []).cast<Map<String, dynamic>>()) b['name'] as String: (at: s['height'] as int, b: b),
  };
  // ignore: unused_local_variable
  const mined = ['two locks of pi SHE', 'one lock of 5.17 SHE', 'vote up: a lock of pi SHE, its tag', 'vote down: the lock of 5.17 SHE, its second tag', 'claim one period: a lock of pi SHE, no note in', 'withdraw: a lock of pi SHE', 'claim the next period'];
  // ignore: unused_local_variable
  const never = ['claim one period: the lock of 5.17 SHE', 'withdraw: the lock of 5.17 SHE, with a note in'];

  QrWalletLedger fresh() => QrWalletLedger(keys: QrWalletKeys.fromSeed(seed), codes: QrPrivateCodes.fresh(birth: 0), reserve: qrReserveRegtest, book: book);
  void readTo(QrWalletLedger ledger, int height) {
    for (var h = ledger.height + 1; h <= height; h++) {
      final r = ledger.addBlock(h, qrHexBytes(blocks[h - 1]['header']), qrWireDecode(qrHexBytes(blocks[h - 1]['served'])));
      expect(r.reason, isNull, reason: 'block $h');
    }
  }

  List<QrHistoryRow> named(List<QrHistoryRow> rows, String digest) => [for (final r in rows) if (r.digest != null && qrHexOf(r.digest!) == digest) r];

  // What each build's row says it moved: a lock what it locked, a stake claim the locked return
  // the chain minted, a withdrawal the lock's unit it gave back. A vote moves nothing: no amount.
  BigInt? amountOf(Map<String, dynamic> b) {
    if (b['kind'] == 'lock') return qrLockUnits[b['unit'] as int] * BigInt.from(b['locks'] as int);
    if (b['mode'] == 'vote') return null;
    return BigInt.parse(b['mint'] as String);
  }

  // A record as the controller keeps one for a Reserve action of the vector (no note in for a
  // claim; a vote carries a coin, whose value less the levy comes back).
  QrHandedTx handed(Map<String, dynamic> b, int at) => QrHandedTx(
        kind: b['mode'] as String,
        amount: BigInt.zero,
        fee: BigInt.parse(b['fee'] as String),
        change: b['mode'] == 'vote' ? BigInt.parse(b['value'] as String) : BigInt.zero,
        mint: BigInt.parse(b['mint'] as String),
        notes: [qrHexBytes(b['core'], null).sublist(4 + 5 * 48, 4 + 6 * 48)],
        digest: qrHexBytes(b['digest'], 48),
        spent: const [],
        lock: b['lock'] as int,
        at: at,
        state: QrHandedState.waiting,
        handedAt: at,
      );

  String kindOf(Map<String, dynamic> b) => switch (b['kind'] == 'lock' ? 'lock' : b['mode']) {
        'lock' => kQrHistoryLock,
        'claim' => kQrHistoryStakeClaim,
        'withdraw' => kQrHistoryWithdraw,
        _ => kQrHistoryVote,
      };

  test('a transaction handed in is a row waiting for its block at once; when its block is read the landed row takes its place in the same build', () {
    final ledger = fresh();
    readTo(ledger, 104);
    // The four Reserve actions built at block 104, as the wallet handed them in.
    final names = ['vote up: a lock of pi SHE, its tag', 'vote down: the lock of 5.17 SHE, its second tag', 'claim one period: a lock of pi SHE, no note in', 'claim one period: the lock of 5.17 SHE'];
    // The controller's records of them (QrWalletController.waitingTxs), as a stand-in list.
    final waiting = [for (final n in names) handed(builds[n]!.b, 104)];
    final before = qrHistoryRows(ledger, waiting: waiting);
    for (final n in names) {
      final got = named(before, builds[n]!.b['digest'] as String);
      expect(got.length, 1, reason: '$n: waiting');
      expect(got.single.waiting, isTrue);
      expect(got.single.kind, kindOf(builds[n]!.b));
      expect(got.single.amount, amountOf(builds[n]!.b));
      final title = qrHistoryTitle(got.single, tip: ledger.height);
      expect(title, contains('waiting for block'));
      expect(title, isNot(contains('h=')), reason: 'no height before its block: $title');
      final raw = qrHistoryRawHeader(got.single, tip: ledger.height);
      expect(raw, contains(builds[n]!.b['digest'] as String));
      expect(raw, contains('status      waiting'));
    }
    expect(before.indexWhere((r) => r.waiting), 0, reason: 'what waits is newest, on top');
    // The block that mines three of them is read; the stand-in list still names all four.
    var h = 104;
    while (named(qrHistoryRows(ledger), builds[names[0]]!.b['digest'] as String).isEmpty) {
      readTo(ledger, ++h);
      final rows = qrHistoryRows(ledger, waiting: waiting);
      for (final n in names) {
        expect(named(rows, builds[n]!.b['digest'] as String).length, 1, reason: '$n at block $h: one row, never both, never neither');
      }
    }
    final after = qrHistoryRows(ledger, waiting: waiting);
    for (final n in names.take(3)) {
      final r = named(after, builds[n]!.b['digest'] as String).single;
      expect(r.waiting, isFalse, reason: '$n landed in block $h');
      expect(r.height, h);
      expect(r.amount, amountOf(builds[n]!.b), reason: '$n: the same amount waiting and landed');
    }
    expect(named(after, builds[names[3]]!.b['digest'] as String).single.waiting, isTrue, reason: 'the claim no block took still waits');
  }, skip: skip);

  test('a mined claim the wallet handed in is a waiting row of the mined-claim kind (item kind 3), with the note it makes', () {
    final ledger = fresh();
    readTo(ledger, 104);
    // The record the controller keeps for a mined claim it hands in: kind 'mined', the value
    // claimed (the note it makes), its levy, the note's commitment, no note or lock spent.
    final value = BigInt.from(1250000000000), fee = BigInt.from(1000);
    final cm = Uint8List(48)
      ..[0] = 0x6d
      ..[47] = 1;
    final id = Uint8List(48)
      ..[0] = 0x6e
      ..[47] = 2;
    final t = QrHandedTx(kind: 'mined', amount: value, fee: fee, change: BigInt.zero, mint: BigInt.zero, notes: [cm], digest: id, spent: const [], lock: null, at: 104, state: QrHandedState.waiting, handedAt: 104);
    final r = qrHistoryRows(ledger, waiting: [t]).first;
    expect(r.waiting, isTrue);
    expect(r.kind, kQrHistoryClaim);
    expect(r.amount, value);
    expect(r.fee, fee);
    expect(qrHistoryTitle(r, tip: ledger.height), '$kQrHistoryWaiting  $kQrHistoryClaim  ${sheText(value)} SHE');
    final raw = qrHistoryRawHeader(r, tip: ledger.height);
    expect(raw, contains('kind        $kQrHistoryClaim'));
    expect(raw, contains('note in     ${sheText(value)} SHE  cm ${qrHexOf(cm)}'));
    expect(raw, contains('levy        ${sheText(fee)} SHE'));
    expect(raw, isNot(contains('lock out')));
    // A kind the wallet does not know is no guess.
    final odd = QrHandedTx(kind: 'other', amount: value, fee: fee, change: BigInt.zero, mint: BigInt.zero, notes: [cm], digest: id, spent: const [], lock: null, at: 104, state: QrHandedState.waiting, handedAt: 104);
    expect(qrHistoryRows(ledger, waiting: [odd]).first.kind, kSheUnknown);
  }, skip: skip);

  test('a stake claim and a lock withdrawal the wallet builds are waiting rows of their own kind and amount, with the notes they spend and make', () {
    final ledger = fresh();
    readTo(ledger, 104);
    final due = ledger.locks.live.firstWhere(ledger.locks.claimDue);
    final claim = qrBuildReserve(ledger: ledger, mode: 'claim', lock: due.position, fee: BigInt.from(10), book: book);
    // The record the controller keeps for a Reserve action it hands in (no note in).
    QrHandedTx built(QrBuiltReserve r, int at) => QrHandedTx(
        kind: r.mode,
        amount: BigInt.zero,
        fee: r.fee,
        change: BigInt.zero,
        mint: r.mint,
        notes: [Uint8List.sublistView(r.core, 4 + 5 * 48, 4 + 6 * 48)],
        digest: r.digest,
        spent: const [],
        lock: r.lock.position,
        at: at,
        state: QrHandedState.waiting,
        handedAt: at);
    // Still being proved (not yet taken by a node): no row.
    final proving = built(claim, 104);
    final asBuilding = QrHandedTx(kind: proving.kind, amount: proving.amount, fee: proving.fee, change: proving.change, mint: proving.mint,
        notes: proving.notes, digest: proving.digest, spent: proving.spent, lock: proving.lock, at: 104, state: QrHandedState.building, handedAt: 104);
    expect(qrHistoryRows(ledger, waiting: [asBuilding]).where((r) => r.waiting), isEmpty, reason: 'only what a node took is a row');
    var rows = qrHistoryRows(ledger, waiting: [built(claim, 104)]);
    var r = rows.first;
    expect(r.waiting, isTrue);
    expect(r.kind, kQrHistoryStakeClaim);
    expect(r.amount, claim.mint, reason: 'the locked return the chain mints for it');
    expect(r.fee, BigInt.from(10));
    var raw = qrHistoryRawHeader(r, tip: ledger.height);
    expect(raw, contains(qrHexOf(claim.digest)));
    expect(raw, contains('status      waiting'));
    expect(raw, contains('${sheText(claim.value)} SHE'), reason: 'the note it makes: $raw');

    readTo(ledger, 488);
    final free = ledger.locks.live.firstWhere((l) => l.unlock <= ledger.locks.nextEpoch && !ledger.locks.claimDue(l));
    final out = qrBuildReserve(ledger: ledger, mode: 'withdraw', lock: free.position, fee: BigInt.from(100), book: book);
    rows = qrHistoryRows(ledger, waiting: [built(out, 488)]);
    r = rows.first;
    expect(r.waiting, isTrue);
    expect(r.kind, kQrHistoryWithdraw);
    expect(r.amount, free.value, reason: 'the lock gives its unit back');
    raw = qrHistoryRawHeader(r, tip: ledger.height);
    expect(raw, contains(qrHexOf(out.digest)));
    expect(raw, contains('kind        $kQrHistoryWithdraw'));
    expect(raw, contains('lock out    #${free.position}'), reason: 'the lock leaf it spends: $raw');
  }, skip: skip);
}
