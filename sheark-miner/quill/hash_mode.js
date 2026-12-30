// The miner starts on the full dataset when that, and one cache, fit in the free
// memory. The sizes are the ones the hash library was built with
// (crypto/randomx/src/configuration.h). Fast mode keeps one dataset and one cache,
// plus one scratchpad for each thread. Light mode keeps a cache and a scratchpad
// for every thread. A count the user gave is kept. An unset count is lowered, with
// one line, only when neither mode fits.
export const FULL_DATASET_BYTES = 268435456 + 4194304;
export const CACHE_BYTES = 131072 * 1024;
export const SCRATCH_BYTES = 2097152;
export const LIGHT_THREAD_BYTES = CACHE_BYTES + SCRATCH_BYTES;

const LIGHT_LINE = 'Not enough free memory for the fast mode, so this miner hashes the light way.';

export const fastBytes = (threads) => FULL_DATASET_BYTES + CACHE_BYTES + SCRATCH_BYTES * threads;
export const lightBytes = (threads) => LIGHT_THREAD_BYTES * threads;

const words = (n) => `${n} ${n === 1 ? 'thread' : 'threads'}`;

// asked: a count the user gave, kept as it is. Otherwise cpus, never above max.
// freeBytes: what is free. Fast mode when it fits, else light mode, else a lower
// unset count. The line is one sentence, or null when nothing needs saying.
export function fitPlan({ asked, cpus, freeBytes, max = 256 }) {
  const fixed = asked !== null && asked !== undefined;
  let wanted = fixed ? asked : (Number.isSafeInteger(cpus) && cpus > 0 ? cpus : 1);
  if (!fixed) {
    if (wanted > max) wanted = max;
    if (wanted < 1) wanted = 1;
  }
  const fastOk = (n) => Number.isFinite(n) && n >= 1 && Number.isFinite(freeBytes) && fastBytes(n) <= freeBytes;
  const lightOk = (n) => Number.isFinite(n) && n >= 1 && Number.isFinite(freeBytes) && lightBytes(n) <= freeBytes;
  if (fixed) {
    if (fastOk(wanted)) return { threads: wanted, mode: 'jit-full', line: null };
    // The light way, only when it fits or it needs less than the fast way.
    // From four threads the fast way is the smaller one: keep it, and say so.
    if (lightOk(wanted) || lightBytes(wanted) < fastBytes(wanted)) return { threads: wanted, mode: 'jit', line: LIGHT_LINE };
    return { threads: wanted, mode: 'jit-full', line: `Free memory is short for ${words(wanted)}, so this miner keeps the fast way.` };
  }
  if (fastOk(wanted)) return { threads: wanted, mode: 'jit-full', line: null };
  if (lightOk(wanted)) return { threads: wanted, mode: 'jit', line: LIGHT_LINE };
  let n = Number.isFinite(wanted) && wanted >= 1 ? Math.floor(wanted) : 1;
  while (n > 1 && !fastOk(n) && !lightOk(n)) n -= 1;
  if (fastOk(n)) {
    return { threads: n, mode: 'jit-full', line: `Not enough free memory for ${words(wanted)}, so this miner uses ${words(n)}.` };
  }
  return { threads: n, mode: 'jit', line: `Not enough free memory for ${words(wanted)}, so this miner uses ${words(n)} the light way.` };
}

// freeBytes: memory that is free. opts.threads: the count wanted. opts.fixed: the
// user gave that count, so it is not lowered.
export function chooseHashMode(freeBytes, opts = {}) {
  const threads = Number.isSafeInteger(opts.threads) && opts.threads >= 1 ? opts.threads : 1;
  const plan = fitPlan({
    asked: opts.fixed ? threads : null,
    cpus: threads,
    freeBytes,
  });
  return { mode: plan.mode, line: plan.line };
}
