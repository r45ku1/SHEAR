export {
  EPOCH_DAYS_TESTNET,
  EPOCH_DAYS_MAINNET,
  POT_START_NANOS,
  POT_STEP_NANOS,
  POT_FLOOR_NANOS,
  POT_EPOCHS_TO_FLOOR,
  epochDays,
  epochMs,
  vortexEpochIndex,
  potSubsidyNanos,
  potSubsidyAt,
  nextPotNanos,
  potSchedPin,
  epochView,
  chainGenesisMs,
  joinCutoffDays,
  joinCutoffMs,
} from './pot_sched.js';
import { epochDays, epochBlocks, potSchedPinFor, EPOCH_DAYS_TESTNET, EPOCH_DAYS_MAINNET, POT_FLOOR_NANOS } from './pot_sched.js';
import { VAULT_PERIODS_PER_EPOCH, VAULT_TESTNET_DAY_BLOCKS, VAULT_REGTEST_DAY_BLOCKS } from './vault_accrual.js';
import {
  bundleObservationRoot,
  GENESIS_BPS,
  oracleActivationPin,
  ORACLE_WINDOW_MAINNET,
  ORACLE_WINDOW_TESTNET,
  ORACLE_WINDOW_MS,
} from './reserve_oracle.js';
export { GENESIS_BPS };
import { HISTORICAL_TIP } from './historical_prefix.js';
import {
  MAGIC_TESTNET_V1,
  MAGIC_TESTNET_V2,
  MAGIC_TESTNET_V3,
  MAGIC_TESTNET_V4,
  MAGIC_TESTNET_V5,
  MAGIC_TESTNET_V6,
  MAGIC_TESTNET_V7,
  MAGIC_TESTNET_V8,
  MAGIC_TESTNET_V9,
  MAGIC_TESTNET_V10,
  MAGIC_TESTNET_V11,
  MAGIC_TESTNET_V12,
  MAGIC_TESTNET_V13,
  MAGIC_TESTNET,
  MAGIC_MAINNET,
  MAGIC_REGTEST,
} from './reserve_books.js';

export {
  MAGIC_TESTNET_V1,
  MAGIC_TESTNET_V2,
  MAGIC_TESTNET_V3,
  MAGIC_TESTNET_V4,
  MAGIC_TESTNET_V5,
  MAGIC_TESTNET_V6,
  MAGIC_TESTNET_V7,
  MAGIC_TESTNET_V8,
  MAGIC_TESTNET_V9,
  MAGIC_TESTNET_V10,
  MAGIC_TESTNET_V11,
  MAGIC_TESTNET_V12,
  MAGIC_TESTNET_V13,
  MAGIC_TESTNET,
  MAGIC_MAINNET,
  MAGIC_REGTEST,
};

export const TARGET_BLOCK_INTERVAL_MS = 90_000;
export const MIN_BITS = 1;
/**
 * SHA-256 width. A 32-bit farm lid froze live difficulty under large
 * CPU farms. GPU/ASIC stay refused at the share gate; this only lets
 * ASERT use the whole hash.
 */
export const MAX_BITS = 256;
/**
 * Testnet floor. Share vardiff opens at 8 and must sit under header bits.
 * Genesis work is a day-0 seed only (see GENESIS_BITS). It is not a
 * lasting equilibrium and it is not recomputed from a hashrate forecast.
 */
export const LIVE_MIN_BITS = 4;
/**
 * Day-0 seed for an empty cut (Q16.16 packed via GENESIS_BITS_PACKED).
 * Fingerprint includes GENESIS_BITS. After genesis, tempo is the sealed-gap
 * step only. This seed is not a forecast and not a fixed point of the book.
 * v10's closed soak seeded 15. v11 seeds 17, two bits harder. Raskul locked
 * 17 (more prudent than 16). v12 keeps that seed. Live tip bits are not this open.
 */
export const GENESIS_BITS = 17;
/**
 * v12 does not use a per-block ± lid. Mainnet constants stay for that
 * book's fingerprint until mainnet is cut. Testnet ease is the emergency
 * window below, not a sticky step lid.
 */
export const ASERT_HARDEN_MAX_MAINNET = 6;
export const ASERT_HARDEN_MAX_TESTNET = 0;
/** Live book default (testnet). Mainnet fingerprint still pins HARDEN=6. */
export const ASERT_HARDEN_MAX = ASERT_HARDEN_MAX_TESTNET;
export const ASERT_EASE_MAX_MAINNET = 1;
export const ASERT_EASE_MAX_TESTNET = 0;
/** Live book default (testnet). Mainnet fingerprint still pins EASE=1. */
export const ASERT_EASE_MAX = ASERT_EASE_MAX_TESTNET;
/** Own-timestamp emergency ease. Cap 2 bits. Gap must exceed 8·T. */
export const ASERT_EMERGENCY_EASE_MAX = 2;
export const ASERT_EMERGENCY_GAP_FACTOR = 8;
/**
 * Header `bits` is Q16.16 packed work (integer LZ + 16-bit fraction).
 * Integer rungs could not represent the 1.09× target that 90 s needs
 * when hashrate sits between powers of two. Share vardiff stays integer LZ.
 *
 * v12 difficulty is genesis-anchored aserti3-2d. The median-11 step and
 * the ±1 lid are not this book. τ = 2 h. Move to 4 h only if a soak shows
 * bits chatter. That change is a new book, not a mid-chain edit.
 */
export const BITS_FP_SCALE = 65536;
export const ASERT_CURVE_WINDOW = 11;
export const ASERT_FAST_GAPS = 8;
export const ASERT_FAST_GAP_MS = 2_000;
export const ASERT_STEP_ID = 'aserti3-2d';
/**
 * Damping time. v12 chooses τ = 2 h = 7_200_000 ms (80·T).
 * v11's closed book used 16·T (1_440_000 ms). v10 used 32·T.
 * Pinned as ASERT_TAU_MS. The pool cannot edit τ mid-chain.
 */
export const ASERT_TAU_MS = 2 * 60 * 60 * 1000;
export const ASERT_TAU_BLOCKS = ASERT_TAU_MS / TARGET_BLOCK_INTERVAL_MS;
export const ASERT_HALFLIFE_MS = ASERT_TAU_MS;
/** Unpacked work stays inside [LIVE_MIN_BITS, MAX_BITS]. */
export const ASERT_FLOOR_ID = 'clamp-live-min-max';
/**
 * A header may sit this far ahead of the verifier clock. Further ahead is
 * rejected, so a finder cannot publish a 2 s solve stamped as a 90 s gap.
 * Honest clocks within this skew still agree. The excess telescopes: over a
 * prune window the summed lie is at most this many milliseconds.
 */
export const HEADER_AHEAD_MS = 15_000;
export const GENESIS_BITS_PACKED = (GENESIS_BITS * BITS_FP_SCALE) >>> 0;
/** Protocol unit is 10⁻¹¹ SHE (11 decimals). Vote steps are integers of this unit. Public amounts show eight fractional digits. */
export const SHE_DECIMALS = 11;
export const SHE_PUBLIC_DIGITS = 8;
export const NANOS_PER_SHE = 100_000_000_000; // 10^11
/** Epoch-0 / genesis pot (1.00 SHE). Live coinbase uses potSubsidyNanos(epoch). */
export const BLOCK_SUBSIDY_NANOS = 100_000_000_000;
/** 0.00000000001 SHE per valid hash = 1 protocol unit. */
export const HASH_BONUS_NANOS = 1;
/** Vote moves the per-hash bonus by one protocol unit (±10⁻¹¹ SHE). The pot does not move. */
export const HASH_BONUS_VOTE_DELTA_NANOS = 1;
/**
 * Floor 1. A vote that would set the unit below 1 is invalid.
 * The unit moves only by passed votes, 1 rho per vote, no ceiling.
 */
