// ShearK-Miner on a pool (quill/pool.js): the seat it mines on, and when it asks for the next
// (the Owner's card C-1285 item 1). A pool job is kept until its tip or its minute changes, and
// is mined while the next is dialled; a refused dial leaves the live seat mining, while its
// parent can still be in the last SHARE_VALID_BLOCKS blocks (crypto/qr/share_dag.js); a share
// waiting for its answer does not stop the hashing. A stand-in seat and a stand-in hash, with
// the clocks told by the test.
import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import { randomBytes } from 'node:crypto';
import { TEMPLATE_KEYS, QHEADER_LEN, decodeHeader, headerId } from '../../crypto/qr/block.js';
import { claimKeySecret, claimKeyTag } from '../../crypto/qr/dins.js';
import { decodeCoinbase, SHARE_VALID_BLOCKS } from '../../crypto/qr/share_dag.js';
import { BLOCK_INTERVAL_MS } from '../../crypto/qr/difficulty.js';
import { CANDIDATE_MAX_MS } from '../../sentinel/src/solo.js';
import { walletKeys } from '../../crypto/qr/tx_build.js';
import { dialPool, poolMiner } from '../quill/pool.js';

// A block of 2^20 work: shares at its floor are of tier 13, the tier picked for a share every ms.
const BITS = 20 << 16;
const MISS = Buffer.alloc(32, 0xff);
// Meets tier 13 and up to tier 19 (below 2^237); not the block (below 2^236).
const SHARE = Buffer.concat([Buffer.from([0x00, 0x00, 0x10]), Buffer.alloc(29, 0xff)]);
// Meets the block too.
const BLOCK = Buffer.concat([Buffer.from([0x00, 0x00, 0x01]), Buffer.alloc(29, 0xff)]);
const COUNTS = new Set(['items', 'nullifiers', 'claimNullifiers', 'bytes']);
// A minute's start on the wall clock, and ten seconds into it.
const T0 = 1_800_000_000_000 - (1_800_000_000_000 % 60_000) + 10_000;
const LIFE_MS = SHARE_VALID_BLOCKS * Number(BLOCK_INTERVAL_MS);
const tag = claimKeyTag(claimKeySecret(walletKeys().sk, 0));

async function until(cond, what, ms = 5_000) {
  const from = Date.now();
  while (!cond()) {
    if (Date.now() - from > ms) throw new Error(`waited_too_long: ${what}`);
    await new Promise((r) => setTimeout(r, 5));
  }
}
const pause = (ms) => new Promise((r) => setTimeout(r, ms));

// A pool job as dialPool gives it.
function jobOf({ feeBps = 0 } = {}) {
  const template = {};
  for (const k of TEMPLATE_KEYS) template[k] = COUNTS.has(k) ? 0n : randomBytes(48);
  return { prev: randomBytes(48), timeMs: BigInt(T0), bits: BITS, template, dev: false, feeBps, poolCommitment: feeBps === 0 ? Buffer.alloc(48) : randomBytes(48) };
}

// A seat: answers each share with `answer(bytes)`, or holds the answer until told (`hold`).
function seatOf({ feeBps = 0, answer = () => ({ ok: true }), hold = false } = {}) {
  const s = { job: jobOf({ feeBps }), sent: [], closes: 0, gone: false, held: [] };
  Object.defineProperty(s, 'closed', { get: () => s.gone });
  s.submit = (bytes) => {
    s.sent.push(bytes);
    if (hold) return new Promise((r) => s.held.push(() => r(answer(bytes))));
    return Promise.resolve(answer(bytes));
  };
  s.close = () => {
    s.closes += 1;
    s.gone = true;
  };
  // Each share it was sent: the job's own parent, and the commitment it names.
  s.shares = () => s.sent.map((b) => ({ prev: decodeHeader(b.subarray(0, QHEADER_LEN)).prev, commitment: decodeCoinbase(b.subarray(QHEADER_LEN)).commitment.toString('hex') }));
  return s;
}

