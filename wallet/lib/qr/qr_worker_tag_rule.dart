// The rule for a worker tag, as the pool has it (crypto/qr/miner_login.js). In a file of its own,
// with no screen code, so the wallet file and the command line check a tag by the same rule
// as Flux does.

final RegExp _workerName = RegExp(r'^[A-Za-z0-9_-]{1,32}$');

/// A worker tag as the pool takes one (crypto/qr/miner_login.js): a short name, never an
/// address and never key-like.
bool qrWorkerTagOk(String tag) =>
    _workerName.hasMatch(tag) && !RegExp(r'^(shear1|she1|ssa1)', caseSensitive: false).hasMatch(tag) && !RegExp(r'^[0-9a-fA-F]{32}$').hasMatch(tag);
