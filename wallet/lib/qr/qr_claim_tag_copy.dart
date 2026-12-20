// The Copy control for the wallet's public claim tag. The button copies the whole tag.
// Copied is the confirmation.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../she_figure.dart';

class QrClaimTagCopyButton extends StatefulWidget {
  const QrClaimTagCopyButton({super.key, required this.tag});

  /// The whole public claim tag. It is copied, not shortened.
  final String tag;

  @override
  State<QrClaimTagCopyButton> createState() => _QrClaimTagCopyButtonState();
}

class _QrClaimTagCopyButtonState extends State<QrClaimTagCopyButton> {
  bool _copied = false;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton(
      key: const Key('qr-claim-tag-copy'),
      onPressed: () {
        Clipboard.setData(ClipboardData(text: widget.tag));
        setState(() => _copied = true);
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Copied')));
      },
      child: SheText(_copied ? 'Copied' : 'Copy'),
    );
  }
}
