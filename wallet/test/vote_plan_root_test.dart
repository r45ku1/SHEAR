import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shear_wallet/shear_vote_plan_windows.dart';

/// Where the vote plan lives (owner card A, combined-1120), on every
/// platform: each wallet store gets its own root, and both callers place
/// the plan through it. The Windows access-list cases are in
/// vote_plan_windows_test.dart, which runs on the Windows runner.
void main() {
  test('each wallet store has its own vote root under local AppData', () {
    const local = r'C:\Users\a\AppData\Local';
    final one = windowsVotePlanRoot(localAppData: local, storeParent: r'C:\Users\a\AppData\Roaming\Shear');
    expect(one, startsWith(r'C:\Users\a\AppData\Local\Shear\wallets\'));
    expect(p.windows.basename(one), matches(RegExp(r'^[0-9a-f]{16}$')));
    // Windows paths ignore case, and a trailing separator is the same folder.
    expect(windowsVotePlanRoot(localAppData: local, storeParent: r'c:\users\a\appdata\roaming\shear\'), one);
    expect(windowsVotePlanRoot(localAppData: local, storeParent: r'D:\wallets\second'), isNot(one));
  });

  test('both vote callers place the plan through votePlanAppRoot', () {
    for (final f in ['lib/main.dart', 'lib/shear_cli.dart']) {
      final src = File(f).readAsStringSync();
      expect(src.contains('planDir: votePlanFolder(votePlanAppRoot(session.store.parent.path))'), isTrue, reason: f);
      expect(src.contains('planDir: votePlanFolder(session.store.parent.path)'), isFalse, reason: f);
    }
  });
}
