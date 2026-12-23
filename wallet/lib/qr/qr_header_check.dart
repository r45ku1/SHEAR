// How a light wallet checks the headers a node gives it (owner ruling PL-7 B), with the chain's
// own rules (node.js checkHeaders, difficulty.js, share_dag.js): each header names the block
// before it, is later than it, is not from the future, and has the bits the difficulty rule
// gives. Its proof of work is re-hashed:
//   - on every one of the last 32 below the tip the node reports;
//   - on a 1-in-32 sample of the rest, drawn here from the system's secure source and never told
//     to the node, so a node that hands over a made-up chain must still do the real work for
//     every header it cannot know is unchecked;
//   - on none when the node is on the wallet's own machine: that node checked all of it.
// A header's work costs a RandomX key set-up and one hash (ShearHash-v3, keyed by the header's own
// contents), so checking every one is too slow on a phone; the checkpoint proof can replace the
// sample later. Whole numbers only, as the chain.
import 'dart:math';
import 'dart:typed_data';

import 'qr_block.dart';
import 'qr_suite.dart';

export 'qr_block.dart' show qrHeaderLen;

/// How far ahead of the wallet's clock a header's time may be (share_dag.js HEADER_AHEAD_MS).
final BigInt qrHeaderAheadMs = BigInt.from(15000);

/// The difficulty rule (difficulty.js): ASERT towards one block every 90 s, one bit for every two
/// hours ahead of the schedule; bits are a base-2 logarithm with 16 fraction bits.
final BigInt _blockIntervalMs = BigInt.from(90000);
final BigInt _halflifeMs = BigInt.from(7200000);
final BigInt _bitsOne = BigInt.from(65536);
const int qrMinBits = 4 * 65536;
const int qrMaxBits = qrMaxTier * 65536 + 65535;

/// The last headers below the tip whose work is always re-hashed, and the share of the rest.
const int qrWorkRecent = 32;
const int qrWorkSampleOneIn = 32;

/// A block as the next header builds on it: { id, height, bits, timeMs } (node.js at()).
class QrChainPoint {
  const QrChainPoint({required this.id, required this.height, required this.bits, required this.timeMs});
  final Uint8List id;
  final int height;
  final int bits;
  final BigInt timeMs;
}

/// The id the next header names as its previous block (block.js headerId).
Uint8List qrHeaderId(Uint8List header) {
  qrDecodeHeader(header);
  return qrH('header', [header]);
}

BigInt _divRound(BigInt numer, BigInt denom) {
  final abs = numer.isNegative ? -numer : numer;
  final q = (abs + denom ~/ BigInt.two) ~/ denom;
  return numer.isNegative ? -q : q;
}

/// A release checkpoint as a wallet's sync holds it: the chain it follows has the block of
/// this id at this height, or it is not followed (qr_wallet_sync.dart, C-1225).
typedef QrCheckpoint = ({int height, Uint8List id});

/// The bits of the block after `parent` on the chain of `genesis` (difficulty.js bitsAfter).
int qrBitsAfter(QrChainPoint genesis, QrChainPoint parent) {
  if (parent.height < 0) throw QrError('qr_difficulty');
  final ahead = BigInt.from(parent.height) * _blockIntervalMs - (parent.timeMs - genesis.timeMs);
  final next = BigInt.from(genesis.bits) + _divRound(ahead * _bitsOne, _halflifeMs);
  if (next < BigInt.from(qrMinBits)) return qrMinBits;
  if (next > BigInt.from(qrMaxBits)) return qrMaxBits;
  return next.toInt();
}

// 2^(2^-k) for k = 1 to 16, scaled by 2^64 and rounded down: each the integer square root of the
// one before (share_dag.js).
final BigInt _one = BigInt.one << 64;
final List<BigInt> _roots = () {
  BigInt isqrt(BigInt n) {
    if (n < BigInt.two) return n;
    var x = BigInt.one << ((n.bitLength + 1) ~/ 2);
    for (;;) {
      final y = (x + n ~/ x) >> 1;
      if (y >= x) return x;
      x = y;
    }
  }

  final out = <BigInt>[];
  var r = BigInt.two * _one;
  for (var k = 0; k < 16; k++) {
    r = isqrt(r * _one);
    out.add(r);
  }
  return out;
}();

/// The target work of a block, in expected hashes, from its bits (share_dag.js blockWork).
BigInt qrBlockWork(int bits) {
  if (bits < 0 || (bits >> 16) > qrMaxTier) throw QrError('qr_bits');
  var m = _one;
  for (var k = 0; k < 16; k++) {
    if (bits & (0x8000 >> k) != 0) m = (m * _roots[k]) >> 64;
  }
  return (m << (bits >> 16)) >> 64;
}

