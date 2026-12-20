// The token launchpad tab (R167; docs/qr/R09-QUILL-TOKEN-SPEC.md section 2.7): a thin screen over
// the Rust core (qr_launchpad.dart), in the wallet's own layout. It appears under Vortex only
// when its vortice key is entered (C-954).
//
// The creator phrase is made on this device and shown once, at the first creation, to be written
// down; on a new install it is entered again, in a field whose words are hidden until shown. The
// words are plain text, never selectable, so they never reach the clipboard (C-1169). The wallet
// file keeps only the creator secret; the words shown are dropped when written down, and a secret
// that is not kept (the save fails, or the tab closes first) is wiped. The stretch from phrase to
// secret runs on a worker isolate, never the UI isolate, with the tab busy meanwhile.
// Figures are the chain's (C-519): a token's balance only from notes this wallet opens, with the
// name and decimals the registry gives, in integer base units shown with those decimals (C-590).
// Until the chain keeps a token registry and takes the `issue` kind (R10), every check runs here
// and nothing is sent.
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'qr_launchpad.dart';
import 'qr_suite.dart';

const String kQrLaunchpadNoRegistry = 'The chain keeps no token registry yet, so no token is shown here.';
const String kQrLaunchpadNotYet = 'Every check passes. The chain does not take token creations or issuances yet, so nothing was sent and no levy was paid.';
const String kQrLaunchpadNotKnown = 'Not known until the wallet is at the tip.';
const String kQrLaunchpadLevy = 'Levy: 0.001 SHE. Every creation and every later issuance pays exactly this, the levy ceiling.';
const String kQrLaunchpadPhraseOnce =
    'Write these 24 words down, in order, now. They are shown this once. On a new install they are the only way to issue more of your tokens, '
    'and anyone who has them can issue your tokens. They hold no SHE and recover no SHE.';
const String kQrLaunchpadPhraseHeld = 'Your creator secret is held in this wallet file.';
const String kQrLaunchpadNotKept =
    'The wallet file could not be written, so the creator secret was not kept. If you wrote the 24 words down, enter them below to try again.';
const String kQrLaunchpadBusy = 'Working out your creator secret from the 24 words.';
const String kQrLaunchpadNoMint = 'A token is never SHE: this vortice cannot make SHE.';

Uint8List qrSecureEntropy() {
  final r = Random.secure();
  return Uint8List.fromList(List<int>.generate(32, (_) => r.nextInt(256)));
}

class QrLaunchpadPanel extends StatefulWidget {
  const QrLaunchpadPanel({
    super.key,
    required this.registry,
    required this.creator,
    required this.saveCreator,
    required this.balanceOf,
    this.entropy = qrSecureEntropy,
    this.stretch = qrCreatorSecretAway,
  });

  /// The token registry the chain keeps, or [QrTokenRegistry.unknown].
  final QrTokenRegistry registry;

  /// The creator secret the wallet file holds (hex), or null.
  final String? creator;

  /// Keeps the creator secret in the wallet file.
  final Future<void> Function(String creatorHex) saveCreator;

  /// A token's chain-proven balance in base units, or null while it is not known.
  final BigInt? Function(Uint8List tag) balanceOf;

  /// 32 random bytes for a new creator phrase.
  final Uint8List Function() entropy;

  /// The creator secret of a phrase, worked out off the UI isolate.
  final Future<QrCreatorSecret> Function(String phrase) stretch;

  @override
  State<QrLaunchpadPanel> createState() => _QrLaunchpadPanelState();
}

class _QrLaunchpadPanelState extends State<QrLaunchpadPanel> {
  QrCreatorSecret? _secret;
  QrCreatorSecret? _pending;
  List<String>? _shown;
  bool _wrote = false;
  bool _hidden = true;
  bool _busy = false;
  String? _phraseLine, _createLine, _issueLine;
  int _issuePick = 0;
  final _reclaim = TextEditingController();
  final _name = TextEditingController();
  final _decimals = TextEditingController(text: '0');
  final _max = TextEditingController();
  final _amount = TextEditingController();
  final _issueAmount = TextEditingController();

  @override
  void initState() {
    super.initState();
    final hex = widget.creator;
    if (hex != null && hex.isNotEmpty) {
      try {
        _secret = QrCreatorSecret.fromHex(hex);
      } on QrError {
        _secret = null;
      }
    }
  }

