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
// holds one part of an animated code, so the page says so and keeps the count.
import 'dart:async';
import 'dart:io';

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

  Future<Uint8List?> _readPickedImage() async {
    if (widget.pickImage != null) return widget.pickImage!();
    final r = await FilePicker.platform.pickFiles(type: FileType.image, withData: true);
    if (r == null || r.files.isEmpty) return null;
    final f = r.files.single;
    if (f.bytes != null && f.bytes!.isNotEmpty) return f.bytes;
    final path = f.path;
    if (path == null || path.isEmpty) return null;
    return File(path).readAsBytes();
  }

  Future<void> _pickQrImage() async {
    if (_done) return;
    final bytes = await _readPickedImage();
    if (bytes == null || bytes.isEmpty) return;
    final text = decodeQrImageText(bytes);
    final step = text == null ? null : _parts.add(text);
    if (step != null && step.kind == ReceiveQrStepKind.done) return _finish(step.code!);
    if (!mounted) return;
    final part = step != null && (step.kind == ReceiveQrStepKind.part || step.kind == ReceiveQrStepKind.duplicate);
    if (part) setState(() => _last = step);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: SheText(part ? kReceiveQrOnePartNote : kReceiveQrNotOurs)));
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