export const HASH_BONUS_NANOS_FLOOR = 1;

/** A missing, negative, or zero unit is the floor. Zero is not an off switch. */
export function hashBonusUnitNanos(n) {
  const v = typeof n === 'bigint' ? Number(n) : Math.floor(Number(n));
  if (!Number.isFinite(v) || v < HASH_BONUS_NANOS_FLOOR) return HASH_BONUS_NANOS_FLOOR;
  return v;
}
/** This public pool's construction rate (1%). Not a consensus requirement. */
export const POOL_FEE_BPS = 100;
/** Consensus cap: 0–2% of this block's subsidy. Carry is not fee'd. Hash bonus is never fee'd. */
export const POOL_FEE_MAX_BPS = 200;
/** A digest that meets this floor is worth 2^SHARE_FLOOR_BITS units. */
export const SHARE_FLOOR_BITS = 8;
/**
 * Included floor shares per block on shear-testnet-v11.
 * The closed v10 book capped this at 8192. The 32768 rung is cancelled.
 * This book cuts straight to 65536. Do not load this tree onto a v10 datadir.
 * HASH_BONUS_NANOS stays 1. This is headroom, not a bonus-unit retune.
 */
export const MAX_SHARES_PER_BLOCK = 65536;
/**
 * Work-unit cap. 2^28 covers a 500 kH/s launch surge at T = 90s (about 4.5e7
 * hashes) with headroom. 2^26 is the floor of that headroom. Do not restore
 * 65536 * 2^SHARE_FLOOR_BITS (2^24): that bound sits inside the launch band
 * once units are 2^bits. The share count above stays the body DoS bound.
 */
export const MAX_HASH_UNITS_PER_BLOCK = 2 ** 28;
/**
 * Owed hash-bonus rows on one coinbase. One block's distinct noteCommits fit.
 * Rows past this cap sum into a public overflow total. They are not burned
 * and they are not paid to a different dest.
 */
export const HASH_OWED_MAX_ENTRIES = MAX_SHARES_PER_BLOCK;
/**
 * HASH_OWED_BUDGET_SCALE_V1. The window is τ/T. k is at least 1.
 * Capacity is max(MAX_HASH_UNITS_PER_BLOCK, k * lower median) and never
 * shrinks the 2^28 floor. The median is an observed sample.
 */
export const HASH_OWED_SCALE_WINDOW = ASERT_TAU_BLOCKS;
export const HASH_OWED_SCALE_K = 2;
/**
 * HASH_OWED_BUDGET_V1. Parent owed rows take this fraction of the block
 * budget, oldest first. Fresh credits take the rest, pro-rata. An unused
 * side spills to the other side. The odd nano stays with the fresh side.
 */
export const HASH_OWED_DRAIN_NUM = 1;
export const HASH_OWED_DRAIN_DEN = 2;
/**
 * Shortfalls smaller than one floor share fold into the public dust pot.
 * The floor share is 2^SHARE_FLOOR_BITS units at the live hash-bonus unit.
 */
export function hashOwedDustNanos(unit = HASH_BONUS_NANOS) {
  return (1n << BigInt(SHARE_FLOOR_BITS)) * BigInt(hashBonusUnitNanos(unit));
}
/**
 * Highest share width a validator may credit. A lone share above this is
 * retained at the unit cap, so its expected units per hash would fall below 1.
 * B_MAX = min(52, floor(log2(MAX_HASH_UNITS_PER_BLOCK))). At 2^28 that is 28.
 */
export function shareCreditMaxBits(maxUnits = MAX_HASH_UNITS_PER_BLOCK) {
  const cap = Number(maxUnits);
  if (!Number.isFinite(cap) || cap < 2) return SHARE_FLOOR_BITS;
  const log = Math.floor(Math.log2(cap));
  return Math.min(52, Math.max(SHARE_FLOOR_BITS, log));
}
/** Median of last 11 header timestamps. Future skew 2 h.
 *  15 min left only ~3 s of legal header time when the tip sat near the
 *  cap; ASERT then saw a 3 s interval and hardened +2 every round. */
export const MTP_WINDOW = 11;
export const MTP_FUTURE_MS = 2 * 60 * 60_000;
export const SPEND_SIG_DOMAIN = 'shear-spend-v2';
export const SPEND_SIG = 'ed25519-shear-spend-v2';
/**
 * Owner signature of a vault lock (lockAuth). The signed bytes are the tag,
 * the book name with its u32le length, the genesis hash, the portal id, the
 * whole 64-byte lock note (leaf key point and leaf commitment), the lock
 * epoch and the EVM chain id. The node, the Reserve contract and the wallet
 * build the same bytes.
 */
export const LOCK_AUTH_DOMAIN = 'shear-lock-owner-v2';
export const LOCK_AUTH = 'ed25519-shear-lock-owner-v2';
/** Epoch reward rate: floor(active lock × bundled bps / 10000). */
export const REWARD_LAW = 'epoch-bps-floor';
export const INTEREST_LAW = REWARD_LAW;
/**
 * Principal leaves only through the user's own levy-paying withdraw.
 * Epoch end does not release it. A reward claim does not pull it.
 */
export const RESERVE_NOTE_LAW = 'withdraw-levy-pull';
/** A claim mints one leaf of the committed root and leaves principal in the vault. */
export const RESERVE_REWARD_CLAIM_LAW = 'root-claim-principal-kept';
/** A finished tranche rolls its principal and unclaimed reward into the next lock epoch, once. */
export const RESERVE_ROLL_LAW = 'full-sum-next-epoch';
/**
 * FS-1 funds a lock, a top-up, and a withdraw. A vote is an owner signature.
 * A lock is a plain tranche. It is not a spendable note.
 */
export const VAULT_FUND_LAW = 'fs1-typed';
export const VAULT_LOCK_LAW = 'fs1-tranche';
/**
 * Vault-lock reward rules after the FS-1 claim: consensus builds the lock
 * root, consensus sets the rate terms, and one nullifier spends the epoch.
 */
export const VAULT_REWARD_LAW = 'fs1-lock-root-v1';
/**
 * One lock leaf is exactly π nanos. rate_e is the total for the whole epoch.
 * A claim publishes floor(π × rate_e × period_blocks / (epoch_blocks × 10000))
 * and binds the payout note to that constant. A full epoch is
 * floor(π × rate_e / 10000), which is the sum of the period floors up to
 * the per-interval remainder. N leaves earn N floors, at most one floor of
 * an N×π lock. A day earns 1/epoch_days of the epoch total, not rate_e itself.
 */
export const VAULT_HIDDEN_LAW = 'pi-leaf-unlock-v2';
export const VAULT_ACCRUAL_LAW = 'epoch-total-bps';
/**
 * Spend digest always binds unlockAtMs and lockEpoch. Absent unlock is 0.
 * Absent epoch is -1. Compact coinbase keeps the frozen roots, the census,
 * and a claim's public nanos. The coinbase commitment sum is pot + hash +
 * levy; reward.minted is a claim output and is not part of that sum. An
 * unindexed hidden withdraw fails closed as stake_reward. portalId is
 * H(tag, dest20). dest20 is the lockAuth key. One lock output per lock.
 * A lock that carries payoutPortalId is refused. Compact lock and withdraw
 * bodies do not carry `to`. The gap opening is A1 and zGap once; the claim
 * header does not repeat them. A lock suffix also binds sha256(piProof);
 * an absent proof is sha256 of empty. A fingerprint change wipes testnet
 * together. Mainnet uses this same stamp. Qualification is one commitment
 * of at least π. Mainnet shares that token too.
 */
