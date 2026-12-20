// Wallet-local view of one send, built from the spend plan. No Flutter.
// Amounts the plan does not name are left unset.

class SendSignInput {
  const SendSignInput({required this.dest, required this.nanos});

  final String dest;
  final BigInt nanos;
}

class SendSignOutput {
  const SendSignOutput({required this.label, this.nanos});

  final String label;

  /// Null when this row is a hidden output whose amount is not shown.
  final BigInt? nanos;
}

class SendSignPreview {
  const SendSignPreview({
    required this.to,
    required this.amountNanos,
    required this.feeNanos,
    required this.feeRateText,
    required this.inputs,
    required this.outputs,
    required this.outputCount,
    required this.walletMayReplace,
  });

  final String to;
  final BigInt amountNanos;
  final BigInt feeNanos;
  final String feeRateText;
  final List<SendSignInput> inputs;
  final List<SendSignOutput> outputs;
  final int outputCount;

  /// This wallet may later resend the same payment at a higher levy.
  final bool walletMayReplace;

  BigInt get spendingNanos => amountNanos + feeNanos;
}

/// Null unless [plan] is covered, the batches pay [amountNanos], and every
/// note names a dest and an amount. Hidden outputs are counted, not priced.
SendSignPreview? sendSignPreviewFromPlan({
  required Map<String, dynamic> plan,
  required String to,
  required BigInt amountNanos,
  required int outputCount,
  required bool walletMayReplace,
  required String feeRateText,
}) {
  if (plan['covered'] != true) return null;
  final dest = to.trim();
  if (dest.isEmpty || amountNanos <= BigInt.zero || outputCount < 1) return null;
  final batches = plan['batches'];
  if (batches is! List || batches.isEmpty) return null;
  final inputs = <SendSignInput>[];
  var pay = BigInt.zero;
  for (final batch in batches) {
    if (batch is! Map) return null;
    final payNanos = BigInt.tryParse('${batch['payNanos'] ?? ''}');
    if (payNanos == null || payNanos <= BigInt.zero) return null;
    pay += payNanos;
    final notes = batch['notes'];
    if (notes is! List || notes.isEmpty) return null;
    for (final note in notes) {
      if (note is! Map) return null;
      final noteDest = note['dest']?.toString() ?? '';
      final nanos = BigInt.tryParse('${note['nanos'] ?? ''}');
      if (noteDest.isEmpty || nanos == null || nanos <= BigInt.zero) return null;
      inputs.add(SendSignInput(dest: noteDest, nanos: nanos));
    }
  }
  if (inputs.isEmpty || pay != amountNanos) return null;
  final fee = BigInt.tryParse('${plan['feeNanos'] ?? ''}');
  if (fee == null || fee < BigInt.zero) return null;
  var inputSum = BigInt.zero;
  for (final input in inputs) {
    inputSum += input.nanos;
  }
  final change = inputSum - pay - fee;
  if (change < BigInt.zero) return null;
  final outputs = <SendSignOutput>[
    SendSignOutput(label: 'Recipient', nanos: pay),
    SendSignOutput(label: 'Change', nanos: change),
  ];
  final hidden = outputCount - outputs.length;
  if (hidden < 0) return null;
  if (hidden > 0) {
    outputs.add(SendSignOutput(label: 'Hidden outputs: $hidden'));
  }
  return SendSignPreview(
    to: dest,
    amountNanos: amountNanos,
    feeNanos: fee,
    feeRateText: feeRateText,
    inputs: List<SendSignInput>.unmodifiable(inputs),
    outputs: List<SendSignOutput>.unmodifiable(outputs),
    outputCount: outputCount,
    walletMayReplace: walletMayReplace,
  );
}
