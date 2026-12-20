// The wallet core on the new chain: what a wallet reads of a block (whitepaper section 2), as
// crypto/qr/block.js, share_dag.js and the transaction modules have it: the 128-byte header, the
// coinbase digest, the body root from a template, the three tier roots of a body, and the public
// halves (cores) of a scan-only body's transactions. Values come as qrWireDecode gives them
// (Map, List, Uint8List, int, BigInt, bool, null). Every refusal is a QrError with the chain's
// reason text. Checked byte for byte by test/qr_scan_vector_test.dart.
import 'dart:typed_data';

import 'qr_keys.dart';
import 'qr_suite.dart';

const int qrHeaderLen = 128;
const int qrHeaderVersion = 1;
const int qrCoinbaseLen = 99;
const int qrMaxTier = 62;
const List<int> qrPoolFeeRatesBps = [50, 100, 150, 200];
// The one length a delivery ciphertext has (crypto/qr/params.js DELIVERY_CT_BYTES).
const int qrDeliveryCtBytes = 32 + 4433 + 8 + 48 + 48 + 32 + 256 + 16;

// The body item kinds (block.js KIND).
const int qrKindSpend = 0;
const int qrKindLock = 1;
const int qrKindBatch = 2;
const int qrKindClaim = 3;
const int qrKindReserve = 4;

final Uint8List _zero48 = Uint8List(qrDigestLen);

bool qrSameBytes(Object? a, Object? b) {
  if (a is! Uint8List || b is! Uint8List || a.length != b.length) return false;
  var d = 0;
  for (var i = 0; i < a.length; i++) {
    d |= a[i] ^ b[i];
  }
  return d == 0;
}

bool _isZero(Uint8List b) => qrSameBytes(b, _zero48);

Uint8List _need48(Object? b, String what) {
  if (b is! Uint8List || b.length != qrDigestLen) throw QrError('qr_bytes48:$what');
  return b;
}

Uint8List _u64(Object? v, String what) {
  if (v is! BigInt) throw QrError('qr_u64:$what');
  return qrU64le(v, what);
}

BigInt _readU64le(Uint8List b, int at) {
  var n = BigInt.zero;
  for (var i = 7; i >= 0; i--) {
    n = (n << 8) | BigInt.from(b[at + i]);
  }
  return n;
}

/// A block header as the chain reads it (block.js decodeHeader).
class QrHeader {
  QrHeader._(this.prev, this.bodyRoot, this.timeMs, this.bits, this.nonce);
  final Uint8List prev;
  final Uint8List bodyRoot;
  final BigInt timeMs;
  final int bits;
  final BigInt nonce;
}

QrHeader qrDecodeHeader(Uint8List bytes) {
  if (bytes.length != qrHeaderLen) throw QrError('qr_header_len');
  final d = ByteData.sublistView(bytes);
  if (d.getUint32(0, Endian.little) != qrHeaderVersion) throw QrError('qr_header_version');
  for (var i = 120; i < qrHeaderLen; i++) {
    if (bytes[i] != 0) throw QrError('qr_header_reserved');
  }
  return QrHeader._(
    Uint8List.fromList(bytes.sublist(4, 52)),
    Uint8List.fromList(bytes.sublist(52, 100)),
    _readU64le(bytes, 100),
    d.getUint32(108, Endian.little),
    _readU64le(bytes, 112),
  );
}

/// The digest of a block's coinbase (share_dag.js coinbaseDigest(decodeCoinbase(encodeCoinbase(c))))
/// from the coinbase record a node serves: { commitment, tier, feeBps, poolCommitment }. A fee rate
/// left out is no fee, a pool commitment left out is zero, as the chain writes them.
Uint8List qrCoinbaseDigest(Object? coinbase) {
  if (coinbase == null) throw QrError('qr_coinbase');
  final c = coinbase is Map ? coinbase : const <String, Object?>{};
  final tier = c['tier'];
  if (tier is! int || tier < 0 || tier > qrMaxTier) throw QrError('qr_tier');
  final feeBps = c.containsKey('feeBps') ? c['feeBps'] : 0;
  if (feeBps is! int || (feeBps != 0 && !qrPoolFeeRatesBps.contains(feeBps))) throw QrError('qr_coinbase_fee');
  final b = Uint8List(qrCoinbaseLen);
  b.setRange(0, 48, _need48(c['commitment'], 'commitment'));
  b[48] = tier;
  b[49] = feeBps & 0xff;
  b[50] = feeBps >> 8;
  b.setRange(51, 99, c.containsKey('poolCommitment') ? _need48(c['poolCommitment'], 'pool_commitment') : _zero48);
  return qrH('coinbase', [b]);
}

