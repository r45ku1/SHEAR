import { MAGIC_MAINNET, MAGIC_REGTEST } from './reserve_books.js';
/**
 * Epoch-indexed block pot. Testnet 4-day / mainnet 150-day clocks.
 * Votes and the Reserve oracle cannot move this schedule.
 */
export const MS_PER_DAY = 86_400_000;
/** 90-second blocks. 960 blocks a day on every book. Not a hello token. */
export const EPOCH_DAY_BLOCKS = MS_PER_DAY / 90_000;
export const EPOCH_DAYS_TESTNET = 4;
export const EPOCH_DAYS_MAINNET = 150;
/**
 * C-881: regtest, the developer network (C-735), has a 64-block epoch: 16
 * claim periods of 4 blocks, the late-lock cutoff its last quarter (16
 * blocks). Testnet and mainnet keep their day counts.
 */
export const EPOCH_BLOCKS_REGTEST = 64;
/** The nominal block step an epoch's clock span is counted in. */
export const EPOCH_BLOCK_MS = 90_000;
export const POT_START_NANOS = 100_000_000_000;
export const POT_STEP_NANOS = 1_000_000_000;
export const POT_FLOOR_NANOS = 20_000_000_000;
export const POT_EPOCHS_TO_FLOOR = 80;
export { MAGIC_MAINNET };

/**
 * The epoch width in blocks (C-798: the epoch is a block count from genesis).
 * r46b S46b-1: it comes from a named book only. No book is book_required,
 * never the testnet's width. Mainnet cannot shorten epochs; magic is the only
 * switch. Every module that reads an epoch width reads it here.
 */
export function epochBlocks(magic) {
  if (magic == null || magic === '') throw new Error('book_required');
  if (String(magic) === MAGIC_MAINNET) return EPOCH_DAYS_MAINNET * EPOCH_DAY_BLOCKS;
  if (String(magic) === MAGIC_REGTEST) return EPOCH_BLOCKS_REGTEST;
  return EPOCH_DAYS_TESTNET * EPOCH_DAY_BLOCKS;
}

/**
 * The epoch in days. Whole on testnet (4) and mainnet (150); the regtest
 * epoch is 64 blocks, a fraction of a day, so no caller sizes a width from
 * this: widths come from epochBlocks.
 */
export function epochDaysForMagic(magic) {
  return epochBlocks(magic) / EPOCH_DAY_BLOCKS;
}

export function epochDays(magic) {
  return epochDaysForMagic(magic);
}

export function epochMs(magic) {
  return epochBlocks(magic) * EPOCH_BLOCK_MS;
}

/** Mainnet stake reward closes this many days before the epoch ends. */
export const STAKE_CUTOFF_DAYS_MAINNET = 28;
/** Testnet stake reward closes for the last quarter of the epoch. */
export const STAKE_CUTOFF_QUARTER_DEN = 4;

/**
 * Time still left in the epoch that a new lock must have in order to earn
 * a stake reward. Mainnet is the last 28 days. Testnet is the last quarter.
 */
export function joinCutoffMs(magic) {
  if (String(magic) === MAGIC_MAINNET) return STAKE_CUTOFF_DAYS_MAINNET * MS_PER_DAY;
  return Math.floor(epochMs(magic) / STAKE_CUTOFF_QUARTER_DEN);
}

export function joinCutoffDays(magic) {
  return Math.floor(joinCutoffMs(magic) / MS_PER_DAY);
}

/**
 * The epoch a height is in. `epochBlocks` is the width (epochBlocks(magic));
 * a caller with whole days may pass `epochDays` instead.
 */
export function vortexEpochIndex({ epochBlocks: blocks, epochDays: days, height } = {}) {
  const h = Math.floor(Number(height));
  if (!Number.isInteger(h) || h < 0) return 0;
  const width = blocks != null ? Number(blocks) : Number(days) * EPOCH_DAY_BLOCKS;
  if (!Number.isInteger(width) || width <= 0) return 0;
  return Math.floor(h / width);
}

export function potSubsidyNanos(epoch) {
  const e = Math.max(0, Math.floor(Number(epoch) || 0));
  const raw = POT_START_NANOS - e * POT_STEP_NANOS;
  return raw > POT_FLOOR_NANOS ? raw : POT_FLOOR_NANOS;
}

export function nextPotNanos(epoch) {
  return potSubsidyNanos(Math.floor(Number(epoch) || 0) + 1);
}

export function potSubsidyAt({ magic, height } = {}) {
  return potSubsidyNanos(vortexEpochIndex({ epochBlocks: epochBlocks(magic), height }));
}

export function potSchedPin(days) {
  const d = Number(days);
  return `lin-epoch:start=${POT_START_NANOS}:step=${POT_STEP_NANOS}:floor=${POT_FLOOR_NANOS}:epochDays=${d}`;
}

/**
 * The schedule pin of a book. Testnet and mainnet name whole days, as they
 * always have; the 64-block regtest epoch names its blocks (C-881).
 */
export function potSchedPinFor(magic) {
  if (String(magic) === MAGIC_REGTEST) {
    return `lin-epoch:start=${POT_START_NANOS}:step=${POT_STEP_NANOS}:floor=${POT_FLOOR_NANOS}:epochBlocks=${epochBlocks(magic)}`;
  }
  return potSchedPin(epochDays(magic));
}

export function epochView({ nowMs, genesisMs, magic, height } = {}) {
  const days = epochDays(magic);
  const g = Number(genesisMs) || 0;
  const t = Number(nowMs) || 0;
  const epoch = vortexEpochIndex({ epochBlocks: epochBlocks(magic), height });
  const pot = potSubsidyNanos(epoch);
  const span = epochMs(magic);
  const elapsed = Math.max(0, t - g);
  const into = span > 0 ? elapsed % span : 0;
  return {
    epoch,
    epochDays: days,
    potNanos: pot,
    nextPotNanos: nextPotNanos(epoch),
    floorNanos: POT_FLOOR_NANOS,
    tailActive: pot <= POT_FLOOR_NANOS,
    remainMs: span > 0 ? span - into : 0,
    genesisMs: g,
  };
}

/**
 * The stamp of the chain's first block: `blocks[0]`'s header, else
 * `fallbackHeader`. 0 when the caller has no first header to give, which the
 * caller settles (a height-1 template is its own genesis).
 *
 * r46c N2-c: a header that is there and does not decode is not read. It
 * throws chain state (`genesis_header`); it is never 0, which a template took
 * for "the chain starts now" and paid the epoch-0 pot on.
 */
export function chainGenesisMs(blocks, fallbackHeader, decodeHeader) {
  const first = Array.isArray(blocks) && blocks.length ? blocks[0] : null;
  const raw = first?.header || fallbackHeader;
  if (!raw || typeof decodeHeader !== 'function') return 0;
  let header;
  try {
    header = decodeHeader(Buffer.from(raw));
  } catch {
    const err = new Error('genesis_header');
    err.chainState = true;
    err.code = 'chain_state';
    throw err;
  }
  return Number(header.timestamp) || 0;
}
