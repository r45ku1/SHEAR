// The clear text of a wallet file, taken apart at the unlock without making objects of the chain's long lists. With
// 200,000 mining credits those were over a million objects, made only to be written out again as the same text, and
// every thread of the app, the screen's too, stood still while the runtime moved them about. Here the wallet's state
// stays text: whole where wallet 11.3.3 wrote it, and of an older file all but the credits is read and made lean
// (qr_state_lean.dart). The text is the one that reading and writing all of it gives, character for character
// (test/qr_state_cut_test.dart). Whatever is not written as jsonEncode writes it is not cut: it is read whole.
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'qr_state_lean.dart';
import 'qr_state_text.dart';

const _quote = 0x22, _back = 0x5c, _colon = 0x3a, _comma = 0x2c, _open = 0x7b, _close = 0x7d, _openList = 0x5b, _closeList = 0x5d;

typedef _Span = ({int from, int to});

/// jsonDecode(utf8.decode(bytes)), read in pieces: one string of the whole is one copy no thread can interrupt, and
/// the screen's waits for the end of it when the runtime wants to clear its memory.
Object? qrJsonOfBytes(Uint8List bytes) {
  Object? read;
  final into = utf8.decoder.fuse(json.decoder).startChunkedConversion(ChunkedConversionSink.withCallback((all) => read = all.single));
  for (final piece in _pieces(bytes)) {
    into.add(piece);
  }
  into.close();
  return read;
}

Iterable<Uint8List> _pieces(Uint8List b, [int step = 1 << 16]) sync* {
  for (var at = 0; at < b.length; at += step) {
    yield Uint8List.sublistView(b, at, at + step < b.length ? at + step : b.length);
  }
}

/// The fields of a wallet file's clear text, its 'qrState' a [QrStateText] in the lean form. Null when there is none,
/// or it is not to be cut: it is then read whole.
Map<String, dynamic>? qrPlainOfBytes(Uint8List clear) {
  final fields = _fields(clear, 0, clear.length);
  final state = fields?['qrState'];
  if (fields == null || state == null) return null;
  final text = _leanText(clear, state);
  if (text == null) return null;
  return {
    for (final MapEntry(:key, value: at) in fields.entries) key: key == 'qrState' ? QrStateText(text) : qrJsonOfBytes(Uint8List.sublistView(clear, at.from, at.to)),
  };
}

const _long = {'credits', 'claimNullifiers'};

/// [QrStateText.decode], the ledger's credits read a run at a time as they are asked for ([_Rows]) and not all at
/// once: with 200,000 of them the runtime moved some 80 MB of maps about, made only to be read once each, while the
/// screen's thread stood still. Whoever reads the state meets the same values and makes the same checks.
Map<String, dynamic> qrStateRead(QrStateText state) {
  if (!state.plain) return state.decode();
  final into = BytesBuilder(copy: false);
  for (final part in state.parts) {
    into.add(utf8.encode(part));
  }
  final b = into.takeBytes();
  final fields = _fields(b, 0, b.length);
  final ledger = fields?['ledger'];
  final own = ledger == null ? null : _fields(b, ledger.from, ledger.to);
  final credits = own?['credits'];
  final rows = credits == null ? null : _Rows.of(b, credits);
  if (fields == null || own == null || rows == null) return qrJsonOfBytes(b) as Map<String, dynamic>;
  Object? read(_Span at) => qrJsonOfBytes(Uint8List.sublistView(b, at.from, at.to));
  return {
    for (final MapEntry(:key, value: at) in fields.entries)
      key: key == 'ledger' ? <String, dynamic>{for (final MapEntry(:key, value: at) in own.entries) key: key == 'credits' ? rows : read(at)} : read(at),
  };
}

// A JSON list, its items read [run] at a time where they are asked for. Gone through in order, as it is, each is read
// once and none is kept.
class _Rows extends ListBase<Object?> {
  _Rows._(this._b, this._starts, this.length);
  static const int run = 256;
  final Uint8List _b;
  // Where each run begins, and behind them the end of the list.
  final List<int> _starts;
  @override
  final int length;
  int _at = -1;
  List<Object?> _kept = const [];

  /// Null when `at` is no list as jsonEncode writes it.
  static _Rows? of(Uint8List b, _Span at) {
    if (at.to - at.from < 2 || b[at.from] != _openList || b[at.to - 1] != _closeList) return null;
    final starts = <int>[], last = at.to - 1;
    var n = 0, i = at.from + 1;
    while (i < last) {
      if (n % run == 0) starts.add(i);
      final end = _valueEnd(b, i, at.to);
      if (end <= i || end > last || (end < last && b[end] != _comma) || end == last - 1) return null;
      n++;
      i = end + 1;
    }
    return _Rows._(b, starts..add(last + 1), n);
  }