// The parts a body root covers (block.js ROOT_PARTS); a template holds all but the coinbase.
const List<String> _rootParts = [
  'coreRoot', 'deliveryRoot', 'proofRoot', 'noteRoot', 'claimRoot', 'lockRoot', 'dagRoot', 'coinbase',
  'nextRoot', 'seatRoot', 'items', 'nullifiers', 'claimNullifiers', 'bytes',
];

/// The body root from a block's template and its coinbase digest (block.js bodyRootFrom with
/// { ...template, coinbase }): exactly the template's thirteen parts, each of its form.
Uint8List qrBodyRootFrom(Map<Object?, Object?> template, Uint8List coinbaseDigest) {
  final parts = <Object?, Object?>{...template, 'coinbase': coinbaseDigest};
  if (parts.length != _rootParts.length || !_rootParts.every(parts.containsKey)) throw QrError('qr_body_parts');
  return qrH('body', [
    _need48(parts['coreRoot'], 'core_root'),
    _need48(parts['deliveryRoot'], 'delivery_root'),
    _need48(parts['proofRoot'], 'proof_root'),
    _need48(parts['noteRoot'], 'note_root'),
    _need48(parts['claimRoot'], 'claim_root'),
    _need48(parts['lockRoot'], 'lock_root'),
    _need48(parts['dagRoot'], 'dag_root'),
    _need48(parts['coinbase'], 'coinbase'),
    _zero48,
    _need48(parts['nextRoot'], 'next_root'),
    _need48(parts['seatRoot'], 'seat_root'),
    _u64(parts['items'], 'items'),
    _u64(parts['nullifiers'], 'nullifiers'),
    _u64(parts['claimNullifiers'], 'claim_nullifiers'),
    _u64(parts['bytes'], 'bytes'),
  ]);
}

// A binary hash tree over a tier's leaves, in block order; an odd node is paired with the empty
// leaf. The root of no leaves is the empty leaf.
Uint8List _root(List<Uint8List> leaves) {
  final empty = qrH('emptyLeaf', const []);
  if (leaves.isEmpty) return empty;
  var level = leaves;
  while (level.length > 1) {
    final next = <Uint8List>[];
    for (var i = 0; i < level.length; i += 2) {
      next.add(qrH('bodyNode', [level[i], i + 1 < level.length ? level[i + 1] : empty]));
    }
    level = next;
  }
  return level[0];
}

Map<Object?, Object?> _item(Object? item) {
  if (item is! Map) throw QrError('qr_body_item');
  return item;
}

/// The three tier roots of a body whose items are { kind, core, cts } and whose proofs are dropped
/// (block.js tierRoots for a scan-only body: `proofRoot` kept, no `deliveryRoot`). A tier is whole
/// (every item carries it) or dropped (none does, the body holds its root); nothing between.
({Uint8List core, Uint8List delivery, Uint8List proof}) qrTierRoots(List<Object?> items, Object? deliveryRoot, Object? proofRoot) {
  final core = _root([
    for (final raw in items)
      () {
        final item = _item(raw);
        final kind = item['kind'];
        final core = item['core'];
        // The chain reads a kind as a number; anything else is no item.
        if (kind is! int) throw QrError('qr_body_item');
        if (core is! Uint8List) throw QrError('qr_hash_input:bodyCore');
        return qrH('bodyCore', [Uint8List.fromList([kind & 0xff]), core]);
      }(),
  ]);
  Uint8List tier(String part, Object? kept, Uint8List Function(Map<Object?, Object?>) leaf) {
    final have = items.where((i) => _item(i).containsKey(part)).length;
    if (kept == null && have == items.length) return _root([for (final i in items) leaf(_item(i))]);
    if (kept != null && have == 0) return _need48(kept, 'tier_root');
    throw QrError('qr_body_tier');
  }

  final delivery = tier('cts', deliveryRoot, (item) {
    final cts = item['cts'];
    if (cts is! List || cts.any((c) => c is! Uint8List)) throw QrError('qr_hash_input:bodyCt');
    return qrH('bodyCt', cts.cast<Uint8List>());
  });
  final proof = tier('proof', proofRoot, (item) {
    final p = item['proof'];
    if (p is! Uint8List) throw QrError('qr_hash_input:bodyProof');
    return qrH('bodyProof', [p]);
  });
  return (core: core, delivery: delivery, proof: proof);
}

