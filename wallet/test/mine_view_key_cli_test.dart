import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/shear_cli.dart';
import 'package:shear_wallet/shear_ed25519.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';

// N5 signed miner login (owner card, 21 Nov): the wallet hands ShearK the
// stats key of its mining dest: the dest owner's delegation of a per-dest
// view key, then the view seed (320 hex). `shear dest --json` gives it as
// viewKey; the mining screen copies it with "Copy stats key". ShearK reads it
// from a 0600 file (--view-key-file) or SHEAR_VIEW_KEY, never from its
// command line, and the screen and the help say so.
// It is checked here with the byte layout written out (not the wallet's own
// code): the delegation is signed by the key the mining dest's dest20
// hashes, for this book, and the view seed is the delegated key. The spend
// seed is never in it, and the plain `shear dest` and the screen never show it.

const _gatePassword = 'correct-horse';

Uint8List _unhex(String s) {
  final out = Uint8List(s.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(s.substring(2 * i, 2 * i + 2), radix: 16);
  }
  return out;
}

String _hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

List<int> _lp(String s) {
  final b = utf8.encode(s);
  final n = b.length;
  return [n & 0xff, (n >> 8) & 0xff, (n >> 16) & 0xff, (n >> 24) & 0xff, ...b];
}

/// The --view-key checks for [dest] on book [book], from the layout alone.
void _expectViewKeyFor(String key, String dest, String book) {
  expect(RegExp(r'^[0-9a-f]{320}$').hasMatch(key), isTrue, reason: '320 lower-case hex');
  final raw = _unhex(key);
  final ownerPub = Uint8List.fromList(raw.sublist(0, 32));
  final viewPub = Uint8List.fromList(raw.sublist(32, 64));
  final sig = Uint8List.fromList(raw.sublist(64, 128));
  final seed = Uint8List.fromList(raw.sublist(128, 160));
  final dest20 = destCommitFromSpendPub(ownerPub);
  expect(_hex(dest20), _hex(hash20FromAddress(dest)!), reason: 'the owner key is the one the mining dest hashes');
  final msg = Uint8List.fromList([...utf8.encode('shear-mine-view-deleg-v1'), ..._lp(book), ...dest20, ...viewPub]);
  expect(ed25519Verify(ownerPub, msg, sig), isTrue, reason: 'the owner signed the delegation for this book');
  expect(_hex(ed25519PublicFromSeed(seed)), _hex(viewPub), reason: 'the view seed is the delegated key');
}

void main() {
  test('shear dest --json gives the mining dest its stats key (--view-key); the spend seed is never in it', () async {
    final dir = Directory.systemTemp.createTempSync('shear-cli-viewkey-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final pw = File('${dir.path}/pw.txt')..writeAsStringSync(_gatePassword);
    final store = '${dir.path}/session.json';
    expect(await runShearCli(['create', '--store', store, '--password-file', pw.path, '--json'],
        stdout: StringBuffer(), stderr: StringBuffer()), 0);

    final out = StringBuffer();
    final err = StringBuffer();
    expect(await runShearCli(['dest', '--store', store, '--password-file', pw.path, '--json'], stdout: out, stderr: err), 0);
    final body = jsonDecode(out.toString().trim()) as Map;
    final dest = body['dest'] as String;
    final key = (body['viewKey'] ?? '') as String;
    _expectViewKeyFor(key, dest, body['magic'] as String);
    expect(err.toString().contains(key.substring(256)), isFalse);

    final session = ShearSession(store: File(store));
    await session.loadOrCreate();
    final id = await session.unlock(_gatePassword);
    final ledger = ShearLedger()..bindIdentity(id);
    final spendSeed = ledger.spendSeed!;
    expect(key.contains(_hex(spendSeed)), isFalse, reason: 'the spend seed never leaves the wallet');
    expect(key.contains(_hex(sha512.convert(spendSeed).bytes.sublist(0, 32))), isFalse);

    final plain = StringBuffer();
    expect(await runShearCli(['dest', '--store', store, '--password-file', pw.path], stdout: plain, stderr: StringBuffer()), 0);
    expect(plain.toString().trim(), dest, reason: 'the plain form prints the dest alone, no stats key');
  });

  test('shear dest --help names the 0600 key file or SHEAR_VIEW_KEY, never a --view-key flag', () async {
    final out = StringBuffer();
    expect(await runShearCli(['dest', '--help'], stdout: out, stderr: StringBuffer()), 0);
    final help = out.toString();
    expect(help, contains('--view-key-file'));
    expect(help, contains('0600'));
    expect(help, contains('SHEAR_VIEW_KEY'));
    expect(RegExp(r'--view-key(?!-file)').hasMatch(help), isFalse, reason: 'the key never goes on the command line');
  });

  testWidgets('Copy stats key copies the mining dest stats key; the screen never shows it', (tester) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dir = Directory.systemTemp.createTempSync('shear-copy-viewkey-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final session = ShearSession(store: File('${dir.path}/session.json'));
    await tester.runAsync(() async {
      await session.loadOrCreate();
      await session.setPassword(_gatePassword);
    });
    final ledger = ShearLedger();
    String? clip;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (MethodCall call) async {
      if (call.method == 'Clipboard.setData') {
        clip = (call.arguments as Map?)?['text'] as String?;
      }
      return null;
    });
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });
    await tester.pumpWidget(ShearWalletApp(session: session, ledger: ledger, startUnlocked: true, skipPoolSync: true));
    await tester.pump();
    await tester.pump();

    final ident = session.identity!;
    final mining = ledger.miningDest(ident.address, paymentCode: ident.paymentCode)!;
    // N5: Copy stats key is on the miner stats tab.
    expect(find.byKey(const Key('copy-view-key')), findsNothing);
    await tester.tap(find.byType(NavigationDestination).at(kTabs.indexOf(kMinerStatsTabLabel)));
    await tester.pump();
    await tester.pump();
    final button = find.byKey(const Key('copy-view-key'));
    expect(button, findsOneWidget);
    expect(find.text('Copy stats key'), findsOneWidget);
    expect(
      find.text('Copy stats key copies the stats key for ShearK. Save it to a file only you can read '
          '(chmod 600) and start ShearK with --view-key-file <file>, or set SHEAR_VIEW_KEY. '
          'It opens your own miner page at the pool and cannot spend. Keep it private.'),
      findsOneWidget,
    );
    final flagOnArgv = find.byWidgetPredicate(
        (w) => w is Text && RegExp(r'--view-key(?!-file)').hasMatch(w.data ?? ''));
    expect(flagOnArgv, findsNothing, reason: 'no text tells the user to put the key on the command line');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pump();
    final key = clip ?? '';
    _expectViewKeyFor(key, mining, kBookMagic);
    expect(find.textContaining(key.substring(256)), findsNothing, reason: 'the view seed is not painted');
    expect(key.contains(_hex(ledger.spendSeed!)), isFalse);
  });
}
