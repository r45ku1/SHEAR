import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'shear_admit.dart';
import 'shear_ed25519.dart';
import 'shear_fs1.dart' show kErrFs1Anchor, kErrNoteSetMissing;
import 'shear_identity.dart';
import 'shear_leaf_vote.dart';
import 'shear_ledger.dart';
import 'shear_levy.dart';
import 'shear_native_prove.dart';
import 'shear_note.dart';
import 'shear_pack.dart' show voteChangeSeedOf, withdrawChangeSeedOf, withdrawPayoutSeedOf;
import 'shear_public_confirm.dart';
import 'shear_ristretto.dart';
import 'shear_vault_reward.dart';
import 'shear_vote_plan.dart';
import 'shear_withdraw.dart';

const kReserveProgram = 'shear-reserve-v1';
const kReserveOracleId = 'shear-reserve-oracle-v1';
const kPiSheNanos = 314159265358;

/// W23 (VS P2-1): a vault post that is not a dry run needs a node to take it.
const String kErrReserveNoNode = 'No node took this: nothing was posted or recorded.';
const kReserveEpochDaysTestnet = 4;
const kReserveEpochDaysMainnet = 150;
const kReserveEpochDays = kBookMagic == kMagicMainnet ? kReserveEpochDaysMainnet : kReserveEpochDaysTestnet;
const kReserveJoinCutoffDaysTestnet = 1;
const kReserveJoinCutoffDaysMainnet = 28;
const kReserveJoinCutoffDays = kBookMagic == kMagicMainnet ? kReserveJoinCutoffDaysMainnet : kReserveJoinCutoffDaysTestnet;
const kReserveEpochMs = kReserveEpochDays * 86400000;
/// Vote window day. The arrival stub uses a shorter testnet day. This does not.
const kVaultDayBlocks = 960;
const kReserveJoinCutoffMs = kReserveJoinCutoffDays * 86400000;
/// Plain average of the bundled policy rates (all 14 banks).
/// Canonical integer: `GENESIS_BPS` in crypto/reserve_oracle.js. 2.81%.
const kReserveOracleDefaultBps = 281;
const kStaleObserveMs = 14 * 86400000;
const kVoteIncrease = 'increase bonus';
const kVoteDecrease = 'decrease bonus';
const kVoteHold = 'leave bonus as-is';
const kReserveCutoffUnit = kReserveJoinCutoffDays == 1 ? 'day' : 'days';
const kReserveCutoffVerb = kReserveJoinCutoffDays == 1 ? 'remains' : 'remain';
const kReserveCutoffDisclaimer =
    'Fewer than $kReserveJoinCutoffDays $kReserveCutoffUnit $kReserveCutoffVerb in this epoch. A lock opened before this window keeps its locked return through the end of the epoch. A new lock is not staked this epoch. Its locked return starts next epoch.';
const kReserveAccruedLabel = 'Locked return';
const kVoteConfirmWait = 'Vote is waiting on 9 confirmations of the reserve lock.';

/// Painted in place of an epoch, a remaining time, or a reward figure
/// until the chain epoch index and its clock have both been read.
const kReserveWaitingForSync = 'Waiting for sync.';

/// The words for a missing locked-return figure.
/// An unread epoch still says the chain has not been read.
/// A known epoch with no figure is an unmined lock, not a sync wait.
const String kReserveFigureUnmined = 'Waiting for the lock to be mined.';

String reserveMissingFigure({required bool epochKnown}) {
  if (!epochKnown) return kReserveWaitingForSync;
  return kReserveFigureUnmined;
}

/// The Reserve figure line the GUI and the rewards text share.
String reserveFigureLine(
  String label, {
  required bool epochKnown,
  String? figureShe,
  String? knownDetail,
}) {
  if (!epochKnown || figureShe == null) {
    return '$label  ${reserveMissingFigure(epochKnown: epochKnown)}';
  }
  if (knownDetail != null) return '$label  $figureShe SHE  ·  $knownDetail';
  return '$label  $figureShe SHE';
}

/// Vote attempt while this portal's own deposits are still under π.
const kVoteBelowPi = 'ineligible, please deposit at least Pi and wait for it to confirm';

/// 1-based epoch day of a known start. The first 24h is day 1.
/// An unknown start is not a day: null, never day 0 or day 1.
int? reserveDayOfEpoch({
  required int epochStartMs,
  required int nowMs,
  int days = kReserveEpochDays,
}) {
  final span = days < 1 ? 1 : days;
  if (epochStartMs <= 0) return null;
  final elapsed = nowMs - epochStartMs;
  if (elapsed <= 0) return 1;
  final raw = (elapsed / 86400000).floor() + 1;
  if (raw < 1) return 1;
  if (raw > span) return span;
  return raw;
}

/// Time left in the epoch from the sealed height. A height on an epoch
/// boundary has the whole epoch left. [cutoff] follows the yield rule:
/// a new lock at the first cutoff block is not staked in this epoch.
class ReserveHeightClock {
  final int daysLeft;
  final int dayOfEpoch;
  final bool cutoff;
  const ReserveHeightClock({
    required this.daysLeft,
    required this.dayOfEpoch,
    required this.cutoff,
  });
}

ReserveHeightClock reserveHeightClock(int sealedHeight) {
  final width = kReserveEpochDays * kVaultDayBlocks;
  final cut = kReserveJoinCutoffDays * kVaultDayBlocks;
  if (sealedHeight < 0 || width <= 0) {
    return const ReserveHeightClock(daysLeft: 0, dayOfEpoch: 1, cutoff: false);
  }
  final into = sealedHeight % width;
  final blocksLeft = width - into;
  return ReserveHeightClock(
    daysLeft: blocksLeft ~/ kVaultDayBlocks,
    dayOfEpoch: (into ~/ kVaultDayBlocks) + 1,
    cutoff: cut > 0 && into >= width - cut,
  );
}

/// V9 (FUX r6 P3-4): the wait names the action the user asked for (a
/// withdraw or a claim), never another one.
String reserveEpochStillOpenCopy([int days = kReserveEpochDays, String action = 'Withdraw']) {
  final unit = days == 1 ? 'day' : 'days';
  return 'The epoch is still open. $action after $days $unit.';
}

/// V9 (FUX r6 P3-2): a matured withdraw with no free Continuum note to pay
/// its fee (none in the Spendable pool, one a running spender holds, or too
/// small for the fee). The epoch is not the reason.
const kReserveWithdrawFeeShort = 'Not enough Continuum spendable for the withdraw tx fee.';

/// W1: a withdraw with no lock leaf of this wallet to withdraw.
const kReserveWithdrawNoLock = 'No Reserve lock to withdraw.';

/// W1: a matured withdraw the wallet could not build or sign (no proof, no
/// signed body). Nothing was posted.
const kReserveWithdrawUnbuilt = 'The withdraw could not be built. Nothing was posted.';

/// U6: a claim with no reward ready: no vault period of a mined lock is due
/// on the synced chain (or the body scan has not reached its start).
const kReserveClaimNotReady = 'No locked return is ready to claim yet.';

/// U6: a claim waits for its slot block inside the period (a chain height,
/// not a clock), never for the epoch. r9 T5 (FUX P3-E): nothing queues the
/// claim, so the text tells the user when to claim, never "Scheduled".
String reserveClaimSlotCopy(int slotHeight) => 'Claim after block $slotHeight.';

/// Why a withdraw or a claim did not post. A future slot names local
/// time; [action] names the post the user asked for. r9 T5 (FUX P3-E):
/// nothing posts it at that time (only the Reserve button and the CLI
/// post), so the text tells the user when to post, never "Scheduled".
String reservePostWaitCopy({String remark = '', int? waitMs, String action = 'Withdraw'}) {
  if (waitMs != null && waitMs > 0) {
    return '$action after ${reserveLocalDateTime(waitMs)}.';
  }
  if (remark.isNotEmpty) return remark;
  return reserveEpochStillOpenCopy(kReserveEpochDays, action);
}

/// A lock leaf whose latest epoch is already over. A rolled leaf is still
/// open while currentEpoch is that leaf's newest epoch. An older epoch on
/// the same leaf does not finish it.
bool reserveLeafEpochEnded(List<Map<String, dynamic>> notes, int currentEpoch) {
  if (currentEpoch <= 0) return false;
  final leaves = reserveLockLeaves(notes);
  if (leaves == null) return false;
  for (final leaf in leaves) {
    final epochs = leaf['epochs'];
    if (epochs is! List) continue;
    int? latest;
    for (final raw in epochs) {
      final epoch = raw is int ? raw : (raw is num ? raw.toInt() : null);
      if (epoch == null) continue;
      if (latest == null || epoch > latest) latest = epoch;
    }
    if (latest != null && currentEpoch > latest) return true;
  }
  return false;
}

/// PE-81: may a withdraw be posted. The Withdraw control and its handler
/// both ask this. The node takes a withdraw once a lock's epoch is behind
/// the chain epoch, even while a newer epoch is open (reserve_vault.js
/// withdraw, arrivalEpochOpen). Once the epoch clock is over, the chain
/// epoch is past every lock made in it, but not past a cutoff lock: that
/// lock's epoch is the next one (lockTermOf), so its leaf names a later epoch
/// and it is not offered until that epoch ends.
bool reserveWithdrawOpen(
  ShearReserve reserve,
  List<Map<String, dynamic>> notes, {
  required int nowMs,
  int lockedNanos = 0,
}) {
  if (reserveLeafEpochEnded(notes, reserve.currentEpoch)) return true;
  if (!reserve.epochIsOver(nowMs)) return false;
  final leaves = reserveLockLeaves(notes);
  if (leaves == null) return lockedNanos > 0;
  for (final leaf in leaves) {
    final latest = _leafLatestEpoch(leaf);
    if (latest == null || latest <= reserve.currentEpoch) return true;
  }
  return false;
}

/// The newest epoch a lock leaf row names, or null when it names none.
int? _leafLatestEpoch(Map<String, Object?> leaf) {
  final epochs = leaf['epochs'];
  if (epochs is! List) return null;
  int? latest;
  for (final raw in epochs) {
    final epoch = raw is int ? raw : (raw is num ? raw.toInt() : null);
    if (epoch == null) continue;
    if (latest == null || epoch > latest) latest = epoch;
  }
  return latest;
}

/// Whole-pi locks the epoch-end screen signs. The multiples box is not the
/// count. A short remainder is not a lock. Roll-over stays unavailable.
int epochEndLockSets({required int portalNanos, required int typedSets}) {
  if (typedSets < 0 || portalNanos < kPiSheNanos) return 0;
  return portalNanos ~/ kPiSheNanos;
}

/// Period length the screen may say. Testnet is about 6 hours, not 25 days.
String reservePeriodCopy() => kBookMagic == kMagicMainnet
    ? 'The locked return is claimed each period, about 25 days, with a stake claim.'
    : 'The locked return is claimed each period, about 6 hours, with a stake claim.';

/// Vote window the screen may say. Testnet does not use days 0-301.
String reserveVoteWindowCopy() => kBookMagic == kMagicMainnet
    ? 'Votes equal your locked π. Cast them on days 0-301. One ballot: the hash bonus.'
    : 'Votes equal your locked π. On this testnet an epoch is 4 days. One ballot: the hash bonus.';

/// Projected-reward label. Testnet epoch is 4 days.
String reserveEpochLengthCopy() => kBookMagic == kMagicMainnet ? 'full 150-day epoch' : 'full 4-day epoch';

// W3 texts (combined-1120 round 11, owner card): a withdraw pays the
// principal only (r9 T1); the stake claim posts on its own.
String reserveWithdrawDialogCopy([int days = kReserveEpochDays]) =>
    'Return the locked principal for this $days-day epoch to Continuum.\nThis settles the finished epoch. Stake claims post on their own.\nPosts a withdraw transaction. Not full custody.';

const kReserveWithdrawAction =
    'Withdraw: move your funds back to your balance. A network levy applies.';

/// W3 texts (FUX r9 P2-F): the Reserve control while a stake claim is due.
const kReserveClaimAction =
    'Stake claim: post the claim for the period that is due, to your balance. A network levy applies.';

const kReserveClaimButton = 'Post stake claim';

const kReserveClaimDialogTitle = 'Sign stake claim';

const kReserveClaimDialogCopy =
    'Post the stake claim for the period that is due, to your balance.\nYour locked stake stays locked.\nPosts a claim transaction. Not full custody.';

/// The card line: the period the chain plan names, never an amount (the
/// chain sets it when it pays the claim).
/// Y8 (owner card 24 Nov): while the chain is unread ([known] false) the
/// line says so, never "none due".
String reserveClaimDueLine(int? period, {bool known = true}) => !known
    ? 'Stake claim  $kReserveWaitingForSync'
    : period == null
        ? 'Stake claim  none due'
        : 'Stake claim  period $period due';


const kReserveUnlockedIdle = 'Unlocked, not staked';

class VortexSums {
  const VortexSums({
    required this.yourNanos,
    required this.overallNanos,
    required this.flowNanos,
  });

  /// Portal principal. Role label: portal.
  final int yourNanos;
  /// Program locked total. Role label: program.
  final int overallNanos;
  /// Continuum figure the caller already reconstructed. Role label: continuum.
  /// Null while the book names none (C-519): the line shows no figure.
  final int? flowNanos;
}

/// One reconstruct for the Vortex Your, Overall, and Flow lines.
VortexSums reconstructVortexSums(ShearReserve reserve, String dest, {int? flowNanos = 0}) {
  final your = dest.isEmpty ? 0 : reserve.portal(dest).nanos;
  final overall = reserve.totalLockedNanos < 0 ? 0 : reserve.totalLockedNanos;
  final flow = flowNanos == null ? null : (flowNanos < 0 ? 0 : flowNanos);
  return VortexSums(
    yourNanos: your < 0 ? 0 : your,
    overallNanos: overall,
    flowNanos: flow,
  );
}

/// Inputs for [proveVaultLockReward]. Null when this portal has no seed lock.
/// [magic] is the book the claim is posted to (the ledger's). The reward note
/// is wrapped to this seed's admit base, so the wallet can open and spend it.
Map<String, dynamic>? vaultRewardProveInput({
  required ShearReserve reserve,
  required String dest,
  required String payout,
  required Uint8List seed,
  // No default: the caller names the ledger's book (r46f WH46f-1).
  required String magic,
}) {
  if (magic.isEmpty) return null;
  if (!reserve.epochKnown) return null;
  final p = reserve.portal(dest);
  if (p.lockAmount <= 0 || p.lockRemainMs <= 0 || seed.length != 32) return null;
  // `payout` is the wallet's stable address. It is not posted.
  return {
    'locks': [
      {
        'amount': p.lockAmount,
        'seed': seed,
        'index': p.lockIndex,
        'lockMs': p.lockRemainMs,
      },
    ],
    'which': 0,
    'rootEpoch': p.lockEpoch,
    'earnEpoch': p.lockEpoch,
    'bps': reserve.epochBps,
    // Full span, shared by every lock. A unique remain would time-link the claim.
    'remainMs': kReserveEpochMs,
    'span': kReserveEpochMs,
    // The payout is claimPayoutDest20(seed, nullifier): one-time, and a
    // wallet restored from this seed finds it.
    'payoutSeed': seed,
    'magic': magic,
    // The lock payout role's own base (R98), shared with no receive code.
    'admitBase': admitBaseBytesAt(seed, kAdmitIndexLockPayout),
  };
}

String _byteHex(Object? v) {
  if (v is! List<int> || v.isEmpty) return '';
  const d = '0123456789abcdef';
  final s = StringBuffer();
  for (final x in v) {
    s
      ..write(d[(x >> 4) & 15])
      ..write(d[x & 15]);
  }
  return s.toString();
}

/// The reward-claim body (R1: the only vault-proof body this wallet posts; it
/// builds no roll).
Map<String, dynamic> _vaultPostBody({
  required Map<String, dynamic> proof,
  required int nanos,
  int depth = 0,
}) {
  final note = proof['note'];
  final vout = <Map<String, dynamic>>[];
  if (note is Map) {
    final row = <String, dynamic>{
      'kind': 'reward-claim',
      'commit': note['commit'],
      'noteCommit': note['noteCommit'],
      'amtCt': note['amtCt'],
      'dest20': note['dest20'],
      'rangeProof': note['rangeProof'],
      if (note['rEph'] != null) 'rEph': note['rEph'],
      if (note['rCt'] != null) 'rCt': note['rCt'],
      if (note['admitPub'] != null) 'admitPub': note['admitPub'],
    };
    final stamped = attachAdmitPub(Map<String, dynamic>.from(row));
    final r = note['r'];
    if (nanos > 0 && r is Uint8List && r.length == 32 && stamped['commit'] is Uint8List) {
      final opened = proveValueUnits(BigInt.from(nanos), scalarFromBytes(r));
      stamped['valueProof'] = {'R': opened['R'], 'z': opened['z'], 'v': nanos};
    }
    vout.add(Map<String, dynamic>.from(_hexPost(stamped)));
  }
  final nullifier = proof['nullifier']?.toString() ?? '';
  // r46f PSA: a claim's id is in no digest (rewardClaimDigestSuffix) and the
  // node sets the label whatever a post carries, so the wallet posts none.
  // The fee is quoted over the row the node seals, label included: a filler
  // of the label's width stands in while the fee is worked out.
  final body = <String, dynamic>{
    'id': kTxLabelFiller,
    'kind': 'reward-claim',
    'programId': kReserveProgram,
    'nanos': nanos,
    'nullifier': nullifier,
    'vaultProof': proof['blobHex'] ?? _byteHex(proof['blob']),
    'rootEpoch': proof['rootEpoch'],
    'earnEpoch': proof['earnEpoch'],
    'vout': vout,
  };
  body['fee'] = rewardClaimFee(body: body, depth: depth);
  body.remove('id');
  return body;
}

/// The start of book epoch 0 (the genesis clock), or null while the epoch is
/// unread. A read clock sits on the genesis grid, so its start less its
/// index in whole epochs is genesis. The chain pair (chainEpoch,
/// chainEpochStartMs) is taken first: a local join never moves it. An
/// unread index is not epoch 0 and an unread clock is not 0 (owner ruling
/// 16 Nov; r46b VS46b-2): no start, so no slot.
int? _bookFirstStartMs(ShearReserve reserve) {
  final span = reserve.epochMs;
  final ce = reserve.chainEpoch;
  final cs = reserve.chainEpochStartMs;
  if (ce != null && ce >= 0 && cs != null && cs > 0) return cs - ce * span;
  if (!reserve.epochKnown) return null;
  return reserve.epochStartMs - reserve.currentEpoch * span;
}

/// The end of book epoch [epoch], counted from the book's first epoch, or
/// null while the epoch is unread. The epoch is the lock's own (a book row
/// names it), so its close is one fixed time. Counted from the current start
/// (VS46-2, R136; C-730), the close of one lock moved one epoch later every
/// epoch and its slot was never reached.
int? _epochCloseMs(ShearReserve reserve, int epoch) {
  final firstStart = _bookFirstStartMs(reserve);
  if (firstStart == null) return null;
  return firstStart + (epoch + 1) * reserve.epochMs;
}

