// A send as the wallet builds it (order C-1141), against the shared vector made with the chain's
// builder kit (crypto/vectors/qr_wallet_spend.mjs). The wallet reads the vector's chain, and with
// the vector's fixed random values its builder must make the same anchor, nullifiers,
// commitments, core, ciphertexts, digest, prover input file and wire item, byte for byte.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_note_seal.dart';
import 'package:shear_wallet/qr/qr_pay_code.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_spend.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wire.dart';

Uint8List _b(Object? h) => qrHexBytes(h);

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  final v = jsonDecode(File('../crypto/vectors/qr_wallet_spend.json').readAsStringSync()) as Map<String, dynamic>;
  final blocks = (v['blocks'] as List).cast<Map<String, dynamic>>();
  final after = (v['after'] as List).cast<Map<String, dynamic>>();
  final spends = (v['spends'] as List).cast<Map<String, dynamic>>();
  final book = _b(v['book']);
  final t = v['to'] as Map<String, dynamic>;
  final to = QrPayCode(addr: _b(t['addr']), d: _b(t['d']), xPublic: _b(t['xPublic']), hqcPublic: _b(t['hqcPublic']));

  QrWalletLedger read(List<Map<String, dynamic>> upTo, {QrWalletLedger? onto}) {
    final ledger = onto ?? QrWalletLedger(keys: QrWalletKeys.fromSeed(_b(v['seed'])), codes: QrPrivateCodes.fresh(birth: 0));
    for (final b in upTo) {
      expect(ledger.addBlock(b['height'] as int, _b(b['header']), qrWireDecode(_b(b['served']))).ok, isTrue);
    }
    return ledger;
  }

  QrSpendRandom randomOf(Map<String, dynamic> s) => QrSpendRandom(
        blinds: [for (final x in s['blinds'] as List) _b(x)],
        seals: [for (final x in (s['seals'] as List).cast<Map<String, dynamic>>()) QrSealRandom(_b(x['eph']), _b(x['m']), _b(x['salt']))],
      );

  QrBuiltSpend build(QrWalletLedger ledger, Map<String, dynamic> s, {BigInt? amount, BigInt? fee, List<int>? positions}) => qrBuildSpend(
        ledger: ledger,
        to: to,
        amount: amount ?? BigInt.parse(s['amount'] as String),
        fee: fee ?? BigInt.parse(s['fee'] as String),
        book: book,
        positions: positions ?? (s['positions'] as List).cast<int>(),
        random: randomOf(s),
      );

  for (final s in spends) {
    test('${s['name']}: the wallet builds the bytes the chain\'s builder builds', () {
      final ledger = read(blocks);
      final made = build(ledger, s);
      expect(qrHexOf(made.anchor), s['anchor']);
      expect([for (final n in made.nfs) qrHexOf(n)], s['nfs']);
      expect([for (final c in made.cms) qrHexOf(c)], s['cms']);
      expect(qrHexOf(made.core), s['core']);
      expect([for (final c in made.cts) qrHexOf(c)], s['cts']);
      expect(qrHexOf(made.digest), s['digest']);
      expect(jsonDecode(jsonEncode(made.circuit)), s['circuit'], reason: 'the prover input file');
      expect(qrHexOf(made.item(_b(s['fakeProof']))), s['item']);
    }, skip: skip);
  }

  test('with no notes named the wallet picks its own: one coin when one is enough, both when it takes both', () {
    final ledger = read(blocks);
    final coins = (v['coins'] as List).cast<Map<String, dynamic>>();
    final small = BigInt.parse(coins[0]['value'] as String);
    final big = BigInt.parse(coins[1]['value'] as String);
    expect(ledger.spendable, small + big);
    QrBuiltSpend pick(BigInt amount) => qrBuildSpend(ledger: ledger, to: to, amount: amount, fee: BigInt.from(100), book: book);
    expect(pick(small ~/ BigInt.two).spent.map((n) => n.position), [coins[0]['position']], reason: 'the smallest coin that covers it');
    expect(pick(small).spent.map((n) => n.position), [coins[1]['position']], reason: 'the small coin cannot pay the levy too');
    expect(pick(big).spent.map((n) => n.position).toSet(), {coins[0]['position'], coins[1]['position']});
    expect(pick(small ~/ BigInt.two).change, small - small ~/ BigInt.two - BigInt.from(100));
  }, skip: skip);

  test('a send the wallet cannot pay is refused before anything is built', () {
    final ledger = read(blocks);
    final s = spends[0];
    String reason(void Function() f) {
      try {
        f();
      } on QrError catch (e) {
        return e.reason;
      }
      return 'built';
    }

    expect(reason(() => build(ledger, s, amount: ledger.spendable, positions: const [])), 'qr_spend_funds', reason: 'nothing left for the levy');
    expect(reason(() => build(ledger, s, amount: BigInt.zero)), 'qr_spend_amount');
    expect(reason(() => build(ledger, s, fee: BigInt.zero)), 'qr_spend_fee');
    expect(reason(() => build(ledger, s, positions: const [999999])), 'qr_spend_note', reason: 'not a note of this wallet');
    // A note no anchor holds yet cannot be proved: a wallet that has read only to the claim.
    final early = read(blocks.sublist(0, blocks.length - 12));
    expect(reason(() => build(early, s)), anyOf('qr_spend_note', 'qr_spend_unanchored', 'qr_spend_no_anchor'));
  }, skip: skip);

  test('once the send is mined the coin is spent and the change is the wallet\'s; a saved wallet can still send', () {
    final ledger = read(blocks);
    final first = build(ledger, spends[0]);
    read(after, onto: ledger);
    expect(ledger.notes.firstWhere((n) => n.position == first.spent.single.position).spentAt, isNotNull);
    expect(ledger.spendable, BigInt.parse(v['afterSpendable'] as String));
    // The anchor frontiers are part of the saved wallet: read back, it builds the same send.
    final saved = jsonDecode(jsonEncode(read(blocks).snapshot().toJson()));
    final again = QrWalletLedger(keys: QrWalletKeys.fromSeed(_b(v['seed'])), codes: QrPrivateCodes.fresh(birth: 0))
      ..restore(QrLedgerSnapshot.fromJson(saved, QrWalletKeys.fromSeed(_b(v['seed']))));
    expect(qrHexOf(build(again, spends[1]).core), spends[1]['core']);
  }, skip: skip);
}