/// The money notes one transaction of a scan-only body puts in the note tree, in their order
/// there, each with the ciphertext that delivers it (scan.js notesOf): two for a spend, the
/// change (its first ciphertext) for a lock transaction, one for a claim or a Reserve
/// transaction, one pair per spend of a batch.
class QrTxNote {
  QrTxNote(this.cm, this.ct);
  final Uint8List cm;
  final Uint8List ct;
}

// An item's ciphertexts are whole: exactly `count` of them, each of the one delivery length.
List<Uint8List> _wholeCts(Object? cts, int count) {
  if (cts is! List || cts.length != count || cts.any((c) => c is! Uint8List || c.length != qrDeliveryCtBytes)) {
    throw QrError('qr_body_cts');
  }
  return cts.cast<Uint8List>();
}

Uint8List _at(Uint8List core, int i) => Uint8List.fromList(core.sublist(4 + qrDigestLen * i, 4 + qrDigestLen * (i + 1)));

void _magic(Uint8List core, String magic) {
  for (var i = 0; i < 4; i++) {
    if (core[i] != magic.codeUnitAt(i)) throw QrError('qr_tx_magic');
  }
}

// tx.js: magic, anchor, two nullifiers, two commitments, fee.
const int qrTxCoreLen = 4 + 5 * qrDigestLen + 8;
List<Uint8List> _spendCms(Uint8List core) {
  if (core.length != qrTxCoreLen) throw QrError('qr_tx_core_len');
  _magic(core, 'QTX1');
  return [_at(core, 3), _at(core, 4)];
}

// lock.js: magic, anchor, two nullifiers, 16 lock commitments, the change commitment, fee, lock
// count, unit.
const int qrLockSlots = 16;
const int qrLockCoreLen = 4 + (3 + qrLockSlots + 1) * qrDigestLen + 8 + 1 + 1;
Uint8List _lockChangeCm(Uint8List core) {
  if (core.length != qrLockCoreLen) throw QrError('qr_tx_core_len');
  _magic(core, 'QLK1');
  final locks = core[qrLockCoreLen - 2];
  if (locks < 1 || locks > qrLockSlots) throw QrError('qr_lock_count');
  final unit = core[qrLockCoreLen - 1];
  if (unit != 0 && unit != 1) throw QrError('qr_lock_unit');
  return _at(core, 3 + qrLockSlots);
}

// dins.js: magic, anchor, one nullifier a slot, the note commitment, fee.
const int qrClaimCoreLen = 4 + (1 + qrClaimSlots + 1) * qrDigestLen + 8;
Uint8List _claimCm(Uint8List core) {
  if (core.length != qrClaimCoreLen) throw QrError('qr_tx_core_len');
  _magic(core, 'QCL1');
  return _at(core, 1 + qrClaimSlots);
}

// reserve_tx.js: magic, lock anchor, note anchor, lock nullifier, note nullifier, new leaf, note
// commitment, ballot tag, fee, number, mode, unit, choice.
const int qrReserveCoreLen = 4 + 7 * qrDigestLen + 8 + 8 + 3;
const int qrUnitHidden = 255;
Uint8List _reserveCm(Uint8List core) {
  if (core.length != qrReserveCoreLen) throw QrError('qr_tx_core_len');
  _magic(core, 'QRV1');
  const tail = 4 + 7 * qrDigestLen;
  final mode = core[tail + 16];
  final unit = core[tail + 17];
  final choice = core[tail + 18];
  final newLeaf = _at(core, 4);
  final tag = _at(core, 6);
  if (mode < 1 || mode > 3) throw QrError('qr_reserve_mode');
  if (mode == 1) {
    // A withdrawal shows its unit, leaves no leaf and carries no ballot.
    if (unit != 0 && unit != 1) throw QrError('qr_lock_unit');
    if (!_isZero(newLeaf)) throw QrError('qr_reserve_leaf');
    if (!_isZero(tag) || choice != 0) throw QrError('qr_reserve_ballot');
  } else if (mode == 2) {
    // A claim shows its unit, puts the lock back as a new leaf and carries no ballot.
    if (unit != 0 && unit != 1) throw QrError('qr_lock_unit');
    if (_isZero(newLeaf)) throw QrError('qr_reserve_leaf');
    if (!_isZero(tag) || choice != 0) throw QrError('qr_reserve_ballot');
  } else {
    // A vote does not show its unit, puts the lock back as a new leaf and carries one ballot.
    if (unit != qrUnitHidden) throw QrError('qr_lock_unit');
    if (_isZero(newLeaf)) throw QrError('qr_reserve_leaf');
    if (_isZero(tag) || choice < 1 || choice > 3) throw QrError('qr_reserve_ballot');
  }
  return _at(core, 5);
}