/// Target block interval used only to place a withdraw slot.
const int kVaultBatchBlockMs = 90000;

/// One withdraw of one portal. The slot is a hash of the portal id inside
/// the two-epoch window after the lock's epoch closes. Two portals do not
/// share a clock. A withdraw publishes the lock height and the hold: the
/// arrival stub is paid from those public numbers.
/// r46b VS46b-2: with the epoch unread there is no slot; this throws, and
/// [postMaturedWithdraws] waits for sync before it asks.
/// (r46b VS46b-4: the claim slot clock had no caller since claims follow the
/// chain's periods by height; it is gone.)
int vaultWithdrawSlotMs(ShearReserve reserve, int epoch, String portalId) {
  final close = _epochCloseMs(reserve, epoch);
  if (close == null) throw StateError(kReserveWaitingForSync);
  final windowBlocks = (2 * reserve.epochMs) ~/ kVaultBatchBlockMs;
  final span = windowBlocks > 0 ? windowBlocks : 1;
  final digest = sha256.convert(<int>[
    ...utf8.encode('shear-withdraw-slot-v1'),
    ...utf8.encode(portalId.toLowerCase()),
  ]).bytes;
  final pick = (digest[0] | (digest[1] << 8) | (digest[2] << 16) | (digest[3] << 24)) % span;
  return close + pick * kVaultBatchBlockMs;
}

/// As wide as a node label (`tx-` and 13 hex digits, node/src/tx_label.js):
/// measured for a fee, never posted.
const String kTxLabelFiller = 'tx-0000000000000';

/// `wd-` plus 16 random bytes. No clock, no portal, no counter.
String freshWithdrawId() {
  final b = randomBytes(16);
  final hex = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return 'wd-$hex';
}

/// Blocks in one claim period: the epoch's blocks over its sixteen periods
/// (vault_accrual.js vaultPeriodBlocks). 240 on the testnet books.
const int kVaultPeriodBlocks = kReserveEpochDays * kVaultDayBlocks ~/ 16;

/// The lock leaf this wallet can claim for: its note bytes, openings, the
/// height its lock was mined at, and the periods already claimed.
class VaultClaimLock {
  const VaultClaimLock({
    required this.note,
    required this.scalar,
    required this.blind,
    required this.unlock,
    required this.lockIndex,
    required this.height,
    required this.commit,
    required this.claimed,
    this.unmined = const <int, Map<String, dynamic>>{},
  });
  final Uint8List note;
  final Uint8List scalar;
  final Uint8List blind;
  final int unlock;
  final int lockIndex;
  final int height;
  final Uint8List commit;
  /// Periods whose claim is mined (the reward note has a height), plus the
  /// periods an older wallet recorded as claimed at the relay's ack.
  final Set<int> claimed;
  /// Claims posted for this lock whose reward is not mined yet: period to the
  /// reward note, which carries the posted body (claimBody) for a re-post.
  final Map<int, Map<String, dynamic>> unmined;
}

/// A claim for period P is admitted while the chain is within
/// VAULT_CLAIM_WINDOW_EPOCHS (2) epochs of P (crypto/reserve_vault.js, 16
/// periods an epoch); past that the reward is gone and nothing re-posts.
/// The chain admits the claim for period P while the current epoch is at most
/// epoch(P) + VAULT_CLAIM_WINDOW_EPOCHS (crypto/reserve_vault.js
/// vaultClaimRejected); the wallet reads the epoch from the sealed height.
const int kVaultPeriodsPerEpoch = 16;
const int kVaultClaimWindowEpochs = 2;
/// The epoch is the sealed height, in 960-block days from genesis.
/// [tipMs] and [genesisMs] are the header clock callers still hold. They
/// do not choose the epoch.
/// [book] is the chain's book (C-881: a regtest period is 4 blocks).
bool vaultClaimWindowOpen(int sealedHeight, int period, {int tipMs = 0, int genesisMs = 0, String book = kBookMagic}) {
  final nowEpoch = (sealedHeight ~/ vaultPeriodBlocksFor(book)) ~/ kVaultPeriodsPerEpoch;
  return nowEpoch <= period ~/ kVaultPeriodsPerEpoch + kVaultClaimWindowEpochs;
}

/// One claim this wallet can make now or soon: the period, the sealed height
/// it posts at, and the lock it claims for.
class VaultClaimPlan {
  const VaultClaimPlan({required this.period, required this.slot, required this.lock, this.repost});
  final int period;
  final int slot;
  /// The identical body of a claim already posted for this period and not
  /// mined yet: post it again, prove nothing new.
  final Map<String, dynamic>? repost;
  final VaultClaimLock lock;
}

/// This wallet's mined lock leaves, from its own notes (the lock it posted
/// and the chain's height for it, stamped by the credit follow).
/// A pure read of the book (the Reserve view asks it on every build): a
/// caller that acts on it settles page heights first
/// ([ShearLedger.settlePageHeights]), as [postReserveVaultClaim] and the GUI
/// vault sync do.
List<VaultClaimLock> vaultClaimLocks(ShearLedger ledger) {
  final out = <VaultClaimLock>[];
  // Claims this wallet holds the reward of, by nullifier and period. The
  // posting wallet also notes claimedPeriods on the lock; a restored wallet
  // has only these, from the rescan.
  // Mined claims (the reward note has a height) mark their period claimed;
  // unmined ones are kept for a re-post (Raskul, 4 Nov 2026: claimed only
  // once mined).
  final held = <int, Set<String>>{};
  final pending = <int, Map<String, Map<String, dynamic>>>{};
  // With body proof on, a claim is mined only once its body is proven: a
  // read host's height alone would stop the re-post and lose the period
  // (PROT P2-R8-1, VS-R8-1).
  final needProof = ledger.bodyProofRequired;
  for (final n in ledger.notes) {
    if ((n['kind'] ?? '').toString() != 'reward-claim') continue;
    final nul = (n['claimNullifier'] ?? '').toString().toLowerCase();
    final period = n['claimPeriod'];
    if (period is! int || !RegExp(r'^[0-9a-f]{64}$').hasMatch(nul)) continue;
    final h = n['height'];
    if (h is num && h >= 1 && (!needProof || n['bodyProven'] == true)) {
      held.putIfAbsent(period, () => <String>{}).add(nul);
    } else {
      pending.putIfAbsent(period, () => <String, Map<String, dynamic>>{})[nul] = n;
    }
  }
  for (final n in ledger.notes) {
    // A withdrawn (spent) lock stays: the withdraw retires the leaf from the
    // live root and burns the claim nullifiers from the withdraw period on
    // (crypto/reserve_vault.js leafEpochsToBurn), but every period before the
    // unlock was frozen with the leaf in it and its claim is still admitted
    // inside the window (Y5). The planner bounds it by unlock and window.
    if ((n['kind'] ?? '').toString() != 'lock') continue;
    if (!isWellFormedLockRow(n)) continue;
    final note = lockRowBytes(n['note'], 64)!;
    final scalar = lockRowBytes(n['scalar'], 32)!;
    final blind = lockRowBytes(n['blind'], 32)!;
    final commit = lockRowBytes(n['commit'], 32);
    final height = n['height'];
    if (commit == null) continue;
    if (height is! int || height < 1) continue;
    final claimedRaw = n['claimedPeriods'];
    out.add(VaultClaimLock(
      note: note,
      scalar: scalar,
      blind: blind,
      unlock: n['unlock'] as int,
      lockIndex: n['lockIndex'] is int ? n['lockIndex'] as int : 0,
      height: height,
      commit: commit,
      claimed: {
        if (claimedRaw is List) for (final p in claimedRaw) if (p is int) p,
        for (final e in held.entries)
          if (e.value.contains(_byteHex(vaultClaimNullifier(scalar, e.key)))) e.key,
      },
      unmined: {
        for (final e in pending.entries)
          if (e.value[_byteHex(vaultClaimNullifier(scalar, e.key))] case final note?) e.key: note,
      },
    ));
  }
  return out;
}

/// The sealed height a wallet posts its claim for [period] at: the period
/// start plus a per-wallet offset inside the first day (24 blocks; 2 on the
/// regtest book, C-881), derived from the spend seed so a restart posts at
/// the same slot. Claims from many wallets spread over that day instead of
/// landing on the boundary block.
int vaultClaimSlotHeight(Uint8List seed, String dest, int period, {String book = kBookMagic}) {
  final digest = sha256.convert(<int>[
    ...utf8.encode('shear-claim-slot-v1'),
    ...seed,
    ...utf8.encode(dest),
    ...portalIndexBytes(period),
  ]).bytes;
  final pick = (digest[0] | (digest[1] << 8) | (digest[2] << 16) | (digest[3] << 24)) % vaultClaimSlotDayBlocksFor(book);
  return period * vaultPeriodBlocksFor(book) + pick;
}

/// The next claim this wallet can make, from the chain it has synced: the
/// first period whose frozen root holds its leaf (the period after the lock's
/// block) and every period after it up to the sealed height, skipping the
/// periods already claimed. Null when nothing is claimable yet.
/// [tipMs] and [genesisMs] override the ledger's header clock (tests, and a
/// caller that already holds the tip time); 0 means "read the ledger".
VaultClaimPlan? vaultClaimPlan(ShearLedger ledger, {required Uint8List seed, required String dest, int tipMs = 0, int genesisMs = 0}) =>
    vaultClaimRead(ledger, seed: seed, dest: dest, tipMs: tipMs, genesisMs: genesisMs).plan;

/// [vaultClaimPlan] with whether the answer is known (Y8): [known] is false
/// while the body scan is behind the start of a period the plan would claim
/// (its frozen set is not read), so "no plan" there is unknown (not read),
/// never "none due".
({VaultClaimPlan? plan, bool known}) vaultClaimRead(ShearLedger ledger, {required Uint8List seed, required String dest, int tipMs = 0, int genesisMs = 0}) {
  final sealed = ledger.sealedHeight;
  final clockTip = tipMs > 0 ? tipMs : ledger.tipTimeMs;
  final clockGenesis = genesisMs > 0 ? genesisMs : ledger.chainGenesisMs;
  // The term of a lock needs the book: none named, no plan.
  if (ledger.bookMagic.isEmpty) return (plan: null, known: false);
  final book = ledger.bookMagic;
  final periodBlocks = vaultPeriodBlocksFor(book);
  for (final lock in vaultClaimLocks(ledger)) {
    // The root of period P is frozen after block P*240's locks are applied
    // (reserve_vault.js snapshotPeriodRoot), so a lock in block P*240 is in it.
    // A cutoff lock joins the set only at the first block of its earn epoch
    // (lockTermOf activateHeight): no period before that holds it.
    final joined = lockTermOf(lock.height, book).activateHeight;
    final first = (joined + periodBlocks - 1) ~/ periodBlocks;
    for (var period = first; period * periodBlocks <= sealed; period += 1) {
      if (lock.claimed.contains(period)) continue;
      if (period >= lock.unlock) break;
      // Past its window the chain refuses any claim for the period, posted
      // before or not (vaultClaimRejected): it is lost and the planner moves
      // on to the first period the chain still admits.
      if (!vaultClaimWindowOpen(sealed, period, tipMs: clockTip, genesisMs: clockGenesis, book: book)) continue;
      // A restore that never scanned below its coverage start has a partial
      // frozen set. The claim stays unread until coverage includes the prefix.
      if (ledger.provenFrom > 1) return (plan: null, known: false);
      final slot = vaultClaimSlotHeight(seed, dest, period, book: book);
      final posted = lock.unmined[period];
      if (posted != null) {
        // Posted, not mined (dropped, evicted or reorged): the identical body
        // goes again.
        final body = posted['claimBody'];
        if (body is Map) {
          return (plan: VaultClaimPlan(period: period, slot: slot, lock: lock, repost: Map<String, dynamic>.from(body)), known: true);
        }
        continue;
      }
      // The frozen set is read from the body scan: a proof built before the
      // scan reaches the period start names a partial set and is refused.
      if (ledger.bodyScanTo > 0 && ledger.bodyScanTo < period * periodBlocks) return (plan: null, known: false);
      return (plan: VaultClaimPlan(period: period, slot: slot, lock: lock), known: true);
    }
  }
  return (plan: null, known: true);
}

/// Inputs for [proveVaultLockReward] against the chain's frozen set for the
/// plan's period: every lock leaf scanned below the period start, this
/// wallet's leaf found among them, the reward note wrapped to this seed.
Map<String, dynamic> vaultClaimProveInput(
  ShearLedger ledger,
  VaultClaimPlan plan, {
  required Uint8List seed,
  required int bps,
  required String magic,
}) {
  // Every leaf up to and including the period-start block: the chain's frozen set.
  final leaves = ledger.vaultLeavesBefore(plan.period * vaultPeriodBlocksFor(ledger.bookMagic) + 1);
  var which = -1;
  for (var i = 0; i < leaves.length; i++) {
    if (_same64(leaves[i], plan.lock.note)) {
      which = i;
      break;
    }
  }
  if (which < 0) throw StateError('leaf_not_in_period');
  return {
    'locks': [
      {
        'amount': kPiSheNanos,
        'scalar': plan.lock.scalar,
        'blind': plan.lock.blind,
        'unlockEpoch': plan.lock.unlock,
        'index': plan.lock.lockIndex,
      },
    ],
    'which': which,
    'leaves': leaves,
    'rootEpoch': plan.period,
    'earnEpoch': plan.period,
    'bps': bps,
    // The epoch length twice asks for one period's reward (the prover's rule).
    'remainMs': kReserveEpochMs,
    'span': kReserveEpochMs,
    // The payout is claimPayoutDest20(seed, nullifier): one-time, and a
    // wallet restored from this seed finds it.
    'payoutSeed': seed,
    'magic': magic,
    // The lock payout role's own base (R98), shared with no receive code.
    'admitBase': admitBaseBytesAt(seed, kAdmitIndexLockPayout),
  };
}

