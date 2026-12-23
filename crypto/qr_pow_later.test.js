// Headers' ShearHash made off the caller's thread, on a bounded number of the addon's threads
// (crypto/qr/pow.js shearHashPowLater; docs/qr/QR-DESIGN.md section 29): a node that syncs has
// the hashes of a run of headers made this way before it checks them, and goes on serving its
// wallets and peers meanwhile.
// Needs the ShearHash addon (crypto/native/shearhash.node); a run without it fails.
import test from 'node:test';
import assert from 'node:assert/strict';
import { encodeHeader, QHEADER_VERSION } from './qr/block.js';
import { shearHash, setHashBackend, hashBackendKind, hashBackendName, hashBatchBytesFor, hashBatchNowBytes, hashBatchWorkers, hashKeyBuilds } from './shear_hash.js';
import { HASH_ANEW, HASH_AHEAD, HASH_AHEAD_LATER, HASH_AHEAD_DROP, BESIDE } from './qr/ledger.js';
import * as pow from './qr/pow.js';

// The light JIT gives the same digest as the interpreter, faster.
setHashBackend('jit');

// A header of its own RandomX key: the key holds the body root.
let made = 0;
const header = () => {
  made += 1;
  const bodyRoot = Buffer.alloc(48, 9);
  bodyRoot.writeUInt32BE(made, 0);
  bodyRoot.writeUInt32BE(process.pid, 4);
  return encodeHeader({ version: QHEADER_VERSION, prev: Buffer.alloc(48, 2), bodyRoot, timeMs: 1_800_000_000_000n, bits: 0x60000, nonce: 1n });
};
// Another header of the same key: the next nonce of its search (bytes 112 to 119).
const sibling = (h) => {
  const next = Buffer.from(h);
  next.writeBigUInt64LE(next.readBigUInt64LE(112) + 1n, 112);
  return next;
};
const later = pow.shearHashPow[HASH_AHEAD_LATER];
const drop = pow.shearHashPow[HASH_AHEAD_DROP];

test('hashes are made off the caller\'s thread and kept: the same digests, given again at no cost, and the thread runs meanwhile', async () => {
  assert.equal(hashBackendKind(), 'native', 'the ShearHash addon is built');
  assert.equal(later, pow.shearHashPowLater, 'the mark a node reads');
  const headers = [header(), header(), header()];
  const before = pow.powStats();
  let turns = 0;
  let going = true;
  const spin = () => {
    turns += 1;
    if (going) setImmediate(spin);
  };
  setImmediate(spin);
  const pending = later(headers, 2);
  assert.equal(typeof pending.stop, 'function');
  assert.equal(await pending, 3);
  going = false;
  assert.ok(turns >= 2, `the caller's thread ran while the hashes were made (${turns} turns)`);
  let stats = pow.powStats();
  assert.deepEqual([stats.hashed - before.hashed, stats.later - before.later, stats.kept - before.kept, stats.reused - before.reused], [3, 3, 3, 0]);
  for (const h of headers) assert.deepEqual(pow.shearHashPow(h), shearHash(h));
  stats = pow.powStats();
  assert.deepEqual([stats.hashed - before.hashed, stats.reused - before.reused], [3, 3], 'each was given from what was kept');
  // Kept ones are not made again; what is no header is passed over.
  assert.equal(await later([...headers, Buffer.alloc(5), 'x', null], 2), 0);
  assert.equal(await later('x', 2), 0);
  assert.equal(await later([], 2), 0);
  for (const threads of [0, -1, 1.5, '2', null]) assert.equal(await later([header()], threads), 0);
  // What was made and never asked for is let go of by the drop; what was asked for stays.
  const more = [header(), header()];
  assert.equal(await later(more, 1), 2);
  pow.shearHashPow(more[0]);
  assert.equal(drop(more), 1);
});

