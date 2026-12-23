// Quantum-resistant coin rules: the Reserve's public rules (whitepaper section 10): the epoch
// clock, the periods a lock is held for, and the ballot on the hash bonus. The lock transaction
// itself is lock.js. Stake claims, private votes and withdrawals: docs/qr/QR-DESIGN.md section 25.
import { RESERVE_LOCK_UNITS, QR_NETWORKS, QR_REGTEST_NAME } from './params.js';

export const BLOCKS_PER_DAY = 960;
export const RESERVE_PERIODS = 16;
// Each lock may cast up to eight ballots in an epoch; the last one counts.
export const BALLOTS_PER_LOCK = 8;

// The Reserve rate is whole basis points per epoch. The initial rate is a setting of each
// network. 281 is a placeholder on all three (ruling C-836): the figure the Reserve specs attest
// (specs/reserve-note.md); the mainnet figure is decided nearer launch.
export const RESERVE_RATE_GENESIS_BPS = 281;
export const RESERVE_RATE_MAX_BPS = 10_000;

// A network's Reserve settings. Its clock, in blocks: the epoch, the rollover grace window at
// the start of period 1, the cutoff at the end of the epoch, and how long votes stay open.
// And its initial rate, in basis points.
const days = (n) => n * BLOCKS_PER_DAY;
// The ruled clocks (C-832). Testnet: 4-day epochs (3,840 blocks, 16 periods of 240), 80 blocks
// of grace, the last 480 blocks are the cutoff, votes open for the first 3,360 blocks.
export const RESERVE_TESTNET = Object.freeze({ epochBlocks: days(4), graceBlocks: 80, cutoffBlocks: 480, voteBlocks: 3_360, initialRateBps: RESERVE_RATE_GENESIS_BPS });
// Mainnet (whitepaper 3.3): 150-day epochs (144,000 blocks, 16 periods of 9,000), 1,920 blocks
// of grace, the last 28 days are the cutoff, votes open for the first 122 days.
export const RESERVE_MAINNET = Object.freeze({ epochBlocks: days(150), graceBlocks: 1_920, cutoffBlocks: days(28), voteBlocks: days(122), initialRateBps: RESERVE_RATE_GENESIS_BPS });
// The developer network: 480-block epochs (16 periods of 30 blocks), 10 blocks of grace, the last
// 60 blocks are the cutoff, votes open for the first 420 blocks.
export const RESERVE_REGTEST = Object.freeze({ epochBlocks: 480, graceBlocks: 10, cutoffBlocks: 60, voteBlocks: 420, initialRateBps: RESERVE_RATE_GENESIS_BPS });

// The Reserve settings of the network called `name`. A node takes its ledger's settings from
// here; a name that is not a network has none, and nothing stands in for them.
const SETTINGS = new Map([[QR_NETWORKS.testnet.name, RESERVE_TESTNET], [QR_NETWORKS.mainnet.name, RESERVE_MAINNET], [QR_REGTEST_NAME, RESERVE_REGTEST]]);
export function reserveSettings(name) {
  const settings = typeof name === 'string' ? SETTINGS.get(name) : undefined;
  if (!settings) throw new Error('qr_reserve_net');
  return settings;
}

function netOk(net) {
  const ok = net && [net.epochBlocks, net.graceBlocks, net.cutoffBlocks, net.voteBlocks].every((n) => Number.isSafeInteger(n) && n >= 0)
    && net.epochBlocks >= RESERVE_PERIODS && net.epochBlocks % RESERVE_PERIODS === 0
    && net.graceBlocks <= net.epochBlocks / RESERVE_PERIODS && net.cutoffBlocks <= net.epochBlocks && net.voteBlocks <= net.epochBlocks
    // The vote window ends where the cutoff begins (QLedger.voteEpoch reads it so).
    && net.voteBlocks + net.cutoffBlocks === net.epochBlocks
    && Number.isSafeInteger(net.initialRateBps) && net.initialRateBps >= 0 && net.initialRateBps <= RESERVE_RATE_MAX_BPS;
  if (!ok) throw new Error('qr_reserve_net');
  return net;
}

// Where block `height` sits on a clock of epochs that follow each other with no wait, block 1
// opening epoch 0. Inside one Reserve epoch, `height` is the block's number in that epoch (the
// ledger records where each epoch starts: epoch 0 at block 0, every later one with the block
// that holds the first lock deposit after the epoch before it ended; ledger.js). The block pot
// steps on this clock counted from genesis, whatever the Reserve does (payout.js).
export function reserveClock(height, net) {
  netOk(net);
  if (!Number.isSafeInteger(height) || height < 1) throw new Error('qr_reserve_height');
  const at = (height - 1) % net.epochBlocks;
  return {
    epoch: Math.floor((height - 1) / net.epochBlocks),
    period: Math.floor(at / (net.epochBlocks / RESERVE_PERIODS)) + 1,
    grace: at < net.graceBlocks,
    cutoff: at >= net.epochBlocks - net.cutoffBlocks,
    voteOpen: at < net.voteBlocks,
  };
}