  @override
  void dispose() {
    _secret?.wipe();
    _pending?.wipe();
    _shown?.clear();
    _reclaim.clear();
    for (final c in [_reclaim, _name, _decimals, _max, _amount, _issueAmount]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _makePhrase() async {
    if (_busy) return;
    final e = widget.entropy();
    final String text;
    try {
      text = qrCreatorPhrase(e);
    } on QrError catch (err) {
      setState(() => _phraseLine = qrLaunchpadFaultLine(err.reason));
      return;
    } finally {
      e.fillRange(0, e.length, 0);
    }
    setState(() {
      _busy = true;
      _phraseLine = null;
    });
    QrCreatorSecret? s;
    String? line;
    try {
      s = await widget.stretch(text);
      if (!mounted) return;
      final made = s;
      setState(() {
        _pending?.wipe();
        _pending = made;
        _shown = text.split(' ');
        _wrote = false;
      });
      s = null;
    } on QrError catch (err) {
      line = qrLaunchpadFaultLine(err.reason);
    } finally {
      s?.wipe();
      _settle(line);
    }
  }

  Future<void> _phraseWritten() async {
    final p = _pending;
    if (p == null || !_wrote || _busy) return;
    setState(() => _busy = true);
    var kept = false;
    String? line;
    try {
      await widget.saveCreator(p.toHex());
      if (!mounted) return;
      setState(() {
        _secret?.wipe();
        _secret = p;
        _pending = null;
        _shown?.clear();
        _shown = null;
      });
      kept = true;
    } on Object {
      line = kQrLaunchpadNotKept;
    } finally {
      if (!kept) {
        // Not kept: wiped, and the words go with it; written down, they can be entered again.
        p.wipe();
        if (identical(_pending, p)) _pending = null;
        _shown?.clear();
        _shown = null;
      }
      _settle(line);
    }
  }

  Future<void> _useTyped() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _phraseLine = null;
    });
    QrCreatorSecret? s;
    var kept = false;
    String? line;
    try {
      s = await widget.stretch(_reclaim.text);
      if (!mounted) return;
      try {
        await widget.saveCreator(s.toHex());
      } on Object {
        line = kQrLaunchpadNotKept;
        return;
      }
      if (!mounted) return;
      final typed = s;
      setState(() {
        _secret?.wipe();
        _secret = typed;
        _reclaim.clear();
        _hidden = true;
      });
      kept = true;
    } on QrError catch (err) {
      line = qrLaunchpadFaultLine(err.reason);
    } finally {
      if (!kept) s?.wipe();
      _settle(line);
    }
  }

  /// Ends a busy spell, with the line to show, if the tab is still there.
  void _settle(String? line) {
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (line != null) _phraseLine = line;
    });
  }

  void _checkCreate() {
    final s = _secret;
    if (s == null) return;
    final name = _name.text.trim();
    final decimals = int.tryParse(_decimals.text.trim());
    String? fault;
    if (decimals == null || decimals < 0 || decimals > kQrTokenDecimalsMax) {
      fault = 'token_decimals';
    } else {
      final max = qrTokenUnitsParse(_max.text, decimals);
      final amount = qrTokenUnitsParse(_amount.text, decimals);
      if (max == null) {
        fault = 'token_max';
      } else if (amount == null) {
        fault = 'token_amount';
      } else {
        // The registry the chain keeps; with none yet, the checks that need no registry.
        fault = qrCreationFault(widget.registry, name: name, decimals: decimals, max: max, amount: amount, secret: s);
      }
    }
    setState(() => _createLine = fault == null ? kQrLaunchpadNotYet : qrLaunchpadFaultLine(fault));
  }

  void _checkIssue(List<QrTokenEntry> mine) {
    final s = _secret;
    if (s == null || mine.isEmpty) return;
    final e = mine[_issuePick.clamp(0, mine.length - 1)];
    final amount = qrTokenUnitsParse(_issueAmount.text, e.decimals);
    final fault = amount == null ? 'token_amount' : qrIssueFault(widget.registry, tag: e.tag, amount: amount, secret: s);
    setState(() => _issueLine = fault == null ? kQrLaunchpadNotYet : qrLaunchpadFaultLine(fault));
  }

  Widget _phraseCard() {
    final shown = _shown;
    if (shown != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(kQrLaunchpadPhraseOnce, key: Key('lp-phrase-once'), style: TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          Text(
            [for (var i = 0; i < shown.length; i++) '${i + 1}. ${shown[i]}'].join('\n'),
            key: const Key('lp-phrase-words'),
          ),
          CheckboxListTile(
            key: const Key('lp-phrase-wrote'),
            contentPadding: EdgeInsets.zero,
            value: _wrote,
            onChanged: (v) => setState(() => _wrote = v ?? false),
            title: const Text('I have written these 24 words down, in order.'),
          ),
          FilledButton(
            key: const Key('lp-phrase-done'),
            onPressed: _wrote && !_busy ? _phraseWritten : null,
            child: const Text('Done'),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_secret != null)
          const Text(kQrLaunchpadPhraseHeld, key: Key('lp-phrase-held'))
        else ...[
          const Text('A token is created under a creator phrase of 24 words, made on this device.'),
          const SizedBox(height: 8),
          FilledButton(key: const Key('lp-make-phrase'), onPressed: _busy ? null : _makePhrase, child: const Text('Make my creator phrase')),
        ],
        const SizedBox(height: 12),
        TextField(
          key: const Key('lp-reclaim'),
          controller: _reclaim,
          obscureText: _hidden,
          autocorrect: false,
          enableSuggestions: false,
          keyboardType: TextInputType.visiblePassword,
          decoration: InputDecoration(
            labelText: 'Enter your 24-word creator phrase',
            suffixIcon: IconButton(
              key: const Key('lp-reclaim-toggle'),
              tooltip: _hidden ? 'Show the words' : 'Hide the words',
              icon: Icon(_hidden ? Icons.visibility : Icons.visibility_off),
              onPressed: () => setState(() => _hidden = !_hidden),
            ),
          ),
        ),
        const SizedBox(height: 8),
        OutlinedButton(key: const Key('lp-reclaim-go'), onPressed: _busy ? null : _useTyped, child: const Text('Use this phrase')),
      ],
    );
  }

  Widget _balances() {
    final reg = widget.registry;
    if (!reg.known) return const Text(kQrLaunchpadNoRegistry, key: Key('lp-balance-none'));
    final rows = <Widget>[];
    for (final e in reg.entries) {
      final units = widget.balanceOf(e.tag);
      if (units == null) {
        rows.add(Text('${e.name}: $kQrLaunchpadNotKnown', key: Key('lp-balance-${e.name}')));
      } else if (units > BigInt.zero) {
        rows.add(Text('${e.name}: ${qrTokenUnitsText(units, e.decimals)}', key: Key('lp-balance-${e.name}')));
      }
    }
    if (rows.isEmpty) return const Text('This wallet holds no token.', key: Key('lp-balance-none'));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: rows);
  }

  @override
  Widget build(BuildContext context) {
    final s = _secret;
    final mine = s == null ? const <QrTokenEntry>[] : qrDiscoverTokens(widget.registry, s);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Token launchpad', style: TextStyle(fontWeight: FontWeight.w700)),
        const Text(kQrLaunchpadNoMint, key: Key('lp-no-mint')),
        const SizedBox(height: 12),
        const Text('Your tokens', style: TextStyle(fontWeight: FontWeight.w600)),
        _balances(),
        const SizedBox(height: 20),
        const Text('Creator phrase', style: TextStyle(fontWeight: FontWeight.w600)),
        _phraseCard(),
        if (_busy)
          const Padding(
            key: Key('lp-busy'),
            padding: EdgeInsets.only(top: 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [LinearProgressIndicator(), SizedBox(height: 4), Text(kQrLaunchpadBusy)]),
          ),
        if (_phraseLine != null) Text(_phraseLine!, key: const Key('lp-phrase-status')),
        if (s != null) ...[
          const SizedBox(height: 20),
          const Text('Create a token', style: TextStyle(fontWeight: FontWeight.w600)),
          const Text('The name and the decimal places are set once and never change. No token is ever burned and no send is taken back.'),
          TextField(key: const Key('lp-name'), controller: _name, decoration: const InputDecoration(labelText: 'Name (3 to 12: A-Z, 0-9, hyphens inside)')),
          TextField(
            key: const Key('lp-decimals'),
            controller: _decimals,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Decimal places (0 to 18)'),
          ),
          TextField(
            key: const Key('lp-max'),
            controller: _max,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Maximum supply, public and never raised'),
          ),
          TextField(
            key: const Key('lp-amount'),
            controller: _amount,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Issue now'),
          ),
          const SizedBox(height: 8),
          const Text(kQrLaunchpadLevy, key: Key('lp-levy')),
          const SizedBox(height: 8),
          FilledButton(key: const Key('lp-create'), onPressed: _checkCreate, child: const Text('Create')),
          if (_createLine != null) Text(_createLine!, key: const Key('lp-create-status')),
          if (mine.isNotEmpty) ...[
            const SizedBox(height: 20),
            const Text('Issue more', style: TextStyle(fontWeight: FontWeight.w600)),
            DropdownButtonFormField<int>(
              key: const Key('lp-issue-token'),
              initialValue: _issuePick.clamp(0, mine.length - 1),
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Token'),
              items: [
                for (var i = 0; i < mine.length; i++)
                  DropdownMenuItem(
                    value: i,
                    child: Text('${mine[i].name}: ${qrTokenUnitsText(mine[i].issued, mine[i].decimals)} issued of ${qrTokenUnitsText(mine[i].max, mine[i].decimals)}'),
                  ),
              ],
              onChanged: (v) => setState(() => _issuePick = v ?? 0),
            ),
            TextField(
              key: const Key('lp-issue-amount'),
              controller: _issueAmount,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Amount, up to the maximum supply'),
            ),
            const SizedBox(height: 8),
            const Text(kQrLaunchpadLevy),
            FilledButton(key: const Key('lp-issue'), onPressed: () => _checkIssue(mine), child: const Text('Issue')),
            if (_issueLine != null) Text(_issueLine!, key: const Key('lp-issue-status')),
          ],
        ],
      ],
    );
  }
}
