// A pool job that is not the developer book searches one nonce range. The threads look at one
// shared mark between hashes. A stop sets that mark, so the search ends without walking the
// range. The first nonce that meets the target is kept, and then sent. A developer job stays
// on its own hash.
import test from 'node:test';
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
import { TEMPLATE_KEYS, decodeHeader } from '../../crypto/qr/block.js';
import { claimKeyTag } from '../../crypto/qr/dins.js';
import { meetsWork, shareFloorTier, tierWork } from '../../crypto/qr/share_dag.js';
import { poolMiner } from '../quill/pool.js';

const until = async (what, fn, ms = 5_000) => {
  const end = Date.now() + ms;
  for (;;) {
    const v = await fn();
    if (v) return v;
    if (Date.now() > end) throw new Error(`timed out waiting for ${what}`);
    await new Promise((r) => setTimeout(r, 5));
  }
};

function blankTemplate() {
  const template = {};
  for (const key of TEMPLATE_KEYS) template[key] = key.endsWith('Root') ? Buffer.alloc(48) : 0n;
  return template;
}

// A pool seat, scripted: the job the pool would have given, with no socket.
// Bits whose share floor is far above one hash. A short developer run then finds no share,
// so the test is about which hash runs.
function hardBits() {
  for (let bits = 0; bits <= 62 << 16; bits += 1 << 16) {
    if (shareFloorTier(bits) >= 32) return bits;
  }
  throw new Error('no hard bits');
}

function scriptedSeat({ dev = false } = {}) {
  const submitted = [];
  let closed = false;
  const bits = dev ? hardBits() : 0;
  return {
    submitted,
    job: {
      prev: randomBytes(48),
      timeMs: 1n,
      bits,
      template: blankTemplate(),
      dev,
      feeBps: 0,
      poolCommitment: Buffer.alloc(48),
    },
    get closed() {
      return closed;
    },
    async submit(bytes) {
      submitted.push(bytes);
      return { ok: true };
    },
    close() {
      closed = true;
    },
  };
}

function minerWith(seat, hashSearch, events, kept) {
  let path = null;
  const miner = poolMiner({
    dial: async () => seat,
    claimKey: claimKeyTag(randomBytes(48)),
    keep: (record) => {
      kept.push(record);
      return true;
    },
    hashBatch: async () => {
      path = 'batch';
      throw new Error('batch');
    },
    hashSearch: async (header, workHex, count, mark) => {
      path = 'search';
      return hashSearch(header, workHex, count, mark);
    },
    batch: 16,
    retryMs: 20,
    jobLifeMs: 3_600_000,
    clock: () => 0,
    wall: () => 0,
    onEvent: (e) => events.push(e),
  });
  return { miner, path: () => path };
}

test('a stop ends a pool nonce search by the shared mark', async () => {
  const seat = scriptedSeat();
  const events = [];
  const kept = [];
  let mark = null;
  let release = null;
  let seen = null;
  const { miner, path } = minerWith(seat, (header, workHex, count, stop) => new Promise((resolve) => {
    seen = { header, workHex, count };
    mark = stop;
    release = () => resolve({ nonce: null, digest: null, hashes: 4 });
    const timer = setInterval(() => {
      if (stop[0] === 0) return;
      clearInterval(timer);
      release();
      release = null;
    }, 5);
  }), events, kept);
  try {
    miner.start();
    await until('the search', () => path() !== null);
    assert.equal(path(), 'search');
    assert.equal(Buffer.isBuffer(seen.header), true);
    assert.equal(seen.header.length, 128);
    assert.match(seen.workHex, /^[0-9a-f]+$/);
    assert.ok(seen.count > 256);
    const began = Date.now();
    miner.stop();
    await until('the mark', () => mark[0] === 1 && release === null);
    assert.ok(Date.now() - began < 1000);
    assert.equal(seat.submitted.length, 0);
    assert.equal(kept.length, 0);
  } finally {
    await miner.stop();
  }
});

