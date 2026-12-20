import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'mine_view_key.dart';
import 'miner_stats.dart';
import 'pool_self_check.dart' show myPoolBase;
import 'shear_identity.dart';
import 'shear_ledger.dart';
import 'shear_request_guard.dart';

/// N5 (owner ruling, 21 Nov 2026): the miner stats tab. Opening the tab is
/// the one tap: the challenge, the signed session and its renewal run on
/// their own while the tab is shown, and stop when it is left (the tab is
/// built only while selected, so nothing runs in the background). It also
/// holds Copy certificate, Copy stats key and Revoke links. Same code on
/// desktop and phone.
class MinerStatsTab extends StatefulWidget {
  const MinerStatsTab({
    super.key,
    required this.ledger,
    required this.ident,
    this.certificateHex = '',
    this.sessionFor,
    this.remoteConsent = false,
    this.askRemoteConsent,
    this.poolAddress = '',
    this.shrinkWrap = false,
  });

  /// The pool the wallet remembers (the address set under My pool). The tab
  /// reads from it with no input; a URL typed on the tab goes first.
  final String poolAddress;

  final ShearLedger ledger;
  final ShearIdentity ident;

  /// The mining dest's certificate (ShearK --mine-base), hex.
  final String certificateHex;

  /// Tests hand in their own session; the tab otherwise makes the ledger's.
  final MinerStatsSession? Function(MinerStatsConsent consent)? sessionFor;

  /// W31 (PA P2-A): the wallet accepted the R01c remote-node warning. The
  /// pool is a host off this device: no miner stats request leaves before it.
  final bool remoteConsent;

  /// W31: shows the remote-node warning once; true when the user accepted it
  /// (the wallet then remembers it, as for any remote host).
  final Future<bool> Function()? askRemoteConsent;

  /// Flow embeds this list inside its own scroller. The Flux tab leaves this
  /// false so the tab scrolls itself.
  final bool shrinkWrap;

  @override
  State<MinerStatsTab> createState() => _MinerStatsTabState();
}

