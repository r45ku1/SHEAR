// Scan receive QR (Owner C-1273): reads an animated receive QR part by part, in any order, with
// the count shown as it rises ("4 / 12"), and gives back the pay code once every part is read
// (lib/receive_qr_frames.dart). A QR code that holds a plain pay code is read at once, as before.
//
// Live camera on Android, iOS and macOS (mobile_scanner). Its settings, all in
// [receiveQrScannerController] and the MobileScanner below:
// - formats: QR only (MobileScannerController.formats), so ML Kit runs one detector.
// - detectionSpeed: noDuplicates. Every camera frame is analysed and a QR text is reported when
//   it differs from the last one, so each part of the loop reaches the reader as it comes into
//   view. The default (normal) reports at most one result every 250 ms, which can miss parts
//   shown 285 ms each.
// - cameraResolution: 1920 x 1080 for the analysis stream (Android only; the plugin's own
//   fallback when none is given, set here so it does not depend on the plugin's default).
// - focus: CameraX keeps continuous autofocus; MobileScanner.tapToFocus lets a tap focus on the
//   code as well.
// Windows and Linux have no mobile_scanner plugin: a picked picture is read instead. A picture
// holds one part of an animated code, so the page says so and keeps the count. The picture is
// decoded in another isolate (readReceiveQrPictureOffUi), never on the UI one, and a picture over
// kQrPictureMaxBytes or kQrPictureMaxPixels (lib/shear_qr.dart) is refused before it is decoded.
import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'receive_qr_frames.dart';
import 'she_figure.dart';
import 'shear_qr.dart';

const String kReceiveQrOnePartNote =
    'A picture holds one part of an animated code. Scan the code on the screen with the camera, or copy and paste the pay code.';
const String kReceiveQrNotOurs = 'Not a Shear receive QR.';
const String kReceiveQrPartRefused = 'A part did not read cleanly. Keep the camera on the code.';
const String kReceiveQrPictureTooLarge = 'That picture is too large to read. Choose a screenshot of the code, or a smaller photo of it.';

/// What reading a picked picture gave: the text of the QR code in it (null: none read), or
/// [tooLarge] when the picture is refused for its size ([qrPictureTooLarge]) before it is decoded.
/// [stamp] names the isolate the picture was read in.
class ReceiveQrPictureRead {
  const ReceiveQrPictureRead({this.text, this.tooLarge = false, this.stamp = ''});
  final String? text;
  final bool tooLarge;
  final String stamp;
}

/// Reads a picked picture: the size bound first, then the image decode and ZXing. That is heavy (a
/// 12 MP photo takes a second or more), so the page runs it through [readReceiveQrPictureOffUi].
ReceiveQrPictureRead readReceiveQrPicture(Uint8List bytes) {
  final stamp = identityHashCode(Isolate.current).toString();
  if (qrPictureTooLarge(bytes)) return ReceiveQrPictureRead(tooLarge: true, stamp: stamp);
  return ReceiveQrPictureRead(text: decodeQrImageText(bytes), stamp: stamp);
}

/// How many picked pictures [readReceiveQrPictureOffUi] has read, and the isolate the last one was
/// read in (tests: never the UI isolate).
int debugReceiveQrPictureIsolateRuns = 0;
String debugReceiveQrPictureIsolateStamp = '';

/// [readReceiveQrPicture] in another isolate, so the UI keeps drawing while a picture is decoded.
Future<ReceiveQrPictureRead> readReceiveQrPictureOffUi(Uint8List bytes) async {
  final read = await Isolate.run(() => readReceiveQrPicture(bytes), debugName: 'qr-picture');
  debugReceiveQrPictureIsolateRuns += 1;
  debugReceiveQrPictureIsolateStamp = read.stamp;
  return read;
}

/// The live camera's settings (see the top of this file).
MobileScannerController receiveQrScannerController() => MobileScannerController(
      formats: const [BarcodeFormat.qrCode],
      detectionSpeed: DetectionSpeed.noDuplicates,
      cameraResolution: const Size(1920, 1080),
    );

bool receiveQrLiveCamera() {
  if (kIsWeb) return true;
  return Platform.isAndroid || Platform.isIOS || Platform.isMacOS;
}

class ReceiveQrScanPage extends StatefulWidget {
  const ReceiveQrScanPage({super.key, this.pickImage, this.detections});

  /// Production: FilePicker. Tests give the bytes of a picture.
  final Future<Uint8List?> Function()? pickImage;

  /// Tests: the QR texts of each camera frame, in place of the live camera.
  final Stream<List<String?>>? detections;

  @override
  State<ReceiveQrScanPage> createState() => ReceiveQrScanPageState();
}

class ReceiveQrScanPageState extends State<ReceiveQrScanPage> {
  final ReceiveQrAssembler _parts = ReceiveQrAssembler();
  ReceiveQrStep? _last;
  String? _note;
  var _done = false;
  MobileScannerController? _controller;
  StreamSubscription<List<String?>>? _feed;

  @override
  void initState() {
    super.initState();
    final d = widget.detections;
    if (d != null) {
      _feed = d.listen(handleDetections);
    } else if (receiveQrLiveCamera()) {
      _controller = receiveQrScannerController();
    }
  }

