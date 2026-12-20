// Y4 (CA P3-1, PROT P3-1, FUX P3-5): no node or pool answer carries a
// 'claimable' figure (/api/vault/reserve sends accrued, projected, staked,
// idle and the rates), and the stake claim gate reads the chain plan
// (vaultClaimPlan), never a figure. A read host that wrote 'claimable' still
// set ReservePortal.claimableRewards: dead state a future gate could read and
// every test would pass. The wallet keeps no such figure. Source pin: the
// field and its reader are gone from lib/ and bin/.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Y4: a read host\'s claimable figure is not kept: no claimableRewards or json[\'claimable\'] in lib/ or bin/', () {
    final hits = <String>[];
    for (final dir in ['lib', 'bin']) {
      for (final f in Directory(dir).listSync(recursive: true).whereType<File>()) {
        if (!f.path.endsWith('.dart')) continue;
        final lines = f.readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          final l = lines[i];
          if (l.contains('claimableRewards') || l.contains("json['claimable']")) hits.add('${f.path}:${i + 1}: ${l.trim()}');
        }
      }
    }
    expect(hits, isEmpty, reason: hits.join('\n'));
  });
}
