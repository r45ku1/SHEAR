// PL-14 (b): a mined share counts toward Claimable only when three things hold. The share file
// is this wallet's (the commitment is the claim tag and the secret), the chain credited that
// commitment and the credit is inside the same anchor a send uses, and no later block collected
// it. An amount is never taken from the shares file. A bad line keeps nothing from that text.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_mined_shares.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_scan.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_tree.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wire.dart';

Map<String, dynamic> _vector() {
  for (final p in ['../crypto/vectors/qr_scan.json', 'crypto/vectors/qr_scan.json']) {
    final f = File(p);
    if (f.existsSync()) return jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
  }
  throw StateError('crypto/vectors/qr_scan.json not found');
}

Uint8List _b(Object? h) {
  final s = h as String;
  final out = Uint8List(s.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(s.substring(2 * i, 2 * i + 2), radix: 16);
  }
  return out;
}

String _hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

String _line({required Uint8List secret, required Uint8List commitment}) {
  final id = Uint8List(48);
  return jsonEncode({
    's': _hex(secret),
    'commitment': _hex(commitment),
    'tier': 0,
    'id': _hex(id),
    'height': 1,
  });
}

void main() {
  test('a shares file that is not the miner record is refused whole, and a commitment that is not this wallet is refused', () {
    final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 7);
    final ledger = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 1));
    final secret = Uint8List(32)..[0] = 3;
    final tag = qrClaimKeyTag(qrClaimKeySecret(keys.sk));
    final own = _line(secret: secret, commitment: qrShareCommit(tag, secret));
    expect(qrMinedSharesFromText('$own\n').single.tier, 0);

    expect(() => qrMinedSharesFromText('$own\n{"s":"aa"}\n'), throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'mined_share')));
    expect(ledger.claimable, BigInt.zero);

    ledger.importMinedShares('$own\n');
    expect(ledger.claimable, BigInt.zero, reason: 'the chain has not credited this share');

    final lied = _line(secret: secret, commitment: Uint8List(48)..[0] = 1);
    expect(() => ledger.importMinedShares('$own\n$lied\n'), throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'mined_share')));
    final kept = ledger.snapshot();
    // The secret is kept with the share: a claim of its credit is proved with it (C-1141).
    expect(kept.toJson()['shares'], [
      {'commitment': _hex(qrShareCommit(tag, secret)), 'nullifier': _hex(qrClaimNullifier(qrClaimKeySecret(keys.sk), secret)), 'secret': _hex(secret)},
    ]);
    // Attack: a saved share whose secret is not the one that makes its commitment is refused,
    // and so is one with no secret.
    for (final breakIt in <void Function(Map<String, dynamic>)>[(m) => m['secret'] = _hex(Uint8List(32)..[0] = 4), (m) => m.remove('secret')]) {
      final j = jsonDecode(jsonEncode(kept.toJson())) as Map<String, dynamic>;
      (j['shares'] as List)[0] = () {
        final m = Map<String, dynamic>.from((j['shares'] as List).single as Map);
        breakIt(m);
        return m;
      }();
      expect(() => QrLedgerSnapshot.fromJson(j, keys), throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_state_shape')));
    }
  });

  test('a line with the secret and the commitment alone is a share too (what a pool miner keeps); anything else is refused', () {
    final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 7);
    final secret = Uint8List(32)..[0] = 5;
    final cm = qrShareCommit(qrClaimKeyTag(qrClaimKeySecret(keys.sk)), secret);
    final short = '{"s":"${_hex(secret)}","commitment":"${_hex(cm)}"}';
    expect(_hex(secret).startsWith('0'), isTrue);
    expect(_hex(cm), isNot(_hex(cm).toUpperCase()));
    final got = qrMinedSharesFromText('$short\n').single;
    expect(_hex(got.secret), _hex(secret));
    expect(_hex(got.commitment), _hex(cm));
    final ledger = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 1))..importMinedShares('$short\n');
    expect(_hex(ledger.shareSecret(cm)!), _hex(secret));
    for (final bad in [
      '{"s":"${_hex(secret)}"}',
      '{"commitment":"${_hex(cm)}"}',
      '{"s":"${_hex(secret)}","commitment":"${_hex(cm)}","tier":0}',
      '{"s":"${_hex(secret)}","commitment":"${_hex(cm)}","note":"x"}',
      '{"s":"${_hex(secret).substring(2)}","commitment":"${_hex(cm)}"}',
      // Hex in its one form (lanes C-1161, nit): no sign, no capitals.
      '{"s":"+${_hex(secret).substring(1)}","commitment":"${_hex(cm)}"}',
      '{"s":"${_hex(secret)}","commitment":"${_hex(cm).toUpperCase()}"}',
    ]) {
      expect(() => qrMinedSharesFromText('$bad\n'), throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'mined_share')), reason: bad);
    }
  });

  test('chain credits stay unclaimable until they are this wallet\'s share, and a saved ledger keeps that', () {
    final v = _vector();
    final blocks = (v['blocks'] as List).cast<Map<String, dynamic>>();
    final keys = QrWalletKeys.fromSeed(Uint8List(32)..[1] = 9);
    final ledger = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 1));
    final seen = <String>[];
    var credited = 0;
    for (final b in blocks) {
      if ((b['notes'] as List).isNotEmpty) break;
      final got = ledger.addBlock((b['height'] as int), _b(b['header']), qrWireDecode(_b(b['served'])));
      expect(got.ok, isTrue, reason: 'block ${b['height']}');
      credited += got.credits.length;
      seen.addAll((b['claimNullifiers'] as List).cast<String>());
    }
    expect(ledger.height, greaterThanOrEqualTo(9));
    expect(credited, greaterThan(0));
    expect(ledger.claimable, BigInt.zero, reason: 'those credits are not this wallet\'s shares');
    final saved = ledger.snapshot().toJson();
    expect(saved['claimNullifiers'], seen.toSet().toList()..sort());

    final secret = Uint8List(32)..[2] = 4;
    final tag = qrClaimKeyTag(qrClaimKeySecret(keys.sk));
    ledger.importMinedShares('${_line(secret: secret, commitment: qrShareCommit(tag, secret))}\n');
    expect(ledger.claimable, BigInt.zero, reason: 'a share the chain did not credit adds nothing');

    final again = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 1));
    again.restore(QrLedgerSnapshot.fromJson(ledger.snapshot().toJson(), keys));
    expect(again.claimable, ledger.claimable);
    expect(again.height, ledger.height);
    expect(again.snapshot().toJson()['claimNullifiers'], saved['claimNullifiers']);
  });

  test('the notes chain scans with the same claim tree the block names', () {
    final v = jsonDecode(File('../crypto/vectors/qr_wallet_notes.json').readAsStringSync()) as Map<String, dynamic>;
    final blocks = (v['blocks'] as List).cast<Map<String, dynamic>>();
    final tree = QrNoteTree();
    final claims = QrNoteTree();
    var credits = 0;
    for (final b in blocks) {
      final got = qrScanBlock(_b(b['header']), qrWireDecode(_b(b['served'])), tree, claims);
      expect(got.ok, isTrue, reason: 'block ${b['height']} ${got.reason}');
      credits += got.credits.length;
    }
    expect(blocks.length, greaterThan(50));
    expect(credits, greaterThan(0));
    expect(claims.size, credits);
  });
}