// The dials, in order: a seat, an Error (refused), a function (called), or 'hold' (answered
// when the test says). Past the list, every dial is refused with `then`.
function dialer(list, then = 'pool_syncing') {
  const d = { calls: 0, held: [] };
  d.dial = () => {
    d.calls += 1;
    const next = list.shift();
    if (next === 'hold') return new Promise((resolve, reject) => d.held.push({ resolve, reject }));
    if (typeof next === 'function') return next();
    if (next instanceof Error) return Promise.reject(next);
    if (next !== undefined) return Promise.resolve(next);
    return Promise.reject(new Error(then));
  };
  return d;
}

// A stand-in hash: one round a batch; `next` holds what the coming rounds find.
function rig() {
  const r = { rounds: 0, next: [] };
  r.hashBatch = async (headers) => {
    r.rounds += 1;
    await new Promise((x) => setImmediate(x));
    const found = r.next.shift() ?? null;
    return headers.map((_, i) => (i === 0 && found === 'share' ? SHARE : i === 0 && found === 'block' ? BLOCK : MISS));
  };
  // The same rounds, through the range search the miner ships. A mark already set is not hashed.
  r.hashSearch = async (header, workHex, count, mark) => {
    r.rounds += 1;
    await new Promise((x) => setImmediate(x));
    if (mark && mark[0] === 1) return { nonce: null, digest: null, hashes: 0 };
    const found = r.next.shift() ?? null;
    if (found === 'share' || found === 'block') {
      return { nonce: header.readBigUInt64LE(112), digest: found === 'share' ? SHARE : BLOCK, hashes: 1 };
    }
    return { nonce: null, digest: null, hashes: 4 };
  };
  return r;
}

function minerOf({ d, r, retryMs = 40, events = [] }) {
  const t = { mono: 0, wall: T0 };
  const miner = poolMiner({
    dial: d.dial, claimKey: tag, keep: () => true, hashBatch: r.hashBatch, hashSearch: r.hashSearch, batch: 4, retryMs, everyMs: 1,
    clock: () => t.mono, wall: () => t.wall, onEvent: (e) => events.push(e),
  });
  return { miner, t, events };
}

const commitmentsOf = (seat) => seat.shares().map((x) => x.commitment);

test('a pool job is kept while its tip and its minute stay: no login again within the minute, past the 15 s of a solo job', async () => {
  const a = seatOf();
  const b = seatOf();
  const d = dialer([a, b]);
  const r = rig();
  const { miner, t } = minerOf({ d, r });
  try {
    miner.start();
    await until(() => r.rounds >= 5, 'hashing');
    // Past a solo candidate's age, the wall clock still in the minute the job was had in.
    t.mono += 4 * CANDIDATE_MAX_MS;
    t.wall += 40_000;
    const was = r.rounds;
    await until(() => r.rounds >= was + 20, 'more hashing');
    assert.equal(d.calls, 1, 'no login again while the tip and the minute stay');
    assert.equal(a.closes, 0);
    // A share on it: sent on the seat it was had on, under the job's parent.
    r.next.push('share');
    await until(() => miner.stats.shares === 1, 'a share');
    assert.ok(a.shares()[0].prev.equals(a.job.prev));
    // The next minute: the next job is asked for, and the seat before goes.
    t.wall += 15_000;
    await until(() => d.calls === 2 && a.closes === 1, 'a login at the minute');
    r.next.push('share');
    await until(() => miner.stats.shares === 2, 'a share on the new job');
    assert.equal(b.sent.length, 1);
    assert.ok(b.shares()[0].prev.equals(b.job.prev));
    assert.equal(a.sent.length, 1);
  } finally {
    await miner.stop();
  }
});

test('a share on a job with no fee keeps the seat: the search goes on with a fresh secret, and no login is made', async () => {
  const a = seatOf();
  const d = dialer([a, seatOf()]);
  const r = rig();
  const { miner } = minerOf({ d, r });
  try {
    miner.start();
    r.next.push('share', null, 'share', null, 'share');
    await until(() => miner.stats.shares === 3, 'three shares');
    assert.equal(d.calls, 1);
    assert.equal(a.closes, 0);
    const c = commitmentsOf(a);
    assert.equal(new Set(c).size, 3, 'one secret, one share');
  } finally {
    await miner.stop();
  }
});

