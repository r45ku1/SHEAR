import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shear_wallet/shear_vote_plan.dart';
import 'package:shear_wallet/shear_vote_plan_windows.dart';

import 'support/windows_acl.dart';

/// Windows vote plan (owner card A, combined-1120): an owner-only list on
/// the folder and the file, links and junctions refused, atomic replace.
/// Windows only: every case skips elsewhere, so the wallet suite excludes
/// this file and wallet-shewall-windows.yml runs it. The cases for every
/// platform are in vote_plan_root_test.dart.
void main() {
  final plan = <String, Object?>{
    'epoch': 1,
    'openHeight': 0,
    'closeHeight': 100,
    'txs': [
      {'height': 40, 'feeInput': '22' * 32},
    ],
  };

  late Directory base;
  setUp(() {
    base = Directory.systemTemp.createTempSync('shear-vote-win-');
  });
  tearDown(() {
    // Junctions first, so a recursive delete never walks into a target.
    for (final e in base.listSync(recursive: false)) {
      if (FileSystemEntity.typeSync(e.path, followLinks: false) == FileSystemEntityType.link) {
        Link(e.path).deleteSync();
      }
    }
    if (base.existsSync()) base.deleteSync(recursive: true);
  });

  bool skipOff() {
    if (Platform.isWindows) return false;
    markTestSkipped('Windows access lists and junctions');
    return true;
  }

  test('on Windows the vote root is under local AppData, not Roaming', () {
    if (skipOff()) return;
    final root = votePlanAppRoot(r'C:\Somewhere\Shear');
    final local = Platform.environment['LOCALAPPDATA']!;
    expect(p.isWithin(local, root), isTrue, reason: root);
    final roaming = Platform.environment['APPDATA']!;
    expect(p.isWithin(roaming, root), isFalse, reason: root);
  });

  test('the plan is saved owner-only, and a replace leaves no temp file', () {
    if (skipOff()) return;
    final dir = votePlanFolder(p.join(base.path, 'wallet'));
    saveWalletVotePlan(dir, plan);
    final file = votePlanPath(dir);
    expect(loadWalletVotePlan(dir, epoch: 1), isNotNull);
    expect(windowsOwnerOnlyProblem(file, directory: false), isNull);
    expect(windowsOwnerOnlyProblem(dir, directory: true), isNull);
    expect(() => saveWalletVotePlan(dir, plan), throwsA(isA<StateError>()));
    saveWalletVotePlan(dir, {...plan, 'epoch': 2}, replace: true);
    expect(loadWalletVotePlan(dir, epoch: 2), isNotNull);
    expect(windowsOwnerOnlyProblem(file, directory: false), isNull);
    expect(Directory(dir).listSync().map((e) => p.basename(e.path)).toList(), [votePlanName]);
  });

  test('a folder another account can read is made owner-only before the plan lands', () {
    if (skipOff()) return;
    final dir = votePlanFolder(p.join(base.path, 'wallet'));
    Directory(dir).createSync(recursive: true);
    // Authenticated Users (S-1-5-11) may read it, as a shared folder would allow.
    final root = Platform.environment['SystemRoot'] ?? r'C:\Windows';
    final grant = Process.runSync('$root\\System32\\icacls.exe', [dir, '/grant', '*S-1-5-11:(OI)(CI)R']);
    expect(grant.exitCode, 0, reason: '${grant.stdout}${grant.stderr}');
    expect(windowsOwnerOnlyProblem(dir, directory: true), isNotNull);
    saveWalletVotePlan(dir, plan);
    expect(windowsOwnerOnlyProblem(dir, directory: true), isNull);
    expect(windowsOwnerOnlyProblem(votePlanPath(dir), directory: false), isNull);
  });

  test('a junction on the way to the folder is refused and nothing is written', () {
    if (skipOff()) return;
    final real = Directory(p.join(base.path, 'real'))..createSync();
    // A plain save under the real folder works (so the refusal below is the
    // junction's, not a blanket one).
    saveWalletVotePlan(votePlanFolder(p.join(real.path, 'plain')), plan);
    final hop = p.join(base.path, 'hop');
    Link(hop).createSync(real.path); // a directory junction on Windows
    expect(FileSystemEntity.typeSync(hop, followLinks: false), FileSystemEntityType.link);
    final dir = votePlanFolder(p.join(hop, 'wallet'));
    expect(
      () => saveWalletVotePlan(dir, plan),
      throwsA(isA<StateError>().having((e) => e.message, 'message', 'vote_plan_mode')),
    );
    expect(Directory(p.join(real.path, 'wallet')).existsSync(), isFalse);
  });

  test('a vote folder that is itself a junction is refused', () {
    if (skipOff()) return;
    final wallet = Directory(p.join(base.path, 'wallet'))..createSync();
    final elsewhere = Directory(p.join(base.path, 'elsewhere'))..createSync();
    saveWalletVotePlan(votePlanFolder(p.join(base.path, 'plain')), plan);
    final dir = votePlanFolder(wallet.path);
    Link(dir).createSync(elsewhere.path);
    expect(
      () => saveWalletVotePlan(dir, plan),
      throwsA(isA<StateError>().having((e) => e.message, 'message', 'vote_plan_mode')),
    );
    expect(elsewhere.listSync(), isEmpty);
    Link(dir).deleteSync();
  });

  test('a junction or folder at the plan name is refused, even with replace', () {
    if (skipOff()) return;
    final dir = votePlanFolder(p.join(base.path, 'wallet'));
    saveWalletVotePlan(dir, plan);
    File(votePlanPath(dir)).deleteSync();
    final target = Directory(p.join(base.path, 'target'))..createSync();
    Link(votePlanPath(dir)).createSync(target.path);
    expect(
      () => saveWalletVotePlan(dir, plan, replace: true),
      throwsA(isA<StateError>().having((e) => e.message, 'message', 'vote_plan_exists')),
    );
    expect(target.listSync(), isEmpty);
    Link(votePlanPath(dir)).deleteSync();
    Directory(votePlanPath(dir)).createSync();
    expect(
      () => saveWalletVotePlan(dir, plan, replace: true),
      throwsA(isA<StateError>().having((e) => e.message, 'message', 'vote_plan_exists')),
    );
  });
}
