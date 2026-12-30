// The clear text of a wallet file taken apart at the unlock (lib/qr/qr_state_cut.dart): what comes out is, character
// for character, what reading all of it and writing the state again gives.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_state_cut.dart';
import 'package:shear_wallet/qr/qr_state_lean.dart';
import 'package:shear_wallet/qr/qr_state_text.dart';

Uint8List _bytes(Object? plain) => utf8.encode(jsonEncode(plain));

void main() {
  Map<String, dynamic> file(String name) => jsonDecode(File('test/fixtures/qr_wallet_file_11_3_0_$name.json').readAsStringSync()) as Map<String, dynamic>;

  void same(Map<String, dynamic> plain, {String? reason}) {
    final cut = qrPlainOfBytes(_bytes(plain));
    expect(cut, isNotNull, reason: reason);
    expect(cut!.keys, plain.keys, reason: reason);
    final read = jsonDecode(jsonEncode(plain)) as Map<String, dynamic>;
    final state = cut['qrState'] as QrStateText;
    expect(state.plain, isTrue);
    expect(state.parts.join(), jsonEncode(qrLeanState(read['qrState'] as Map<String, dynamic>)), reason: reason);
    expect(jsonEncode({...cut, 'qrState': null}), jsonEncode({...read, 'qrState': null}), reason: reason);
  }

  test('the files of wallet 11.3.0, and the same files once they are lean', () {
    for (final name in ['entered', 'made', 'restored']) {
      final state = file(name);
      same({'address': 'a', 'memo': 'café "\u{1F512}\\', 'qrState': state, 'last': [1, {'x': '}]'}]}, reason: name);
      final lean = qrLeanState(file(name));
      expect(jsonEncode(lean), isNot(jsonEncode(state)), reason: 'there is something to leave out');
      same({'qrState': lean, 'address': 'a'}, reason: '$name, lean');
    }
  });

  test('long lists, and texts that hold brackets, quotes and letters of several bytes across the pieces', () {
    final state = file('made');
    final ledger = state['ledger'] as Map<String, dynamic>;
    ledger['credits'] = [for (var i = 0; i < 4000; i++) {'commitment': 'ab' * 48, 'amount': '$i', 'position': i, 'height': i}];
    ledger['claimNullifiers'] = [for (var i = 0; i < 3000; i++) i.toRadixString(16).padLeft(96, '0')];
    state['told'] = '],"credits":[{"\\\u{1F512}é' * 9000;
    same({'before': 'é\u{1F512}' * 40000, 'qrState': state, 'after': '{"qrState":{"ledger":{}}}'});
  });

  group('the state read at the opening', () {
    Map<String, dynamic> long() {
      final state = file('made');
      (state['ledger'] as Map)['credits'] = [for (var i = 0; i < 1000; i++) {'commitment': 'ab' * 48, 'amount': '$i', 'position': i, 'height': i, 'told': '],{"é\u{1F512}\\'}];
      return state;
    }

    test('gives the same values as reading it whole, however its text is cut', () {
      for (final state in [file('entered'), file('made'), file('restored'), long(), qrLeanState(long())]) {
        final text = jsonEncode(state);
        for (final step in [text.length, 1000, 37]) {
          final parts = [for (var i = 0; i < text.length; i += step) text.substring(i, i + step < text.length ? i + step : text.length)];
          // A piece never ends inside a letter: the wallet cuts between two of them.
          if (step != text.length && text.runes.any((r) => r > 0xffff)) continue;
          expect(jsonEncode(qrStateRead(QrStateText(parts))), text);
        }
      }
      expect(qrStateRead(QrStateText([jsonEncode(long())]).read((s) => {'as': s['v']})).keys, ['as']);
    });

    test('keeps no more than one run of the credits', () {
      final rows = (qrStateRead(QrStateText.of(long()))['ledger'] as Map)['credits'] as List;
      expect(rows, hasLength(1000));
      final first = rows[0];
      expect(rows[255], isNotNull);
      expect(identical(rows[0], first), isTrue, reason: 'read once while it is gone through');
      expect(rows[256], isNotNull);
      expect(identical(rows[0], first), isFalse, reason: 'let go after its run');
      expect(rows[0], first);
      expect(() => rows[1000], throwsRangeError);
      expect(() => rows.add(1), throwsUnsupportedError);
    });

    test('credits of another form are read whole', () {
      for (final odd in ['{}', '[ ]', '[1, 2]', '"x"', 'null']) {
        final text = jsonEncode(long()..['ledger'] = {'credits': 'HERE'}).replaceFirst('"HERE"', odd);
        expect(qrStateRead(QrStateText([text])), jsonDecode(text), reason: odd);
      }
      for (final torn in ['[1,]', '[1', '[,1]', '[{]']) {
        final text = jsonEncode(long()..['ledger'] = {'credits': 'HERE'}).replaceFirst('"HERE"', torn);
        expect(() => jsonEncode(qrStateRead(QrStateText([text]))), throwsA(isA<FormatException>()), reason: torn);
      }
    });

    test('is how the wallet opens off the screen\'s thread', () {
      expect(File('lib/qr/qr_open_wallet.dart').readAsStringSync(), contains('qrLeanState(qrStateRead(saved))'));
    });
  });

  test('what is not written as jsonEncode writes it is not cut, and is then read whole', () {
    final plain = {'address': 'a', 'qrState': file('made')};
    final text = jsonEncode(plain);
    for (final (how, t) in [
      ('spaces', const JsonEncoder.withIndent(' ').convert(plain)),
      ('an escape in a name', text.replaceFirst('"qrState"', r'"qr\u0053tate"')),
      ('a field twice', text.replaceFirst('{', '{"qrState":{"v":0},')),
      ('no state', '{"address":"a"}'),
      ('a state that is no object', '{"qrState":"x"}'),
      ('a state with no ledger', '{"qrState":{"v":1}}'),
      ('nothing in it', '{}'),
      ('a list', '[]'),
    ]) {
      expect(qrPlainOfBytes(utf8.encode(t)), isNull, reason: how);
      expect(jsonEncode(qrJsonOfBytes(utf8.encode(t))), jsonEncode(jsonDecode(t)), reason: how);
    }
    // Cut short anywhere, it is never taken for something else.
    final bytes = _bytes(plain);
    for (var n = 0; n < bytes.length; n += bytes.length ~/ 97) {
      final part = Uint8List.sublistView(bytes, 0, n);
      Object? got;
      try {
        got = qrPlainOfBytes(part);
      } on FormatException {
        got = null;
      }
      expect(got, isNull, reason: 'the first $n bytes');
      expect(() => qrJsonOfBytes(part), throwsFormatException, reason: 'the first $n bytes');
    }
  });
}
