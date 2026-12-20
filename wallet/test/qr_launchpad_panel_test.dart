// The token launchpad tab (R167; R09 section 2.7): the creator phrase shown once and dropped when
// written down, the phrase entry hidden until shown (Owner accessibility rule: a show/hide
// toggle), the creation form with the levy ceiling, refusals in plain words, and figures only
// from the chain (C-519): none while the chain keeps no registry, none painted while not known.
// The Rust core runs in the wallet's native library (SHEAR_QR_WALLET_LIB).
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_launchpad.dart';
import 'package:shear_wallet/qr/qr_launchpad_panel.dart';

Uint8List _bytes(int k) => Uint8List(32)..fillRange(0, 32, k);

class _Saved {
  final List<String> hex = [];
  Future<void> save(String h) async => hex.add(h);
}

Widget _app(QrLaunchpadPanel panel) => MaterialApp(home: Scaffold(body: SingleChildScrollView(child: panel)));

void _tall(WidgetTester t) {
  t.view.physicalSize = const Size(1200, 4000);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
}

TextField _field(WidgetTester t, String key) => t.widget<TextField>(find.byKey(Key(key)));

VoidCallback? _onPressed(WidgetTester t, String key) => t.widget<ButtonStyleButton>(find.byKey(Key(key))).onPressed;

