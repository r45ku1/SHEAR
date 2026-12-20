// Anchoring and Pending on the new chain (Technical Paper, "Anchors and timing" and "An honest
// balance"): an unspent SHE note is Spendable once the newest allowed anchor holds it; a note with
// nine confirmations that no allowed anchor holds yet is Anchoring, for at most 7 blocks; any
// other unspent note is Pending. The three never overlap and together are the wallet's unspent SHE.
// Read over the shared vector chain (crypto/vectors/qr_wallet_notes.json).
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wire.dart';

Uint8List _b(Object? h) {
  final s = h as String;
  return Uint8List.fromList(List<int>.generate(s.length ~/ 2, (i) => int.parse(s.substring(2 * i, 2 * i + 2), radix: 16)));
}

bool _same(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  final v = jsonDecode(File('../crypto/vectors/qr_wallet_notes.json').readAsStringSync()) as Map<String, dynamic>;
  final blocks = (v['blocks'] as List).cast<Map<String, dynamic>>();
  final wallets = (v['wallets'] as Map).cast<String, Map<String, dynamic>>();

  test('the paper\'s timing: nine confirmations at h + 8, provable from R(h) = 8 * ceil(h / 8) + 9', () {
    for (var h = 1; h <= 40; h++) {
      final r = 8 * ((h + 7) ~/ 8) + 9;
      // The first block that may spend the note is the first whose newest anchor is at or past h.
      var first = h + 1;
      while ((qrNewestAnchor(first) ?? -1) < h) {
        first += 1;
      }
      expect(first, r, reason: 'note at $h');
      expect(r - h, inInclusiveRange(9, 16));
    }
  });

  test('Spendable, Anchoring and Pending split the unspent SHE after every block', () {
    var sawAnchoring = false;
    var sawPending = false;
    for (final name in ['alice', 'bob', 'carol']) {
      final keys = QrWalletKeys.fromSeed(_b(wallets[name]!['seed']));
      final ledger = QrWalletLedger(keys: keys, codes: name == 'carol' ? QrPrivateCodes.restored(birth: 0) : QrPrivateCodes.fresh(birth: 0));
      final waited = <int, int>{};
      for (final b in blocks) {
        final height = b['height'] as int;
        if (name == 'alice' && height == wallets[name]!['privateAt']) ledger.codes.make(ledger.keys, height: height);
        expect(ledger.addBlock(height, _b(b['header']), qrWireDecode(_b(b['served']))).ok, isTrue);
        final anchor = qrNewestAnchor(height + 1);
        var spendable = BigInt.zero, anchoring = BigInt.zero, pending = BigInt.zero;
        for (final n in ledger.notes) {
          if (n.spentAt != null || !_same(n.asset, qrSheAsset)) continue;
          if (anchor != null && n.height <= anchor) {
            spendable += n.value;
          } else if (height - n.height + 1 >= 9) {
            anchoring += n.value;
            waited[n.position] = (waited[n.position] ?? 0) + 1;
          } else {
            pending += n.value;
          }
        }
        expect(ledger.spendable, spendable, reason: '$name block $height Spendable');
        expect(ledger.anchoring, anchoring, reason: '$name block $height Anchoring');
        expect(ledger.pending, pending, reason: '$name block $height Pending');
        sawAnchoring = sawAnchoring || anchoring > BigInt.zero;
        sawPending = sawPending || pending > BigInt.zero;
      }
      for (final e in waited.entries) {
        expect(e.value, lessThanOrEqualTo(7), reason: '$name note ${e.key} waited ${e.value} blocks for an anchor');
      }
    }
    expect(sawAnchoring, isTrue, reason: 'the vector chain has a note that waits for an anchor');
    expect(sawPending, isTrue, reason: 'the vector chain has a note short of nine confirmations');
  }, skip: skip);
}
