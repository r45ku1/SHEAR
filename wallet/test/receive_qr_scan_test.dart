// The animated Receive QR and Scan receive QR (Owner C-1273): lib/receive_qr_animated.dart and
// lib/receive_qr_scan.dart; the part format is checked by test/receive_qr_frames_test.dart.
import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shear_wallet/qr/qr_pay_code.dart';
import 'package:shear_wallet/receive_qr_animated.dart';
import 'package:shear_wallet/receive_qr_frames.dart';
import 'package:shear_wallet/receive_qr_scan.dart';
import 'package:shear_wallet/shear_qr.dart';

Uint8List _bytes(int n, Random r) => Uint8List.fromList(List<int>.generate(n, (_) => r.nextInt(256)));

String payCode(int seed) {
  final r = Random(seed);
  return qrEncodePayCode(QrPayCode(addr: _bytes(48, r), d: _bytes(48, r), xPublic: _bytes(32, r), hqcPublic: _bytes(2241, r)));
}

/// A home screen with one button that opens [page] and keeps what it gives back.
class _Opener extends StatefulWidget {
  const _Opener(this.page);
  final Widget page;
  @override
  State<_Opener> createState() => _OpenerState();
}

class _OpenerState extends State<_Opener> {
  String? got;
  var closed = false;
  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: TextButton(
            key: const Key('open-scan'),
            onPressed: () async {
              final r = await Navigator.of(context).push<String>(MaterialPageRoute(builder: (_) => widget.page));
              setState(() {
                got = r;
                closed = true;
              });
            },
            child: const Text('open'),
          ),
        ),
      );
}

