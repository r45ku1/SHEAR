// The Copy control for the wallet's main she1. The button copies the whole code.
// The fingerprint stays on screen. Copied is the confirmation.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../she_figure.dart';

class QrPayCodeCopyButton extends StatefulWidget {
  const QrPayCodeCopyButton({super.key, required this.code});

  /// The whole she1. It is copied, not painted.
  final String code;

  @override
  State<QrPayCodeCopyButton> createState() => _QrPayCodeCopyButtonState();
}

class _QrPayCodeCopyButtonState extends State<QrPayCodeCopyButton> {
  bool _copied = false;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton(
      key: const Key('qr-pay-code-copy'),
      onPressed: () {
        Clipboard.setData(ClipboardData(text: widget.code));
        setState(() => _copied = true);
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Copied')));
      },
      child: SheText(_copied ? 'Copied' : 'Copy'),
    );
  }
}
