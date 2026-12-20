// The Reserve in the open wallet (order C-1141: lock, vote, claim). The wallet keeps its own copy
// of the chain's lock tree and finds its own locks in it from its seed alone: the blinding of a
// lock commitment of its own is fixed by its key and the commitment's public rho (lock.js
// lockBlind). Over the shared vector chain (crypto/vectors/qr_wallet_lock.json): two lock
// transactions, two votes and a claim, then a withdrawal and a second claim after the epoch.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_reserve.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wire.dart';

void main() {
  test('the Reserve clocks are the networks\' own, and a lock\'s terms follow the block it is made in', () {
    expect(qrReserveSettings('shear-testnet-q1').epochBlocks, 3840);
    expect(qrReserveSettings('shear-mainnet-q1').epochBlocks, 144000);
    expect(qrReserveSettings('shear-regtest-q1').epochBlocks, 480);
    expect(() => qrReserveSettings('shear-devnet'), throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_reserve_net')));
    for (final n in [qrReserveTestnet, qrReserveMainnet, qrReserveRegtest]) {
      expect(n.voteBlocks + n.cutoffBlocks, n.epochBlocks);
      expect(n.epochBlocks % qrReservePeriods, 0);
    }
    // Inside the grace window: held from period 1. After it: from the period after. In the
    // cutoff, or in the last period: from period 1 of the next epoch. Always unlocked the epoch after.
    expect(qrLockTerms(0, 10, qrReserveRegtest), (unlock: 1, next: 0));
    expect(qrLockTerms(0, 11, qrReserveRegtest), (unlock: 1, next: 1));
    expect(qrLockTerms(0, 49, qrReserveRegtest), (unlock: 1, next: 2));
    expect(qrLockTerms(2, 421, qrReserveRegtest), (unlock: 3, next: 48));
    expect(qrLockTerms(0, 49, qrReserveTestnet), (unlock: 1, next: 0));
    // One period's locked return of each unit at 281 basis points an epoch, rounded down.
    expect(qrPeriodReturn(qrLockUnits[0], 281), BigInt.from(551742209));
    expect(qrPeriodReturn(qrLockUnits[1], 281), BigInt.from(907981250));
  });

  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  final v = jsonDecode(File('../crypto/vectors/qr_wallet_lock.json').readAsStringSync()) as Map<String, dynamic>;
  final blocks = (v['blocks'] as List).cast<Map<String, dynamic>>();
  final stages = (v['stages'] as List).cast<Map<String, dynamic>>();
  final seed = qrHexBytes(v['seed']);

  QrWalletLedger fresh({Uint8List? of, QrReserveNet reserve = qrReserveRegtest}) =>
      QrWalletLedger(keys: QrWalletKeys.fromSeed(of ?? seed), codes: QrPrivateCodes.fresh(birth: 0), reserve: reserve);
  void readTo(QrWalletLedger ledger, int height) {
    for (var h = ledger.height + 1; h <= height; h++) {
      final r = ledger.addBlock(h, qrHexBytes(blocks[h - 1]['header']), qrWireDecode(qrHexBytes(blocks[h - 1]['served'])));
      expect(r.reason, isNull, reason: 'block $h');
    }
  }

  List<Map<String, Object?>> held(QrWalletLedger ledger) => [
        for (final l in ledger.locks.live)
          {'position': l.position, 'value': '${l.value}', 'rho': qrHexOf(l.rho), 'r': qrHexOf(l.r), 'id': qrHexOf(l.id), 'unlock': '${l.unlock}', 'next': '${l.next}'},
      ];
  List<Object?> want(Map<String, dynamic> stage) => (stage['locks'] as List).cast<Object?>();

  test('a wallet with the seed alone finds its locks, where the chain put them and with their terms, at every stage', () {
    final ledger = fresh();
    for (final s in stages) {
      readTo(ledger, s['height'] as int);
      expect(held(ledger), want(s), reason: 'at ${s['height']}');
      expect(ledger.locked, want(s).fold<BigInt>(BigInt.zero, (sum, l) => sum + BigInt.parse((l as Map)['value'] as String)));
    }
    // The lock of 5.17 SHE, the lock that claimed twice, and the lock made in the cutoff.
    expect(ledger.locks.live.length, 3);
    // The epoch ended at its 480th block and none has started since: the next one waits.
    expect(ledger.locks.nextEpoch, 1);
    expect(ledger.locks.voteEpoch, isNull);
    expect(ledger.locks.lastEndedPeriod(0), 15);
    expect(ledger.locks.lastEndedPeriod(1), isNull);
    expect(ledger.locks.rateBps(0), 281);
    expect(ledger.locks.rateBps(1), isNull, reason: 'a rate is not known before its epoch begins');
  }, skip: skip);

  test('the Reserve clock as the next block finds it, inside the first epoch', () {
    final ledger = fresh();
    readTo(ledger, stages[1]['height'] as int);
    expect(ledger.locks.nextEpoch, 0);
    expect(ledger.locks.voteEpoch, 0);
    // Blocks 1 to 30 are period 1 (number 0), 31 to 60 period 2, 61 to 90 period 3.
    expect(ledger.locks.lastEndedPeriod(0), (ledger.height ~/ 30) - 1);
    expect(ledger.locks.anchor, isNotNull);
  }, skip: skip);

  test('the wallet file keeps the lock book: read back in the middle of the chain, it goes on to the same locks', () {
    final a = fresh();
    readTo(a, stages[1]['height'] as int);
    final saved = jsonDecode(jsonEncode(a.snapshot().toJson()));
    final b = fresh()..restore(QrLedgerSnapshot.fromJson(saved, QrWalletKeys.fromSeed(seed)));
    expect(held(b), want(stages[1]));
    readTo(b, stages[3]['height'] as int);
    expect(held(b), want(stages[3]));
    // A wallet file from before the lock book was kept is not the form: the wallet reads again.
    final old = Map<String, dynamic>.of(saved as Map<String, dynamic>)..remove('lockBook');
    expect(() => QrLedgerSnapshot.fromJson(old, QrWalletKeys.fromSeed(seed)), throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_state_shape')));
    // Attack: a saved lock changed by one unit of its terms is not a leaf of the saved tree.
    final bent = jsonDecode(jsonEncode(saved)) as Map<String, dynamic>;
    final first = (((bent['lockBook'] as Map)['locks'] as List).firstWhere((l) => (l as Map)['spentAt'] == null) as Map);
    first['next'] = (first['next'] as int) + 1;
    expect(() => QrLedgerSnapshot.fromJson(bent, QrWalletKeys.fromSeed(seed)), throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_state_lock')));
  }, skip: skip);

  test('a snapshot taken before blocks that move the locks puts them back when it is restored', () {
    final ledger = fresh();
    readTo(ledger, stages[1]['height'] as int);
    final snap = ledger.snapshot();
    readTo(ledger, stages[2]['height'] as int);
    expect(held(ledger), want(stages[2]));
    ledger.restore(snap);
    expect(held(ledger), want(stages[1]));
    readTo(ledger, stages[3]['height'] as int);
    expect(held(ledger), want(stages[3]));
  }, skip: skip);

  test('another wallet follows the same lock tree to the end and holds none of the locks', () {
    final ledger = fresh(of: Uint8List(32)..[0] = 9);
    readTo(ledger, blocks.length);
    expect(ledger.locks.live, isEmpty);
    expect(ledger.locked, BigInt.zero);
    // Three lock transactions of 16 slots, and a leaf put back by each of two votes and two claims.
    expect(ledger.locks.size, 48 + 4);
  }, skip: skip);

  test('a wallet on another Reserve clock refuses the block that makes the locks: its lock tree would not be the chain\'s', () {
    // The block that holds the lock transactions: the first that puts leaves in the lock tree.
    final right = fresh();
    while (right.locks.size == 0) {
      readTo(right, right.height + 1);
    }
    final at = right.height - 1;
    expect(right.locks.size, 32);
    final ledger = fresh(reserve: qrReserveTestnet);
    readTo(ledger, at);
    final r = ledger.addBlock(at + 1, qrHexBytes(blocks[at]['header']), qrWireDecode(qrHexBytes(blocks[at]['served'])));
    expect(r.reason, 'scan_lock_root');
    expect(ledger.height, at);
    expect(ledger.locks.height, at);
    expect(ledger.locks.size, 0);
    expect(ledger.locks.live, isEmpty);
  }, skip: skip);
}
