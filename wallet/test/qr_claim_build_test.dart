// A claim of mined credit as the wallet builds it (order C-1141), against the shared vector made
// with the chain's builder kit (crypto/vectors/qr_wallet_claim.mjs). The wallet reads the
// vector's chain and the miner's shares file, and with the vector's fixed random values its
// builder must make the same anchor, 26 nullifiers, commitment, core, ciphertext, digest, prover
// input file and wire item, byte for byte.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_claim_build.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_note_seal.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wire.dart';

Uint8List _b(Object? h) => qrHexBytes(h);

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  final v = jsonDecode(File('../crypto/vectors/qr_wallet_claim.json').readAsStringSync()) as Map<String, dynamic>;
  final blocks = (v['blocks'] as List).cast<Map<String, dynamic>>();
  final after = (v['after'] as List).cast<Map<String, dynamic>>();
  final claims = (v['claims'] as List).cast<Map<String, dynamic>>();
  final book = _b(v['book']);
  QrWalletKeys keys() => QrWalletKeys.fromSeed(_b(v['seed']));

  QrWalletLedger read(List<Map<String, dynamic>> upTo, {QrWalletLedger? onto, bool shares = true}) {
    final ledger = onto ?? QrWalletLedger(keys: keys(), codes: QrPrivateCodes.fresh(birth: 0));
    for (final b in upTo) {
      expect(ledger.addBlock(b['height'] as int, _b(b['header']), qrWireDecode(_b(b['served']))).ok, isTrue);
    }
    if (shares) ledger.importMinedShares(v['sharesText'] as String);
    return ledger;
  }

  QrClaimRandom randomOf(Map<String, dynamic> c) {
    final s = c['seal'] as Map<String, dynamic>;
    return QrClaimRandom(blind: _b(c['blind']), seal: QrSealRandom(_b(s['eph']), _b(s['m']), _b(s['salt'])));
  }

  QrBuiltClaim build(QrWalletLedger ledger, Map<String, dynamic> c, {BigInt? fee, List<int>? positions}) => qrBuildClaim(
        ledger: ledger,
        fee: fee ?? BigInt.parse(c['fee'] as String),
        book: book,
        positions: positions ?? (c['positions'] as List).cast<int>(),
        random: randomOf(c),
      );

  String reason(void Function() f) {
    try {
      f();
    } on QrError catch (e) {
      return e.reason;
    }
    return 'built';
  }

  for (final c in claims) {
    test('${c['name']}: the wallet builds the bytes the chain\'s builder builds', () {
      final made = build(read(blocks), c);
      expect(qrHexOf(made.anchor), c['anchor']);
      expect(made.nfs.length, 26);
      expect([for (final n in made.nfs) qrHexOf(n)], c['nfs']);
      expect(qrHexOf(made.cm), c['cm']);
      expect(made.value, BigInt.parse(c['value'] as String));
      expect(qrHexOf(made.core), c['core']);
      expect(qrHexOf(made.ct), c['ct']);
      expect(qrHexOf(made.digest), c['digest']);
      expect(jsonDecode(jsonEncode(made.circuit)), c['circuit'], reason: 'the prover input file');
      expect(qrHexOf(made.item(_b(c['fakeProof']))), c['item']);
    }, skip: skip);
  }

  test('Claimable is the chain\'s credit for the shares in the file; with no shares named the wallet takes the oldest', () {
    final ledger = read(blocks);
    expect(ledger.claimable, BigInt.parse(v['claimable'] as String));
    final held = ledger.claimableShares;
    final made = qrBuildClaim(ledger: ledger, fee: BigInt.from(10), book: book);
    final want = held.take(26).toList();
    expect([for (final s in made.claimed) s.position], [for (final s in want) s.position]);
    expect(made.value, want.fold(BigInt.zero, (sum, s) => sum + s.amount) - BigInt.from(10));
    // Shares of a claim on its way are left out of the next one.
    final next = qrBuildClaim(ledger: ledger, fee: BigInt.from(10), book: book, exclude: {held.first.position});
    expect(next.claimed.map((s) => s.position), isNot(contains(held.first.position)));
  }, skip: skip);

  test('a claim the wallet cannot make is refused before anything is built', () {
    final ledger = read(blocks);
    final c = claims[0];
    expect(reason(() => build(ledger, c, fee: BigInt.zero)), 'qr_claim_fee');
    expect(reason(() => build(ledger, c, fee: BigInt.parse(c['value'] as String) + BigInt.from(11))), 'qr_claim_funds', reason: 'nothing left for the note');
    expect(reason(() => build(ledger, c, positions: const [999999])), 'qr_claim_share', reason: 'not a share of this wallet');
    expect(reason(() => build(ledger, c, positions: const [0, 0])), 'qr_claim_share');
    // Without the shares file the wallet knows no share of its own.
    expect(reason(() => qrBuildClaim(ledger: read(blocks, shares: false), fee: BigInt.from(10), book: book)), 'qr_claim_none');
  }, skip: skip);

  test('once the claim is mined its credit is collected and its note is the wallet\'s; a saved wallet can still claim', () {
    final ledger = read(blocks);
    read(after, onto: ledger, shares: false);
    ledger.importMinedShares(v['sharesTextAfter'] as String);
    expect(ledger.spendable, BigInt.parse(v['afterSpendable'] as String));
    expect(ledger.claimable, BigInt.parse(v['afterClaimable'] as String));
    expect(reason(() => build(ledger, claims[0])), 'qr_claim_share', reason: 'a collected share is not claimed twice');
    // The share secrets and the claim tree's anchors are part of the saved wallet.
    final saved = jsonDecode(jsonEncode(read(blocks).snapshot().toJson()));
    final again = QrWalletLedger(keys: keys(), codes: QrPrivateCodes.fresh(birth: 0))..restore(QrLedgerSnapshot.fromJson(saved, keys()));
    expect(qrHexOf(build(again, claims[1]).core), claims[1]['core']);
  }, skip: skip);
}