export const DIGEST_LOCK_STAMP = 'unlockAtMs+lockEpoch+H(piProof)';
/** One commitment that opens to at least π. A sum of smaller notes does not qualify. */
export const VAULT_QUALIFY_LAW = 'single-commitment';
/**
 * Raskul 18:23 BST. spendPub, sig, or signature on an FS-1 lock is vote_leak.
 * Mainnet shares this token. Folded into the wipe.
 */
export const FS1_SPEND_IDENTITY_LAW = 'refuse';
export const COMPACT_VAULT_WIRE = 'roots+census+claimNanos';
export const COINBASE_PUBLIC_TOTAL = 'pot+hash+levy';
export const UNINDEXED_WITHDRAW = 'stake_reward';
export const PORTAL_ID_LAW = 'H(tag,dest20)';
export const COMPACT_TO = 'dropped';
export const VAULT_GAP_LAW = 'A1-once';
/**
 * Claim proof version. The gap is a blinded commitment, and the leaf binds
 * the consensus unlock. Peers on an older byte do not share this book.
 */
export const VAULT_PROOF_VER = 0xab;
/** Leaves one lock transaction may append. A larger lock is not a leaf. */
export const MAX_LOCK_LEAVES = 16;
/**
 * Live vault leaves the claim budget is sized to cover. Epoch-e claims stay
 * valid for this many epochs after e, not for close+4.
 */
export const MAX_LIVE_VAULT_LEAVES = 4096;
/**
 * How many periods after the withdraw period a claim may still burn.
 * Counted in periods, the same unit as the claim nullifier, not in epochs.
 * The burn set is the withdraw period through this many later periods.
 * Unclaimed rewards after that window are never minted.
 */
export const VAULT_CLAIM_WINDOW_EPOCHS = 2;
/**
 * One claim's verify weight: W_TX + one FS-1 input + one output + one leaf.
 * The block admits as many claims as that weight fits, and that count covers
 * the live-leaf cap inside the claim window.
 */
export const VAULT_CLAIM_UNIT = 79;
export const MAX_BLOCK_VAULT_CLAIMS = Math.floor(36_000 / VAULT_CLAIM_UNIT);
/**
 * First height at which an FS-1 anchor is inside the window. Confirmations
 * are 9 and the anchor quantum is 8, so height 17 is the first H whose
 * wallet anchor is 8. Below this height lock, top-up, vote, and withdraw
 * are vault_unavailable. A proof that is not FS-1 (byte 3 included) is
 * admit_version at every height.
 */
export const VAULT_FS1_ACTIVATION_HEIGHT = 17;
/** Unweighted mean of the attested 14-bank policy basket. */
export const ORACLE_LAW = 'basket-mean-14';
export const POT_PROP = 'shareBatch';
/** chain.js digestTx: the packed core plus sha256 of the canonical compact body. */
export const TX_DIGEST_LAW = 'body-v2';
/** note.js coinbaseVoutsBound: a coinbase row's published valueProof.v, when present, opens its commitment. */
export const COINBASE_V_LAW = 'opens';
/** chain.js coinbaseLabelRejected: every coinbase row's noteCommit is the one its own dest20 derives. */
export const COINBASE_NC_LAW = 'dest-bound';
/** fs1_spend.js txBodyDigestFs1: an FS-1 spend signs its top-level memo envelope. */
export const FS1_MEMO_LAW = 'bound';
export const FS1_BKEY_LAW = 'bound,0absent,1present,tag1u64,tag2utf8,tag3bytes';
/**
 * mine_base.js judgeCoinbaseKeys (R01a): every coinbase row's spend key is its
 * payee's registered mining base plus the row's delta; a payee registers once,
 * by a certificate its own key signs, in the first coinbase that pays it.
 */
export const COINBASE_KEY_LAW = 'mine-base-v1';
/**
 * R98 (crypto/admit.js): a wallet-built output is keyed with a secret delta
 * from the shared point of its blind wrap, and each receive code, the change
 * role and the lock payout role has its own admit base. Chain-built outputs
 * keep the public delta.
 */
export const ADMIT_KEY_LAW = 'secret-delta-v2+base-per-index';
/**
 * A claim, vote or retire proof in a block is read as bytes whatever its carrier
 * form (raw, hex, {$hex}): the EVM sees the blob the mempool admitted. A node on
 * the older reading refuses such a block, so the rule is a hello token (Raskul,
 * 4 Nov 2026, cards C-007 and C-009). VAULT_PROOF=0x<ver> is the proof version.
 */
export const VAULT_PROOF_FORM_LAW = 'bytes';
/** Every pool withdraw is refused (spend.js custodialPullRejected); R83 removed its verifier. */
export const POOL_WITHDRAW_LAW = 'refused';
/** Chain magics are reserve_books.js. This module re-exports them. */
/**
 * Mainnet genesis: 21 Dec 2026 at 14:00 UK time (GMT), after the v12 cut and
 * its stressnet floor (Raskul, 25 Oct 2026). The public countdown is this
 * instant. Reaching it does not emit: mainnetMayEmit also needs both env keys.
 */
export const GENESIS_MAINNET = '2026-12-21T14:00:00+00:00';
export const GENESIS_MAINNET_MS = Date.parse(GENESIS_MAINNET);
export const HASH_FN = 'ShearHash-v3';
export const RX_SALT = 'ShearHash-v3/rx';
export const RX_ARGON_MEMORY = 131072;
export const RX_ARGON_ITERS = 3;
export const RX_CACHE_ACCESSES = 8;
export const RX_PROGRAM_SIZE = 256;
export const RX_PROGRAM_ITERATIONS = 2048;
export const RX_PROGRAM_COUNT = 8;
export const RX_SCRATCHPAD_L3 = 2097152;
export const RX_MODE = 'light';
export const RX_KEY = 'ShearHash-v3/key';
/**
 * R40: the SHA-512 that derives the RandomX key from RX_KEY is FIPS 180-4
 * (K[53] = 0x4ed8aa4ae3418acb). Builds before R40 used a wrong K[53], so every
 * key and block hash differs: a different law, so a different fingerprint.
 */
export const RX_KEY_SHA512 = 'fips180-4';
export const SHEARK_MINER_NAME = 'ShearK-Miner';
export const SHEARK_MINER_VERSION = '3.1';
/** Frozen consensus identity. A different fingerprint is a different law. */
export const BOOK_LAW_ID = 'shear-book-law-2';

