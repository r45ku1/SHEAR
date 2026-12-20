// Quantum-resistant coin rules: the difficulty rule (whitepaper section 2). Difficulty moves
// block by block towards one block every 90 seconds on an ASERT schedule anchored at genesis:
// a block's target follows from how far its parent's timestamp sits from the ideal schedule,
// one bit (twice the work) for every two hours ahead of it. There is no window to game, and
// a header's own timestamp does not move its own target. Whole numbers only.
import { MAX_TIER } from './share_dag.js';

export const BLOCK_INTERVAL_MS = 90_000n;
export const ASERT_HALFLIFE_MS = 7_200_000n;
// Bits are a base-2 logarithm with 16 fraction bits. Never below 4 bits (as in v12), never
// above what a share tier can state.
export const BITS_ONE = 65_536n;
export const MIN_BITS = 4 * 65_536;
export const MAX_BITS = MAX_TIER * 65_536 + 65_535;

// Rounded to the nearest whole number, a half away from zero.
function divRound(numer, denom) {
  const abs = numer < 0n ? -numer : numer;
  const q = (abs + denom / 2n) / denom;
  return numer < 0n ? -q : q;
}

// The bits of the block after `parent` ({ height, timeMs }) on the chain of `genesis`
// ({ bits, timeMs }). A parent on schedule (genesis time + 90 s x height) gives the genesis bits.
export function bitsAfter(genesis, parent) {
  if (!Number.isSafeInteger(parent.height) || parent.height < 0 || typeof parent.timeMs !== 'bigint' || typeof genesis.timeMs !== 'bigint') throw new Error('qr_difficulty');
  const ahead = BigInt(parent.height) * BLOCK_INTERVAL_MS - (parent.timeMs - genesis.timeMs);
  const next = BigInt(genesis.bits) + divRound(ahead * BITS_ONE, ASERT_HALFLIFE_MS);
  if (next < BigInt(MIN_BITS)) return MIN_BITS;
  if (next > BigInt(MAX_BITS)) return MAX_BITS;
  return Number(next);
}

// The rule as the share DAG takes it: a header's time is after its parent's, and its bits are
// the ones its parent gives.
export function bitsRuleOf(genesis) {
  return (parent, timeMs) => (typeof timeMs === 'bigint' && timeMs > parent.timeMs ? bitsAfter(genesis, parent) : null);
}
