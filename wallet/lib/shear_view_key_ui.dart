import 'package:flutter/material.dart';

import 'shear_view_key.dart';

/// Export control. The warning and the spend limit are on screen before the
/// key. The button stays off until the warning is acknowledged.
class ViewKeyExportPanel extends StatefulWidget {
  const ViewKeyExportPanel({
    super.key,
    required this.warning,
    required this.spendsNotice,
    required this.onExport,
  });

  final String warning;
  final String spendsNotice;
  final String? Function() onExport;

  @override
  State<ViewKeyExportPanel> createState() => _ViewKeyExportPanelState();
}

class _ViewKeyExportPanelState extends State<ViewKeyExportPanel> {
  bool _ack = false;
  String? _token;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(widget.warning, key: const Key('view-key-warning')),
        const SizedBox(height: 8),
        Text(widget.spendsNotice, key: const Key('view-key-spends-notice')),
        CheckboxListTile(
          key: const Key('view-key-ack'),
          contentPadding: EdgeInsets.zero,
          value: _ack,
          onChanged: (v) => setState(() => _ack = v ?? false),
          controlAffinity: ListTileControlAffinity.leading,
          title: const Text(
            'I understand. This key cannot spend, cannot see spends, and must not be sent anywhere.',
          ),
        ),
        FilledButton(
          key: const Key('view-key-export'),
          onPressed: _ack
              ? () => setState(() {
                    _token = widget.onExport();
                  })
              : null,
          child: const Text('Export view key'),
        ),
        if (_token != null) ...[
          const SizedBox(height: 8),
          const Text('View key. Keep it on this device.'),
          SelectableText(_token!, key: const Key('view-key-export-token')),
          TextButton(
            key: const Key('view-key-hide'),
            onPressed: () => setState(() => _token = null),
            child: const Text('Hide view key'),
          ),
        ],
      ],
    );
  }
}

class ViewOnlyBanner extends StatelessWidget {
  const ViewOnlyBanner({super.key});

  @override
  Widget build(BuildContext context) {
    return const Text(
      kViewOnlySpendsNotice,
      key: Key('view-only-cannot-send'),
    );
  }
}

class ViewKeyImportDialog extends StatelessWidget {
  const ViewKeyImportDialog({super.key, required this.controller});

  final TextEditingController controller;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Watch a view key'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(kViewOnlySpendsNotice),
          const SizedBox(height: 12),
          TextField(
            key: const Key('view-key-import-field'),
            controller: controller,
            decoration: const InputDecoration(labelText: 'View key'),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('view-key-import-go'),
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Watch'),
        ),
      ],
    );
  }
}
