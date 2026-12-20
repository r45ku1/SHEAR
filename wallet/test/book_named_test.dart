// r46f WH46f-1 (owner rule: every product path names its book). The withdraw
// and leaf-vote provers took the compiled book as a default argument
// (`String magic = kBookMagic`) and their callers named none, so a wallet on
// another book (regtest) bound every honest withdraw and leaf vote to
// shear-testnet-v12. The book is now a required argument on every prover and
// each product caller passes its ledger's (`ledger.bookMagic`).
//
// This file is the sweep: it reads wallet/lib as text, so it compiles against
// the code before the fix and fails there by assertion (five defaults, one
// `?? kBookMagic` in a prover and one in the follow worker, two callers that
// name no book). The behaviour red is w1_emit_withdraw_test.dart
// ("WH46f-1: a withdraw built on the regtest book binds the regtest book").
// Short lane; no prover, no node.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ledger.dart';

Map<String, String> _lib() => {
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>())
        if (f.path.endsWith('.dart')) f.path.replaceAll('\\', '/'): f.readAsStringSync(),
    };

/// Every line of wallet/lib that matches [pattern], as `path:line: text`.
List<String> _hits(RegExp pattern) {
  final out = <String>[];
  for (final e in _lib().entries) {
    final lines = const LineSplitter().convert(e.value);
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (line.trimLeft().startsWith('//')) continue;
      if (pattern.hasMatch(line)) out.add('${e.key}:${i + 1}: ${line.trim()}');
    }
  }
  return out;
}

void main() {
  test('no function in wallet/lib takes the compiled book as a default argument', () {
    // `String magic = kBookMagic,` and any other parameter defaulted to it.
    // The ledger's own pin (`String bookMagic = kBookMagic;`, a field, with
    // `;`) is the one place the build's book is named.
    final defaults = _hits(RegExp(r'\b[A-Za-z_]+\s*=\s*kBookMagic\s*[,)]'));
    expect(defaults, isEmpty, reason: 'a book parameter with a compiled default:\n${defaults.join('\n')}');
  });

  test('nothing in wallet/lib falls back to the compiled book when a book is missing', () {
    final fallbacks = _hits(RegExp(r'\?\?\s*kBookMagic\b'));
    // The CLI's own `--network` flag: the CLI refuses any other value two
    // lines on (`unsupported network`), so this names the build's pin, it is
    // not a book some caller forgot.
    final allowed = fallbacks.where((h) => h.startsWith('lib/shear_cli.dart:') && h.contains("flags['network']")).toList();
    expect(allowed, hasLength(1), reason: fallbacks.join('\n'));
    expect(fallbacks.length, 1, reason: 'a `?? kBookMagic` fallback:\n${fallbacks.join('\n')}');
  });

  test('the provers take the book as a required argument', () {
    final lib = _lib();
    final withdraw = lib['lib/shear_withdraw.dart']!;
    final vault = lib['lib/shear_vault_reward.dart']!;
    final reserve = lib['lib/shear_reserve.dart']!;
    String sig(String src, String name) {
      final at = src.indexOf(RegExp('^[A-Za-z<>?, ]+ $name\\(\\{', multiLine: true));
      expect(at, greaterThanOrEqualTo(0), reason: 'no $name({');
      return src.substring(at, src.indexOf('}) {', at));
    }

    for (final (src, name) in [
      (withdraw, 'buildProvedWithdraw'),
      (withdraw, 'proveLockFundEquality'),
      (vault, 'proveVaultLockReward'),
      (vault, 'proveLeafVote'),
      (reserve, 'vaultRewardProveInput'),
    ]) {
      expect(sig(src, name), contains('required String magic,'), reason: '$name names no default book');
    }
    expect(withdraw, isNot(contains('kBookMagic')), reason: 'shear_withdraw.dart knows no compiled book');
    expect(vault, isNot(contains('kBookMagic')), reason: 'shear_vault_reward.dart knows no compiled book');
  });

  test('the withdraw and the leaf vote are proved for the book their ledger is on', () {
    final reserve = _lib()['lib/shear_reserve.dart']!;
    final at = reserve.indexOf('final built = buildProvedWithdraw(');
    expect(at, greaterThanOrEqualTo(0));
    final call = reserve.substring(at, reserve.indexOf('if (built == null) return null;', at));
    expect(call, contains('magic: ledger.bookMagic,'), reason: 'the withdraw names its ledger\'s book');
    final vote = reserve.indexOf('await runRangeWork(_proveLeafVoteOf, <String, Object?>{');
    expect(vote, greaterThanOrEqualTo(0));
    final spec = reserve.substring(vote, reserve.indexOf('});', vote));
    expect(spec, contains("'magic': ledger.bookMagic,"), reason: 'the leaf vote names its ledger\'s book');
    final of = reserve.indexOf('_proveLeafVoteOf(Map<String, Object?> spec) => proveLeafVote(');
    expect(of, greaterThanOrEqualTo(0));
    expect(reserve.substring(of, reserve.indexOf(');', of)), contains("magic: spec['magic'] as String,"));
  });

  test('a follow spec that names no book is refused, not read as the compiled book', () async {
    await expectLater(
      creditFollowWorker(jsonEncode(<String, dynamic>{'full': false, 'chain': false, 'baseUrl': ''})),
      throwsA(isA<StateError>().having((e) => e.message, 'message', 'spend_book: no book name')),
    );
  });
}