/// The notes of each transaction of a scan-only body (block.js prunedTxs, then scan.js notesOf):
/// every item a public half with no proof, its ciphertexts whole, its core one the chain reads.
List<List<QrTxNote>> qrPrunedTxNotes(List<Object?> items) {
  return [
    for (final raw in items)
      () {
        if (raw is! Map || raw.containsKey('proof')) throw QrError('qr_body_tier');
        final core = raw['core'];
        if (core is! Uint8List) throw QrError('qr_body_item');
        final kind = raw['kind'];
        switch (kind) {
          case qrKindSpend:
            final cts = _wholeCts(raw['cts'], 2);
            final cms = _spendCms(core);
            return [QrTxNote(cms[0], cts[0]), QrTxNote(cms[1], cts[1])];
          case qrKindLock:
            final cts = _wholeCts(raw['cts'], 2);
            return [QrTxNote(_lockChangeCm(core), cts[0])];
          case qrKindClaim:
            final cts = _wholeCts(raw['cts'], 1);
            return [QrTxNote(_claimCm(core), cts[0])];
          case qrKindReserve:
            final cts = _wholeCts(raw['cts'], 1);
            return [QrTxNote(_reserveCm(core), cts[0])];
          case qrKindBatch:
            // A batch is one item: its spends' cores in order, their ciphertexts in order.
            if (core.isEmpty || core.length % qrTxCoreLen != 0) throw QrError('qr_body_batch');
            final n = core.length ~/ qrTxCoreLen;
            final cts = _wholeCts(raw['cts'], 2 * n);
            return [
              for (var i = 0; i < n; i++)
                ...() {
                  final cms = _spendCms(Uint8List.sublistView(core, i * qrTxCoreLen, (i + 1) * qrTxCoreLen));
                  return [QrTxNote(cms[0], cts[2 * i]), QrTxNote(cms[1], cts[2 * i + 1])];
                }(),
            ];
          default:
            throw QrError('qr_tx_kind');
        }
      }(),
  ];
}

/// What one transaction of a scan-only body spends and makes, for a wallet: the note nullifiers it
/// spends (a spend's two, a lock transaction's two, a Reserve transaction's note; a claim spends
/// shares, not notes) and the rho of each money note it makes, in the order qrPrunedTxNotes gives
/// the notes.
class QrTxSpends {
  QrTxSpends(this.spent, this.rhos);
  final List<Uint8List> spent;
  final List<Uint8List> rhos;
}

QrTxSpends _spendOf(Uint8List core) {
  final nf0 = _at(core, 1), nf1 = _at(core, 2);
  return QrTxSpends([nf0, nf1], [qrOutputRho(nf0, nf1, 0), qrOutputRho(nf0, nf1, 1)]);
}

/// The spends of each transaction of a scan-only body, read with the same checks as
/// qrPrunedTxNotes.
List<QrTxSpends> qrPrunedTxSpends(List<Object?> items) {
  qrPrunedTxNotes(items);
  return [
    for (final raw in items)
      () {
        final item = raw as Map;
        final core = item['core'] as Uint8List;
        switch (item['kind']) {
          case qrKindSpend:
            return _spendOf(core);
          case qrKindLock:
            final nf0 = _at(core, 1), nf1 = _at(core, 2);
            return QrTxSpends([nf0, nf1], [qrLockOutputRho(nf0, nf1, qrLockSlots)]);
          case qrKindClaim:
            return QrTxSpends(const [], [qrClaimOutputRho([for (var i = 1; i <= qrClaimSlots; i++) _at(core, i)])]);
          case qrKindReserve:
            final lockNf = _at(core, 2), noteNf = _at(core, 3);
            return QrTxSpends([noteNf], [qrReserveRho(lockNf, noteNf, 1)]);
          default:
            // A batch: its spends in order.
            final parts = [
              for (var i = 0; i < core.length ~/ qrTxCoreLen; i++) _spendOf(Uint8List.sublistView(core, i * qrTxCoreLen, (i + 1) * qrTxCoreLen)),
            ];
            return QrTxSpends([for (final p in parts) ...p.spent], [for (final p in parts) ...p.rhos]);
        }
      }(),
  ];
}

