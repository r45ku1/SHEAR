// C-021 (CoS 16:20Z): Spendable is what a send can use, so every caller of the
// send planner passes the amount as exact nanos, as the Send button does.
// Owner ruling C-590 (30 Nov): the amount is whole units end to end; no
// caller has a double amount or a second wire copy of it to pass.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The argument text of each call of [name] in [src] (not its definition).
List<String> _calls(String src, String name) {
  final out = <String>[];
  var from = 0;
  while (true) {
    final at = src.indexOf(name, from);
    if (at < 0) break;
    from = at + name.length;
    final head = src.substring(at < 40 ? 0 : at - 40, at);
    if (RegExp(r'Future<[^>]*>\s*$').hasMatch(head) || RegExp(r'Future<[^>]*>>\s*$').hasMatch(head)) continue;
    var depth = 0;
    var i = at + name.length - 1;
    for (; i < src.length; i++) {
      final c = src[i];
      if (c == '(') depth++;
      if (c == ')') {
        depth--;
        if (depth == 0) break;
      }
    }
    out.add(src.substring(at, i + 1));
  }
  return out;
}

void main() {
  const names = [
    'submitContinuumSend(',
    '.sendSpendableSum(',
    '.quoteSendLevyUnits(',
    '.quoteConfirmRecipientShe(',
    'ledger.send(',
  ];
  final files = [
    ...Directory('lib').listSync().whereType<File>().where((f) => f.path.endsWith('.dart')),
    File('bin/e2e_wallet.dart'),
  ];

  test('every send and quote caller outside the tests passes exact nanos', () {
    final missing = <String>[];
    var seen = 0;
    for (final f in files) {
      final src = f.readAsStringSync();
      for (final name in names) {
        for (final call in _calls(src, name)) {
          seen++;
          if (!RegExp(r'\bnanos:').hasMatch(call) || RegExp(r'\b(amount|nanosWire):').hasMatch(call)) {
            missing.add('${f.path}: ${call.split('\n').first.trim()}');
          }
        }
      }
    }
    expect(seen, greaterThanOrEqualTo(9), reason: 'the scan reaches the callers');
    expect(missing, isEmpty, reason: 'callers that send a double SHE amount:\n${missing.join('\n')}');
  });

  test('the Send screen quotes the levy on the same exact nanos it sends', () {
    final src = File('lib/main.dart').readAsStringSync();
    final quote = _calls(src, '.quoteSendLevyUnits(');
    expect(quote, hasLength(1));
    expect(quote.single, contains('nanos: amt,'));
    expect(src, contains('final typed = parseSheDecimalToNanos(flowAmt.text.trim());'));
    expect(src, contains('final amt = typed == null ? BigInt.zero : BigInt.parse(typed);'));
  });

  test('the Reserve lock posts its pinned leaf as exact nanos', () {
    final src = File('lib/shear_reserve.dart').readAsStringSync();
    final lock = _calls(src, 'ledger.send(').where((c) => c.contains("kind: 'lock'")).toList();
    // The Spendable-funded lock and the epoch-end relock from named notes.
    expect(lock, hasLength(2));
    expect(lock.where((c) => c.contains('onlyInputs: onlyInputs,')), hasLength(1));
    for (final call in lock) {
      expect(call, contains('nanos: nanos,'));
    }
  });

  test('round 21 Supply: the sample send names its 0.25 SHE as exact nanos', () {
    final src = File('lib/main.dart').readAsStringSync();
    final sample = _calls(src, 'ledger.send(').where((c) => c.contains('local: true')).toList();
    expect(sample, hasLength(1));
    expect(sample.single, contains('nanos: BigInt.from(25000000000),'), reason: '0.25 SHE is 25000000000 nanos');
    expect(src, contains('ledger.spendableNanos(pay) > BigInt.from(25000000000)'),
        reason: 'the sample is sent only when the book covers the same nanos');
  });
}
