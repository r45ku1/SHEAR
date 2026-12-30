// What the app says and does when an opening, an import, a save or a backup goes wrong.
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_miner_stats.dart';
import 'package:shear_wallet/qr/qr_networks.dart';
import 'package:shear_wallet/qr/qr_state_text.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/shear_cli.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_password_key.dart';
import 'package:shear_wallet/shear_session.dart';

import 'support/qr_test_chain.dart' show testShares;

const _pw = 'test-pass-1';

class _Tip0 implements QrWalletSource {
  @override
  Future<QrWalletStatus> hello() async => QrWalletStatus(0, 64, qrDefaultNetwork(regtestGenesisTimeMs: BigInt.zero).genesis.timeMs);
  @override
  Future<List<Uint8List>> headers(int from) async => [];
  @override
  Future<List<QrWalletBlock>> scan(int from) async => [];
  @override
  void close([String reason = 'done']) {}
}

class _Picker extends FilePicker {
  _Picker(this.bytes);
  final Uint8List bytes;
  @override
  dynamic noSuchMethod(Invocation i) => i.memberName == #pickFiles ? Future<FilePickerResult?>.value(FilePickerResult([PlatformFile(name: 'shares.txt', size: bytes.length, bytes: bytes)])) : super.noSuchMethod(i);
  @override
  Future<FilePickerResult?> pickFiles(
          {String? dialogTitle,
          String? initialDirectory,
          FileType type = FileType.any,
          List<String>? allowedExtensions,
          Function(FilePickerStatus)? onFileLoading,
          bool allowCompression = false,
          int compressionQuality = 0,
          bool allowMultiple = false,
          bool withData = false,
          bool withReadStream = false,
          bool lockParentWindow = false,
          bool readSequential = false}) async =>
      FilePickerResult([PlatformFile(name: 'shares.txt', size: bytes.length, bytes: bytes)]);
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('shear-red-app-'));
  tearDown(() {
    debugSessionPersistWriteHook = null;
    debugPasswordKeyNative = null;
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<void> settle(WidgetTester t, [int rounds = 60]) async {
    for (var i = 0; i < rounds; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 20));
    }
  }

  Future<ShearSession> pump(WidgetTester t, {void Function(ShearSession s)? then, File Function()? exportDest}) async {
    await t.binding.setSurfaceSize(const Size(1200, 2800));
    addTearDown(() => t.binding.setSurfaceSize(null));
    final session = ShearSession(store: File('${dir.path}/session.json'));
    await t.runAsync(() async {
      await session.loadOrCreate();
      session.identity = createIdentity(Uint8List.fromList(List<int>.filled(32, 7)));
      session.qrNodes = const ['devnode.example:30604'];
      await session.setPassword(_pw);
    });
    then?.call(session);
    await t.pumpWidget(ShearWalletApp(
      session: session,
      ledger: ShearLedger()..bindIdentity(session.identity!),
      startUnlocked: true,
      skipPoolSync: true,
      hostAndroid: true,
      newChain: true,
      exportDest: exportDest,
      qrConnect: (_) async => _Tip0(),
      qrHash: (_) => Uint8List(32),
      qrNowMs: () => qrDefaultNetwork(regtestGenesisTimeMs: BigInt.zero).genesis.timeMs + BigInt.from(86400000),
      qrMinerStatsFetch: (_) async => const QrMinerStatsAnswer(404, {'ok': false, 'reason': 'unknown_miner'}),
      qrPickupFetch: (_) async => const QrMinerStatsAnswer(503, null),
    ));
    return session;
  }

  String texts(WidgetTester t) => t.widgetList<RichText>(find.byType(RichText)).map((w) => w.text.toPlainText()).join('\n');

  testWidgets('control: an opening that goes well ends it', (t) async {
    await pump(t);
    await settle(t);
    expect(find.byKey(const Key('qr-joining')), findsNothing);
    await t.pumpWidget(const SizedBox());
    await settle(t, 10);
  });

  testWidgets('an opening that fails does not leave "Looking for a node..." for good', (t) async {
    await pump(t, then: (s) => s.qrStateText = const QrStateText(['{"ledger":[{]}']));
    await settle(t);
    final threw = t.takeException();
    expect(find.byKey(const Key('qr-joining')), findsNothing, reason: 'the opening ended with ${threw.runtimeType}');
    expect(find.text('Try again'), findsOneWidget);
    expect(threw, isNull);
    expect(find.text(kQrNotOpenedText), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await settle(t, 10);
  });

  testWidgets('shares that were read, and a save that failed: it is not told that the file could not be read', (t) async {
    final keys = QrWalletKeys.fromSeed(Uint8List.fromList(List<int>.filled(32, 7)));
    FilePicker.platform = _Picker(Uint8List.fromList(testShares(keys, 3, 0x51).text.codeUnits));
    await pump(t);
    await settle(t);
    final button = find.byKey(const Key('qr-import-shares'));
    final bar = find.descendant(of: find.byType(NavigationBar), matching: find.byType(NavigationDestination));
    for (var i = 0; i < bar.evaluate().length && !t.any(button); i++) {
      await t.tap(bar.at(i));
      await settle(t, 5);
    }
    expect(button, findsOneWidget, reason: 'control');
    debugSessionPersistWriteHook = () async => throw const FileSystemException('disk full');
    await t.ensureVisible(button);
    await t.tap(button);
    await settle(t);
    expect(texts(t), isNot(contains('The mined shares file could not be read')));
    expect(texts(t), contains(kQrSharesUnsavedText));
    debugSessionPersistWriteHook = null;
    await t.pumpWidget(const SizedBox());
    await settle(t, 10);
  });

  testWidgets('a backup that is not made because the two ways of the key differ says so in words', (t) async {
    await pump(t, exportDest: () => File('${dir.path}/shewall.bin'));
    await settle(t);
    debugPasswordKeyNative = (_, _) => Uint8List(32)..[0] = 1;
    final state = t.state<ShearWalletAppState>(find.byType(ShearWalletApp));
    await t.runAsync(() => state.exportShewallNow());
    await t.pump();
    final said = texts(t).split('\n').where((l) => l.contains('Export') || l.contains('backup was not made') || l.contains('password_key')).join(' | ');
    expect(File('${dir.path}/shewall.bin').existsSync(), isFalse, reason: 'control');
    debugPasswordKeyNative = null;
    await t.pumpWidget(const SizedBox());
    await settle(t, 10);
    expect(said, allOf(isNot(contains('password_key_mismatch')), contains('The backup was not made')));
  });

  test('the command line says in words that another wallet file is there', () async {
    final err = StringBuffer();
    await guardShearCli(() async => throw StateError(kErrSessionOther), err);
    expect('$err', '$kSessionOtherText\n');
    err.clear();
    await guardShearCli(() async => throw StateError(kErrPasswordKey), err);
    expect('$err', '$kPasswordKeyText\n');
  });

  testWidgets('Import pressed twice with two other backups: the wallet that is open is the one that is saved', (t) async {
    final backups = <File>[];
    await t.runAsync(() async {
      for (final n in [1, 2]) {
        final id = createIdentity(Uint8List.fromList(List<int>.filled(32, n)));
        backups.add(await exportEncryptedShewall(identity: id, ledger: ShearLedger()..bindIdentity(id), password: _pw, dest: File('${dir.path}/b$n.bin')));
      }
    });
    final session = ShearSession(store: File('${dir.path}/session.json'));
    await t.runAsync(session.loadOrCreate);
    var n = 0;
    await t.pumpWidget(ShearWalletApp(session: session, ledger: ShearLedger(), skipPoolSync: true, importSrc: () => backups[n++]));
    await t.pump();
    await t.enterText(find.byType(TextField).first, _pw);
    await t.pump();
    final button = find.widgetWithText(OutlinedButton, 'Import shewall.bin');
    await t.tap(button);
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await t.pump();
    final on = t.any(button) && t.widget<OutlinedButton>(button).onPressed != null;
    if (on) await t.tap(button);
    await settle(t, 400);
    final state = t.state<ShearWalletAppState>(find.byType(ShearWalletApp));
    expect(state.unlocked, isTrue, reason: 'control');
    final open = state.id!.address;
    Object? failed;
    await t.runAsync(() => session.persist().then<void>((_) {}, onError: (Object e) => failed = e));
    await t.pumpWidget(const SizedBox());
    await settle(t, 10);
    expect(n, 1, reason: 'the second press starts nothing; the open wallet is $open, the session holds ${session.identity!.address}, a save ends with $failed');
    expect(failed, isNull);
    expect(session.identity!.address, open);
  }, timeout: const Timeout(Duration(minutes: 3)));

  testWidgets('a password that does not open the file: other words when a part of a stopped save lies beside it', (t) async {
    final session = ShearSession(store: File('${dir.path}/session.json'));
    await t.runAsync(() async {
      await session.loadOrCreate();
      await session.setPassword(_pw);
    });
    final shown = ShearSession(store: session.store);
    await t.runAsync(shown.loadOrCreate);
    await t.pumpWidget(ShearWalletApp(session: shown, ledger: ShearLedger(), skipPoolSync: true));
    await t.pump();
    final state = t.state<ShearWalletAppState>(find.byType(ShearWalletApp));
    Future<void> press(String pw) async {
      await t.enterText(find.byType(TextField).first, pw);
      await t.pump();
      await t.runAsync(() => state.unlockNow());
      await t.pump();
    }

    await press('not-this-one-1');
    expect(texts(t), contains('Wrong password.'), reason: 'control');
    final part = File('${session.store.path}.7.8.tmp')..writeAsBytesSync(session.store.readAsBytesSync());
    await press('not-this-one-1');
    expect(texts(t), contains(kSessionPasswordOrDamagedText));
    expect(part.existsSync(), isTrue);
    final b = session.store.readAsBytesSync();
    session.store.writeAsBytesSync(b..[b.length ~/ 2] = 0);
    await press(_pw);
    expect(state.unlocked, isFalse);
    expect(texts(t), contains(kSessionDamagedText));
    expect(part.existsSync(), isTrue);
  }, timeout: const Timeout(Duration(minutes: 3)));
}
