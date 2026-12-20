// R148 red, CLI surface (paper section 9 "One wallet, three names").
//
// `shear restore` asks for the birth height as a block height (blank or
// absent: the chain start) and whether the wallet has mined. A date is
// refused with a reason; it is never turned into a height.
//
// Red today: `shear restore` takes only --file, --store and --password-file
// (shear_cli.dart _restore and its help text).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_cli.dart';

void main() {
  test('restore help names the birth height (a block height) and the mined question', () async {
    final out = StringBuffer();
    final code = await runShearCli(['restore', '--help'], stdout: out, stderr: StringBuffer());
    expect(code, 0);
    final text = out.toString();
    expect(text, contains('--birth-height'));
    expect(text.toLowerCase(), contains('block height'));
    expect(text, contains('--mined'));
    expect(RegExp(r'\bdates?\b').hasMatch(text.toLowerCase()), isFalse, reason: 'birth is a height, never a date');
  });

  test('a date given as the birth height is refused before anything is read', () async {
    // Inside the package, never the system temp (no /tmp writes on test hosts).
    final base = Directory('${Directory.current.path}/.dart_tool/r148_cli')..createSync(recursive: true);
    final dir = await base.createTemp('run-');
    addTearDown(() => base.delete(recursive: true));
    final err = StringBuffer();
    final code = await runShearCli(
      ['restore', '--file', '${dir.path}/absent.bin', '--store', dir.path, '--birth-height', '2026-11-01'],
      stdout: StringBuffer(),
      stderr: err,
      env: const <String, String>{},
    );
    expect(code, 2);
    expect(err.toString().toLowerCase(), contains('birth height'));
    expect(err.toString().toLowerCase(), contains('block height'));
  });
}