/** Testnet ease matches the v10 lid (±1). Mainnet genesis still pins ease=1. */
export function asertEaseMax(magic) {
  if (magic == null || magic === '') throw new Error('book_required');
  return String(magic) === MAGIC_MAINNET ? ASERT_EASE_MAX_MAINNET : ASERT_EASE_MAX_TESTNET;
}
/** Mainnet harden stays 6. The live testnet book uses the ±1 lid. */
export function asertHardenMax(magic) {
  if (magic == null || magic === '') throw new Error('book_required');
  return String(magic) === MAGIC_MAINNET ? ASERT_HARDEN_MAX_MAINNET : ASERT_HARDEN_MAX_TESTNET;
}
/** Node and pool display version. Two-part only (`*.*`, never `0.1.0`). Not part of consensusFingerprint. Continuum wallet is kWalletVersion, not this number. Display pin is Shear Sentinel v19. */
export const PRODUCT_VERSION = '19.0';
/** Official C miner display/tag version. Two-part only (`*.*`). Operator set Shear-Miner to 1.1 (fee-free). 1.0 keeps the built-in fee. */
export const MINER_VERSION = '1.1';
/** Hash bonus commits on accept. Not env. */
export const HASH_COMMIT_ON_ACCEPT = 1;
/** One open-window hash row per miner (collate). Not env. */
export const HASH_TX_COLLATE = 1;
/** Hash txs confirm only when a block forms. Not env. */
export const HASH_TX_CONFIRM_ON_BLOCK = 1;
/** User sends confirm on the same miner-work block. Not env. */
export const USER_TX_CONFIRM_ON_BLOCK = 1;
/** Only proven miner work mints. HTTP never mints. Not env. */
export const MINER_MINT_ONLY = 1;
/**
 * Hash-tx architecture is live consensus law: 1 hash = 1 bonus unit,
 * collate O(miners), confirm on block-found. Not env. Not a switch.
 * Mainnet genesis (`shear-v1`) includes this pin in [consensusFingerprint];
 * flipping it is a different book, not a config change.
 */
export const HASH_TX_LIVE = 1;
export const DEST_HRP = 'ssa';
export const FEE_TAU_MS = 90_000;
export const FEE_TARGET_WEIGHT = 8;
/** Every transaction-fee unit is paid to that block's miners. None is reserved. */
export const FEE_SPLIT_FINDER_BPS = 10000;
export const FEE_SPLIT_RESERVE_BPS = 0;
export const LEAF_A_LAYOUT = 'dest20+u64count';
export const LEAF_B_LAYOUT = 'dest20+u64unit+u64nonce+h32memo+tag8';
/**
 * Consensus floor: spendable after 9 confirmations (~13.5 min at 90s).
 * In the fingerprint. shear-testnet-v12 book.
 */
export const SPENDABLE_CONFIRMATIONS = 9;
/** Sample bodies may drop after this many confirmations. Money vouts stay. */
export const SAMPLE_PRUNE_CONFIRMATIONS = 1000;
const SAMPLE_PRUNE_PIN = SAMPLE_PRUNE_CONFIRMATIONS;
/** Third-party/merchant wait (~18 min). Not consensus. Not fingerprint. */
export const MIN_CONFIRMS_POLICY = 12;
/** Reserve reward is minted in full. The fee bank is not a reward source. */
export const RESERVE_FEE_FIRST = 0;

/**
 * FS-1 parameters for the consensus fingerprint, as the shear-fs1 crate and
 * N-1 use them. Layer one is Selene, 38 wide (fcmps LAYER_ONE_LEN); layer two
 * is Helios, 18 wide (LAYER_TWO_LEN); DEPTH layers. The leaf is O || I || C
 * on Ed25519, FS1_LEAF_BYTES long, with I = E(Hp(admitPub)) under FS1_HP_DST
 * (crypto/fs1_leaf.js, shear-fs1 src/leaf.rs). The cycle token is shear-fs1
 * `ADMIT_CYCLE`, built from `CYCLE_C1` (Selene) and `CYCLE_C2` (Helios).
 * PSA-df82-1: these parameters are the live tokens. The retired Pasta bucket
 * arity and leaf domain must not reappear in this file.
 */
export const FS1_LAYER_ONE_LEN = 38;
export const FS1_LAYER_TWO_LEN = 18;
export const FS1_DEPTH = 7;
export const FS1_LEAF_LEN = 96;
export const FS1_LEAF_HP_DST = 'shear-admit-Hp';
/** shear-fs1 `CYCLE_C1`. */
export const FS1_CYCLE_C1 = 'selene';
/** shear-fs1 `CYCLE_C2`. */
export const FS1_CYCLE_C2 = 'helios';
/** shear-fs1 `ADMIT_CYCLE`: fs1- || CYCLE_C1 || - || CYCLE_C2. */
export const ADMIT_CYCLE_ID = `fs1-${FS1_CYCLE_C1}-${FS1_CYCLE_C2}`;
export const ADMIT_ARITY_ID = `fs1-selene${FS1_LAYER_ONE_LEN}-helios${FS1_LAYER_TWO_LEN}-d${FS1_DEPTH}`;
export const ADMIT_LEAF_ID = `fs1-ed25519-OIC${FS1_LEAF_LEN}-Hp-${FS1_LEAF_HP_DST}`;
/**
 * Blake2b-512 over the FS-1 generator set, as shear-fs1 recomputes it
 * (`generators_digest`; vectors/generators.txt row `digest`). A node built
 * with other generators names another law.
 */
export const ADMIT_GEN_DIGEST = '4aab173c8065e7e5cff88945399b98cbbb51f647297231d09cb069c82f965288eaaf3ecb9ea88ae4e3de1dde2623710fe5e4f4353c529ef613fac9ff8b0699e6';

