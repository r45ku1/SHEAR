// The wallet quote is the built body's weight levy, raised by mempool
// fullness. Depth 0 is the weight levy. A fuller mempool raises the same
// body. The chain floor and the cap are rails, not the price.
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_levy.dart';

int _quoted(int base, int depth) {
  const den = 2048;
  const full = 3 * den;
  final used = depth < 0 ? 0 : (depth > full ? full : depth);
  final raw = ((base * (den + used)) + den - 1) ~/ den;
  final raised = raw < base ? base : raw;
  return raised > kLevyCapNanos ? kLevyCapNanos : raised;
}

void main() {
  test('the same built body pays more when the mempool is fuller', () {
    final body = <String, dynamic>{
      'kind': 'send',
      'vin': <Map<String, dynamic>>[{}],
      'pad': 'x' * 300000,
    };
    final base = levyFromWeight(flowWeight(body));
    final empty = levyNanos(0, depth: 0, tx: body);
    final full = levyNanos(0, depth: 2048, tx: body);
    final topped = levyNanos(0, depth: 9000, tx: body);
    expect(base, greaterThan(kLevyFloorUnits));
    expect(base * 4, lessThan(kLevyCapNanos));
    expect(empty, base);
    expect(empty, isNot(kLevyCapNanos));
    expect(full, _quoted(base, 2048));
    expect(full, greaterThan(empty));
    expect(full, lessThan(kLevyCapNanos));
    expect(topped, _quoted(base, 6144));
    expect(topped, levyNanos(0, depth: 6144, tx: body));
    expect(levyNanos(0, depth: 2048, tx: body), full);
  });

  test('a posted body fee rises with mempool fullness', () {
    final source = <String, dynamic>{
      'kind': 'lock',
      'pad': 'x' * 300000,
    };
    final empty = bindStableWeightFee(source);
    final full = bindStableWeightFee(source, depth: 2048);
    expect(empty, greaterThan(kLevyFloorUnits));
    expect(empty, isNot(kLevyCapNanos));
    expect(full, greaterThan(empty));
    expect(full, lessThan(kLevyCapNanos));
    expect(weightFeeCovers(full, source), isTrue);
    expect(bindStableWeightFee(source, depth: 2048), full);
  });

  test('a send quote rises with mempool fullness', () {
    final empty = estimateSendLevyUnits(inputs: 4);
    final full = estimateSendLevyUnits(inputs: 4, depth: 2048);
    expect(empty, greaterThan(kLevyFloorUnits));
    expect(empty, isNot(kLevyCapNanos));
    expect(full, greaterThan(empty));
    expect(full, lessThan(kLevyCapNanos));
    expect(estimateSendLevyUnits(inputs: 4, depth: 2048), full);
  });
}