  @override
  void dispose() {
    unawaited(_feed?.cancel());
    _controller?.dispose();
    super.dispose();
  }

  void _finish(String code) {
    if (_done || !mounted) return;
    _done = true;
    Navigator.pop(context, code);
  }

  /// The QR texts the camera read in one frame. Returns the pay code once it is whole.
  String? handleDetections(Iterable<String?> raws) {
    if (_done) return null;
    ReceiveQrStep? seen;
    for (final raw in raws) {
      if (raw == null || raw.isEmpty) continue;
      final step = _parts.add(raw);
      if (step.kind == ReceiveQrStepKind.done) {
        _finish(step.code!);
        return step.code;
      }
      if (step.kind != ReceiveQrStepKind.notOurs) seen = step;
    }
    if (seen != null && mounted) {
      final s = seen;
      setState(() {
        _last = s;
        _note = s.kind == ReceiveQrStepKind.refused ? kReceiveQrPartRefused : null;
      });
    }
    return null;
  }

  /// The picked picture's bytes, or none when nothing was picked. [tooLarge] when the file is over
  /// [kQrPictureMaxBytes]: it is then not read into memory at all.
  Future<({Uint8List? bytes, bool tooLarge})> _readPickedImage() async {
    if (widget.pickImage != null) return (bytes: await widget.pickImage!(), tooLarge: false);
    // The bytes come with the pick only where a picked file has no path (web); elsewhere the size
    // of the file is checked before it is read.
    final r = await FilePicker.platform.pickFiles(type: FileType.image, withData: kIsWeb);
    if (r == null || r.files.isEmpty) return (bytes: null, tooLarge: false);
    final f = r.files.single;
    if (f.size > kQrPictureMaxBytes) return (bytes: null, tooLarge: true);
    if (f.bytes != null && f.bytes!.isNotEmpty) return (bytes: f.bytes, tooLarge: false);
    final path = f.path;
    if (path == null || path.isEmpty) return (bytes: null, tooLarge: false);
    final file = File(path);
    if (await file.length() > kQrPictureMaxBytes) return (bytes: null, tooLarge: true);
    return (bytes: await file.readAsBytes(), tooLarge: false);
  }

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: SheText(text)));
  }

  var _reading = false;

  Future<void> _pickQrImage() async {
    if (_done || _reading) return;
    _reading = true;
    try {
      final picked = await _readPickedImage();
      if (picked.tooLarge) return _say(kReceiveQrPictureTooLarge);
      final bytes = picked.bytes;
      if (bytes == null || bytes.isEmpty) return;
      final read = await readReceiveQrPictureOffUi(bytes);
      if (_done) return;
      if (read.tooLarge) return _say(kReceiveQrPictureTooLarge);
      final text = read.text;
      final step = text == null ? null : _parts.add(text);
      if (step != null && step.kind == ReceiveQrStepKind.done) return _finish(step.code!);
      if (!mounted) return;
      final part = step != null && (step.kind == ReceiveQrStepKind.part || step.kind == ReceiveQrStepKind.duplicate);
      if (part) setState(() => _last = step);
      _say(part ? kReceiveQrOnePartNote : kReceiveQrNotOurs);
    } finally {
      _reading = false;
    }
  }

  Widget _progress(BuildContext context) {
    final step = _last;
    final text = step == null ? null : receiveQrProgressText(step);
    return Card(
      key: const Key('scan-qr-progress-card'),
      margin: const EdgeInsets.all(16),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (text == null)
              const SheText('Point the camera at the receive QR.', key: Key('scan-qr-hint'), textAlign: TextAlign.center)
            else ...[
              SheText(text, key: const Key('scan-qr-progress'), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              LinearProgressIndicator(value: step!.total == null ? null : step.have / step.total!),
            ],
            if (_note != null) ...[
              const SizedBox(height: 6),
              SheText(_note!, key: const Key('scan-qr-note'), textAlign: TextAlign.center),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    final Widget body;
    if (widget.detections != null) {
      body = Center(child: _progress(context));
    } else if (controller != null) {
      body = Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(
            controller: controller,
            tapToFocus: true,
            errorBuilder: (context, error) => Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: SheText('Allow camera so Shear can scan a receive QR. ${error.errorCode}', textAlign: TextAlign.center),
              ),
            ),
            onDetect: (capture) => handleDetections(capture.barcodes.map((b) => b.rawValue)),
          ),
          Align(alignment: Alignment.bottomCenter, child: _progress(context)),
        ],
      );
    } else {
      body = Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SheText('No live camera on this desktop. Choose a photo of a Continuum receive QR.', textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton(key: const Key('scan-qr-pick-button'), onPressed: _pickQrImage, child: const SheText('Choose QR image')),
              if (_last != null) _progress(context),
            ],
          ),
        ),
      );
    }
    return Scaffold(
      key: const Key('scan-qr-page'),
      appBar: AppBar(
        title: const SheText('Scan receive QR'),
        actions: [
          IconButton(
            key: const Key('scan-qr-pick'),
            tooltip: 'Choose QR image',
            onPressed: _pickQrImage,
            icon: const Icon(Icons.photo_library_outlined),
          ),
        ],
      ),
      body: body,
    );
  }
}
