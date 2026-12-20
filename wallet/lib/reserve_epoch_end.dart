import 'package:flutter/material.dart';

import 'she_figure.dart';
import 'shear_password_field.dart';

const kEpochEndLockQuestion = 'Lock full funds for another epoch?';
const kEpochEndWithdrawQuestion = 'Withdraw all?';
const kEpochEndLockMeaning =
    'This withdraws the matured locks and locks them again for one epoch, from those withdrawn coins only. Nothing is locked unless you confirm. Enter the wallet password twice.';
const kEpochEndWithdrawMeaning =
    'This withdraws the full amount. Nothing is sent unless you confirm. Enter the wallet password once. If you do not choose, the coins stay unlocked.';

/// Epoch-end choice. Nothing is locked or withdrawn until the user confirms.
class ReserveEpochEndChoice extends StatefulWidget {
  const ReserveEpochEndChoice({
    super.key,
    required this.walletPassword,
    required this.onLock,
    required this.onWithdraw,
  });

  final String walletPassword;
  final VoidCallback onLock;
  final VoidCallback onWithdraw;

  @override
  State<ReserveEpochEndChoice> createState() => _ReserveEpochEndChoiceState();
}

class _ReserveEpochEndChoiceState extends State<ReserveEpochEndChoice> {
  var _locking = false;
  var _withdrawing = false;
  final _first = TextEditingController();
  final _second = TextEditingController();
  final _once = TextEditingController();

  @override
  void dispose() {
    _first.dispose();
    _second.dispose();
    _once.dispose();
    super.dispose();
  }

  bool get _lockReady =>
      widget.walletPassword.isNotEmpty &&
      _first.text == widget.walletPassword &&
      _second.text == widget.walletPassword;

  bool get _withdrawReady =>
      widget.walletPassword.isNotEmpty && _once.text == widget.walletPassword;

  @override
  Widget build(BuildContext context) {
    return Column(
      key: const Key('reserve-epoch-end'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SheText(kEpochEndLockQuestion),
        const SheText(kEpochEndLockMeaning),
        const SheText(kEpochEndWithdrawQuestion),
        const SheText(kEpochEndWithdrawMeaning),
        FilledButton(
          key: const Key('reserve-epoch-end-lock'),
          onPressed: () => setState(() {
            _locking = true;
            _withdrawing = false;
          }),
          child: const SheText('Lock again'),
        ),
        if (_locking) ...[
          ShearPasswordField(
            key: const Key('reserve-epoch-end-pass-1'),
            controller: _first,
            onChanged: (_) => setState(() {}),
            label: 'Wallet password',
          ),
          ShearPasswordField(
            key: const Key('reserve-epoch-end-pass-2'),
            controller: _second,
            onChanged: (_) => setState(() {}),
            label: 'Wallet password again',
          ),
          FilledButton(
            key: const Key('reserve-epoch-end-lock-confirm'),
            onPressed: _lockReady ? widget.onLock : null,
            child: const SheText('Lock full funds'),
          ),
        ],
        FilledButton(
          key: const Key('reserve-epoch-end-withdraw'),
          onPressed: () => setState(() {
            _withdrawing = true;
            _locking = false;
          }),
          child: const SheText('Withdraw the coins'),
        ),
        if (_withdrawing) ...[
          ShearPasswordField(
            key: const Key('reserve-epoch-end-withdraw-pass'),
            controller: _once,
            onChanged: (_) => setState(() {}),
            label: 'Wallet password',
          ),
          FilledButton(
            key: const Key('reserve-epoch-end-withdraw-confirm'),
            onPressed: _withdrawReady ? widget.onWithdraw : null,
            child: const SheText('Withdraw all'),
          ),
        ],
      ],
    );
  }
}
