import 'package:flutter/material.dart';

import 'miner_stats.dart';
import 'pool_self_check.dart';
import 'she_figure.dart';

/// My pool. The address is typed here. Check asks the pool, through the
/// wallet's guarded miner stats client, to prove it is the host typed
/// (pool_self_check.dart). No dest or miner tag of this wallet is sent.
class MyPoolSetting extends StatefulWidget {
  const MyPoolSetting({
    super.key,
    required this.initialAddress,
    required this.postFor,
    this.askRemoteConsent,
    this.onAddress,
  });

  final String initialAddress;

  /// The guarded post to a pool URL (miner_stats.dart minerStatsPostFor).
  final MinerStatsPost Function(String poolBase) postFor;

  /// The remote-node warning, answered once; true when the user accepted it.
  final Future<bool> Function()? askRemoteConsent;
  final ValueChanged<String>? onAddress;

  @override
  State<MyPoolSetting> createState() => _MyPoolSettingState();
}

class _MyPoolSettingState extends State<MyPoolSetting> {
  late final TextEditingController _address;
  PoolSelfCheck _check = const PoolSelfCheck(wording: kMyPoolNotSet);
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _address = TextEditingController(text: widget.initialAddress);
  }

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  Future<void> _checkNow() async {
    final addr = _address.text.trim();
    widget.onAddress?.call(addr);
    if (addr.isEmpty) {
      setState(() => _check = const PoolSelfCheck(wording: kMyPoolNotSet));
      return;
    }
    setState(() => _busy = true);
    try {
      final next = await loadPoolSelfCheck(
        poolAddress: addr,
        postFor: widget.postFor,
        askRemoteConsent: widget.askRemoteConsent,
      );
      if (!mounted) return;
      setState(() => _check = next);
    } catch (_) {
      if (!mounted) return;
      setState(() => _check = const PoolSelfCheck(wording: kMyPoolUnreachable));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SheText('My pool', style: TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 12),
        TextField(
          key: const Key('my-pool-address'),
          controller: _address,
          decoration: const InputDecoration(
            labelText: 'Pool address',
            helperText: 'Check asks the pool to prove it is this host. No dest of this wallet is sent.',
          ),
          onSubmitted: (_) => _checkNow(),
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            key: const Key('my-pool-check'),
            onPressed: _busy ? null : () { _checkNow(); },
            child: const SheText('Check'),
          ),
        ),
        SheText(_check.wording, key: const Key('my-pool-status')),
      ],
    );
  }
}