/** Consensus fingerprint. Mainnet genesis seals this; it is not revertible. */
export function consensusFingerprint(magic) {
  if (magic == null || magic === '') throw new Error('book_required');
  // C-881: testnet and mainnet name whole days; the 64-block regtest epoch
  // and its 2-block vault day name blocks.
  const regtestEpoch = String(magic) === MAGIC_REGTEST;
  const epochLine = regtestEpoch
    ? `EPOCH_BLOCKS=${epochBlocks(magic)}:VAULT_REGTEST_DAY=${VAULT_REGTEST_DAY_BLOCKS}`
    : `EPOCH_DAYS=${epochDays(magic)}`;
  const epochSpan = regtestEpoch ? `${epochBlocks(magic)}b` : `${epochDays(magic)}d`;
  const network = String(magic) === MAGIC_MAINNET ? MAGIC_MAINNET : MAGIC_TESTNET;
  return [
    BOOK_LAW_ID,
    MAGIC_MAINNET,
    TARGET_BLOCK_INTERVAL_MS,
    LIVE_MIN_BITS,
    GENESIS_BITS,
    HASH_BONUS_NANOS,
    NANOS_PER_SHE,
    BLOCK_SUBSIDY_NANOS,
    HASH_COMMIT_ON_ACCEPT,
    HASH_TX_COLLATE,
    HASH_TX_CONFIRM_ON_BLOCK,
    USER_TX_CONFIRM_ON_BLOCK,
    MINER_MINT_ONLY,
    HASH_TX_LIVE,
    DEST_HRP,
    FEE_TAU_MS,
    FEE_TARGET_WEIGHT,
    FEE_SPLIT_FINDER_BPS,
    LEAF_A_LAYOUT,
    LEAF_B_LAYOUT,
    SPENDABLE_CONFIRMATIONS,
    RESERVE_FEE_FIRST,
    SAMPLE_PRUNE_PIN,
    SHARE_FLOOR_BITS,
    MAX_SHARES_PER_BLOCK,
    HASH_BONUS_NANOS_FLOOR,
    SHE_PUBLIC_DIGITS,
    `HASH_FN=${HASH_FN}`,
    `RX_SALT=${RX_SALT}`,
    `RX_ARGON_MEMORY=${RX_ARGON_MEMORY}`,
    `RX_ARGON_ITERS=${RX_ARGON_ITERS}`,
    `RX_CACHE_ACCESSES=${RX_CACHE_ACCESSES}`,
    `RX_PROGRAM_SIZE=${RX_PROGRAM_SIZE}`,
    `RX_PROGRAM_ITERATIONS=${RX_PROGRAM_ITERATIONS}`,
    `RX_PROGRAM_COUNT=${RX_PROGRAM_COUNT}`,
    `RX_SCRATCHPAD_L3=${RX_SCRATCHPAD_L3}`,
    `RX_MODE=${RX_MODE}`,
    `RX_KEY=${RX_KEY}`,
    `RX_KEY_SHA512=${RX_KEY_SHA512}`,
    `SHARE_FLOOR_BITS=${SHARE_FLOOR_BITS}`,
    `MAX_SHARES_PER_BLOCK=${MAX_SHARES_PER_BLOCK}`,
    `MAX_HASH_UNITS=${MAX_HASH_UNITS_PER_BLOCK}`,
    `SPEND_SIG=${SPEND_SIG}`,
    `DEST_HRP_SSA_ONLY=1`,
    `SPEND_SIG_ONLY=1`,
    `MEMO_NOT_DEST_KEYED=1`,
    `RESERVE_REWARD=${REWARD_LAW}`,
    `ORACLE=${ORACLE_LAW}`,
    // Floor 1. A vote that would set the unit below 1 is invalid.
    `HASH_UNIT_FLOOR=${HASH_BONUS_NANOS_FLOOR}`,
    'HASH_BONUS_STEP=1rho',
    `VAULT_TESTNET_DAY=${VAULT_TESTNET_DAY_BLOCKS}`,
    `DIGEST_STAMP=${DIGEST_LOCK_STAMP}`,
    `COMPACT_VAULT=${COMPACT_VAULT_WIRE}`,
    `COINBASE_TOTAL=${COINBASE_PUBLIC_TOTAL}`,
    `UNINDEXED_WITHDRAW=${UNINDEXED_WITHDRAW}`,
    `PORTAL_ID=${PORTAL_ID_LAW}`,
    'PORTAL_PER_LOCK=1',
    'PORTAL_DUP=refuse',
    'WITHDRAW_LEAK=refuse',
    'WITHDRAW_SPENDPUB=refuse',
    'ADMIT_KEYS=strict3',
    'LOCK_OWNER=signer',
    `LOCK_AUTH=${LOCK_AUTH}`,
    'LOCK_OUTPUTS=1',
    'LOCK_PAYOUT=refuse',
    `FS1_SPEND_IDENTITY=${FS1_SPEND_IDENTITY_LAW}`,
    'HASH_BONUS_CEIL=none',
    'P2P_HELLO=fingerprint',
    // The merkle leaf binds the whole compact body (chain.js digestTx). A
    // node on the older digest refuses this book at hello, not at a merkle.
    `TX_DIGEST=${TX_DIGEST_LAW}`,
    // A coinbase row's published v, when present, is its commitment's
    // opening (and the value consensus derives for a row it opens itself).
    `COINBASE_V=${COINBASE_V_LAW}`,
    // A coinbase label credits the dest it names, so it is bound to the
    // row's own dest20, hasher payouts included.
    `COINBASE_NC=${COINBASE_NC_LAW}`,
    // An FS-1 spend signs its top-level memo envelope, so a relayer cannot
    // strip or swap it.
    `FS1_MEMO=${FS1_MEMO_LAW}`,
    `FS1_BKEY=${FS1_BKEY_LAW}`,
    // A coinbase row pays only the key its payee registered (R01a).
    `COINBASE_KEY=${COINBASE_KEY_LAW}`,
    `VAULT_PROOF_FORM=${VAULT_PROOF_FORM_LAW}`,
    `COMPACT_TO=${COMPACT_TO}`,
    `VAULT_GAP=${VAULT_GAP_LAW}`,
    `POT_PROP=${POT_PROP}`,
    `POT_SCHED=${potSchedPinFor(magic)}`,
    epochLine,
    `RESERVE_ORACLE=median3b:banks=14:sourceQuorum=10:super=2/3:windowMain=${ORACLE_WINDOW_MAINNET}:windowTest=${ORACLE_WINDOW_TESTNET}:windowMs=${ORACLE_WINDOW_MS}:floorBps=0:sourceTenths=-1000..100000:activation=${oracleActivationPin()}`,
    `RESERVE_RATE=epoch-fixed:quorum=10:genesis=${GENESIS_BPS}:floor=0:trim=0:root=${bundleObservationRoot()}`,
    `POOL_WITHDRAW=${POOL_WITHDRAW_LAW}`,
    `NETWORK=${network}`,
    'FORK=work-then-lowhash',
    `HASH_TX_LIVE=${HASH_TX_LIVE}`,
    'AMOUNT=confidential',
    'DUMMY_OUTS=1',
    // R46-FP (C-732): the C-708 send shape, the block budget it set and the round 45 B share
    // batch form are block validity, so a node on another of them is refused at hello, not
    // split at the first block. crypto/fingerprint_budget.test.js checks each against the code.
    'SEND_SHAPE=3+1',
    // R46E-VP-1 (owner card, option A): vaultproof-v2 is two rules the constants do not show.
    // `vaultProof` is refused (`vault_proof_kind`) on every kind but reward-claim and withdraw,
    // and a tx that carries one is weighed by its real FS-1 input count, not as one input.
    // R46E-VP-2 (owner card, option A): reservekind-v1 is the Reserve field table
    // (`reserve_field_kind`), the own-kind rule (`kind_label`, no first-output fallback)
    // and the seal and leaf weight of an FS-1 Reserve action. One move from the pin with VP-1.
    // r46f (same cards, same one move): `rfields` is the first 8 hex digits of the digest of
    // the field table, its needs and the output-label table (spend.js reserveFieldTableDigest),
    // written here as a literal because spend.js imports this file. The test above holds it
    // to the tables, so no row changes with this token left as it was.
    // R46E-VP-3 (owner GO, same one move): the digest also covers the kind lists
    // (spend.js KIND_BODY_KEYS: a body key off its kind's list is `body_key_kind`), the
    // string-kind rule (`kind_form`) and the short-field bound (`body_key_form`).
    // R46E-VP-4 (owner GO, same one move): and the binding rules (table text v3): the id is
    // the label (`id_label`), a send's maxLevy is its fee (`max_levy_bind`), no signature
    // beside an FS-1 proof on a lock or withdraw (`sig_fs1`), secret names through the lists.
    'BLOCK_BUDGET=rbytes1088544,rweight2704,bmax9659016,payee158,coinbase169,vaultproof-v2,reservekind-v1,rfields88e00d56',
    'SHARE_BATCH_FORM=packed-canonical,json-refused,spill-hspw1',
    'ENC_SHARE=v5+work7',
    'SHARE_SLOT=bound-v1',
    'SHARE_UNITS=2^bits',
    'SHARE_BIND=rx+noteCommit',
    'SHARE_CREDIT=nonce-hi-le',
    `SHARE_BMAX=${shareCreditMaxBits()}`,
    'HASH_OWED=noteCommit-carry',
    `HASH_OWED_DUST=${hashOwedDustNanos()}`,
    'HASH_OWED_CARRY=v1',
    'HASH_OWED_SUBDUST=spare-fifo-v1',
    'HASH_OWED_OVERFLOW=forbidden',
    `HASH_OWED_INLINE=${HASH_OWED_MAX_ENTRIES}`,
    'HASH_OWED_BUDGET_SCALE=v1',
    `HASH_OWED_DRAIN=${HASH_OWED_DRAIN_NUM}/${HASH_OWED_DRAIN_DEN}`,
    `HASH_OWED_SCALE_WINDOW=${HASH_OWED_SCALE_WINDOW}`,
    `HASH_OWED_SCALE_K=${HASH_OWED_SCALE_K}`,
    'HASH_OWED_WIRE=root-v1',
    'HASH_OWED_RECOVER=sealed-credits-v1',
    // R46-FP-2 (owner card, Q1 a): v2 is the seal-once rule of 2cbf5fc1: a block may seal a unit of
    // work (header, nonce) once, in its batch or its spill, and never one its parent's batch sealed.
    'HASH_OWED_SPILL=witness-v2',
    'HASH_OWED_UNIT_HISTORY=per-height',
    'HASH_ACCEPTED_UNITS=validated',
    'DANDELIONPP=1',
    'VIEW_TAG=1',
    'KDF=argon2id-shewall',
    `RESERVE=${RESERVE_PROGRAM}`,
    'RESERVE_EVM=1',
    `RESERVE_NOTE=${RESERVE_NOTE_LAW}`,
    `RESERVE_REWARD_CLAIM=${RESERVE_REWARD_CLAIM_LAW}`,
    `RESERVE_ROLL=${RESERVE_ROLL_LAW}`,
    `RESERVE_REWARD=${epochSpan}-bps-floor`,
    'VORTEX=vort1-pin',
    'VORTICE_NO_MINT=1',
    'LEVY_CAP=0.001-SHE',
    'LEVY_SPLIT=100-finder-work,empty=public-finder-note',
    'LEVY=weight',
    'ADMIT=ADMITv3',
    `ADMIT_KEY=${ADMIT_KEY_LAW}`,
    'N1=admit-note-point',
    'RANGE=packed-bit',
    `ADMIT_CYCLE=${ADMIT_CYCLE_ID}`,
    `ADMIT_ARITY=${ADMIT_ARITY_ID}`,
    'ADMIT_K=1',
    `ADMIT_LEAF=${ADMIT_LEAF_ID}`,
    // The coinbase jroot is the FS-1 root of the admit set after the block (R83).
    'JROOT=fs1',
    `ADMIT_GEN=${ADMIT_GEN_DIGEST}`,
    'ADMIT_SPEND=fs1-f1-agg-sal-v2',
    `VAULT_FUND=${VAULT_FUND_LAW}`,
    `VAULT_LOCK=${VAULT_LOCK_LAW}`,
    `VAULT_FS1=${VAULT_FS1_ACTIVATION_HEIGHT}`,
    `VAULT_REWARD=${VAULT_REWARD_LAW}`,
    `VAULT_CLAIM_CAP=${MAX_BLOCK_VAULT_CLAIMS}`,
    `VAULT_HIDDEN=${VAULT_HIDDEN_LAW}`,
    `VAULT_QUALIFY=${VAULT_QUALIFY_LAW}`,
    `VAULT_ACCRUAL=${VAULT_ACCRUAL_LAW}`,
    `VAULT_PROOF=0x${VAULT_PROOF_VER.toString(16)}`,
    `PI_LEAF=${PI_SHE_NANOS}`,
    `VAULT_LOCK_CAP=${MAX_LOCK_LEAVES}`,
    `VAULT_LIVE_CAP=${MAX_LIVE_VAULT_LEAVES}`,
    `VAULT_PERIODS=${VAULT_PERIODS_PER_EPOCH}`,
    `VAULT_CLAIM_WINDOW=${VAULT_CLAIM_WINDOW_EPOCHS}`,
    'RETIRE_ROW=window-3',
    'VOTE_BALLOT=leaf-v2',
    'VOTE_FEE=owned-note',
    'VOTE_VETO=none',
    'VOTE_CAP=64',
    'DINS=pot+hash',
    'ROOTA=pot-spine+dag-fluxset',
    `POOL_FEE_MAX_BPS=${POOL_FEE_MAX_BPS}`,
    'BITS=q16.16',
    `ASERT_TAU_MS=${ASERT_HALFLIFE_MS}`,
    `ASERT_STEP=${ASERT_STEP_ID}`,
    `ASERT_HARDEN=${asertHardenMax(magic)}`,
    `ASERT_EASE=${asertEaseMax(magic)}`,
    `ASERT_EMERGENCY=${ASERT_EMERGENCY_EASE_MAX}`,
    `ASERT_EMERGENCY_GAP=${ASERT_EMERGENCY_GAP_FACTOR}`,
    `ASERT_FLOOR=${ASERT_FLOOR_ID}`,
    `HEADER_AHEAD_MS=${HEADER_AHEAD_MS}`,
    `MTP_FUTURE_MS=${MTP_FUTURE_MS}`,
    ...(String(magic) === MAGIC_MAINNET || String(magic) === MAGIC_TESTNET_V12 || String(magic) === MAGIC_TESTNET ? [] : [`HISTORICAL_TIP=${HISTORICAL_TIP}`]),
  ].join(':');
}

