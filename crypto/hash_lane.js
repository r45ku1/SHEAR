/**
 * ShearHash lane for block and share verify.
 * `jit` is RandomX light, the same digest as the interpreter, without the
 * 2 GiB jit-full dataset. SHEAR_HASH_BACKEND is the miner's setting: jit-full
 * there is the one full-dataset miner and does not by itself select a verify
 * dataset. An explicit interpreter request stays on the interpreter.
 * SHEAR_VERIFY_DATASET=full (or 1) opts the node into one full dataset when
 * 2 GiB is available. That dataset is held by the verify lane only. The main
 * process stays on JIT light, so a pool or solo prime cannot build a second
 * one, and it never builds one on the main event loop.
 */
import os from 'node:os';
import { hashBackendName, setHashBackend } from './shear_hash.js';

export const VERIFY_DATASET_SPARE_BYTES = 2 * 1024 * 1024 * 1024;

export function hashLaneBackend(env = process.env) {
  return hashLaneAsked(env) === 'interpreter' ? 'interpreter' : 'jit';
}

/** The backend the env asked for, trimmed and lower-cased ('' when unset). */
export function hashLaneAsked(env = process.env) {
  return String(env?.SHEAR_HASH_BACKEND || '').trim().toLowerCase();
}

export function verifyDatasetOptIn(env = process.env) {
  const v = String(env?.SHEAR_VERIFY_DATASET || '').trim().toLowerCase();
  return v === 'full' || v === '1' || v === 'jit-full';
}

/**
 * Bytes the process may spend on a dataset. An explicit spare override wins.
 * Otherwise use process.availableMemory (cgroup-aware) when that function
 * exists. os.freemem is only the fallback when it does not.
 */
export function verifySpareBytes(env = process.env, probe = null) {
  if (env && Object.prototype.hasOwnProperty.call(env, 'SHEAR_VERIFY_DATASET_SPARE_BYTES')) {
    const n = Number(env.SHEAR_VERIFY_DATASET_SPARE_BYTES);
    return Number.isFinite(n) ? n : 0;
  }
  const mem = probe || {
    availableMemory: typeof process.availableMemory === 'function'
      ? () => process.availableMemory()
      : undefined,
    freemem: () => os.freemem(),
  };
  if (typeof mem.availableMemory === 'function') {
    try {
      const n = Number(mem.availableMemory());
      if (Number.isFinite(n) && n >= 0) return n;
    } catch { /* the function exists; do not substitute host freemem */ }
    return 0;
  }
  try {
    const n = Number(typeof mem.freemem === 'function' ? mem.freemem() : mem.freemem);
    return Number.isFinite(n) && n >= 0 ? n : 0;
  } catch {
    return 0;
  }
}

/**
 * Backend for a verify lane. JIT light unless the operator opted into one
 * full dataset and 2 GiB is available. A pinned lane backend of jit or
 * interpreter is the parent's decision and is kept. A pinned jit-full still
 * needs the opt-in and the spare bytes.
 */
export function shareVerifyBackend(env = process.env, spareBytes = null, probe = null) {
  if (hashLaneAsked(env) === 'interpreter') return 'interpreter';
  const pinned = String(env?.SHEAR_VERIFY_LANE_BACKEND || '').trim().toLowerCase();
  if (pinned === 'jit' || pinned === 'interpreter') return pinned;
  const spare = spareBytes != null && Number.isFinite(Number(spareBytes))
    ? Number(spareBytes)
    : verifySpareBytes(env, probe);
  const full = verifyDatasetOptIn(env) && spare >= VERIFY_DATASET_SPARE_BYTES;
  if (pinned === 'jit-full') return full ? 'jit-full' : 'jit';
  return full ? 'jit-full' : 'jit';
}

/**
 * One plan for the node. `backend` is the lane. `mainBackend` is the main
 * process: light, never the dataset, so pool and solo primes cannot open a
 * second one. `cap` is 1 when the lane holds the dataset.
 */
export function shareVerifyPlan(env = process.env, spareBytes = null, lightCap = 2, probe = null) {
  const backend = shareVerifyBackend(env, spareBytes, probe);
  const mainBackend = backend === 'jit-full' ? 'jit' : backend;
  return {
    backend,
    mainBackend,
    cap: backend === 'jit-full' ? 1 : lightCap,
  };
}

/** The first call wins. A later spare reading cannot move the decision. */
export function decideShareVerify(state, env = process.env, spareBytes = null, probe = null) {
  if (state?.decision) return state.decision;
  const plan = shareVerifyPlan(env, spareBytes, 2, probe);
  const decision = {
    laneBackend: plan.backend,
    mainBackend: plan.mainBackend,
    cap: plan.cap,
  };
  if (state) state.decision = decision;
  return decision;
}

/**
 * Apply the cached main-process backend once. Never selects the full dataset:
 * that build would block the event loop, and the lane is the only holder.
 */
export function applyShareVerifyPrime(state, env = process.env, spareBytes = null, probe = null, hooks = null) {
  const box = state || {};
  const decision = decideShareVerify(box, env, spareBytes, probe);
  if (box.done) return box.applied;
  const want = decision.mainBackend === 'jit-full' ? 'jit' : decision.mainBackend;
  const current = hooks?.current ? hooks.current() : hashBackendName();
  let result = current;
  if (!(current === 'jit-full' && want !== 'jit-full') && current !== want) {
    result = hooks?.setBackend ? hooks.setBackend(want) : setHashBackend(want);
  }
  box.applied = result;
  box.done = true;
  return result;
}

const primeState = {};

/** Prime this process once, from the lane plan. Later calls repeat that result. */
export function primeShareVerifyBackend(env = process.env, spareBytes = null, probe = null) {
  return applyShareVerifyPrime(primeState, env, spareBytes, probe, null);
}
