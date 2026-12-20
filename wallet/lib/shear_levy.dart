import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'shear_identity.dart';

const kLevyFloorUnits = 100;
/// Amount is not the price. Matches `LEVY_BPS` in `crypto/levy.js`.
const kLevyBps = 0;
const kLevyWeightRateDen = 2048;
const kSurgeMax = 3.0;
const kSurgeRef = 2048;
const kChainId = 2701;
/// Hard ceiling: 0.001 SHE. The pool rejects a paid fee above this.
/// [levyFromWeight] does not apply it. The ceiling is not the price.
const kLevyCapNanos = 100000000;

/// JSON byte length. Same one-pass input as `flowWeight` in `crypto/levy.js`.
int flowWeight(Object? tx) {
  try {
    return utf8.encode(jsonEncode(tx ?? <String, dynamic>{})).length;
  } catch (_) {
    return 0;
  }
}

/// max(floor, ceil(weight / 2048)). Any byte length. No amount. No cap.
int levyFromWeight(int weight) {
  final w = weight < 0 ? 0 : weight;
  final raw = (w + kLevyWeightRateDen - 1) ~/ kLevyWeightRateDen;
  return raw < kLevyFloorUnits ? kLevyFloorUnits : raw;
}

int levyBase(int amountNanos) {
  amountNanos;
  return kLevyFloorUnits;
}

double levySurge(int depth) {
  final d = depth < 0 ? 0 : depth;
  final s = d / kSurgeRef;
  if (s <= 0) return 0;
  if (s >= kSurgeMax) return kSurgeMax;
  return s;
}

/// Weight levy of a built body, raised by mempool fullness.
/// Depth 0 is [levyFromWeight]. A missing body returns the floor.
/// The cap rails a raised quote. It is not the price.
int levyAtDepth(int base, int depth) {
  final b = base < 0 ? 0 : base;
  if (depth <= 0) return b;
  final den = kSurgeRef;
  final full = (kSurgeMax * kSurgeRef).round();
  final used = depth > full ? full : depth;
  final raw = ((b * (den + used)) + den - 1) ~/ den;
  final raised = raw < b ? b : raw;
  return raised > kLevyCapNanos ? kLevyCapNanos : raised;
}

int levyNanos(int amountNanos, {int depth = 0, int? weight, Map<String, dynamic>? tx}) {
  if (weight != null) return levyAtDepth(levyFromWeight(weight), depth);
  if (tx != null) return levyAtDepth(levyFromWeight(flowWeight(tx)), depth);
  if (amountNanos < 0 || depth < 0) return kLevyFloorUnits;
  return kLevyFloorUnits;
}

String _bodyKind(Map<String, dynamic> tx) {
  final named = tx['kind']?.toString();
  if (named != null && named.isNotEmpty) return named;
  final vout = tx['vout'];
  if (vout is List && vout.isNotEmpty && vout.first is Map) {
    final k = (vout.first as Map)['kind']?.toString();
    if (k != null && k.isNotEmpty) return k;
  }
  return 'send';
}

/// Set `fee` from the body's current JSON length. One pass: the new fee is
/// not stringified again. Untaxed kinds are left unchanged.
Map<String, dynamic> bindWeightFee(Map<String, dynamic> tx) {
  if (!levyTaxed(_bodyKind(tx))) return tx;
  final l = levyFromWeight(flowWeight(tx));
  tx['fee'] = l;
  if (tx.containsKey('maxLevy') && tx['maxLevy'] != null) tx['maxLevy'] = l;
  return tx;
}

Map<String, dynamic> _weightCopy(Map<String, dynamic> source) {
  final draft = <String, dynamic>{};
  source.forEach((key, value) {
    if (key == 'fee' || key == 'maxLevy') return;
    draft[key] = value;
  });
  return draft;
}

void _attachFee(Map<String, dynamic> draft, int fee, {required bool maxLevy}) {
  draft['fee'] = fee;
  if (maxLevy) draft['maxLevy'] = fee;
}