/** Mainnet book: same privacy-class law, NETWORK=shear-v1 + frozen genesis. */
export function mainnetFingerprint() {
  return `${consensusFingerprint(MAGIC_MAINNET)}:GENESIS=${GENESIS_MAINNET}`;
}

/** Second key. SHEAR_MAINNET_EMIT=1 alone is not enough. */
export const MAINNET_EMIT_CONFIRM = 'I_UNDERSTAND_SHEAR_MAINNET';

export function mainnetEmitConfirmed() {
  return String(process.env.SHEAR_MAINNET_EMIT_CONFIRM || '').trim() === MAINNET_EMIT_CONFIRM;
}

export function mainnetMayEmit(nowMs = Date.now()) {
  if (String(process.env.SHEAR_MAINNET_EMIT || '').trim() !== '1') return false;
  if (!mainnetEmitConfirmed()) return false;
  return Number(nowMs) >= GENESIS_MAINNET_MS;
}

export function consensusLaw(magic) {
  const book = magic == null || magic === '' ? '' : String(magic);
  return {
    bookLawId: BOOK_LAW_ID,
    productVersion: PRODUCT_VERSION,
    minerVersion: MINER_VERSION,
    bookLawFingerprint: book ? consensusFingerprint(book) : '',
    hashCommitOnAccept: HASH_COMMIT_ON_ACCEPT,
    hashTxCollate: HASH_TX_COLLATE,
    hashTxConfirmOnBlock: HASH_TX_CONFIRM_ON_BLOCK,
    userTxConfirmOnBlock: USER_TX_CONFIRM_ON_BLOCK,
    minerMintOnly: MINER_MINT_ONLY,
    hashTxLive: HASH_TX_LIVE,
    hashBonusNanos: HASH_BONUS_NANOS,
    blockSubsidyNanos: BLOCK_SUBSIDY_NANOS,
    potStartNanos: BLOCK_SUBSIDY_NANOS,
    potFloorNanos: POT_FLOOR_NANOS,
    epochDaysTestnet: EPOCH_DAYS_TESTNET,
    epochDaysMainnet: EPOCH_DAYS_MAINNET,
    magicMainnet: MAGIC_MAINNET,
    destHrp: DEST_HRP,
    feeTauMs: FEE_TAU_MS,
    feeTargetWeight: FEE_TARGET_WEIGHT,
    feeSplitFinderBps: FEE_SPLIT_FINDER_BPS,
    leafALayout: LEAF_A_LAYOUT,
    leafBLayout: LEAF_B_LAYOUT,
    spendableConfirmations: SPENDABLE_CONFIRMATIONS,
    minConfirmsPolicy: MIN_CONFIRMS_POLICY,
    reserveFeeFirst: RESERVE_FEE_FIRST,
    hashFn: HASH_FN,
    rxMode: RX_MODE,
    rxSalt: RX_SALT,
    shearkMinerName: SHEARK_MINER_NAME,
    shearkMinerVersion: SHEARK_MINER_VERSION,
    magicTestnet: MAGIC_TESTNET,
    magicTestnetV1: MAGIC_TESTNET_V1,
    genesisMainnet: GENESIS_MAINNET,
    mainnetFingerprint: mainnetFingerprint(),
  };
}
/** Reserve may mint the reserve reward. Extra mint is Reserve-only. */
export const RESERVE_PROGRAM = 'shear-reserve-v1';
/** Dead program id. extraMintAllowed is always false. */
export const JOIN_PROGRAM = 'shear-join-v1';
export const JOIN_KIND_GENESIS = 'join-genesis';
export const JOIN_WINDOW_DAYS = 0;
export const JOIN_WINDOW_MS = 0;
/** Protocol units per coin (11 decimals). */
export const PRIOR_UNITS_PER_COIN = 100_000_000_000;
export const PRIOR_TO_SHEAR_UNITS = NANOS_PER_SHE / PRIOR_UNITS_PER_COIN;
export const PI_SHE_NANOS = 314159265358; // floor(π × 10^11) SHE in protocol units
/** Default book is testnet (4-day epochs). Mainnet fingerprint uses 150. */
export const RESERVE_EPOCH_DAYS = EPOCH_DAYS_TESTNET;
/** Testnet stake window: the last quarter of the 4-day epoch, which is 1 day. */
export const RESERVE_JOIN_CUTOFF_DAYS = 1;
export const REWARD_DENOM_DAYS = EPOCH_DAYS_MAINNET;
export const INTEREST_DENOM_DAYS = REWARD_DENOM_DAYS;
export const ORACLE_MAX_AGE_MS = 14 * 86_400_000;
export const RESERVE_EPOCH_MS = RESERVE_EPOCH_DAYS * 86_400_000;
export const RESERVE_JOIN_CUTOFF_MS = RESERVE_JOIN_CUTOFF_DAYS * 86_400_000;
export const HASH_BONUS_VOTE_DELTA = HASH_BONUS_VOTE_DELTA_NANOS / NANOS_PER_SHE;