test('no more headers are handed to the addon at once than the threads given, in order, and a stop begins no further batch', async () => {
  const kept = { ...pow.powLater };
  const batches = [];
  let release = null;
  try {
    pow.powLater.batch = (list) => {
      batches.push(list.length);
      return new Promise((done) => { release = () => done(list.map((h) => shearHash(h))); });
    };
    const tick = () => new Promise((done) => { setImmediate(done); });
    const pending = later(Array.from({ length: 5 }, header), 2);
    await tick();
    assert.deepEqual(batches, [2]);
    release();
    await tick();
    assert.deepEqual(batches, [2, 2]);
    release();
    await tick();
    assert.deepEqual(batches, [2, 2, 1]);
    release();
    assert.equal(await pending, 5);
    // Stopped: the batch on its way is kept, no other is begun.
    const second = later(Array.from({ length: 6 }, header), 3);
    await tick();
    assert.deepEqual(batches, [2, 2, 1, 3]);
    second.stop();
    release();
    assert.equal(await second, 3);
    await tick();
    assert.deepEqual(batches, [2, 2, 1, 3]);
    // A batch that fails, or gives no digests: nothing is kept of it, and the promise does not reject.
    pow.powLater.batch = async () => { throw new Error('x'); };
    assert.equal(await later([header(), header()], 2), 0);
    pow.powLater.batch = async () => [Buffer.alloc(32, 1)];
    assert.equal(await later([header(), header()], 2), 0);
    // A digest of all zeros is never kept: it would meet any target.
    const zero = [header(), header()];
    pow.powLater.batch = async (list) => list.map((h, i) => (i === 0 ? Buffer.alloc(32) : shearHash(h)));
    const before = pow.powStats();
    assert.equal(await later(zero, 2), 1);
    assert.equal(pow.powStats().kept, before.kept + 1);
    assert.deepEqual(pow.shearHashPow(zero[0]), shearHash(zero[0]));
  } finally {
    Object.assign(pow.powLater, kept);
  }
});

test('the way is off where it is turned off and where there is memory for no thread, and uses the threads there is memory for', async () => {
  const keptAhead = { ...pow.powAhead };
  const keptLater = { ...pow.powLater };
  try {
    assert.equal(hashBatchBytesFor(1) * 4, hashBatchBytesFor(4));
    assert.equal(hashBatchBytesFor(64), hashBatchNowBytes(), 'never more threads than the addon has');
    for (const not of [0, -1, 1.5, '1']) assert.equal(hashBatchBytesFor(not), null);
    pow.powAhead.env = () => ({ SHEAR_HASH_AHEAD: 'off' });
    const before = pow.powStats();
    assert.equal(await later([header(), header()], 2), 0);
    assert.deepEqual(pow.powStats(), before);
    pow.powAhead.env = () => ({ SHEAR_HASH_AHEAD: '0' });
    assert.equal(await later([header(), header()], 2), 0);
    assert.deepEqual(pow.powStats(), before);
    // No thread holds its memory yet and too little is free for one: nothing, though the
    // blocking way's threads hold theirs.
    pow.powAhead.env = () => ({});
    pow.powAhead.held = true;
    pow.powLater.held = 0;
    pow.powAhead.spare = () => hashBatchBytesFor(1) + pow.AHEAD_SPARE_BYTES - 1;
    assert.equal(await later([header(), header()], 2), 0);
    assert.deepEqual([pow.powStats(), pow.powLater.held], [before, 0]);
    // Too little for two: they are made on one thread.
    pow.powAhead.held = false;
    pow.powAhead.spare = () => hashBatchBytesFor(2) + pow.AHEAD_SPARE_BYTES - 1;
    assert.equal(await later([header(), header()], 2), 2);
    assert.equal(pow.powLater.held, 1);
    // The threads that hold their memory stay in use, whatever is free then; more are asked anew,
    // and only for the memory they do not hold yet.
    pow.powAhead.spare = () => 0;
    assert.equal(await later([header()], 1), 1);
    assert.equal(await later([header(), header()], 2), 2);
    assert.equal(pow.powLater.held, 1);
    pow.powAhead.spare = () => hashBatchBytesFor(2) - hashBatchBytesFor(1) + pow.AHEAD_SPARE_BYTES;
    assert.equal(await later([header(), header()], 2), 2);
    assert.equal(pow.powLater.held, 2);
  } finally {
    Object.assign(pow.powAhead, keptAhead);
    Object.assign(pow.powLater, { ...keptLater, held: Math.max(keptLater.held, pow.powLater.held) });
  }
});