test('a new tip the miner learns of is a login at once: its own block taken, and a share answered share_stale', async () => {
  // Its own block: the chain is on it now.
  {
    const a = seatOf();
    const b = seatOf();
    const d = dialer([a, b]);
    const r = rig();
    const { miner } = minerOf({ d, r });
    try {
      miner.start();
      r.next.push('block');
      await until(() => d.calls === 2 && a.closes === 1, 'a login after its own block');
      assert.equal(miner.stats.shares, 1);
      r.next.push('share');
      await until(() => b.sent.length === 1, 'a share on the next tip');
    } finally {
      await miner.stop();
    }
  }
  // A share too late: the job's parent has left the last blocks.
  {
    const a = seatOf({ answer: () => ({ ok: false, reason: 'share_stale' }) });
    const b = seatOf();
    const d = dialer([a, b]);
    const r = rig();
    const { miner, events } = minerOf({ d, r });
    try {
      miner.start();
      r.next.push('share');
      await until(() => d.calls === 2 && a.closes === 1, 'a login after a stale share');
      assert.equal(miner.stats.stale, 1);
      assert.ok(events.some((e) => e.type === 'stale'));
      r.next.push('share');
      await until(() => b.sent.length === 1, 'a share on the next job');
    } finally {
      await miner.stop();
    }
  }
});

// A port that hangs up before a job (a full port), and a port nobody listens on.
async function shutPorts() {
  const socks = new Set();
  const full = net.createServer((s) => {
    socks.add(s);
    s.on('error', () => {});
    s.end();
  });
  await new Promise((r) => full.listen(0, '127.0.0.1', r));
  const gone = net.createServer();
  await new Promise((r) => gone.listen(0, '127.0.0.1', r));
  const gonePort = gone.address().port;
  await new Promise((r) => gone.close(r));
  return {
    full: () => dialPool({ host: '127.0.0.1', port: full.address().port, worker: 'rig-f', book: 'shear-regtest-q1', timeoutMs: 2_000 }),
    gone: () => dialPool({ host: '127.0.0.1', port: gonePort, worker: 'rig-f', book: 'shear-regtest-q1', timeoutMs: 2_000 }),
    close: () => new Promise((r) => {
      for (const s of socks) s.destroy();
      full.close(r);
    }),
  };
}

test('a refused dial for the next job leaves the live seat mining: each refusal, a full port and a shut one', async () => {
  const ports = await shutPorts();
  try {
    const refusals = [
      ['pool_syncing', /^pool_syncing$/, () => Promise.reject(new Error('pool_syncing'))],
      ['fee_unsaved', /^fee_unsaved$/, () => Promise.reject(new Error('fee_unsaved'))],
      ['hash_fault', /^hash_fault$/, () => Promise.reject(new Error('hash_fault'))],
      // (A port that hangs up as the login is written may be told as a reset.)
      ['full port', /^(pool_login|ECONNRESET|EPIPE)$/, ports.full],
      ['shut port', /^ECONNREFUSED$/, ports.gone],
    ];
    for (const [reason, told, refuse] of refusals) {
      const a = seatOf();
      const b = seatOf();
      const refusing = Array.from({ length: 6 }, () => refuse);
      const d = dialer([a, ...refusing, b]);
      const r = rig();
      const { miner, t, events } = minerOf({ d, r });
      try {
        miner.start();
        await until(() => r.rounds >= 3, `${reason}: hashing`);
        t.wall += 60_000;
        t.mono += 60_000;
        await until(() => events.some((e) => e.type === 'unreached' && told.test(e.reason)), `${reason}: told`);
        assert.equal(a.closes, 0, `${reason}: the live seat stays`);
        const was = r.rounds;
        await until(() => r.rounds >= was + 10, `${reason}: hashing on`);
        r.next.push('share');
        await until(() => miner.stats.shares === 1, `${reason}: a share on the live job`);
        assert.equal(a.sent.length, 1);
        // Tried again, paced: never more than one a retryMs (40 ms) after the first.
        const from = Date.now();
        const calls = d.calls;
        await pause(200);
        assert.ok(d.calls - calls <= Math.ceil((Date.now() - from) / 40) + 1, `${reason}: paced`);
        // A dial that gives a seat: the miner moves to it, and the seat before goes.
        await until(() => b.closes === 0 && d.calls >= 8 && a.closes === 1, `${reason}: moved to the new seat`, 5_000);
        r.next.push('share');
        await until(() => b.sent.length === 1, `${reason}: a share on the new seat`);
        assert.equal(miner.running, true);
        assert.ok(!events.some((e) => e.type === 'stopped' || e.type === 'lost'), reason);
      } finally {
        await miner.stop();
      }
    }
  } finally {
    await ports.close();
  }
});

