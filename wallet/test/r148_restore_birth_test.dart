// R148 red (paper section 9 "One wallet, three names" and "Light sync").
//
// Restore asks for the birth height when the user knows it. Birth is a block
// height, never a date. If the user does not know it, the scan starts at the
// beginning of the chain. Restore also asks whether the wallet has mined; a
// yes means the wallet looks for mining credit locally. The node is told
// neither answer.
//
// Red today: wallet/lib/shear_light_sync.dart does not exist, and restore
// asks only for a shewall.bin and its password (main.dart _importShewall,
// shear_cli.dart _restore).
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_light_sync.dart';

void main() {
  test('the birth answer is a block height', () {
    expect(parseBirthHeight('120345'), 120345);
    expect(parseBirthHeight(' 961 '), 961);
    expect(parseBirthHeight('1'), 1);
  });

  test('an empty answer means unknown: the scan starts at the chain start', () {
    expect(parseBirthHeight(''), isNull);
    expect(parseBirthHeight('   '), isNull);
    expect(const RestoreAnswers(birthHeight: null, hasMined: false).scanStartIsChainStart, isTrue);
  });

  test('a date is refused, never turned into a height', () {
    for (final date in ['2026-11-01', '01/11/2026', '1 Nov 2026', 'Nov 2026', '2026-11-01T00:00:00Z', '1.11.2026']) {
      expect(() => parseBirthHeight(date), throwsFormatException, reason: date);
    }
  });

  test('a height below 1 or a non-number is refused', () {
    for (final bad in ['0', '-5', '12.5', 'abc', '1e6', '0x10']) {
      expect(() => parseBirthHeight(bad), throwsFormatException, reason: bad);
    }
  });

  test('restore asks two questions: the birth height (a block height, not a date) and whether the wallet has mined', () {
    expect(kRestoreBirthPrompt.toLowerCase(), contains('block height'));
    expect(RegExp(r'\bdates?\b').hasMatch(kRestoreBirthPrompt.toLowerCase()), isFalse, reason: 'birth is a height, never a date');
    expect(kRestoreBirthPrompt.toLowerCase(), contains('blank'), reason: 'the user may not know it');
    expect(kRestoreMinedPrompt.toLowerCase(), contains('mined'));
    const yes = RestoreAnswers(birthHeight: 961, hasMined: true);
    expect(yes.birthHeight, 961);
    expect(yes.hasMined, isTrue);
    expect(yes.scanStartIsChainStart, isFalse);
  });
}