test('a batch is as wide as the threads asked for, the threads the addon has and the memory there is allow, whichever is least', async () => {
  const keptAhead = { ...pow.powAhead };
  const keptLater = { ...pow.powLater };
  const { AHEAD_SPARE_BYTES: SPARE } = pow;
  // (The digests are no hashes: what is kept of them is let go of at once.)
  let widths = [];
  const ask = async (count, threads) => {
    widths = [];
    const list = Array.from({ length: count }, header);
    const made = await later(list, threads);
    assert.equal(drop(list), made);
    assert.equal(made, widths.reduce((a, b) => a + b, 0));
    return widths;
  };
  try {
    pow.powAhead.env = () => ({});
    pow.powAhead.held = false;
    pow.powLater.workers = () => 4;
    pow.powLater.bytes = (n) => n * 100;
    pow.powLater.batch = async (list) => {
      widths.push(list.length);
      return list.map(() => Buffer.alloc(32, 1));
    };
    // More threads than the addon has.
    pow.powLater.held = 0;
    pow.powAhead.spare = () => 800 + SPARE;
    assert.deepEqual(await ask(9, 8), [4, 4, 1]);
    assert.equal(pow.powLater.held, 4);
    // Memory for one, two, three and four threads, with four asked for; and a byte less.
    for (const [k, want] of [[1, [1, 1, 1, 1, 1, 1]], [2, [2, 2, 2]], [3, [3, 3]], [4, [4, 2]]]) {
      pow.powLater.held = 0;
      pow.powAhead.spare = () => k * 100 + SPARE;
      assert.deepEqual(await ask(6, 4), want, `memory for ${k}`);
      assert.equal(pow.powLater.held, k);
      pow.powLater.held = 0;
      pow.powAhead.spare = () => k * 100 + SPARE - 1;
      assert.equal((await ask(6, 4))[0], k === 1 ? undefined : k - 1, `a byte less than for ${k}`);
      assert.equal(pow.powLater.held, k - 1);
    }
    // Threads that hold their memory stay usable with none free; a wider ask falls back to them.
    for (const k of [1, 2, 3]) {
      pow.powLater.held = k;
      pow.powAhead.spare = () => 0;
      assert.deepEqual(await ask(k * 2, k), [k, k]);
      assert.deepEqual(await ask(k * 2, 4), [k, k]);
      assert.equal(pow.powLater.held, k);
    }
    // Fewer asked for than hold their memory: as asked.
    assert.deepEqual(await ask(2, 1), [1, 1]);
    assert.equal(pow.powLater.held, 3);
    // What is held is not asked for again.
    pow.powLater.held = 2;
    pow.powAhead.spare = () => 100 + SPARE;
    assert.deepEqual(await ask(4, 4), [3, 1]);
    pow.powLater.held = 2;
    pow.powAhead.spare = () => 200 + SPARE;
    assert.deepEqual(await ask(4, 4), [4]);
    // An addon with no such threads: nothing, whatever is held or free.
    pow.powLater.workers = () => null;
    assert.deepEqual(await ask(4, 4), []);
    // It does not say what a thread costs: only those that hold their memory.
    pow.powLater.workers = () => 4;
    pow.powLater.bytes = () => null;
    pow.powLater.held = 0;
    assert.deepEqual(await ask(4, 4), []);
  } finally {
    Object.assign(pow.powAhead, keptAhead);
    Object.assign(pow.powLater, keptLater);
  }
});

// Batches that end when they are told to, with the true digests. (No memory is asked for.)
function heldBatches() {
  const free = [];
  pow.powAhead.env = () => ({});
  pow.powLater.held = 4;
  pow.powLater.workers = () => 4;
  pow.powLater.batch = (list) => new Promise((done) => { free.push(() => done(list.map((h) => shearHash(h)))); });
  return free;
}

