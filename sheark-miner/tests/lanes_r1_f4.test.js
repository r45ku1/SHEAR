// The plain speed counts the search that is still running.
import test from 'node:test';
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
import { TEMPLATE_KEYS } from '../../crypto/qr/block.js';
import { claimKeyTag } from '../../crypto/qr/dins.js';
import { poolMiner } from '../quill/pool.js';

function seatOf() {
  let closed = false;
  return {
    job: {
      prev: randomBytes(48),
      timeMs: 1n,
      bits: 0x00140000,
      template: Object.fromEntries(TEMPLATE_KEYS.map((key) => [key, key.endsWith('Root') ? Buffer.alloc(48) : 0n])),
      dev: false,
      feeBps: 0,
      poolCommitment: Buffer.alloc(48),
    },
    get closed() { return closed; },
    async submit() { return { ok: true }; },
    close() { closed = true; },
  };
}

function publish(mark, n) {
  if (mark.length >= 16) new DataView(mark.buffer, mark.byteOffset, mark.byteLength).setBigUint64(8, BigInt(n), true);
}

test('F4 the plain speed counts the search that is still running', async () => {
  let calls = 0;
  const miner = poolMiner({
    dial: async () => seatOf(),
    claimKey: claimKeyTag(randomBytes(48)),
    keep: () => true,
    hashSearch: (header, workHex, count, mark) => new Promise((resolve) => {
      calls += 1;
      const which = calls;
      const started = Date.now();
      const timer = setInterval(() => {
        const n = Date.now() - started;
        publish(mark, n);
        if (mark[0] === 1 || (which === 1 && n >= 2_000)) {
          clearInterval(timer);
          resolve({ nonce: null, digest: null, hashes: which === 1 ? 2_000 : n });
        }
      }, 50);
    }),
    retryMs: 20,
    minuteMs: 60_000,
    minuteSlackMs: 0,
    jobLifeMs: 120_000,
    wall: () => 1_700_000_005_000,
  });
  try {
    miner.start();
    await new Promise((r) => setTimeout(r, 12_000));
    const rate = miner.hashesPerSec;
    assert.ok(Math.abs(rate - 1000) / 1000 <= 0.2, `rate ${rate}`);
  } finally {
    await miner.stop();
  }
});
