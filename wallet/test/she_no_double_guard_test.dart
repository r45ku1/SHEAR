// Owner ruling C-590 (30 Nov 2026): no floating-point double holds, sums or
// formats a SHE amount. This guard counts, in every lib file, the source
// forms a double SHE path is written with. The money model is whole units
// now: the forms that only a SHE double has are gone from lib, and each site
// that is left is a number that is not SHE, named below with what it is. A
// new site fails the test.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

final _forms = <String, RegExp>{
  'formatShe(': RegExp(r'\bformatShe\('),
  '/ kUnitsPerShe': RegExp(r'(?<!~)/\s*kUnitsPerShe\b'),
  '* kUnitsPerShe': RegExp(r'\*\s*kUnitsPerShe\b|\bkUnitsPerShe\s*\*'),
  // CA24-1: the scale written as a literal, not by its name.
  '/ 1e11': RegExp(r'(?<!~)/\s*(1e11|100000000000)\b'),
  '* 1e11': RegExp(r'\*\s*(1e11|100000000000)\b|\b(1e11|100000000000)\s*\*'),
  // CA25-1: a BigInt divided with `/` is a double. The divisor is a BigInt
  // made on the spot, or one of the per-SHE scales by name, in brackets or
  // not. A scale held under another local name is past any source form.
  '/ BigInt': RegExp(r'(?<!~)/\s*(\(\s*)*(BigInt\.|_perShe\b|_nanosPerShe\b|kUnitsPerSheBig\b|kBlockPotUnits\b)'),
  'toStringAsFixed(': RegExp(r'\.toStringAs(Fixed|Precision|Exponential)\('),
  'double.parse(': RegExp(r'\b(double|num)\.(tryParse|parse)\('),
  'toDouble()': RegExp(r'\.toDouble\(\)'),
  'double amount name': RegExp(
      r'\b(double|num)\??\s+(get\s+)?_?[A-Za-z0-9]*(she|amount|pot|bonus|pending|spendable|levy|owed|advisory|debit|fee|balance|total|payout|reward|stake|units|nanos)[A-Za-z0-9]*\b',
      caseSensitive: false),
  'Map<String, double>': RegExp(r'Map<\s*String\s*,\s*double\s*>'),
  'Future<double>': RegExp(r'Future<\s*double\??\s*>'),
  'tolerance 1e-9 / 1e-12': RegExp(r'\b1e-(9|12)\b'),
};

/// The forms that only a SHE double is written with. None is left in lib.
const _sheOnly = [
  'formatShe(',
  '/ kUnitsPerShe',
  '* kUnitsPerShe',
  '/ 1e11',
  '* 1e11',
  '/ BigInt',
  'Map<String, double>',
  'Future<double>',
  'tolerance 1e-9 / 1e-12',
];

/// The forms that match [line], a line of code.
List<String> _hits(String line) => [for (final e in _forms.entries) if (e.value.hasMatch(line)) e.key];

/// The count the work started from (dc84a0af and the round 24 lane fixes).
const _startTotal = 369;

/// What is left, per lib file and form: numbers that are not SHE ([_notShe]).
const _left = <String, Map<String, int>>{
  'lib/main.dart': {'toStringAsFixed(': 1},
  'lib/miner_stats.dart': {'toStringAsFixed(': 3, 'double.parse(': 1, 'toDouble()': 1},
  'lib/qr/qr_link.dart': {'toDouble()': 2},
  'lib/qr/qr_miner_stats.dart': {'toStringAsFixed(': 3},
  'lib/qr_shell.dart': {'toDouble()': 1},
  'lib/rx_vm.dart': {'toDouble()': 2},
  'lib/shear_body_scan.dart': {'toDouble()': 1},
  'lib/shear_ledger.dart': {'toStringAsFixed(': 2, 'toDouble()': 10},
  'lib/shear_levy.dart': {'double amount name': 1},
};

/// What each file's left sites are. A file in [_left] with no row here fails.
const _notShe = <String, String>{
  'lib/main.dart': 'the Reserve rate, a percentage of basis points',
  'lib/miner_stats.dart': 'a hash rate (R/s) and its text',
  'lib/qr/qr_link.dart': 'the room left in the link\'s rate limit for answers, a count',
  'lib/qr/qr_miner_stats.dart': 'a hash rate (R/s) and its text',
  'lib/qr_shell.dart': 'how far the sync has come, a share of the tip height',
  'lib/rx_vm.dart': 'the RandomX machine\'s float registers',
  'lib/shear_body_scan.dart': 'the text of a JSON number in a node body, as the node wrote it',
  'lib/shear_ledger.dart': 'a time in seconds, difficulty bits and network work bits',
  'lib/shear_levy.dart': 'levySurge: a mempool depth ratio',
};

Map<String, Map<String, int>> _count() {
  final out = <String, Map<String, int>>{};
  final files = Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')).toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  for (final f in files) {
    // Comments name these forms; only code counts.
    final code = f.readAsStringSync().replaceAll(RegExp(r'(^|\s)//.*$', multiLine: true), '');
    final row = <String, int>{};
    for (final e in _forms.entries) {
      final n = e.value.allMatches(code).length;
      if (n > 0) row[e.key] = n;
    }
    if (row.isNotEmpty) out[f.path.replaceAll('\\', '/')] = row;
  }
  return out;
}

String _literal(Map<String, Map<String, int>> t) {
  final b = StringBuffer();
  for (final file in t.keys.toList()..sort()) {
    final row = t[file]!;
    b.writeln("  '$file': {${[for (final k in _forms.keys) if (row[k] != null) "'$k': ${row[k]}"].join(', ')}},");
  }
  return b.toString();
}

