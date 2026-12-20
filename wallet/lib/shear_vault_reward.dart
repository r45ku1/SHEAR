import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'shear_admit.dart';
import 'shear_pack.dart' show reservePortalSpendSeed;
import 'shear_vault_blob.dart';

export 'shear_vault_blob.dart' show packVaultRewardProof, kVaultBlobVer;
import 'shear_admit_ffi.dart';
import 'shear_fs1.dart';
import 'shear_identity.dart' show kMagicMainnet, kRegtestBookMagic;
import 'shear_note.dart';
import 'shear_ristretto.dart';

const String kVaultRewardDst = 'shear-vault-reward-fs1-v1';
const String kVaultNullKeyDst = 'shear-vault-null-key-v1';
const String kVaultNullEpochDst = 'shear-vault-null-epoch-v1';
const String kVaultNullPrf = 'shear-vault-null-prf-v1';
const String kVaultRelDst = 'shear-vault-reward-rel-v1';
const String kVaultBalDst = 'shear-vault-reward-bal-v1';
const String kVaultLockBlindDst = 'shear-vault-lock-blind-v1';
const String kVaultLockOwnerDst = 'shear-vault-lock-owner-v1';
const int kVaultProofVer = 0xab;
const int kPiSheNanos = 314159265358;

/// A Vault lock row's bytes field as exactly [len] bytes, from a byte list or
/// its hex. Any other shape or length is null.
Uint8List? lockRowBytes(Object? raw, int len) {
  if (raw is List) {
    if (raw.length != len) return null;
    final out = Uint8List(len);
    for (var i = 0; i < len; i++) {
      final b = raw[i];
      if (b is! int || b < 0 || b > 255) return null;
      out[i] = b;
    }
    return out;
  }
  if (raw is String && raw.length == 2 * len && RegExp(r'^[0-9a-fA-F]*$').hasMatch(raw)) {
    final out = Uint8List(len);
    for (var i = 0; i < len; i++) {
      out[i] = int.parse(raw.substring(2 * i, 2 * i + 2), radix: 16);
    }
    return out;
  }
  return null;
}

/// Every field a Vault π lock row carries has its one shape: the leaf 64
/// bytes; the owner scalar, the blind and the output commit 32 bytes each;
/// the amount exactly π; the epochs a non-empty list and the unlock, epoch,
/// index and period non-negative integers; the portal a 64-hex id; the kind a
/// lock. A field the row does not carry is not judged here. Every reader that
/// counts, sums, signs, posts or joins lock rows uses this one rule (review
/// round 6, CA6-1 and VS6-1, and the sweep of that class).
bool lockRowShapeOk(Map<dynamic, dynamic> row) {
  final kind = row['kind'];
  if (kind != null && kind != '' && kind != 'lock') return false;
  if (row['note'] != null && lockRowBytes(row['note'], 64) == null) return false;
  if (row['scalar'] != null && lockRowBytes(row['scalar'], 32) == null) return false;
  if (row['blind'] != null && lockRowBytes(row['blind'], 32) == null) return false;
  if (row['commit'] != null && lockRowBytes(row['commit'], 32) == null) return false;
  final amount = row['amount'];
  if (amount != null && (amount is! int || amount != kPiSheNanos)) return false;
  for (final key in const ['unlock', 'unlockEpoch', 'lockEpoch', 'lockIndex', 'withdrawPeriod']) {
    final v = row[key];
    if (v != null && (v is! int || v < 0)) return false;
  }
  final epochs = row['epochs'];
  if (epochs != null && (epochs is! List || epochs.isEmpty || epochs.any((e) => e is! int || e < 0))) return false;
  final portal = row['portalId'];
  if (portal != null && (portal is! String || (portal.isNotEmpty && !RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(portal)))) {
    return false;
  }
  return true;
}

/// A Vault π lock row the wallet may count, sum, sign or post: its fields
/// have their shape ([lockRowShapeOk]) and it carries its leaf, owner scalar
/// and blind, and the amount, epochs and unlock that every withdraw, vote and
/// claim reader needs (review round 7, VS7-1: a row without one of them took
/// the leaf dedupe, stopped the rebuild and stripped the π row in a join).
bool isWellFormedLockRow(Map<dynamic, dynamic> row) =>
    lockRowCarriesTerms(row) && lockRowShapeOk(row) && row['note'] != null && row['scalar'] != null && row['blind'] != null;

/// The amount, the epochs and the unlock are on the row. Their shape is
/// [lockRowShapeOk]'s.
bool lockRowCarriesTerms(Map<dynamic, dynamic> row) =>
    row['amount'] != null && row['epochs'] != null && row['unlock'] != null;
const int kVaultUnlockOpen = 0xffffffff;
const String kVaultUnlockDst = 'shear-vault-unlock-base-v1';
const String kVaultGapDst = 'shear-vault-unlock-gap-v1';
const String kVaultGapEqDst = 'shear-vault-gap-eq-v1';
const String kVaultRetireDleqDst = 'shear-vault-retire-dleq-v1';

/// Testnet is 4 days. Mainnet (`shear-v1`) is 150. A day is 960 blocks of 90s.
/// Regtest is 64 blocks, 16 periods of 4 (C-881; crypto/pot_sched.js
/// epochBlocks).
const int kVaultEpochBlocksRegtest = 64;
int vaultEpochBlocksFor(String magic) {
  if (magic == kRegtestBookMagic) return kVaultEpochBlocksRegtest;
  return (magic == kMagicMainnet ? 150 : 4) * 960;
}