test('a live job that can no longer be valid is stopped: its window is past, or a share on it came too late', async () => {
  // No new seat for longer than the last SHARE_VALID_BLOCKS blocks take.
  {
    const a = seatOf();
    const d = dialer([a]);
    const r = rig();
    const { miner, t, events } = minerOf({ d, r });
    try {
      miner.start();
      await until(() => r.rounds >= 3, 'hashing');
      t.wall += 60_000;
      t.mono += 60_000;
      await until(() => d.calls >= 2, 'a refused dial');
      t.mono += LIFE_MS - 61_000;
      await pause(60);
      assert.equal(a.closes, 0, 'still in its window');
      t.mono += 2_000;
      await until(() => a.closes === 1, 'the job is left');
      assert.ok(events.some((e) => e.type === 'expired'));
      await pause(30);
      const was = r.rounds;
      await pause(150);
      assert.equal(r.rounds, was, 'no hashing on a job that can no longer be valid');
      // With no live seat it goes on as before: dialling again, paced.
      const calls = d.calls;
      await until(() => d.calls >= calls + 2, 'dialling again');
      assert.equal(miner.running, true);
    } finally {
      await miner.stop();
    }
  }
  // A share answered share_stale while no new seat is had: the job is left.
  {
    const a = seatOf({ answer: () => ({ ok: false, reason: 'share_stale' }) });
    const d = dialer([a]);
    const r = rig();
    const { miner, t } = minerOf({ d, r });
    try {
      miner.start();
      await until(() => r.rounds >= 3, 'hashing');
      t.wall += 60_000;
      t.mono += 60_000;
      await until(() => d.calls >= 2, 'a refused dial');
      r.next.push('share');
      await until(() => a.closes === 1, 'the job is left');
      await pause(30);
      const was = r.rounds;
      await pause(150);
      assert.equal(r.rounds, was);
    } finally {
      await miner.stop();
    }
  }
});

test('the hash goes on while the next job is dialled, and the miner moves to it when it comes', async () => {
  const a = seatOf();
  const b = seatOf();
  const d = dialer([a, 'hold']);
  const r = rig();
  const { miner, t } = minerOf({ d, r });
  try {
    miner.start();
    await until(() => r.rounds >= 3, 'hashing');
    t.wall += 60_000;
    t.mono += 60_000;
    await until(() => d.calls === 2, 'the next dial');
    const was = r.rounds;
    await until(() => r.rounds >= was + 10, 'hashing while the dial is on its way');
    r.next.push('share');
    await until(() => a.sent.length === 1, 'a share on the live job meanwhile');
    assert.equal(a.closes, 0);
    d.held.shift().resolve(b);
    await until(() => a.closes === 1, 'the old seat goes');
    r.next.push('share');
    await until(() => b.sent.length === 1, 'a share on the new job');
  } finally {
    const stopped = miner.stop();
    for (const h of d.held) h.reject(new Error('pool_syncing'));
    await stopped;
  }
});