/// A stream event reaches the page in a microtask after the add; then its frame is drawn.
Future<void> _delivered(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

String _text(WidgetTester tester, String key) => tester.widget<Text>(find.byKey(Key(key))).data!;

/// A pick from the app bar. The picture is read in another isolate, which runs in real time
/// (runAsync); then the page's answer is drawn.
Future<void> _pick(WidgetTester tester) async {
  final before = debugReceiveQrPictureIsolateRuns;
  await tester.runAsync(() async {
    await tester.tap(find.byKey(const Key('scan-qr-pick')));
    for (var i = 0; i < 2000 && debugReceiveQrPictureIsolateRuns == before; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  });
  expect(debugReceiveQrPictureIsolateRuns, before + 1, reason: 'every picked picture goes through the picture reader once');
  await tester.pump();
  await tester.pump();
}

int _crc32(List<int> bytes) {
  var c = 0xFFFFFFFF;
  for (final b in bytes) {
    c ^= b;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? (c >> 1) ^ 0xEDB88320 : c >> 1;
    }
  }
  return c ^ 0xFFFFFFFF;
}

List<int> _be32(int v) => [(v >> 24) & 0xFF, (v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF];

/// A PNG file of a few dozen bytes whose header says [width] x [height] and that holds no pixel
/// data: what a picture that would take gigabytes to decode looks like before it is decoded.
Uint8List _pngHeader(int width, int height) {
  final out = <int>[137, 80, 78, 71, 13, 10, 26, 10];
  void chunk(String type, List<int> data) {
    final body = [...type.codeUnits, ...data];
    out
      ..addAll(_be32(data.length))
      ..addAll(body)
      ..addAll(_be32(_crc32(body)));
  }

  chunk('IHDR', [..._be32(width), ..._be32(height), 8, 2, 0, 0, 0]);
  chunk('IEND', const []);
  return Uint8List.fromList(out);
}

void main() {
  testWidgets('the Receive QR shows every part in turn, about 3.5 a second, Part i / n under it, black on white in a dark theme', (tester) async {
    final code = payCode(1);
    await tester.pumpWidget(MaterialApp(theme: ThemeData.dark(), home: Scaffold(body: Center(child: ReceiveQrAnimated(code: code)))));
    final st = tester.state<ReceiveQrAnimatedState>(find.byType(ReceiveQrAnimated));
    expect(st.count, 12);
    expect(st.shown, 0);
    expect(_text(tester, 'receive-qr-part'), 'Part 1 / 12');
    await tester.pump(const Duration(milliseconds: 280));
    expect(st.shown, 0, reason: 'a part stays 285 ms');
    await tester.pump(const Duration(milliseconds: 10));
    expect(st.shown, 1, reason: 'then the next part');

    final seen = <int>{};
    for (var k = 0; k < 30; k++) {
      expect(find.byType(QrImageView), findsOneWidget, reason: 'one part at a time');
      final qr = tester.widget<QrImageView>(find.byType(QrImageView));
      expect(qr.key, Key('receive-qr-part-${st.shown + 1}'));
      expect(_text(tester, 'receive-qr-part'), 'Part ${st.shown + 1} / 12');
      expect(qr.backgroundColor, Colors.white);
      expect(qr.eyeStyle.color, Colors.black);
      expect(qr.dataModuleStyle.color, Colors.black);
      seen.add(st.shown);
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(seen, {for (var i = 0; i < 12; i++) i}, reason: 'every part is shown within 9 s');

    final square = tester.widget<Container>(find.byKey(const Key('receive-qr-square')));
    expect(square.color, Colors.white);
    expect(square.padding, EdgeInsets.all(300 / 69 * 4), reason: 'a quiet zone of 4 modules round the 61 of a part');
    expect(tester.getSize(find.byKey(const Key('receive-qr-square'))), const Size(300, 300));

    await tester.tap(find.byKey(const Key('receive-qr-pause')));
    await tester.pump();
    final held = st.shown;
    await tester.pump(const Duration(seconds: 2));
    expect(st.shown, held, reason: 'Pause holds the part shown');
    expect(find.text('Play'), findsOneWidget);
    await tester.tap(find.byKey(const Key('receive-qr-pause')));
    await tester.pump(const Duration(milliseconds: 290));
    expect(st.shown, (held + 1) % 12, reason: 'Play goes on');

    // The loop's timer ends with the widget: the test would fail on a timer still pending.
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a short code is one plain QR code with no part count and no timer', (tester) async {
    const short = 'she1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq';
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Center(child: ReceiveQrAnimated(code: short)))));
    expect(find.byType(QrImageView), findsOneWidget);
    expect(find.byKey(const Key('receive-qr-part')), findsNothing);
    expect(find.byKey(const Key('receive-qr-pause')), findsNothing);
    await tester.pump(const Duration(seconds: 1));
    expect(tester.state<ReceiveQrAnimatedState>(find.byType(ReceiveQrAnimated)).shown, 0);
  });

  testWidgets('Scan reads the parts as the camera reports them, in any order with repeats and a bad part, shows k / n, and gives back the pay code', (tester) async {
    final code = payCode(3);
    final frames = receiveQrFrames(code);
    final feed = StreamController<List<String?>>();
    await tester.pumpWidget(MaterialApp(home: _Opener(ReceiveQrScanPage(detections: feed.stream))));
    await tester.tap(find.byKey(const Key('open-scan')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('scan-qr-page')), findsOneWidget);
    expect(find.byKey(const Key('scan-qr-hint')), findsOneWidget);

    final order = [...frames]..shuffle(Random(5));
    final last = order.removeLast();
    var k = 0;
    for (final f in order) {
      // What a camera frame can hold: the part, nothing, another QR code in view.
      feed.add([f, null, 'https://example.org']);
      await _delivered(tester);
      k++;
      expect(_text(tester, 'scan-qr-progress'), '$k / 12');
      if (k % 4 == 0) {
        feed.add([order[k ~/ 2]]);
        await _delivered(tester);
        expect(_text(tester, 'scan-qr-progress'), '$k / 12', reason: 'a repeat does not count');
      }
    }
    final bad = '${last.substring(0, last.length - 1)}${last.endsWith('Q') ? 'P' : 'Q'}';
    feed.add([bad]);
    await _delivered(tester);
    expect(_text(tester, 'scan-qr-progress'), '11 / 12', reason: 'a bad part does not count');
    expect(_text(tester, 'scan-qr-note'), kReceiveQrPartRefused);
    expect(find.byKey(const Key('scan-qr-page')), findsOneWidget);

    feed.add([last]);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('scan-qr-page')), findsNothing, reason: 'the page closes once every part is read');
    final opener = tester.state<_OpenerState>(find.byType(_Opener));
    expect(opener.got, code, reason: 'the whole pay code, as the Send form takes it');
    expect(qrDecodePayCode(opener.got!).hqcPublic.length, 2241);
    // The page cancelled its listen on dispose; a close future would then never complete.
    unawaited(feed.close());
  });

  testWidgets('Scan still reads a plain pay code in one QR code at once', (tester) async {
    final code = payCode(4);
    final feed = StreamController<List<String?>>();
    await tester.pumpWidget(MaterialApp(home: _Opener(ReceiveQrScanPage(detections: feed.stream))));
    await tester.tap(find.byKey(const Key('open-scan')));
    await tester.pumpAndSettle();
    feed.add([qrPayCodeQrText(code)]);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('scan-qr-page')), findsNothing);
    expect(tester.state<_OpenerState>(find.byType(_Opener)).got, code);
    // The page cancelled its listen on dispose; a close future would then never complete.
    unawaited(feed.close());
  });

  testWidgets('a picked picture of one part says a picture holds one part and keeps the count; a picture of a plain code is read', (tester) async {
    final code = payCode(5);
    final frames = receiveQrFrames(code);
    final pictures = <Uint8List>[
      encodeReceiveQrPng(frames[4], qr: receiveQrFrameQr(frames[4])),
      encodeReceiveQrPng('hello'),
      encodeReceiveQrPng(code, qr: qrPayCodeQr(code)),
    ];
    var at = 0;
    await tester.pumpWidget(MaterialApp(home: _Opener(ReceiveQrScanPage(pickImage: () async => pictures[at++]))));
    await tester.tap(find.byKey(const Key('open-scan')));
    await tester.pumpAndSettle();

    await _pick(tester);
    expect(find.text(kReceiveQrOnePartNote), findsOneWidget);
    expect(_text(tester, 'scan-qr-progress'), '1 / 12');
    expect(find.byKey(const Key('scan-qr-page')), findsOneWidget);
    tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger)).removeCurrentSnackBar();
    await tester.pumpAndSettle();

    await _pick(tester);
    expect(find.text(kReceiveQrNotOurs), findsOneWidget);
    expect(_text(tester, 'scan-qr-progress'), '1 / 12');
    tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger)).removeCurrentSnackBar();
    await tester.pumpAndSettle();

    await _pick(tester);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('scan-qr-page')), findsNothing);
    expect(tester.state<_OpenerState>(find.byType(_Opener)).got, code);
  });

  // WH P3-2b: a picked picture is decoded (the image decode and ZXing) in another isolate, never on
  // the UI one, and a picture too large to read is refused with a plain message before it is decoded.
  test('a picked picture is read off the UI isolate', () async {
    final frames = receiveQrFrames(payCode(7));
    final png = encodeReceiveQrPng(frames[2], qr: receiveQrFrameQr(frames[2]));
    final before = debugReceiveQrPictureIsolateRuns;
    final read = await readReceiveQrPictureOffUi(png);
    expect(read.text, frames[2]);
    expect(read.tooLarge, isFalse);
    expect(debugReceiveQrPictureIsolateRuns, before + 1);
    expect(debugReceiveQrPictureIsolateStamp, isNot(identityHashCode(Isolate.current).toString()), reason: 'decoded in another isolate, not on the UI one');
  });

  test('a picture too large to read is refused unread: a file over the size cap, or a header over the pixel cap; a 12 MP photo is read', () async {
    expect(qrPictureTooLarge(Uint8List(kQrPictureMaxBytes + 1)), isTrue, reason: 'a file over the size cap');
    expect(qrPictureTooLarge(_pngHeader(20000, 20000)), isTrue, reason: 'a small file whose header says 400 megapixels');
    expect(qrPictureTooLarge(_pngHeader(4000, 3000)), isFalse, reason: 'a 12 MP photo');
    expect(qrPictureTooLarge(encodeReceiveQrPng('hello')), isFalse);
    expect(decodeQrImageText(_pngHeader(20000, 20000)), isNull, reason: 'the decoder itself refuses it, whoever calls it');
    final read = await readReceiveQrPictureOffUi(_pngHeader(20000, 20000));
    expect(read.tooLarge, isTrue);
    expect(read.text, isNull);
  });

  testWidgets('the page reads a picked picture off the UI isolate, and says in plain words when a picture is too large', (tester) async {
    final code = payCode(8);
    final frames = receiveQrFrames(code);
    final pictures = <Uint8List>[encodeReceiveQrPng(frames[1], qr: receiveQrFrameQr(frames[1])), _pngHeader(20000, 20000)];
    var at = 0;
    await tester.pumpWidget(MaterialApp(home: _Opener(ReceiveQrScanPage(pickImage: () async => pictures[at++]))));
    await tester.tap(find.byKey(const Key('open-scan')));
    await tester.pumpAndSettle();
    final ui = identityHashCode(Isolate.current).toString();
    await _pick(tester);
    expect(debugReceiveQrPictureIsolateStamp, isNot(ui), reason: 'the page read the picture in another isolate');
    expect(_text(tester, 'scan-qr-progress'), '1 / 12');
    expect(find.text(kReceiveQrOnePartNote), findsOneWidget);
    tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger)).removeCurrentSnackBar();
    await tester.pumpAndSettle();
    await _pick(tester);
    expect(find.text(kReceiveQrPictureTooLarge), findsOneWidget);
    expect(_text(tester, 'scan-qr-progress'), '1 / 12', reason: 'the count is kept');
    expect(find.byKey(const Key('scan-qr-page')), findsOneWidget);
  });

  // FUX P3-2: in the wallet the Receive QR sits in ListView(padding 16) > Card (margin 0) >
  // Padding(16), so a 360 phone gives it 296 and a 320 phone 256. The white square takes that width
  // and stays square, with a quiet zone of 4 modules of the side it has.
  for (final phone in const [360.0, 320.0]) {
    testWidgets('the Receive QR at the width a ${phone.toInt()} phone gives it is square with an even quiet zone', (tester) async {
      tester.view.physicalSize = Size(phone, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final code = payCode(6);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ListView(padding: const EdgeInsets.all(16), children: [
            Card(
              margin: EdgeInsets.zero,
              child: Padding(padding: const EdgeInsets.all(16), child: Column(children: [Center(child: ReceiveQrAnimated(code: code))])),
            ),
          ]),
        ),
      ));
      final side = phone - 64;
      final square = find.byKey(const Key('receive-qr-square'));
      expect(tester.getSize(square), Size(side, side), reason: 'the white square is square at the width it is given');
      final modules = receiveQrFrameQr(receiveQrFrames(code).first).moduleCount;
      final quiet = side / (modules + 8) * 4;
      expect(tester.widget<Container>(square).padding, EdgeInsets.all(quiet), reason: 'a quiet zone of 4 modules of the real side');
      expect(tester.getSize(find.byType(QrImageView)), Size(side - 2 * quiet, side - 2 * quiet), reason: 'the code fills the square inside the quiet zone, the same on every side');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  // FUX P3-4: one scan page. The old ScanReceiveQrPage read only the first chain's form, so wiring
  // it back to a scan button would drop a she1 part or a new-chain code without a word.
  test('one scan page: main.dart holds no other, both scan buttons open this one, and the camera is opened only here', () {
    final gui = File('lib/main.dart').readAsStringSync();
    expect(gui, isNot(contains('class ScanReceiveQrPage')), reason: 'the old scan page is gone');
    expect(gui, isNot(contains('ScanReceiveQrPage')), reason: 'and nothing names it');
    expect(RegExp(r'ReceiveQrScanPage\(pickImage: widget\.pickQrImage\)').allMatches(gui), hasLength(2),
        reason: 'the Send form and the Flow scan open the one page');
    final cameras = [
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>())
        if (f.path.endsWith('.dart') && RegExp(r'\bMobileScanner(Controller)?\(').hasMatch(f.readAsStringSync())) f.path.replaceAll(r'\', '/'),
    ];
    expect(cameras, ['lib/receive_qr_scan.dart'], reason: 'one place opens the live camera');
  });

  test('the live camera reads QR codes only, every camera frame, at 1920 x 1080', () {
    final c = receiveQrScannerController();
    expect(c.formats, [BarcodeFormat.qrCode]);
    expect(c.detectionSpeed, DetectionSpeed.noDuplicates);
    expect(c.cameraResolution, const Size(1920, 1080));
    expect(c.autoStart, isTrue);
    expect(c.facing, CameraFacing.back);
  });
}