/// The epoch in milliseconds at the 90 s block target (crypto/pot_sched.js
/// epochMs): the clock a wallet places its withdraw slot and its local
/// epoch view on.
const int kVaultBlockMs = 90000;
int vaultEpochMsFor(String magic) => vaultEpochBlocksFor(magic) * kVaultBlockMs;

/// Blocks from a census open to its ballot close (crypto/leaf_vote.js
/// voteCloseHeight): mainnet stays open through day 122, every other book
/// one epoch.
int voteCloseBlocksFor(String magic) =>
    magic == kMagicMainnet ? (150 - 28) * 960 : vaultEpochBlocksFor(magic);

/// The vault day a claim slot is picked inside (crypto/vault_accrual.js
/// vaultDayBlocks): 2 blocks on regtest, else the 24-block day the wallet
/// has always used.
int vaultClaimSlotDayBlocksFor(String magic) => magic == kRegtestBookMagic ? 2 : 24;

int vaultPeriodBlocksFor(String magic) {
  final blocks = vaultEpochBlocksFor(magic);
  if (blocks % 16 != 0) throw StateError('stake_reward');
  return blocks ~/ 16;
}

/// Periods a lock must outlast. The same word as JS `consensusUnlockPeriod`.
int consensusUnlockPeriod(int lockEpoch) {
  final epoch = lockEpoch < 0 ? 0 : lockEpoch;
  return (epoch + 1) * 16;
}

/// Cutoff blocks at the end of an epoch. JS `stakeCutoffBlocks`.
int stakeCutoffBlocksFor(String magic) =>
    magic == kMagicMainnet ? 28 * 960 : vaultEpochBlocksFor(magic) ~/ 4;

/// The term of a lock mined at [lockHeight]. JS `lockTermOf`, the same
/// integers.
///
/// A lock mined before the cutoff is a lock of the epoch it is mined in. A
/// lock mined in the cutoff is a lock of the next epoch: it joins the lock
/// set at the first block of that epoch ([activateHeight]), has no claim and
/// no arrival part in the epoch it was mined in, sixteen claims in the next,
/// and unlocks when that epoch ends. [lockEpoch] is the epoch of the block
/// (the owner signature names it).
({int lockEpoch, int earnEpoch, int unlock, bool late, int activateHeight}) lockTermOf(
    int lockHeight, String magic) {
  if (magic.isEmpty) throw StateError('book_required');
  if (lockHeight < 0) throw StateError('lock_height');
  final width = vaultEpochBlocksFor(magic);
  final cut = stakeCutoffBlocksFor(magic);
  final lockEpoch = lockHeight ~/ width;
  final late = width > cut && lockHeight % width >= width - cut;
  final earnEpoch = late ? lockEpoch + 1 : lockEpoch;
  return (
    lockEpoch: lockEpoch,
    earnEpoch: earnEpoch,
    unlock: (earnEpoch + 1) * 16,
    late: late,
    activateHeight: late ? earnEpoch * width : lockHeight,
  );
}

/// The unlock period inside the leaf of a lock mined at [lockHeight].
int lockUnlockPeriod(int lockHeight, String magic) => lockTermOf(lockHeight, magic).unlock;

Element vaultUnlockBase() =>
    pointFrom(fromHashBytes(sha512Bytes(utf8Bytes(kVaultUnlockDst))));

const String kClaimTxidDst = 'shear-claim-txid-v1';
const String kClaimPortalDst = 'shear-claim-portal-v1';
const String kVaultCapDst = 'shear-epoch-cap-v1';
const String kVaultLeafDst = 'shear-vault-leaf-v1';

/// Author-built full-epoch cap. Fresh blinds. The claim blob version is kVaultProofVer.
Map<String, Uint8List> _lockCap({
  required int amount,
  required Uint8List lockBlind,
  required int bps,
  required int reward,
  required Uint8List rewardBlind,
  required AdmitNative admit,
}) {
  final product = BigInt.from(amount) * BigInt.from(bps);
  final capValue = product ~/ BigInt.from(10000);
  final rem = product - capValue * BigInt.from(10000);
  final slack = BigInt.from(9999) - rem;
  if (slack < BigInt.zero || capValue < BigInt.zero) throw StateError('stake_reward');
  final rCap = scalarBytes(randomScalar());
  final rRem = scalarBytes(randomScalar());
  final rSlack = scalarBytes(randomScalar());
  final capCommit = commitBytes(capValue.toInt(), rCap);
  final remCommit = commitBytes(rem.toInt(), rRem);
  final slackCommit = commitBytes(slack.toInt(), rSlack);
  final remP = pointFrom(remCommit);
  final slackP = pointFrom(slackCommit);
  final balP = subEl(addEl(remP, slackP), mulG(scalarFromInt(9999)));
  final balS = scalarAdd(scalarFromBytes(rRem), scalarFromBytes(rSlack));
  final bal = schnorrProveH(balP, balS, utf8Bytes(kVaultCapDst));
  final capRange = admit.proveRange(capValue, rCap);
  final remRange = admit.proveRange(rem, rRem);
  final slackRange = admit.proveRange(slack, rSlack);
  if (capRange == null || remRange == null || slackRange == null) {
    throw StateError('admit_native_required');
  }
  final diff = capValue - BigInt.from(reward);
  if (diff < BigInt.zero) throw StateError('stake_reward');
  final det = scalarBytes(hashToScalar([
    utf8Bytes('shear-epoch-cap-blind-v1'),
    lockBlind,
    _u32(bps),
  ]));
  final under = admit.proveRange(diff, scalarBytes(scalarSub(scalarFromBytes(rCap), scalarFromBytes(rewardBlind))));
  final pool = admit.proveRange(diff, scalarBytes(scalarSub(scalarFromBytes(det), scalarFromBytes(rewardBlind))));
  if (under == null || under.isEmpty || pool == null || pool.isEmpty) throw StateError('admit_native_required');
  return {
    'cap': capCommit,
    'capRange': capRange,
    'rem': remCommit,
    'remRange': remRange,
    'slack': slackCommit,
    'slackRange': slackRange,
    'balR': bal['R']!,
    'balZ': bal['z']!,
    'under': under,
    'pool': pool,
    'rCap': rCap,
    'rRem': rRem,
  };
}

