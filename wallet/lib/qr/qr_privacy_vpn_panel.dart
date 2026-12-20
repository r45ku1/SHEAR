// The Privacy VPN vortice tab: the Restore Privacy app's status card, leak posture and
// Connect button, in the wallet's own Vortex layout. It shows only what the Shear Privacy
// VPN app says; the pairing code is entered in a field hidden until shown.
// Pay per use (C-1241): the node's rate, the credit left, the monthly cap and the consent;
// auto-pay follows qr_privacy_vpn_billing.dart's rules and pays only through [pay].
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
    this.plan,
    this.savePlan,
    this.pay,
    this.spendable,
    this.levy,
    this.now,
  });

  /// The pairing code kept in the wallet file ('' when none).
  final String code;
  final Future<void> Function(String code) saveCode;
  final QrPrivacyVpnLink? link;
  final Duration poll;

  /// The billing plan kept in the wallet file; null: no billing on this tab.
  final QrVpnPlan? plan;
  final Future<void> Function(QrVpnPlan plan)? savePlan;

  /// Pays [amount] rho from Spendable to [payCode]; the payee note's opening comes back.
  final Future<QrVpnOpening> Function(String payCode, BigInt amount)? pay;

  /// Spendable now (null while it is not known).
  final BigInt? Function()? spendable;
  final BigInt? levy;
  final DateTime Function()? now;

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
  late QrVpnPlan? _plan = widget.plan;
  QrVpnStep _step = const QrVpnIdle();
  bool _paying = false;
  String? _payLine;
  final _capCtrl = TextEditingController();
  DateTime _lastReceipt = DateTime.fromMillisecondsSinceEpoch(0);

  DateTime _now() => (widget.now ?? DateTime.now)();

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
    _capCtrl.dispose();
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
    if (_code.isNotEmpty) await _billing(next);
  }

  Future<void> _keep(QrVpnPlan p) async {
    _plan = p;
    await widget.savePlan?.call(p);
  }

  /// One round of auto-pay: the credit to the app, the last receipt again until counted, then
  /// the next top-up if the rules allow it.
  Future<void> _billing(QrVpnStatus st) async {
    final bill = st.bill;
    var plan = _plan;
    if (bill == null || plan == null || _paying) return;
    final rolled = qrVpnRolled(plan, _now());
    if (!identical(rolled, plan)) await _keep(plan = rolled);
    if (!bill.credit) await _link.credit(_code, plan.secret, plan.consentedRate);
    final pending = plan.pending;
    if (pending != null && _now().difference(_lastReceipt) >= const Duration(seconds: 30)) {
      _lastReceipt = _now();
      final ans = await _link.receipt(_code, pending);
      final state = ans?['state'];
      if (state == 'ok' || state == 'rejected') {
        await _keep(plan = plan.copy(clearPending: true));
        if (state == 'rejected' && mounted) setState(() => _payLine = 'The Finland node refused the last top-up (${ans?['reason'] ?? 'no reason'}).');
      }
    }
    final step = qrVpnNextStep(plan: plan, bill: bill, spendable: widget.spendable?.call(), levy: widget.levy ?? BigInt.zero, now: _now());
    if (mounted) setState(() => _step = step);
    if (step is! QrVpnPay || widget.pay == null) return;
    setState(() {
      _paying = true;
      _payLine = kQrVpnPaying;
    });
    try {
      final o = await widget.pay!(step.payCode, step.amount);
      final receipt = <String, Object?>{'creditId': plan.creditId, 'value': o.value.toInt(), 'rho': o.rho, 'r': o.r};
      // Kept as paid before the receipt goes: a payment is never forgotten, nor made twice.
      await _keep(plan = plan.copy(spent: plan.spent + step.amount, pending: receipt));
      _lastReceipt = _now();
      final ans = await _link.receipt(_code, receipt);
      final state = ans?['state'];
      if (state == 'ok' || state == 'rejected') await _keep(plan = plan.copy(clearPending: true));
      if (mounted) setState(() => _payLine = state == 'ok' ? null : kQrVpnWaitReceipt);
    } catch (_) {
      if (mounted) setState(() => _payLine = 'The top-up could not be made. Nothing was paid; auto-pay tries again later.');
    } finally {
      if (mounted) setState(() => _paying = false);
    }
  }

  Future<void> _consent(BigInt rate) async {
    final plan = _plan;
    if (plan == null) return;
    await _keep(plan.copy(consentedRate: rate));
    await _link.credit(_code, plan.secret, rate);
    if (!mounted) return;
    setState(() => _payLine = null);
    unawaited(_refresh());
  }

  Future<void> _stopAutoPay() async {
    final plan = _plan;
    if (plan == null) return;
    await _keep(plan.copy(clearConsent: true));
    if (mounted) setState(() => _step = const QrVpnNeedConsent());
  }

  Future<void> _setCap() async {
    final plan = _plan;
    final cap = qrParseVpnShe(_capCtrl.text);
    if (plan == null || cap == null) return;
    await _keep(plan.copy(cap: cap));
    _capCtrl.clear();
    if (mounted) setState(() {});
  }

  String _stepLine(QrVpnStep s) => switch (s) {
        QrVpnNeedConsent() => kQrVpnNeedConsent,
        QrVpnReconsent(:final rate) => 'The rate rose to ${qrVpnRateLine(rate)}. Auto-pay waits until you agree to it.',
        QrVpnWaitReceipt() => kQrVpnWaitReceipt,
        QrVpnCapReached() => kQrVpnCapReached,
        QrVpnShort() => kQrVpnShort,
        _ => '',
      };

  List<Widget> _billingCard(ColorScheme scheme) {
    final bill = _s.bill;
    final plan = _plan;
    if (bill == null || plan == null) return const [];
    final step = _step;
    final askConsent = plan.consentedRate == null || bill.rate > plan.consentedRate!;
    final line = _payLine ?? _stepLine(step);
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
          Text('Credit left: ${qrVpnGib(bill.bytesLeft)}', key: const Key('vpn-credit-left')),
          Text('This month: ${qrVpnShe(qrVpnRolled(plan, _now()).spent)} of a ${qrVpnShe(plan.cap)} cap', key: const Key('vpn-spent')),
          const SizedBox(height: 6),
          Text(
            'Auto-pay buys 10 GiB (${qrVpnShe(bill.rate * kQrVpnTopUpGib)} at this rate) from Spendable when less than 2 GiB is left, '
            'never past your monthly cap. Unused GiB carry over. No account: the node sees only the payment.',
            style: const TextStyle(fontSize: 11),
          ),
          if (line.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(line, key: Key(step is QrVpnReconsent ? 'vpn-reconsent' : 'vpn-pay-line'), style: TextStyle(color: step is QrVpnReconsent ? scheme.error : null)),
          ],
          const SizedBox(height: 8),
          if (askConsent)
            FilledButton(
              key: const Key('vpn-consent'),
              onPressed: () => unawaited(_consent(bill.rate)),
              child: Text('Agree to ${qrVpnRateLine(bill.rate)}, up to ${qrVpnShe(plan.cap)} a month'),
            )
          else
            OutlinedButton(key: const Key('vpn-consent-off'), onPressed: () => unawaited(_stopAutoPay()), child: const Text('Stop auto-pay')),
          const SizedBox(height: 8),
          Row(children: [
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
