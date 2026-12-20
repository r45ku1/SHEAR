// Shearview History for the Reserve (Owner addendum C-1269): a Vortex lock (a lock transaction,
// item kind 1), a stake claim (a Reserve action of mode claim, item kind 4) and a lock withdrawal
// (a Reserve action of mode withdraw) are each a row with their own kind and amount, named by the
// digest the chain gives the transaction, and a tap opens their Advanced / raw Tx detail
// (qr_shearview_history_waiting_test.dart: what waits for its block).
//
// Over the shared vector chain (crypto/vectors/qr_wallet_lock.json): two lock transactions, two
// votes and a claim of one period, then after the epoch a withdrawal and a second claim. Two
// builds of the vector are never mined (a claim of the larger lock, a withdrawal with a note in).
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_history.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_reserve.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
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
  const mined = ['two locks of pi SHE', 'one lock of 5.17 SHE', 'vote up: a lock of pi SHE, its tag', 'vote down: the lock of 5.17 SHE, its second tag', 'claim one period: a lock of pi SHE, no note in', 'withdraw: a lock of pi SHE', 'claim the next period'];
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
  // the chain minted, a withdrawal the lock's unit it gave back, a vote the levy it paid.
  BigInt amountOf(Map<String, dynamic> b) {
    if (b['kind'] == 'lock') return qrLockUnits[b['unit'] as int] * BigInt.from(b['locks'] as int);
    if (b['mode'] == 'vote') return BigInt.parse(b['fee'] as String);
    return BigInt.parse(b['mint'] as String);
  }

  String kindOf(Map<String, dynamic> b) => switch (b['kind'] == 'lock' ? 'lock' : b['mode']) {
        'lock' => 'Vortex lock',
        'claim' => 'Stake claim',
        'withdraw' => 'Lock withdrawal',
        _ => 'Vote',
      };

  test('each Vortex lock, stake claim, lock withdrawal and vote that landed is one History row with its own kind, amount, levy and the chain\'s digest', () {
    final ledger = fresh();
    readTo(ledger, blocks.length);
    final rows = qrHistoryRows(ledger);
    for (final name in mined) {
      final b = builds[name]!.b;
      final got = named(rows, b['digest'] as String);
      expect(got.length, 1, reason: '$name: one row, under the digest the chain gives it');
      final r = got.single;
      expect(r.kind, kindOf(b), reason: name);
      expect(r.amount, amountOf(b), reason: name);
      expect(r.fee, BigInt.parse(b['fee'] as String), reason: '$name: the levy the wallet paid');
      expect(r.height, greaterThan(builds[name]!.at), reason: '$name: mined after it was built');
      expect(r.timeMs, isNotNull);
      final title = qrHistoryTitle(r, tip: ledger.height);
      expect(title, contains('h=${r.height}'));
      expect(title, contains(kindOf(b)));
      expect(title, contains('${sheText(amountOf(b))} SHE'));
    }
    for (final name in never) {
      expect(named(rows, builds[name]!.b['digest'] as String), isEmpty, reason: '$name was never mined: no row');
    }
    expect(rows.where((r) => r.kind == kSheUnknown), isEmpty, reason: 'every row of a chain read from its start knows its kind');
  }, skip: skip);

  test('the raw Tx detail of a lock, a stake claim and a withdrawal names its digest, height and kind', () {
    final ledger = fresh();
    readTo(ledger, blocks.length);
    final rows = qrHistoryRows(ledger);
    for (final name in ['two locks of pi SHE', 'claim one period: a lock of pi SHE, no note in', 'withdraw: a lock of pi SHE']) {
      final b = builds[name]!.b;
      final r = named(rows, b['digest'] as String).single;
      final raw = qrHistoryRawHeader(r, tip: ledger.height);
      expect(raw, contains(b['digest'] as String), reason: name);
      expect(raw, matches(RegExp('height\\s+${r.height}\\b')), reason: raw);
      expect(raw, contains('kind        ${kindOf(b)}'), reason: raw);
      expect(raw, contains('levy        ${sheText(BigInt.parse(b['fee'] as String))} SHE'), reason: raw);
    }
  }, skip: skip);

  test('the rows are the same from the saved wallet state as from the chain read', () {
    final ledger = fresh();
    readTo(ledger, blocks.length);
    final again = QrWalletLedger(keys: QrWalletKeys.fromSeed(seed), codes: QrPrivateCodes.fresh(birth: 0), reserve: qrReserveRegtest, book: book)
      ..restore(QrLedgerSnapshot.fromJson(jsonDecode(jsonEncode(ledger.snapshot().toJson())), QrWalletKeys.fromSeed(seed)));
    String line(QrHistoryRow r) => '${qrHistoryTitle(r, tip: ledger.height)} | ${qrHistorySubtitle(r)}';
    expect([for (final r in qrHistoryRows(again)) line(r)], [for (final r in qrHistoryRows(ledger)) line(r)]);
  }, skip: skip);
}
