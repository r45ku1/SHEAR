import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'shear_admit.dart';
import 'shear_ed25519.dart';
import 'shear_identity.dart';
import 'shear_x25519.dart';

/// R01a, COINBASE_KEY=mine-base-v1 (specs/mine-base.md; crypto/mine_base.js).
///
/// A miner's first payout carries a certificate that writes
/// mineBase[dest20] = B on chain, once. It is signed by the ed25519 key the
/// mining dest20 hashes. The wallet mines to a one-time dest, so that key is
/// a one-time key and the identity spend key is never the one published.
const String kMineBaseDomain = 'shear-mine-base-v1';
const int kMineRegBytes = 128;

/// "shear-mine-base-v1" || u32le(len(name)) || name || dest20 || B.
/// Null without a name, a 20-byte dest20 or a 32-byte B. No default name.
Uint8List? mineBaseMessage(String name, Uint8List dest20, Uint8List base) {
  if (name.isEmpty || dest20.length != 20 || base.length != 32) return null;
  final nameBytes = utf8.encode(name);
  final len = Uint8List(4);
  for (var i = 0; i < 4; i++) {
    len[i] = (nameBytes.length >> (8 * i)) & 0xff;
  }
  return Uint8List.fromList([
    ...utf8.encode(kMineBaseDomain),
    ...len,
    ...nameBytes,
    ...dest20,
    ...base,
  ]);
}

/// The certificate ownerPub || B || sig for the dest20 this key hashes.
///
/// [spendSeed] is the wallet's spend seed. With [shared] the signer is the
/// one-time key of that silent dest (the dest a wallet mines to); without
/// it the signer is the spend key itself, which publishes the identity
/// spend key and is only for a dest the caller has chosen to expose.
/// [base] defaults to the seed's own admit base. Null when an input is not
/// usable or the result does not verify.
Uint8List? mineBaseCertificate({
  required Uint8List spendSeed,
  required String name,
  Uint8List? shared,
  Uint8List? base,
}) {
  if (spendSeed.length != 32 || name.isEmpty) return null;
  final b = base ?? admitBaseBytes(spendSeed);
  if (canonicalNonIdentity(b) == null) return null;
  try {
    final longTerm = ed25519PublicFromSeed(spendSeed);
    final ownerPub = shared == null ? longTerm : stealthTweakPub(longTerm, shared);
    final message = mineBaseMessage(name, destCommitFromSpendPub(ownerPub), b);
    if (message == null) return null;
    final sig = shared == null
        ? ed25519Sign(spendSeed, message)
        : stealthSign(spendSeed, shared, message);
    final entry = Uint8List.fromList([...ownerPub, ...b, ...sig]);
    return verifyMineBaseCertificate(entry, name) == null ? null : entry;
  } catch (_) {
    return null;
  }
}

/// The dest20 and B a certificate registers on this book, or null.
({Uint8List dest20, Uint8List base})? verifyMineBaseCertificate(Uint8List entry, String name) {
  if (entry.length != kMineRegBytes || name.isEmpty) return null;
  final ownerPub = Uint8List.fromList(entry.sublist(0, 32));
  final base = Uint8List.fromList(entry.sublist(32, 64));
  final sig = Uint8List.fromList(entry.sublist(64, 128));
  if (canonicalNonIdentity(base) == null) return null;
  final dest20 = destCommitFromSpendPub(ownerPub);
  final message = mineBaseMessage(name, dest20, base);
  if (message == null) return null;
  if (!ed25519Verify(ownerPub, message, sig)) return null;
  return (dest20: dest20, base: base);
}

/// D2 (Raskul: "Dedicated mining dest"): the wallet mines to a one-time dest
/// of its own payment code. Its ephemeral key is
/// SHA256("shear-mine-dest-v1" || viewKey) (the 32 view-key bytes; owner card
/// 15 Nov, "From the view key"), so the view key alone rebuilds the dest and
/// its shared secret: a watch-only wallet sees what it is paid. Spending it,
/// and its certificate, still need the spend seed; the certificate publishes
/// the one-time key, never the identity spend key. Null without a 64-hex view
/// key or a code.
const String kMineDestDomain = 'shear-mine-dest-v1';

/// SHA256("shear-receive-dest-v1" || viewKey). The first coin-ledger
/// dest. A seed-only wallet rebuilds it the same way. It is not listed
/// until the wallet allocates a receive dest.
const String kReceiveDestDomain = 'shear-receive-dest-v1';

Uint8List? _mineDestEph(String viewKey) {
  if (viewKey.length != 64 || !RegExp(r'^[0-9a-fA-F]+$').hasMatch(viewKey)) return null;
  final view = Uint8List(32);
  for (var i = 0; i < 32; i++) {
    view[i] = int.parse(viewKey.substring(2 * i, 2 * i + 2), radix: 16);
  }
  return Uint8List.fromList(sha256.convert([...utf8.encode(kMineDestDomain), ...view]).bytes);
}

SilentPay? miningPay(String paymentCode, String viewKey) {
  final eph = _mineDestEph(viewKey);
  if (eph == null || paymentCode.isEmpty) return null;
  return silentPay(paymentCode, eph);
}

Uint8List? _receiveDestEph(String viewKey) {
  if (viewKey.length != 64 || !RegExp(r'^[0-9a-fA-F]+$').hasMatch(viewKey)) return null;
  final view = Uint8List(32);
  for (var i = 0; i < 32; i++) {
    view[i] = int.parse(viewKey.substring(2 * i, 2 * i + 2), radix: 16);
  }
  return Uint8List.fromList(sha256.convert([...utf8.encode(kReceiveDestDomain), ...view]).bytes);
}

SilentPay? receiveLedgerPay(String paymentCode, String viewKey) {
  final eph = _receiveDestEph(viewKey);
  if (eph == null || paymentCode.isEmpty) return null;
  return silentPay(paymentCode, eph);
}

/// The mining dest's dest20 from the view key and the long-term spend pub
/// alone, as a watch-only wallet holds them (no admit base needed: dest20
/// hashes the one-time key only).
Uint8List? miningDest20ForWatch({required String viewKey, required Uint8List spendPub}) {
  final eph = _mineDestEph(viewKey);
  if (eph == null || spendPub.length != 32) return null;
  final scanPub = x25519PublicFromSeed(scanSeedFromView(viewKey, 0));
  final shared = x25519Shared(eph, scanPub);
  return destCommitFromSpendPub(stealthTweakPub(spendPub, shared));
}

/// The certificate for the mining dest of [paymentCode], for book [name].
Uint8List? miningCertificateFor({
  required String paymentCode,
  required String viewKey,
  required Uint8List spendSeed,
  required String name,
}) {
  if (spendSeed.length != 32) return null;
  final pay = miningPay(paymentCode, viewKey);
  if (pay == null) return null;
  final base = admitBaseFromAddress(pay.dest);
  if (base == null) return null;
  return mineBaseCertificate(spendSeed: spendSeed, name: name, shared: pay.shared, base: base);
}