test('the hash goes on while a share waits for its answer; shares found meanwhile are sent in order, each after the answer before it', async () => {
  const a = seatOf({ hold: true });
  const d = dialer([a]);
  const r = rig();
  const events = [];
  const { miner } = minerOf({ d, r, events });
  const stopped = [];
  try {
    miner.start();
    r.next.push('share');
    await until(() => a.sent.length === 1, 'the first share');
    const was = r.rounds;
    await until(() => r.rounds >= was + 10, 'hashing while the answer is due');
    r.next.push('share');
    await until(() => r.next.length === 0, 'a second share found');
    await pause(30);
    assert.equal(a.sent.length, 1, 'one share at a time waits for its answer on a seat');
    a.held.shift()();
    await until(() => a.sent.length === 2, 'the second share, after the answer of the first');
    a.held.shift()();
    await until(() => miner.stats.shares === 2, 'both taken');
    assert.equal(new Set(commitmentsOf(a)).size, 2);
    assert.deepEqual(events.filter((e) => e.type === 'share').length, 2);
    assert.equal(d.calls, 1);
  } finally {
    stopped.push(miner.stop());
    for (const f of a.held) f();
    await Promise.all(stopped);
  }
});

test('a job with a fee takes one share: the next job is dialled at once, while that share waits for its answer', async () => {
  const a = seatOf({ feeBps: 100, hold: true });
  const b = seatOf({ feeBps: 100 });
  const d = dialer([a, b]);
  const r = rig();
  const { miner } = minerOf({ d, r });
  const stopped = [];
  try {
    miner.start();
    r.next.push('share');
    await until(() => a.sent.length === 1, 'the share');
    await until(() => d.calls === 2, 'the next dial while the answer is due');
    assert.equal(a.held.length, 1, 'the answer is still due');
    r.next.push('share');
    await until(() => b.sent.length === 1, 'a share on the next job');
    assert.equal(a.sent.length, 1, 'nothing more on a job whose one share is sent');
    a.held.shift()();
    await until(() => a.closes === 1 && miner.stats.shares === 2, 'the old seat goes once answered');
  } finally {
    stopped.push(miner.stop());
    for (const f of a.held) f();
    await Promise.all(stopped);
  }
});

test('a live seat the pool hangs up on is lost: the next dial waits retryMs, as with no seat', async () => {
  const a = seatOf();
  const b = seatOf();
  const d = dialer([a, b]);
  const r = rig();
  const { miner, events } = minerOf({ d, r, retryMs: 120 });
  try {
    miner.start();
    await until(() => r.rounds >= 3, 'hashing');
    a.gone = true;
    const from = Date.now();
    await until(() => events.some((e) => e.type === 'lost'), 'lost');
    await until(() => d.calls === 2, 'dialled again');
    assert.ok(Date.now() - from >= 100, 'after retryMs');
    r.next.push('share');
    await until(() => b.sent.length === 1, 'a share on the new seat');
  } finally {
    await miner.stop();
  }
});

test('a taken block carries its header id, and the next job carries prev', async () => {
  const a = seatOf();
  a.answerMs = 15;
  const b = seatOf();
  const events = [];
  const d = dialer([a, () => {
    const block = events.find((e) => e.type === 'block');
    b.job.prev = Buffer.from(block.id, 'hex');
    b.answerMs = 22;
    return b;
  }]);
  const r = rig();
  const { miner } = minerOf({ d, r, events });
  try {
    miner.start();
    r.next.push('block');
    await until(() => d.calls === 2, 'the next job');
    const jobs = events.filter((e) => e.type === 'job');
    const block = events.find((e) => e.type === 'block');
    assert.equal(jobs[0].prev, a.job.prev.toString('hex'));
    assert.equal(jobs[0].bits, BITS);
    assert.equal(jobs[0].answerMs, 15);
    assert.equal(jobs[0].confirm, true);
    assert.equal(block.phase, 'committing');
    assert.equal(block.id, headerId(a.sent[0].subarray(0, QHEADER_LEN)).toString('hex'));
    assert.equal(jobs[1].prev, block.id);
    assert.equal(jobs[1].confirm, true);
    const { openScreen } = await import('../quill/screen.js');
    const screen = openScreen({ columns: 120, rows: 40, now: () => new Date(T0) });
    screen.facts({ worker: 'rig-7', pool: { name: 'pool.example:3334' } });
    screen.event({ type: 'block', phase: 'committing', id: block.id, height: 4 });
    screen.event(jobs[1]);
    assert.match(screen.text(), /Committed to the chain: the next block is being built on yours/);
  } finally {
    await miner.stop();
  }
});
