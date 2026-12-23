// The Privacy VPN vortice tab: the Restore Privacy app's status card, leak posture and
// Connect button, in the wallet's own Vortex layout. It shows only what the Shear Privacy
// VPN app says; the pairing code is entered in a field hidden until shown.
// Pay per use: the node's rate and pay code, the credit left, the monthly cap and the consent;
// auto-pay is run by the open wallet's one QrVpnDriver (qr_privacy_vpn_billing.dart), whatever
// tab is showing: this tab shows what it holds, so closing it stops nothing and a second tab
// never pays a second time.
import 'dart:async';

import 'package:flutter/material.dart';

import 'qr_privacy_vpn.dart';
import 'qr_privacy_vpn_billing.dart';

class QrPrivacyVpnPanel extends StatefulWidget {
  const QrPrivacyVpnPanel({super.key, required this.driver});

  /// The open wallet's one driver: it runs the billing and holds the app's last word.
  final QrVpnDriver driver;

  @override
  State<QrPrivacyVpnPanel> createState() => _QrPrivacyVpnPanelState();
}

class _QrPrivacyVpnPanelState extends State<QrPrivacyVpnPanel> {
  final _codeCtrl = TextEditingController();
  bool _hidden = true;
  bool _killSwitch = false;
  String? _codeLine;
  String? _capLine;
  final _capCtrl = TextEditingController();

  QrVpnDriver get _driver => widget.driver;
  QrVpnStatus get _s => _driver.status;
  bool get _busy => _driver.busy;

  void _onDriver() {
    if (mounted) setState(_readSwitch);
  }

  // While the tunnel is wanted the switch shows what the app runs with; when it is off, the choice for the next Connect.
  void _readSwitch() {
    if (_s.wanted) _killSwitch = _s.killSwitch;
  }

  @override
  void initState() {
    super.initState();
    _driver.addListener(_onDriver);
    _driver.watch();
    _readSwitch();
  }

  @override
  void dispose() {
    _driver.removeListener(_onDriver);
    _driver.unwatch(); // the billing goes on: the open wallet runs it, not this tab
    _codeCtrl.dispose();
    _capCtrl.dispose();
    super.dispose();
  }

  Future<void> _setCap() async {
    final cap = qrParseVpnShe(_capCtrl.text);
    if (cap == null) {
      setState(() => _capLine = kQrVpnCapShape);
      return;
    }
    final saved = await _driver.biller.setCap(cap);
    if (!mounted) return;
    if (!saved) {
      setState(() => _capLine = null); // the biller's note says why; the field keeps what was typed
      return;
    }
    _capCtrl.clear();
    setState(() => _capLine = 'The monthly cap is now ${qrVpnShe(cap)}.');
  }

