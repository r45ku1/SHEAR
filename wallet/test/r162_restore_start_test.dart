// R162 red (paper section 9 "Light sync"; owner C-531, 26 Nov 2026).
//
// When the birth height is known, the download starts a uniformly random
// distance below it, never below genesis and never a fixed public constant
// (a constant would let the node infer the birth height). When the birth
// height is unknown, the scan starts at the chain start (R148's rule), with
// no invented offset. This row picks the start height only.
//
// Red today: wallet/lib/shear_light_sync.dart does not exist.
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_light_sync.dart';

void main() {
  test('an unknown birth height starts at the chain start, with no offset', () {
    expect(kChainStartHeight, 1, reason: 'height 1 is the chain\'s first block (genesis)');
    for (var seed = 0; seed < 50; seed++) {
      expect(lightScanStart(birthHeight: null, random: Random(seed)), kChainStartHeight);
    }
  });

  test('a known birth height starts strictly below it and never below genesis', () {
    for (final birth in [2, 3, 10, 961, 5000, 400000]) {
      for (var seed = 0; seed < 200; seed++) {
        final s = lightScanStart(birthHeight: birth, random: Random(seed));
        expect(s, greaterThanOrEqualTo(kChainStartHeight), reason: 'birth $birth seed $seed');
        expect(s, lessThan(birth), reason: 'the first requested height is below the birth height');
      }
    }
  });

  test('a birth at genesis cannot go lower and starts at genesis', () {
    expect(lightScanStart(birthHeight: 1, random: Random(1)), 1);
  });

  test('the distance is random, not a constant: it is uniform over every height below the birth', () {
    const birth = 5001; // starts 1..5000
    const draws = 4000;
    final seen = <int>{};
    final quarters = List<int>.filled(4, 0);
    for (var seed = 0; seed < draws; seed++) {
      final s = lightScanStart(birthHeight: birth, random: Random(seed));
      seen.add(s);
      quarters[((s - 1) * 4) ~/ (birth - 1)]++;
    }
    expect(seen.length, greaterThan(draws ~/ 2), reason: 'a fixed or narrow offset would repeat');
    for (var q = 0; q < 4; q++) {
      // Expected 1000 each; the binomial sd is about 27, so 850..1150 is over 5 sd.
      expect(quarters[q], inInclusiveRange(850, 1150), reason: 'quarter $q of the heights below the birth');
    }
  });

  test('without a supplied generator, two restores of the same birth height ask from different starts', () {
    final starts = {for (var i = 0; i < 64; i++) lightScanStart(birthHeight: 400000)};
    expect(starts.length, greaterThan(1));
  });

  test('the default generator is the secure one (a seeded or plain Random would be guessable)', () {
    // Behaviour cannot tell Random() from Random.secure(); the source can.
    final src = File('lib/shear_light_sync.dart').readAsStringSync();
    expect(src, contains('Random.secure()'));
    expect(RegExp(r'Random\(\s*\d*\s*\)').hasMatch(src.replaceAll('Random.secure()', '')), isFalse,
        reason: 'no plain or seeded Random in the module');
  });

  test('a birth height below 1 is refused, not clamped into a guess', () {
    expect(() => lightScanStart(birthHeight: 0, random: Random(1)), throwsArgumentError);
    expect(() => lightScanStart(birthHeight: -5, random: Random(1)), throwsArgumentError);
  });
}
