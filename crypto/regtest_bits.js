import { isMainThread } from 'node:worker_threads';
import { BITS_FP_SCALE, LIVE_MIN_BITS } from './asert.js';
import { MAGIC_REGTEST } from './reserve_books.js';

/**
 * Book id for the reorg harness. It is not a testnet book and not mainnet.
 * createStore accepts it only when node/tests/regtest_store.js passes the
 * permit this module sealed, and only when no genesis pin is set.
 * NODE_TEST_CONTEXT and SHEAR_REGTEST_BITS are not consulted.
 * The string is written once, in reserve_books.js (the Reserve contract
 * names it too).
 */
export { MAGIC_REGTEST };

const REGTEST_BITS_MAX = 8;

let sealedPermit = null;
let sealedBits = null;

function callerIsRegtestFactory() {
  const stack = new Error().stack || '';
  const frames = stack.split('\n').slice(1);
  const external = frames.find((line) => {
    const normalized = line.replace(/\\/g, '/');
    return !normalized.includes('/crypto/regtest_bits.js');
  });
  if (!external) return false;
  const normalized = external.replace(/\\/g, '/');
  return normalized.includes('/node/tests/regtest_store.js')
    && normalized.includes('createRegtestStore');
}

/**
 * Arm easy header bits for this process.
 * Only createRegtestStore may call this. A repeat with the same permit and
 * the same bits is a no-op. Any other caller throws, including one that has
 * set the test-runner env vars.
 */
export function sealRegtestFactory(permit, bits) {
  if (typeof permit !== 'symbol' || !callerIsRegtestFactory()) {
    throw new Error('regtest_magic');
  }
  const n = Number(bits);
  if (!Number.isInteger(n) || n < LIVE_MIN_BITS || n > REGTEST_BITS_MAX) {
    throw new Error('regtest_bits');
  }
  const packed = Math.round(n * BITS_FP_SCALE) >>> 0;
  if (sealedPermit != null) {
    if (permit !== sealedPermit || packed !== sealedBits) throw new Error('regtest_sealed');
    return packed;
  }
  sealedPermit = permit;
  sealedBits = packed;
  return packed;
}

function callerIsBootVerifyWorker() {
  const stack = new Error().stack || '';
  const frames = stack.split('\n').slice(1);
  const external = frames.find((line) => !line.replace(/\\/g, '/').includes('/crypto/regtest_bits.js'));
  return !!external && external.replace(/\\/g, '/').includes('/node/src/boot_verify_worker.js');
}

/**
 * The boot-verify worker re-runs the load rules on its own copy of this
 * module, where nothing has sealed. Its parent hands over the seed it sealed
 * (regtestBitsOverride, so null on any process that never sealed: a release
 * process always). Only node/src/boot_verify_worker.js may call this, only off
 * the main thread, only with a seed in the factory's range, and only once. The
 * worker gets no permit: regtestPermitOk stays false there.
 */
export function adoptParentRegtestBits(packed) {
  if (isMainThread || !callerIsBootVerifyWorker()) throw new Error('regtest_magic');
  const n = Number(packed);
  if (!Number.isInteger(n) || n < LIVE_MIN_BITS * BITS_FP_SCALE || n > REGTEST_BITS_MAX * BITS_FP_SCALE
    || n % BITS_FP_SCALE !== 0) {
    throw new Error('regtest_bits');
  }
  if (sealedPermit != null) {
    if (n !== sealedBits) throw new Error('regtest_sealed');
    return sealedBits;
  }
  sealedPermit = Symbol('shear-regtest-boot-worker');
  sealedBits = n >>> 0;
  return sealedBits;
}

export function regtestPermitOk(permit) {
  return sealedPermit != null && permit === sealedPermit;
}

/**
 * Packed header bits for the regtest book, or null.
 * Null for every testnet and mainnet magic. Null until the test factory
 * has sealed a permit. A release process never seals, so this stays null.
 */
export function regtestBitsOverride(magic) {
  if (String(magic || '') !== MAGIC_REGTEST) return null;
  if (sealedBits == null) return null;
  return sealedBits;
}