  List<Widget> _billingCard(ColorScheme scheme) {
    final bill = _s.bill;
    final biller = _driver.biller;
    if (bill == null) return const [];
    final plan = biller.plan;
    final says = biller.says(bill, _driver.chain), step = says.step;
    final askConsent = biller.isPayer && (plan.consentedRate == null || plan.payee != qrVpnPayee(bill.payCode) || bill.rate > plan.consentedRate!);
    // The step says what auto-pay does now; the note, what last happened to money. Both are
    // shown, so an old note never hides a step that asks something of the user.
    final (:pay, :card, :note, :history, :anyway, :forget, step: _) = says;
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
          Text('Rate: ${qrVpnRateLine(bill.rate)}, set by the ShearVPN node', key: const Key('vpn-rate')),
          Text('Pays to: ${qrVpnPayCodeShort(bill.payCode)}, the ShearVPN node\'s pay code', key: const Key('vpn-payee')),
          Text(bill.isOf(plan.creditId) ? 'Credit left: ${qrVpnGib(bill.bytesLeft)}' : 'Credit left: asking the ShearVPN node', key: const Key('vpn-credit-left')),
          Text('This month: ${qrVpnShe(month.month == plan.month ? plan.spent : month.spent)} of a ${qrVpnShe(plan.cap)} cap', key: const Key('vpn-spent')),
          const SizedBox(height: 6),
          Text(
            'Auto-pay buys 10 GiB (${qrVpnShe(bill.rate * kQrVpnTopUpGib)} at this rate, plus the network levy) from Spendable '
            'when less than 2 GiB is left, never past your monthly cap, while the wallet is open, whatever tab is showing. $kQrVpnOnAPhone '
            'Nothing is paid while the wallet is closed. Unused GiB carry over. '
            '$kQrVpnWhatTheNodeSees',
            style: const TextStyle(fontSize: 11),
          ),
          if (card != null) ...[
            const SizedBox(height: 6),
            Text(card, key: const Key('vpn-top-up'), style: const TextStyle(fontSize: 11)),
          ],
          if (note != null) ...[
            const SizedBox(height: 6),
            Text(note, key: const Key('vpn-money-note')),
          ],
          if (pay.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(pay, key: Key(step is QrVpnReconsent ? 'vpn-reconsent' : 'vpn-pay-line'), style: TextStyle(color: step is QrVpnReconsent ? scheme.error : null)),
          ],
          const SizedBox(height: 8),
          if (askConsent)
            FilledButton(
              key: const Key('vpn-consent'),
              onPressed: () => unawaited(_driver.consent(bill)),
              child: Text('Agree to ${qrVpnRateLine(bill.rate)} to ${qrVpnPayCodeShort(bill.payCode)}, up to ${qrVpnShe(plan.cap)} a month'),
            )
          else if (biller.isPayer)
            OutlinedButton(key: const Key('vpn-consent-off'), onPressed: () => unawaited(biller.stop()), child: const Text('Stop auto-pay')),
          if (history != null) ...[
            const SizedBox(height: 6),
            Text(
              history,
              key: const Key('vpn-history'),
              style: const TextStyle(fontSize: 11),
            ),
          ],
          if (anyway != null && biller.isPayer) ...[
            const SizedBox(height: 8),
            Text(anyway, key: const Key('vpn-anyway-warning'), style: const TextStyle(fontSize: 11)),
            OutlinedButton(key: const Key('vpn-anyway'), onPressed: () => unawaited(biller.topUpAnyway()), child: const Text('Top up anyway')),
          ],
          if (biller.canForget) ...[
            const SizedBox(height: 8),
            Text(forget, key: const Key('vpn-forget-line'), style: const TextStyle(fontSize: 11)),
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
    final st = await _driver.pair(c);
    if (!mounted || st == null) return;
    if (st.state == 'pairing' || st.state == 'noApp' || st.state == 'impostor') {
      setState(() => _codeLine = switch (st.state) { 'pairing' => kQrVpnPairingWrong, 'impostor' => kQrVpnImpostor, _ => kQrVpnNoApp });
      return;
    }
    _codeCtrl.clear();
    setState(() {
      _codeLine = null;
      _hidden = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final paired = _driver.code.isNotEmpty && _s.state != 'pairing';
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
        // Without the pairing there is no bill and no card: that a receipt still waits is said here.
        if (!paired)
          if (qrVpnUnpairedLine(_driver.biller.plan) case final line?) ...[
            const SizedBox(height: 12),
            Text(line, key: const Key('vpn-unpaired-receipt')),
          ],
        const SizedBox(height: 12),
        InputDecorator(
          decoration: const InputDecoration(labelText: 'Country'),
          child: const Text('ShearVPN', key: Key('vpn-country')),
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
          onPressed: canToggle ? () => unawaited(_driver.toggle(killSwitch: _killSwitch)) : null,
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
            child: TextButton(key: const Key('vpn-code-forget'), onPressed: () => unawaited(_driver.forget()), child: const Text('Forget the pairing code')),
          ),
      ],
    );
  }
}
