// The question whether the wallet file is a watch-only one is asked on the screen's thread, at the start and at every
// unlock. It read the whole file and decoded it: for a file of 359 MB the window stood still for a second, twice.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_view_key.dart';

/// A file as it is, that counts how often it was read whole.
class _Counted implements File {
  _Counted(this.real, this.whole);
  final File real;
  final void Function() whole;
  @override
  String get path => real.path;
  @override
  bool existsSync() => real.existsSync();
  @override
  int lengthSync() => real.lengthSync();
  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) => real.openSync(mode: mode);
  @override
  String readAsStringSync({Encoding encoding = utf8}) {
    whole();
    return real.readAsStringSync(encoding: encoding);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('shear-kind-'));
  tearDown(() => dir.deleteSync(recursive: true));

  (bool, int) ask(String path) {
    var whole = 0;
    final real = File(path);
    final answer = IOOverrides.runZoned(() => isViewOnlyStoreFile(path), createFile: (_) => _Counted(real, () => whole += 1));
    return (answer, whole);
  }

  test('a sealed wallet file is told by its ends, never read whole', () async {
    final path = '${dir.path}/session.json';
    final s = ShearSession(store: File(path));
    await s.loadOrCreate();
    await s.setPassword('made-up-wallet-1');
    expect(ask(path), (false, 0));
    // The same fields in the same order around a content of the size of a big wallet's.
    final env = jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;
    File(path).writeAsStringSync(jsonEncode({...env, 'ct': base64.encode(List.filled(60000, 7))}));
    expect(File(path).lengthSync(), greaterThan(16384), reason: 'control: more than its two ends');
    expect(ask(path), (false, 0));
  });

  test('every other file is answered as before', () {
    final path = '${dir.path}/other.json', f = File(path);
    f.writeAsStringSync(jsonEncode({'kind': kViewOnlyStoreKind, 'address': 'made-up'}));
    expect(ask(path), (true, 1));
    f.writeAsStringSync(jsonEncode({'kind': kViewOnlyStoreKind, 'ct': 'QUJD', 'address': 'made-up'}));
    expect(ask(path).$1, isTrue, reason: 'a watch-only file that has a field of that name');
    for (final other in ['', '{', '{"kind":"something else"}', '[1]', '{"kind":"shear-shewall-v1-enc","ct":"QUJD']) {
      f.writeAsStringSync(other);
      expect(ask(path).$1, isFalse, reason: other);
    }
    f.deleteSync();
    expect(ask(path).$1, isFalse, reason: 'no file');
  });

  test('a big file its ends do not tell is read whole, beside the window, with the answer it had', () async {
    final path = '${dir.path}/doubtful.json', f = File(path);
    final long = base64.encode(List.filled(90000, 7));
    final sealed = '{"kind":"shear-shewall-v1-enc","kdf":"argon2id","ct":"$long"';
    for (final (name, text, watch) in [
      ('cut short', sealed, false),
      ('its kind behind its content', '{"ct":"$long","kind":"shear-shewall-v1-enc"}', false),
      ('no wallet at all', long, false),
      ('watch-only, with a long content', jsonEncode({'kind': kViewOnlyStoreKind, 'ct': long}), true),
      ('watch-only, its kind last', jsonEncode({'ct': long, 'kind': kViewOnlyStoreKind}), true),
    ]) {
      f.writeAsStringSync(text);
      expect(isViewOnlyStoreFile(path), watch, reason: name);
      var here = 0;
      final answer = await IOOverrides.runZoned(() async => viewOnlyStoreForWindow(path),
          createFile: (_) => _Counted(f, () => here += 1));
      expect((answer, here), (watch, 0), reason: name);
      expect(f.readAsStringSync(), text, reason: 'the file stays as it is');
    }
  });
}