/// Does a proof-of-work hash meet `work` (share_dag.js meetsWork)? The hash as a whole number,
/// times the work, is below the size of the hash space.
bool qrMeetsWork(Uint8List hash, BigInt work) {
  if (hash.length < 16 || work < BigInt.one) throw QrError('qr_share_hash');
  var n = BigInt.zero;
  for (final b in hash) {
    n = (n << 8) | BigInt.from(b);
  }
  return n * work < (BigInt.one << (8 * hash.length));
}

/// Which headers' work is re-hashed.
class QrWorkPolicy {
  QrWorkPolicy._(this._mode, this.tipHeight, this._random, this.secure);

  /// Every header (tests, and a wallet asked to check all).
  factory QrWorkPolicy.every() => QrWorkPolicy._(0, 0, null, true);

  /// The last 32 below `tipHeight`, and a secret 1-in-32 sample of the rest. `random` is for
  /// tests only: without it the draw is the system's secure source.
  factory QrWorkPolicy.sample({required int tipHeight, Random? random}) =>
      QrWorkPolicy._(1, tipHeight, random ?? Random.secure(), random == null);

  /// A node on the wallet's own machine: it checked the work itself.
  factory QrWorkPolicy.trustedNode() => QrWorkPolicy._(2, 0, null, true);

  final int _mode;
  final int tipHeight;
  final Random? _random;

  /// Whether the sample comes from the system's secure source.
  final bool secure;

  /// Whether it takes the node's word for the work of every header: the user's own machine's node.
  bool get trustsNode => _mode == 2;

  bool checks(int height) {
    switch (_mode) {
      case 0:
        return true;
      case 2:
        return false;
    }
    if (height > tipHeight - qrWorkRecent) return true;
    return _random!.nextInt(qrWorkSampleOneIn) == 0;
  }
}

/// Headers checked in order and kept, from a block the wallet holds (node.js HeaderRun).
class QrHeaderRun {
  QrHeaderRun(this.base);
  final QrChainPoint base;
  final List<Uint8List> headers = [];
  final List<QrChainPoint> chain = [];

  /// The work of the first i + 1 headers.
  final List<BigInt> cum = [];

  /// The highest header whose own work was hashed and found good; 0 when none was (the policy left
  /// each of them out of its sample, or trusts the node).
  int worked = 0;

  int get length => headers.length;
  QrChainPoint get tip => chain.isEmpty ? base : chain.last;
  BigInt get work => cum.isEmpty ? BigInt.zero : cum.last;
}

class QrHeaderVerdict {
  const QrHeaderVerdict._(this.ok, this.reason, this.height);
  final bool ok;
  final String? reason;

  /// On a pass, the run's tip; on a refusal, the height of the header refused.
  final int height;
}

/// Check `headers` in order onto `run` (node.js checkHeaders): a header that fails ends the check
/// with its reason and height, and the run keeps what held before it. `hash` is ShearHash-v3 of a
/// 128-byte header (shear_v3_ffi.dart shearV3Native); null or all zero is no hash.
QrHeaderVerdict qrCheckHeaders(
  QrHeaderRun run,
  List<Uint8List> headers, {
  required QrChainPoint genesis,
  required BigInt nowMs,
  required QrWorkPolicy work,
  required Uint8List? Function(Uint8List header) hash,
  // Whether the header at a height has its work judged: by default the policy's own draw. A
  // caller that comes back to the same header gives the draw it made the first time.
  bool Function(int height)? checksWork,
}) {
  final checks = checksWork ?? work.checks;
  var parent = run.tip;
  for (final header in headers) {
    final height = parent.height + 1;
    QrHeader h;
    try {
      h = qrDecodeHeader(header);
    } on QrError catch (e) {
      return QrHeaderVerdict._(false, 'malformed:${e.reason}', height);
    }
    if (!_same(h.prev, parent.id)) return QrHeaderVerdict._(false, 'header_prev', height);
    if (h.timeMs > nowMs + qrHeaderAheadMs) return QrHeaderVerdict._(false, 'block_time_ahead', height);
    if (h.timeMs <= parent.timeMs) return QrHeaderVerdict._(false, 'share_time', height);
    final bits = qrBitsAfter(genesis, parent);
    if (h.bits != bits) return QrHeaderVerdict._(false, 'share_bits', height);
    if (checks(height)) {
      final got = hash(header);
      if (got == null || got.length != 32 || got.every((b) => b == 0)) return QrHeaderVerdict._(false, 'pow_error', height);
      if (!qrMeetsWork(got, qrBlockWork(bits))) return QrHeaderVerdict._(false, 'block_work', height);
      run.worked = height;
    }
    parent = QrChainPoint(id: qrH('header', [header]), height: height, bits: bits, timeMs: h.timeMs);
    run.cum.add(run.work + qrBlockWork(bits));
    run.headers.add(Uint8List.fromList(header));
    run.chain.add(parent);
  }
  return QrHeaderVerdict._(true, null, run.tip.height);
}

bool _same(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  var d = 0;
  for (var i = 0; i < a.length; i++) {
    d |= a[i] ^ b[i];
  }
  return d == 0;
}
