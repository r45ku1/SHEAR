// A login takes its job from the cache of the tip (Owner ruling C-1244 card P1): the node's
// candidate is made once for each tip and shared by the logins on it. A job is made again at a new tip or the minute's start alone,
// and each connection is still given a fee commitment of its own.
import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import { devNode } from '../../crypto/qr/dev_kit.js';

function open(port) {
  return new Promise((resolve, reject) => {
    const sock = net.connect({ host: '127.0.0.1', port });
    const s = { sock, lines: [], closed: false, buf: '' };
    sock.on('data', (chunk) => {
      s.buf += chunk.toString('utf8');
      for (let nl = s.buf.indexOf('\n'); nl >= 0; nl = s.buf.indexOf('\n')) {
        s.lines.push(JSON.parse(s.buf.slice(0, nl)));
        s.buf = s.buf.slice(nl + 1);
      }
    });
    sock.on('close', () => { s.closed = true; });
    sock.on('error', () => {});
    sock.once('connect', () => resolve(s));
    sock.once('error', reject);
  });
}
const pause = (ms) => new Promise((r) => setTimeout(r, ms));
async function until(check, what, ms = 4_000) {
  const end = Date.now() + ms;
  while (!check()) {
    if (Date.now() > end) throw new Error(`not ${what}`);
    await pause(5);
  }
}

test('the cache makes a job once for each tip, and again only when the tip moves', async () => {
  const mod = await import('../src/shear_job.js');
  assert.equal(typeof mod.jobCache, 'function', 'jobCache');
  const node = { height: 5, tip: { id: Buffer.alloc(48, 1) } };
  let made = 0;
  const cache = mod.jobCache(node, { make: () => ({ ok: true, n: ++made }) });
  assert.equal(cache.current().n, 1);
  assert.equal(cache.current().n, 1);
  node.height = 6;
  node.tip = { id: Buffer.alloc(48, 2) };
  assert.equal(cache.current().n, 2);
  // A branch of the same height is another tip.
  node.tip = { id: Buffer.alloc(48, 3) };
  assert.equal(cache.current().n, 3);
  assert.equal(made, 3);
});

test('a job is made again at a new tip or at the minute\'s start, and at no other time: its body tells no login second', async () => {
  const mod = await import('../src/shear_job.js');
  // A minute's jobs share one header time (mod.JOB_TIME_MS); a body made again within the
  // minute would take that second's shares and transactions, and place the finder's login.
  let t = 5 * 60_000 + 10;
  const node = { height: 5, tip: { id: Buffer.alloc(48, 1) }, now: () => BigInt(t) };
  let made = 0;
  const cache = mod.jobCache(node, { make: () => ({ ok: true, n: ++made }) });
  assert.equal(cache.current().n, 1);
  t += 1_500;
  assert.equal(cache.current().n, 1);
  t = 6 * 60_000 - 1;
  assert.equal(cache.current().n, 1);
  t = 6 * 60_000;
  assert.equal(cache.current().n, 2);
  t += 30_000;
  assert.equal(cache.current().n, 2);
  node.height = 6;
  node.tip = { id: Buffer.alloc(48, 2) };
  assert.equal(cache.current().n, 3);
  assert.equal(made, 3);
});

test('a job the node could not make is made again after a short while, not at every login', async () => {
  const mod = await import('../src/shear_job.js');
  assert.equal(typeof mod.jobCache, 'function', 'jobCache');
  assert.ok(Number.isInteger(mod.JOB_RETRY_MS) && mod.JOB_RETRY_MS > 0 && mod.JOB_RETRY_MS <= 5_000);
  const node = { height: 5, tip: { id: Buffer.alloc(48, 1) } };
  let t = 0;
  let made = 0;
  const cache = mod.jobCache(node, { make: () => ({ ok: false, reason: 'node_halted', n: ++made }), now: () => t });
  assert.equal(cache.tick().n, 1);
  t += mod.JOB_RETRY_MS - 1;
  assert.equal(cache.tick().n, 1);
  // A login makes none; the pool's clock asks again once the while is out.
  t += 1;
  assert.equal(cache.current().n, 1);
  assert.equal(cache.tick().n, 2);
});

