// The wallet's saved state as text (11.3.3). A save used to hand the whole state to the background as maps and
// lists, which are copied on the way: on the screen's thread, for as long as the state is large. Text is not
// copied, so the state is written as pieces of text in short turns of the screen's thread and those are handed
// over. The text is the one jsonEncode gives of the same state, character for character
// (test/qr_state_text_test.dart), so the wallet file has the form it always had.
import 'dart:convert';

/// JSON text in pieces. Within one group of isolates a piece is handed over without a copy.
class QrStateText {
  const QrStateText(this.parts, [this._as]);

  /// The text of `state`, made here in one go.
  factory QrStateText.of(Map<String, dynamic> state) => QrStateText([jsonEncode(state)]);

  final List<String> parts;

  // What becomes of the state once it is read, or null for the state as it is.
  final Map<String, dynamic> Function(Map<String, dynamic> state)? _as;

  /// The same text, whose state is `as` of it: worked out where it is read, which may be another isolate.
  QrStateText read(Map<String, dynamic> Function(Map<String, dynamic> state) as) => QrStateText(parts, as);

  Map<String, dynamic> decode() {
    final state = jsonDecode(parts.join()) as Map<String, dynamic>;
    return _as?.call(state) ?? state;
  }

  /// What jsonEncode asks for when this stands in a map: the state itself.
  Object? toJson() => decode();

  /// Whether [parts] are the state's own text, to be written as they are.
  bool get plain => _as == null;
}

/// `{...}`: each field's name with its value, which is JSON text or pieces of it.
Iterable<String> qrTextObject(Iterable<(String, Object)> fields) sync* {
  var head = '{';
  for (final (name, value) in fields) {
    final start = '$head${jsonEncode(name)}:';
    head = ',';
    if (value is String) {
      yield '$start$value';
    } else {
      yield start;
      yield* value as Iterable<String>;
    }
  }
  yield head == '{' ? '{}' : '}';
}

/// `[...]` of items that are each one piece of JSON text.
Iterable<String> qrTextList(Iterable<String> items) sync* {
  var any = false;
  for (final item in items) {
    yield any ? ',' : '[';
    any = true;
    yield item;
  }
  yield any ? ']' : '[]';
}

/// The text of `pieces`, made in turns of about `turn`: between two of them `breath` is waited for, so a frame
/// is drawn and a block is read meanwhile. What the pieces are made of is not to change while they are made.
Future<QrStateText> qrTextInTurns(Iterable<String> pieces, {required Future<void> Function() breath, Duration turn = const Duration(milliseconds: 4)}) async {
  final parts = <String>[];
  final small = StringBuffer();
  void flush() {
    if (small.isEmpty) return;
    parts.add(small.toString());
    small.clear();
  }

  final clock = Stopwatch()..start();
  for (final piece in pieces) {
    // A long piece is kept as it is; short ones are put together.
    if (piece.length > 1 << 14) {
      flush();
      parts.add(piece);
    } else {
      small.write(piece);
      if (small.length > 1 << 16) flush();
    }
    if (clock.elapsed >= turn) {
      await breath();
      clock.reset();
    }
  }
  flush();
  return QrStateText(parts);
}

/// jsonEncode of `plain`, where a value may be a [QrStateText].
String qrJsonWithText(Map<String, dynamic> plain) =>
    plain.values.any((v) => v is QrStateText) ? qrJsonPieces(plain).join() : jsonEncode(plain);

/// [qrJsonWithText] in pieces.
List<String> qrJsonPieces(Map<String, dynamic> plain) => qrTextObject([
      for (final e in plain.entries)
        (e.key, switch (e.value) { final QrStateText v when v.plain => v.parts, final v => jsonEncode(v) }),
    ]).toList();
