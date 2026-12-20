import { shearHash, setHashBackend, meetsTarget } from '../../crypto/shear_hash.js';
import { setNonce, headerFromHex } from '../../crypto/header.js';

// One process per searcher. The native hasher is process-global, and
// sharing it across Node worker threads died with 0xC0000005.
// A mining test hashes at full rate: jit-full with large pages unless the
// run names another backend (SHEAR_TEST_HASH_BACKEND, then SHEAR_HASH_BACKEND).
setHashBackend(process.env.SHEAR_TEST_HASH_BACKEND || process.env.SHEAR_HASH_BACKEND || 'jit-full');

const data = JSON.parse(process.argv[2]);
const bits = Number(data.bits);
const step = BigInt(data.step);
const cap = BigInt(data.cap);
// The range ends at `end` (from + cap, block_hit_helpers.seekPlan); a caller with no `end` searches [0, cap).
const end = data.end != null ? BigInt(data.end) : cap;
const skip = new Set((data.skip || []).map((x) => String(x)));
const base = headerFromHex(data.headerHex);

function finish(msg) {
  if (typeof process.send === 'function') {
    process.send(msg, () => process.exit(0));
    return;
  }
  process.exit(msg ? 0 : 2);
}

function seek() {
  for (let i = BigInt(data.start); i < end; i += step) {
    if (skip.has(String(i))) continue;
    const header = setNonce(base, i);
    const hash = shearHash(header);
    if (meetsTarget(hash, bits)) {
      finish({
        nonce: i.toString(),
        hash: Buffer.from(hash).toString('hex'),
      });
      return;
    }
  }
  finish(null);
}
seek();
