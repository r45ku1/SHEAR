// C-856 item 3: a birth height no block height can hold is refused with the
// birth-height refusal, never a raw number error or a crash in the draw, and
// a birth above the chain's tip draws nothing.
//
// Pure unit cases and one CLI call that is refused before anything is read.
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_cli.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_light_sync.dart';

/// 2^32. The largest span one draw can cover.
const int _two32 = 4294967296;

/// A generator that must not be asked.
class _NoDraw implements Random {
  @override
  int nextInt(int max) => throw StateError('a draw was made');

  @override
  double nextDouble() => throw StateError('a draw was made');

  @override
  bool nextBool() => throw StateError('a draw was made');
}

final _refusedFormat = throwsA(isA<FormatException>().having((e) => e.message, 'message', kBirthHeightRefusal));
final _refusedArgument = throwsA(isA<ArgumentError>().having((e) => e.message, 'message', kBirthHeightRefusal));

void main() {
  test('the largest birth height is 2^32, and it parses', () {
    expect(parseBirthHeight('$_two32'), _two32);
  });

  test('a birth height above 2^32 is refused as not a block height', () {
    expect(() => parseBirthHeight('${_two32 + 1}'), _refusedFormat);
    expect(() => parseBirthHeight('99999999999'), _refusedFormat);
    expect(() => parseBirthHeight('9223372036854775807'), _refusedFormat, reason: '2^63-1');
  });

  test('a birth height above 2^63-1 is refused the same way, not as a raw number error', () {
    expect(() => parseBirthHeight('9223372036854775808'), _refusedFormat, reason: '2^63');
    expect(() => parseBirthHeight('18446744073709551616'), _refusedFormat, reason: '2^64');
    expect(() => parseBirthHeight('1${'0' * 80}'), _refusedFormat);
  });

  test('the draw refuses a birth height above 2^32 instead of crashing in the generator', () {
    expect(() => lightScanStart(birthHeight: _two32 + 1, random: Random(1)), _refusedArgument);
    expect(() => lightScanStart(birthHeight: _two32 + 2, random: Random(1)), _refusedArgument);
    expect(() => lightScanStart(birthHeight: 9223372036854775807, random: Random(1)), _refusedArgument);
    expect(() => lightScanStart(birthHeight: 0, random: Random(1)), _refusedArgument);
    // At the limit the draw still works and stays below the birth.
    final start = lightScanStart(birthHeight: _two32, random: Random(1));
    expect(start, inInclusiveRange(kChainStartHeight, _two32 - 1));
  });

  // C-857: the ledger always draws. Whether a birth is above the chain is
  // decided at a scan boundary with a tip the node answered, never at the
  // restore and never from a sealed or partial tip.
  test('the ledger always draws a start, whatever tip it holds', () {
    // Sealed at 40 with the book at 40: no node answered that tip.
    final sealed = ShearLedger()..settleTo(40);
    expect(
      () => sealed.beginRestore(const RestoreAnswers(birthHeight: 500, hasMined: false), random: _NoDraw()),
      throwsStateError,
      reason: 'a sealed height does not decide that the birth is above the chain',
    );
    // The book tip is 40 (the pin or a walk in progress); nothing is sealed.
    final partial = ShearLedger()..noteNodeCheckedTip(40);
    expect(
      () => partial.beginRestore(const RestoreAnswers(birthHeight: 500, hasMined: false), random: _NoDraw()),
      throwsStateError,
      reason: 'a partial tip does not decide it either',
    );
  });

  test('the ledger refuses a birth above 2^32 and keeps no restore', () {
    final ledger = ShearLedger();
    expect(
      () => ledger.beginRestore(const RestoreAnswers(birthHeight: _two32 + 1, hasMined: false), random: Random(1)),
      _refusedArgument,
    );
    expect(ledger.hasRestoreScanStart, isFalse);
    expect(ledger.restoreAnswers, isNull, reason: 'a refused birth is not kept as the answer');
  });

  test('the CLI refuses an out-of-range birth height with the refusal, before anything is read', () async {
    final base = Directory('${Directory.current.path}/.dart_tool/c856_range')..createSync(recursive: true);
    final dir = await base.createTemp('run-');
    addTearDown(() => base.delete(recursive: true));
    for (final birth in ['${_two32 + 1}', '9223372036854775808', '1${'0' * 40}']) {
      final err = StringBuffer();
      final code = await runShearCli(
        ['restore', '--file', '${dir.path}/absent.bin', '--store', dir.path, '--birth-height', birth],
        stdout: StringBuffer(),
        stderr: err,
        env: const <String, String>{},
      );
      expect(code, 2, reason: birth);
      expect('$err'.trim(), kBirthHeightRefusal, reason: birth);
    }
  });
}
