// LAG-6 profile: the follow step sink (debugFollowStepSink) and the
// value-proof timing switch (debugVerifyValueTiming) are for the e2e driver
// and tests only. Nothing under wallet/lib may assign either, so the product
// never times or reports its follow steps.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_note.dart';

void main() {
  test('nothing under wallet/lib assigns the follow step sink or the value-proof timing switch', () {
    final assign = RegExp(r'\b(debugFollowStepSink|debugVerifyValueTiming)\s*(\?\?=|=)(?!=)');
    final hits = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart')) continue;
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        if (!assign.hasMatch(line)) continue;
        // The two declarations themselves.
        if (line.startsWith('bool debugVerifyValueTiming = false;')) continue;
        hits.add('${f.path}:${i + 1}: ${line.trim()}');
      }
    }
    expect(hits, isEmpty, reason: 'only bin/e2e_wallet.dart and tests may set them');
    final driver = File('bin/e2e_wallet.dart').readAsStringSync();
    expect(driver, contains('debugFollowStepSink ??='));
  });

  test('both are unset by default', () {
    expect(debugFollowStepSink, isNull);
    expect(debugVerifyValueTiming, isFalse);
  });
}
