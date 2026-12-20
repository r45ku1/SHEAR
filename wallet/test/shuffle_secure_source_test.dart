// r46b PA46b-3: the hidden outputs of a send leave in an order drawn from a
// secure random source (PA46-3). send_shape_c708_test asks only that the
// payment's place is not always the same, which math.Random() also passes:
// anyone who learns that generator's state could tell the payment's place in
// every later send of the run. No behaviour tells the two sources apart, so
// this pins the call in its function by source text (as other wallet tests
// pin source). Mutant killed: `shuffle(math.Random())` (or a seeded one) in
// sealFlowSpendVouts.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the hidden-output shuffle in sealFlowSpendVouts draws from Random.secure', () {
    final src = File('lib/shear_ledger.dart').readAsStringSync();
    const head = 'Map<String, dynamic> sealFlowSpendVouts(';
    final at = src.indexOf(head);
    expect(at, greaterThanOrEqualTo(0), reason: 'sealFlowSpendVouts not found in lib/shear_ledger.dart');
    final end = src.indexOf('\n}\n', at);
    expect(end, greaterThan(at), reason: 'the end of sealFlowSpendVouts not found');
    final body = src.substring(at, end);
    final shuffles = RegExp(r'\.shuffle\(([^)]*\)?)\)').allMatches(body).map((m) => m.group(1)).toList();
    expect(shuffles, isNotEmpty, reason: 'sealFlowSpendVouts no longer shuffles the hidden outputs');
    expect(shuffles, everyElement('math.Random.secure()'),
        reason: 'a shuffle in sealFlowSpendVouts does not draw from Random.secure: $shuffles');
  });
}