test('a header the caller\'s thread hashed while its batch was on its way is kept as asked for: the drop leaves it', async () => {
  const keptAhead = { ...pow.powAhead };
  const kept = { ...pow.powLater };
  try {
    const free = heldBatches();
    const [own, other] = [header(), header()];
    const before = pow.powStats();
    const pending = later([own, other], 2);
    assert.equal(free.length, 1);
    const digest = pow.shearHashPow(own);
    assert.deepEqual(digest, shearHash(own));
    free[0]();
    assert.equal(await pending, 1, 'one was made ahead, the other was there');
    assert.equal(drop([own]), 0);
    let stats = pow.powStats();
    assert.deepEqual([stats.dropped - before.dropped, stats.reused - before.reused, stats.kept - before.kept], [0, 0, 2]);
    assert.deepEqual(pow.shearHashPow(own), digest);
    assert.equal(pow.powStats().reused - before.reused, 1, 'given from what is kept');
    assert.equal(drop([own, other]), 1, 'the one no check asked for goes');
    stats = pow.powStats();
    assert.deepEqual([stats.dropped - before.dropped, stats.kept - before.kept], [1, 1]);
  } finally {
    Object.assign(pow.powAhead, keptAhead);
    Object.assign(pow.powLater, kept);
  }
});

// What this program does for a sync beside its one thread, as a hash made anew sees it: a batch
// on the addon's threads, or a verifier process that checks proofs ahead. Each gives its end.
const WORK_BESIDE = {
  'a batch on the addon\'s threads': () => {
    pow.powLater.flying += 1;
    return () => { pow.powLater.flying -= 1; };
  },
  'a verifier process': () => {
    const work = {};
    BESIDE.add(work);
    return () => { BESIDE.delete(work); };
  },
};

test('a hash made anew hashes a cover first while batches are on the addon\'s threads, and only while there are any', async () => {
  const keptAhead = { ...pow.powAhead };
  const kept = { ...pow.powLater };
  const anew = pow.shearHashPow[HASH_ANEW];
  try {
    // (The first hash made anew on a backend hashes covers of its own, to time a set-up.)
    anew(header());
    const free = heldBatches();
    // How many covers one hash made anew hashed.
    const covers = () => {
      const h = header();
      const before = pow.powStats();
      assert.deepEqual(anew(h), shearHash(h));
      const stats = pow.powStats();
      assert.deepEqual([stats.hashed - before.hashed, stats.waited - before.waited], [1, 0]);
      return stats.covered - before.covered;
    };
    assert.deepEqual([pow.powLater.flying, BESIDE.size, covers()], [0, 0, 0]);
    const one = later([header()], 1);
    assert.deepEqual([pow.powLater.flying, covers()], [1, 1]);
    // Two on their way: one cover all the same.
    const two = later([header()], 1);
    assert.deepEqual([pow.powLater.flying, covers()], [2, 1]);
    free[0]();
    assert.equal(await one, 1);
    assert.deepEqual([pow.powLater.flying, covers()], [1, 1]);
    free[1]();
    assert.equal(await two, 1);
    assert.deepEqual([pow.powLater.flying, covers()], [0, 0]);
    // A batch that fails, at once or later, is on its way no more.
    for (const batch of [() => { throw new Error('x'); }, async () => { throw new Error('y'); }]) {
      pow.powLater.batch = batch;
      assert.equal(await later([header(), header()], 1), 0);
      assert.equal(pow.powLater.flying, 0);
    }
    assert.equal(covers(), 0);
  } finally {
    Object.assign(pow.powAhead, keptAhead);
    Object.assign(pow.powLater, kept);
  }
});

test('with a batch of the addon\'s own on its way a hash made anew is the right one, and the batch ends whole', async () => {
  const list = [header(), header()];
  const h = header();
  const pending = later(list, 2);
  assert.equal(pow.powLater.flying, 1);
  const before = pow.powStats();
  const digest = pow.shearHashPow[HASH_ANEW](h);
  assert.equal(pow.powStats().covered, before.covered + 1);
  assert.equal(await pending, 2);
  assert.equal(pow.powLater.flying, 0);
  assert.deepEqual(digest, shearHash(h));
  for (const x of list) assert.deepEqual(pow.shearHashPow(x), shearHash(x));
});