  @override
  set length(int _) => throw UnsupportedError('read only');
  @override
  void operator []=(int i, Object? _) => throw UnsupportedError('read only');

  @override
  Object? operator [](int i) {
    RangeError.checkValidIndex(i, this);
    final k = i ~/ run;
    if (k != _at) {
      _kept = jsonDecode('[${utf8.decode(Uint8List.sublistView(_b, _starts[k], _starts[k + 1] - 1))}]') as List<Object?>;
      _at = k;
    }
    return _kept[i % run];
  }
}

List<String>? _leanText(Uint8List b, _Span state) {
  final fields = _fields(b, state.from, state.to);
  final ledgerAt = fields?['ledger'], snapsAt = fields?['snaps'];
  if (fields == null || ledgerAt == null || snapsAt == null) return null;
  // A kept state without its notes: this file was written lean.
  if (_has(b, snapsAt, '"noteCount":')) return _text(b, state);
  final own = _fields(b, ledgerAt.from, ledgerAt.to);
  if (own == null) return null;
  Object? read(_Span at) => qrJsonOfBytes(Uint8List.sublistView(b, at.from, at.to));
  final lean = qrLeanState({
    for (final MapEntry(:key, value: at) in fields.entries)
      key: key == 'ledger' ? {for (final e in own.entries) if (!_long.contains(e.key)) e.key: read(e.value)} : read(at),
  });
  final ledger = lean['ledger'] as Map, snaps = lean['snaps'];
  return qrTextObject([
    for (final key in fields.keys)
      (
        key,
        switch (key) {
          'ledger' => qrTextObject([for (final e in own.entries) (e.key, _long.contains(e.key) ? _text(b, e.value) : jsonEncode(ledger[e.key]))]),
          'snaps' when snaps is Map => qrTextObject([for (final e in snaps.entries) ('${e.key}', jsonEncode(e.value))]),
          _ => jsonEncode(lean[key]),
        }
      ),
  ]).toList();
}

// The text of `at`, in pieces: large ones, which the runtime puts where they stay. Small ones it moves twice, with
// every thread standing still.
List<String> _text(Uint8List b, _Span at) {
  final out = <String>[];
  final into = utf8.decoder.startChunkedConversion(StringConversionSink.fromStringSink(_Parts(out)));
  for (final piece in _pieces(Uint8List.sublistView(b, at.from, at.to), 1 << 20)) {
    into.add(piece);
  }
  into.close();
  return out;
}

class _Parts implements StringSink {
  _Parts(this._out);
  final List<String> _out;
  @override
  void write(Object? o) {
    if ('$o'.isNotEmpty) _out.add('$o');
  }

  @override
  void writeAll(Iterable<Object?> all, [String between = '']) => write(all.join(between));
  @override
  void writeCharCode(int c) => write(String.fromCharCode(c));
  @override
  void writeln([Object? o = '']) => write('$o\n');
}

bool _has(Uint8List b, _Span at, String what) {
  final w = ascii.encode(what);
  outer:
  for (var i = at.from; i + w.length <= at.to; i++) {
    for (var k = 0; k < w.length; k++) {
      if (b[i + k] != w[k]) continue outer;
    }
    return true;
  }
  return false;
}

// Where the value of each field of the object from `from` to `to` stands. Null when it is no object, a name in it
// has an escape or comes twice, or there is a space between its parts.
Map<String, _Span>? _fields(Uint8List b, int from, int to) {
  if (to - from < 2 || b[from] != _open || b[to - 1] != _close) return null;
  final out = <String, _Span>{};
  var i = from + 1;
  if (i == to - 1) return out;
  while (true) {
    if (b[i] != _quote) return null;
    final start = ++i;
    while (i < to && b[i] != _quote) {
      if (b[i] == _back || b[i] >= 0x80) return null;
      i++;
    }
    if (i + 1 >= to || b[i + 1] != _colon) return null;
    final name = ascii.decode(Uint8List.sublistView(b, start, i));
    final value = i + 2, end = _valueEnd(b, value, to);
    if (end <= value || out.containsKey(name)) return null;
    out[name] = (from: value, to: end);
    if (end == to - 1) return out;
    if (b[end] != _comma) return null;
    i = end + 1;
    if (i >= to) return null;
  }
}

// The end of the value at `at`: the comma or the closing bracket after it. -1 when there is none before `to`.
int _valueEnd(Uint8List b, int at, int to) {
  var deep = 0;
  for (var i = at; i < to; i++) {
    final c = b[i];
    if (c == _quote) {
      for (i++; i < to && b[i] != _quote; i++) {
        if (b[i] == _back) i++;
      }
    } else if (c == _open || c == _openList) {
      deep++;
    } else if (c == _close || c == _closeList) {
      if (deep == 0) return i;
      deep--;
    } else if (c == _comma && deep == 0) {
      return i;
    } else if (c <= 0x20) {
      return -1;
    }
  }
  return -1;
}
