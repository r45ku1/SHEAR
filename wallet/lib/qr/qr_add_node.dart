// Add Node (C-1095), on the existing screen: a public-node choice, and the
// host:port field only when the user picks their own node.
import 'package:flutter/material.dart';

import '../she_figure.dart';
import 'qr_closest.dart';

const String kQrOwnNode = 'My own node';

/// The public Sentinel, then "My own node".
List<String> qrPublicNodeChoices() => [
      for (final host in qrPublicSentinelHosts) '$host:$qrPublicSentinelPort',
      kQrOwnNode,
    ];

class QrAddNodeFields extends StatelessWidget {
  const QrAddNodeFields({
    super.key,
    required this.selection,
    required this.onSelection,
    required this.ownNode,
    required this.onAdd,
  });

  /// The choice shown: one of [qrPublicNodeChoices].
  final String selection;
  final ValueChanged<String> onSelection;
  final TextEditingController ownNode;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final choices = qrPublicNodeChoices();
    final shown = choices.contains(selection) ? selection : null;
    final own = shown == kQrOwnNode;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButton<String>(
          key: const Key('qr-node-choice'),
          isExpanded: true,
          value: shown,
          hint: const SheText('Public node'),
          items: [for (final choice in choices) DropdownMenuItem(value: choice, child: SheText(choice))],
          onChanged: (value) {
            if (value != null) onSelection(value);
          },
        ),
        TextField(
          key: const Key('qr-node-field'),
          controller: ownNode,
          enabled: own,
          decoration: const InputDecoration(labelText: 'Node (host:port)'),
          onSubmitted: own ? (_) => onAdd() : null,
        ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(key: const Key('qr-node-add'), onPressed: onAdd, child: const SheText('Add')),
        ),
      ],
    );
  }
}
