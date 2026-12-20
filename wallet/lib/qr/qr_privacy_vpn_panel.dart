// The Privacy VPN vortice tab: the Restore Privacy app's status card, leak posture and
// Connect button, in the wallet's own Vortex layout. It shows only what the Shear Privacy
// VPN app says; the pairing code is entered in a field hidden until shown.
// Pay per use: the node's rate and pay code, the credit left, the monthly cap and the consent;
// auto-pay is the wallet's one QrVpnBiller (qr_privacy_vpn_billing.dart): this tab asks it for a
// round on each poll and shows what it holds, so a second tab never pays a second time.
import 'dart:async';

import 'package:flutter/material.dart';

import 'qr_privacy_vpn.dart';
import 'qr_privacy_vpn_billing.dart';

class QrPrivacyVpnPanel extends StatefulWidget {
  const QrPrivacyVpnPanel({
    super.key,
    required this.code,
    required this.saveCode,
    this.link,
    this.poll = const Duration(seconds: 2),
    this.biller,
  });

  /// The pairing code kept in the wallet file ('' when none).
  final String code;
  final Future<void> Function(String code) saveCode;
  final QrPrivacyVpnLink? link;
  final Duration poll;

  /// The wallet's billing; null: no billing on this tab.
  final QrVpnBiller? biller;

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
  String? _capLine;
  bool _asking = false; // one status call at a time: a slow program on the port piles up nothing
  QrVpnStatus _s = const QrVpnStatus(state: 'unknown');
  Timer? _timer;
  final _capCtrl = TextEditingController();

