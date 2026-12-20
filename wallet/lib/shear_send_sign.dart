import 'package:flutter/material.dart';

import 'she_figure.dart';
import 'shear_send_preview.dart';
import 'shear_units.dart';

/// Yes: this wallet may later resend this payment at a higher levy.
/// No: this wallet will not resend it. Dismiss: do not send.
Future<bool?> askRbfForThisSend(BuildContext context) {
  return showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      key: const Key('rbf-send-prompt'),
      title: const SheText('RBF for this send'),
      content: const SheText(
        'Yes means this wallet may later resend this payment with a higher levy. '
        'The destinations and amounts stay the same. '
        'No means this wallet will not resend it.',
      ),
      actions: [
        TextButton(
          key: const Key('rbf-send-no'),
          onPressed: () => Navigator.pop(ctx, false),
          child: const SheText('No'),
        ),
        TextButton(
          key: const Key('rbf-send-yes'),
          onPressed: () => Navigator.pop(ctx, true),
          child: const SheText('Yes'),
        ),
      ],
    ),
  );
}

class SendSignPage extends StatelessWidget {
  const SendSignPage({super.key, required this.preview});

  final SendSignPreview preview;

  static Future<bool> open(BuildContext context, SendSignPreview preview) async {
    final signed = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(builder: (_) => SendSignPage(preview: preview)),
    );
    return signed == true;
  }

  @override
  Widget build(BuildContext context) {
    final replace = preview.walletMayReplace
        ? 'This wallet may later resend this payment with a higher levy. The destinations and the amounts stay the same.'
        : 'This wallet will not resend this payment.';
    return Scaffold(
      key: const Key('send-sign'),
      appBar: AppBar(title: const SheText('Confirm send')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const SheText('Send summary', style: TextStyle(fontWeight: FontWeight.w700)),
          SheText('To ${preview.to}', key: const Key('send-sign-to')),
          SheText(
            'Amount ${sheText(preview.amountNanos)} SHE',
            key: const Key('send-sign-amount'),
          ),
          SheText(
            'Spending Amount ${sheText(preview.spendingNanos)} SHE',
            key: const Key('send-sign-spending'),
          ),
          const SizedBox(height: 16),
          const SheText('Transaction Overview', style: TextStyle(fontWeight: FontWeight.w700)),
          SheText(
            'Network Fee ${sheText(preview.feeNanos)} SHE',
            key: const Key('send-sign-fee'),
          ),
          SheText(
            'Fee Rate ${preview.feeRateText}',
            key: const Key('send-sign-rate'),
          ),
          const SizedBox(height: 16),
          const SheText('Transaction Details', style: TextStyle(fontWeight: FontWeight.w700)),
          SheText(
            'Inputs ${preview.inputs.length}',
            key: const Key('send-sign-inputs'),
          ),
          for (final input in preview.inputs)
            SheText('own address ${input.dest} to-sign ${sheText(input.nanos)} SHE'),
          SheText(
            'Outputs ${preview.outputCount}',
            key: const Key('send-sign-outputs'),
          ),
          for (final output in preview.outputs) SheText(_outputLine(output)),
          const SizedBox(height: 12),
          SheText(replace),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Row(
            children: [
              TextButton(
                key: const Key('send-sign-reject'),
                onPressed: () => Navigator.pop(context, false),
                child: const SheText('Reject'),
              ),
              const SizedBox(width: 12),
              FilledButton(
                key: const Key('send-sign-sign'),
                onPressed: () => Navigator.pop(context, true),
                child: const SheText('Sign'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String _outputLine(SendSignOutput output) {
  final nanos = output.nanos;
  if (nanos == null) return output.label;
  return '${output.label} ${sheText(nanos)} SHE';
}