test('one pool nonce is kept and then sent', async () => {
  const seat = scriptedSeat();
  const events = [];
  const kept = [];
  let returned = null;
  let calls = 0;
  const work = tierWork(shareFloorTier(seat.job.bits));
  const digest = Buffer.concat([Buffer.alloc(31), Buffer.from([1])]);
  assert.equal(meetsWork(digest, work), true);
  const { miner, path } = minerWith(seat, (header, workHex, count, stop) => {
    calls += 1;
    if (calls > 1) {
      return new Promise((resolve) => {
        const timer = setInterval(() => {
          if (stop[0] === 0) return;
          clearInterval(timer);
          resolve({ nonce: null, digest: null, hashes: 0 });
        }, 5);
      });
    }
    const nonce = header.readBigUInt64LE(112);
    returned = nonce;
    return { nonce: nonce.toString(), digest, hashes: 1 };
  }, events, kept);
  try {
    miner.start();
    await until('the search', () => path() !== null);
    assert.equal(path(), 'search');
    await until('the share', () => seat.submitted.length === 1);
    assert.equal(kept.length, 1);
    assert.equal(decodeHeader(seat.submitted[0].subarray(0, 128)).nonce, returned);
    assert.equal(events.some((e) => e.type === 'share'), true);
  } finally {
    await miner.stop();
  }
});

test('a new pool job ends the nonce search and a later nonce is not sent', async () => {
  const first = scriptedSeat();
  const next = scriptedSeat();
  const events = [];
  const kept = [];
  let mark = null;
  let calls = 0;
  let dials = 0;
  let wallCalls = 0;
  let path = null;
  const miner = poolMiner({
    dial: async () => {
      dials += 1;
      return dials === 1 ? first : next;
    },
    claimKey: claimKeyTag(randomBytes(48)),
    keep: (record) => {
      kept.push(record);
      return true;
    },
    hashBatch: async () => {
      path = 'batch';
      throw new Error('batch');
    },
    hashSearch: async (header, workHex, count, stop) => {
      path = 'search';
      calls += 1;
      if (calls === 1) mark = stop;
      return new Promise((resolve) => {
        const timer = setInterval(() => {
          if (stop[0] === 0) return;
          clearInterval(timer);
          resolve({ nonce: null, digest: null, hashes: 0 });
        }, 5);
      });
    },
    batch: 16,
    retryMs: 20,
    jobLifeMs: 3_600_000,
    clock: () => 0,
    // The first reading is the minute the job was taken. The next reading is the
    // minute after, so the next job is asked for while the first is still hashing.
    wall: () => {
      wallCalls += 1;
      return wallCalls < 2 ? 0 : 60_000;
    },
    onEvent: (e) => events.push(e),
  });
  try {
    miner.start();
    await until('the search', () => path !== null);
    assert.equal(path, 'search');
    await until('the mark', () => mark !== null && mark[0] === 1);
    assert.equal(first.submitted.length, 0);
    assert.equal(kept.length, 0);
  } finally {
    await miner.stop();
  }
});

test('a developer job stays on its own hash', async () => {
  const seat = scriptedSeat({ dev: true });
  const events = [];
  const kept = [];
  let searchCalls = 0;
  let batchCalls = 0;
  const miner = poolMiner({
    dial: async () => seat,
    claimKey: claimKeyTag(randomBytes(48)),
    keep: (record) => {
      kept.push(record);
      return true;
    },
    hashBatch: async () => {
      batchCalls += 1;
      throw new Error('batch');
    },
    hashSearch: async () => {
      searchCalls += 1;
      throw new Error('search');
    },
    batch: 4,
    retryMs: 20,
    jobLifeMs: 3_600_000,
    clock: () => 0,
    wall: () => 0,
    onEvent: (e) => events.push(e),
  });
  try {
    miner.start();
    await until('hashes', () => miner.stats.hashes >= 4);
    assert.equal(searchCalls, 0);
    assert.equal(batchCalls, 0);
    assert.equal(seat.submitted.length, 0);
  } finally {
    await miner.stop();
  }
});
