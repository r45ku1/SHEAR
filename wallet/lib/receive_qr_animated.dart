// The Receive QR as a loop of small QR codes (Owner C-1273; the part format is in
// lib/receive_qr_frames.dart): about 3.5 parts a second, "Part i / n" under it, black on white
// with a quiet zone of 4 modules whatever the theme, so each part reads off a laptop or phone
// screen. Pause holds the part shown. The Copy pay code button beside it is unchanged.
import 'dart:async';
import 'dart:math' show min;

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'receive_qr_frames.dart';
import 'she_figure.dart';

class ReceiveQrAnimated extends StatefulWidget {
  const ReceiveQrAnimated({super.key, required this.code, this.size = 300, this.period = kReceiveQrFramePeriod});

  /// The whole pay code.
  final String code;

  /// The side of the white square, quiet zone included, in logical pixels. Where the width given
  /// is less (a 360 phone's panel gives 296), the side is that width: the square stays square.
  final double size;
  final Duration period;

  @override
  State<ReceiveQrAnimated> createState() => ReceiveQrAnimatedState();
}

class ReceiveQrAnimatedState extends State<ReceiveQrAnimated> {
  late List<String> _frames;
  var _at = 0;
  var _paused = false;
  Timer? _timer;

  /// The index of the part shown (tests).
  int get shown => _at;
  int get count => _frames.length;

  @override
  void initState() {
    super.initState();
    _frames = receiveQrFrames(widget.code);
    _run();
  }

  @override
  void didUpdateWidget(ReceiveQrAnimated oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.code != widget.code || oldWidget.period != widget.period) {
      _frames = receiveQrFrames(widget.code);
      _at = 0;
      _run();
    }
  }

  void _run() {
    _timer?.cancel();
    _timer = null;
    if (_paused || _frames.length < 2) return;
    _timer = Timer.periodic(widget.period, (_) {
      if (!mounted) return;
      setState(() => _at = (_at + 1) % _frames.length);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _timer = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final frame = _frames[_at];
    final qr = receiveQrFrameQr(frame);
    final many = _frames.length > 1;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // The side is the width given when that is less than [ReceiveQrAnimated.size], and the quiet
        // zone is 4 modules of that side, so the code sits square in the middle of a white square.
        LayoutBuilder(
          builder: (context, constraints) {
            final side = constraints.maxWidth.isFinite ? min(widget.size, constraints.maxWidth) : widget.size;
            final quiet = side / (qr.moduleCount + 8) * 4;
            return Container(
              key: const Key('receive-qr-square'),
              width: side,
              height: side,
              color: Colors.white,
              padding: EdgeInsets.all(quiet),
              child: QrImageView.withQr(
                key: Key('receive-qr-part-${_at + 1}'),
                qr: qr,
                padding: EdgeInsets.zero,
                backgroundColor: Colors.white,
                gapless: true,
                eyeStyle: const QrEyeStyle(eyeShape: QrEyeShape.square, color: Colors.black),
                dataModuleStyle: const QrDataModuleStyle(dataModuleShape: QrDataModuleShape.square, color: Colors.black),
                semanticsLabel: many ? 'Pay code QR, part ${_at + 1} of ${_frames.length}' : 'Pay code QR',
              ),
            );
          },
        ),
        if (many) ...[
          const SizedBox(height: 6),
          SheText('Part ${_at + 1} / ${_frames.length}', key: const Key('receive-qr-part')),
          const SizedBox(height: 2),
          const SheText('Hold the phone camera on the code until every part is read.', textAlign: TextAlign.center),
          TextButton(
            key: const Key('receive-qr-pause'),
            onPressed: () => setState(() {
              _paused = !_paused;
              _run();
            }),
            child: SheText(_paused ? 'Play' : 'Pause'),
          ),
        ],
      ],
    );
  }
}
