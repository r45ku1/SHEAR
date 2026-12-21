// The timing rules the launch gate holds the chain and the wallet to, written out here from
// their words (Technical Paper, "Anchors and timing"; Owner rulings C-1254, C-1256), not taken
// from the code they check.
//
// Claim: a share credited by the block at height C may be claimed in the block C + 1: the claim
// names the claim tree as block C left it ("one confirmation").
//
// Spend: a note put in the tree by the block at height L may be spent in the block at height H
// when some anchor h holds it: h a multiple of 8, h >= L, and H - h at least 9 (and at most 73).
// A wallet that has read the block at height `seen` shows the note as:
//   Spendable when a spend of it can go in the next block, seen + 1;
//   else Anchoring when it has nine confirmations (seen - L + 1 >= 9);
//   else Pending.
export const STEP = 8;
export const MIN_DEPTH = 9;
export const MAX_DEPTH = 73;
export const CONFIRMATIONS = 9;

// The first height at which a block may spend a note of block L.
export function firstSpendHeight(L) {
  if (!Number.isSafeInteger(L) || L < 1) throw new Error('rule_height');
  for (let H = L + 1; ; H++) {
    for (let h = H - MIN_DEPTH; h >= L && H - h <= MAX_DEPTH; h--) {
      if (h % STEP === 0) return H;
    }
  }
}

// How a wallet that has read block `seen` shows a note of block L: 'spendable', 'anchoring' or
// 'pending'; null before block L.
export function noteClass(L, seen) {
  if (seen < L) return null;
  if (seen + 1 >= firstSpendHeight(L)) return 'spendable';
  return seen - L + 1 >= CONFIRMATIONS ? 'anchoring' : 'pending';
}

// May a claim in the block at height `at` collect a share credited in the block at height C?
export function claimableIn(C, at) {
  return at >= C + 1 && at - C <= MAX_DEPTH;
}

// The ceiling on a node or a pool coming level with a chain of `height` blocks, from its start.
// Each takes the chain from genesis and checks it, so the time grows with the chain, and the
// chain of a gate run is as long as its miners were quick and its earlier layers slow (176, 368
// and 508 blocks in three runs of one head): one fixed number passes or fails by that alone.
// The floor is for a short chain; past it, 1.5 s a block (measured: 0.57 s a block for the pool
// on the gate's host). A node or pool that hangs is still red at the ceiling.
export const LEVEL_MOST_MS = 180_000;
export const LEVEL_BLOCK_MS = 1_500;
export function levelMostMs(height) {
  if (!Number.isSafeInteger(height) || height < 0) throw new Error('launch_gate_level_height');
  return Math.max(LEVEL_MOST_MS, height * LEVEL_BLOCK_MS);
}