/** Public amount frame: nine fractional digits. Sub-display dust stays on the sealed book. */
const PUBLIC_SCALE = 10 ** SHE_PUBLIC_DIGITS;
const PUBLIC_ZERO = `0.${'0'.repeat(SHE_PUBLIC_DIGITS)}`;

export function formatShe(n) {
  const v = Number(n);
  if (!Number.isFinite(v)) return PUBLIC_ZERO;
  const trunc = (v < 0 ? Math.ceil(v * PUBLIC_SCALE - 1e-9) : Math.floor(v * PUBLIC_SCALE + 1e-9)) / PUBLIC_SCALE;
  if (trunc === 0 && v !== 0) return (v < 0 ? '-' : '') + PUBLIC_ZERO;
  const s = trunc.toFixed(SHE_PUBLIC_DIGITS);
  if (new RegExp(`^-?\\d+\\.${'0'.repeat(SHE_PUBLIC_DIGITS)}$`).test(s)) return String(Math.trunc(trunc));
  return s;
}

/** Wrapped SHE / ticker SHE on a foreign programme never extra-mints. */
export function wrapMintForbidden(tx) {
  const kind = String(tx?.kind || '').toLowerCase();
  const id = String(tx?.programId || '').toLowerCase();
  const ticker = String(tx?.ticker || tx?.symbol || tx?.asset || '').toLowerCase();
  if (kind === 'wrap' || kind === 'wrapped' || kind === 'wshe' || kind === 'wrapped-she') return true;
  if (id.includes('wrap') || id.includes('wshe') || id.includes('wrapped-she')) return true;
  if (ticker === 'wshe' || ticker === 'wrapped-she' || ticker === 'wrapped she') return true;
  if (ticker === 'she' && id && id !== RESERVE_PROGRAM) return true;
  return false;
}

export function extraMintAllowed(programId, opts = {}) {
  const id = String(programId || '');
  const kind = String(opts.kind || '');
  // The Reserve is the only vortice that extra-mints SHE (reserve reward, per lock).
  if (id === RESERVE_PROGRAM) {
    if (opts.alreadyMinted || opts.preMint) return false;
    if (kind === 'lock' || kind === 'vote' || kind === 'claim') return false;
    // Fee-bank shortfall is not a reward. A feeFirst request never mints.
    if (opts.feeFirst) return false;
    // A reward-claim mints the committed reward once. The old `claim` kind does not.
    if (kind !== 'withdraw' && kind !== 'reserve-reward' && kind !== 'reward-claim') return false;
    return true;
  }
  return false;
}

export function packBits(bitsFp) {
  const n = Number(bitsFp);
  if (!Number.isFinite(n)) return GENESIS_BITS_PACKED;
  const fp = Math.max(LIVE_MIN_BITS, Math.min(MAX_BITS, n));
  return Math.round(fp * BITS_FP_SCALE) >>> 0;
}

export function unpackBits(packed) {
  const n = Number(packed);
  if (!Number.isFinite(n) || n <= 0) return GENESIS_BITS;
  // Packed Q16.16 is always ≥ 2^16. Integer 4…256 is the live floor/ceiling.
  if (n <= MAX_BITS) return Math.max(LIVE_MIN_BITS, Math.min(MAX_BITS, n));
  if (n < BITS_FP_SCALE) return MAX_BITS;
  return Math.max(LIVE_MIN_BITS, Math.min(MAX_BITS, n / BITS_FP_SCALE));
}

export function isPackedBits(bits) {
  return Number(bits) >= BITS_FP_SCALE;
}

export function clampBits(bits) {
  const n = Number(bits);
  if (n === Infinity) return packBits(MAX_BITS);
  if (!Number.isFinite(n) || n <= 0) return GENESIS_BITS_PACKED;
  if (n <= MAX_BITS) return packBits(Math.max(LIVE_MIN_BITS, Math.min(MAX_BITS, n)));
  if (n < BITS_FP_SCALE) return packBits(MAX_BITS);
  return packBits(unpackBits(n));
}

function divRoundNearest(numer, denom) {
  const neg = numer < 0n;
  const abs = neg ? -numer : numer;
  const q = (abs + denom / 2n) / denom;
  return neg ? -q : q;
}

/**
 * Genesis-anchored aserti3-2d.
 * next_bits = anchor_bits + ((h - h_anchor)·T - (t - t_anchor)) / τ
 * in Q16.16, rounded half away from zero.
 * Higher bits are harder. A late block is easier. The anchor is the
 * canonical genesis header, never the parent bits, so an emergency ease
 * on the parent does not stick.
 */
