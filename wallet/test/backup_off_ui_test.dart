// A backup (shewall.bin) taken in. Its bytes were read on the screen's thread and copied there twice for two workers:
// with 2,000 notes the window stood still for 0.13 to 0.19 s, up to four times.
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_shewall.dart';

const _pw = 'made-up-backup-1';

/// A file as it is, that counts how often it was read here.
class _Counted implements File {
  _Counted(this.real);
  final File real;
  int read = 0;
  @override
  String get path => real.path;
  @override
  Uint8List readAsBytesSync() {
    read += 1;
    return real.readAsBytesSync();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('shear-backup-'));
  tearDown(() => dir.deleteSync(recursive: true));

  Future<(ShearIdentity, File)> made(Map<String, dynamic>? flux) async {
    final id = createIdentity(), to = File('${dir.path}/shewall.bin');
    await exportEncryptedShewall(identity: id, ledger: ShearLedger(), password: _pw, dest: to, flux: flux);
    return (id, to);
  }

  test('its bytes never come to this thread, and it gives what it holds', () async {
    final flux = {'v': 1, 'workerTag': 'made-up', 'mined': true, 'told': 'é\u{1F512}' * 50000};
    final (id, to) = await made(flux);
    final src = _Counted(to);
    Map<String, dynamic>? got;
    final back = await importEncryptedShewall(src: src, password: _pw, ledger: ShearLedger(), onFlux: (j) => got = j);
    expect(src.read, 0);
    expect(debugShewallOpenStamp, isNot(identityHashCode(Isolate.current).toString()));
    expect(back.seedHex, id.seedHex);
    expect(back.address, id.address);
    expect(jsonEncode(got), jsonEncode(flux));
  });

  test('a backup without an archive is taken in as before', () async {
    final id = createIdentity(), to = File('${dir.path}/old.bin');
    final seed = Uint8List.fromList([for (var i = 0; i < 64; i += 2) int.parse(id.seedHex.substring(i, i + 2), radix: 16)]);
    to.writeAsBytesSync(await sealShewallBin(packShewall(seed32: seed, dest20: Uint8List(20), spendableNanos: 0, pendingNanos: 0), _pw));
    expect((await importEncryptedShewall(src: to, password: _pw, ledger: ShearLedger())).seedHex, id.seedHex);
  });

  for (final (name, archive) in [('a backup', true), ('one without an archive', false)]) {
    test('$name: no key work of the old chain on this thread, and the book holds the same', () async {
      final id = createIdentity(), to = File('${dir.path}/keys.bin');
      final seed = Uint8List.fromList([for (var i = 0; i < 64; i += 2) int.parse(id.seedHex.substring(i, i + 2), radix: 16)]);
      if (archive) {
        await exportEncryptedShewall(identity: id, ledger: ShearLedger(), password: _pw, dest: to);
      } else {
        to.writeAsBytesSync(await sealShewallBin(packShewall(seed32: seed, dest20: Uint8List(20), spendableNanos: 0, pendingNanos: 0), _pw));
      }
      final before = debugIdentityBindsDone, pays = debugMiningPayDerives, codes = debugPaymentCodeFullDerives, book = ShearLedger();
      final back = await importEncryptedShewall(src: to, password: _pw, ledger: book);
      expect([debugIdentityBindsDone - before, debugMiningPayDerives - pays, debugPaymentCodeFullDerives - codes], [0, 0, 0]);
      final plain = createIdentity(seed), other = ShearLedger()..bindIdentity(plain);
      List<Object?> held(ShearLedger l, ShearIdentity i) => [
            l.spendPub,
            l.admitBase,
            l.spendSeed,
            l.viewSecret,
            l.miningDest(i.address, paymentCode: i.paymentCode),
            i.paymentCodeFull,
          ];
      expect(held(book, back), held(other, plain));
    });
  }

  test('what is refused is refused for the same reason as before', () async {
    final (_, to) = await made(null);
    final whole = to.readAsBytesSync();
    final odd = File('${dir.path}/odd.bin');
    Future<String> reason(Future<Object?> Function() run) async {
      try {
        await run();
        return 'taken';
      } catch (e) {
        return '${e.runtimeType} $e';
      }
    }

    for (final (name, bytes, pw) in [
      ('another password', whole, 'another-one-1'),
      ('cut short', Uint8List.sublistView(whole, 0, whole.length - 9), _pw),
      ('only its start', Uint8List.sublistView(whole, 0, 20), _pw),
      ('one byte changed', Uint8List.fromList(whole)..[whole.length ~/ 2] ^= 1, _pw),
      ('a text', utf8.encode('{"seed":"00"}'), _pw),
      ('empty', Uint8List(0), _pw),
      ('something else', Uint8List.fromList(List.filled(500, 7)), _pw),
    ]) {
      odd.writeAsBytesSync(bytes);
      final was = await reason(() => openShewallBin(readShewallFile(odd), pw));
      expect(was, isNot('taken'), reason: name);
      expect(await reason(() => importEncryptedShewall(src: odd, password: pw, ledger: ShearLedger())), was, reason: name);
      expect(odd.readAsBytesSync(), bytes, reason: 'the file stays as it is');
    }
    odd.deleteSync();
    expect(await reason(() => importEncryptedShewall(src: odd, password: _pw, ledger: ShearLedger())), startsWith('PathNotFoundException'));
  });
}
