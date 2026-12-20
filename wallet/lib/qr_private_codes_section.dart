// Closure (settings): the "Private codes" part (Owner, 16 Dec: "a part in Closure (settings tab)
// to create and enter the private code"; rulings PL-5 C and PL-8 C). The rules are in
// lib/qr/qr_private_codes.dart; this is the desktop screen for them. Android builds its own screen
// on the same functions.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'qr/qr_keys.dart';
import 'qr/qr_pay_code.dart';
import 'qr/qr_private_codes.dart';
import 'qr/qr_suite.dart';

const String kPrivateCodesAbout =
    'A private code is a second she1 that cannot be matched to your main she1 or to another '
    'private code. Give one to someone who must not be able to link you to your other codes. '
    'Each private code adds restore time: the wallet tries one more key on every note.';

const String kNeverMadeLabel = 'I never made a private code';
const String kNeverMadeNote =
    'Off: a restore looks for coins sent to all 8 private codes as well, which takes longer. '
    'On: only your main code is searched, plus any private code you enter here. If you did make '
    'one, its coins stay hidden until you turn this off or enter the code. They are not lost.';

/// The characters of a whole she1 code: she1, the 2,370 bytes in 5-bit groups, the checksum.
const int kPayCodeChars = 4 + (qrPayCodeBytes * 8 + 4) ~/ 5 + 6;

/// What a refusal means, in plain words.
String privateCodeRefusal(String reason) => switch (reason) {
      'qr_private_codes_full' => 'All 8 private codes are made.',
      'qr_private_code_main' => 'That is your main she1, not a private code.',
      'qr_private_code_not_ours' => 'That code is not one of this wallet\'s private codes.',
      _ when reason.startsWith('qr_pay_code_checksum') => 'That code has a changed character. Copy it again.',
      _ when reason.startsWith('qr_pay_code') => 'That is not a whole she1 code.',
      _ => 'That code cannot be entered.',
    };

class QrPrivateCodesSection extends StatefulWidget {
  const QrPrivateCodesSection({
    super.key,
    required this.keys,
    required this.codes,
    required this.tipHeight,
    required this.onChanged,
  });

  /// Null until the wallet is open on the new chain.
  final QrWalletKeys? keys;
  final QrPrivateCodes? codes;

  /// The checked tip; null until the wallet has reached it (a code is tried from the block it is
  /// made in, so none is made before the tip is known).
  final int? tipHeight;

  /// The codes changed: keep them in the wallet file.
  final void Function(QrPrivateCodes codes) onChanged;

  @override
  State<QrPrivateCodesSection> createState() => _QrPrivateCodesSectionState();
}

class _QrPrivateCodesSectionState extends State<QrPrivateCodesSection> {
  final _enterCtrl = TextEditingController();
  String? _error;
  int? _shown;

  @override
  void dispose() {
    _enterCtrl.dispose();
    super.dispose();
  }

  void _create() {
    final keys = widget.keys, codes = widget.codes, tip = widget.tipHeight;
    if (keys == null || codes == null || tip == null) return;
    try {
      final made = codes.make(keys, height: tip);
      widget.onChanged(codes);
      setState(() {
        _error = null;
        _shown = made.slot;
      });
    } on QrError catch (e) {
      setState(() => _error = privateCodeRefusal(e.reason));
    }
  }

  void _enter() {
    final keys = widget.keys, codes = widget.codes;
    if (keys == null || codes == null) return;
    try {
      final got = codes.enter(keys, _enterCtrl.text);
      widget.onChanged(codes);
      _enterCtrl.clear();
      setState(() {
        _error = null;
        _shown = got.slot;
      });
    } on QrError catch (e) {
      // A paste that is not a whole code at all says so, not that a character changed.
      final whole = _enterCtrl.text.trim().length == kPayCodeChars;
      setState(() => _error = privateCodeRefusal(!whole && e.reason.startsWith('qr_pay_code') ? 'qr_pay_code_length' : e.reason));
    }
  }