  void _onBill() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    widget.biller?.addListener(_onBill);
    widget.biller?.attach();
    unawaited(_refresh());
    _timer = Timer.periodic(widget.poll, (_) => unawaited(_refresh()));
  }

  @override
  void dispose() {
    _timer?.cancel();
    widget.biller?.removeListener(_onBill);
    widget.biller?.detach(); // the last tab closed lets the billing go: another window may pay
    _codeCtrl.dispose();
    _capCtrl.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_busy || _asking) return;
    _asking = true;
    try {
      await _ask();
    } finally {
      _asking = false;
    }
  }

  Future<void> _ask() async {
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
    final biller = widget.biller;
    if (_code.isNotEmpty && biller != null) {
      final code = _code;
      await biller.round(
        bill: next.bill,
        credit: (secret, rate) => _link.credit(code, secret, rate),
        receipt: (body) => _link.receipt(code, body),
      );
    }
  }

  Future<void> _consent(QrVpnBill bill) async {
    final biller = widget.biller;
    if (biller == null) return;
    await biller.consent(bill);
    unawaited(_refresh()); // the next round hands the app the credit if it lacks this one
  }

  Future<void> _setCap() async {
    final cap = qrParseVpnShe(_capCtrl.text);
    if (cap == null) {
      setState(() => _capLine = kQrVpnCapShape);
      return;
    }
    final saved = await widget.biller?.setCap(cap) ?? false;
    if (!mounted) return;
    if (!saved) {
      setState(() => _capLine = null); // the biller's note says why; the field keeps what was typed
      return;
    }
    _capCtrl.clear();
    setState(() => _capLine = 'The monthly cap is now ${qrVpnShe(cap)}.');
  }

  String _stepLine(QrVpnStep s) => switch (s) {
        QrVpnNeedConsent() => kQrVpnNeedConsent,
        QrVpnReconsent(:final rate) => 'The rate rose to ${qrVpnRateLine(rate)}. Auto-pay waits until you agree to it.',
        QrVpnNewPayee() => kQrVpnNewPayee,
        QrVpnWaitNode() => kQrVpnWaitNode,
        QrVpnSoon() => kQrVpnSoonLine,
        QrVpnOtherPayer() => kQrVpnOtherPayer,
        QrVpnWaitReceipt() => kQrVpnWaitReceipt,
        QrVpnWaitUse() => kQrVpnWaitUse,
        QrVpnCapReached() => kQrVpnCapReached,
        QrVpnShort() => kQrVpnShort,
        QrVpnSpendableUnknown() => kQrVpnSpendableUnknown,
        _ => '',
      };

  List<Widget> _billingCard(ColorScheme scheme) {
    final bill = _s.bill;
    final biller = widget.biller;
    if (bill == null || biller == null) return const [];
    final plan = biller.plan;
    final step = biller.step;
    final askConsent = biller.isPayer && (plan.consentedRate == null || plan.payee != qrVpnPayee(bill.payCode) || bill.rate > plan.consentedRate!);
    // The step says what auto-pay does now; the note, what last happened to money. Both are
    // shown, so an old note never hides a step that asks something of the user.
    final stepLine = _stepLine(step);
    final note = biller.note;
    final line = stepLine;
    final month = qrVpnRolled(plan, DateTime.now());
    return [
      const SizedBox(height: 12),
      Container(
        key: const Key('vpn-billing'),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), border: Border.all(color: scheme.outlineVariant)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Pay per use', style: TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          Text('Rate: ${qrVpnRateLine(bill.rate)}, set by the Finland node', key: const Key('vpn-rate')),
          Text('Pays to: ${qrVpnPayCodeShort(bill.payCode)}, the Finland node\'s pay code', key: const Key('vpn-payee')),
          Text(bill.isOf(plan.creditId) ? 'Credit left: ${qrVpnGib(bill.bytesLeft)}' : 'Credit left: asking the Finland node', key: const Key('vpn-credit-left')),
          Text('This month: ${qrVpnShe(month.month == plan.month ? plan.spent : month.spent)} of a ${qrVpnShe(plan.cap)} cap', key: const Key('vpn-spent')),
          const SizedBox(height: 6),
          Text(
            'Auto-pay buys 10 GiB (${qrVpnShe(bill.rate * kQrVpnTopUpGib)} at this rate, plus the network levy) from Spendable '
            'when less than 2 GiB is left, never past your monthly cap, while this tab is open. Unused GiB carry over. '
            '$kQrVpnWhatTheNodeSees',
            style: const TextStyle(fontSize: 11),
          ),
          if (note != null && note.isNotEmpty && note != stepLine) ...[
            const SizedBox(height: 6),
            Text(note, key: const Key('vpn-money-note')),
          ],
          if (line.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(line, key: Key(step is QrVpnReconsent ? 'vpn-reconsent' : 'vpn-pay-line'), style: TextStyle(color: step is QrVpnReconsent ? scheme.error : null)),
          ],
          const SizedBox(height: 8),
          if (askConsent)
            FilledButton(
              key: const Key('vpn-consent'),
              onPressed: () => unawaited(_consent(bill)),
              child: Text('Agree to ${qrVpnRateLine(bill.rate)} to ${qrVpnPayCodeShort(bill.payCode)}, up to ${qrVpnShe(plan.cap)} a month'),
            )
          else if (biller.isPayer)
            OutlinedButton(key: const Key('vpn-consent-off'), onPressed: () => unawaited(biller.stop()), child: const Text('Stop auto-pay')),
          if (plan.history.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              'History: ${plan.history.length} top-up${plan.history.length == 1 ? '' : 's'} the node refused or you forgot, kept in this wallet.',
              key: const Key('vpn-history'),
              style: const TextStyle(fontSize: 11),
            ),
          ],
          if (biller.canForget) ...[
            const SizedBox(height: 8),
            const Text(
              'The Finland node has not counted the last top-up for an hour. If it never left this wallet, you can forget it here; '
              'if it did, forgetting it loses that credit.',
              style: TextStyle(fontSize: 11),
            ),
            OutlinedButton(key: const Key('vpn-forget'), onPressed: () => unawaited(biller.forgetPending()), child: const Text('Forget this top-up')),
          ],
          const SizedBox(height: 8),
          if (biller.isPayer) Row(children: [
            Expanded(
              child: TextField(
                key: const Key('vpn-cap'),
                controller: _capCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Monthly cap (SHE)'),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton(key: const Key('vpn-cap-set'), onPressed: () => unawaited(_setCap()), child: const Text('Set cap')),
          ]),
          if (_capLine != null) Text(_capLine!, key: const Key('vpn-cap-line'), style: const TextStyle(fontSize: 11)),
        ]),
      ),
    ];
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
    if (st.state == 'pairing' || st.state == 'noApp' || st.state == 'impostor') {
      setState(() {
        _busy = false;
        _s = st;
        _codeLine = switch (st.state) { 'pairing' => kQrVpnPairingWrong, 'impostor' => kQrVpnImpostor, _ => kQrVpnNoApp };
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
        : (_s.state == 'lost' || _s.state == 'error' || _s.state == 'pairing' || _s.state == 'impostor')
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
        ..._billingCard(scheme),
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