export function asertNextBits({
  anchorBits = GENESIS_BITS_PACKED,
  anchorTimeMs,
  anchorHeight = 1,
  blockTimeMs,
  blockHeight,
  parentTimeMs = null,
} = {}) {
  const anchorT = Math.floor(Number(anchorTimeMs));
  const blockT = Math.floor(Number(blockTimeMs));
  const height = Math.floor(Number(blockHeight));
  const anchorH = Math.floor(Number(anchorHeight));
  if (!Number.isFinite(anchorT) || !Number.isFinite(blockT) || !Number.isFinite(height) || !Number.isFinite(anchorH)) {
    return { ok: false, reason: 'asert_anchor' };
  }
  if (height <= anchorH) return { ok: false, reason: 'asert_anchor' };
  const heightDelta = BigInt(height - anchorH);
  const timeDelta = BigInt(blockT - anchorT);
  const numer = heightDelta * BigInt(TARGET_BLOCK_INTERVAL_MS) - timeDelta;
  const deltaQ = divRoundNearest(numer * BigInt(BITS_FP_SCALE), BigInt(ASERT_HALFLIFE_MS));
  const minQ = BigInt(Math.round(LIVE_MIN_BITS * BITS_FP_SCALE));
  const maxQ = BigInt(Math.round(MAX_BITS * BITS_FP_SCALE));
  let nextQ = BigInt(clampBits(anchorBits)) + deltaQ;
  if (nextQ < minQ) nextQ = minQ;
  if (nextQ > maxQ) nextQ = maxQ;
  const packed = Number(nextQ);
  let easeBits = 0;
  let eased = packed;
  if (parentTimeMs != null && Number.isFinite(Number(parentTimeMs))) {
    const gap = blockT - Math.floor(Number(parentTimeMs));
    const trigger = ASERT_EMERGENCY_GAP_FACTOR * TARGET_BLOCK_INTERVAL_MS;
    if (gap > trigger) {
      const raw = Math.log2(gap / trigger);
      easeBits = Math.min(ASERT_EMERGENCY_EASE_MAX, Math.max(0, raw));
      let easedQ = nextQ - BigInt(Math.round(easeBits * BITS_FP_SCALE));
      if (easedQ < minQ) easedQ = minQ;
      eased = Number(easedQ);
    }
  }
  return { ok: true, packed, eased, easeBits };
}

/** Exact ASERT, or [eased, packed] when own-timestamp emergency ease applies. */
export function bitsAcceptAsert(gotPacked, quote) {
  const got = Number(gotPacked);
  if (!quote?.ok || !Number.isFinite(got)) return false;
  if (quote.easeBits > 0) return got <= quote.packed && got >= quote.eased;
  return got === quote.packed;
}

/**
 * Median of the last ASERT_CURVE_WINDOW sealed gaps, padded with T.
 * Not the v12 difficulty step. Kept so MTP-style callers and old
 * diagnostics still have a median. Consensus bits use asertNextBits.
 */
export function medianIntervalMs(gaps) {
  const window = ASERT_CURVE_WINDOW;
  const raw = Array.isArray(gaps) ? gaps : [];
  const tail = raw.slice(-window);
  const samples = [];
  for (const g of tail) {
    const n = Number(g);
    samples.push(Number.isFinite(n) && n > 0 ? n : TARGET_BLOCK_INTERVAL_MS);
  }
  while (samples.length < window) samples.push(TARGET_BLOCK_INTERVAL_MS);
  const sorted = samples.slice().sort((a, b) => a - b);
  return sorted[(sorted.length - 1) >> 1];
}

/**
 * Retired single-gap step. v12 consensus does not call this.
 * Testnet harden and ease lids are 0, so the result does not move.
 * Verify, template, and retarget call asertNextBits.
 * A gap shorter than the stall cap cannot park on LIVE_MIN_BITS.
 */
export function nextBits(previousBits, intervalMs, magic) {
  if (magic == null || magic === '') throw new Error('book_required');
  const prev = unpackBits(clampBits(previousBits));
  let seen = Number(intervalMs);
  if (!Number.isFinite(seen) || seen <= 0) seen = TARGET_BLOCK_INTERVAL_MS;
  else if (seen < 1) seen = 1;
  const cap = ASERT_HALFLIFE_MS * 8;
  const stalled = seen >= cap;
  if (seen > cap) seen = cap;
  let delta = 0;
  if (seen !== TARGET_BLOCK_INTERVAL_MS) {
    const gain = TARGET_BLOCK_INTERVAL_MS / ASERT_HALFLIFE_MS;
    delta = Math.log2(TARGET_BLOCK_INTERVAL_MS / seen) * gain;
  }
  const harden = asertHardenMax(magic);
  if (delta > harden) delta = harden;
  const ease = asertEaseMax(magic);
  if (delta < -ease) delta = -ease;
  let next = prev + delta;
  if (!stalled && next <= LIVE_MIN_BITS) {
    next = LIVE_MIN_BITS + (1 / BITS_FP_SCALE);
  }
  return packBits(next);
}

/** Unpacked work bits in [LIVE_MIN_BITS, MAX_BITS] for HUD and clamps. */
export function displayBits(packed) {
  return unpackBits(clampBits(packed));
}

/**
 * @deprecated Single-gap helper. Not the verify or template want-bits path.
 * Those call nextBits(parentBits, medianIntervalMs(sealed gaps)).
 * A child stamp passed here does not set this block's consensus bits.
 */
export function bitsForBlock(parentBits, parentTimestamp, blockTimestamp, magic) {
  if (magic == null || magic === '') throw new Error('book_required');
  return nextBits(parentBits, Number(blockTimestamp) - Number(parentTimestamp), magic);
}

/**
 * Template time for the next header. Pool policy — not consensus.
 * Verifiers only see the sealed header timestamp.
 *
 * Never after wall (the old parent+90s template ran headers hours ahead).
 * Never before parent. Clock skew `wall < parent` stamps parent+1.
 * `wallIntervalMs` is accepted for callers and ignored: wall is the interval.
 */
export function templateStampMs(parentTimestamp, now = Date.now(), wallIntervalMs = null, mtpTimestamp = null) {
  void wallIntervalMs;
  const wall = Number(now);
  const parent = Number(parentTimestamp);
  if (!Number.isFinite(wall)) return Date.now();
  if (!Number.isFinite(parent)) return wall;
  // verifyBlock requires ts > parentTs. A 1ms gap is one fast parent step.
  let stamp = wall <= parent ? parent + 1 : wall;
  if (mtpTimestamp != null && Number.isFinite(Number(mtpTimestamp))) {
    const cap = Number(mtpTimestamp) + MTP_FUTURE_MS;
    if (stamp > cap) stamp = cap;
    if (stamp <= parent && cap > parent) stamp = parent + 1;
  }
  return stamp;
}

export function blockWork(bits) {
  const fp = unpackBits(clampBits(bits));
  return 2 ** fp;
}

/** Consensus chain work. 2^{bits_fp} as bigint. */
export function blockWorkBig(bits) {
  const fp = unpackBits(clampBits(bits));
  const i = Math.floor(fp);
  const f = fp - i;
  const num = BigInt(Math.round((2 ** f) * 2 ** 48));
  return (1n << BigInt(i)) * num / (1n << 48n);
}

/** Median of timestamps (MTP window). */
export function medianTimePast(timestamps = []) {
  const ts = [...timestamps].map((t) => Number(t)).filter((n) => Number.isFinite(n)).sort((a, b) => a - b);
  if (!ts.length) return 0;
  return ts[Math.floor((ts.length - 1) / 2)];
}
