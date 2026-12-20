// The worker tag: the name a wallet's miner uses at a pool, and the name the wallet asks that
// pool for its sealed shares under (C-1237). By default it is made from the wallet's seed and
// its network's name by a one-way hash, so a new install or a restore on another device has
// the same tag and picks its shares up again with nothing to do. The pool sees the tag and
// cannot go from it to the seed, a key or a pay code; a pool of another network sees another
// tag. What it does learn: two installs of one wallet show it the same tag. A user who does
// not want that makes a random tag. A miner that already runs under another tag is attached by
// pasting it.
import 'dart:convert' show utf8;
import 'dart:math' as math;

import 'package:crypto/crypto.dart' show sha384;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../she_figure.dart';
import 'qr_worker_tag_rule.dart';

const String _alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-';
const String _domain = 'shear worker tag v1';

/// The wallet's own worker tag on `network` (its name, as shear-testnet-q1): 24 characters of
/// A-Z, a-z, 0-9, _ and -, six bits of each of the first 24 bytes of
/// SHA-384(domain, 0, network, 0, a counter, the seed). The counter is 0 unless that tag is one
/// no pool takes (it reads as an address); then the next counter is tried. The hash is under
/// its own domain text: it is no key, address or tag the chain knows. The bytes hashed hold
/// the seed and are cleared before this returns.
String qrSeedWorkerTag(Uint8List seed, {required String network}) {
  if (seed.length != 32) throw ArgumentError('qr_worker_tag_seed');
  if (network.isEmpty) throw ArgumentError('qr_worker_tag_network');
  final head = [...utf8.encode(_domain), 0, ...utf8.encode(network), 0];
  final input = Uint8List(head.length + 1 + 32)
    ..setRange(0, head.length, head)
    ..setRange(head.length + 1, head.length + 33, seed);
  try {
    for (var n = 0; n < 256; n++) {
      input[head.length] = n;
      final h = sha384.convert(input).bytes;
      final tag = String.fromCharCodes([for (var i = 0; i < 24; i++) _alphabet.codeUnitAt(h[i] & 63)]);
      if (qrWorkerTagOk(tag)) return tag;
    }
    throw StateError('qr_worker_tag');
  } finally {
    input.fillRange(0, input.length, 0);
  }
}

/// A random worker tag: 24 characters of the same alphabet, each drawn from `random`; drawn
/// again while it is a text no pool takes (one that starts as an address does).
String qrRandomWorkerTag(math.Random random) {
  for (;;) {
    final tag = String.fromCharCodes([for (var i = 0; i < 24; i++) _alphabet.codeUnitAt(random.nextInt(_alphabet.length))]);
    if (qrWorkerTagOk(tag)) return tag;
  }
}

/// The tag the wallet asks under: the one the user set, when a pool takes it, else the
/// wallet's own (`own`, from [qrSeedWorkerTag]; empty while no wallet is unlocked).
String qrEffectiveWorkerTag({required String set, required String own}) {
  final s = set.trim();
  return qrWorkerTagOk(s) ? s : own;
}

const String kQrWorkerTagAbout = 'The name your miner uses on a pool; this wallet looks for your shares under it. If your miner already runs under another tag, paste that tag below.';
const String kQrWorkerTagOwn =
    'This is this wallet\'s own tag, made from your seed by a one-way hash: a pool cannot go from it to your seed or your coin, and every install of this '
    'wallet has the same tag, so a restore finds your shares again. A pool can therefore tell that those installs are one wallet. To avoid that, generate a random one before the wallet first asks a pool.';
const String kQrWorkerTagSet =
    'This tag was pasted or generated, or came with a backup; it does not come from your seed. It is kept on this device and in a shewall.bin backup. A restore from the seed words alone goes back to this wallet\'s own tag.';
const String kQrWorkerTagRefused = 'That is not a worker tag. A tag is 1 to 32 characters of A-Z, a-z, 0-9, _ and -, and never an address.';
const String kQrWorkerTagNotSaved = 'The tag could not be saved. Unlock the wallet and try again.';

/// Flux, the worker tag: the tag in use, a field to paste another, and the ways back.
class QrWorkerTagSection extends StatefulWidget {
  const QrWorkerTagSection({super.key, required this.tag, required this.ownTag, required this.onSet, required this.onNew, required this.onOwn});

  /// The tag in use; empty while no wallet is open and none was set.
  final String tag;

  /// The open wallet's own tag ([qrSeedWorkerTag]); empty while no wallet is open.
  final String ownTag;
  final Future<void> Function(String tag) onSet;
  final Future<void> Function() onNew;
  final Future<void> Function() onOwn;

  @override
  State<QrWorkerTagSection> createState() => _QrWorkerTagSectionState();
}

class _QrWorkerTagSectionState extends State<QrWorkerTagSection> {
  final TextEditingController _field = TextEditingController();
  String? _note;

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  Future<void> _set() async {
    final tag = _field.text.trim();
    if (!qrWorkerTagOk(tag)) {
      setState(() => _note = kQrWorkerTagRefused);
      return;
    }
    await _run(() async {
      await widget.onSet(tag);
      _field.clear();
    });
  }

  /// One of the section's actions; a failure to save is said here, never left unhandled.
  Future<void> _run(Future<void> Function() action) async {
    String? note;
    try {
      await action();
    } catch (_) {
      note = kQrWorkerTagNotSaved;
    }
    if (mounted) setState(() => _note = note);
  }

  @override
  Widget build(BuildContext context) {
    final onOwn = widget.ownTag.isNotEmpty && widget.tag == widget.ownTag;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SheText('Worker tag', style: TextStyle(fontWeight: FontWeight.w600)),
        const SheText(kQrWorkerTagAbout),
        if (widget.tag.isNotEmpty) SheText(onOwn ? kQrWorkerTagOwn : kQrWorkerTagSet),
        if (widget.tag.isNotEmpty) SelectableText(widget.tag, key: const Key('qr-worker-tag')),
        Wrap(
          spacing: 8,
          children: [
            if (widget.tag.isNotEmpty)
              OutlinedButton(
                key: const Key('qr-worker-tag-copy'),
                onPressed: () => Clipboard.setData(ClipboardData(text: widget.tag)),
                child: const SheText('Copy'),
              ),
            if (widget.ownTag.isNotEmpty && !onOwn)
              OutlinedButton(
                key: const Key('qr-worker-tag-own'),
                onPressed: () => _run(widget.onOwn),
                child: const SheText('Back to this wallet\'s own tag'),
              ),
            OutlinedButton(
              key: const Key('qr-worker-tag-new'),
              onPressed: () => _run(widget.onNew),
              child: const SheText('Generate a random one'),
            ),
          ],
        ),
        TextField(
          key: const Key('qr-worker-tag-field'),
          controller: _field,
          autocorrect: false,
          enableSuggestions: false,
          maxLines: 1,
          decoration: const InputDecoration(labelText: 'My miner\'s worker tag'),
          onSubmitted: (_) => _set(),
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton(
            key: const Key('qr-worker-tag-set'),
            onPressed: _set,
            child: const SheText('Use this tag'),
          ),
        ),
        if (_note != null) SheText(_note!, key: const Key('qr-worker-tag-note')),
      ],
    );
  }
}
