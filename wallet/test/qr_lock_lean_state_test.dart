// A wallet file of before 11.3.3 with locks in it: each of its kept states holds every lock again. Read in the lean form
// (qr_state_lean.dart) such a state gives the very ledger that stopped there: over the shared vector chain with two lock
// transactions, two votes, two claims and a withdrawal (crypto/vectors/qr_wallet_lock.json). A state that says anything
// else of a lock than the file's own ledger is left as it is, and proved in full.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_reserve.dart';
import 'package:shear_wallet/qr/qr_state_lean.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wire.dart';

import 'support/qr_old_wallet_file.dart';

void main() {
  setUpAll(() => expect(Platform.environment['SHEAR_QR_WALLET_LIB'], isNotNull, reason: 'these cases do not skip without the wallet native library'));
  final v = jsonDecode(File('../crypto/vectors/qr_wallet_lock.json').readAsStringSync()) as Map<String, dynamic>;
  final blocks = (v['blocks'] as List).cast<Map<String, dynamic>>();
  final keys = QrWalletKeys.fromSeed(qrHexBytes(v['seed']));
  QrWalletLedger fresh() => QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0), reserve: qrReserveRegtest);
  Map<String, dynamic> text(Object? j) => jsonDecode(jsonEncode(j)) as Map<String, dynamic>;

  test('locked, voted, claimed and withdrawn: the lean form gives the ledger that stopped at each block, and nothing else passes for it', () {
    // The whole states at each 16th block, and the file with a light one of each.
    final ledger = fresh();
    final stopped = <int, String>{}, light = <String, Object?>{};
    for (var h = 1; h <= blocks.length; h++) {
      expect(ledger.addBlock(h, qrHexBytes(blocks[h - 1]['header']), qrWireDecode(qrHexBytes(blocks[h - 1]['served']))).reason, isNull);
      if (h % 16 != 0) continue;
      stopped[h] = jsonEncode(ledger.snapshot().toJson());
      light['$h'] = ledger.snapshot(light: true).toJson();
    }
    final locks = ledger.locks.snapshot().toJson()['locks']! as List;
    expect(locks.where((l) => (l as Map)['spentAt'] != null), isNotEmpty, reason: 'control: a lock that was voted with, claimed or withdrawn');
    expect(locks.where((l) => (l as Map)['spentAt'] == null), isNotEmpty, reason: 'control: a live one');
    final old = testOldForm({'ledger': ledger.snapshot().toJson(), 'snaps': light});
    final withLocks = [
      for (final e in (old['snaps'] as Map).entries)
        if ((((e.value as Map)['lockBook'] as Map)['locks'] as List).isNotEmpty) '${e.key}',
    ];
    expect(withLocks.length, greaterThan(10), reason: 'control');

    final lean = qrLeanState(old);
    expect(text(lean['snaps']), text(light), reason: 'the form of today, word for word');
    // A light state says how many votes a ballot had, not which: whether an older ballot can be read again is the
    // ledger's to say, by design. All else is what a wallet that stopped there has, and with the votes it is what the
    // light state of today gives.
    String noBallot(String state) => jsonEncode(text(jsonDecode(state))..update('lockBook', (b) => {...(b as Map)}..remove('ballot')));
    for (final h in stopped.keys) {
      final back = fresh()..restore(QrLedgerSnapshot.fromJson(text(lean['ledger']), keys));
      back.restore(QrLedgerSnapshot.fromJson(text((lean['snaps'] as Map)['$h']), keys));
      final now = jsonEncode(back.snapshot().toJson());
      expect(noBallot(now), noBallot(stopped[h]!), reason: 'back at block $h');
      final today = fresh()..restore(QrLedgerSnapshot.fromJson(text(ledger.snapshot().toJson()), keys));
      today.restore(QrLedgerSnapshot.fromJson(text(light['$h']), keys));
      expect(now, jsonEncode(today.snapshot().toJson()), reason: 'as the light state of today, block $h');
    }

    // One word of one lock changed: that state is not made lean, the others are.
    final at = withLocks.last;
    final fields = (((old['snaps'] as Map)[at] as Map)['lockBook'] as Map)['locks'] as List;
    for (var i = 0; i < fields.length; i++) {
      for (final field in (fields[i] as Map).keys.cast<String>()) {
        final bent = text(old);
        final lock = ((((bent['snaps'] as Map)[at] as Map)['lockBook'] as Map)['locks'] as List)[i] as Map;
        lock[field] = switch (lock[field]) {
          final int n => n + 1,
          null => 1,
          final String s => s.startsWith('0') ? '1${s.substring(1)}' : '0${s.substring(1)}',
          final List l => [9, ...l.skip(1)],
          _ => 'x',
        };
        final read = qrLeanState(bent)['snaps'] as Map;
        expect(((read[at] as Map)['lockBook'] as Map).containsKey('locks'), isTrue, reason: 'lock $i, $field');
        expect(((read[withLocks.first] as Map)['lockBook'] as Map).containsKey('locks'), isFalse, reason: 'control');
      }
    }
  }, timeout: const Timeout(Duration(minutes: 5)));
}
