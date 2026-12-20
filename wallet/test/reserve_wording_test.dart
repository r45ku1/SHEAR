// Reserve wording (owner rule, 21 Nov): the Reserve is a stake claim and a
// locked return. No text the wallet shows says interest, earn, yield or
// annual. Found in combined-1120 round 8 (R1 removed the roll offer that said
// "to keep earning"; two Reserve texts still said "earn").
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_reserve.dart';

final _banned = RegExp(r'\b(interest|earn|earns|earned|earning|yield|yields|annual|annually)\b', caseSensitive: false);

/// The quoted string literals on each code line (comment lines skipped).
/// Field names the wallet never shows ('interest' as a map key) are left out.
List<String> _shownLiterals(String file) {
  final out = <String>[];
  final quoted = RegExp(r"'((?:[^'\\]|\\.)*)'|" r'"((?:[^"\\]|\\.)*)"');
  for (final raw in File(file).readAsLinesSync()) {
    final line = raw.trimLeft();
    if (line.startsWith('//')) continue;
    for (final m in quoted.allMatches(line)) {
      final text = m.group(1) ?? m.group(2) ?? '';
      if (text == 'interest') continue;
      out.add(text);
    }
  }
  return out;
}

void main() {
  test('the Reserve texts the wallet shows never say interest, earn, yield or annual', () {
    final cutoffUnit = kReserveJoinCutoffDays == 1 ? 'day' : 'days';
    final cutoffVerb = kReserveJoinCutoffDays == 1 ? 'remains' : 'remain';
    expect(kReserveCutoffDisclaimer,
        'Fewer than $kReserveJoinCutoffDays $cutoffUnit $cutoffVerb in this epoch. A lock opened before this window keeps its locked return through the end of the epoch. A new lock is not staked this epoch. Its locked return starts next epoch.');
    expect(reserveEpochStillOpenCopy(1), 'The epoch is still open. Withdraw after 1 day.');
    expect(reserveEpochStillOpenCopy(4), 'The epoch is still open. Withdraw after 4 days.');
    expect(kReserveUnlockedIdle, 'Unlocked, not staked');
    for (final text in [kReserveCutoffDisclaimer, kReserveUnlockedIdle, kReserveWithdrawAction, kReserveAccruedLabel]) {
      expect(_banned.hasMatch(text), isFalse, reason: text);
    }
    for (final file in ['lib/shear_reserve.dart', 'lib/main.dart', 'lib/shear_cli.dart']) {
      final hits = _shownLiterals(file).where(_banned.hasMatch).toList();
      expect(hits, isEmpty, reason: '$file: $hits');
    }
  });
}
