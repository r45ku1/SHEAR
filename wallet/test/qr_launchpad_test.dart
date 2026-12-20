// The token launchpad's binding and rules in the wallet (R167; docs/qr/R09-QUILL-TOKEN-SPEC.md
// sections 2.1, 2.2, 2.4, 2.5 and 2.7). The Rust core runs in the wallet's native library, named
// in a test run with SHEAR_QR_WALLET_LIB; the shared vector crypto/vectors/qr_launchpad.json is
// made by crypto/qr/token.js. The registry here is a stand-in: the chain keeps none yet (R10).
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_bech32m.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_launchpad.dart';
import 'package:shear_wallet/qr/qr_launchpad_code.dart';
import 'package:shear_wallet/qr/qr_suite.dart';

Map<String, dynamic> _vector() {
  for (final p in ['../crypto/vectors/qr_launchpad.json', 'crypto/vectors/qr_launchpad.json']) {
    final f = File(p);
    if (f.existsSync()) return jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
  }
  throw StateError('crypto/vectors/qr_launchpad.json not found');
}

String? _fault(void Function() f) {
  try {
    f();
    return null;
  } on QrError catch (e) {
    return e.reason;
  }
}

QrCreatorSecret _secret(int k) => qrCreatorSecret(qrCreatorPhrase(Uint8List(32)..fillRange(0, 32, k)));

QrTokenEntry _entry(QrCreatorSecret s, String name, {int decimals = 2, int max = 1000, int issued = 1}) {
  final fp = qrTokenFingerprint(s, name);
  return QrTokenEntry(name: name, tag: qrTokenTag(fp, name), fingerprint: fp, decimals: decimals, max: BigInt.from(max), issued: BigInt.from(issued));
}