int _total(Map<String, Map<String, int>> t) => t.values.fold(0, (a, row) => a + row.values.fold(0, (x, y) => x + y));

void main() {
  test('C-590: the double forms in lib are exactly the listed ones', () {
    final actual = _count();
    expect(_literal(actual), _literal(_left),
        reason: 'a double SHE site was added, or one was removed and its count not lowered. '
            'Now (total ${_total(actual)}):\n${_literal(actual)}');
  });

  test('C-590: no form that only a SHE double has is left anywhere in lib', () {
    final actual = _count();
    final found = <String>[
      for (final e in actual.entries)
        for (final form in _sheOnly)
          if (e.value[form] != null) '${e.key}: $form x${e.value[form]}',
    ];
    expect(found, isEmpty, reason: found.join('\n'));
    expect(_sheOnly.every(_forms.containsKey), isTrue);
  });

  test('CA24-1: the forms catch each way a double SHE path is written, and no whole-units form', () {
    // A line that would bring a double SHE path back, and the form that names it.
    const doubles = <String, String>{
      'final she = units / kUnitsPerShe;': '/ kUnitsPerShe',
      'final she = x / 1e11;': '/ 1e11',
      'final she = x / 100000000000;': '/ 1e11',
      'final units = (she * 1e11).round();': '* 1e11',
      'final units = 100000000000 * she;': '* 1e11',
      'final she = units / _nanosPerShe;': '/ BigInt',
      'final she = units / BigInt.from(kUnitsPerShe);': '/ BigInt',
      'final she = units / (BigInt.from(kUnitsPerShe));': '/ BigInt',
      'final she = units / ( (_perShe));': '/ BigInt',
      'final she = units / _perShe;': '/ BigInt',
      'final she = total / BigInt.from(10).pow(11);': '/ BigInt',
      'double fee = 0;': 'double amount name',
      'double balance = 0;': 'double amount name',
      'double? payoutTotal;': 'double amount name',
      'num rewardNanos = 0;': 'double amount name',
      'double get stakeUnits => 0;': 'double amount name',
      'final v = num.parse(t);': 'double.parse(',
      'final v = double.tryParse(t) ?? 0;': 'double.parse(',
      'return v.toStringAsPrecision(3);': 'toStringAsFixed(',
      'return v.toStringAsExponential(2);': 'toStringAsFixed(',
      'return v.toStringAsFixed(9);': 'toStringAsFixed(',
      'return formatShe(v);': 'formatShe(',
      'final Map<String, double> _pending = {};': 'Map<String, double>',
      'Future<double> syncSpendable() async => 0;': 'Future<double>',
      'if ((a - b).abs() < 1e-9) return;': 'tolerance 1e-9 / 1e-12',
      'final d = units.toDouble();': 'toDouble()',
    };
    for (final e in doubles.entries) {
      expect(_hits(e.key), contains(e.value), reason: 'no form catches: ${e.key}');
    }
    // Whole-units code: none of it is a double path.
    const whole = [
      'final whole = units ~/ BigInt.from(kUnitsPerShe);',
      'final whole = nanos ~/ 100000000000;',
      'final whole = v ~/ _perShe;',
      'final frac = v.remainder(_perShe);',
      'final half = units ~/ BigInt.two;',
      'final whole = units ~/ (BigInt.from(kUnitsPerShe));',
      'final mean = (a + b) / (count);',
      'const kUnitsPerShe = 100000000000; // 10^11',
      'final BigInt? units;',
      'BigInt spendableOwnedNanos(String restFrame) => _free;',
      'final int feeNanos = levyNanos(n);',
      'final Map<String, BigInt> _pending = {};',
      'Future<BigInt> syncSpendableNanos() async => _free;',
      'return sheText(units);',
    ];
    for (final line in whole) {
      expect(_hits(line), isEmpty, reason: 'a form flags whole-units code: $line');
    }
  });

  test('C-590: every site that is left is named as a number that is not SHE', () {
    expect(_left.keys.toSet(), _notShe.keys.toSet());
    expect(_total(_left), 28);
    expect(_total(_left), lessThan(_startTotal));
  });

  test('C-590: a row and the ledger state hold no double', () {
    final lib = File('lib/shear_ledger.dart').readAsStringSync();
    final row = RegExp(r'class ShearTx \{[\s\S]*?\n\}').firstMatch(lib)!.group(0)!;
    expect(RegExp(r'^\s*final (double|num)\??\s', multiLine: true).allMatches(row), isEmpty,
        reason: 'ShearTx declares a double field');
    expect(row.contains('.toDouble()'), isFalse, reason: 'ShearTx reads a double');
    expect(row.contains('final BigInt? units;'), isTrue);
    expect(row.contains('final BigInt? hashUnits;'), isTrue);
    expect(row.contains('final BigInt? potUnits;'), isTrue);
    for (final state in ['_pending', '_advisorySpendable', '_externalNanos', '_settledNodeNanos']) {
      expect(lib.contains('final Map<String, BigInt> $state = {};'), isTrue, reason: '$state is not a map of units');
    }
    expect(lib.contains('final List<({String dest, BigInt? units, int height})> _immature = [];'), isTrue);
  });

  test('C-590: the units text and the figure widget hold no double SHE form', () {
    final now = _count();
    expect(now['lib/shear_units.dart'], isNull);
    expect(now['lib/she_figure.dart'], isNull);
  });
}