// The stretch runs on a worker isolate: let real time pass until the tab is no longer busy.
Future<void> _away(WidgetTester t) async {
  for (var i = 0; i < 300 && t.any(find.byKey(const Key('lp-busy'))); i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await t.pump();
  }
  expect(find.byKey(const Key('lp-busy')), findsNothing);
}

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;

  testWidgets('no registry on the chain: no token, no figure', (t) async {
    _tall(t);
    await t.pumpWidget(_app(QrLaunchpadPanel(registry: const QrTokenRegistry.unknown(), creator: null, saveCreator: _Saved().save, balanceOf: (_) => BigInt.from(99))));
    expect(find.text(kQrLaunchpadNoRegistry), findsOneWidget);
    expect(find.textContaining('99'), findsNothing);
    expect(find.text(kQrLaunchpadNoMint), findsOneWidget);
    expect(find.byKey(const Key('lp-create')), findsNothing, reason: 'no creation before a creator phrase');
  }, skip: skip != null);

  testWidgets('the creator phrase is shown once, written down, kept as its secret only, and gone from the screen', (t) async {
    _tall(t);
    final saved = _Saved();
    await t.pumpWidget(_app(QrLaunchpadPanel(registry: const QrTokenRegistry.unknown(), creator: null, saveCreator: saved.save, balanceOf: (_) => null, entropy: () => _bytes(0x42))));
    final here = qrCreatorStretchesOnThisIsolate;
    await t.tap(find.byKey(const Key('lp-make-phrase')));
    await t.pump();
    // The 100,001 rounds run away from the UI isolate; the tab says so and takes no second tap.
    expect(find.byKey(const Key('lp-busy')), findsOneWidget);
    expect(_onPressed(t, 'lp-make-phrase'), isNull);
    expect(_onPressed(t, 'lp-reclaim-go'), isNull);
    await _away(t);
    expect(qrCreatorStretchesOnThisIsolate, here, reason: 'no stretch ran on the UI isolate');
    final words = qrCreatorPhrase(_bytes(0x42)).split(' ');
    expect(words.length, 24);
    // Plain text: nothing to select, so no copy of the words on the clipboard (C-1169).
    expect(find.byType(SelectableText), findsNothing);
    final shown = t.widget<Text>(find.byKey(const Key('lp-phrase-words'))).data!;
    expect(shown.split('\n'), [for (var i = 0; i < 24; i++) '${i + 1}. ${words[i]}']);
    expect(find.text(kQrLaunchpadPhraseOnce), findsOneWidget);
    // Not done until the user says the words are written down.
    expect(t.widget<FilledButton>(find.byKey(const Key('lp-phrase-done'))).onPressed, isNull);
    await t.tap(find.byKey(const Key('lp-phrase-wrote')));
    await t.pump();
    await t.tap(find.byKey(const Key('lp-phrase-done')));
    await t.pumpAndSettle();
    expect(saved.hex, [qrCreatorSecret(words.join(' ')).toHex()]);
    expect(find.byKey(const Key('lp-phrase-words')), findsNothing);
    expect(find.textContaining('1. ${words[0]}'), findsNothing);
    expect(find.text(kQrLaunchpadPhraseHeld), findsOneWidget);
    expect(kQrLaunchpadPhraseHeld, 'Your creator secret is held in this wallet file.', reason: 'the file keeps the secret, never the phrase');
    expect(find.byKey(const Key('lp-make-phrase')), findsNothing, reason: 'shown once: no second phrase');
  }, skip: skip != null);

  testWidgets('the phrase entry hides its words until shown, and the toggle hides them again', (t) async {
    _tall(t);
    final saved = _Saved();
    await t.pumpWidget(_app(QrLaunchpadPanel(registry: const QrTokenRegistry.unknown(), creator: null, saveCreator: saved.save, balanceOf: (_) => null)));
    expect(_field(t, 'lp-reclaim').obscureText, isTrue);
    await t.tap(find.byKey(const Key('lp-reclaim-toggle')));
    await t.pump();
    expect(_field(t, 'lp-reclaim').obscureText, isFalse);
    expect(find.byTooltip('Hide the words'), findsOneWidget);
    await t.tap(find.byKey(const Key('lp-reclaim-toggle')));
    await t.pump();
    expect(_field(t, 'lp-reclaim').obscureText, isTrue);
    expect(find.byTooltip('Show the words'), findsOneWidget);

    // A wrong phrase is refused in plain words; the right one is kept as its secret.
    final phrase = qrCreatorPhrase(_bytes(9));
    await t.enterText(find.byKey(const Key('lp-reclaim')), phrase.split(' ').take(23).join(' '));
    await t.tap(find.byKey(const Key('lp-reclaim-go')));
    await t.pump();
    await _away(t);
    expect(find.text(qrLaunchpadFaultLine('phrase_words')), findsOneWidget);
    expect(saved.hex, isEmpty);
    final here = qrCreatorStretchesOnThisIsolate;
    await t.enterText(find.byKey(const Key('lp-reclaim')), phrase.toUpperCase());
    await t.tap(find.byKey(const Key('lp-reclaim-go')));
    await t.pump();
    await _away(t);
    await t.pumpAndSettle();
    expect(qrCreatorStretchesOnThisIsolate, here, reason: 'no stretch ran on the UI isolate');
    expect(saved.hex, [qrCreatorSecret(phrase).toHex()]);
    expect(_field(t, 'lp-reclaim').controller!.text, isEmpty, reason: 'the typed words are cleared');
    expect(_field(t, 'lp-reclaim').obscureText, isTrue);
  }, skip: skip != null);

  testWidgets('a creator secret that is not kept is wiped: the save fails, or the tab closes first', (t) async {
    _tall(t);
    Future<void> fails(String _) async => throw const FileSystemException('disk full');
    final phrase = qrCreatorPhrase(_bytes(0x21));

    // The words were shown, the save fails: the pending secret is wiped and the words dropped.
    final made = qrCreatorSecret(phrase);
    await t.pumpWidget(_app(QrLaunchpadPanel(
        registry: const QrTokenRegistry.unknown(), creator: null, saveCreator: fails, balanceOf: (_) => null, entropy: () => _bytes(0x21), stretch: (_) async => made)));
    await t.tap(find.byKey(const Key('lp-make-phrase')));
    await t.pump();
    await t.tap(find.byKey(const Key('lp-phrase-wrote')));
    await t.pump();
    await t.tap(find.byKey(const Key('lp-phrase-done')));
    await t.pumpAndSettle();
    expect(made.wiped, isTrue);
    expect(find.text(kQrLaunchpadNotKept), findsOneWidget);
    expect(find.byKey(const Key('lp-phrase-words')), findsNothing);
    expect(find.byKey(const Key('lp-phrase-held')), findsNothing);

    // A typed phrase, the save fails: wiped, and the entry is still there to try again.
    final typed = qrCreatorSecret(phrase);
    await t.pumpWidget(const SizedBox());
    await t.pumpWidget(_app(QrLaunchpadPanel(
        registry: const QrTokenRegistry.unknown(), creator: null, saveCreator: fails, balanceOf: (_) => null, stretch: (_) async => typed)));
    await t.enterText(find.byKey(const Key('lp-reclaim')), phrase);
    await t.tap(find.byKey(const Key('lp-reclaim-go')));
    await t.pumpAndSettle();
    expect(typed.wiped, isTrue);
    expect(find.text(kQrLaunchpadNotKept), findsOneWidget);
    expect(find.byKey(const Key('lp-reclaim')), findsOneWidget);

    // The tab closes while the stretch runs: the secret that comes back is wiped, nothing kept.
    final slow = qrCreatorSecret(phrase);
    final stretching = Completer<QrCreatorSecret>();
    final saved = _Saved();
    await t.pumpWidget(_app(QrLaunchpadPanel(
        registry: const QrTokenRegistry.unknown(), creator: null, saveCreator: saved.save, balanceOf: (_) => null, stretch: (_) => stretching.future)));
    await t.enterText(find.byKey(const Key('lp-reclaim')), phrase);
    await t.tap(find.byKey(const Key('lp-reclaim-go')));
    await t.pump();
    await t.pumpWidget(const SizedBox());
    stretching.complete(slow);
    await t.pump();
    expect(slow.wiped, isTrue);
    expect(saved.hex, isEmpty);

    // The tab closes while the save runs: the secret is wiped once the save returns.
    final closing = qrCreatorSecret(phrase);
    final saving = Completer<void>();
    await t.pumpWidget(_app(QrLaunchpadPanel(
        registry: const QrTokenRegistry.unknown(), creator: null, saveCreator: (_) => saving.future, balanceOf: (_) => null, stretch: (_) async => closing)));
    await t.enterText(find.byKey(const Key('lp-reclaim')), phrase);
    await t.tap(find.byKey(const Key('lp-reclaim-go')));
    await t.pump();
    await t.pumpWidget(const SizedBox());
    expect(closing.wiped, isFalse, reason: 'still in the save');
    saving.complete();
    await t.pump();
    expect(closing.wiped, isTrue);
  }, skip: skip != null);

  testWidgets('the create form: levy ceiling shown, SHE and RHO refused, the maximum held to 2^63 - 1, nothing sent', (t) async {
    _tall(t);
    final s = qrCreatorSecret(qrCreatorPhrase(_bytes(5)));
    await t.pumpWidget(_app(QrLaunchpadPanel(registry: const QrTokenRegistry.unknown(), creator: s.toHex(), saveCreator: _Saved().save, balanceOf: (_) => null)));
    expect(find.text(kQrLaunchpadLevy), findsOneWidget);
    Future<String> create(String name, String decimals, String max, String amount) async {
      await t.enterText(find.byKey(const Key('lp-name')), name);
      await t.enterText(find.byKey(const Key('lp-decimals')), decimals);
      await t.enterText(find.byKey(const Key('lp-max')), max);
      await t.enterText(find.byKey(const Key('lp-amount')), amount);
      await t.ensureVisible(find.byKey(const Key('lp-create')));
      await t.tap(find.byKey(const Key('lp-create')));
      await t.pump();
      return t.widget<Text>(find.byKey(const Key('lp-create-status'))).data!;
    }

    expect(await create('SHE', '0', '10', '1'), qrLaunchpadFaultLine('token_name_reserved'));
    expect(await create('RHO', '0', '10', '1'), qrLaunchpadFaultLine('token_name_reserved'));
    expect(await create('she', '0', '10', '1'), qrLaunchpadFaultLine('token_name'));
    expect(await create('GOLD', '0', '9223372036854775808', '1'), qrLaunchpadFaultLine('token_max'));
    expect(await create('GOLD', '19', '10', '1'), qrLaunchpadFaultLine('token_decimals'));
    expect(await create('GOLD', '2', '10', '10.001'), qrLaunchpadFaultLine('token_amount'));
    expect(await create('GOLD', '2', '10', '10.01'), qrLaunchpadFaultLine('token_supply'));
    expect(await create('GOLD', '0', '9223372036854775807', '1'), kQrLaunchpadNotYet);
  }, skip: skip != null);

  testWidgets('with a registry: balances from the chain with its decimals, none painted, and issuance by the creator only', (t) async {
    _tall(t);
    final s = qrCreatorSecret(qrCreatorPhrase(_bytes(6)));
    final other = qrCreatorSecret(qrCreatorPhrase(_bytes(7)));
    QrTokenEntry entry(QrCreatorSecret who, String name, int decimals, int max, int issued) {
      final fp = qrTokenFingerprint(who, name);
      return QrTokenEntry(name: name, tag: qrTokenTag(fp, name), fingerprint: fp, decimals: decimals, max: BigInt.from(max), issued: BigInt.from(issued));
    }

    final gold = entry(s, 'GOLD', 2, 1000, 400);
    final iron = entry(other, 'IRON', 0, 50, 5);
    final tin = entry(other, 'TIN', 0, 50, 5);
    BigInt? balance(Uint8List tag) {
      if (identical(tag, gold.tag)) return BigInt.from(150);
      if (identical(tag, iron.tag)) return null;
      return BigInt.zero;
    }

    await t.pumpWidget(_app(QrLaunchpadPanel(registry: QrTokenRegistry.of([gold, iron, tin]), creator: s.toHex(), saveCreator: _Saved().save, balanceOf: balance)));
    expect(find.text('GOLD: 1.5'), findsOneWidget);
    expect(find.text('IRON: $kQrLaunchpadNotKnown'), findsOneWidget);
    expect(find.textContaining('TIN:'), findsNothing, reason: 'a token this wallet holds none of is not listed');
    // Only the creator's own token can be issued: the list holds GOLD alone.
    expect(find.text('GOLD: 4 issued of 10'), findsOneWidget);
    expect(find.textContaining('IRON: 5 issued'), findsNothing);
    await t.enterText(find.byKey(const Key('lp-issue-amount')), '6.01');
    await t.ensureVisible(find.byKey(const Key('lp-issue')));
    await t.tap(find.byKey(const Key('lp-issue')));
    await t.pump();
    expect(t.widget<Text>(find.byKey(const Key('lp-issue-status'))).data, qrLaunchpadFaultLine('token_supply'));
    await t.enterText(find.byKey(const Key('lp-issue-amount')), '6');
    await t.tap(find.byKey(const Key('lp-issue')));
    await t.pump();
    expect(t.widget<Text>(find.byKey(const Key('lp-issue-status'))).data, kQrLaunchpadNotYet);
  }, skip: skip != null);
}