void main() {
  final v = _vector();

  test('the Rust core makes the shared vector: phrases, secrets, refused phrases, names, fingerprints, tags', () {
    expect(qrHexOf(qrSheAsset), v['sheAsset']);
    for (final p in (v['phrases'] as List).cast<Map<String, dynamic>>()) {
      expect(qrCreatorPhrase(qrHexBytes(p['bytes'], 32)), p['phrase']);
      expect(qrCreatorSecret(p['phrase'] as String).toHex(), p['secret']);
    }
    for (final c in (v['phraseCases'] as List).cast<Map<String, dynamic>>()) {
      expect(_fault(() => qrCreatorSecret(c['text'] as String)), c['fault'], reason: c['text'] as String);
    }
    for (final n in (v['names'] as List).cast<Map<String, dynamic>>()) {
      expect(qrTokenNameFault(n['name'] as String), n['fault'], reason: n['name'] as String);
    }
    for (final t in (v['tokens'] as List).cast<Map<String, dynamic>>()) {
      final s = QrCreatorSecret.fromHex(t['secret'] as String);
      final fp = qrTokenFingerprint(s, t['name'] as String);
      expect(qrHexOf(fp), t['fingerprint']);
      expect(qrHexOf(qrTokenTag(fp, t['name'] as String)), t['tag']);
    }
  });

  test('the creator stretch runs on a worker isolate, not the caller\'s, and gives the same secret', () async {
    final phrase = qrCreatorPhrase(Uint8List(32)..fillRange(0, 32, 3));
    final here = qrCreatorStretchesOnThisIsolate;
    final away = await qrCreatorSecretAway(phrase);
    expect(qrCreatorStretchesOnThisIsolate, here, reason: 'no stretch ran on this isolate');
    expect(away.toHex(), qrCreatorSecret(phrase).toHex());
    expect(qrCreatorStretchesOnThisIsolate, here + 1, reason: 'the count does see a stretch made here');
    await expectLater(
      qrCreatorSecretAway(phrase.split(' ').take(23).join(' ')),
      throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'phrase_words')),
    );
  });

  test('a creator secret is wiped in place and cannot be read after', () {
    final s = _secret(3);
    final held = s.bytes;
    expect(held.any((b) => b != 0), isTrue);
    s.wipe();
    expect(held.every((b) => b == 0), isTrue, reason: 'the very buffer is zeroed');
    expect(() => s.bytes, throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'creator_secret_wiped')));
  });

  test('SHE and RHO are never a token name; the maximum is 1 to 2^63 - 1; decimals 0 to 18', () {
    final s = _secret(1);
    const r = QrTokenRegistry.of([]);
    final one = BigInt.one;
    for (final name in ['SHE', 'RHO']) {
      expect(qrCreationFault(r, name: name, decimals: 0, max: one, amount: one, secret: s), 'token_name_reserved');
    }
    expect(qrCreationFault(r, name: 'she', decimals: 0, max: one, amount: one, secret: s), 'token_name');
    expect(qrCreationFault(r, name: 'TOP', decimals: 0, max: kQrTokenMaxSupply, amount: one, secret: s), isNull);
    expect(qrCreationFault(r, name: 'TOP', decimals: 0, max: kQrTokenMaxSupply + one, amount: one, secret: s), 'token_max');
    expect(qrCreationFault(r, name: 'TOP', decimals: 0, max: BigInt.one << 64, amount: one, secret: s), 'token_max');
    expect(qrCreationFault(r, name: 'TOP', decimals: 0, max: BigInt.zero, amount: one, secret: s), 'token_max');
    expect(qrCreationFault(r, name: 'TOP', decimals: 0, max: BigInt.from(5), amount: BigInt.from(6), secret: s), 'token_supply');
    expect(qrCreationFault(r, name: 'TOP', decimals: 0, max: BigInt.from(5), amount: BigInt.zero, secret: s), 'token_amount');
    expect(qrCreationFault(r, name: 'TOP', decimals: 18, max: one, amount: one, secret: s), isNull);
    expect(qrCreationFault(r, name: 'TOP', decimals: 19, max: one, amount: one, secret: s), 'token_decimals');
    expect(kQrTokenMaxSupply, BigInt.parse('9223372036854775807'));
    expect(kQrLevyCapRho, BigInt.from(100000000));
  });

  test('against a registry: one name ever, only the creator issues, never past the maximum, never under SHE', () {
    final mine = _secret(4), theirs = _secret(5);
    final gold = _entry(mine, 'GOLD', max: 1000, issued: 400);
    final reg = QrTokenRegistry.of([gold, _entry(theirs, 'IRON')]);
    final one = BigInt.one;
    expect(qrCreationFault(reg, name: 'GOLD', decimals: 0, max: one, amount: one, secret: theirs), 'token_name_taken');
    expect(qrCreationFault(reg, name: 'GOLD', decimals: 0, max: one, amount: one, secret: mine), 'token_name_taken');
    expect(qrIssueFault(reg, tag: gold.tag, amount: BigInt.from(600), secret: mine), isNull);
    expect(qrIssueFault(reg, tag: gold.tag, amount: BigInt.from(601), secret: mine), 'token_supply');
    expect(qrIssueFault(reg, tag: gold.tag, amount: BigInt.one << 64, secret: mine), 'token_supply');
    expect(qrIssueFault(reg, tag: gold.tag, amount: one, secret: theirs), 'token_auth');
    expect(qrIssueFault(reg, tag: Uint8List(48), amount: one, secret: mine), 'token_unknown');
    // VORTICE_NO_MINT: no issuance under SHE's tag, whoever asks.
    expect(kQrVorticeNoMint, isTrue);
    expect(qrIssueFault(reg, tag: qrSheAsset, amount: one, secret: mine), 'asset');
    expect([for (final e in qrDiscoverTokens(reg, mine)) e.name], ['GOLD']);
    expect([for (final e in qrDiscoverTokens(reg, theirs)) e.name], ['IRON']);
  });

  test('a registry that breaks a rule is refused whole (token_registry)', () {
    final s = _secret(6);
    final good = _entry(s, 'GOLD');
    final forged = QrTokenEntry(name: 'GOLD', tag: Uint8List(48)..[0] = 1, fingerprint: good.fingerprint, decimals: 2, max: BigInt.from(10), issued: BigInt.one);
    expect(qrIssueFault(QrTokenRegistry.of([forged]), tag: forged.tag, amount: BigInt.one, secret: s), 'token_registry');
    final over = QrTokenEntry(name: 'GOLD', tag: good.tag, fingerprint: good.fingerprint, decimals: 2, max: BigInt.from(10), issued: BigInt.from(11));
    expect(qrIssueFault(QrTokenRegistry.of([over]), tag: over.tag, amount: BigInt.one, secret: s), 'token_registry');
  });

  group('the vortice key, QUILL form', () {
    test('the shipped key adds the shipped launchpad, and no shipped vortice mints SHE', () {
      final got = qrVorticeAdmit(kQrLaunchpadKey);
      expect(got.program, kQrLaunchpadProgram);
      expect(got.mintsShe, isFalse);
      expect(kQrShippedVortices.where((x) => x.mintsShe), isEmpty);
      expect(qrVorticeStillShipped(kQrLaunchpadProgram, kQrLaunchpadCodeHash), isTrue);
      expect(qrVorticeStillShipped(kQrLaunchpadProgram, '00' * 48), isFalse);
      expect(kQrLaunchpadKey.startsWith('vort1'), isTrue);
    });

    test('a key whose hash is not the code this wallet holds is refused; so is an unknown program', () {
      final k = qrVorticeKeyDecode(kQrLaunchpadKey);
      final tampered = Uint8List.fromList(k.codeHash)..[47] ^= 1;
      expect(_fault(() => qrVorticeAdmit(qrVorticeKeyEncode(k.program, tampered))), 'vortice_code');
      expect(_fault(() => qrVorticeAdmit(qrVorticeKeyEncode('shear-other-v1', k.codeHash))), 'vortice_unknown');
      // One character changed: the bech32m checksum refuses it.
      final i = kQrLaunchpadKey.length - 10;
      final swapped = kQrLaunchpadKey.substring(0, i) + (kQrLaunchpadKey[i] == 'q' ? 'p' : 'q') + kQrLaunchpadKey.substring(i + 1);
      expect(_fault(() => qrVorticeAdmit(swapped)), 'vortice_key_checksum');
      expect(_fault(() => qrVorticeAdmit(qrBech32mEncode('vort', Uint8List.fromList([2, 3, 97, 98, 99, ...k.codeHash])))), 'vortice_key_version');
      expect(_fault(() => qrVorticeAdmit(qrBech32mEncode('vort', Uint8List.fromList([1, 30, 97, 98, 99, ...k.codeHash])))), 'vortice_key_shape');
      // A vortice that would mint SHE is never added, even with the right hash.
      const minting = [QrShippedVortice(program: kQrLaunchpadProgram, name: 'x', codeHash: kQrLaunchpadCodeHash, mintsShe: true)];
      expect(_fault(() => qrVorticeAdmit(kQrLaunchpadKey, shipped: minting)), 'vortice_mint');
      expect(qrVorticeStillShipped(kQrLaunchpadProgram, kQrLaunchpadCodeHash, shipped: minting), isFalse);
    });

    test('the v12 key, which names an origin to download from, is refused', () {
      expect(_fault(() => qrVorticeAdmit('vort1.eyJ2IjoxLCJpZCI6Inh5eiIsIm9yaWdpbiI6Imh0dHBzOi8vZXhhbXBsZS5vcmcifQ')), 'vortice_old');
      expect(qrLaunchpadFaultLine('vortice_old'), contains('downloads no vortice'));
    });

    test('zero network: adding the launchpad asks no host, and its code has no way to', () async {
      var dialled = 0;
      await HttpOverrides.runZoned(() async {
        qrVorticeAdmit(kQrLaunchpadKey);
        _fault(() => qrVorticeAdmit('vort1.eyJ2IjoxfQ'));
      }, createHttpClient: (_) {
        dialled += 1;
        throw StateError('network');
      });
      expect(dialled, 0);
      for (final f in ['lib/qr/qr_launchpad.dart', 'lib/qr/qr_launchpad_panel.dart']) {
        final src = File(f).readAsStringSync();
        for (final banned in ['dart:io', 'package:http', 'HttpClient', 'Socket', 'WebSocket', 'Uri.parse']) {
          expect(src.contains(banned), isFalse, reason: '$f names $banned');
        }
      }
    });
  });

  test('token units: integers from chain to screen with the registry decimals (C-590)', () {
    expect(qrTokenUnitsText(BigInt.from(150), 2), '1.5');
    expect(qrTokenUnitsText(BigInt.from(5), 2), '0.05');
    expect(qrTokenUnitsText(BigInt.zero, 3), '0');
    expect(qrTokenUnitsText(kQrTokenMaxSupply, 18), '9.223372036854775807');
    expect(qrTokenUnitsText(BigInt.from(42), 0), '42');
    expect(qrTokenUnitsParse('1.5', 2), BigInt.from(150));
    expect(qrTokenUnitsParse('1.50', 2), BigInt.from(150));
    expect(qrTokenUnitsParse('1.505', 2), isNull, reason: 'more places than the token has');
    expect(qrTokenUnitsParse('9.223372036854775807', 18), kQrTokenMaxSupply);
    for (final bad in ['', '-1', '1e3', '1,5', '.5', ' 1 2']) {
      expect(qrTokenUnitsParse(bad, 2), isNull, reason: bad);
    }
  });
}
