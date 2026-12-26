// The outbox (Owner, 22 Dec 2026): the bytes of each transaction the wallet has proved are on disk before
// a node sees them, so a wallet closed at any moment after hands the very same bytes in again when it is
// opened, until the chain settles it. One sealed file for each transaction beside the wallet file
// (shear_session.dart qrOutbox): not in the wallet file, which is written anew at every block, and not in
// a backup. The controller (qr_wallet_controller.dart) says when a file is written, read and deleted.
//
// Nothing here is a word of the chain's: a node's yes does not prove that it still has a transaction, and
// its no may be of a node that is behind. The ledger alone says what landed.
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;

import 'qr_suite.dart';

/// Where the bytes are kept. `id` is a transaction's digest (hex).
abstract interface class QrOutbox {
  /// Keeps `bytes` for `id`; the answer is their hash ([qrOutboxHash]), once they are on disk whole. A
  /// write that fails throws, and nothing may be handed in then.
  Future<String> write(String id, Uint8List bytes);

  /// The bytes of `id` whose hash is `hash`; null when there are none, or they are damaged. It throws when
  /// that can not be told now (the wallet file is locked).
  Future<Uint8List?> read(String id, String hash);

  /// Deletes those of `id`, if there are any.
  Future<void> delete(String id);

  /// Deletes what no transaction of `ids` needs: left by a wallet closed between two writes.
  Future<void> keepOnly(Set<String> ids);
}

/// The hash (hex) the wallet file keeps of a transaction's bytes.
String qrOutboxHash(Uint8List bytes) => sha256.convert(bytes).toString();

/// The least time between a hand-in and the next one the wallet makes again by itself: a node lets one in
/// every 10 s once a link's burst is used (sentinel/src/wallet_service.js WALLET_SUBMIT), and the burst is
/// left to the user's own.
const Duration qrAgainPace = Duration(seconds: 10);

/// How many blocks after a yes the same bytes are handed in again when no block holds them: the node may
/// have been started again since, and lost them.
const int qrAgainBlocks = 6;

/// How long the node that had a transaction may be gone before the node followed is handed it.
const Duration qrAgainAway = Duration(minutes: 2);

/// How long a node may take to answer a hand-in made again.
const Duration qrAgainTimeout = Duration(seconds: 30);

/// What a node's answer that is no yes means for a transaction that may still land.
///   has    the node, or its chain, has it, or another that spends the same: the ledger says which
///   later  not now, or not by this node: it is kept and handed in again
///   never  refused for good
enum QrHandInWord { has, later, never }

const Set<String> _has = {'mempool_conflict', 'stem_conflict', 'replace_named', 'double_spend', 'double_claim', 'lock_spent'};

const Set<String> _never = {
  'malformed', 'tx_kind', 'levy_floor', 'levy_cap', 'nullifier_repeat', 'claim_nullifier_repeat', //
  'ballot_limit', 'replace_outputs', 'replace_output_repeat', 'replace_levy', 'replace_limit',
};

final RegExp _proof = RegExp(r'^(spend|lock|batch|claim|reserve)_proof:(.*)$');

/// The meaning of the reason a node gave. One this wallet does not know is not taken as final, nor is a
/// proof the node could not check (its verifier is missing or failed).
QrHandInWord qrHandInWord(String? reason) {
  if (_has.contains(reason)) return QrHandInWord.has;
  if (_never.contains(reason)) return QrHandInWord.never;
  final proof = _proof.firstMatch(reason ?? '')?.group(2);
  if (proof != null && proof != 'verifier_error' && proof != 'no_verifier') return QrHandInWord.never;
  return QrHandInWord.later;
}

// What the wallet file keeps of a transaction's bytes and of where they went (QrHandedTx).
const Set<String> _ofBytes = {'bytes', 'node', 'sent', 'okAt', 'said', 'unlock', 'payment', 'unwished', 'ungiven'};

/// `record` with its checksum in it: a record of what is on its way, as the wallet file has it.
Map<String, Object?> qrSealed(Map<String, Object?> record) => {...record, 'sum': _sumOf(record)};

/// Whether `record` is one just as the wallet wrote it. No part of another is believed.
bool qrSealHolds(Object? record) {
  if (record is! Map || record['sum'] is! String) return false;
  try {
    return record['sum'] == _sumOf(record);
  } on Object {
    // A value no wallet file can hold.
    return false;
  }
}

// Over the fields in the order of their names: a file may give them back in another.
String _sumOf(Map<Object?, Object?> record) {
  Object? sorted(Object? v) => switch (v) {
        Map() => {for (final k in v.keys.map((k) => '$k').toList()..sort()) k: sorted(v[k])},
        List() => [for (final e in v) sorted(e)],
        _ => v,
      };
  return sha256.convert(utf8.encode(jsonEncode(sorted({...record}..remove('sum'))))).toString().substring(0, 32);
}

// One that was not as the wallet wrote it stays so.
Map<String, dynamic> _withoutBytes(Map<dynamic, dynamic> record) {
  final left = Map<String, dynamic>.from(record)..removeWhere((k, _) => _ofBytes.contains(k));
  return qrSealHolds(record) ? qrSealed(left..remove('sum')) : left;
}

/// A wallet state as a backup holds it. Not the coin goal nor the send or lock being made by itself: a
/// backup put back later would make that payment again, after its own went. Nor anything of the outbox: a
/// restored wallet holds the coins of what was on its way, but hands nothing in and has no word on what the
/// old device had not finished. Nor the votes still to cast: put back later, one would be cast over the choice
/// the old device has made since. (The tick "I never made a private code" of an earlier wallet is in no
/// record any more: qr_private_codes.dart reads a record that has it as one without.)
Map<String, dynamic> qrStateForBackup(Map<dynamic, dynamic> state) {
  final out = Map<String, dynamic>.from(state)
    // What this device was asked about its own node, and answered (QrWalletSync.publicAsk).
    ..remove('publicAsk')
    ..remove('coinGoal')
    ..remove('coinEnding')
    ..remove('unfinished');
  // Of the votes, those still to cast (they name their `tags`) are left out; the record of one
  // handed in with no answer stays, so the restored wallet can say what became of it.
  final votes = out.remove('votes');
  if (votes is List) {
    final told = [
      for (final v in votes)
        if (v is Map && !v.containsKey('tags')) v,
    ];
    if (told.isNotEmpty) out['votes'] = told;
  }
  if (out['handed'] case final List list) {
    out['handed'] = [
      for (final t in list)
        // One still being made was never handed in: it holds nothing.
        if (t is! Map || t['making'] == null) t is Map ? _withoutBytes(t) : t,
    ];
  }
  return out;
}
