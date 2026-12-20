// The Privacy VPN vortice tab: the Restore Privacy app's status card, leak posture and
// Connect button, in the wallet's own Vortex layout. It shows only what the Shear Privacy
// VPN app says; the pairing code is entered in a field hidden until shown.
import 'dart:async';

import 'package:flutter/material.dart';

import 'qr_privacy_vpn.dart';

class QrPrivacyVpnPanel extends StatefulWidget {
  const QrPrivacyVpnPanel({super.key, required this.code, required this.saveCode, this.link, this.poll = const Duration(seconds: 2)});

  /// The pairing code kept in the wallet file ('' when none).
  final String code;
  final Future<void> Function(String code) saveCode;
  final QrPrivacyVpnLink? link;
  final Duration poll;

  @override
  State<QrPrivacyVpnPanel> createState() => _QrPrivacyVpnPanelState();
}

class _QrPrivacyVpnPanelState extends State<QrPrivacyVpnPanel> {
  late final QrPrivacyVpnLink _link = widget.link ?? QrPrivacyVpnLink();
  late String _code = widget.code;
  final _codeCtrl = TextEditingController();
  bool _hidden = true;
  bool _busy = false;
  bool _killSwitch = false;
  String? _codeLine;
  QrVpnStatus _s = const QrVpnStatus(state: 'unknown');
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
    _timer = Timer.periodic(widget.poll, (_) => unawaited(_refresh()));
  }

  @override
  void dispose() {
    _timer?.cancel();
    _codeCtrl.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_busy) return;
    final QrVpnStatus next;
    if (_code.isEmpty) {
      next = await _link.present() ? const QrVpnStatus(state: 'pairing') : const QrVpnStatus(state: 'noApp');
    } else {
      next = await _link.status(_code);
    }
    if (!mounted) return;
    setState(() {
      _s = next;
      // While the tunnel is wanted the switch shows what the app runs with; when it is off, the choice for the next Connect.
      if (next.wanted) _killSwitch = next.killSwitch;
    });
  }

  Future<void> _useCode() async {
    final c = qrPrivacyVpnCode(_codeCtrl.text);
    if (c == null) {
      setState(() => _codeLine = kQrVpnCodeShape);
      return;
    }
    setState(() => _busy = true);
    final st = await _link.status(c);
    if (!mounted) return;
    if (st.state == 'pairing' || st.state == 'noApp') {
      setState(() {
        _busy = false;
        _s = st;
        _codeLine = st.state == 'pairing' ? kQrVpnPairingWrong : kQrVpnNoApp;
      });
      return;
    }
    await widget.saveCode(c);
    if (!mounted) return;
    _codeCtrl.clear();
    setState(() {
      _busy = false;
      _code = c;
      _s = st;
      _codeLine = null;
      _hidden = true;
    });
  }

  Future<void> _forgetCode() async {
    await widget.saveCode('');
    if (!mounted) return;
    setState(() {
      _code = '';
      _s = const QrVpnStatus(state: 'unknown');
    });
    unawaited(_refresh());
  }

  Future<void> _toggle() async {
    if (_busy || _code.isEmpty) return;
    setState(() => _busy = true);
    final next = _s.wanted ? await _link.disconnect(_code) : await _link.connect(_code, killSwitch: _killSwitch);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _s = next;
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final paired = _code.isNotEmpty && _s.state != 'pairing';
    final canToggle = paired && !_busy && const {'off', 'on', 'connecting', 'lost', 'error'}.contains(_s.state);
    final titleColor = _s.state == 'on'
        ? scheme.secondary
        : (_s.state == 'lost' || _s.state == 'error' || _s.state == 'pairing')
            ? scheme.error
            : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(kQrVpnIntro, key: Key('vpn-intro')),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: scheme.outlineVariant),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const Expanded(child: Text('VPN status', style: TextStyle(fontSize: 11))),
              Text('No logs', style: TextStyle(color: scheme.primary, fontSize: 11, fontWeight: FontWeight.w700)),
            ]),
            const SizedBox(height: 8),
            Text(qrVpnTitle(_s),
                key: const Key('vpn-title'), style: TextStyle(color: titleColor, fontWeight: FontWeight.w700, fontSize: 17)),
            const SizedBox(height: 4),
            Text(qrVpnLine(_s), key: const Key('vpn-line'), style: const TextStyle(fontSize: 12)),
            if (_s.state == 'on') ...[
              const SizedBox(height: 8),
              Text(qrVpnPosture(_s), key: const Key('vpn-posture'), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
              Text('IPv6: ${_s.ipv6 == 'blocked' ? 'blocked' : 'not confirmed'} · DNS: ${_s.dns == 'tunnel only' ? 'tunnel only' : 'not tunnel-only'}',
                  key: const Key('vpn-posture-detail'), style: const TextStyle(fontSize: 11)),
            ],
          ]),
        ),
        const SizedBox(height: 12),
        InputDecorator(
          decoration: const InputDecoration(labelText: 'Country'),
          child: const Text('Finland', key: Key('vpn-country')),
        ),
        SwitchListTile(
          key: const Key('vpn-kill-switch'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Kill switch'),
          subtitle: const Text('Off by default. If the tunnel drops, nothing leaves until it is back. Takes effect at the next Connect.'),
          value: _killSwitch,
          onChanged: _s.wanted || !paired ? null : (v) => setState(() => _killSwitch = v),
        ),
        const SizedBox(height: 8),
        FilledButton(
          key: const Key('vpn-connect'),
          onPressed: canToggle ? () => unawaited(_toggle()) : null,
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48), backgroundColor: _s.wanted ? scheme.secondary : null),
          child: Text(_busy ? 'Please wait…' : (_s.wanted ? 'Disconnect' : 'Connect')),
        ),
        const SizedBox(height: 16),
        if (!paired) ...[
          const Text(kQrVpnPairing, key: Key('vpn-pairing-help')),
          const SizedBox(height: 8),
          TextField(
            key: const Key('vpn-code'),
            controller: _codeCtrl,
            obscureText: _hidden,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: 'Pairing code',
              suffixIcon: IconButton(
                key: const Key('vpn-code-toggle'),
                tooltip: _hidden ? 'Show' : 'Hide',
                icon: Icon(_hidden ? Icons.visibility : Icons.visibility_off),
                onPressed: () => setState(() => _hidden = !_hidden),
              ),
            ),
          ),
          const SizedBox(height: 8),
          OutlinedButton(key: const Key('vpn-code-use'), onPressed: _busy ? null : () => unawaited(_useCode()), child: const Text('Pair with the app')),
          if (_codeLine != null) Text(_codeLine!, key: const Key('vpn-code-status')),
        ] else
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(key: const Key('vpn-code-forget'), onPressed: () => unawaited(_forgetCode()), child: const Text('Forget the pairing code')),
          ),
      ],
    );
  }
}