bool _same64(Uint8List a, Uint8List b) {
  if (a.length != 64 || b.length != 64) return false;
  for (var i = 0; i < 64; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// The period reward. Builds the vault-lock proof against the chain's frozen
/// set for the next unclaimed period and posts the claim at the wallet's slot
/// height (vaultClaimSlotHeight); before the slot it records the wait and
/// posts nothing. On an accepted post the reward note is remembered as this
/// wallet's (it is wrapped to this seed), so it joins Spendable once mined
/// and confirmed, and the period is marked claimed on the lock.
/// A missing native prover fails closed and does not post a withdraw.
/// The Reserve screen's Claim button, before an epoch is over: the planner's
/// claim (the next unclaimed period of a mined lock, proven against that
/// period's frozen set, as the chain verifies it). [prove] runs the prover
/// (the GUI passes an isolate hop); by default it runs here.
Future<({ShearTx tx, Map<String, int> settled})?> postWalletRewardClaim(
  ShearLedger ledger, {
  required ShearReserve reserve,
  required String dest,
  required String payout,
  required int nowMs,
  required Uint8List spendSeed,
  bool local = false,
  bool publicIpConsent = false,
  int depth = 0,
  Future<Map<String, dynamic>> Function(Map<String, dynamic> input)? prove,
}) async {
  return postReserveVaultClaim(
    ledger,
    reserve: reserve,
    dest: dest,
    payout: payout,
    nowMs: nowMs,
    spendSeed: spendSeed,
    local: local,
    publicIpConsent: publicIpConsent,
    depth: depth,
    prove: prove,
  );
}

Future<({ShearTx tx, Map<String, int> settled})?> postReserveVaultClaim(
  ShearLedger ledger, {
  required ShearReserve reserve,
  required String dest,
  required String payout,
  required int nowMs,
  required Uint8List spendSeed,
  Map<String, dynamic>? vaultProof,
  bool local = false,
  bool publicIpConsent = false,
  int depth = 0,
  Future<Map<String, dynamic>> Function(Map<String, dynamic> input)? prove,
}) async {
  ledger.refuseViewOnlySpend();
  if (!local && !publicNodePostAllowed(consent: publicIpConsent)) {
    throw StateError(kPublicIpWaitCopy);
  }
  var proof = vaultProof;
  VaultClaimPlan? plan;
  if (proof == null) {
    // A page height from a block the checked chain replaced is not a height.
    ledger.settlePageHeights();
    plan = vaultClaimPlan(ledger, seed: spendSeed, dest: dest);
    if (plan == null) {
      ledger.clearReserveNotice();
      ledger.noteReserveRemark(kReserveClaimNotReady);
      return null;
    }
    if (ledger.sealedHeight < plan.slot) {
      ledger.noteReserveWaitHeight(plan.slot);
      // U6: the wait is the slot block, named; never the open epoch.
      ledger.noteReserveRemark(reserveClaimSlotCopy(plan.slot));
      return null;
    }
    final again = plan.repost;
    if (again != null) {
      if (!local) {
        // W23: a repost goes to a node, or nothing counts as posted.
        final node = ledger.pool;
        if (node == null) throw StateError(kErrReserveNoNode);
        final ack = await node.postRaw(Map<String, dynamic>.from(again));
        // double_mint: the node already holds this identical body. A healthy claim, not a refusal.
        if (!_votePostOk(ack) && ack['reason']?.toString() != 'double_mint') {
          _notePostRefusal(ledger, ack);
          return null;
        }
      }
      ledger.clearReserveNotice();
      final pendingNote = plan.lock.unmined[plan.period];
      final nanos = (pendingNote?['nanos'] as num?)?.toInt() ?? 0;
      return (
        tx: ShearTx(
          id: 'vault-claim-${again['nullifier']}',
          from: dest,
          to: payout,
          units: BigInt.from(nanos),
          kind: 'reward-claim',
        ),
        settled: const <String, int>{},
      );
    }
    final input = vaultClaimProveInput(
      ledger,
      plan,
      seed: spendSeed,
      bps: reserve.epochBps,
      magic: ledger.bookMagic,
    );
    proof = prove != null ? await prove(input) : proveVaultLockRewardWire(input);
  }
  final reward = (proof['nanos'] as num?)?.toInt() ?? 0;
  final body = _vaultPostBody(
    proof: proof,
    nanos: reward,
    depth: depth,
  );
  void stageClaimBody(Map<String, dynamic> proved) {
    final note = proved['note'];
    if (note is Map && note['commit'] is Uint8List) {
      // The reward is this wallet's: keyed under its lock-payout role base
      // (kAdmitIndexLockPayout, R98) and spent with ownAdmitScalar, not the
      // public-delta admitScalarFromSeed (r46c VS NIT-2).
      ledger.rememberNote(<String, dynamic>{
        'address': payout,
        'dest': payout,
        'kind': 'reward-claim',
        'commit': note['commit'],
        'noteCommit': note['noteCommit'],
        'r': note['r'],
        if (note['admitPub'] != null) 'admitPub': note['admitPub'],
        if (note['rEph'] != null) 'rEph': note['rEph'],
        if (note['rCt'] != null) 'rCt': note['rCt'],
        if (note['amtCt'] != null) 'amtCt': note['amtCt'],
        'dest20': note['dest20'],
        'nanos': reward,
        'spendSeed': spendSeed,
        'verified': true,
        // The period rides the note whoever built the proof (the GUI hands one in).
        'claimPeriod': plan?.period ?? ((proved['earnEpoch'] is num) ? (proved['earnEpoch'] as num).toInt() : null),
        if (proved['nullifier'] != null) 'claimNullifier': proved['nullifier'].toString().toLowerCase(),
        // The posted body, for a re-post while the reward is unmined. The period
        // is claimed only once the body scan gives this note a height.
        'claimBody': body,
      });
    }
  }
  if (!local) {
    // W23: a claim that is not a dry run goes to a node, or nothing is posted
    // or recorded.
    final node = ledger.pool;
    if (node == null) {
      ledger.dropUnpostedRewardClaim(body['nullifier']?.toString());
      throw StateError(kErrReserveNoNode);
    }
    stageClaimBody(proof!);
    final ack = await node.postRaw(body);
    if (!_votePostOk(ack)) {
      ledger.dropUnpostedRewardClaim(body['nullifier']?.toString());
      _notePostRefusal(ledger, ack);
      return null;
    }
  } else {
    stageClaimBody(proof!);
  }
  ledger.clearReserveNotice();
  // r9 T2 (VS P3-2, CA P3-2, Supply P3-B): a claim pays the period reward
  // it posted and nothing else; the principal stays locked on chain
  // whatever the local epoch clock says, so the book settles only that
  // reward.
  final settled = reserve.settlePostedClaim(dest: dest, rewardNanos: reward);
  return (
    tx: ShearTx(
      id: 'vault-claim-${proof['nullifier']}',
      from: dest,
      to: payout,
      units: BigInt.from(reward),
      kind: 'reward-claim',
    ),
    settled: settled,
  );
}

/// Lock leaves the wallet can prove. A row that is not a well-formed π lock
/// row (isWellFormedLockRow: a 64-byte leaf, 32-byte keys, the amount π, ...)
/// or has no epochs is not one of them, and one leaf is listed once (review
/// round 6, CA6-1).
List<Map<String, Object?>>? reserveLockLeaves(List<Map<String, dynamic>> notes) => _lockLeaves(notes);

/// The leaves of [leaves] that the chain's set for [epoch] can hold. A leaf's
/// unlock is (earn epoch + 1) * 16 (lockTermOf), so a cutoff lock mined in
/// [epoch] (earn epoch [epoch] + 1) is left out: it joins the set only at
/// the first block of the next epoch. Every other leaf is kept as before.
List<Map<String, Object?>> leavesVotingIn(List<Map<String, Object?>> leaves, int epoch) => [
      for (final leaf in leaves)
        if (leaf['unlock'] is! int ||
            leaf['unlock'] == kVaultUnlockOpen ||
            (leaf['unlock'] as int) <= (epoch + 1) * kVaultPeriodsPerEpoch)
          leaf,
    ];

List<Map<String, Object?>>? _lockLeaves(Iterable<Map<dynamic, dynamic>> notes) {
  final out = <Map<String, Object?>>[];
  final seen = <String>{};
  for (final row in notes) {
    if (!isWellFormedLockRow(row)) continue;
    final epochs = row['epochs'];
    if (epochs is! List || epochs.isEmpty) continue;
    final note = lockRowBytes(row['note'], 64)!;
    if (!seen.add(_postHex(note))) continue;
    out.add({
      'scalar': lockRowBytes(row['scalar'], 32),
      'blind': lockRowBytes(row['blind'], 32),
      'note': note,
      'unlock': row['unlock'] as int,
      'epochs': epochs,
      'amount': row['amount'] as int,
      if (row['withdrawPeriod'] is int) 'withdrawPeriod': row['withdrawPeriod'],
      if (row['portalId'] != null) 'portalId': row['portalId'],
      if (row['dest20'] != null) 'dest20': row['dest20'],
      if (row['lockIndex'] is int) 'lockIndex': row['lockIndex'],
    });
  }
  return out.isEmpty ? null : out;
}

List<int>? _noteBytes(Object? raw) {
  if (raw is Uint8List && raw.isNotEmpty) return raw;
  if (raw is List<int> && raw.isNotEmpty) return raw;
  return null;
}

Map<String, dynamic> _wireBody(Map<String, Object?> body) {
  Object? walk(Object? v) {
    if (v is Uint8List) return v.toList();
    if (v is List) return [for (final row in v) walk(row)];
    if (v is Map) {
      return {for (final e in v.entries) e.key.toString(): walk(e.value)};
    }
    return v;
  }
  return Map<String, dynamic>.from(walk(body) as Map);
}

String _postHex(List<int> raw) =>
    raw.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

/// Hex bytes the node verifies as signatures and proofs. A number array is
/// not a reward signature.
Map<String, dynamic> _hexPost(Map<String, Object?> body) {
  Object? walk(Object? v) {
    if (v is Uint8List) return _postHex(v);
    if (v is List) return [for (final row in v) walk(row)];
    if (v is Map) {
      return {for (final e in v.entries) e.key.toString(): walk(e.value)};
    }
    return v;
  }
  return Map<String, dynamic>.from(walk(body) as Map);
}

Map<String, dynamic>? _freshWithdrawNote(List<Map<String, dynamic>> notes) {
  for (final row in notes) {
    if (row['spent'] == true || row['locked'] == true) continue;
    final kind = (row['kind'] ?? '').toString();
    if (kind == 'lock' || kind == 'reward-claim' || kind == 'leaf-vote') continue;
    if (row['commit'] == null || row['r'] == null || row['noteCommit'] == null) continue;
    return row;
  }
  return null;
}

bool _same20(List<int> a, List<int> b) {
  if (a.length < 20 || b.length < 20) return false;
  for (var i = 0; i < 20; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// The leaf's portal, then its lock index, then the dest20 scan.
/// A bounded scan: a wallet does not open an unbounded index.
String? _leafPortal(Map<String, Object?> leaf, Uint8List spendSeed) {
  final pid = leaf['portalId'];
  if (pid is String && RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(pid)) return pid.toLowerCase();
  final known = portalsFromSeed(spendSeed, 64);
  final idx = leaf['lockIndex'];
  if (idx is int) {
    for (final row in known) {
      if (row['lockIndex'] == idx && row['portalId'] is String) {
        return (row['portalId'] as String).toLowerCase();
      }
    }
  }
  final raw = leaf['dest20'];
  if (raw is List<int> && raw.length >= 20) {
    for (final row in known) {
      final d20 = row['dest20'];
      final id = row['portalId'];
      if (d20 is List<int> && id is String && _same20(d20, raw)) return id.toLowerCase();
    }
  }
  return null;
}

String? _commitHex(Object? raw) {
  if (raw is String) {
    final hex = raw.startsWith('0x') || raw.startsWith('0X') ? raw.substring(2) : raw;
    if (RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(hex)) return hex.toLowerCase();
  }
  if (raw is List<int> && raw.length >= 32) return _postHex(raw.sublist(0, 32));
  return null;
}

String? _leafCommitHex(Map<String, Object?> leaf) {
  final note = lockRowBytes(leaf['note'], 64);
  return note == null ? null : _postHex(note.sublist(32, 64));
}

/// What the Reserve pane shows when the portal read fails.
String vaultReadErrorCopy(String why) =>
    'Vault read failed ($why). Reserve figures are not shown until the vault answers.';

String _readWhy(Object e) {
  final why = e.toString();
  return why.startsWith('Bad state: ') ? why.substring('Bad state: '.length) : why;
}

/// Text the pane may show. A status code is kept as the reason. A
/// transport exception carries the node and the address it read, so that
/// string is replaced ([shownFailure]). Any other reason is shown as written.
String _shownReadWhy(Object e) {
  final why = _readWhy(e);
  if (why == 'redirect' || RegExp(r'^http_\d{3}$').hasMatch(why)) return why;
  return shownFailure(why, transport: 'the read did not answer');
}

/// The public vault view on the whole tranche book. The node is not told
/// which portal. Portal stake is filled later from this wallet's own lock notes.
Future<({Map<String, dynamic>? portal, String error})> readVaultPortal(
  ShearPoolClient pool,
  String dest,
) async {
  dest;
  try {
    final json = Map<String, dynamic>.from(await pool.reserveTrancheBook());
    final vault = json['vault'];
    if (vault is! Map) {
      return (portal: null, error: vaultReadErrorCopy('no public view'));
    }
    final view = Map<String, dynamic>.from(vault);
    for (final k in ['staked', 'idle', 'accrued', 'vote']) {
      view.remove(k);
    }
    return (portal: view, error: '');
  } catch (e) {
    return (portal: null, error: vaultReadErrorCopy(_shownReadWhy(e)));
  }
}

/// Stake the pane shows for [dest]: this ledger's own unspent lock notes.
/// Accrued stays 0. A hidden lock pays by claims, not by a growing figure.
String? _ownVoteChoice(Object? raw) {
  if (raw is num) {
    final n = raw.toInt();
    if (n == 1) return kVoteIncrease;
    if (n == -1) return kVoteDecrease;
    if (n == 0) return kVoteHold;
    return null;
  }
  final m = raw?.toString();
  if (m == null || m.isEmpty) return null;
  if (m == kVoteHold || m == 'hold') return kVoteHold;
  if (m == kVoteIncrease || m == 'increase') return kVoteIncrease;
  if (m == kVoteDecrease || m == 'decrease') return kVoteDecrease;
  return null;
}

void ownPortalFigures(ShearReserve reserve, ShearLedger ledger, String dest) {
  final p = reserve.portal(dest);
  dropDeadOwnVote(reserve, ledger, dest);
  var staked = 0;
  var idle = 0;
  for (final n in ledger.notes) {
    if (n['spent'] == true || n['reorged'] == true) continue;
    final kind = '${n['kind']}';
    final raw = n['verifiedNanos'] ?? n['nanos'];
    var nanos = 0;
    if (raw is int) {
      nanos = raw;
    } else if (raw is num) {
      nanos = raw.toInt();
    }
    if (kind == 'lock') {
      staked += nanos;
    } else if (kind == 'withdraw' || kind == 'roll') {
      idle += nanos;
    }
  }
  p.staked = staked;
  p.idle = idle;
  p.joined = (staked + idle) >= kPiSheNanos;
  p.remoteAccrued = 0;
  String? choice;
  for (final t in ledger.transactions) {
    if (t.kind != 'vote' && t.kind != 'leaf-vote') continue;
    final next = _ownVoteChoice(t.memoPlain);
    if (next != null) choice = next;
  }
  for (final n in ledger.notes) {
    if (n['spent'] == true || n['reorged'] == true) continue;
    // A seed restore keeps the vote on the change output. That output is
    // not kind vote. The wire choice is 1, -1, or 0.
    final next = _ownVoteChoice(n['choice'] ?? n['vote'] ?? n['memoPlain']);
    if (next != null) choice = next;
  }
  if (choice != null) {
    p.vote = choice;
    p.voteEpoch = reserve.currentEpoch;
  }
}

/// Rows from GET /api/vault/reserve?view=tranches, or from a portal object.
List<Map<String, Object?>> tranchesFromNode(Object? raw) {
  Object? source = raw;
  if (raw is Map) {
    if (raw['tranches'] != null) {
      source = raw['tranches'];
    } else if (raw['portal'] is Map) {
      source = (raw['portal'] as Map)['tranches'];
    }
  }
  if (source is! List) return const [];
  final out = <Map<String, Object?>>[];
  for (final row in source) {
    if (row is! Map) continue;
    final commit = _commitHex(row['commit']);
    if (commit == null) continue;
    final remainRaw = row['remainMs'];
    final epoch = _knownTrancheEpoch(row);
    final remain = remainRaw is int ? remainRaw : int.tryParse('${remainRaw ?? 0}') ?? 0;
    final principal = row['noteIsPrincipal'] == true || row['notePrincipal'] == true;
    final stubRaw = row['stubNanos'];
    final stub = stubRaw is int ? stubRaw : int.tryParse('${stubRaw ?? 0}') ?? 0;
    final pid = row['portalId'];
    final portal = pid is String && RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(pid) ? pid.toLowerCase() : null;
    final built = <String, Object?>{
      'commit': commit,
      if (epoch != null) 'epoch': epoch,
      'remainMs': remain < 0 ? 0 : remain,
      if (principal) 'noteIsPrincipal': true,
      if (portal != null) 'portalId': portal,
      if (stub > 0) 'stubNanos': stub,
    };
    final prior = _trancheAt(out, commit);
    if (prior < 0) {
      out.add(built);
      continue;
    }
    // The same commit with no epoch is not a second row, and it does not
    // replace a row that named its epoch. An explicit 0 stays epoch 0.
    if (epoch == null) continue;
    if (!out[prior].containsKey('epoch')) {
      out[prior] = built;
      continue;
    }
    if (out[prior]['epoch'] == epoch) continue;
    out.add(built);
  }
  return out;
}

/// An omitted or null epoch stays absent. An explicit integer, including 0, is kept.
int? _knownTrancheEpoch(Map row) {
  if (!row.containsKey('epoch')) return null;
  final raw = row['epoch'];
  if (raw == null) return null;
  if (raw is int) return raw;
  if (raw is num) return raw.toInt();
  return int.tryParse('$raw');
}

int _trancheAt(List<Map<String, Object?>> rows, String commit) {
  for (var i = 0; i < rows.length; i++) {
    if (rows[i]['commit'] == commit) return i;
  }
  return -1;
}

bool _trancheMatured(Map<String, Object?> tranche, int releaseEpoch) {
  final epoch = tranche['epoch'];
  if (epoch is! int) return false;
  if (releaseEpoch <= epoch) return false;
  if (tranche['noteIsPrincipal'] == true) return false;
  return true;
}

/// One withdraw per matured portal. Leaves that have not matured stay put.
/// The amount is the sum of the matured leaves. A refused post adds no note.
/// The app and the CLI pass no [leaves]: the post reads the Vault, rebuilds
/// the π locks of this seed from the tranche book, and then lists the book's
/// own lock leaves, so a book with no well-formed lock row still withdraws
/// (review round 7, CA7-1). In body mode (ruling 6) a rebuilt row is not
/// picked until the body scan proves it. A tool or test that names its
/// leaves passes them; an empty list posts nothing.
Future<List<({ShearTx tx, Map<String, int> settled})>> postMaturedWithdraws(
  ShearLedger ledger, {
  required ShearReserve reserve,
  required String dest,
  required String payout,
  required int nowMs,
  Uint8List? spendSeed,
  bool local = false,
  String? restFrame,
  String? paymentCode,
  bool allowPublicHttp = false,
  bool publicIpConsent = false,
  List<Map<String, Object?>>? leaves,
  String? withdrawId,
  List<int>? withdrawNonce,
  bool dryRun = false,
}) async {
  restFrame;
  paymentCode;
  withdrawId;
  ledger.refuseViewOnlySpend();
  // W1: every withdraw that posts nothing names why; a notice an earlier
  // post left never stands in for this one's.
  ledger.clearReserveNotice();
  if (leaves != null && leaves.isEmpty) {
    ledger.noteReserveRemark(kReserveWithdrawNoLock);
    return const [];
  }
  if (spendSeed == null || spendSeed.length != 32) {
    ledger.noteReserveRemark(kReserveWithdrawUnbuilt);
    return const [];
  }
  if (local || ledger.pool == null) {
    ledger.noteReserveRemark(kErrReserveNoNode);
    return const [];
  }
  final publicHttp = allowPublicHttp || !local;
  if (publicHttp && !publicNodePostAllowed(consent: publicIpConsent)) {
    throw StateError(kPublicIpWaitCopy);
  }
  // X2 (WH4-P2-2): a withdraw spends a host note, so it passes the send
  // gate: no read this process, a failed read or a scan short of the
  // verified tip refuses as a send does, and nothing is posted.
  final gate = ledger.spendGateRefusal(BigInt.zero);
  if (gate != null) throw gate;
  // A withdraw goes only to a chain this wallet knows, as a send and a lock
  // do (R07): until the wallet has hashed header 1 itself, or when that hash
  // is not the checkpoint's, it refuses here and posts nothing.
  await ledger.spendGenesisForSigning();
  List<Map<String, Object?>> book;
  try {
    book = tranchesFromNode(await ledger.pool!.reserveTrancheBook());
  } catch (_) {
    ledger.noteReserveRemark('Could not read the vault. Try again once the node answers.');
    return const [];
  }
  final byPortal = <String, List<Map<String, Object?>>>{};
  for (final row in book) {
    final id = row['portalId'];
    if (id is! String) continue;
    (byPortal[id] ??= <Map<String, Object?>>[]).add(row);
  }
  ledger.noteChainPortals(byPortal.keys);
  ledger.spendSeed ??= spendSeed;
  ledger.rememberDerivedLockLeaves(book);
  // The leaves, after the rebuild: the caller's list or the book's own lock
  // rows, read by the one rule (a malformed row is not a leaf, and one leaf
  // counts once).
  final listed = _lockLeaves(leaves ?? ledger.pickableNotes);
  final groups = <String, List<Map<String, Object?>>>{};
  for (final leaf in listed ?? const <Map<String, Object?>>[]) {
    final id = _leafPortal(leaf, spendSeed);
    if (id == null) continue;
    (groups[id] ??= <Map<String, Object?>>[]).add(leaf);
  }
  ledger.clearReserveNotice();
  if (groups.isEmpty) {
    ledger.noteReserveRemark(kReserveWithdrawNoLock);
    return const [];
  }
  // r46b VS46b-2: an unread epoch (a clock alone, an index alone, or
  // neither) gives no slot and no maturity: the withdraw waits for a read
  // and says so. It is never timed from an index read as 0 or a clock of 0.
  if (!reserve.epochKnown) {
    ledger.noteReserveRemark(kReserveWaitingForSync);
    return const [];
  }
  final out = <({ShearTx tx, Map<String, int> settled})>[];
  var n = 0;
  for (final entry in groups.entries) {
    final bookRows = byPortal[entry.key] ?? const <Map<String, Object?>>[];
    // The slot is the earliest epoch a row actually named. A missing epoch
    // is not 0, and an unsynced clock is not guessed.
    int? slotEpoch = reserve.currentEpoch > 0 ? reserve.currentEpoch - 1 : null;
    var namedEpoch = false;
    for (final row in bookRows) {
      final epoch = row['epoch'];
      if (epoch is! int || epoch < 0) continue;
      namedEpoch = true;
      if (slotEpoch == null || epoch < slotEpoch) slotEpoch = epoch;
    }
    if (slotEpoch == null || (bookRows.isNotEmpty && !namedEpoch)) {
      ledger.noteReserveRemark(kReserveWaitingForSync);
      continue;
    }
    if (ledger.bookMagic.isNotEmpty) reserve.book = ledger.bookMagic;
    final slot = vaultWithdrawSlotMs(reserve, slotEpoch, entry.key);
    if (nowMs < slot) {
      ledger.noteReserveWait(slot);
      continue;
    }
    ledger.pool?.openFreshConnection();
    // U5: this portal's outcome is the run's; an earlier portal's wait or
    // sync notice never stands in for it (one matured portal per run).
    ledger.clearReserveNotice();
    final one = await _postPortalWithdraw(
      ledger,
      reserve: reserve,
      dest: dest,
      payout: payout,
      nowMs: nowMs,
      spendSeed: spendSeed,
      portalId: entry.key,
      leaves: entry.value,
      tranches: byPortal[entry.key] ?? const <Map<String, Object?>>[],
      withdrawId: freshWithdrawId(),
      withdrawNonce: n == 0 ? withdrawNonce : null,
      dryRun: dryRun,
    );
    n += 1;
    if (one != null) {
      out.add(one);
      ledger.clearReserveNotice();
    } else if (ledger.reserveRemark.isEmpty && ledger.reserveWaitMs == null) {
      // W1: a refusal on the way to the post that named no reason of its
      // own: the wallet could not build or sign this withdraw.
      ledger.noteReserveRemark(kReserveWithdrawUnbuilt);
    }
    // One matured portal per run. A later portal waits for the next run.
    break;
  }
  return out;
}

/// W1: why a withdraw's FS-1 proof failed, in plain words. The node's note
/// set not holding the host (an empty set, the note missing from it, no
/// anchor holding it yet) is that; a timed-out proof is the send timeout;
/// any other failure is shown as the wallet wrote it ([shownFailure]).
String withdrawProofFailCopy(Object e) {
  final msg = e is StateError ? e.message : '$e';
  if (msg == 'no_note' || msg == kErrFs1Anchor || msg == kErrNoteSetMissing) {
    return kErrNoteSetMissing;
  }
  if (msg == 'send_timeout' || msg == kErrSendTimeout) return kErrSendTimeout;
  if (msg.startsWith('pool returned an error page')) return kErrPoolHtml;
  return shownFailure(msg);
}

/// Post a proved withdraw. The spend is a fresh FS-1 proof. The payout is a
/// one-time dest20. `from`, `to`, and `payoutPortalId` are not on the body.
/// A failed post does not settle the local portal. There is no `from` send.
Future<({ShearTx tx, Map<String, int> settled})?> postReserveWithdraw(
  ShearLedger ledger, {
  required ShearReserve reserve,
  required String dest,
  required String payout,
  required int nowMs,
  Uint8List? spendSeed,
  bool local = false,
  String? restFrame,
  String? paymentCode,
  bool allowPublicHttp = false,
  bool publicIpConsent = false,
  List<Map<String, Object?>>? leaves,
  String? withdrawId,
  List<int>? withdrawNonce,
}) async {
  ledger.refuseViewOnlySpend();
  final posted = await postMaturedWithdraws(
    ledger,
    reserve: reserve,
    dest: dest,
    payout: payout,
    nowMs: nowMs,
    spendSeed: spendSeed,
    local: local,
    restFrame: restFrame,
    paymentCode: paymentCode,
    allowPublicHttp: allowPublicHttp,
    publicIpConsent: publicIpConsent,
    leaves: leaves,
    withdrawId: withdrawId,
    withdrawNonce: withdrawNonce,
  );
  if (posted.isEmpty) return null;
  return posted.last;
}


/// Hold after a portal withdraw. The posted amount is the matured principal.
/// [ShearReserve.settlePostedWithdraw] clears the whole portal. The post
/// only took [postedNanos]. The rest stays locked; the hold is the part of
/// it this book's lock notes do not already keep out of the send pool.
/// Nanos the book withdraw row subtracts from locked principal.
/// The arrival stub is payout on the receipt, not locked principal.
int reserveWithdrawBookNanos(int principal, int stubNanos) {
  if (principal <= 0) return 0;
  // The arrival stub is paid on the receipt. It is not locked principal.
  if (stubNanos < 0) return principal;
  return principal;
}

int bindPostedWithdrawHold(
  ShearLedger ledger,
  ShearReserve reserve,
  String dest, {
  required int beforeNanos,
  required int postedNanos,
}) {
  final remain = beforeNanos > postedNanos && postedNanos >= 0
      ? beforeNanos - postedNanos
      : 0;
  if (remain > 0) {
    reserve.totalLockedNanos += remain;
    final p = reserve.portal(dest);
    p.staked = remain;
    p.idle = 0;
    p.joined = remain >= kPiSheNanos;
  }
  if (postedNanos > 0) {
    ledger.releaseReservePrincipalDebit(BigInt.from(postedNanos));
  }
  // R4 (X1 class): the remainder holds only what this book's unspent lock
  // notes do not cover. Those notes are the locked leaves, already out of
  // the send pool; holding the remainder again peeled it twice until the
  // next vault read. The first figure after a partial withdraw is what a
  // send can use.
  return ledger.bindSnapshotStakeHold(dest, reserve.portal(dest).nanos);
}

/// [proveLeafVote] on [spec] (top level, for [runRangeWork]).
Map<String, Object?>? _proveLeafVoteOf(Map<String, Object?> spec) => proveLeafVote(
      locks: (spec['locks'] as List).cast<Map<String, dynamic>>(),
      which: spec['which'] as int,
      epoch: spec['epoch'] as int,
      choice: spec['choice'] as int,
      seq: spec['seq'] as int,
      proposalId: spec['proposalId'] as Uint8List,
      // The ledger's book, named by the caller; none here (r46f WH46f-1).
      magic: spec['magic'] as String,
    );

/// [hiddenChangeNote] on [spec], its admit base from the spend seed (top
/// level, for [runRangeWork]).
Map<String, dynamic>? _hiddenChangeOf(Map<String, Object?> spec) => hiddenChangeNote(
      spec['nanos'] as int,
      spec['dest20'] as Uint8List,
      spendSeed: spec['changeSeed'] as Uint8List,
      admitBase: admitPub(admitBaseScalar(spec['spendSeed'] as Uint8List)),
    );

/// A withdraw's two range-proved outputs: the payout receipt and the hidden
/// change ('change' is null when it cannot be sealed). Top level, so
/// [runRangeWork] can run it in an isolate on [spec] alone.
Map<String, Object?> _withdrawSeals(Map<String, Object?> spec) {
  final nanos = spec['nanos'] as int;
  final payout20 = spec['payout20'] as Uint8List;
  final spendSeed = spec['spendSeed'] as Uint8List;
  final base = admitPub(admitBaseScalar(spendSeed));
  final receipt = attachAdmitPub(
    nativeSealNote(nanos, dest20: payout20, kind: 'withdraw'),
    spendSeed: spec['payoutSeed'] as Uint8List,
    admitBase: base,
    v: BigInt.from(nanos),
  );
  receipt['kind'] = 'withdraw';
  receipt['dest20'] = payout20;
  final change = hiddenChangeNote(
    spec['changeN'] as int,
    spec['changeDest'] as Uint8List,
    spendSeed: spec['changeSeed'] as Uint8List,
    admitBase: base,
  );
  return <String, Object?>{'receipt': receipt, 'change': change};
}

/// The change a withdraw of [nanos] leaves on [host] after its fee, or null
/// when [host] cannot pay that fee: its units unknown, at or below the levy
/// floor, or not above the fee. The withdraw post and
/// [withdrawFeePayableNow] both ask this, so the two cannot drift.
int? _withdrawHostChange(Map<String, dynamic> host, int nanos) {
  final hostNanos = _rowNanos(host);
  if (hostNanos == null || hostNanos <= kLevyFloorUnits) return null;
  final changeN = hostNanos - postedKindFee('withdraw', nanos: nanos);
  return changeN > 0 ? changeN : null;
}

/// Whether this book can pay the fee of a matured withdraw of [nanos] now,
/// by the withdraw post's own rule: the host the post would take from the
/// Spendable pool pays the fee. No note is held or changed. The send gate
/// refuses as the post does (spendPoolNotes throws its StateError).
bool withdrawFeePayableNow(ShearLedger ledger, int nanos) {
  final host = _freshWithdrawNote(ledger.spendPoolNotes());
  return host != null && _withdrawHostChange(host, nanos) != null;
}

Future<({ShearTx tx, Map<String, int> settled})?> _postPortalWithdraw(
  ShearLedger ledger, {
  required ShearReserve reserve,
  required String dest,
  required String payout,
  required int nowMs,
  required Uint8List spendSeed,
  required String portalId,
  required List<Map<String, Object?>> leaves,
  required List<Map<String, Object?>> tranches,
  String? withdrawId,
  List<int>? withdrawNonce,
  bool dryRun = false,
}) async {
  final maturedCommits = <String>{};
  final stubOf = <String, int>{};
  for (final tranche in tranches) {
    if (!_trancheMatured(tranche, reserve.currentEpoch)) continue;
    final commit = _commitHex(tranche['commit']);
    if (commit == null) continue;
    maturedCommits.add(commit);
    final stub = tranche['stubNanos'];
    if (stub is int && stub > 0) stubOf[commit] = stub;
  }
  final matured = <Map<String, Object?>>[];
  var principal = 0;
  var stubNanos = 0;
  for (final leaf in leaves) {
    final hex = _leafCommitHex(leaf);
    final each = leaf['amount'];
    if (hex == null || !maturedCommits.contains(hex) || each is! int || each <= 0) continue;
    matured.add(leaf);
    principal += each;
    stubNanos += stubOf[hex] ?? 0;
  }
  final nanos = principal + stubNanos;
  // W1: no leaf of this portal is past its epoch on the tranche book: the
  // epoch is still open (the slot above only spaced the posts).
  if (matured.isEmpty || nanos <= 0) {
    ledger.noteReserveRemark(reserveEpochStillOpenCopy());
    return null;
  }
  // X2 (WH4-P2-2): the host is a note of the Spendable pool (free, whole,
  // never one a running send or merge holds), held from the pick until the
  // post ends, as a send holds its inputs.
  final host = _freshWithdrawNote(ledger.spendPoolNotes());
  // V9 (FUX r6 P3-2): no free note can pay the fee: say so, never that the
  // epoch is open.
  if (host == null) {
    ledger.noteReserveRemark(kReserveWithdrawFeeShort);
    return null;
  }
  // Z3: a host another spender holds is refused, never taken over.
  final holdKey = ledger.holdSpendNote(host, 'withdraw');
  if (holdKey == null) {
    ledger.noteReserveRemark(kReserveWithdrawFeeShort);
    return null;
  }
  try {
    final changeN = _withdrawHostChange(host, nanos);
    if (changeN == null) {
      ledger.noteReserveRemark(kReserveWithdrawFeeShort);
      return null;
    }
    final fee = postedKindFee('withdraw', nanos: nanos);
    final wdId = withdrawId ?? freshWithdrawId();
    final nonce = withdrawNonce != null && withdrawNonce.length == 32
        ? Uint8List.fromList(withdrawNonce)
        : randomBytes(32);
    final payout20 = withdrawPayoutDest20(spendSeed, portalId, nonce);
    final payoutSeed = withdrawPayoutSeed(spendSeed, portalId, nonce);
    if (payout20 == null || payoutSeed == null) return null;
    final changeSeedBytes = withdrawChangeSeedOf(spendSeed, portalId, nonce);
    final changeDest = changeSeedBytes == null
        ? null
        : destCommitFromSpendPub(ed25519PublicFromSeed(changeSeedBytes));
    if (changeSeedBytes == null || changeDest == null || _same20(changeDest, payout20)) return null;
    // The receipt and the hidden change prove ranges: off the UI isolate
    // whenever they would run there (profile and release refuse it there).
    final seals = await runRangeWork(_withdrawSeals, <String, Object?>{
      'nanos': nanos,
      'payout20': payout20,
      'payoutSeed': payoutSeed,
      'spendSeed': spendSeed,
      'changeN': changeN,
      'changeDest': changeDest,
      'changeSeed': changeSeedBytes,
    });
    final sealedReceipt = seals['receipt'] as Map<String, dynamic>;
    final change = seals['change'] as Map<String, dynamic>?;
    if (change == null) return null;
    late final ({
      List<Map<String, dynamic>> vin,
      List<Map<String, dynamic>> proofs,
      Uint8List fs1,
      int anchor,
      Uint8List excess,
      List<Uint8List> t,
    }) spent;
    try {
      spent = await ledger.spendFs1Notes(
        notes: [host],
        sealed: <Map<String, dynamic>>[sealedReceipt, change],
        fee: fee,
        spendSeed: spendSeed,
        kind: 'withdraw',
        portalId: portalId,
        programId: kReserveProgram,
        id: wdId,
        withdrawNonce: nonce,
        reserveNanos: nanos,
      );
    } catch (e) {
      // W1: the proof failed; the remark names why, never nothing.
      ledger.noteReserveRemark(withdrawProofFailCopy(e));
      return null;
    }
    if (spent.proofs.isEmpty) return null;
    final proofs = <Map<String, Object?>>[];
    for (final proof in spent.proofs) {
      final blob = proof['blob'];
      final tilde = proof['cTilde'];
      final tag = proof['spendTag'];
      if (blob is! List<int> || tilde is! List<int> || tag is! List<int>) return null;
      proofs.add({'blob': blob, 'cTilde': tilde, 'spendTag': tag});
    }
    final built = buildProvedWithdraw(
      dest20: payout20,
      nanos: nanos,
      id: wdId,
      portalId: portalId,
      anchor: spent.anchor,
      excess: spent.excess,
      fs1: spent.fs1,
      vin: [
        for (final row in spent.vin) Map<String, Object?>.from(row),
      ],
      admitProofs: proofs,
      leaves: matured,
      spendSeed: spendSeed,
      withdrawNonce: nonce,
      releaseEpoch: reserve.currentEpoch,
      fee: fee,
      vout: <Map<String, Object?>>[
        Map<String, Object?>.from(compactSealedVout(sealedReceipt)),
        Map<String, Object?>.from(compactSealedVout(change)),
      ],
      tranches: tranches,
      // The book this ledger is on: the digest, the retire proofs and the
      // owner signature name it, as the FS-1 spend above does (r46f WH46f-1).
      magic: ledger.bookMagic,
    );
    if (built == null) return null;
    if (built.containsKey('from') || built.containsKey('to') || built.containsKey('payoutPortalId') || built.containsKey('spendPub')) {
      return null;
    }
    if (built['rewardSig'] is! List<int> || (built['rewardSig'] as List).length != 64) return null;
    if (dryRun) {
      // Z5: a dry run signs the withdraw and posts nothing: the host is not
      // spent, no receipt or change note is kept, nothing is settled.
      return (
        tx: ShearTx(
          id: (built['id'] ?? '').toString(),
          from: '',
          to: dest,
          units: BigInt.from(reserveWithdrawBookNanos(principal, stubNanos)),
          kind: 'withdraw',
        ),
        settled: const <String, int>{},
      );
    }
    // V2 (CA r6 P3-1): the withdraw posts its host only while it still
    // holds it, checked right before the post (after the proof await).
    if (!ledger.holdsSpendNote(host, holdKey)) {
      ledger.noteReserveRemark(kReserveWithdrawFeeShort);
      return null;
    }
    final ack = await ledger.pool!.postRaw(_hexPost(built));
    if (!_votePostOk(ack)) {
      _notePostRefusal(ledger, ack);
      return null;
    }
    // C-552: the host is held through the ledger's one writer (the live row
    // too: a follow may have replaced the picked map meanwhile), under the
    // anchor the posted body names; the payout and the change it built are
    // named by the same key, so a dead withdraw takes them with it.
    final withdrawKey = ledger.postedKeyFor('withdraw', host);
    ledger.markSpentLive(host, key: withdrawKey, anchor: spent.anchor);
    ledger.rememberNote(<String, dynamic>{
      'postOut': withdrawKey,
      // The posted withdraw's own row (below) names this payout until the
      // chain has it; then the note is the coin (one coin, one count).
      'payoutOf': (built['id'] ?? '').toString(),
      // Verified from the post on, so the saved file keeps it and that link
      // (it has no wallet address until a scan finds it mined, so no sum
      // counts it before then: the row does).
      'verified': true,
      'kind': 'withdraw',
      'dest20': Uint8List.fromList(payout20),
      'commit': sealedReceipt['commit'],
      'noteCommit': sealedReceipt['noteCommit'],
      'r': sealedReceipt['r'],
      'admitPub': sealedReceipt['admitPub'],
      if (sealedReceipt['rEph'] != null) 'rEph': sealedReceipt['rEph'],
      if (sealedReceipt['rCt'] != null) 'rCt': sealedReceipt['rCt'],
      if (sealedReceipt['amtCt'] != null) 'amtCt': sealedReceipt['amtCt'],
      'portalId': portalId,
      'withdrawNonce': nonce,
      'payoutSeed': payoutSeed,
      'spendSeed': payoutSeed,
    });
    // The change is this wallet's coin from the post on, as a send's and a
    // lock's change is: on the dest the host note sat on, verified, with its
    // amount, so it waits under Pending and is saved.
    final changeAt = (host['address'] ?? host['dest'])?.toString() ?? '';
    ledger.rememberNote(<String, dynamic>{
      if (changeAt.isNotEmpty) 'address': changeAt,
      if (changeAt.isNotEmpty) 'dest': changeAt,
      'postOut': withdrawKey,
      'kind': 'send',
      'dest20': Uint8List.fromList(changeDest),
      'commit': change['commit'],
      'noteCommit': change['noteCommit'],
      'r': change['r'],
      'admitPub': change['admitPub'],
      'rEph': change['rEph'],
      'rCt': change['rCt'],
      'amtCt': change['amtCt'],
      'nanos': changeN,
      'portalId': portalId,
      'withdrawNonce': nonce,
      'spendSeed': changeSeedBytes,
      'changeSeed': changeSeedBytes,
      'verified': true,
    });
    final beforeNanos = reserve.portal(dest).nanos;
    // W1: the node took the withdraw, so it is posted whatever the local
    // vault book can settle: it is never reported as a post that did not
    // happen.
    // U2: the settle is what was posted, never an empty settle.
    // r9 T1: the chain pays a withdraw its principal (the receipt carries
    // principal + the arrival stub) and no reward: the principal leaves the
    // portal, the unclaimed reward stays claimable, and the figures shown
    // are the posted principal and payout.
    reserve.settlePostedWithdraw(dest: dest, nowMs: nowMs);
    final settled = <String, int>{
      'principal': principal,
      'payout': nanos,
    };
    final tx = ShearTx(
      id: (built['id'] ?? '').toString(),
      from: '',
      to: dest,
      units: BigInt.from(reserveWithdrawBookNanos(principal, stubNanos)),
      kind: 'withdraw',
      // The tags its posted body spent (VS13-1): the chain's proof that this
      // withdraw is dead takes this row with it, as it takes a dead send's.
      spendTags: [for (final p in proofs) _hexOf(p['spendTag'] as List<int>)],
    );
    // The wire body has no to. This book row names the vault. The receipt
    // note has no sealed amount. The hold is the principal that was not
    // posted. The payout is not minted here.
    ledger.mergeChainTx(tx);
    bindPostedWithdrawHold(
      ledger,
      reserve,
      dest,
      beforeNanos: beforeNanos,
      postedNanos: principal,
    );
    return (tx: tx, settled: settled);
  } finally {
    ledger.releaseSpendNote(holdKey);
  }
}

/// Unsealed oracle observe is advisory. It never mints Spendable.
String vaultObserveLabel({required bool sealed}) => sealed
    ? 'sealed'
    : 'advisory — not book-final';

/// Observe never adds Spendable. Sealed notes are a different path.
int spendableFromVaultObserve({required bool sealed, int oracleNanos = 0}) {
  if (!sealed || oracleNanos != 0) return 0;
  return 0;
}

bool extraMintAllowed(String programId) => programId == kReserveProgram;

/// The arrival part's day in blocks on [magic] (vault_accrual.js
/// vaultDayBlocks): 960 on mainnet, 24 on every other book. The epoch and
/// the period keep the 960-block day ([vaultEpochBlocksFor]).
int vaultArrivalDayBlocksFor(String magic) => magic == kMagicMainnet ? 960 : 24;

/// One floor over the whole product, as vault_accrual.js vaultAccrualNanos:
/// floor(π × bps × heldBlocks / (epochBlocks × 10000)), in integer units.
int _lockedReturnFloor(int bps, int heldBlocks, int epochBlocks) {
  if (bps <= 0 || heldBlocks <= 0 || epochBlocks <= 0) return 0;
  return (BigInt.from(kPiSheNanos) * BigInt.from(bps) * BigInt.from(heldBlocks) ~/
          (BigInt.from(epochBlocks) * BigInt.from(10000)))
      .toInt();
}

/// What one stake claim mints for one π leaf and one period at [bps] on
/// [magic] (vault_accrual.js vaultPeriodReward; specs/law.md, Reserve).
/// Null with no book named.
int? stakeClaimNanos({required int bps, required String magic}) {
  if (magic.isEmpty || bps < 0) return null;
  final epochBlocks = vaultEpochBlocksFor(magic);
  return _lockedReturnFloor(bps, epochBlocks ~/ kVaultPeriodsPerEpoch, epochBlocks);
}

/// The arrival part of a π leaf mined at [lockHeight]. A lock in the first
/// 1920 mainnet blocks, or the first 80 blocks on any other book, of period 1
/// earns that period's full return. A later lock in the period is pro rata
/// from the next day boundary to the period end, paid once inside the withdraw
/// (vault_accrual.js arrivalStubNanos). 0 on a period boundary. Null with no
/// book named or no mined height.
int? arrivalPartNanos({required int lockHeight, required int bps, required String magic}) {
  if (magic.isEmpty || bps < 0 || lockHeight < 1) return null;
  final width = vaultEpochBlocksFor(magic);
  final cut = magic == kMagicMainnet ? kReserveJoinCutoffDaysMainnet * kVaultDayBlocks : width ~/ 4;
  if (width > cut && lockHeight % width >= width - cut) return 0;
  final epochBlocks = vaultEpochBlocksFor(magic);
  final period = epochBlocks ~/ kVaultPeriodsPerEpoch;
  final periodStart = (lockHeight ~/ period) * period;
  final periodEnd = periodStart + period;
  if (lockHeight == periodStart) return 0;
  // C-811: period 1's opening blocks earn the whole period. Later periods
  // stay pro rata. The boundary lock is already in the snapshot.
  final offset = lockHeight - periodStart;
  final grace = magic == kMagicMainnet ? 1920 : 80;
  if ((lockHeight ~/ period) % kVaultPeriodsPerEpoch == 0 && offset > 0 && offset < grace) {
    return _lockedReturnFloor(bps, period, epochBlocks);
  }
  final day = vaultArrivalDayBlocksFor(magic);
  final rem = lockHeight % day;
  final from = rem == 0 ? lockHeight : lockHeight + (day - rem);
  if (from >= periodEnd) return 0;
  return _lockedReturnFloor(bps, periodEnd - from, epochBlocks);
}

/// The locked return the chain pays this wallet's π leaves for epoch
/// [epoch], in integer units: for each leaf, one stake claim for every
/// period of that epoch whose frozen start root holds the leaf (the first
/// period at or after the block the leaf joins the set, up to the leaf's
/// unlock period; a cutoff lock joins at its earn epoch's first block),
/// each floored on its own, plus the arrival part when the lock was mined
/// in that epoch. Never the single whole-epoch floor: the chain does not pay
/// it (specs/law.md, Reserve; r46f ME46f-2, VS46f-3).
///
/// [locks] names each leaf's mined height and unlock period. Null (no
/// figure) when an input is not known: no book, no rate, no epoch, or a
/// leaf with no mined height (owner rule C-519).
int? lockedReturnForEpochNanos({
  required int epoch,
  required int bps,
  required String magic,
  required Iterable<({int height, int unlock})> locks,
  // The periods the chain has completed (sealed tip ~/ period blocks): with
  // it, only those periods of the epoch are summed ("so far"); a period the
  // tip is inside adds nothing until its last block is sealed.
  int? completedPeriods,
}) {
  if (magic.isEmpty || epoch < 0 || bps < 0) return null;
  if (completedPeriods != null && completedPeriods < 0) return null;
  final claim = stakeClaimNanos(bps: bps, magic: magic);
  if (claim == null) return null;
  final period = vaultEpochBlocksFor(magic) ~/ kVaultPeriodsPerEpoch;
  final first = epoch * kVaultPeriodsPerEpoch;
  final epochEnd = first + kVaultPeriodsPerEpoch;
  final end = completedPeriods != null && completedPeriods < epochEnd ? completedPeriods : epochEnd;
  var sum = 0;
  for (final lock in locks) {
    if (lock.height < 1 || lock.unlock < 0) return null;
    // A cutoff lock joins the set at the first block of its earn epoch
    // (lockTermOf): nothing in the epoch it was mined in, no arrival part,
    // the sixteen periods of the next.
    final term = lockTermOf(lock.height, magic);
    // The root of period P is frozen after block P × period's locks are
    // applied, so a lock in that block is in it ([vaultClaimRead]).
    final firstClaim = (term.activateHeight + period - 1) ~/ period;
    final from = firstClaim > first ? firstClaim : first;
    final to = lock.unlock < end ? lock.unlock : end;
    if (to > from) sum += (to - from) * claim;
    final arrivalPeriod = lock.height ~/ period;
    if (!term.late && arrivalPeriod >= first && arrivalPeriod < end) {
      final part = arrivalPartNanos(lockHeight: lock.height, bps: bps, magic: magic);
      if (part == null) return null;
      sum += part;
    }
  }
  return sum;
}

/// The mined height and unlock period of each of this wallet's π leaves, for
/// [lockedReturnForEpochNanos]. Null when a lock row has no mined height yet:
/// what the chain pays it is then not known, and no figure is shown.
List<({int height, int unlock})>? lockedReturnLocks(ShearLedger ledger) {
  final out = <({int height, int unlock})>[];
  for (final n in ledger.notes) {
    if ((n['kind'] ?? '').toString() != 'lock') continue;
    // A malformed lock row is never signed or claimed for ([vaultClaimLocks]).
    if (!isWellFormedLockRow(n)) continue;
    final height = n['height'];
    final unlock = n['unlock'];
    if (height is! int || height < 1 || unlock is! int) return null;
    out.add((height: height, unlock: unlock));
  }
  return out;
}

String reserveLocalDateTime(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
  String p(int n) => n.toString().padLeft(2, '0');
  return '${d.year}-${p(d.month)}-${p(d.day)} ${p(d.hour)}:${p(d.minute)}';
}

class ReserveRewards {
  const ReserveRewards({
    required this.accrued,
    required this.projected,
    required this.staked,
    required this.idle,
    required this.oracleBps,
    required this.elapsedMs,
  });
  /// The locked return the chain pays this wallet's leaves for the periods
  /// of the epoch completed so far ([lockedReturnForEpochNanos] with the
  /// sealed tip's completed periods); null while an input is not known.
  /// Never a time share of a whole-epoch floor, never a node's figure
  /// (owner rule C-519).
  final int? accrued;
  /// The locked return the chain pays this wallet's leaves for the epoch
  /// ([lockedReturnForEpochNanos]); null while an input is not known.
  final int? projected;
  final int staked;
  final int idle;
  final int oracleBps;
  final int elapsedMs;
}

const String kPortalBlindTag = 'shear-portal-r-v1';
const String kPortalIdTag = 'shear-portal-id-v1';
const String kPortalSpendTag = 'shear-portal-spend-v1';

Uint8List portalIndexBytes(int lockIndex) {
  final b = Uint8List(4);
  final n = lockIndex < 0 ? 0 : lockIndex;
  b[0] = n & 0xff;
  b[1] = (n >> 8) & 0xff;
  b[2] = (n >> 16) & 0xff;
  b[3] = (n >> 24) & 0xff;
  return b;
}

/// r = H(tag, spendSeed, lockIndex). One portal per lock.
Uint8List? portalBlindFromSeed(Uint8List spendSeed, [int lockIndex = 0]) {
  if (spendSeed.length != 32) return null;
  return Uint8List.fromList(sha256.convert(<int>[
    ...utf8.encode(kPortalBlindTag),
    ...spendSeed,
    ...portalIndexBytes(lockIndex),
  ]).bytes);
}

/// One-time spend seed for this lock. Recovery scans the index.
Uint8List? portalSpendSeed(Uint8List spendSeed, [int lockIndex = 0]) {
  if (spendSeed.length != 32) return null;
  return Uint8List.fromList(sha256.convert(<int>[
    ...utf8.encode(kPortalSpendTag),
    ...spendSeed,
    ...portalIndexBytes(lockIndex),
  ]).bytes);
}

/// One-time payout key. The identity spend key is not the payout.
Uint8List? withdrawPayoutSeed(Uint8List spendSeed, String portalId, List<int> nonce) {
  return withdrawPayoutSeedOf(spendSeed, portalId, nonce);
}

/// One-time key for withdraw change. Domain-separated from the payout seed.
Uint8List? withdrawChangeSeed(Uint8List spendSeed, String portalId, List<int> nonce) {
  return withdrawChangeSeedOf(spendSeed, portalId, nonce);
}

/// dest20 the wallet can spend. Re-derived from the seed, the portal, and the nonce.
Uint8List? withdrawPayoutDest20(Uint8List spendSeed, String portalId, List<int> nonce) {
  final one = withdrawPayoutSeed(spendSeed, portalId, nonce);
  if (one == null) return null;
  return destCommitFromSpendPub(ed25519PublicFromSeed(one));
}

/// True when this note pays the one-time dest the seed can spend.
bool recognisesWithdrawPayout(Map<String, dynamic> note, Uint8List spendSeed, String portalId, List<int> nonce) {
  final want = withdrawPayoutDest20(spendSeed, portalId, nonce);
  final got = note['dest20'];
  if (want == null || got is! List<int> || got.length < 20) return false;
  for (var i = 0; i < 20; i++) {
    if (got[i] != want[i]) return false;
  }
  return true;
}

/// Fresh subaddress dest20. Not the identity address and not the height-0 vault dest.
Uint8List? portalDest20FromSeed(Uint8List spendSeed, [int lockIndex = 0]) {
  final one = portalSpendSeed(spendSeed, lockIndex);
  if (one == null) return null;
  return destCommitFromSpendPub(ed25519PublicFromSeed(one));
}

/// Every portal this seed opens, in lock-index order.
List<Map<String, Object>> portalsFromSeed(Uint8List spendSeed, int count) {
  final out = <Map<String, Object>>[];
  for (var i = 0; i < count; i++) {
    final dest20 = portalDest20FromSeed(spendSeed, i);
    final blind = portalBlindFromSeed(spendSeed, i);
    if (dest20 == null || blind == null) break;
    final id = portalIdFromDest20(dest20, blind);
    if (id == null) break;
    out.add(<String, Object>{'lockIndex': i, 'dest20': dest20, 'portalId': id});
  }
  return out;
}

/// portalId = H(tag, dest20). r is not an input. A peer recomputes this.
String? portalIdFromDest20(List<int> dest20, [List<int>? r]) {
  r;
  if (dest20.length < 20) return null;
  final d20 = dest20.length == 20 ? dest20 : dest20.sublist(0, 20);
  return sha256.convert(<int>[...utf8.encode(kPortalIdTag), ...d20]).toString();
}

/// Address hash. Not the consensus portal id. A compact lock carries [portalIdFromDest20].
String portalIdFromDest(String dest) {
  return sha256.convert(utf8.encode('shear-portal-v1') + utf8.encode(dest)).toString();
}

/// Lock and withdraw rows this book already holds for [dest].
/// A row counts only when its `to` is this vault. An empty `to` is not
/// given to every vault the list is asked for.
/// A confirmed withdraw counts with or without a height. The posted withdraw
/// has no height; once its lock is mined, dropping the withdraw would put
/// that stake back. An unconfirmed withdraw does not count. An unconfirmed
/// lock counts when a confirmed withdraw later in the book released it.
/// A lock that appears after that withdraw is a new leaf and does not count
/// until it confirms. With no confirmed withdraw before it, an unconfirmed
/// lock counts: a pool (a public host gives no height) can lag the lock that
/// was just signed, and that principal is still this portal's.
List<Map<String, dynamic>> reserveLockRowsOf(ShearLedger ledger, String dest) {
  final pid = portalIdFromDest(dest);
  bool same(ShearTx t) {
    if (t.kind != 'lock' && t.kind != 'withdraw') return false;
    // A row whose units are not known names no principal.
    final units = t.units;
    if (units == null || units <= BigInt.zero) return false;
    final to = t.to;
    return to == dest || portalIdFromDest(to) == pid;
  }

  final txs = ledger.transactions.toList();
  final releasedBefore = List<bool>.filled(txs.length, false);
  var laterWithdraw = false;
  for (var i = txs.length - 1; i >= 0; i--) {
    releasedBefore[i] = laterWithdraw;
    final t = txs[i];
    if (same(t) && t.kind == 'withdraw' && t.confirmed) laterWithdraw = true;
  }
  final afterWithdraw = List<bool>.filled(txs.length, false);
  var priorWithdraw = false;
  for (var i = 0; i < txs.length; i++) {
    afterWithdraw[i] = priorWithdraw;
    final t = txs[i];
    if (same(t) && t.kind == 'withdraw' && t.confirmed) priorWithdraw = true;
  }

  final rows = <Map<String, dynamic>>[];
  for (var i = 0; i < txs.length; i++) {
    final t = txs[i];
    if (!same(t)) continue;
    if (t.kind == 'withdraw') {
      if (!t.confirmed) continue;
    } else if (!t.confirmed && !releasedBefore[i] && afterWithdraw[i]) {
      // A lock after the withdraw is a new leaf. It is not held until it
      // confirms. A lock before the withdraw was released by it, so it stays
      // in the net while that lock is unconfirmed. Dropping it would let the
      // withdraw cancel a different leaf that is still mined.
      continue;
    }
    rows.add({
      'id': t.id,
      'kind': t.kind,
      'portalId': pid,
      'dest': t.to,
      'nanos': t.units!.toInt(),
    });
  }
  return rows;
}

class ReserveDepositRow {
  ReserveDepositRow({required this.nanos, required this.atMs, this.txid});
  final int nanos;
  final int atMs;
  final String? txid;
}

class ReserveEpochRow {
  ReserveEpochRow({required this.epoch, required this.startMs, required this.endMs});
  final int epoch;
  final int startMs;
  final int endMs;
}

class ReservePortal {
  ReservePortal({this.staked = 0, this.idle = 0, this.vote, this.joined = false, this.payout, this.voteEpoch = 0});
  int staked;
  int idle;
  String? vote;
  bool joined;
  int voteEpoch;

  /// The fee notes (commit hex) of this wallet's own posted vote for
  /// [voteEpoch] ([noteOwnPostedVote]); empty for a vote read from the chain.
  List<String> voteFees = <String>[];
  final Map<int, int> voteSeqByLock = <int, int>{};
  String? payout;
  int? remoteAccrued;
  /// Seed-derived lock. A restored wallet rebuilds the blind from these.
  int lockIndex = 0;
  int lockRemainMs = 0;
  int lockAmount = 0;
  int lockEpoch = 0;
  final List<ReserveDepositRow> deposits = [];
  int get nanos => staked + idle;
  bool get canVote => nanos >= kPiSheNanos;
  int get remainingToVoteNanos => nanos >= kPiSheNanos ? 0 : kPiSheNanos - nanos;

  /// Sequence already posted for [lockIndex] in [epoch]. A portal vote with
  /// no per-lock record is sequence 1. No vote yet is 0.
  int postedVoteSeq(int lockIndex, {required int epoch}) {
    final known = voteSeqByLock[lockIndex];
    if (known != null) return known;
    if (vote != null && voteEpoch == epoch) return 1;
    return 0;
  }

  /// Next revision, 1 through 8. Null when this lock is already at 8.
  int? nextVoteSeq(int lockIndex, {required int epoch}) {
    final n = postedVoteSeq(lockIndex, epoch: epoch) + 1;
    if (n < 1 || n > 8) return null;
    return n;
  }

  void rememberVoteSeq(int lockIndex, int seq) {
    if (lockIndex < 0 || seq < 1 || seq > 8) return;
    voteSeqByLock[lockIndex] = seq;
  }

  /// A posted vote can still move while some lock is under sequence 8.
  bool voteRevisionOpen(int epoch) {
    if (vote == null || voteEpoch != epoch) return true;
    if (voteSeqByLock.isEmpty) return true;
    return voteSeqByLock.values.any((s) => s < 8);
  }

  void clearVoteSeq() => voteSeqByLock.clear();

  Map<String, int> voteSeqExport() => <String, int>{
        for (final e in voteSeqByLock.entries) '${e.key}': e.value,
      };

  void readVoteSeq(Object? raw) {
    if (raw is! Map) return;
    voteSeqByLock.clear();
    raw.forEach((key, value) {
      final idx = key is int ? key : int.tryParse(key.toString());
      final seq = value is int ? value : (value is num ? value.toInt() : null);
      if (idx == null || seq == null || idx < 0 || seq < 1 || seq > 8) return;
      voteSeqByLock[idx] = seq;
    });
  }
}

class ShearReserve {
  int epochStartMs = 0;
  int currentEpoch = 0;

  /// The book this wallet's chain runs (ShearLedger.bookMagic), bound by a
  /// node read ([applyRemotePortal]). The epoch and cutoff lengths follow it
  /// (C-881: a regtest epoch is 64 blocks, its cutoff 16).
  String book = kBookMagic;
  int get epochMs => vaultEpochMsFor(book);
  int get joinCutoffMs => stakeCutoffBlocksFor(book) * kVaultBlockMs;

  /// A chain read has named the epoch index together with its clock. Epoch 0
  /// is a real epoch (owner ruling 16 Nov 2026: day 0 to day 4 on testnet,
  /// day 0 to day 150 on mainnet); unknown means not read, never "0". An
  /// index of 1 or more only comes from a read or a local join, so this flag is
  /// what tells a read epoch 0 from no read.
  bool epochRead = false;

  /// The chain epoch from genesis and its start, as the last read named them
  /// (publicVaultView chainEpoch, chainEpochStartMs). Consensus checks a
  /// lock's epoch and unlock against this epoch (lockUnlockOf), not the
  /// vault's own, which can lag one epoch while its bonus is not enacted.
  int? chainEpoch;
  int? chainEpochStartMs;

  /// A local join moved the vault clock to the local time, off the
  /// chain's epoch grid (WH r12 P2-W12-1); a full node read clears it. Such a
  /// clock is not signed (lockClockAt) and not saved as a read.
  bool clockMovedLocally = false;

  /// The epoch a lock made at [nowMs] signs, and its unlock: the chain epoch
  /// when a read named it, else the vault's known epoch, else null (the lock
  /// waits for sync). Consensus counts the chain epoch from the clock at the
  /// lock (lockUnlockOf), so whole epochs since the read's start are counted
  /// on (WH r10 P3-3): a read from before a boundary never signs an ended
  /// epoch.
  ({int epoch, int startMs, int unlockAtMs})? lockClockAt(int nowMs) {
    int? epoch;
    int? start;
    final ce = chainEpoch;
    final cs = chainEpochStartMs;
    if (ce != null && ce >= 0 && cs != null && cs > 0) {
      epoch = ce;
      start = cs;
    } else if (epochKnown && !clockMovedLocally) {
      epoch = currentEpoch;
      start = epochStartMs;
    }
    if (epoch == null || start == null) return null;
    final span = epochMs;
    if (nowMs >= start + span) {
      final ahead = (nowMs - start) ~/ span;
      epoch += ahead;
      start += ahead * span;
    }
    return (epoch: epoch, startMs: start, unlockAtMs: start + span);
  }
  bool bonusEnacted = false;
  int liveHashBonusNanos = 1;
  int totalLockedNanos = 0;
  int oracleBps = kReserveOracleDefaultBps;
  int oracleObservedAtMs = 0;
  final List<ReserveEpochRow> epochs = [];
  final Map<String, ReservePortal> portals = {};
  int votesIncrease = 0;
  int votesDecrease = 0;
  int votesHold = 0;
  int epochBps = kReserveOracleDefaultBps;
  int enactedUp = 0;
  int enactedDown = 0;
  int enactedHold = 0;
  int enactedDelta = 0;
  int enactedLiveBonus = 1;
  int enactedAtMs = 0;
  int feeBankNanos = 0;
  int mintBankNanos = 0;
  int totalStakedNanos = 0;
  int totalIdleNanos = 0;
  int totalAccruedNanos = 0;
  int totalClaimableNanos = 0;

  ReservePortal portal(String dest) {
    final id = portalIdFromDest(dest);
    return portals.putIfAbsent(id, ReservePortal.new);
  }

  int remainingMs(int nowMs) {
    if (epochStartMs == 0) return 0;
    if (bonusEnacted) return epochMs;
    final end = epochStartMs + epochMs;
    final left = end - nowMs;
    return left < 0 ? 0 : left;
  }

  bool canJoin(int nowMs) {
    if (epochStartMs == 0) return true;
    return remainingMs(nowMs) >= joinCutoffMs;
  }

  bool cutoffDisclaimer(int nowMs) {
    if (epochStartMs == 0) return false;
    return remainingMs(nowMs) < joinCutoffMs;
  }

  int elapsedMs(int nowMs) {
    if (epochStartMs == 0) return 0;
    final e = nowMs - epochStartMs;
    if (e <= 0) return 0;
    return e > epochMs ? epochMs : e;
  }

  bool epochIsOver(int nowMs) =>
      epochKnown && nowMs >= epochStartMs + epochMs;

  void _recordEpoch(int startMs) {
    if (currentEpoch < 1 && !epochRead) return;
    if (epochs.any((e) => e.epoch == currentEpoch)) return;
    epochs.add(ReserveEpochRow(
      epoch: currentEpoch,
      startMs: startMs,
      endMs: startMs + epochMs,
    ));
  }

  List<ReserveEpochRow> get uniqueEpochs {
    final seen = <int>{};
    return [for (final e in epochs) if (seen.add(e.epoch)) e];
  }

  int _freezeEpochBps(int nowMs) {
    final prev = epochBps >= 0 ? epochBps : kReserveOracleDefaultBps;
    if (oracleObservedAtMs <= 0 || (nowMs > 0 && nowMs - oracleObservedAtMs > kStaleObserveMs)) {
      return prev;
    }
    var next = oracleBps;
    if (next < 0) next = 0;
    return next;
  }

  void _beginEpoch(int nowMs) {
    epochStartMs = nowMs;
    clockMovedLocally = true;
    bonusEnacted = false;
    epochBps = _freezeEpochBps(nowMs);
    _recordEpoch(nowMs);
  }

  /// The chain epoch index and its clock have both been read (epoch 0 too).
  bool get epochKnown => epochStartMs > 0 && (currentEpoch >= 1 || epochRead);

  /// [ledger] is the wallet whose π leaves the projected figure is for: its
  /// book ([ShearLedger.bookMagic]) and each leaf's mined height. With no
  /// ledger, an unknown epoch, an unmined leaf, or a stake the wallet's mined
  /// leaves do not cover, there is no projected figure (null), never a guess
  /// (owner rule C-519).
  ReserveRewards rewards(String dest, int nowMs, {ShearLedger? ledger}) {
    final p = portal(dest);
    if (!epochKnown) {
      return ReserveRewards(
        accrued: null,
        projected: null,
        staked: p.staked,
        idle: p.idle,
        oracleBps: epochBps,
        elapsedMs: 0,
      );
    }
    final elapsed = elapsedMs(nowMs);
    final locks = ledger == null ? null : lockedReturnLocks(ledger);
    final covered = locks != null && locks.length * kPiSheNanos >= p.staked;
    final tip = ledger?.sealedHeight ?? 0;
    return ReserveRewards(
      accrued: ledger == null || locks == null || !covered || tip < 1
          ? null
          : lockedReturnForEpochNanos(
              epoch: currentEpoch,
              bps: epochBps,
              magic: ledger.bookMagic,
              locks: locks,
              completedPeriods: tip ~/ (vaultEpochBlocksFor(ledger.bookMagic) ~/ kVaultPeriodsPerEpoch),
            ),
      projected: ledger == null || locks == null || !covered
          ? null
          : lockedReturnForEpochNanos(
              epoch: currentEpoch,
              bps: epochBps,
              magic: ledger.bookMagic,
              locks: locks,
            ),
      staked: p.staked,
      idle: p.idle,
      oracleBps: epochBps,
      elapsedMs: elapsed,
    );
  }

  /// Restore this wallet's portal from shewall.bin / session. Node sync may overlay.
  void applyLocalSnapshot(Map<String, dynamic> json) {
    final dest = json['dest']?.toString() ?? '';
    if (dest.isEmpty) return;
    applyRemotePortal(dest, json);
    final p = portal(dest);
    p.joined = json['joined'] == true || p.nanos >= kPiSheNanos;
    if (json['vote'] != null) p.vote = json['vote'].toString();
    p.voteEpoch = (json['voteEpoch'] as num?)?.toInt() ?? p.voteEpoch;
    final fees = json['voteFees'];
    if (fees is List) p.voteFees = <String>[for (final f in fees) f.toString().toLowerCase()];
    p.readVoteSeq(json['voteSeqByLock']);
  }

  /// Cold unlock, shewall import, and the CLI. The pane shows the saved
  /// portal until a live read. W26 (Supply P3-1): history rows never write
  /// the hold.
  /// X1 (Supply round-4 P2-1): the hold is only the part of the saved stake
  /// the pool may still count. The stake is this wallet's lock notes
  /// (ownPortalFigures), and a vault lock note is already out of the send
  /// pool, so the stake those notes cover is not peeled twice. The idle is
  /// withdraw and roll notes, which are Spendable coins: never held. A vault
  /// read sets the stake from the same lock notes, so the first figure after
  /// a restore is the figure after that read, in the GUI and in every CLI
  /// reserve plan.
  void installRemembered(ShearLedger ledger, Map<String, dynamic> snapshot) {
    final snap = Map<String, dynamic>.from(snapshot);
    if (ledger.bookMagic.isNotEmpty) book = ledger.bookMagic;
    applyLocalSnapshot(snap);
    final bound = snap['dest']?.toString() ?? '';
    ledger.bindSnapshotStakeHold(bound, bound.isEmpty ? 0 : portal(bound).staked);
  }

  /// Absolute principal. A second apply of the same credit does not add.
  void _assignPrincipal(ReservePortal p, int principal) {
    if (principal < 0) principal = 0;
    if (p.nanos == principal) return;
    p.staked = principal;
    p.idle = 0;
  }

  /// Chain lock/withdraw rows for this portal only. Ids are applied once.
  /// A thin remote map must not turn the two 10 SHE locks into a 40 SHE vault:
  /// the replay is their net, and it cannot exceed program [totalLockedNanos].
  ({int net, bool withdraw, bool lock})? _replayLockPrincipal(String dest, Map<String, dynamic> json) {
    final pid = portalIdFromDest(dest);
    return netReserveRows(
      dest,
      json['locks'] ?? json['lockRows'],
      portalId: pid,
      totalLockedNanos: (json['totalLockedNanos'] as num?)?.round(),
      samePortal: (rowDest) => portalIdFromDest(rowDest) == pid,
    );
  }

  /// Principal the snapshot names for this portal. Network totalLockedNanos
  /// with no portal id is not this wallet's stake.
  int? _attributedPrincipal(String dest, Map<String, dynamic> json) {
    final pid = portalIdFromDest(dest);
    final named = (json['portalId'] ?? '').toString().toLowerCase();
    final namedDest = (json['dest'] ?? '').toString();
    if (named != pid && namedDest != dest) return null;
    final flagged = json['credited'] == true || json['attributed'] == true;
    final explicit = json['attributedNanos'] ?? json['principalNanos'];
    if (explicit is num) {
      final n = explicit.round();
      if (n > 0 && (flagged || json.containsKey('attributedNanos') || json.containsKey('principalNanos'))) {
        return n;
      }
    }
    if (!flagged) return null;
    final locked = (json['totalLockedNanos'] as num?)?.round() ?? 0;
    if (locked > 0) return locked;
    return null;
  }

  /// Node Join/Reserve VAULT read. Not a public vortice.
  ///
  /// A remote staked=0 idle=0 clears a portal that has no credit. It does not
  /// erase principal the snapshot attributes to this vault dest / portalId,
  /// or that this portal's own chain locks replay on a thin map.
  void applyRemotePortal(String dest, Map<String, dynamic> json, {bool lockNotice = false, String? book}) {
    // The read is the chain's: its epoch grid is the wallet book's.
    if (book != null && book.isNotEmpty) this.book = book;
    final p = portal(dest);
    final keepStaked = p.staked;
    final keepIdle = p.idle;
    final hasStaked = json['staked'] is num;
    final hasIdle = json['idle'] is num;
    ({int net, bool withdraw, bool lock})? replay = null;
    if (hasStaked || hasIdle) {
      final remoteStaked = hasStaked ? (json['staked'] as num).round() : p.staked;
      final remoteIdle = hasIdle ? (json['idle'] as num).round() : p.idle;
      replay = _replayLockPrincipal(dest, json);
      // A withdraw nets a stale stake only when this list also counted a lock.
      // A lone withdraw is not that stake: a newer principal, or interest with
      // no lock row, stays held.
      if (remoteStaked + remoteIdle > 0 &&
          (replay == null || !replay.withdraw || !replay.lock)) {
        p.staked = remoteStaked;
        p.idle = remoteIdle;
      } else {
        final attributed = _attributedPrincipal(dest, json);
        if (replay != null) {
          if (replay.net > 0) {
            _assignPrincipal(p, replay.net);
          } else {
            p.staked = 0;
            p.idle = 0;
          }
        } else if (attributed != null && attributed > 0) {
          _assignPrincipal(p, attributed);
        } else {
          p.staked = 0;
          p.idle = 0;
        }
      }
    }
    if (lockNotice) {
      final netted = replay != null && replay.withdraw && replay.lock;
      if (!netted) {
        if (p.staked < keepStaked) p.staked = keepStaked;
        if (p.idle < keepIdle) p.idle = keepIdle;
      }
    }
    if (json['joined'] == true || p.nanos >= kPiSheNanos) p.joined = true;
    feeBankNanos = (json['feeBankNanos'] as num?)?.toInt() ?? feeBankNanos;
    mintBankNanos = (json['mintBankNanos'] as num?)?.toInt() ?? mintBankNanos;
    totalStakedNanos = (json['totalStakedNanos'] as num?)?.toInt() ?? totalStakedNanos;
    totalIdleNanos = (json['totalIdleNanos'] as num?)?.toInt() ?? totalIdleNanos;
    totalAccruedNanos = (json['totalAccruedNanos'] as num?)?.toInt() ?? totalAccruedNanos;
    totalClaimableNanos = (json['totalClaimableNanos'] as num?)?.toInt() ?? totalClaimableNanos;
    final locked = (json['totalLockedNanos'] as num?)?.toInt();
    if (locked != null && locked >= 0) totalLockedNanos = locked;
    if (json['vote'] != null && json['vote'].toString().isNotEmpty) {
      p.vote = json['vote'].toString();
      p.voteEpoch = (json['voteEpoch'] as num?)?.toInt() ?? currentEpoch;
    }
    final votes = json['votes'];
    if (votes is Map) {
      votesIncrease = (votes['increase'] as num?)?.toInt() ?? 0;
      votesDecrease = (votes['decrease'] as num?)?.toInt() ?? 0;
      votesHold = (votes['hold'] as num?)?.toInt() ?? 0;
    }
    final freeze = (json['epochBps'] as num?)?.toInt();
    if (freeze != null && freeze >= 0) epochBps = freeze;
    enactedUp = (json['enactedUp'] as num?)?.toInt() ?? enactedUp;
    enactedDown = (json['enactedDown'] as num?)?.toInt() ?? enactedDown;
    enactedHold = (json['enactedHold'] as num?)?.toInt() ?? enactedHold;
    enactedDelta = (json['enactedDelta'] as num?)?.toInt() ?? enactedDelta;
    enactedLiveBonus = (json['enactedLiveBonus'] as num?)?.toInt() ?? enactedLiveBonus;
    enactedAtMs = (json['enactedAtMs'] as num?)?.toInt() ?? enactedAtMs;
    final bonus = (json['liveHashBonusNanos'] as num?)?.toInt();
    if (bonus != null && bonus >= 0) liveHashBonusNanos = bonus;
    if (json['bonusEnacted'] == true) bonusEnacted = true;
    if (json['bonusEnacted'] == false) bonusEnacted = false;
    var epochN = (json['currentEpoch'] as num?)?.toInt();
    var epoch = (json['epochStartMs'] as num?)?.toInt();
    // Before the first qualifying deposit opens the vault its own clock is
    // 0; the read then names the chain epoch from genesis (chainEpoch,
    // chainEpochStartMs), the epoch the Reserve contract signs a lock against.
    // An opened vault's own epoch wins.
    final chainN = (json['chainEpoch'] as num?)?.toInt();
    final chainStart = (json['chainEpochStartMs'] as num?)?.toInt();
    if (chainN != null && chainN >= 0 && chainStart != null && chainStart > 0 &&
        (chainEpoch == null || chainN >= chainEpoch!)) {
      chainEpoch = chainN;
      chainEpochStartMs = chainStart;
    }
    if ((epoch == null || epoch <= 0) && chainN != null && chainN >= 0 && chainStart != null && chainStart > 0) {
      epochN = chainN;
      epoch = chainStart;
    }
    // Reward figures come only from a read that itself names the epoch.
    // A later read that drops or zeroes those fields keeps the saved epoch
    // and does not replace accrued or claimable.
    // A read names the epoch when it carries the index (0 included) and a
    // real clock. A known epoch never moves backwards: not to a lower index,
    // and not to an older clock for the same index.
    final readKnowsEpoch = epochN != null && epochN >= 0 && epoch != null && epoch > 0 &&
        // A lower epoch never replaces a known one. The same epoch with an
        // earlier start replaces a locally moved clock (a join at the local
        // time, off the chain's grid; WH r13), not a read one (r14).
        !(epochKnown && (epochN < currentEpoch || (!clockMovedLocally && epochN == currentEpoch && epoch < epochStartMs)));
    if (readKnowsEpoch) {
      final learning = !epochKnown;
      currentEpoch = epochN;
      epochStartMs = epoch;
      epochRead = true;
      clockMovedLocally = false;
      if (learning && freeze == null) epochBps = _freezeEpochBps(epoch);
      _recordEpoch(epoch);
    } else {
      // A partial read (an index or a clock alone) is noted as before, only
      // ever forwards once the epoch is known; on its own it never makes
      // epoch 0 known.
      if (epochN != null && epochN > 0 && (!epochKnown || epochN > currentEpoch)) currentEpoch = epochN;
      if (epoch != null && epoch > 0 && (!epochKnown || epoch > epochStartMs)) epochStartMs = epoch;
    }
    if (readKnowsEpoch) {
      p.remoteAccrued = (json['accrued'] as num?)?.toInt();
    } else {
      p.remoteAccrued = null;
    }
    final bps = (json['oracleBps'] as num?)?.toInt();
    if (bps != null && bps >= 0) oracleBps = bps;
  }

  String? observeRate({required int annualBps, required int nowMs}) {
    if (annualBps < 0 || annualBps > 10000) return 'bad_rate';
    oracleBps = annualBps;
    oracleObservedAtMs = nowMs;
    return null;
  }

  String? deposit({required String dest, required int nanos, required int nowMs, String? payout, int? lockIndex}) {
    if (!isDestAddress(dest) || isShearAddress(dest)) return 'bad_dest';
    final n = nanos;
    if (n <= 0) return 'bad_amount';
    final p = portal(dest);
    if (payout != null && isDestAddress(payout) && !isShearAddress(payout)) {
      p.payout = payout;
    }
    if (epochStartMs != 0 && !bonusEnacted && remainingMs(nowMs) == 0) {
      return 'need_enact';
    }
    if (canJoin(nowMs)) {
      p.staked += n;
    } else {
      p.idle += n;
    }
    totalLockedNanos += n;
    // A lock epoch is the chain's. An unsynced clock is not epoch 0 and opens no claim.
    if (p.lockAmount == 0 && epochKnown) {
      p.lockAmount = n;
      p.lockEpoch = currentEpoch;
      final remain = remainingMs(nowMs);
      p.lockRemainMs = remain > 0 ? remain : epochMs;
    }
    if (lockIndex != null && lockIndex >= 0) p.lockIndex = lockIndex;
    else if (p.lockAmount == n) p.lockIndex = 0;
    p.deposits.add(ReserveDepositRow(nanos: n, atMs: nowMs));
    if (!p.joined && p.nanos >= kPiSheNanos) {
      p.joined = true;
      if (bonusEnacted && epochKnown) {
        currentEpoch += 1;
        votesIncrease = 0;
        votesDecrease = 0;
        votesHold = 0;
        _beginEpoch(nowMs);
      }
    }
    return null;
  }

  String? vote({required String dest, required String choice, required int nowMs}) {
    nowMs;
    final p = portal(dest);
    if (!p.canVote) return 'not_voter';
    if (!epochKnown || bonusEnacted) return 'not_voter';
    if (choice != kVoteIncrease && choice != kVoteDecrease && choice != kVoteHold) {
      return 'bad_vote';
    }
    final first = p.vote == null || p.voteEpoch != currentEpoch;
    if (!first) return 'vote_locked';
    p.vote = choice;
    p.voteEpoch = currentEpoch;
    if (choice == kVoteIncrease) votesIncrease++;
    if (choice == kVoteDecrease) votesDecrease++;
    if (choice == kVoteHold) votesHold++;
    return null;
  }

  /// The finished epoch's vote, enacted once by the book's own rule.
  void _enactFinishedEpoch(int nowMs) {
    if (bonusEnacted) return;
    final up = votesIncrease, down = votesDecrease, hold = votesHold;
    final m = [up, down, hold].reduce((a, b) => a > b ? a : b);
    var winners = 0;
    var delta = 0;
    if (m > 0 && up == m) { winners++; delta = 1; }
    if (m > 0 && down == m) { winners++; delta = -1; }
    if (m > 0 && hold == m) { winners++; delta = 0; }
    if (winners == 1 && delta > 0) liveHashBonusNanos += 1;
    if (winners == 1 && delta < 0) {
      if (liveHashBonusNanos <= 1) {
        delta = 0;
      } else {
        liveHashBonusNanos -= 1;
      }
    }
    bonusEnacted = true;
    enactedUp = up;
    enactedDown = down;
    enactedHold = hold;
    enactedDelta = winners == 1 ? delta : 0;
    enactedLiveBonus = liveHashBonusNanos;
    enactedAtMs = nowMs;
  }

  /// r9 T1 (CA P3-1, Supply P3-A): the node took a withdraw of this portal.
  /// A withdraw pays the principal only (crypto/reserve_vault.js
  /// withdrawPaysInterest); the reward stays for the ZK claim. So the book
  /// enacts a finished epoch's vote by its own rule, the principal leaves
  /// the portal: nothing here models a reward.
  void settlePostedWithdraw({required String dest, required int nowMs}) {
    if (epochKnown && nowMs >= epochStartMs + epochMs) _enactFinishedEpoch(nowMs);
    dropPortalPrincipal(dest);
  }

  /// r9 T2 (VS P3-2, CA P3-2, Supply P3-B): the node took a reward claim of
  /// [rewardNanos]. A claim pays that reward only: the principal stays
  /// locked. The wallet keeps no claimable figure (Y4): the chain plan
  /// (vaultClaimPlan) names what is due.
  Map<String, int> settlePostedClaim({required String dest, required int rewardNanos}) {
    final reward = rewardNanos > 0 ? rewardNanos : 0;
    return {'principal': 0, 'reward': reward, 'payout': reward};
  }

  /// U2: a withdraw took this portal's principal off the vault: the
  /// program total drops by it and the portal holds nothing, with its vote.
  void dropPortalPrincipal(String dest) {
    final p = portal(dest);
    final principal = p.staked + p.idle;
    if (principal <= 0) return;
    totalLockedNanos -= principal;
    if (p.vote == kVoteIncrease) votesIncrease--;
    if (p.vote == kVoteDecrease) votesDecrease--;
    if (p.vote == kVoteHold) votesHold--;
    p.staked = 0;
    p.idle = 0;
    p.joined = false;
    p.vote = null;
    p.payout = null;
  }

  Map<String, dynamic> publicView(int nowMs) => {
        'epochStartMs': epochStartMs,
        'remainingMs': epochStartMs > 0 ? remainingMs(nowMs) : 'pending',
        'totalLockedNanos': totalLockedNanos,
        'votesIncrease': bonusEnacted ? enactedUp : votesIncrease,
        'votesDecrease': bonusEnacted ? enactedDown : votesDecrease,
        'votesHold': bonusEnacted ? enactedHold : votesHold,
        'oracleBps': oracleBps,
        'epochBps': epochBps,
        'liveHashBonusNanos': liveHashBonusNanos,
        'bonusEnacted': bonusEnacted,
        'currentEpoch': (currentEpoch >= 1 || epochKnown) ? currentEpoch : 'pending',
        'enactedUp': enactedUp,
        'enactedDown': enactedDown,
        'enactedHold': enactedHold,
        'enactedDelta': enactedDelta,
        'enactedLiveBonus': enactedLiveBonus,
        'enactedAtMs': enactedAtMs,
      };

  String publicJson(int nowMs) => jsonEncode(publicView(nowMs));
}

class ReserveDepositResult {
  const ReserveDepositResult({required this.posted, required this.remark, this.tx});

  final bool posted;
  final String remark;
  final ShearTx? tx;
}

/// Same local flag the vault Deposit button passes. Production attaches a pool
/// and leaves skip-pool and post-reserve-lock off, so the lock is posted.
bool reserveLockPostsLocal({
  required bool hasPool,
  required bool skipPoolSync,
  required bool postReserveLock,
}) {
  return !hasPool || (skipPoolSync && !postReserveLock);
}

/// Reserve deposit the vault control posts. Funded from verified confirmed
/// coins, including the tx fee.
Future<ReserveDepositResult> postReserveDeposit({
  required ShearLedger ledger,
  required ShearReserve reserve,
  required String restFrame,
  String? paymentCode,
  required String dest,
  required BigInt nanos,
  required int depth,
  Uint8List? spendSeed,
  bool local = true,
  bool publicIpConsent = false,
  // The epoch-end relock: 64-hex commits of the only notes this lock may
  // take ([_postNamedInputsDeposit]). Null: funded from Spendable, as ever.
  List<String>? onlyInputs,
}) async {
  if (nanos <= BigInt.zero || !isDestAddress(dest)) {
    return const ReserveDepositResult(posted: false, remark: 'Enter an amount of at least one π.');
  }
  if (nanos < BigInt.from(kPiSheNanos)) {
    return const ReserveDepositResult(
      posted: false,
      remark: 'A lock is one π. Amounts below π stay spendable.',
    );
  }
  // A lock is exactly one π leaf (ruling 25 Oct): a larger amount is refused
  // here, with the wallet's own sentence, before any note is planned or posted.
  if (nanos != BigInt.from(kPiSheNanos)) {
    return const ReserveDepositResult(posted: false, remark: kErrLockAmount);
  }
  // W20 (WH P2-1): a deposit is a spend. While a send could not be planned
  // (no read this process, a failed read, the scan short of the tip) it plans
  // and posts nothing, and says why as a send does.
  final gate = ledger.spendGateRefusal(nanos);
  if (gate != null) return ReserveDepositResult(posted: false, remark: gate.message);
  if (onlyInputs != null) {
    return _postNamedInputsDeposit(
      ledger: ledger,
      reserve: reserve,
      restFrame: restFrame,
      paymentCode: paymentCode,
      dest: dest,
      nanos: nanos,
      spendSeed: spendSeed,
      local: local,
      publicIpConsent: publicIpConsent,
      onlyInputs: onlyInputs,
    );
  }
  final lockL = builtLockFeeNanos();
  final need = nanos + BigInt.from(lockL) + BigInt.one;
  final painted = ledger.spendableOwnedNanos(restFrame, paymentCode: paymentCode);
  LockFundingPlan shortPlan() => LockFundingPlan(
        sources: const [],
        from: null,
        consolidate: false,
        haveNanos: painted,
        needNanos: need,
      );
  if (painted < need) {
    return ReserveDepositResult(posted: false, remark: lockFundingShortfall(shortPlan()));
  }
  final mark = ledger.markPaintedBook();
  final gap = ledger.fundFromPaintedContinuumNanos(restFrame, paymentCode: paymentCode, needNanos: need);
  if (gap == null) {
    ledger.restorePaintedBook(mark);
    return ReserveDepositResult(posted: false, remark: lockFundingShortfall(shortPlan()));
  }
  final plan = planLockFunding(ledger, restFrame: restFrame, paymentCode: paymentCode, needNanos: need);
  final miss = lockFundingShortfall(plan);
  if (miss.isNotEmpty) {
    ledger.restorePaintedBook(mark);
    return ReserveDepositResult(posted: false, remark: miss);
  }
  try {
    final from = ledger.consolidateSpendableForLock(
      restFrame,
      paymentCode: paymentCode,
      needNanos: need,
      keepHome: true,
    );
    // The chain epoch consensus checks the lock against (WH r9 P2-1).
    final lockClock = reserve.lockClockAt(DateTime.now().millisecondsSinceEpoch);
    if (!local && !publicNodePostAllowed(consent: publicIpConsent)) {
      ledger.restorePaintedBook(mark);
      return const ReserveDepositResult(posted: false, remark: kPublicIpWaitCopy);
    }
    final tx = await ledger.send(
      publicConsent: publicIpConsent,
      from: from,
      to: dest,
      nanos: nanos,
      local: local,
      kind: 'lock',
      programId: kReserveProgram,
      restFrame: restFrame,
      paymentCode: paymentCode,
      spendSeed: spendSeed,
      allowPublicHttp: true,
      paintedCover: gap > BigInt.zero,
      currentEpoch: lockClock?.epoch,
      epochStartMs: lockClock?.startMs,
      lockEpoch: lockClock?.epoch,
      unlockAtMs: lockClock?.unlockAtMs,
    );
    int? lockedAt;
    for (final note in ledger.notes.reversed) {
      if ((note['kind'] ?? '').toString() != 'lock') continue;
      if (note['lockIndex'] is int) {
        lockedAt = note['lockIndex'] as int;
        break;
      }
    }
    final err = reserve.deposit(
      dest: dest,
      nanos: kPiSheNanos,
      nowMs: DateTime.now().millisecondsSinceEpoch,
      payout: from,
      lockIndex: lockedAt,
    );
    if (err != null) {
      // The lock is already on the wire. A local book remark is not a failed post.
      return ReserveDepositResult(posted: true, remark: reserveReasonCopy(err), tx: tx);
    }
    return ReserveDepositResult(posted: true, remark: '', tx: tx);
  } catch (e) {
    ledger.restorePaintedBook(mark);
    return ReserveDepositResult(posted: false, remark: shownFailure(e));
  }
}

/// The epoch-end relock's lock: funded only by the notes [onlyInputs] names.
/// The cover is the free sum of those notes ([ShearLedger.lockFreeNanosOf]),
/// never Spendable. The Spendable funding helpers (painted cover, the
/// funding plan, the consolidate pick) read and choose among Spendable dests,
/// so none of them runs here: the lock is labelled with the home dest, as the
/// consolidate pick does with keepHome, and the ledger pick and pads keep to
/// the named notes. Short of cover: nothing is signed or posted.
Future<ReserveDepositResult> _postNamedInputsDeposit({
  required ShearLedger ledger,
  required ShearReserve reserve,
  required String restFrame,
  String? paymentCode,
  required String dest,
  required BigInt nanos,
  Uint8List? spendSeed,
  required bool local,
  required bool publicIpConsent,
  required List<String> onlyInputs,
}) async {
  final need = nanos + BigInt.from(builtLockFeeNanos()) + BigInt.one;
  final have = ledger.lockFreeNanosOf(onlyInputs);
  if (have < need) {
    return ReserveDepositResult(
      posted: false,
      remark: lockFundingShortfall(LockFundingPlan(
        sources: const [],
        from: null,
        consolidate: false,
        haveNanos: have,
        needNanos: need,
      )),
    );
  }
  if (!local && !publicNodePostAllowed(consent: publicIpConsent)) {
    return const ReserveDepositResult(posted: false, remark: kPublicIpWaitCopy);
  }
  try {
    final from = ledger.homeDest(restFrame, paymentCode: paymentCode);
    // The chain epoch consensus checks the lock against (WH r9 P2-1).
    final lockClock = reserve.lockClockAt(DateTime.now().millisecondsSinceEpoch);
    final tx = await ledger.send(
      publicConsent: publicIpConsent,
      from: from,
      to: dest,
      nanos: nanos,
      local: local,
      kind: 'lock',
      programId: kReserveProgram,
      restFrame: restFrame,
      paymentCode: paymentCode,
      spendSeed: spendSeed,
      allowPublicHttp: true,
      currentEpoch: lockClock?.epoch,
      epochStartMs: lockClock?.startMs,
      lockEpoch: lockClock?.epoch,
      unlockAtMs: lockClock?.unlockAtMs,
      onlyInputs: onlyInputs,
    );
    int? lockedAt;
    for (final note in ledger.notes.reversed) {
      if ((note['kind'] ?? '').toString() != 'lock') continue;
      if (note['lockIndex'] is int) {
        lockedAt = note['lockIndex'] as int;
        break;
      }
    }
    final err = reserve.deposit(
      dest: dest,
      nanos: kPiSheNanos,
      nowMs: DateTime.now().millisecondsSinceEpoch,
      payout: from,
      lockIndex: lockedAt,
    );
    if (err != null) {
      // The lock is already on the wire. A local book remark is not a failed post.
      return ReserveDepositResult(posted: true, remark: reserveReasonCopy(err), tx: tx);
    }
    return ReserveDepositResult(posted: true, remark: '', tx: tx);
  } catch (e) {
    return ReserveDepositResult(posted: false, remark: shownFailure(e));
  }
}

/// Whole pi locks this spendable can fund. Each lock pays its own network fee.
int reserveLockSetsCap({required BigInt spendableNanos, required int depth}) {
  // The seal pays [builtLockFeeNanos] at every mempool depth and refuses a
  // zero change, so one lock consumes the leaf, that fee, and one nano.
  depth;
  final fee = builtLockFeeNanos();
  final unit = BigInt.from(kPiSheNanos) + BigInt.from(fee) + BigInt.one;
  if (unit <= BigInt.zero || spendableNanos < unit) return 0;
  final sets = spendableNanos ~/ unit;
  if (sets > BigInt.from(0x7fffffff)) return 0x7fffffff;
  return sets.toInt();
}


/// Null when [sets] is a whole multiple the spendable cap allows.
String? reserveLockSetsRemark({required int sets, required int cap}) {
  if (sets < 1) return 'Enter a whole multiple of π.';
  if (sets > cap) return 'Spendable covers x$cap, not x$sets.';
  return null;
}

/// One pi leaf per lock transaction. The sum is [sets]. No transaction holds
/// more than 16, and none of the locks are dropped.
List<int> reserveLockBatches(int sets) {
  if (sets < 1) return const [];
  final out = <int>[];
  var left = sets;
  while (left > 0) {
    out.add(1);
    left -= 1;
  }
  return out;
}

int reserveLockConfirmations(ShearLedger ledger, ShearTx tx) {
  final h = tx.height;
  if (h == null || h < 1) return 0;
  return ledger.confirmationsOf(h);
}

/// Null when this dest has no reserve lock, or every lock already has the
/// spendable confirmation floor. Any positive amount counts, including a
/// top-up that is only part of the sum. The least-confirmed lock holds the
/// vote. A sum under π is not this wait.
String? reserveVoteConfirmationWait(ShearLedger ledger, String dest) {
  var worst = 1 << 30;
  var found = false;
  for (final t in ledger.transactions) {
    if (t.kind != 'lock') continue;
    if (t.to.isNotEmpty && t.to != dest) continue;
    if ((t.units ?? BigInt.zero) <= BigInt.zero) continue;
    found = true;
    final c = reserveLockConfirmations(ledger, t);
    if (c < worst) worst = c;
  }
  if (!found) return null;
  if (worst < ShearLedger.spendableConfirmations) return kVoteConfirmWait;
  return null;
}

/// Ineligible while this user's own vault sum is under π. Otherwise the
/// confirmation wait, if any lock of any size is still under the floor.
String? reserveVoteGate(ShearLedger ledger, ShearReserve reserve, String dest) {
  if (reserve.portal(dest).nanos < kPiSheNanos) return kVoteBelowPi;
  return reserveVoteConfirmationWait(ledger, dest);
}

class ReserveVoteResult {
  const ReserveVoteResult({required this.enacted, required this.remark, this.dryRunTx});

  final bool enacted;
  final String remark;

  /// Z5: a dry run signed its leaves and posted none; their ids.
  final String? dryRunTx;
}

/// The ballot close of a census opened at [openHeight] on [book]
/// (crypto/leaf_vote.js voteCloseHeight): one epoch later, mainnet through
/// day 122. A ballot is open while the height is below this.
int? voteCloseHeightOf(int openHeight, {String book = kBookMagic}) {
  if (openHeight < 0) return null;
  if (book.isEmpty) return null;
  return openHeight + voteCloseBlocksFor(book);
}

int? _leafChoice(String choice) {
  if (choice == kVoteIncrease) return 1;
  if (choice == kVoteDecrease) return -1;
  if (choice == kVoteHold) return 0;
  return null;
}

Map<String, dynamic>? _noteByCommit(List<dynamic> notes, String commit) {
  final want = commit.toLowerCase();
  for (final row in notes) {
    if (row is! Map) continue;
    final hex = _commitHex(row['commit']);
    if (hex != null && hex == want) return Map<String, dynamic>.from(row);
  }
  return null;
}

int? _rowNanos(Map<String, dynamic> note) {
  final raw = note['nanos'] ?? note['verifiedNanos'];
  if (raw is int && raw > 0) return raw;
  if (raw is num && raw > 0) return raw.toInt();
  if (raw is String) {
    final n = int.tryParse(raw);
    if (n != null && n > 0) return n;
  }
  return null;
}

Uint8List? _commitHexBytes(String hex) {
  final raw = hex.startsWith('0x') || hex.startsWith('0X') ? hex.substring(2) : hex;
  if (raw.length < 64) return null;
  final out = Uint8List(32);
  for (var i = 0; i < 32; i++) {
    final byte = int.tryParse(raw.substring(i * 2, i * 2 + 2), radix: 16);
    if (byte == null) return null;
    out[i] = byte;
  }
  return out;
}

/// One-time seed for a vote-fee change. The dest20 is this key's commit.
Uint8List? voteChangeSeed(Uint8List spendSeed, List<int> feeCommit) {
  return voteChangeSeedOf(spendSeed, feeCommit);
}

/// Change for a vote fee. A fresh one-time address, not the fee note's dest20.
Uint8List? voteChangeDest20(Uint8List spendSeed, List<int> feeCommit) {
  final one = voteChangeSeed(spendSeed, feeCommit);
  if (one == null) return null;
  return destCommitFromSpendPub(ed25519PublicFromSeed(one));
}

Uint8List? _rowDest20(Map<String, dynamic> note) {
  final raw = note['dest20'];
  if (raw is Uint8List && raw.length == 20) return raw;
  if (raw is List<int> && raw.length == 20) return Uint8List.fromList(raw);
  final addr = note['address'] ?? note['dest'];
  if (addr is String && addr.isNotEmpty) return hash20FromAddress(addr);
  return null;
}

bool _votePostOk(Map<String, dynamic> ack) {
  if (ack['ok'] == false) return false;
  final reason = ack['reason'];
  if (reason != null && reason.toString().isNotEmpty) return false;
  return ack['ok'] == true || ack['id'] != null || ack['txid'] != null;
}

void _notePostRefusal(ShearLedger ledger, Map<String, dynamic> ack) {
  final reason = (ack['reason'] ?? '').toString().trim();
  ledger.noteReserveRemark(
    reason.isEmpty ? 'The node refused that post.' : reserveReasonCopy(reason),
  );
}

/// One leaf vote per planned height. The open and close come from the census
/// the wallet already synced. A missing census fails closed. Each vote carries
/// a real vote proof, a fresh fee-note spend, and the allowlisted admit fields.
/// There is no portal vote.
Future<ReserveVoteResult> castPlannedLeafVotes({
  required ShearLedger ledger,
  required ShearReserve reserve,
  required String planDir,
  required String dest,
  required String choice,
  required String restFrame,
  String? paymentCode,
  Uint8List? spendSeed,
  bool local = true,
  bool publicIpConsent = false,
  int? nowMs,
  bool dryRun = false,
}) async {
  nowMs;
  ledger.refuseViewOnlySpend();
  if (!local && !publicNodePostAllowed(consent: publicIpConsent)) {
    return const ReserveVoteResult(enacted: false, remark: kPublicIpWaitCopy);
  }
  final gate = reserveVoteGate(ledger, reserve, dest);
  if (gate != null) return ReserveVoteResult(enacted: false, remark: gate);
  final staked = reserve.portal(dest).nanos ~/ kPiSheNanos;
  if (staked < 1) return ReserveVoteResult(enacted: false, remark: kVoteBelowPi);
  // A cutoff lock of this epoch is a lock of the next one (lockTermOf): no
  // snapshot of this epoch holds it, so it does not vote here.
  final allLocks = reserveLockLeaves(ledger.pickableNotes);
  final voting = allLocks == null ? null : leavesVotingIn(allLocks, reserve.currentEpoch);
  final count = voting != null && voting.length < staked ? voting.length : staked;
  if (count < 1) return ReserveVoteResult(enacted: false, remark: voteFailCopy(StateError('not_voter')));
  final picked = _leafChoice(choice);
  if (picked == null) {
    return ReserveVoteResult(enacted: false, remark: voteFailCopy(StateError('bad_amount')));
  }
  var voteDepth = 0;
  if (!local && ledger.pool != null) {
    try {
      final pressure = await ledger.pool!.mempoolPressure();
      voteDepth = (pressure['depth'] as num?)?.toInt() ?? 0;
    } catch (_) {}
  }
  final voteL = estimateSendLevyUnits(inputs: 1, outputs: 1, memo: false, depth: voteDepth);
  final needNanos = BigInt.from(voteL);
  if (!spendableCoversLevyNanos(
    ledger.spendableOwnedNanos(restFrame, paymentCode: paymentCode),
    voteL * count,
  )) {
    return ReserveVoteResult(
      enacted: false,
      remark: 'Not enough Continuum spendable for vote tx fee ${formatSheNanos(needNanos)} SHE',
    );
  }
  final census = ledger.epochCensus(reserve.currentEpoch);
  if (census == null || planDir.isEmpty) {
    return ReserveVoteResult(enacted: false, remark: voteFailCopy(StateError('not_voter')));
  }
  final close = voteCloseHeightOf(census.openHeight, book: ledger.bookMagic);
  if (close == null) {
    return ReserveVoteResult(enacted: false, remark: voteFailCopy(StateError('epoch_closed')));
  }
  // X2 (WH4-P2-2): a vote fee is a spend. It passes the send gate and its
  // note comes from the Spendable pool (free, whole, never one a running
  // send or merge holds); each fee note is held until its vote has posted.
  final List<Map<String, dynamic>> feePool;
  try {
    feePool = ledger.spendPoolNotes(nanos: needNanos);
  } on StateError catch (e) {
    return ReserveVoteResult(enacted: false, remark: e.message);
  }
  Map<String, Object?>? plan;
  try {
    plan = plannedLeafVotes(
      dir: planDir,
      leaves: count,
      notes: feePool,
      openHeight: census.openHeight,
      closeHeight: close,
      epoch: reserve.currentEpoch,
      save: !dryRun,
    );
  } catch (e) {
    return ReserveVoteResult(enacted: false, remark: voteFailCopy(e));
  }
  final txs = plan?['txs'];
  if (plan == null || txs is! List || txs.length != count) {
    return ReserveVoteResult(enacted: false, remark: voteFailCopy(StateError('not_voter')));
  }
  final listed = reserveLockLeaves(ledger.pickableNotes);
  final locks = listed == null ? null : leavesVotingIn(listed, reserve.currentEpoch);
  if (locks == null || locks.isEmpty || spendSeed == null || spendSeed.length != 32) {
    return ReserveVoteResult(enacted: false, remark: voteFailCopy(StateError('unsigned')));
  }
  final proposal = voteProposalId(reserve.currentEpoch, 'hb');
  if (proposal == null) {
    return ReserveVoteResult(enacted: false, remark: voteFailCopy(StateError('unsigned')));
  }
  final used = <String>{};
  final held = <String>[];
  final holdOf = <String, String>{};
  final postedFees = <String>[];
  final dryIds = <String>[];
  final feeShort = ReserveVoteResult(
    enacted: false,
    remark: 'Not enough Continuum spendable for vote tx fee ${formatSheNanos(needNanos)} SHE',
  );
  try {
    // Z3 (WH5-P2-1): hold every planned fee note now, before the first
    // prove/post await, so no send or merge can take a later leaf's note
    // while an earlier leaf proves and posts. A note that is no longer free
    // is refused (a hold never overwrites another spender's).
    for (final row in txs) {
      final feeCommit = row is Map ? row['feeInput'] : null;
      if (feeCommit is! String || holdOf.containsKey(feeCommit)) continue;
      final feeNote = _noteByCommit(feePool, feeCommit);
      if (feeNote == null) continue;
      final key = ledger.holdSpendNote(feeNote, 'vote');
      if (key == null) return feeShort;
      held.add(key);
      holdOf[feeCommit] = key;
    }
    for (final row in txs) {
      if (row is! Map) {
        return ReserveVoteResult(enacted: false, remark: voteFailCopy(StateError('not_voter')));
      }
      final height = row['height'];
      final leaf = row['leaf'];
      final feeCommit = row['feeInput'];
      if (height is! int || leaf is! int || feeCommit is! String || !used.add(feeCommit)) {
        return ReserveVoteResult(enacted: false, remark: voteFailCopy(StateError('not_voter')));
      }
      // Seq is this lock's own revision, 1 through 8, not its index.
      if (leaf < 0 || leaf >= locks.length) {
        return ReserveVoteResult(enacted: false, remark: voteFailCopy(StateError('unsigned')));
      }
      final lockIndex = locks[leaf]['lockIndex'];
      final seq = lockIndex is int
          ? reserve.portal(dest).nextVoteSeq(lockIndex, epoch: reserve.currentEpoch)
          : reserve.portal(dest).nextVoteSeq(leaf, epoch: reserve.currentEpoch);
      if (seq == null) {
        return ReserveVoteResult(enacted: false, remark: voteFailCopy(StateError('vote_locked')));
      }
      // Range work: off the UI isolate whenever it would run there.
      final voteProof = await runRangeWork(_proveLeafVoteOf, <String, Object?>{
        'locks': locks,
        'which': leaf,
        'epoch': reserve.currentEpoch,
        'choice': picked,
        'seq': seq,
        'proposalId': proposal,
        'magic': ledger.bookMagic,
      });
      final blob = voteProof?['blob'];
      if (voteProof == null || blob is! Uint8List || blob.isEmpty || blob[0] != kVoteVer) {
        return ReserveVoteResult(enacted: false, remark: voteFailCopy(StateError('unsigned')));
      }
      final feeNote = _noteByCommit(feePool, feeCommit);
      final noteNanos = feeNote == null ? null : _rowNanos(feeNote);
      final feeDest = feeNote == null ? null : _rowDest20(feeNote);
      final feeCommitBytes = _commitHexBytes(feeCommit);
      final changeSeedBytes = feeCommitBytes == null ? null : voteChangeSeed(spendSeed, feeCommitBytes);
      final changeDest = changeSeedBytes == null ? null : destCommitFromSpendPub(ed25519PublicFromSeed(changeSeedBytes));
      if (feeNote == null || noteNanos == null || noteNanos < voteL || changeDest == null || changeSeedBytes == null) {
        return ReserveVoteResult(enacted: false, remark: voteFailCopy(StateError('unsigned')));
      }
      // Z3: post only a fee note this vote still holds, checked after the
      // earlier leaves' awaits.
      final holdKey = holdOf[feeCommit];
      if (holdKey == null || !ledger.holdsSpendNote(feeNote, holdKey)) return feeShort;
      if (feeDest != null && _same20(changeDest, feeDest)) {
        return ReserveVoteResult(enacted: false, remark: voteFailCopy(StateError('unsigned')));
      }
      // The plan stores the commit as hex. A scanned note keeps those 32 bytes.
      // The leaf-vote builder only selects a string commit.
      final feeRow = Map<String, dynamic>.from(feeNote);
      feeRow['commit'] = feeCommit;
      Map<String, dynamic>? change;
      if (noteNanos > voteL) {
        change = await runRangeWork(_hiddenChangeOf, <String, Object?>{
          'nanos': noteNanos - voteL,
          'dest20': changeDest,
          'changeSeed': changeSeedBytes,
          'spendSeed': spendSeed,
        });
        if (change == null) {
          return ReserveVoteResult(enacted: false, remark: voteFailCopy(StateError('unsigned')));
        }
      }
      late final ({
        List<Map<String, dynamic>> vin,
        List<Map<String, dynamic>> proofs,
        Uint8List fs1,
        int anchor,
        Uint8List excess,
        List<Uint8List> t,
      }) spent;
      try {
        spent = await ledger.spendFs1Notes(
          notes: [feeRow],
          sealed: change == null ? const <Map<String, dynamic>>[] : [change],
          fee: voteL,
          spendSeed: spendSeed,
          kind: 'leaf-vote',
          programId: kReserveProgram,
        );
      } catch (e) {
        return ReserveVoteResult(enacted: false, remark: voteFailCopy(e));
      }
      if (spent.proofs.length != 1 || spent.t.length != 1) {
        return ReserveVoteResult(enacted: false, remark: voteFailCopy(StateError('unsigned')));
      }
      final proof = spent.proofs.first;
      final postedChange = change == null ? null : Map<String, Object?>.from(compactSealedVout(change));
      final built = buildLeafVote(
        vote: {
          'choice': picked,
          'voteProof': blob,
          'voteOutput': voteProof['note'],
          'voteSeq': seq,
          'voteParam': 'hb',
          'earnEpoch': reserve.currentEpoch,
          'height': height,
        },
        notes: [feeRow],
        fee: voteL,
        anchor: spent.anchor,
        change: postedChange,
        prove: (note) {
          if (note['commit']?.toString() != feeCommit) return null;
          final rawBlob = proof['blob'];
          final tilde = proof['cTilde'];
          final tag = proof['spendTag'];
          if (rawBlob is! List<int> || tilde is! List<int> || tag is! List<int>) return null;
          return {
            'fs1': spent.fs1,
            'excess': spent.excess,
            't': spent.t.first,
            'admitProof': {
              'blob': rawBlob,
              'cTilde': tilde,
              'spendTag': tag,
            },
          };
        },
      );
      if (built == null || built['voteProof'] == null) {
        return ReserveVoteResult(enacted: false, remark: voteFailCopy(StateError('unsigned')));
      }
      if (built.containsKey('from') || built.containsKey('to') || built.containsKey('portalId') ||
          built.containsKey('payoutPortalId') || built.containsKey('feeInput') ||
          built.containsKey('parentTx') || built.containsKey('parent')) {
        return ReserveVoteResult(enacted: false, remark: voteFailCopy(StateError('vote_leak')));
      }
      built['programId'] = kReserveProgram;
      built['kind'] = 'leaf-vote';
      if (dryRun) {
        // Z5: a dry run signs every leaf and posts none: no note is spent,
        // no change note is kept, and the ballot is not marked.
        final tag = proof['spendTag'];
        dryIds.add(tag is List<int> ? 'leaf-vote-${_hexOf(tag).substring(0, 16)}' : 'leaf-vote');
        continue;
      }
      if (local || ledger.pool == null) {
        return ReserveVoteResult(enacted: false, remark: voteFailCopy(StateError('unsigned')));
      }
      // V2 (CA r6 P3-1): re-check the hold right before the post, after the
      // proof await: a note another spender took meanwhile is never posted.
      if (!ledger.holdsSpendNote(feeNote, holdKey)) return feeShort;
      final ack = await ledger.pool!.postRaw(_wireBody(built));
      if (!_votePostOk(ack)) {
        final reason = (ack['reason'] ?? 'unsigned').toString();
        return ReserveVoteResult(enacted: false, remark: voteFailCopy(StateError(reason)));
      }
      // The fee note is an input of a posted spend: held through the ledger's one writer.
      final voteKey = 'vote:$feeCommit';
      ledger.holdPostedCommit(feeCommit, key: voteKey, anchor: spent.anchor);
      postedFees.add(feeCommit);
      final postedIndex = locks[leaf]['lockIndex'];
      reserve.portal(dest).rememberVoteSeq(postedIndex is int ? postedIndex : leaf, seq);
      if (change != null) {
        // The change is this wallet's coin from the post on, as a send's and
        // a lock's change is: on the dest the fee note sat on, verified, with
        // its amount, so it waits under Pending and is saved.
        final changeAt = (feeNote['address'] ?? feeNote['dest'])?.toString() ?? '';
        ledger.rememberNote(<String, dynamic>{
          if (changeAt.isNotEmpty) 'address': changeAt,
          if (changeAt.isNotEmpty) 'dest': changeAt,
          'postOut': voteKey,
          'kind': 'send',
          'dest20': Uint8List.fromList(changeDest),
          'commit': change['commit'],
          'noteCommit': change['noteCommit'],
          'r': change['r'],
          'admitPub': change['admitPub'],
          'rEph': change['rEph'],
          'rCt': change['rCt'],
          'amtCt': change['amtCt'],
          'nanos': noteNanos - voteL,
          'spendSeed': changeSeedBytes,
          'changeSeed': changeSeedBytes,
          'verified': true,
        });
      }
    }
  } finally {
    for (final key in held) {
      ledger.releaseSpendNote(key);
    }
  }
  if (dryRun) {
    return ReserveVoteResult(enacted: false, remark: '', dryRunTx: dryIds.join(','));
  }
  // This wallet's own choice for this epoch, so the ballot shows the vote it
  // just posted (and does not offer a second one). The tally is the chain's:
  // nothing is added to it here.
  noteOwnPostedVote(reserve, dest, choice, postedFees);
  return ReserveVoteResult(enacted: true, remark: 'Vote submitted — Your vote: $choice');
}

/// This wallet's own vote for this epoch, posted: the ballot shows it and
/// offers no second one. [feeCommits] are the fee notes its posted spends
/// spent (each held under `vote:<commit>`); the record lasts only while the
/// chain has not proven every one of those spends dead ([dropDeadOwnVote]).
void noteOwnPostedVote(ShearReserve reserve, String dest, String choice, List<String> feeCommits) {
  reserve.portal(dest)
    ..vote = choice
    ..voteEpoch = reserve.currentEpoch
    ..voteFees = <String>[for (final c in feeCommits) c.toLowerCase()];
}

/// VS13-3 (C-552): a vote the chain proved dead is not this wallet's vote.
/// Its fee note returns only on the chain's proof that the spend holding it
/// can no longer be mined (the ledger's posted-spend settle: the note is
/// back on the book unspent and its hold is gone). Once every fee note of
/// the posted vote is back that way, the vote record goes, so the ballot
/// shows what the chain has and a vote can be cast again. A mined vote
/// keeps its fee notes spent, and a re-read keeps them held, so neither
/// drops the record. True when the record went.
bool dropDeadOwnVote(ShearReserve reserve, ShearLedger ledger, String dest) {
  final p = reserve.portal(dest);
  if (p.vote == null || p.voteFees.isEmpty) return false;
  for (final fee in p.voteFees) {
    Map<String, dynamic>? row;
    for (final n in ledger.notes) {
      if (_hexOfCommit(n['commit']) == fee) {
        row = n;
        break;
      }
    }
    // Back means a coin the note law lets a send use again, with no hold left.
    if (row == null || row['postKey'] != null || !ledger.usableNote(row)) return false;
  }
  p
    ..vote = null
    ..voteEpoch = 0
    ..voteFees = <String>[]
    ..clearVoteSeq();
  return true;
}

/// The ballot's one lock check (GUI vote tap, tests): this wallet's own vote
/// for this epoch stands, after a vote the chain proved dead is dropped
/// ([dropDeadOwnVote]). True means a second vote is refused as vote_locked.
/// No dest (the pane before a Reserve dest exists) is no vote, and no portal
/// is added to the book for it.
bool ownVoteLocks(ShearReserve reserve, ShearLedger ledger, String dest) {
  if (dest.isEmpty) return false;
  dropDeadOwnVote(reserve, ledger, dest);
  final p = reserve.portal(dest);
  return p.vote != null && p.voteEpoch == reserve.currentEpoch;
}

String _hexOfCommit(Object? c) {
  if (c is String) return c.toLowerCase();
  if (c is List<int>) return _hexOf(c);
  return '';
}

/// One column of the Reserve ballot. Left to right: −1, hold, +1.
class ReserveVoteTower {
  const ReserveVoteTower({
    required this.id,
    required this.label,
    required this.votes,
    required this.share,
    required this.filled,
  });

  final String id;
  final String label;
  final int votes;

  /// Height vs the tallest tower this epoch. 0 until the first vote.
  final double share;

  /// Teal once this choice has a vote. An empty tower stays a gray stub.
  final bool filled;
}

int _voteCount(int votes) => votes < 0 ? 0 : votes;

/// Epoch tally from the first vote onward. Not a single cast, and not reset
/// by painting only the latest choice.
List<ReserveVoteTower> reserveVoteTowers({
  required int decrease,
  required int hold,
  required int increase,
}) {
  final d = _voteCount(decrease);
  final h = _voteCount(hold);
  final i = _voteCount(increase);
  final max = [d, h, i].reduce((a, b) => a > b ? a : b);
  ReserveVoteTower tower(String id, String label, int votes) {
    return ReserveVoteTower(
      id: id,
      label: label,
      votes: votes,
      share: max == 0 ? 0 : votes / max,
      filled: votes > 0,
    );
  }

  return [
    tower('decrease', '−1', d),
    tower('hold', 'hold', h),
    tower('increase', '+1', i),
  ];
}

String _hexOf(List<int> raw) => raw.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
