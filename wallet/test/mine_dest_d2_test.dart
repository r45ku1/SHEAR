import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart' show admitBaseBytes;
import 'package:shear_wallet/shear_ed25519.dart';
import 'package:shear_wallet/shear_eip712.dart' show hexToBytes;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_mine_base.dart';
import 'package:shear_wallet/shear_view_key.dart';

// R01a D2 (Raskul: "Dedicated mining dest"): the wallet mines to a one-time
// dest of its own payment code, so the key its mining-base certificate
// publishes is a one-time key and never the identity spend key. The dest is
// derived from the seed alone, so a restored wallet mines to, and finds, the
// same dest.

const _name = 'shear-regtest';

Uint8List _seedOf(ShearIdentity id) {
  final out = Uint8List(32);
  for (var i = 0; i < 32; i++) {
    out[i] = int.parse(id.seedHex.substring(2 * i, 2 * i + 2), radix: 16);
  }
  return out;
}

ShearLedger _bound(ShearIdentity id) {
  final ledger = ShearLedger();
  ledger.bindIdentity(id);
  return ledger;
}

void main() {
  test('the mining dest is a one-time dest, not the home dest, and the same on every call', () {
    final id = createIdentity();
    final ledger = _bound(id);
    final mine = ledger.miningDest(id.address, paymentCode: id.paymentCode);
    expect(mine, isNotNull);
    expect(isDestAddress(mine!), isTrue);
    expect(mine, isNot(ledger.homeDest(id.address, paymentCode: id.paymentCode)));
    expect(ledger.miningDest(id.address, paymentCode: id.paymentCode), mine);
  });

  test('a wallet restored from the same seed gets the same mining dest and holds its key', () {
    final id = createIdentity();
    final mine = _bound(id).miningDest(id.address, paymentCode: id.paymentCode);
    final again = createIdentity(_seedOf(id));
    final restored = _bound(again);
    expect(restored.miningDest(again.address, paymentCode: again.paymentCode), mine);
    expect(restored.debugStealthSharedOf(mine!), isNotNull, reason: 'the restored wallet can spend what the dest is paid');
  });

  test('the certificate verifies for the mining dest and publishes the one-time key, not the identity spend key', () {
    final id = createIdentity();
    final ledger = _bound(id);
    final mine = ledger.miningDest(id.address, paymentCode: id.paymentCode)!;
    final cert = ledger.miningCertificate(_name, id.address, paymentCode: id.paymentCode);
    expect(cert, isNotNull);
    expect(cert!.length, kMineRegBytes);
    final got = verifyMineBaseCertificate(cert, _name);
    expect(got, isNotNull);
    expect(got!.dest20, hash20FromAddress(mine));
    expect(got.base, admitBaseFromAddress(mine));
    expect(cert.sublist(0, 32), isNot(ed25519PublicFromSeed(_seedOf(id))));
    expect(verifyMineBaseCertificate(cert, 'shear-testnet-v12'), isNull, reason: 'signed for one book only');
  });

  test('two wallets get two mining dests', () {
    final a = createIdentity();
    final b = createIdentity();
    expect(
      _bound(a).miningDest(a.address, paymentCode: a.paymentCode),
      isNot(_bound(b).miningDest(b.address, paymentCode: b.paymentCode)),
    );
  });

  // R01a lanes round 1 (WH P1, CA P1-2): the mining dest lived only in the
  // ledger that called miningDest(). bindIdentity never derived it, so a later
  // CLI run (sync, balance, send) and the app never scanned it: its coinbase
  // pays were never counted or spent. A freshly bound wallet must own it.
  test('a freshly bound wallet owns its mining dest without asking for it', () {
    final id = createIdentity();
    // createIdentity hands out the fingerprint; the dest is built from the
    // full code, which carries the admit base B (as the ledger expands it).
    final seed = _seedOf(id);
    final full = paymentCodeAtIndex(id.viewKey, ed25519PublicFromSeed(seed), 0, admitBaseBytes(seed))!;
    final pay = miningPay(full, id.viewKey);
    expect(pay, isNotNull);
    final fresh = _bound(id);
    expect(fresh.debugStealthSharedOf(pay!.dest), isNotNull,
        reason: 'the scan finds and spends what the mining dest is paid');
  });

  // A fingerprint has no admit base, so a dest built from it has no B and no
  // certificate can name it: miningPay refuses it rather than build one.
  test('miningPay refuses a fingerprint and needs the full payment code', () {
    final id = createIdentity();
    final seed = _seedOf(id);
    expect(isFullPaymentCode(id.paymentCode), isFalse, reason: 'createIdentity hands out the fingerprint');
    expect(miningPay(id.paymentCode, id.viewKey), isNull);
    expect(miningCertificateFor(paymentCode: id.paymentCode, viewKey: id.viewKey, spendSeed: seed, name: _name), isNull);
    final full = paymentCodeAtIndex(id.viewKey, ed25519PublicFromSeed(seed), 0, admitBaseBytes(seed))!;
    expect(miningPay(full, id.viewKey), isNotNull);
  });

  // R01a lanes round 2, WH N2 (owner card 15 Nov: "From the view key, now"):
  // the mining dest's ephemeral key is SHA256("shear-mine-dest-v1" ||
  // viewKey), so a watch-only wallet rebuilds the dest and sees what it is
  // paid; spending it and its certificate still need the spend seed.
  test('the mining dest is the silent pay rebuilt from the view key', () {
    final id = createIdentity();
    final seed = _seedOf(id);
    final full = paymentCodeAtIndex(id.viewKey, ed25519PublicFromSeed(seed), 0, admitBaseBytes(seed))!;
    final eph = Uint8List.fromList(
        sha256.convert([...utf8.encode('shear-mine-dest-v1'), ...hexToBytes(id.viewKey)]).bytes);
    expect(_bound(id).miningDest(id.address, paymentCode: id.paymentCode), silentDestFromCode(full, eph));
  });

  test('a watch-only wallet sees what its mining dest is paid', () {
    final id = createIdentity();
    final mine = _bound(id).miningDest(id.address, paymentCode: id.paymentCode)!;
    final stranger = createIdentity();
    final other = _bound(stranger).miningDest(stranger.address, paymentCode: stranger.paymentCode);
    final watch = importViewKey(exportViewKey(id, acknowledgeWarning: true)!);
    final chain = viewChainFromRows([
      {'height': 5, 'address': mine, 'dest': mine, 'commit': 'ab' * 32, 'kind': 'pot'},
      if (other != null) {'height': 5, 'address': other, 'dest': other, 'commit': 'cd' * 32, 'kind': 'pot'},
    ]);
    final audit = watch.audit(chain);
    expect(audit.received.length, 1, reason: "the mining dest pay, and not another wallet's");
    expect(audit.received.single.commitHex, 'ab' * 32);
  });
}
