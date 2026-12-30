// What the tests' chain asks of flutter_test: a check that throws.
const bool isTrue = true;
void expect(Object? got, Object? want, {String? reason}) {
  if (got != want) throw StateError('expected $want, got $got: $reason');
}