  @override
  Widget build(BuildContext context) {
    final keys = widget.keys, codes = widget.codes;
    final bold = const TextStyle(fontWeight: FontWeight.w700);
    if (keys == null || codes == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        key: const Key('closure-private-codes'),
        children: [
          Text('Private codes', style: bold),
          const Text('Open the wallet on the testnet to make or enter a private code.', key: Key('closure-private-codes-closed')),
        ],
      );
    }
    final list = codes.list(keys);
    final full = list.length >= qrPrivateCodeSlots;
    final shown = list.where((c) => c.slot == _shown).firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      key: const Key('closure-private-codes'),
      children: [
        Text('Private codes', style: bold),
        const Text(kPrivateCodesAbout),
        const SizedBox(height: 4),
        Text('${list.length} of $qrPrivateCodeSlots made', key: const Key('closure-private-codes-count')),
        const SizedBox(height: 8),
        FilledButton(
          key: const Key('closure-private-code-create'),
          onPressed: full || widget.tipHeight == null ? null : _create,
          child: const Text('Create a private code'),
        ),
        if (widget.tipHeight == null && !full)
          const Text('A private code can be made once the wallet has reached the tip.', key: Key('closure-private-code-wait')),
        const SizedBox(height: 8),
        TextField(
          key: const Key('closure-private-code-enter-field'),
          controller: _enterCtrl,
          minLines: 1,
          maxLines: 3,
          decoration: const InputDecoration(
            labelText: 'Enter a private code you made before',
            helperText: 'Paste the whole she1. Only this wallet\'s own private codes are taken.',
          ),
        ),
        const SizedBox(height: 4),
        OutlinedButton(
          key: const Key('closure-private-code-enter'),
          onPressed: _enter,
          child: const Text('Enter'),
        ),
        if (_error != null)
          Text(_error!, key: const Key('closure-private-code-error'), style: TextStyle(color: Theme.of(context).colorScheme.error)),
        // The restore tick: on a restored wallet only, since a wallet made here knows its codes.
        if (codes.isRestored)
          CheckboxListTile(
            key: const Key('closure-private-codes-never-made'),
            contentPadding: EdgeInsets.zero,
            value: codes.neverMade,
            title: const Text(kNeverMadeLabel),
            subtitle: const Text(kNeverMadeNote),
            onChanged: (v) {
              codes.neverMade = v ?? false;
              widget.onChanged(codes);
              setState(() {});
            },
          ),
        for (final c in list)
          ListTile(
            key: Key('closure-private-code-${c.slot}'),
            contentPadding: EdgeInsets.zero,
            title: Text('Private code ${c.slot}   ${c.fingerprint}'),
            subtitle: Text('Searched from block ${c.fromHeight}'),
            trailing: IconButton(
              tooltip: 'Copy',
              icon: const Icon(Icons.copy, size: 18),
              onPressed: () => Clipboard.setData(ClipboardData(text: c.text)),
            ),
            onTap: () => setState(() => _shown = c.slot),
          ),
        if (shown != null) ...[
          const SizedBox(height: 8),
          Text('Private code ${shown.slot}', style: bold),
          Text('Fingerprint ${shown.fingerprint}. Check it with the person you give the code to.'),
          const SizedBox(height: 4),
          Center(
            child: Container(
              color: Colors.white,
              padding: const EdgeInsets.all(8),
              child: QrImageView.withQr(
                key: const Key('closure-private-code-qr'),
                qr: qrPayCodeQr(shown.text),
                size: 320,
              ),
            ),
          ),
          SizedBox(
            height: 96,
            child: SingleChildScrollView(child: SelectableText(shown.text, key: const Key('closure-private-code-text'))),
          ),
          TextButton.icon(
            key: const Key('closure-private-code-copy'),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: shown.text));
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Copied')));
              }
            },
            icon: const Icon(Icons.copy, size: 18),
            label: const Text('Copy the whole code'),
          ),
        ],
      ],
    );
  }

}
