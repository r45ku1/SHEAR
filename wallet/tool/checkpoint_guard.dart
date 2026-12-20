import 'dart:io';

import 'package:shear_wallet/shear_checkpoint.dart';

/// Without `--release`, this is the pull-request self-test: a placeholder must
/// be rejected by [requireReleaseCheckpoint], and a real pin must pass.
/// `--release` is the release job. A placeholder or empty pin exits 1, unless the chain has no
/// blocks to pin yet ([kCheckpointAwaitsChain]): then the pin must be clear, and the build goes on.
void main(List<String> args) {
  if (args.contains('--release')) {
    if (kCheckpointAwaitsChain) {
      if (!kCheckpointIsPlaceholder || kReleaseCheckpoint.hashHex.isNotEmpty || kReleaseCheckpoint.height != 0) {
        stderr.writeln('checkpoint pin guard: the chain is marked as having no blocks to pin, but a pin is set');
        exit(1);
      }
      stdout.writeln('checkpoint pin guard: no block of the chain is pinned yet; the build starts without a checkpoint');
      return;
    }
    try {
      requireReleaseCheckpoint();
    } on StateError catch (e) {
      stderr.writeln('checkpoint pin guard: $e');
      exit(1);
    }
    return;
  }
  final placeholder =
      kCheckpointIsPlaceholder || !checkpointPinWellFormed(kReleaseCheckpoint);
  if (!placeholder) {
    requireReleaseCheckpoint();
    return;
  }
  try {
    requireReleaseCheckpoint();
  } on StateError {
    return;
  }
  stderr.writeln('checkpoint pin guard accepted an empty pin');
  exit(1);
}