/// One-pass weight fee, then raised until it still covers the body after the
/// signature is attached. The fee never moves down. Any body size.
/// A body whose levy is above [kLevyCapNanos] returns the cap; [weightFeeCovers] is then false.
int bindStableWeightFee(Map<String, dynamic> source, {bool maxLevy = false, int depth = 0}) {
  final draft = _weightCopy(source);
  final seen = depth < 0 ? 0 : depth;
  var fee = levyAtDepth(levyFromWeight(flowWeight(draft)), seen);
  if (fee > kLevyCapNanos) fee = kLevyCapNanos;
  _attachFee(draft, fee, maxLevy: maxLevy);
  for (var step = 0; step < 8; step++) {
    final need = levyFromWeight(flowWeight(draft));
    var target = levyAtDepth(need, seen);
    if (target > kLevyCapNanos) target = kLevyCapNanos;
    if (target <= fee) return fee;
    fee = target;
    draft['fee'] = fee;
    if (maxLevy) draft['maxLevy'] = fee;
  }
  return fee;
}

/// True when [fee] is inside the cap and covers the signed body. Does not write [source].
bool weightFeeCovers(int fee, Map<String, dynamic> source, {bool maxLevy = false}) {
  if (fee < 0 || fee > kLevyCapNanos) return false;
  final draft = _weightCopy(source);
  _attachFee(draft, fee, maxLevy: maxLevy);
  final need = levyFromWeight(flowWeight(draft));
  return fee >= need;
}

/// Fee for a reward claim. The same choice a send posts in `fee`.
/// Null is the weight floor of [body], or the levy floor when there is no body.
/// A higher [fee] is the mempool bid. Under the floor or over the cap is `levy`.
int rewardClaimFee({int? fee, Map<String, dynamic>? body, int depth = 0}) {
  if (body == null) {
    final floor = levyNanos(0);
    if (fee == null) return floor;
    if (fee < floor || fee > kLevyCapNanos) throw StateError('levy');
    return fee;
  }
  final source = Map<String, dynamic>.from(body);
  if (fee == null) return bindStableWeightFee(source, depth: depth);
  if (!weightFeeCovers(fee, source)) throw StateError('levy');
  return fee;
}

/// The reserved fee already sealed into outputs covers the one-pass weight
/// fee of [posted]. Does not write a smaller fee back onto [posted].
bool sealedFeeCovers(int reserved, Map<String, dynamic> posted) {
  if (reserved < 0) return false;
  final copy = <String, dynamic>{};
  posted.forEach((key, value) {
    copy[key] = value;
  });
  copy['fee'] = reserved;
  copy['maxLevy'] = reserved;
  bindWeightFee(copy);
  final bound = copy['fee'];
  return bound is int && reserved >= bound;
}


/// Posted fee for one kind. Priced from this draft, then raised by mempool
/// depth. [bindStableWeightFee] keeps the chain floor and cap as rails.
int postedKindFee(String kind, {int depth = 0, int nanos = 0}) {
  final draft = <String, dynamic>{
    'kind': kind,
    'programId': 'shear-reserve-v1',
    'nanos': nanos,
  };
  return bindStableWeightFee(draft, maxLevy: false, depth: depth);
}

/// Fee a production lock pays. The seal uses this when the caller passes no
/// fee. Mempool depth does not move it. The weight floor is not this price.
int builtLockFeeNanos() => kLevyCapNanos;

bool levyTaxed(String kind, {bool coinbase = false}) {
  if (coinbase) return false;
  const untaxed = {
    'claim',
    'hash',
    'pot',
    'reserve',
    'reserve-interest',
    'reserve-shortfall',
  };
  if (untaxed.contains(kind)) return false;
  const taxed = {
    'send',
    'evm-value',
    'pool-withdraw',
    'vortice-register',
    'transfer',
    'user-spend',
    'lock',
    'roll',
    'reward-claim',
  };
  return taxed.contains(kind);
}

/// Canonical pool admin fee dest (ssa1). Same hash as JS `poolFeeDest()`.
/// On-chain payouts cannot target raw she1.
const kPoolFeeDest = 'ssa1q4ke8sdxgma3sstuf6h0lsqh08w0e8qqkf7mfv6';

String poolFeeDest() {
  final d = sha256.convert(utf8.encode('shear-pool-fee-v1'));
  return encodeDestAddress(Uint8List.fromList(d.bytes.sublist(0, 20)));
}