// The first period a lock made at `height` is held for in full: period 1 if it was made inside
// the grace window, else the period after the one it was made in; a lock made in the cutoff
// accrues nothing that epoch and starts with period 1 of the next.
export function firstPeriodHeld(height, net) {
  const c = reserveClock(height, net);
  if (c.grace) return { epoch: c.epoch, period: 1 };
  if (c.cutoff || c.period === RESERVE_PERIODS) return { epoch: c.epoch + 1, period: 1 };
  return { epoch: c.epoch, period: c.period + 1 };
}

// The terms of a lock made in block `block` of Reserve epoch `epoch` (block 1 is the epoch's
// first), as its first leaf carries them (reserve_tx.js): the first epoch it may be withdrawn in
// (the one after it was made), and the first period it is held for in full. Periods are
// numbered 16 an epoch: epoch e has periods 16e to 16e + 15. A lock votes from the epoch it was
// made in: a vote names the epoch its ballot's result takes effect in, never before that one
// (ledger.js, C-1014).
export function lockTerms(epoch, block, net) {
  if (!Number.isSafeInteger(epoch) || epoch < 0) throw new Error('qr_reserve_epoch');
  if (!Number.isSafeInteger(block) || block < 1 || block > netOk(net).epochBlocks) throw new Error('qr_reserve_height');
  const first = firstPeriodHeld(block, net);
  return { unlock: BigInt(epoch + 1), next: BigInt((epoch + first.epoch) * RESERVE_PERIODS + first.period - 1) };
}

// A rate is fixed for an epoch before it begins and never changed after.
export function reserveRateOk(bps) {
  if (!Number.isSafeInteger(bps) || bps < 0 || bps > RESERVE_RATE_MAX_BPS) throw new Error('qr_reserve_rate');
  return bps;
}

// The rule a ledger fixes each epoch's rate by, from the rate of the epoch before (null for
// epoch 0) and the network's settings: the network's initial rate, carried forward. The rule is
// given nothing else. No ballot, count or result reaches it: a vote never sets the rate
// (whitepaper section 10; ruling C-838). Whatever the rule, a rate once fixed stands.
export function reserveRateRule(epoch, prev, net) {
  return prev ?? netOk(net).initialRateBps;
}

// The locked return of one lock of `unit` rho for one full period at `bps`: a sixteenth of the
// epoch's rate, rounded down to a whole rho.
export function periodReturnRho(unit, bps) {
  if (!RESERVE_LOCK_UNITS.includes(unit)) throw new Error('qr_lock_unit');
  return (unit * BigInt(reserveRateOk(bps))) / (10_000n * BigInt(RESERVE_PERIODS));
}

// The ballot's result: 'up', 'down' or 'hold' (whitepaper section 10; owner rulings C-799 and
// C-801 to C-804). The choice with a unique larger count wins, even by one vote; a tie for
// first, or no votes at all, holds. There is no quorum and no two-thirds bar: the locks live at
// any point the ballot was open bound the count and nothing more. A vote counts in the epoch it
// is cast in, unless it is cast inside that epoch's cutoff: then it counts for the next epoch
// (whitepaper 3.3.3 section 10; ledger.js).
export function tallyBallot({ live, up, hold, down }) {
  // A count is a whole number: a bigint, or a safe integer Number. Anything else is refused as
  // a count, not left to BigInt to throw a RangeError (C-933 item 7).
  const whole = (n) => {
    if (typeof n === 'bigint') return n;
    if (Number.isSafeInteger(n)) return BigInt(n);
    throw new Error('qr_ballot_count');
  };
  const [l, u, h, d] = [live, up, hold, down].map(whole);
  if ([l, u, h, d].some((n) => n < 0n) || u + h + d > l) throw new Error('qr_ballot_count');
  if (u > h && u > d) return 'up';
  if (d > h && d > u) return 'down';
  return 'hold';
}

// The hash bonus never falls below 1 rho per unit of share work (owner ruling C-792): a passed
// down ballot at the floor leaves it there.
export const HASH_BONUS_FLOOR_RHO = 1n;

// A passed ballot moves the hash bonus by 1 rho, never below the floor.
export function stepHashBonus(rho, result) {
  if (result === 'up') return rho + 1n;
  if (result === 'down' && rho > HASH_BONUS_FLOOR_RHO) return rho - 1n;
  return rho;
}