test('a hash made anew while work of a sync runs beside the thread is the right one, costs one cover and no wait, and is kept', () => {
  assert.equal(hashBackendKind(), 'native');
  const anew = pow.shearHashPow[HASH_ANEW];
  for (const [what, begin] of Object.entries(WORK_BESIDE)) {
    const h = header();
    const end = begin();
    try {
      const before = pow.powStats();
      const builds = hashKeyBuilds();
      const digest = anew(h);
      assert.deepEqual([pow.powStats(), hashKeyBuilds() - builds], [{ ...before, hashed: before.hashed + 1, covered: before.covered + 1, kept: before.kept + 1 }, 2], what);
      assert.deepEqual(digest, shearHash(h), what);
      // What is no header is refused before anything is hashed.
      assert.throws(() => anew(h.subarray(1)), /qr_header_len/);
      assert.equal(pow.powStats().covered, before.covered + 1, what);
      // The hash is kept: given again at no cost.
      assert.deepEqual(pow.shearHashPow(h), digest, what);
      const stats = pow.powStats();
      assert.deepEqual([stats.hashed - before.hashed, stats.reused - before.reused], [1, 1], what);
    } finally {
      end();
    }
  }
  assert.deepEqual([pow.powLater.flying, BESIDE.size], [0, 0]);
});

test('while work of a sync runs beside the thread a hash made anew costs a set-up whether its key was in place or not, waits for nothing, and what it took is no set-up\'s time', () => {
  assert.equal(hashBackendKind(), 'native');
  const anew = pow.shearHashPow[HASH_ANEW];
  const clock = pow.powClock.now;
  const was = hashBackendName();
  // The test's clock: one ms for each look at it, and more when the test says so.
  let t = 0;
  let looks = 0;
  let add = [];
  // How long a header with its key in place is made to take with nothing beside the thread:
  // the wait is the middle one of the last five set-ups timed.
  const waits = () => {
    const h = header();
    shearHash(h);
    add = [];
    const [from, before] = [t, pow.powStats()];
    anew(sibling(h));
    const stats = pow.powStats();
    assert.deepEqual([stats.waited - before.waited, stats.covered - before.covered], [1, 0]);
    return t - from;
  };
  try {
    // (Another backend, with no set-up timed on it.)
    anew(header());
    setHashBackend(was === 'jit' ? 'interpreter' : 'jit');
    assert.notEqual(hashBackendName(), was);
    pow.powClock.now = () => {
      looks += 1;
      t += 1 + (add.shift() ?? 0);
      return t;
    };
    // Set-ups of 200 ms: the two that time the backend, and the header's own.
    add = [0, 0, 199, 0, 199, 0, 199];
    anew(header());
    const alone = waits();
    assert.ok(Math.abs(alone - 200) <= 6, `waited ${alone} ms`);
    for (const [what, begin] of Object.entries(WORK_BESIDE)) {
      const end = begin();
      try {
        // A header of a new key, and then with its own key in place: twice.
        for (const h of [header(), header()]) {
          for (const place of ['a new key', 'its key in place']) {
            const [before, builds, seen] = [pow.powStats(), hashKeyBuilds(), looks];
            // (Each look adds two seconds: whatever is timed here is slow.)
            add = new Array(8).fill(1999);
            assert.deepEqual(anew(h), shearHash(h), `${what}, ${place}`);
            const stats = pow.powStats();
            assert.equal(hashKeyBuilds() - builds, 2, `${what}, ${place}: the cover's set-up and the header's own`);
            assert.deepEqual([stats.covered - before.covered, stats.waited - before.waited, stats.hashed - before.hashed], [1, 0, 1], `${what}, ${place}`);
            // (The cover looks at the clock twice. A wait looks at it until it is over.)
            assert.ok(looks - seen <= 2, `${what}, ${place}: ${looks - seen} looks at the clock`);
          }
        }
      } finally {
        end();
      }
      // Four hashes of two seconds and more, and the middle one of the five has not moved.
      assert.equal(waits(), alone, what);
    }
  } finally {
    pow.powClock.now = clock;
    setHashBackend(was);
  }
});

