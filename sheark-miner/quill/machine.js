// ShearK-Miner on Shear's Quantum-Immune Ledger Locks: the machine it runs on.
// What to say when the thread count is above the machine's cores or its memory,
// and how many headers one batch holds for that count.

import { fastBytes, fitPlan, lightBytes } from './hash_mode.js';

const MiB = 1024 * 1024;

// The most hash threads the library will take. A given count is never raised or lowered.
// No count means the machine's own threads, and fewer only when the memory cannot hold them.
export const THREADS_MAX = 256;

// What to tell of `threads` hash threads on a machine of `cpus` threads and `totalMem` bytes.
// mode 'jit-full' or 'jit' uses that mode's real size. With no mode, each thread is taken
// to hold `workerBytes` (null when unknown). A list of lines, empty when none.
export function threadNotes({ threads, cpus, workerBytes, totalMem, mode }) {
  const notes = [];
  if (Number.isSafeInteger(cpus) && cpus > 0 && threads > cpus) {
    notes.push(`${threads} threads is more than the ${cpus} this machine runs at once: the extra threads take turns and add little`);
  }
  const cost = mode === 'jit-full' ? fastBytes(threads) : mode === 'jit' ? lightBytes(threads) : (Number.isFinite(workerBytes) ? threads * workerBytes : NaN);
  if (Number.isFinite(cost) && Number.isFinite(totalMem) && cost > 0.8 * totalMem) {
    notes.push(`${threads} threads take about ${Math.round(cost / MiB)} MiB of memory, more than 80% of the ${Math.round(totalMem / MiB)} MiB this machine has`);
  }
  return notes;
}

// The headers of one batch: 64 for each hash thread, as the 256 of the usual four threads are,
// and never more than `most` (what the library takes). On one thread a batch of 256 takes many
// seconds on a slow machine: a new tip, a share's answer and Ctrl+C would wait that long.
export const BATCH_PER_THREAD = 64;
export const batchFor = (threads, most = 256) => Math.max(1, Math.min(most, BATCH_PER_THREAD * threads));

// `asked` is the count from --threads or SHEAR_THREADS, or null when neither was given.
// A given count is kept. With `freeBytes`, the count is what fits in that free memory,
// fast mode when it fits and the light way otherwise, and lower only when neither fits.
// With no `freeBytes`, the count is `cpus`, and less when `workerBytes` will not fit in
// 80% of `totalMem`, never above THREADS_MAX.
export function miningCount({ asked, cpus, workerBytes, totalMem, freeBytes }) {
  if (freeBytes != null) return fitPlan({ asked, cpus, freeBytes, max: THREADS_MAX }).threads;
  if (asked !== null && asked !== undefined) return asked;
  let n = Number.isSafeInteger(cpus) && cpus > 0 ? cpus : 1;
  if (Number.isFinite(workerBytes) && workerBytes > 0 && Number.isFinite(totalMem) && totalMem > 0) {
    const fit = Math.floor((0.8 * totalMem) / workerBytes);
    if (fit < n) n = fit;
  }
  if (n < 1) n = 1;
  if (n > THREADS_MAX) n = THREADS_MAX;
  return n;
}
