import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_cli.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_mine_base.dart';

// R01a D2 at the CLI: `shear dest` prints the wallet's dedicated mining dest
// (a one-time dest, never the home dest) and, with --json, the mining-base
// certificate to hand ShearK-Miner (--mine-base) for its first payout.

Uint8List _hex(String s) {
  final out = Uint8List(s.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(s.substring(2 * i, 2 * i + 2), radix: 16);
  }
  return out;
}

void main() {
  test('shear dest --json gives the mining dest, its login and its certificate for this book', () async {
    final dir = Directory.systemTemp.createTempSync('shear-cli-minedest-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final pw = File('${dir.path}/pw.txt')..writeAsStringSync('correct-horse');
    final store = '${dir.path}/session.json';
    final created = StringBuffer();
    expect(await runShearCli(['create', '--store', store, '--password-file', pw.path, '--json'], stdout: created, stderr: StringBuffer()), 0);
    final home = (jsonDecode(created.toString().trim()) as Map)['dest'] as String;

    final out = StringBuffer();
    expect(await runShearCli(['dest', '--store', store, '--password-file', pw.path, '--json'], stdout: out, stderr: StringBuffer()), 0);
    final body = jsonDecode(out.toString().trim()) as Map;
    final dest = body['dest'] as String;
    expect(isDestAddress(dest), isTrue);
    expect(dest, isNot(home), reason: 'the mining dest is a one-time dest, not the home dest');
    expect(body['login'], '$dest.worker');
    final hex = body['mineBase'] as String;
    expect(RegExp(r'^[0-9a-f]{256}$').hasMatch(hex), isTrue);
    final got = verifyMineBaseCertificate(_hex(hex), body['magic'] as String);
    expect(got, isNotNull);
    expect(got!.dest20, hash20FromAddress(dest));

    final again = StringBuffer();
    expect(await runShearCli(['dest', '--store', store, '--password-file', pw.path], stdout: again, stderr: StringBuffer()), 0);
    expect(again.toString().trim(), dest, reason: 'the plain form prints the same dest alone');
  });
}