// (The other way round, the cover's key is the one left in place.)
test('while work of a sync runs beside the thread the cover comes before the header: its key set-up is made though it was in place, and its own key is the one left in place', () => {
  assert.equal(hashBackendKind(), 'native');
  const anew = pow.shearHashPow[HASH_ANEW];
  for (const [what, begin] of Object.entries(WORK_BESIDE)) {
    const h = header();
    const end = begin();
    try {
      // The header's key is in place, by the addon's own count.
      const digest = shearHash(h);
      let builds = hashKeyBuilds();
      shearHash(sibling(h));
      assert.equal(hashKeyBuilds() - builds, 0, `${what}, control: its key is in place`);
      builds = hashKeyBuilds();
      assert.deepEqual(anew(h), digest, what);
      assert.equal(hashKeyBuilds() - builds, 2, `${what}: the cover's set-up, and then the header's own`);
      // The next header of that key needs none, as at a node that never saw this one.
      builds = hashKeyBuilds();
      shearHash(sibling(h));
      assert.equal(hashKeyBuilds() - builds, 0, `${what}: the key in place after it is the header's own`);
    } finally {
      end();
    }
  }
  assert.deepEqual([pow.powLater.flying, BESIDE.size], [0, 0]);
});

test('with nothing beside the thread a hash made anew right after another hashes no cover', () => {
  const anew = pow.shearHashPow[HASH_ANEW];
  assert.deepEqual([pow.powLater.flying, BESIDE.size], [0, 0]);
  anew(header());
  const before = pow.powStats();
  const h = header();
  assert.deepEqual(anew(h), shearHash(h));
  assert.deepEqual(pow.powStats(), { ...before, hashed: before.hashed + 1, kept: before.kept + 1 });
});

// (The two ways use the same threads, each with its cache.)
test('the threads the blocking batch filled the caches of count as held: hashes made later use them with no memory free', async () => {
  const keptAhead = { ...pow.powAhead };
  const kept = { ...pow.powLater };
  const ahead = pow.shearHashPow[HASH_AHEAD];
  try {
    pow.powAhead.env = () => ({});
    pow.powAhead.held = true;
    // As many as there were headers, and no more than the addon has threads.
    pow.powLater.held = 0;
    assert.equal(ahead([header(), header(), header()]), 3);
    assert.equal(pow.powLater.held, Math.min(3, hashBatchWorkers()));
    pow.powLater.workers = () => 2;
    pow.powLater.held = 0;
    assert.equal(ahead([header(), header(), header()]), 3);
    assert.equal(pow.powLater.held, 2);
    // They are used, whatever memory is free then.
    pow.powAhead.spare = () => 0;
    const widths = [];
    pow.powLater.batch = async (list) => {
      widths.push(list.length);
      return list.map((h) => shearHash(h));
    };
    assert.equal(await later([header(), header(), header(), header()], 2), 4);
    assert.deepEqual(widths, [2, 2]);
    // A smaller batch does not lower it, and one that made nothing does not raise it.
    pow.powLater.workers = () => 4;
    pow.powLater.held = 3;
    assert.equal(ahead([header(), header()]), 2);
    assert.equal(pow.powLater.held, 3);
    pow.powLater.held = 0;
    assert.equal(ahead([header()]), 0);
    assert.equal(pow.powLater.held, 0);
  } finally {
    Object.assign(pow.powAhead, keptAhead);
    Object.assign(pow.powLater, kept);
  }
});

// (The other way round.)
test('the threads hashes made later filled the caches of count as held for the blocking batch: it runs with no memory free once all of them are, and not before', () => {
  const keptAhead = { ...pow.powAhead };
  const kept = { ...pow.powLater };
  const ahead = pow.shearHashPow[HASH_AHEAD];
  // Two headers handed to the blocking way, with `held` threads' caches filled by the other.
  const ask = (held) => {
    pow.powAhead.held = false;
    pow.powLater.held = held;
    return ahead([header(), header()]);
  };
  try {
    pow.powAhead.env = () => ({});
    pow.powAhead.spare = () => 0;
    pow.powLater.workers = () => 2;
    assert.equal(ask(0), 0);
    assert.equal(ask(1), 0, 'one thread still needs its cache');
    assert.equal(pow.powAhead.held, false);
    assert.equal(ask(2), 2);
    // Turned off by the operator it stays off, whatever is held.
    pow.powAhead.env = () => ({ SHEAR_HASH_AHEAD: 'off' });
    assert.equal(ask(2), 0);
    // An addon that does not say how many threads it has: nothing says they are all held.
    pow.powAhead.env = () => ({});
    pow.powLater.workers = () => null;
    assert.equal(ask(2), 0);
  } finally {
    Object.assign(pow.powAhead, keptAhead);
    Object.assign(pow.powLater, kept);
  }
});
