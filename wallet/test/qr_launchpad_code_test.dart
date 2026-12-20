// The launchpad's code hash (R167; R09 section 2.7, C-954): the key names the SHA-384 hash of the
// launchpad's code as this wallet ships it, and the wallet shows the tab only when that hash is
// the code it holds. Made here in Dart from the repository files and held to the constant that
// wallet/tool/launchpad_code.mjs wrote: a changed file with a stale constant fails here.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_launchpad.dart';
import 'package:shear_wallet/qr/qr_launchpad_code.dart';
import 'package:shear_wallet/qr/qr_suite.dart';

List<(String, Uint8List)> _files({String Function(String)? change}) => [
      for (final f in kQrLaunchpadFiles)
        (f, Uint8List.fromList(change == null ? File('../$f').readAsBytesSync() : change(File('../$f').readAsStringSync()).codeUnits)),
    ];

void main() {
  test('the shipped hash is the hash of the launchpad files as they are', () {
    expect(kQrLaunchpadFiles, [
      'crypto/native/qr/wallet/src/launchpad.rs',
      'crypto/qr/creator_words.txt',
      'wallet/lib/qr/qr_launchpad.dart',
      'wallet/lib/qr/qr_launchpad_panel.dart',
    ]);
    expect(qrHexOf(qrVorticeCodeHash(kQrLaunchpadProgram, _files())), kQrLaunchpadCodeHash);
  });

  test('the key names the program and that hash; a Windows checkout gives the same hash', () {
    final k = qrVorticeKeyDecode(kQrLaunchpadKey);
    expect(k.program, kQrLaunchpadProgram);
    expect(qrHexOf(k.codeHash), kQrLaunchpadCodeHash);
    expect(qrVorticeKeyEncode(k.program, k.codeHash), kQrLaunchpadKey);
    final crlf = _files(change: (s) => s.replaceAll('\r\n', '\n').replaceAll('\n', '\r\n'));
    expect(qrHexOf(qrVorticeCodeHash(kQrLaunchpadProgram, crlf)), kQrLaunchpadCodeHash);
  });

  test('one character changed in the code is another hash, so the old key no longer adds it', () {
    final changed = _files(change: (s) => s.contains('VORTICE_NO_MINT') ? s.replaceFirst('VORTICE_NO_MINT', 'VORTICE_NO_MINX') : s);
    final h = qrHexOf(qrVorticeCodeHash(kQrLaunchpadProgram, changed));
    expect(h, isNot(kQrLaunchpadCodeHash));
    final other = QrShippedVortice(program: kQrLaunchpadProgram, name: 'Token launchpad', codeHash: h, mintsShe: false);
    expect(() => qrVorticeAdmit(kQrLaunchpadKey, shipped: [other]), throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'vortice_code')));
  });
}
