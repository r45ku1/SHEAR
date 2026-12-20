// The one way the GUI draws a SHE figure (owner ruling C-590 and the layout
// card of 30 Nov 2026). The digits come from the exact units text
// ([sheText]); the last two decimals are drawn smaller on the same baseline.
// The small font changes the look only: the widget's text, and so what a
// test reads or a copy takes, is the full exact figure in plain digits.
import 'package:flutter/material.dart';

import 'shear_units.dart';

/// The small last digits are this share of the figure's own font size.
const double kSmallDigitsFontScale = 0.7;

/// A figure with a fraction as [sheText] writes it, all eleven decimals,
/// followed by its unit " SHE" (" SHE/hash" too). Other text can carry a
/// number with eleven decimals (a memo, a name, a node's error text), so a
/// number is a figure only when the unit follows it.
final RegExp _figure = RegExp(
  '(?<![\\d.])(\\d+\\.\\d{${kSheDecimals - kSheSmallDecimals}})(\\d{$kSheSmallDecimals})(?= SHE)',
);

/// Any number with eleven decimals, unit or not: only for a line of the
/// wallet's own wording that shows a figure with no " SHE" after it
/// (`bareFigures: true`).
final RegExp _bareFigure = RegExp(
  '(?<![\\d.])(\\d+\\.\\d{${kSheDecimals - kSheSmallDecimals}})(\\d{$kSheSmallDecimals})(?![\\d.])',
);

/// [text] as spans: every SHE figure in it keeps its digits, with its last
/// two decimals at [kSmallDigitsFontScale] of [fontSize]. The spans' plain
/// text is [text], unchanged. A figure is a number with eleven decimals and
/// " SHE" right after it; with [bareFigures] any number with eleven decimals
/// is one. A number inside one of the [foreign] texts (a memo carried in a
/// line the wallet words, FUX25-1) is never a figure.
TextSpan sheStyledSpan(
  String text, {
  required double fontSize,
  bool bareFigures = false,
  Iterable<String> foreign = const [],
}) {
  final skip = <({int start, int end})>[];
  for (final f in foreign) {
    if (f.isEmpty) continue;
    for (var i = text.indexOf(f); i >= 0; i = text.indexOf(f, i + f.length)) {
      skip.add((start: i, end: i + f.length));
    }
  }
  final parts = <InlineSpan>[];
  var at = 0;
  for (final m in (bareFigures ? _bareFigure : _figure).allMatches(text)) {
    if (skip.any((r) => m.start >= r.start && m.end <= r.end)) continue;
    final leadEnd = m.start + m.group(1)!.length;
    parts.add(TextSpan(text: text.substring(at, leadEnd)));
    parts.add(TextSpan(
      text: m.group(2),
      style: TextStyle(fontSize: fontSize * kSmallDigitsFontScale),
    ));
    at = m.end;
  }
  if (parts.isEmpty) return TextSpan(text: text);
  if (at < text.length) parts.add(TextSpan(text: text.substring(at)));
  return TextSpan(children: parts);
}

double _baseFontSize(BuildContext context, TextStyle? style) {
  final inherited = DefaultTextStyle.of(context).style;
  final base = style == null || style.inherit ? inherited.merge(style) : style;
  return base.fontSize ?? 14;
}

/// A [Text] whose SHE figures are drawn with small last digits. It is a
/// [Text] with the same [data], so the line reads, finds and copies as the
/// plain text it was given. [bareFigures] is for a line of the wallet's own
/// wording whose figure has no " SHE" after it (see [sheStyledSpan]).
class SheText extends Text {
  const SheText(
    super.data, {
    super.key,
    super.style,
    super.strutStyle,
    super.textAlign,
    super.textDirection,
    super.locale,
    super.softWrap,
    super.overflow,
    super.textScaler,
    super.maxLines,
    super.semanticsLabel,
    super.textWidthBasis,
    super.textHeightBehavior,
    super.selectionColor,
    this.bareFigures = false,
  });

  /// Every number with eleven decimals in this line is a figure, unit or not.
  final bool bareFigures;

  @override
  Widget build(BuildContext context) {
    return Text.rich(
      sheStyledSpan(data!, fontSize: _baseFontSize(context, style), bareFigures: bareFigures),
      style: style,
      strutStyle: strutStyle,
      textAlign: textAlign,
      textDirection: textDirection,
      locale: locale,
      softWrap: softWrap,
      overflow: overflow,
      textScaler: textScaler,
      maxLines: maxLines,
      semanticsLabel: semanticsLabel,
      textWidthBasis: textWidthBasis,
      textHeightBehavior: textHeightBehavior,
      selectionColor: selectionColor,
    ).build(context);
  }
}

/// One figure from its units: [before], the exact text of [units] (a dash
/// when the units are not known), [after].
class SheFigure extends SheText {
  SheFigure(
    BigInt? units, {
    super.key,
    String before = '',
    String after = ' SHE',
    super.style,
    super.textAlign,
    super.maxLines,
    super.overflow,
  }) : super('$before${sheTextOrUnknown(units)}$after');
}

/// [SheText] where the line can be selected and copied: the copy is the
/// plain text, every digit of each figure.
class SelectableSheText extends StatelessWidget {
  const SelectableSheText(
    this.data, {
    super.key,
    this.style,
    this.textAlign,
    this.bareFigures = false,
    this.foreign = const [],
  });

  final String data;
  final TextStyle? style;
  final TextAlign? textAlign;

  /// As [SheText.bareFigures].
  final bool bareFigures;

  /// Texts inside [data] that are not the wallet's own wording (the memos a
  /// transcript carries): no number in them is drawn as a figure.
  final Iterable<String> foreign;

  @override
  Widget build(BuildContext context) {
    return SelectableText.rich(
      sheStyledSpan(data, fontSize: _baseFontSize(context, style), bareFigures: bareFigures, foreign: foreign),
      style: style,
      textAlign: textAlign,
    );
  }
}

/// Text that does not come from the wallet's own wording: a memo body, a
/// name a user typed or a peer sent. It is a plain [Text]: no number in it is
/// drawn as a figure, whatever follows it.
class ForeignText extends Text {
  const ForeignText(
    super.data, {
    super.key,
    super.style,
    super.strutStyle,
    super.textAlign,
    super.textDirection,
    super.locale,
    super.softWrap,
    super.overflow,
    super.textScaler,
    super.maxLines,
    super.semanticsLabel,
    super.textWidthBasis,
    super.textHeightBehavior,
    super.selectionColor,
  });
}
