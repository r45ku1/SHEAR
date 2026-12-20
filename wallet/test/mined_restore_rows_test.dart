// A restore that has not mined must skip mining credits. The scan start stays
// where the birth answer put it. A reserve reward is not a mining credit.
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_light_sync.dart';

void main() {
  test('a restore that has not mined skips mining credits and still opens a payment', () {
    final quiet = ShearLedger()
      ..beginRestore(const RestoreAnswers(birthHeight: null, hasMined: false), random: Random(1));
    final looking = ShearLedger()
      ..beginRestore(const RestoreAnswers(birthHeight: null, hasMined: true), random: Random(1));
    final live = ShearLedger();
    expect(quiet.restoreScanStart, looking.restoreScanStart, reason: 'the mined answer does not move the scan');
    expect(quiet.restoreScanStart, kChainStartHeight);

    final rows = <Map<String, dynamic>>[
      {'kind': 'send', 'coinbase': false},
      {'kind': 'pot', 'coinbase': true},
      {'kind': 'hash', 'coinbase': true},
      {'kind': 'mine', 'coinbase': false},
      {'kind': 'blockfound', 'coinbase': false},
      {'kind': 'reward-claim', 'coinbase': false, 'scanTxKind': 'reward-claim'},
    ];

    expect(
      quiet.rowsThisRestoreOpens(rows).map((r) => r['kind']).toList(),
      ['send', 'reward-claim'],
      reason: 'no mined tick means the scan does not open mining credit',
    );
    expect(looking.rowsThisRestoreOpens(rows), rows, reason: 'a wallet that has mined still opens its credit');
    expect(live.rowsThisRestoreOpens(rows), rows, reason: 'a live follow is not a restore and still opens mining credit');

    final src = File('lib/shear_ledger.dart').readAsStringSync();
    final at = src.indexOf('Future<void> _applyBodyRows');
    expect(at, greaterThan(0));
    final apply = src.substring(at, at + 6000);
    expect(apply, contains('rowsThisRestoreOpens'), reason: 'the body scan opens only the rows this restore keeps');
  });
}
