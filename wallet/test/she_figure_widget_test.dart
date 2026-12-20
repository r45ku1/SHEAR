// Owner ruling C-590 and its layout card (30 Nov 2026): the GUI draws a SHE
// figure with its last two decimals at 70% of the figure's font size, on the
// same baseline. The small font changes the look only: the widget's text, and
// what a copy takes, is the full exact figure. Unknown units draw a dash.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/she_figure.dart';
import 'package:shear_wallet/shear_ctf_cli.dart' show ctfMemoLine;
import 'package:shear_wallet/shear_units.dart';

Widget _host(Widget child) => MaterialApp(home: Scaffold(body: Center(child: child)));

Finder _rich() => find.descendant(of: find.byKey(const Key('fig')), matching: find.byType(RichText));

/// The leaf spans of the line, in order, each with its own font size.
List<({String text, double? size})> _leaves(WidgetTester tester) {
  final out = <({String text, double? size})>[];
  tester.widget<RichText>(_rich()).text.visitChildren((span) {
    if (span is TextSpan && span.text != null) out.add((text: span.text!, size: span.style?.fontSize));
    return true;
  });
  return out;
}

String _plain(WidgetTester tester) => tester.widget<RichText>(_rich()).text.toPlainText();

void main() {
  final units = BigInt.parse('10000000000000199');
  const key = Key('fig');

  test('every text the main GUI draws goes through SheText, and the transcripts through SelectableSheText', () {
    final gui = File('lib/main.dart').readAsStringSync();
    expect(RegExp(r'(?<![A-Za-z0-9_.])Text\(').allMatches(gui), isEmpty,
        reason: 'a bare Text in main.dart would draw a figure without its small digits');
    expect(RegExp(r'SelectableSheText\(\s*(header|_cliText),').allMatches(gui), hasLength(3));
  });

  // FUX24-1: text from outside the wallet's own wording (a memo body, a
  // vortice name a peer sent) is ForeignText, and only these lines are.
  test('the ForeignText sites in main.dart are the memo and name lines, and no other', () {
    final gui = File('lib/main.dart').readAsStringSync();
    final foreign = [for (final m in RegExp(r'ForeignText\(\s*([^,)]+)').allMatches(gui)) m.group(1)!.trim()];
    expect(foreign, [
      // The remove-a-vortice question: one wording on the new chain (R167), one on the old.
      'widget.newChain\n'
          r"              ? 'Remove ${v.name} from this wallet? Its vortice key adds it again. The Reserve stays.'"
          '\n'
          r"              : 'Remove ${v.name} from this wallet? The programme stays at the vort1 origin. The Reserve stays.'",
      'line', // a Shearview row subtitle that carries a memo (_shearviewSubtitleLine)
      't.memoPlain!', // the new-memo body
      'qrIncomingSubtitle(row', // a waiting payment in that carries the sender's memo (_v13Shearview, C-1275)
      'qrHistorySubtitle(row', // a new-chain Shearview row subtitle that carries a memo (_v13Shearview)
      'tabs[n].name', // a vortice chip
      'cur.name', // the open vortice's name
    ]);
    expect(gui, contains(r"return (t.memoPlain?.trim() ?? '').isEmpty ? SheText(line) : ForeignText(line);"));
  });

  // FUX24-1: the one line of the wallet's own wording whose figure has no
  // " SHE" after it opts in to bare figures, and no other line does.
  test('the bareFigures sites in main.dart are the hash bonus banner, and no other', () {
    final gui = File('lib/main.dart').readAsStringSync();
    expect(RegExp(r'bareFigures: true').allMatches(gui), hasLength(1));
    expect(
        RegExp(r"""text: "Miner's HashBonus now = \$\{formatHashBonusShe\(reserve\.liveHashBonusNanos\)\}",\s*bareFigures: true,""")
            .allMatches(gui),
        hasLength(1));
  });

  // A figure is styled only with " SHE" after it, so every figure the
  // wallet words itself carries its unit; the banner above is the one that
  // does not, and it opts in.
  test('every figure built into a line of the wallet\'s wording is followed by its unit', () {
    final bare = RegExp(
        r'''\$\{(formatSheNanos|formatSheFromNanos|formatHashBonusShe|sheText|sheTextOrUnknown|formatSheSum)\([^'"\n]*?\)\}(?! SHE)''');
    final found = <String>[];
    for (final path in ['lib/main.dart', 'lib/shear_ledger.dart', 'lib/shear_reserve.dart', 'lib/shear_ctf_cli.dart']) {
      for (final m in bare.allMatches(File(path).readAsStringSync())) {
        found.add('$path: ${m.group(0)}');
      }
    }
    expect(found, [r'lib/main.dart: ${formatHashBonusShe(reserve.liveHashBonusNanos)}'], reason: found.join('\n'));
  });

  test('owner cards 30 Nov: the partial-send message and the enacted vote line name SHE figures', () {
    final gui = File('lib/main.dart').readAsStringSync();
    expect(
        gui,
        contains(r"delta ${formatSheFromNanos(reserve.enactedDelta)} SHE, "
            r"live bonus = ${formatHashBonusShe(reserve.enactedLiveBonus)} SHE/hash'"));
    final ledger = File('lib/shear_ledger.dart').readAsStringSync();
    expect(ledger, contains(r"'sent ${sheTextOrUnknown(sentNanos)} SHE of '"));
    expect(ledger, contains(r"'${sheTextOrUnknown(askedNanos)} SHE - check Activity before you send again';"));
    expect(ledger.contains('the rest was'), isFalse);
  });

  // FUX25-1: the transcript carries the row's memo on one of its lines. The
  // memo is a sender's text: a number in it is never drawn as a figure, even
  // with " SHE" after it, while the wallet's own lines keep their figures.
  test('a memo inside a transcript is not styled; the same figure outside it is', () {
    const memo = 'refund 2.50000000000 SHE to bob';
    const text = 'amount      2.50000000000 SHE\nsnippet     $memo\nspendable   7.25000000000 SHE  (Continuum)\n';
    List<String> small(TextSpan span) {
      final out = <String>[];
      span.visitChildren((s) {
        if (s is TextSpan && s.text != null && s.style?.fontSize != null) out.add(s.text!);
        return true;
      });
      return out;
    }

    final styled = sheStyledSpan(text, fontSize: 12, foreign: [ctfMemoLine(memo)]);
    expect(styled.toPlainText(), text, reason: 'the text itself never changes');
    expect(small(styled), ['00', '00'], reason: 'the amount and spendable lines, not the memo');
    final leaves = <String>[];
    styled.visitChildren((s) {
      if (s is TextSpan && s.text != null) leaves.add(s.text!);
      return true;
    });
    expect(leaves.where((l) => l.contains('refund 2.50000000000 SHE to bob')), hasLength(1),
        reason: 'the memo is one unbroken run of plain text');
    // Without the memo named, its number would be drawn as a figure.
    expect(small(sheStyledSpan(text, fontSize: 12)), ['00', '00', '00']);
    // An empty foreign text names nothing.
    expect(small(sheStyledSpan(text, fontSize: 12, foreign: const [''])), ['00', '00', '00']);
    // A memo that is itself a figure text: only its own line is plain.
    const same = 'amount      2.50000000000 SHE\nsnippet     2.50000000000 SHE\n';
    expect(small(sheStyledSpan(same, fontSize: 12, foreign: [ctfMemoLine('2.50000000000 SHE')])), ['00']);
  });

  testWidgets('the selectable transcript keeps a memo plain', (tester) async {
    const memo = 'pay 12.34567890123 SHE';
    const text = 'amount      1.50000000000 SHE\nsnippet     $memo\n';
    await tester.pumpWidget(
        _host(SelectableSheText(text, foreign: [ctfMemoLine(memo)], style: const TextStyle(fontSize: 10))));
    final field = tester.widget<SelectableText>(find.byType(SelectableText));
    expect(field.textSpan!.toPlainText(), text);
    final sizes = <String>[];
    field.textSpan!.visitChildren((s) {
      if (s is TextSpan && s.text != null && s.style?.fontSize != null) sizes.add(s.text!);
      return true;
    });
    expect(sizes, ['00']);
  });

  test('the GUI names the memos of the transcripts it draws as foreign text', () {
    final gui = File('lib/main.dart').readAsStringSync();
    expect(RegExp(r'SelectableSheText\(\s*_cliText,\s*foreign: _cliForeign,').allMatches(gui), hasLength(2));
    expect(gui, contains("if ((t.memoPlain ?? '').isNotEmpty) ctfMemoLine(t.memoPlain!),"));
    expect(File('lib/shear_ctf_cli.dart').readAsStringSync(), contains('buf.writeln(ctfMemoLine(tx.memoPlain!));'));
  });

  testWidgets('a memo-like line: a number with eleven decimals and no unit is not a figure', (tester) async {
    await tester.pumpWidget(_host(const SheText('invoice 12.34567890123', key: key)));
    expect([for (final l in _leaves(tester)) l.text], ['invoice 12.34567890123']);
    expect(_leaves(tester).single.size, isNull);
  });

  testWidgets('ForeignText draws no figure, even one with its unit', (tester) async {
    const line = 'pay me 12.34567890123 SHE';
    await tester.pumpWidget(_host(const ForeignText(line, key: key, style: TextStyle(fontSize: 10))));
    expect([for (final l in _leaves(tester)) l.text], [line]);
    expect(_plain(tester), line);
    expect(tester.widget<Text>(find.byKey(key)).data, line);
  });

  testWidgets('a bareFigures line styles a figure with no unit after it', (tester) async {
    const line = "Miner's HashBonus now = 0.00000000001";
    await tester.pumpWidget(_host(const SheText(line, key: key, bareFigures: true, style: TextStyle(fontSize: 10))));
    final leaves = _leaves(tester);
    expect([for (final l in leaves) l.text], ["Miner's HashBonus now = 0.000000000", '01']);
    expect([for (final l in leaves) l.size], [null, 7.0]);
    expect(_plain(tester), line);
  });

  testWidgets('a figure followed by SHE/hash is a figure', (tester) async {
    const line = 'Live hash bonus  0.00000000001 SHE/hash';
    await tester.pumpWidget(_host(const SheText(line, key: key, style: TextStyle(fontSize: 10))));
    expect([for (final l in _leaves(tester)) l.text], ['Live hash bonus  0.000000000', '01', ' SHE/hash']);
  });

  testWidgets('the last two decimals are drawn at 70% of the figure size; the rest at its own', (tester) async {
    await tester.pumpWidget(_host(SheFigure(units, key: key, style: const TextStyle(fontSize: 20))));
    final leaves = _leaves(tester);
    expect([for (final l in leaves) l.text], ['100000.000000001', '99', ' SHE']);
    expect(leaves[1].size, 20 * kSmallDigitsFontScale);
    expect(kSmallDigitsFontScale, 0.7);
    expect(leaves[0].size, isNull, reason: 'the lead digits take the figure\'s own size');
    expect(leaves[2].size, isNull);
    expect(_plain(tester), '100000.00000000199 SHE');
  });

  testWidgets('the small digits follow the surrounding text size when no style is given', (tester) async {
    await tester.pumpWidget(_host(DefaultTextStyle(
      style: const TextStyle(fontSize: 30),
      child: SheFigure(BigInt.from(150000000000), key: key, before: 'Unconfirmed  '),
    )));
    final leaves = _leaves(tester);
    expect([for (final l in leaves) l.text], ['Unconfirmed  1.500000000', '00', ' SHE']);
    expect(leaves[1].size, 30 * kSmallDigitsFontScale);
  });

  testWidgets('a whole figure has no small part', (tester) async {
    await tester.pumpWidget(_host(SheFigure(BigInt.parse('10000000000000000'), key: key)));
    expect([for (final l in _leaves(tester)) l.text], ['100000 SHE']);
    expect(_leaves(tester).single.size, isNull);
  });

  testWidgets('one line of text: the small digits sit on the figure\'s baseline', (tester) async {
    await tester.pumpWidget(_host(SheFigure(units, key: key, style: const TextStyle(fontSize: 20))));
    final rich = tester.renderObject<RenderParagraph>(_rich());
    final lead = rich.getBoxesForSelection(const TextSelection(baseOffset: 0, extentOffset: 16));
    final small = rich.getBoxesForSelection(const TextSelection(baseOffset: 16, extentOffset: 18));
    expect(lead, hasLength(1));
    expect(small, hasLength(1));
    // The test font's ascent is 0.75 of its size, so a box's baseline is its
    // top plus that: the two runs share one.
    final leadBase = lead.single.top + 20 * 0.75;
    final smallBase = small.single.top + 20 * kSmallDigitsFontScale * 0.75;
    expect(smallBase, closeTo(leadBase, 0.01), reason: 'the small digits are not on the figure\'s baseline');
    expect(small.single.top, greaterThan(lead.single.top), reason: 'the small digits are shorter, not raised');
    expect(small.single.bottom, lessThan(lead.single.bottom));
    expect(small.single.left, closeTo(lead.single.right, 0.01), reason: 'a gap between the lead and small digits');
  });

  testWidgets('unknown units draw a dash, not a figure', (tester) async {
    await tester.pumpWidget(_host(SheFigure(null, key: key, before: 'Unconfirmed  ')));
    expect(_plain(tester), 'Unconfirmed  $kSheUnknown SHE');
    expect(_plain(tester).contains(RegExp(r'\d')), isFalse);
  });

  testWidgets('a line of text: every figure in it is styled, and it is still one Text with its plain text', (tester) async {
    const line = 'Program staked  3.14159265358 SHE  ·  idle 100000 SHE  ·  fee 0.00000000001 SHE (h=1234567)';
    await tester.pumpWidget(_host(const SheText(line, key: key, style: TextStyle(fontSize: 10))));
    final leaves = _leaves(tester);
    expect([for (final l in leaves) l.text], [
      'Program staked  3.141592653',
      '58',
      ' SHE  ·  idle 100000 SHE  ·  fee 0.000000000',
      '01',
      ' SHE (h=1234567)',
    ]);
    expect([for (final l in leaves) l.size], [null, 7.0, null, 7.0, null]);
    expect(_plain(tester), line);
    // The line is one Text carrying the plain text: tests and finders read it
    // as they read any Text.
    expect(find.text(line), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(key)).data, line);
  });

  testWidgets('a number that is not a figure is left alone', (tester) async {
    // Nine decimals, twelve decimals, a version and a hash rate: none has a
    // figure's eleven decimals, even with the unit after it.
    const line = 'v1.2.3  12.50 kR/s  0.123456789 SHE  0.123456789012 SHE  1.2.34567890123 SHE';
    await tester.pumpWidget(_host(const SheText(line, key: key)));
    expect([for (final l in _leaves(tester)) l.text], [line]);
  });

  testWidgets('a copy takes the full exact figure, in plain digits', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    // A figure on its own, with no unit after it: the line opts in.
    await tester.pumpWidget(
        _host(SelectableSheText(sheText(units), style: const TextStyle(fontSize: 20), bareFigures: true)));
    final field = tester.widget<SelectableText>(find.byType(SelectableText));
    expect(field.textSpan!.toPlainText(), '100000.00000000199');
    final sizes = <double?>[];
    field.textSpan!.visitChildren((span) {
      if (span is TextSpan && span.text != null) sizes.add(span.style?.fontSize);
      return true;
    });
    expect(sizes, [null, 20 * kSmallDigitsFontScale]);
    await tester.tap(find.byType(SelectableText));
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(copied, '100000.00000000199');
    expect(copied, sheText(units));
  });
}
