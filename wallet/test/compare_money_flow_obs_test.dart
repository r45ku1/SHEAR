// tool/compare_money_flow_obs.dart: the cross-platform money-flow trace check
// (owner, 6 Dec 2026). Each fault class it must name, on a made-up trace.
import 'package:flutter_test/flutter_test.dart';

import '../tool/compare_money_flow_obs.dart';

String _rec(String flow, int book, List<String> rows, {String? anchoring, String? unconfirmed, String tab = 'Continuum'}) =>
    'I/flutter: MONEY_FLOW_OBS {"ms":1,"flow":"$flow","tab":"$tab","book":$book,"scan":$book,'
    '"spendable":"Spendable 1 SHE","unconfirmed":${unconfirmed == null ? 'null' : '"$unconfirmed"'},'
    '"anchoring":${anchoring == null ? 'null' : '"$anchoring"'},"pending":null,"reserve":null,'
    '"rows":[${rows.map((r) => '"$r"').join(',')}]}';

void main() {
  test('a clean trace: confirming under 9, then anchoring with the exact blocks left', () {
    // Minted at 9: 9 deep at book 17, anchor at inclusion 25.
    final log = [
      _rec('receive', 12, ['receive@9:4:100'], unconfirmed: 'Unconfirmed 1 SHE'),
      _rec('receive', 17, ['receive@9:9:100:anchoring7'], anchoring: 'Anchoring 1 SHE'),
      _rec('receive', 23, ['receive@9:15:100:anchoring1'], anchoring: 'Anchoring 1 SHE'),
      _rec('receive', 24, []),
    ].join('\n');
    final recs = parseObs(log);
    expect(recs, hasLength(4));
    expect(traceFaults(recs), isEmpty);
  });

  test('a row 9 deep that is not anchoring is a fault (the 6 Dec Windows run)', () {
    final f = traceFaults(parseObs(_rec('receive', 17, ['receive@9:9:100'])));
    expect(f.single, contains('not anchoring'));
  });

  test('a wrong countdown is a fault', () {
    final f = traceFaults(parseObs(_rec('receive', 17, ['receive@9:9:100:anchoring8'])));
    expect(f.single, contains('the anchor is 7 away'));
  });

  test('anchoring under 9 confirmations is a fault', () {
    final f = traceFaults(parseObs(_rec('receive', 16, ['receive@9:8:100:anchoring8'])));
    expect(f.single, contains('under 9'));
  });

  test('platforms that showed the same shapes in the same order agree, whatever the heights', () {
    final a = shapes(parseObs([
      _rec('receive', 12, ['receive@9:4:100'], unconfirmed: 'U'),
      _rec('receive', 17, ['receive@9:9:100:anchoring7'], anchoring: 'A'),
    ].join('\n')));
    final b = shapes(parseObs([
      _rec('receive', 40, ['receive@40:1:100'], unconfirmed: 'U'),
      _rec('receive', 41, ['receive@40:2:100'], unconfirmed: 'U'),
      _rec('receive', 48, ['receive@40:9:100:anchoring1'], anchoring: 'A'),
    ].join('\n')));
    expect(compareShapes({'windows': a, 'android': b}), isEmpty);
  });

  test('a shape one platform shows and another never does is a difference', () {
    final a = shapes(parseObs(_rec('receive', 17, ['receive@9:9:100:anchoring7'], anchoring: 'A')));
    final b = shapes(parseObs(_rec('receive', 17, ['receive@9:9:100:anchoring7'], unconfirmed: 'U')));
    final d = compareShapes({'windows': a, 'android': b});
    expect(d, hasLength(2));
    expect(d.first, contains('windows only'));
  });

  test('a flow one platform never reached is a difference', () {
    final a = shapes(parseObs(_rec('settle', 30, [])));
    final b = shapes(parseObs(_rec('receive', 30, [])));
    expect(compareShapes({'windows': a, 'android': b}), hasLength(2));
  });
}