test('logins on one tip make one candidate, and each is given a fee commitment of its own', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  let candidates = 0;
  const made = node.candidate.bind(node);
  node.candidate = (...args) => {
    candidates += 1;
    return made(...args);
  };
  let opened = 0;
  const fee = {
    open: () => ({ ok: true, feeBps: 100, poolCommitment: Buffer.alloc(48, ++opened) }),
    drop() {},
  };
  const stratum = await startStratum({ node, fee });
  const keep = [];
  try {
    for (let i = 0; i < 5; i++) {
      const s = await open(stratum.port);
      keep.push(s);
      s.sock.write(`${JSON.stringify({ worker: `rig-${i}` })}\n`);
      await until(() => s.lines.length > 0, `login ${i}`);
      assert.equal(s.lines[0].ok, true);
    }
    assert.equal(candidates, 1, 'one candidate for the tip');
    const jobs = keep.map((s) => s.lines[0].job);
    assert.equal(new Set(jobs.map((j) => j.poolCommitment)).size, 5, 'a commitment for each connection');
    const bare = jobs.map(({ poolCommitment, ...rest }) => JSON.stringify(rest));
    assert.equal(new Set(bare).size, 1, 'the same job otherwise');
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('a job that throws as it is made leaves no old tip\'s job and is a refusal, made again after a short while by the pool\'s clock, not at a login (round 6)', async () => {
  const { jobCache, JOB_RETRY_MS } = await import('../src/shear_job.js');
  let t = 1_000;
  const node = { height: 1, tip: { id: Buffer.alloc(48, 1) } };
  let fail = false;
  let made = 0;
  const cache = jobCache(node, { now: () => t, make: () => { made += 1; if (fail) throw new Error('chain'); return { ok: true, height: node.height }; } });
  assert.equal(cache.tick().height, 1);
  node.height = 2;
  node.tip = { id: Buffer.alloc(48, 2) };
  fail = true;
  assert.deepEqual(cache.tick(), { ok: false, reason: 'chain_unread' });
  // A login in the meantime is given the refusal, never the old tip's job, and makes none.
  assert.deepEqual(cache.current(), { ok: false, reason: 'chain_unread' });
  assert.deepEqual(cache.current(), { ok: false, reason: 'chain_unread' });
  assert.equal(made, 2);
  fail = false;
  t += JOB_RETRY_MS - 1;
  cache.tick();
  assert.equal(made, 2);
  t += 1;
  assert.equal(cache.tick().height, 2);
  assert.equal(cache.current().height, 2);
  assert.equal(made, 3);
});

test('the pool\'s clock makes the job at the minute\'s start: a login later in the minute is given that job, made from that moment', async () => {
  const mod = await import('../src/shear_job.js');
  assert.ok(Number.isInteger(mod.JOB_TICK_MS) && mod.JOB_TICK_MS > 0 && mod.JOB_TICK_MS <= 100);
  let t = 5 * 60_000 + 10;
  let reads = 0;
  const node = { height: 5, tip: { id: Buffer.alloc(48, 1) }, now: () => { reads += 1; return BigInt(t); } };
  const walls = [];
  const cache = mod.jobCache(node, { make: (n, wall) => { walls.push(wall); return { ok: true, n: walls.length }; } });
  cache.tick();
  t = 6 * 60_000;
  cache.tick();
  t += 30_000;
  // The login, half a minute on, is given the job made at the minute's start.
  assert.equal(cache.current().n, 2);
  assert.deepEqual(walls, [5n * 60_000n + 10n, 6n * 60_000n]);
  // The job is made from the clock read its key was made from: one read for each.
  reads = 0;
  t = 7 * 60_000;
  cache.tick();
  assert.equal(reads, 1);
  assert.deepEqual(walls.at(-1), 7n * 60_000n);
});