class _MinerStatsTabState extends State<MinerStatsTab> {
  MinerStatsSession? _session;
  Timer? _timer;
  Map<String, dynamic>? _stats;
  String _state = 'Opening your miner stats…';
  String _revokeNote = '';
  bool _busy = false;
  bool _revoking = false;
  bool _awaitingConsent = false;
  bool _asking = false;
  final _poolUrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    // W31 (PA P2-A): the pool is a host off this device. Until the wallet
    // accepted the R01c remote-node warning, nothing is sent to it; the copy
    // buttons work locally.
    // W47 (FUX P3-4): a watch-only wallet has the tag but not the spend key
    // the session, the certificate and the stats key come from: it says so
    // and sends nothing.
    if (widget.ledger.viewOnly) {
      _state = kMinerStatsWatchOnlyState;
      return;
    }
    if (!widget.remoteConsent) {
      _awaitingConsent = true;
      _state = kMinerStatsConsentState;
      return;
    }
    _start();
  }

  void _start() {
    final tag = MinerStatsSession.tagOf(widget.ledger, widget.ident);
    if (tag == null) {
      _state = 'This wallet has no mining address yet.';
      return;
    }
    // Opening the tab is the consent to name this miner to the pool.
    final consent = MinerStatsConsent.userOpened(tag);
    final typed = _poolUrl.text.trim();
    String? poolBase;
    if (typed.isNotEmpty) {
      poolBase = parseMinerPoolUrl(typed);
      if (poolBase == null) {
        _state = kMinerStatsPoolUrlState;
        return;
      }
    } else if (widget.poolAddress.trim().isNotEmpty) {
      // The remembered pool, read by the same rule as My pool.
      poolBase = myPoolBase(widget.poolAddress);
      if (poolBase == null) {
        _state = kMinerStatsPoolUrlState;
        return;
      }
    } else if (minerStatsPoolBase(widget.ledger).isEmpty) {
      _state = kMinerStatsNeedPoolState;
      return;
    }
    _session = widget.sessionFor != null
        ? widget.sessionFor!(consent)
        : MinerStatsSession.forLedger(widget.ledger, widget.ident, consent, poolBase: poolBase);
    if (_session == null) {
      _state = 'This wallet has no mining address yet.';
      return;
    }
    unawaited(_read());
    _timer = Timer.periodic(kMinerStatsRefresh, (_) => unawaited(_read()));
  }

  /// W31: the remote-node warning, answered once. Accepted: the read starts.
  Future<void> _askConsent() async {
    final ask = widget.askRemoteConsent;
    if (ask == null || _asking) return;
    setState(() => _asking = true);
    bool ok;
    try {
      ok = await ask();
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    setState(() {
      _asking = false;
      if (!ok) return;
      _awaitingConsent = false;
      _state = 'Opening your miner stats…';
      _start();
    });
  }

  void _usePool() {
    _timer?.cancel();
    _timer = null;
    _session?.close();
    _session = null;
    setState(() {
      _stats = null;
      _state = 'Opening your miner stats…';
      _start();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _timer = null;
    _session?.close();
    _session = null;
    _poolUrl.dispose();
    super.dispose();
  }

  Future<void> _read() async {
    final s = _session;
    if (s == null || _busy) return;
    _busy = true;
    try {
      final got = await s.read();
      if (!mounted) return;
      setState(() {
        _stats = got;
        _state = got['connected'] == true ? 'Live' : 'Not connected now';
      });
    } on MinerStatsFailure catch (e) {
      if (!mounted) return;
      setState(() {
        _stats = null;
        _state = e.reason == 'not_mining_here'
            ? 'No miner on this address at the pool right now.'
            : e.reason == kMinerStatsWrongPool
                ? kMinerStatsWrongPoolState
                : 'Could not read your miner stats.';
      });
    } on RequestRefused {
      if (!mounted) return;
      setState(() {
        // W30 (CA P3-3): a failed read shows no figure of an earlier one.
        _stats = null;
        _state = 'Refused on this device.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _stats = null;
        _state = 'Could not reach the pool.';
      });
    } finally {
      _busy = false;
    }
  }

  Future<void> _revoke() async {
    final s = _session;
    if (s == null || _revoking) return;
    setState(() => _revoking = true);
    try {
      final n = await s.revokeLinks();
      if (!mounted) return;
      setState(() => _revokeNote = 'Links revoked: $n. Every printed link of this miner is closed.');
    } catch (_) {
      if (!mounted) return;
      setState(() => _revokeNote = 'Links not revoked. Try again with the miner connected.');
    } finally {
      if (mounted) setState(() => _revoking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final muted = TextStyle(color: onSurface.withOpacity(0.7));
    final stats = _stats;
    return ListView(
      key: const Key('miner-stats-tab'),
      shrinkWrap: widget.shrinkWrap,
      physics: widget.shrinkWrap ? const NeverScrollableScrollPhysics() : null,
      padding: const EdgeInsets.all(16),
      children: [
        Text('My miner stats', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18, color: onSurface)),
        const SizedBox(height: 6),
        TextField(
          key: const Key('miner-stats-pool'),
          controller: _poolUrl,
          decoration: const InputDecoration(
            isDense: true,
            hintText: 'Pool URL, for example https://pool.example',
          ),
          keyboardType: TextInputType.url,
          autocorrect: false,
          enableSuggestions: false,
          onSubmitted: (_) {
            if (_awaitingConsent || widget.ledger.viewOnly) return;
            _usePool();
          },
        ),
        const SizedBox(height: 6),
        Text(kMinerStatsPrivacyLine, key: const Key('miner-stats-privacy'), style: muted),
        const SizedBox(height: 10),
        Text(_state, key: const Key('miner-stats-state')),
        if (_awaitingConsent) ...[
          const SizedBox(height: 6),
          Text(kRemoteNodeWarning, key: const Key('miner-stats-remote-warning'), style: muted),
          const SizedBox(height: 6),
          FilledButton(
            key: const Key('miner-stats-consent'),
            onPressed: _asking || widget.askRemoteConsent == null ? null : () => unawaited(_askConsent()),
            child: const Text('Read my miner stats'),
          ),
        ],
        const SizedBox(height: 8),
        if (stats != null) ...[
          for (final (label, value) in minerStatsRows(stats))
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                children: [
                  Expanded(child: Text(label, style: muted)),
                  Flexible(child: Text(value, key: Key('miner-stats-$label'), textAlign: TextAlign.right)),
                ],
              ),
            ),
          const SizedBox(height: 8),
          Text('Workers', style: TextStyle(fontWeight: FontWeight.w700, color: onSurface)),
          for (final (worker, client, rate, accepted) in minerStatsWorkers(stats))
            Padding(
              key: Key('miner-stats-worker-$worker'),
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Wrap(
                spacing: 12,
                children: [Text(worker), Text(client.isEmpty ? '—' : client, style: muted), Text(rate), Text('$accepted shares')],
              ),
            ),
        ],
        const SizedBox(height: 16),
        Text('Certificate for ShearK (--mine-base)',
            style: TextStyle(fontWeight: FontWeight.w700, color: onSurface)),
        const SizedBox(height: 6),
        SelectableText(widget.certificateHex, key: const Key('miner-stats-mine-base')),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton(
              key: const Key('copy-mine-base'),
              // W47: nothing to copy is no copy (never an empty clipboard).
              onPressed: widget.certificateHex.isEmpty ? null : () => Clipboard.setData(ClipboardData(text: widget.certificateHex)),
              child: const Text('Copy certificate'),
            ),
            // The stats key ShearK proves the dest with at login (key file or
            // SHEAR_VIEW_KEY, never its command line). Copied, never painted.
            OutlinedButton(
              key: const Key('copy-view-key'),
              onPressed: widget.ledger.viewOnly
                  ? null
                  : () {
                final key = miningViewKeyHex(widget.ledger, widget.ledger.bookMagic, widget.ident.address,
                    paymentCode: widget.ident.paymentCode);
                if (key.isNotEmpty) Clipboard.setData(ClipboardData(text: key));
              },
              child: const Text('Copy stats key'),
            ),
            OutlinedButton(
              key: const Key('miner-stats-revoke'),
              onPressed: _session == null || _revoking ? null : () => unawaited(_revoke()),
              child: const Text('Revoke links'),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(kMineViewKeyLine, style: muted),
        const SizedBox(height: 6),
        Text(
          'Revoke links closes every stats link your miner printed. Each link lasts 30 days; '
          'the 10 newest stay open until then.',
          style: muted,
        ),
        if (_revokeNote.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(_revokeNote, key: const Key('miner-stats-revoke-note')),
        ],
      ],
    );
  }
}

/// W31: the tab's state line while the remote-node warning is unanswered.
const String kMinerStatsConsentState =
    'The pool is not on this device. Nothing is sent to it until you accept the remote-node warning.';

/// W47: the tab's state line on a watch-only wallet.
const String kMinerStatsWatchOnlyState =
    'Watch-only wallet: miner stats, the certificate and the stats key need the spend key.';

/// The tab's state line when the typed pool URL is not one it can use.
const String kMinerStatsPoolUrlState = 'That is not a pool URL. Nothing was sent.';

/// C-820 item 5: the pool did not name the host the wallet set. Nothing was signed.
const String kMinerStatsWrongPoolState = 'This pool did not prove it is the pool you set. Nothing was signed.';

/// The tab is open and no pool URL has been confirmed. Nothing is sent.
const String kMinerStatsNeedPoolState = 'Enter the pool URL. Nothing is sent until you confirm it.';
