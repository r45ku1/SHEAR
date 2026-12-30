// A wallet file that is damaged in its middle, and the parts of a stopped save beside it: such a part may be the last
// whole copy of the wallet, so it is cleared only once the file beside it was opened. And what is said of the file.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_state_text.dart';
import 'package:shear_wallet/shear_session.dart';

const _pw = 'part-file-pass-1';

void main() {
  late Directory dir;
  late String path;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('shear-red-parts-');
    path = '${dir.path}/session.json';
  });
  tearDown(() => dir.deleteSync(recursive: true));

  // A wallet file of some 60 KB, and beside it a whole copy as a stopped save leaves it.
  Future<File> made() async {
    final s = ShearSession(store: File(path));
    await s.loadOrCreate();
    s.qrStateText = QrStateText.of({'made': List.generate(4000, (i) => 'x$i')});
    await s.setPassword(_pw);
    expect(File(path).lengthSync(), greaterThan(20000), reason: 'control');
    return File(path).copySync('$path.4242.123456.tmp');
  }

  Future<String> reason() async {
    final s = ShearSession(store: File(path));
    try {
      await s.loadOrCreate();
      await s.unlock(_pw);
      return 'opened';
    } on FormatException catch (e) {
      return e.message;
    } catch (e) {
      return '${e.runtimeType}';
    }
  }

  void spoil(void Function(Uint8List b, int middle) how) {
    final b = File(path).readAsBytesSync();
    how(b, b.length ~/ 2);
    File(path).writeAsBytesSync(b, flush: true);
  }

  for (final (name, how) in <(String, void Function(Uint8List, int))>[
    ('one letter changed', (b, m) => b[m] = b[m] == 0x41 ? 0x42 : 0x41),
    ('4 KB of zeros', (b, m) => b.fillRange(m, m + 4096, 0)),
  ]) {
    test('a wallet file with $name in its middle does not open, and the whole part beside it stays', () async {
      final left = await made();
      final was = left.readAsBytesSync();
      spoil(how);
      expect(await reason(), isNot('opened'), reason: 'control');
      expect(left.existsSync(), isTrue, reason: 'the last whole copy of the wallet');
      expect(left.readAsBytesSync(), was);
      left.copySync(path);
      expect(await reason(), 'opened', reason: 'control: that part is the wallet');
    });
  }

  // Another wallet stands where the first one was, and is opened with its own password.
  Future<void> another() async {
    if (File(path).existsSync()) File(path).deleteSync();
    final b = ShearSession(store: File(path));
    await b.loadOrCreate();
    await b.setPassword('another-wallet-pass-3');
    final again = ShearSession(store: File(path));
    await again.loadOrCreate();
    await again.unlock('another-wallet-pass-3');
  }

  test('the whole part of another wallet stays when the wallet that took its place is opened', () async {
    final left = await made();
    final was = left.readAsBytesSync();
    await another();
    expect(left.existsSync(), isTrue, reason: 'the last copy of the first wallet');
    expect(left.readAsBytesSync(), was);
    File(path).deleteSync();
    left.copySync(path);
    expect(await reason(), 'opened', reason: 'control: that part is the first wallet');
  });

  for (final (what, gone, make) in <(String, bool, List<int> Function(Uint8List))>[
    ('one of this wallet', true, (b) => b),
    ('one cut in its content, whosever it is', true, (b) => b.sublist(0, b.length ~/ 2)),
    ('an empty one', true, (b) => const []),
    // Not to be told: whose it is, or whether anything is lost with it.
    ('one of this wallet without its salt', false, (b) => utf8.encode(jsonEncode((jsonDecode(utf8.decode(b)) as Map)..remove('salt')))),
    ('one with another salt', false, (b) => utf8.encode(jsonEncode({...(jsonDecode(utf8.decode(b)) as Map), 'salt': base64Encode(List.filled(16, 9))}))),
    ('one whose end is zeros', false, (b) => Uint8List.fromList(b)..fillRange(b.length ~/ 2, b.length, 0)),
    ('one that is no wallet file', false, (b) => utf8.encode('something else')),
  ]) {
    test('after a good opening, $what ${gone ? 'goes' : 'stays'}', () async {
      final left = await made();
      left.writeAsBytesSync(make(left.readAsBytesSync()), flush: true);
      final was = left.readAsBytesSync();
      expect(await reason(), 'opened');
      expect(left.existsSync(), !gone);
      if (!gone) expect(left.readAsBytesSync(), was);
    });
  }

  test('after a wrong password the part is still there', () async {
    final left = await made();
    final s = ShearSession(store: File(path));
    await s.loadOrCreate();
    await expectLater(s.unlock('another-pass-2'), throwsA(isA<FormatException>().having((e) => e.message, 'message', 'wrong_password')));
    expect(left.existsSync(), isTrue);
  });

  test('control: a whole file is opened, and then the part is gone', () async {
    final left = await made();
    expect(await reason(), 'opened');
    expect(left.existsSync(), isFalse);
  });

  test('a file that is there and damaged is not told as one that is away', () async {
    await made();
    spoil((b, m) => b[m] = 0);
    expect(await reason(), kErrSessionDamaged);
  });

  test('control: one that is away is', () async {
    await made();
    final s = ShearSession(store: File(path));
    await s.loadOrCreate();
    File(path).renameSync('$path.away');
    await expectLater(s.unlock(_pw), throwsA(isA<FormatException>().having((e) => e.message, 'message', kErrSessionFileAway)));
    expect(jsonDecode(File('$path.away').readAsStringSync()), isA<Map<String, dynamic>>());
  });

  test('a file cut short is a damaged one, and an empty one is one that is away', () async {
    final left = await made();
    final s = ShearSession(store: File(path));
    await s.loadOrCreate();
    final whole = File(path).readAsBytesSync();
    Future<String> said() => s.unlock(_pw).then((_) => 'opened', onError: (Object e) => (e as FormatException).message);
    File(path).writeAsBytesSync(whole.sublist(0, whole.length ~/ 2), flush: true);
    expect(await said(), kErrSessionDamaged);
    File(path).writeAsBytesSync(whole.sublist(0, 9000) + [0xff, 0xfe] + whole.sublist(9000, 12000), flush: true);
    expect(await said(), kErrSessionDamaged, reason: 'bytes that are no text');
    File(path).writeAsBytesSync(const [], flush: true);
    expect(await said(), kErrSessionFileAway);
    expect(left.existsSync(), isTrue);
    File(path).writeAsBytesSync(whole, flush: true);
    expect(await said(), 'opened');
    expect(left.existsSync(), isFalse, reason: 'control: the file is whole again');
  });

  test('each of the three has its own words, and only of a damaged file and of too little memory is it said that nothing was deleted', () {
    expect(sessionFileFaultText(kErrSessionFileAway), contains('cannot be found or read'));
    expect(sessionFileFaultText(kErrSessionDamaged), allOf(contains('damaged'), contains('Nothing was changed or deleted')));
    expect(sessionFileFaultText(kErrSessionNoMemory), allOf(contains('memory'), contains('Nothing was changed or deleted')));
    expect(sessionFileFaultText('wrong_password'), isNull);
    expect(kSessionPasswordOrDamagedText, contains('nothing was deleted'));
  });

  test('a password that does not open the file: whether a part lies beside it is known, for what is said then', () async {
    final left = await made();
    expect(sessionPartsBeside(path), isTrue);
    left.deleteSync();
    expect(sessionPartsBeside(path), isFalse);
    expect(sessionPartsBeside('${dir.path}/none/session.json'), isFalse);
  });

  test('a password changed, and a save, leave a part alone: only an opening clears it', () async {
    final s = ShearSession(store: File(path));
    await s.loadOrCreate();
    await s.setPassword(_pw);
    final left = File(path).copySync('$path.4242.123456.tmp');
    await s.persist();
    await s.setPassword('part-file-pass-2');
    expect(left.existsSync(), isTrue);
  });
}