/// The claim nullifiers a scan-only body's claims show, one a slot of each claim, in block order.
/// Read with the same checks as [qrPrunedTxNotes]. A claim spends shares, not notes.
List<Uint8List> qrPrunedClaimNullifiers(List<Object?> items) {
  qrPrunedTxNotes(items);
  final out = <Uint8List>[];
  for (final raw in items) {
    final item = raw as Map;
    if (item['kind'] != qrKindClaim) continue;
    final core = item['core'] as Uint8List;
    for (var i = 1; i <= qrClaimSlots; i++) {
      out.add(Uint8List.fromList(_at(core, i)));
    }
  }
  return out;
}

/// The digest that names one transaction item of a scan-only body (block.js itemDigest): the one
/// its proof is bound to, over its core, the hash of each ciphertext and the network's book; a
/// batch's is over its spends' own. The same id a node gives the transaction in its pool.
Uint8List qrItemDigest(Object? raw, Uint8List book) {
  final item = _item(raw);
  final core = item['core'];
  final cts = item['cts'];
  if (core is! Uint8List || cts is! List || cts.any((c) => c is! Uint8List)) throw QrError('qr_body_item');
  final hashes = [for (final c in cts) qrH('ct', [c as Uint8List])];
  qrNeed48(book, 'book');
  switch (item['kind']) {
    case qrKindSpend:
      if (hashes.length != 2) throw QrError('qr_body_cts');
      return qrH('tx', [core, hashes[0], hashes[1], book]);
    case qrKindLock:
      if (hashes.length != 2) throw QrError('qr_body_cts');
      return qrH('lockTx', [core, hashes[0], hashes[1], book]);
    case qrKindClaim:
      if (hashes.length != 1) throw QrError('qr_body_cts');
      return qrH('claimTx', [core, hashes[0], book]);
    case qrKindReserve:
      if (hashes.length != 1) throw QrError('qr_body_cts');
      return qrH('rsvTx', [core, hashes[0], book]);
    case qrKindBatch:
      final n = core.length ~/ qrTxCoreLen;
      if (n < 1 || core.length % qrTxCoreLen != 0 || hashes.length != 2 * n) throw QrError('qr_body_batch');
      return qrH('batch', [
        Uint8List.fromList([n]),
        for (var i = 0; i < n; i++) qrH('tx', [Uint8List.sublistView(core, i * qrTxCoreLen, (i + 1) * qrTxCoreLen), hashes[2 * i], hashes[2 * i + 1], book]),
      ]);
    default:
      throw QrError('qr_tx_kind');
  }
}

/// The levy one transaction item of a scan-only body pays, as its core names it (a batch's
/// spends' added up).
BigInt qrItemFee(Object? raw) {
  final item = _item(raw);
  final core = item['core'];
  if (core is! Uint8List) throw QrError('qr_body_item');
  BigInt at(int offset, int len) {
    if (core.length != len) throw QrError('qr_tx_core_len');
    return _readU64le(core, offset);
  }

  switch (item['kind']) {
    case qrKindSpend:
      return at(4 + 5 * qrDigestLen, qrTxCoreLen);
    case qrKindLock:
      return at(4 + (3 + qrLockSlots + 1) * qrDigestLen, qrLockCoreLen);
    case qrKindClaim:
      return at(4 + (1 + qrClaimSlots + 1) * qrDigestLen, qrClaimCoreLen);
    case qrKindReserve:
      return at(4 + 7 * qrDigestLen, qrReserveCoreLen);
    case qrKindBatch:
      if (core.isEmpty || core.length % qrTxCoreLen != 0) throw QrError('qr_body_batch');
      var sum = BigInt.zero;
      for (var i = 0; i < core.length ~/ qrTxCoreLen; i++) {
        sum += _readU64le(core, i * qrTxCoreLen + 4 + 5 * qrDigestLen);
      }
      return sum;
    default:
      throw QrError('qr_tx_kind');
  }
}

/// The mode a Reserve action of a scan-only body names (reserve_tx.js): 1 a withdrawal, 2 a claim
/// of one period, 3 a vote; null for any other item.
int? qrItemMode(Object? raw) {
  final item = _item(raw);
  if (item['kind'] != qrKindReserve) return null;
  final core = item['core'];
  if (core is! Uint8List || core.length != qrReserveCoreLen) throw QrError('qr_tx_core_len');
  return core[4 + 7 * qrDigestLen + 16];
}