bool _bytesEq(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Little-endian scalar. The relation's product is wider than a u64 and
/// still under 2^110, which is under the subgroup order.
Scalar scalarFromBigInt(BigInt n) {
  if (n < BigInt.zero || n.bitLength > 252) throw ArgumentError('scalar');
  final b = Uint8List(32);
  var v = n;
  final mask = BigInt.from(0xff);
  for (var i = 0; i < 32; i++) {
    b[i] = (v & mask).toInt();
    v >>= 8;
  }
  return scalarFromBytes(b);
}

Uint8List _u32(int n) {
  final b = Uint8List(4);
  ByteData.sublistView(b).setUint32(0, n, Endian.little);
  return b;
}

Uint8List _u64(int n) {
  final b = Uint8List(8);
  var x = n < 0 ? 0 : n;
  for (var i = 0; i < 8; i++) {
    b[i] = x & 0xff;
    x >>= 8;
  }
  return b;
}

Uint8List _u64big(BigInt n) {
  final b = Uint8List(8);
  var x = n < BigInt.zero ? BigInt.zero : n;
  final mask = BigInt.from(0xff);
  for (var i = 0; i < 8; i++) {
    b[i] = (x & mask).toInt();
    x >>= 8;
  }
  return b;
}

Uint8List _concat(List<Uint8List> parts) => concatBytes(parts);

Uint8List _sha256(Uint8List msg) => Uint8List.fromList(sha256.convert(msg).bytes);

/// The one-time 20-byte payout of a claim: keyed by the claimer's spend seed
/// and the claim's own nullifier, which the claim publishes. Two claims never
/// share it (each nullifier is new), no one without the seed can link it, and
/// a wallet restored from its seed finds the output from the chain alone.
Uint8List claimPayoutDest20(Uint8List seed, Uint8List nullifier) {
  final digest = _sha256(_concat([utf8Bytes(kClaimPayoutDst), seed, nullifier]));
  return Uint8List.fromList(digest.sublist(0, 20));
}

const String kClaimPayoutDst = 'shear-claim-payout-v2';

/// The nullifier a claim of the lock owned by [owner] publishes for [epoch]
/// (the period): the one the prover binds and the chain spends.
Uint8List vaultClaimNullifier(Uint8List owner, int epoch) {
  final epochEl = hashToRistretto(_u64(epoch), utf8Bytes(kVaultNullEpochDst));
  final nullP = pointBytes(mulEl(epochEl, scalarFromBytes(owner)));
  return _sha256(_concat([utf8Bytes(kVaultNullPrf), nullP]));
}

String _hex(List<int> b) {
  const d = '0123456789abcdef';
  final s = StringBuffer();
  for (final x in b) {
    s
      ..write(d[x >> 4])
      ..write(d[x & 15]);
  }
  return s.toString();
}

Uint8List _asBytes(Object? v) {
  if (v is Uint8List) return v;
  if (v is List<int>) return Uint8List.fromList(v);
  return Uint8List(0);
}

/// Same seed, index, amount, and lock time rebuild the lock blind.
Uint8List vaultLockBlindBytes(Uint8List seed, int index, int amount, int lockMs) {
  final s = hashToScalar([
    utf8Bytes(kVaultLockBlindDst),
    seed,
    _u64(index),
    _u64(amount),
    _u64(lockMs),
  ]);
  return scalarBytes(s);
}

/// Owner scalar for that lock. Not the wallet spend key.
Uint8List vaultLockOwnerBytes(Uint8List seed, int index) {
  return scalarBytes(hashToScalar([
    utf8Bytes(kVaultLockOwnerDst),
    seed,
    _u64(index),
  ]));
}

/// Vault key for the nullifier. Separate from the spend key and the owner scalar.
Uint8List vaultNullBytes(Uint8List seed, int index) {
  return scalarBytes(hashToScalar([
    utf8Bytes(kVaultNullKeyDst),
    seed,
    _u64(index),
  ]));
}

Element _commitUnits(BigInt v, Scalar r) {
  final vg = v == BigInt.zero ? ristrettoZero() : mulG(scalarFromBigInt(v));
  return addEl(vg, mulEl(noteH, r));
}

/// The 64-byte lock leaf the chain holds for a lock of [amount] by [owner]
/// with [blind] and [unlock]: what a frozen period root commits to.
Uint8List vaultLockLeafBytes(int amount, Uint8List owner, Uint8List blind, int unlock) =>
    _lockNote(amount, owner, blind, unlock);

Uint8List _lockNote(int amount, Uint8List owner, Uint8List blind, int unlock) {
  if (amount != kPiSheNanos) throw StateError('stake_reward');
  final pub = pointBytes(admitPub(scalarFromBytes(owner)));
  final bare = commitBytes(amount, blind);
  if (unlock == 0) return _concat([pub, bare]);
  final mixed = addBytes(
    bare,
    mulBytes(pointBytes(vaultUnlockBase()), scalarBytes(scalarFromU64(BigInt.from(unlock)))),
  );
  return _concat([pub, mixed]);
}

/// gap = unlock − period − 1, hidden in a commitment. gap·G and gap·U stay off the blob.
Map<String, dynamic> _proveGapCommit(int unlock, int epoch, AdmitNative admit) {
  final gap = unlock - epoch - 1;
  if (gap < 0 || gap > 0xffffffff) throw StateError('stake_reward');
  final r = randomScalar();
  final gapC = commitBytes(gap, scalarBytes(r));
  final range = admit.proveRange(BigInt.from(gap), scalarBytes(r));
  if (range == null || range.isEmpty) throw StateError('admit_native_required');
  return {'gap': gap, 'r': r, 'gapC': gapC, 'range': range};
}

/// openP = U·gap + H·openS and gapC = G·gap + H·r. Neither gap point is published.
Map<String, Uint8List> _proveGapEq({
  required int gap,
  required Scalar r,
  required Scalar openS,
  required Element openP,
  required int epoch,
  required Uint8List gapC,
  required String magic,
  required Uint8List digest,
}) {
  final kGap = randomScalar();
  final kR = randomScalar();
  final kS = randomScalar();
  final g = ristrettoG();
  final u = vaultUnlockBase();
  final a1 = addEl(mulEl(g, kGap), mulEl(noteH, kR));
  final a2 = addEl(mulEl(u, kGap), mulEl(noteH, kS));
  final a1b = pointBytes(a1);
  final a2b = pointBytes(a2);
  final openPb = pointBytes(openP);
  final e = hashToScalar([
    utf8Bytes(kVaultGapEqDst),
    utf8Bytes(magic),
    digest,
    _u64(epoch),
    a1b,
    a2b,
    gapC,
    openPb,
  ]);
  final x = scalarFromU64(BigInt.from(gap));
  return {
    'A1': a1b,
    'A2': a2b,
    'zGap': scalarBytes(scalarAdd(kGap, scalarMul(e, x))),
    'zR': scalarBytes(scalarAdd(kR, scalarMul(e, r))),
    'zS': scalarBytes(scalarAdd(kS, scalarMul(e, openS))),
  };
}

/// One claim or roll proof. The tree is the vault-lock set the caller
/// passes, never the chain admit set. A missing native library fails closed.
Map<String, dynamic> proveVaultLockReward({
  required List<Map<String, dynamic>> locks,
  int which = 0,
  required int rootEpoch,
  required int earnEpoch,
  required int bps,
  required int remainMs,
  required int span,
  // A fixed payout. Callers that claim for this wallet pass [payoutSeed]
  // instead, and the payout is claimPayoutDest20(payoutSeed, nullifier).
  Uint8List? dest20,
  Uint8List? payoutSeed,
  // The book the claim is posted to: the ledger's. No default (r46f WH46f-1).
  required String magic,
  // The owner's admit base (admitBaseBytes of the spend seed). The reward note
  // is wrapped to it, so the wallet that claims can open and spend the
  // reward. Without it the note is wrapped to a throwaway key and the reward
  // is lost to everyone (the bug R01b's e2e caught).
  Uint8List? admitBase,
  // The period's frozen leaf set (every lock leaf on the chain before the
  // period start, in block order), when the claim is proved against the
  // chain's root rather than this wallet's own leaves. [which] then indexes
  // this list, and [locks] holds the one leaf this wallet owns.
  List<Uint8List>? leaves,
}) {
  if (magic.isEmpty) throw StateError(kErrProverNoBook);
  final fs1 = Fs1Native.tryLoad();
  if (fs1 == null) throw StateError('fs1_prover_unavailable');
  if (rootEpoch != earnEpoch) throw StateError('stake_reward');
  if (locks.isEmpty || which < 0) throw StateError('unsigned');
  if (leaves == null && which >= locks.length) throw StateError('unsigned');
  if (leaves != null && (locks.length != 1 || which >= leaves.length)) throw StateError('unsigned');
  if (payoutSeed != null && payoutSeed.length != 32) throw StateError('unsigned');
  if (payoutSeed == null && (dest20 == null || dest20.length != 20)) throw StateError('unsigned');
  final notes = <Uint8List>[];
  final blinds = <Uint8List>[];
  final owners = <Uint8List>[];
  final amounts = <int>[];
  final unlocks = <int>[];
  for (final lock in locks) {
    final amount = (lock['amount'] as num).toInt();
    if (amount != kPiSheNanos) throw StateError('stake_reward');
    final index = (lock['index'] as num?)?.toInt() ?? 0;
    final lockMs = (lock['lockMs'] as num?)?.toInt() ?? 0;
    final seed = _asBytes(lock['seed']);
    var owner = _asBytes(lock['scalar']);
    var blind = _asBytes(lock['blind']);
    var unlock = kVaultUnlockOpen;
    if (lock['unlockEpoch'] != null) unlock = (lock['unlockEpoch'] as num).toInt();
    final ownerSeed = seed.length == 32 ? (reservePortalSpendSeed(seed, index) ?? seed) : null;
    if (owner.length != 32) {
      if (ownerSeed == null) owner = scalarBytes(randomScalar());
      else owner = vaultLockOwnerBytes(ownerSeed, index);
    }
    if (blind.length != 32) {
      if (ownerSeed == null) blind = scalarBytes(randomScalar());
      else blind = vaultLockBlindBytes(ownerSeed, index, amount, 0);
    }
    if (lock['unlockEpoch'] == null && ownerSeed != null) {
      final epoch = (lock['lockEpoch'] as num?)?.toInt() ?? 0;
      unlock = consensusUnlockPeriod(epoch);
    }
    notes.add(_lockNote(amount, owner, blind, unlock));
    blinds.add(blind);
    owners.add(owner);
    amounts.add(amount);
    unlocks.add(unlock);
  }
  // With a frozen set, the owned leaf is locks[0] and must be leaves[which].
  final ownIdx = leaves == null ? which : 0;
  if (leaves != null) {
    final own = notes[0];
    final at = leaves[which];
    if (at.length != 64 || !_bytesEq(at, own)) throw StateError('leaf_not_in_set');
    for (final leaf in leaves) {
      if (leaf.length != 64) throw StateError('unsigned');
    }
  }
  final treeNotes = leaves ?? notes;
  final handle = fs1.treeNew();
  if (handle == 0) throw StateError('fs1_prover_unavailable');
  try {
    final packed = _concat(treeNotes);
    if (!fs1.treeAppend(handle, packed)) throw StateError('fs1_prover_unavailable');
    final root = fs1.treeRoot(handle);
    if (root == null || root.length != 32) throw StateError('fs1_prover_unavailable');
    // Callers that pass the epoch length twice ask for one period.
    // An explicit hold that is not that length is one interval, in blocks.
    // rate_e is the whole-epoch total. The packed span is epoch blocks.
    if (remainMs <= 0 || span <= 0) throw StateError('stake_reward');
    final blocks = vaultEpochBlocksFor(magic);
    final period = vaultPeriodBlocksFor(magic);
    var covered = period;
    if (remainMs != span) {
      if (remainMs > blocks) throw StateError('stake_reward');
      covered = remainMs;
    }
    final unlock = unlocks[ownIdx];
    final epoch = earnEpoch;
    if (epoch >= unlock) throw StateError('stake_reward');
    final amount = BigInt.from(amounts[ownIdx]);
    final rate = BigInt.from(bps);
    final bound = BigInt.one << 110;
    final product = amount * rate * BigInt.from(covered);
    final denom = BigInt.from(blocks) * BigInt.from(10000);
    if (product <= BigInt.zero || product >= bound || denom <= BigInt.zero || denom >= bound) {
      throw StateError('stake_reward');
    }
    final nanos = product ~/ denom;
    if (nanos <= BigInt.zero || nanos.bitLength > 53) throw StateError('stake_reward');
    final reward = nanos.toInt();
    final admit = AdmitNative.tryLoad();
    if (admit == null) throw StateError('admit_native_required');
    final nullifierPre = vaultClaimNullifier(owners[ownIdx], epoch);
    final payTo = payoutSeed != null ? claimPayoutDest20(payoutSeed, nullifierPre) : dest20!;
    final noteR = randomScalar();
    final noteCommit = noteCommitOfDest20(payTo);
    final noteC = pointBytes(_commitUnits(nanos, noteR));
    final noteRange = admit.proveRange(nanos, scalarBytes(noteR));
    if (noteRange == null || noteRange.isEmpty) throw StateError('admit_native_required');
    final ownerBase = admitBase != null && admitBase.length == 32 ? canonicalNonIdentity(admitBase) : null;
    // A reward paid to a seed-found output must be wrapped to the owner's base, or
    // nobody can spend it: with payoutSeed set and no usable base, refuse.
    if (payoutSeed != null && ownerBase == null) throw StateError('unsigned');
    final wrapBase = ownerBase ?? admitPub(randomScalar());
    // The reward is built by the claiming wallet, not by a validator: it is
    // keyed with the secret delta of its own wrap (R98), so the key does not
    // name the owner's base. The owner finds x with ownAdmitScalar.
    final wrapped = attachWalletAdmitPub({
      'r': scalarBytes(noteR),
      'noteCommit': noteCommit,
      'commit': noteC,
    }, admitBase: wrapBase, v: nanos);
    final noteAdmitPub = wrapped['admitPub'] as Uint8List;
    final amtCt = wrapped['amtCt'];
    if (amtCt is! Uint8List || amtCt.length != 8) throw StateError('unsigned');
    final gap = _proveGapCommit(unlock, epoch, admit);
    final preimage = _sha256(_concat([
      utf8Bytes(kClaimTxidDst),
      noteC,
      noteCommit,
      payTo,
      amtCt,
      nullifierPre,
      _u64(epoch),
      _u64(reward),
    ]));
    final digest = _sha256(_concat([
      utf8Bytes(kVaultRewardDst),
      utf8Bytes(magic),
      root,
      _u64(epoch),
      _u32(bps),
      _u64(blocks),
      _u64(reward),
      _u64(covered),
      gap['gapC'] as Uint8List,
      noteC,
      noteCommit,
      payTo,
      amtCt,
      preimage,
    ]));
    final epochBase = pointBytes(hashToRistretto(_u64(epoch), utf8Bytes(kVaultNullEpochDst)));
    final proved = fs1.proveUnlinked(handle, [which], [owners[ownIdx]], digest, epoch, epochBase);
    if (proved == null || proved.records.isEmpty || proved.link.length < 96) throw StateError('fs1_prover_unavailable');
    final record = proved.records.first;
    if (record.length != kFs1RecordBytes || record[0] != kFs1Wire) throw StateError('fs1_prover_unavailable');
    final cTilde = Uint8List.sublistView(record, 33, 65);
    final t = proved.t.first;
    final openS = scalarAdd(scalarFromBytes(blinds[ownIdx]), scalarFromBytes(t));
    final openP = subEl(
      subEl(pointFrom(cTilde), mulG(scalarFromBigInt(BigInt.from(kPiSheNanos)))),
      mulEl(vaultUnlockBase(), scalarFromU64(BigInt.from(epoch + 1))),
    );
    final gapN = gap['gap'] as int;
    final hidden = addEl(
      mulEl(vaultUnlockBase(), scalarFromU64(BigInt.from(gapN))),
      mulEl(noteH, openS),
    );
    if (!elementEq(openP, hidden)) throw StateError('stake_reward');
    final eq = _proveGapEq(
      gap: gapN,
      r: gap['r'] as Scalar,
      openS: openS,
      openP: openP,
      epoch: epoch,
      gapC: gap['gapC'] as Uint8List,
      magic: magic,
      digest: digest,
    );
    final portalWord = _sha256(_concat([utf8Bytes(kClaimPortalDst), payTo]));
    final noteExtra = _sha256(_concat([utf8Bytes(kVaultBalDst), preimage, portalWord]));
    final noteP = subEl(pointFrom(noteC), mulG(scalarFromBigInt(nanos)));
    if (!elementEq(noteP, mulEl(noteH, noteR))) throw StateError('stake_reward');
    final noteOpen = schnorrProveH(noteP, noteR, noteExtra);
    final linkAnn = Uint8List.sublistView(proved.link, 0, 32);
    final linkSr = Uint8List.sublistView(proved.link, 32, 64);
    final linkN = Uint8List.sublistView(proved.link, 64, 96);
    final stable = pointBytes(mulEl(
      hashToRistretto(pointBytes(admitPub(scalarFromBytes(owners[ownIdx]))), utf8Bytes('shear-admit-Hp')),
      scalarFromBytes(owners[ownIdx]),
    ));
    final tag = Uint8List.sublistView(record, 1, 33);
    if (_bytesEq(stable, tag)) throw StateError('stake_reward');
    final nullifier = _sha256(_concat([utf8Bytes(kVaultNullPrf), linkN]));
    if (!_bytesEq(nullifier, nullifierPre)) throw StateError('stake_reward');
    final header = packVaultRewardProof(
      fs1: proved.fs1,
      record: record,
      bps: bps,
      span: blocks,
      epoch: epoch,
      reward: reward,
      covered: covered,
      nullBase: Uint8List.fromList(linkAnn),
      nullP: Uint8List.fromList(linkN),
      nullA1: Uint8List.fromList(linkSr),
      noteR: noteOpen['R']!,
      noteZ: noteOpen['z']!,
    );
    final range = gap['range'] as Uint8List;
    final blob = _concat([
      header,
      _u32(range.length),
      range,
      gap['gapC'] as Uint8List,
      eq['A1']!,
      eq['A2']!,
      eq['zGap']!,
      eq['zR']!,
      eq['zS']!,
    ]);
    return {
      'ok': true,
      'blob': blob,
      'blobHex': _hex(blob),
      'root': root,
      'rootHex': _hex(root),
      'nullifier': _hex(nullifier),
      'nanos': reward,
      'full': covered == period,
      'rootEpoch': epoch,
      'earnEpoch': epoch,
      'note': {
        'commit': noteC,
        'noteCommit': noteCommit,
        'amtCt': amtCt,
        'dest20': payTo,
        'rangeProof': noteRange,
        'r': scalarBytes(noteR),
        'admitPub': noteAdmitPub,
        if (wrapped['rEph'] != null) 'rEph': wrapped['rEph'],
        if (wrapped['rCt'] != null) 'rCt': wrapped['rCt'],
      },
    };
  } finally {
    fs1.treeFree(handle);
  }
}

/// A prover asked to bind a proof with no book named. Every prover takes the
/// book from its caller (the ledger's [ShearLedger.bookMagic]); none falls
/// back to a compiled one (r46f WH46f-1).
const String kErrProverNoBook = 'spend_book: no book name';

/// Isolate entry. The UI button sends this through `compute`.
Map<String, dynamic> proveVaultLockRewardWire(Map<String, dynamic> input) {
  final raw = input['locks'];
  if (raw is! List) throw StateError('unsigned');
  final book = input['magic'];
  if (book is! String || book.isEmpty) throw StateError(kErrProverNoBook);
  final locks = <Map<String, dynamic>>[
    for (final row in raw) Map<String, dynamic>.from(row as Map),
  ];
  final dest20 = input['dest20'] == null ? null : _asBytes(input['dest20']);
  final payoutSeed = input['payoutSeed'] == null ? null : _asBytes(input['payoutSeed']);
  return proveVaultLockReward(
    locks: locks,
    which: (input['which'] as num?)?.toInt() ?? 0,
    rootEpoch: (input['rootEpoch'] as num).toInt(),
    earnEpoch: (input['earnEpoch'] as num).toInt(),
    bps: (input['bps'] as num).toInt(),
    remainMs: (input['remainMs'] as num).toInt(),
    span: (input['span'] as num).toInt(),
    dest20: dest20,
    payoutSeed: payoutSeed,
    magic: book,
    admitBase: input['admitBase'] == null ? null : _asBytes(input['admitBase']),
    leaves: input['leaves'] is List
        ? [for (final row in input['leaves'] as List) _asBytes(row)]
        : null,
  );
}

const String kVoteNullDst = 'shear-vote-null-v1';
const String kVoteStmtDst = 'shear-vote-stmt-v1';

/// A posting party in the vote statement (crypto/leaf_vote.js
/// votePartyBytes): absent is one zero byte, a party is 1 || u16le(len) ||
/// utf8, at most 256 bytes.
Uint8List votePartyBytes(String? value) {
  if (value == null || value.isEmpty) return Uint8List.fromList([0]);
  final text = utf8Bytes(value);
  if (text.isEmpty || text.length > 256) throw StateError('vote_party');
  return Uint8List.fromList([1, text.length & 0xff, (text.length >> 8) & 0xff, ...text]);
}

/// The root epoch in the vote statement (crypto/leaf_vote.js
/// voteRootEpochBytes): absent is one zero byte, else 1 || u64le.
Uint8List voteRootEpochBytes(int? value) {
  if (value == null) return Uint8List.fromList([0]);
  if (value < 0) throw StateError('vote_root_epoch');
  return Uint8List.fromList([1, ..._u64(value)]);
}

/// The leaf-vote statement the FS-1 proof signs, byte for byte the node's
/// (crypto/vault_reward_fs1.js voteStatement): the posting party and the
/// root epoch are bound too, absent as one zero byte each (415791ab0). The
/// wallet posts neither, so both are absent.
Uint8List leafVoteStatement({
  required Uint8List root,
  required int epoch,
  required Uint8List proposalId,
  required int choice,
  required int seq,
  required String magic,
  required Uint8List dest,
  String? from,
  String? payer,
  int? rootEpoch,
}) {
  final choiceByte = choice < 0 ? 0xff : choice;
  return _sha256(_concat([
    utf8Bytes(kVoteStmtDst),
    root,
    _u64(epoch),
    proposalId,
    Uint8List.fromList([choiceByte]),
    _u32(seq),
    utf8Bytes(magic),
    dest,
    votePartyBytes(from),
    votePartyBytes(payer),
    voteRootEpochBytes(rootEpoch),
  ]));
}
const String kVoteFs1Mask = 'shear-vote-fs1-v1';
const String kVoteProposalDst = 'shear-vote-proposal-v1';
const String kVoteTagDst = 'shear-vote-v1';
const int kVoteVer = 0x56;

Uint8List _maskVoteFs1(Uint8List fs1, Uint8List linkN) {
  final out = Uint8List.fromList(fs1);
  var block = Uint8List(0);
  var used = 0;
  var n = 0;
  for (var i = 0; i < out.length; i++) {
    if (used >= block.length) {
      block = _sha256(_concat([utf8Bytes(kVoteFs1Mask), linkN, _u32(n)]));
      n += 1;
      used = 0;
    }
    out[i] ^= block[used];
    used += 1;
  }
  return out;
}

bool _contains(Uint8List hay, Uint8List needle) {
  if (needle.isEmpty || hay.length < needle.length) return false;
  for (var i = 0; i + needle.length <= hay.length; i++) {
    var same = true;
    for (var j = 0; j < needle.length; j++) {
      if (hay[i + j] != needle[j]) {
        same = false;
        break;
      }
    }
    if (same) return true;
  }
  return false;
}

/// Vote-only proof. Same layout as `proveLeafVote` in crypto/vault_reward_fs1.js:
/// 0x56 || u64 epoch || N || linkAnn || linkSr || u32 fs1Len || masked fs1 || record || dest20.
/// A missing native library returns null. The raw leaf commit is not in the blob.
Map<String, Object?>? proveLeafVote({
  required List<Map<String, dynamic>> locks,
  int which = 0,
  required int epoch,
  required int choice,
  required int seq,
  required Uint8List proposalId,
  Uint8List? dest20,
  // The book the vote is posted to: the ledger's. No default (r46f WH46f-1).
  required String magic,
}) {
  if (magic.isEmpty) return null;
  final fs1 = Fs1Native.tryLoad();
  if (fs1 == null) return null;
  if (epoch < 0 || proposalId.length != 32) return null;
  if (choice != -1 && choice != 0 && choice != 1) return null;
  if (seq < 1 || seq > 8) return null;
  if (locks.isEmpty || which < 0 || which >= locks.length) return null;
  final notes = <Uint8List>[];
  final owners = <Uint8List>[];
  for (final lock in locks) {
    if (!isWellFormedLockRow(lock)) return null;
    final amount = (lock['amount'] as num?)?.toInt() ?? 0;
    if (amount != kPiSheNanos) return null;
    final owner = lockRowBytes(lock['scalar'], 32);
    final blind = lockRowBytes(lock['blind'], 32);
    if (owner == null || blind == null) return null;
    var unlock = kVaultUnlockOpen;
    if (lock['unlockEpoch'] != null) unlock = (lock['unlockEpoch'] as num).toInt();
    else if (lock['unlock'] != null) unlock = (lock['unlock'] as num).toInt();
    if (unlock < 0) return null;
    try {
      notes.add(_lockNote(amount, owner, blind, unlock));
    } catch (_) {
      return null;
    }
    owners.add(owner);
  }
  final handle = fs1.treeNew();
  if (handle == 0) return null;
  try {
    if (!fs1.treeAppend(handle, _concat(notes))) return null;
    final root = fs1.treeRoot(handle);
    if (root == null || root.length != 32) return null;
    final dest = dest20 != null && dest20.length == 20 ? Uint8List.fromList(dest20) : randomBytes(20);
    final digest = leafVoteStatement(
      root: root,
      epoch: epoch,
      proposalId: proposalId,
      choice: choice,
      seq: seq,
      magic: magic,
      dest: dest,
    );
    final epochBase = pointBytes(hashToRistretto(_concat([_u64(epoch), proposalId]), utf8Bytes(kVoteNullDst)));
    final proved = fs1.proveUnlinked(handle, [which], [owners[which]], digest, epoch, epochBase);
    if (proved == null || proved.records.isEmpty || proved.link.length < 96) return null;
    final record = proved.records.first;
    if (record.length != kFs1RecordBytes || record[0] != kFs1Wire) return null;
    final linkAnn = Uint8List.sublistView(proved.link, 0, 32);
    final linkSr = Uint8List.sublistView(proved.link, 32, 64);
    final linkN = Uint8List.sublistView(proved.link, 64, 96);
    final expectN = pointBytes(mulEl(pointFrom(epochBase), scalarFromBytes(owners[which])));
    if (!_bytesEq(expectN, linkN)) return null;
    final stable = pointBytes(mulEl(hp(admitPub(scalarFromBytes(owners[which]))), scalarFromBytes(owners[which])));
    if (_bytesEq(stable, Uint8List.sublistView(record, 1, 33))) return null;
    final masked = _maskVoteFs1(proved.fs1, linkN);
    final blob = _concat([
      Uint8List.fromList([kVoteVer]),
      _u64(epoch),
      linkN,
      linkAnn,
      linkSr,
      _u32(masked.length),
      masked,
      record,
      dest,
    ]);
    final leaf = notes[which];
    final commit = Uint8List.sublistView(leaf, 32, 64);
    if (_contains(blob, leaf) || _contains(blob, commit)) return null;
    final admit = AdmitNative.tryLoad();
    if (admit == null) return null;
    final r = randomScalar();
    final range = admit.proveRange(BigInt.one, scalarBytes(r));
    if (range == null || range.isEmpty) return null;
    final note = wrapNoteBlind({
      'kind': 'leaf-vote',
      'noteCommit': noteCommitOfDest20(dest),
      'commit': commitBytes(1, scalarBytes(r)),
      'r': scalarBytes(r),
      'rangeProof': range,
      'dest20': dest,
    }, admitPub(randomScalar()), v: BigInt.one);
    final tag = _sha256(_concat([utf8Bytes(kVoteTagDst), linkN, _u64(epoch), proposalId]));
    return {
      'ok': true,
      'blob': blob,
      'root': root,
      'voteTag': tag,
      'note': note,
      'dest20': dest,
      'epoch': epoch,
      'choice': choice,
      'voteSeq': seq,
    };
  } finally {
    fs1.treeFree(handle);
  }
}

/// sha256('shear-vote-proposal-v1' || epoch || param). `hb` only.
Uint8List? voteProposalId(int epoch, String param) {
  if (epoch < 0 || param != 'hb') return null;
  return _sha256(_concat([utf8Bytes(kVoteProposalDst), _u64(epoch), utf8Bytes(param)]));
}

/// Hidden change for a vote fee. No value opening. The range proof stays.
/// [spendSeed] is the one-time key the note will be spent under. [admitBase]
/// is the wallet base that opens the blind. A call with neither keeps the
/// discarded random base the older emitter used.
Map<String, dynamic>? hiddenChangeNote(
  int nanos,
  Uint8List dest20, {
  Uint8List? spendSeed,
  Element? admitBase,
}) {
  if (nanos <= 0 || dest20.length != 20) return null;
  final admit = AdmitNative.tryLoad();
  if (admit == null) return null;
  final r = randomScalar();
  final range = admit.proveRange(BigInt.from(nanos), scalarBytes(r));
  if (range == null || range.isEmpty) return null;
  final note = <String, dynamic>{
    'kind': 'send',
    'noteCommit': noteCommitOfDest20(dest20),
    'commit': commitBytes(nanos, scalarBytes(r)),
    'r': scalarBytes(r),
    'rangeProof': range,
    'dest20': dest20,
  };
  if (spendSeed != null && spendSeed.length == 32) {
    return attachAdmitPub(note, spendSeed: spendSeed, admitBase: admitBase, v: BigInt.from(nanos));
  }
  return wrapNoteBlind(note, admitPub(randomScalar()), v: BigInt.from(nanos));
}
