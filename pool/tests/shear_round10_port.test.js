// The round-10 findings at the miner port: a proof is judged as it stood at the minute's start;
// a share taken clears no failures at its second; a rig's next login takes its own last seat;
// and the look ahead goes in the order turns are served, and waits while the supply replay
// hashes.
import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import { devNode } from '../../crypto/qr/dev_kit.js';
import { SHARE_WIRE } from '../src/shear_fair.js';

const SIG = Buffer.from([0x0d, 0x0a, 0x0d, 0x0a, 0x00, 0x0d, 0x0a, 0x51, 0x55, 0x49, 0x54, 0x0a]);
function v2(ip) {
  const body = Buffer.concat([Buffer.from(ip.split('.').map(Number)), Buffer.from([127, 0, 0, 1]), Buffer.from([0x9c, 0x40, 0x04, 0x57])]);
  return Buffer.concat([SIG, Buffer.from([0x21, 0x11, 0x00, body.length]), body]);
}
const pause = (ms) => new Promise((r) => setTimeout(r, ms));
async function until(check, what, ms = 8_000) {
  const end = Date.now() + ms;
  while (!check()) {
    if (Date.now() > end) throw new Error(`not ${what}`);
    await pause(5);
  }
}
// A connection from `ip`, behind the front's PROXY v2 header; logged in as `worker` unless null.
// half: it keeps sending after the pool ends its side, as frames already on their way do.
async function conn(port, ip, worker = null, { half = false } = {}) {
  const sock = net.connect({ host: '127.0.0.1', port, allowHalfOpen: half });
  const s = { sock, lines: [], closed: false, buf: '' };
  sock.on('data', (chunk) => {
    s.buf += chunk.toString('latin1');
    for (let nl = s.buf.indexOf('\n'); nl >= 0; nl = s.buf.indexOf('\n')) {
      s.lines.push(JSON.parse(s.buf.slice(0, nl)));
      s.buf = s.buf.slice(nl + 1);
    }
  });
  sock.on('close', () => { s.closed = true; });
  sock.on('error', () => {});
  await new Promise((r) => sock.once('connect', r));
  sock.write(v2(ip));
  if (worker !== null) {
    sock.write(`${JSON.stringify({ worker })}\n`);
    await until(() => s.lines.length > 0 || s.closed, `${worker} answered`);
  }
  return s;
}
// A share frame whose header's first byte names who sent it, of the share tier `tier` (its
// coinbase's tier byte: the share's work is 2^tier).
const TIER_AT = 128 + 48;
const frame = (id, tier = 1) => {
  const f = Buffer.alloc(SHARE_WIRE, 0x01);
  f[0] = id;
  f[TIER_AT] = tier;
  return f;
};
const busy = (ms) => {
  const end = performance.now() + ms;
  while (performance.now() < end) { /* a check's cost */ }
};
// One share of `s`, answered.
async function share(s, id, tier) {
  const had = s.lines.length;
  s.sock.write(frame(id, tier));
  await until(() => s.lines.length > had || s.closed, `share ${id} answered`);
  assert.equal(s.lines[had]?.ok, true, JSON.stringify(s.lines));
}


test('round 10: a proof is judged as it stood at the minute\'s start, so it ends only at a minute\'s start, not at the second of its last share', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const admit = ({ header }) => {
    if (header[0] === 9) return { ok: false, reason: 'share_work' };
    if (header[0] === 40) return { ok: true };
    return { ok: false, reason: 'share_stale' };
  };
  const minuteMs = 2_000;
  const provenMs = 3_000;
  const stratum = await startStratum({ node, proxy: 'v2', admit, minuteMs, provenMs });
  const keep = [];
  try {
    const k = await conn(stratum.port, '192.0.2.60', 'k');
    keep.push(k);
    // Early in a minute, a share of the address is taken: it is proven at the next minute's
    // start and the one after (1.85 s and 3.85 s after the share), and not at the one after that.
    await until(() => Date.now() % minuteMs > 100 && Date.now() % minuteMs < 200, 'early in a minute', 4_000);
    const t = Date.now();
    k.sock.write(frame(40));
    await until(() => k.lines.length >= 2, 'the share answered');
    assert.equal(k.lines[1].ok, true);
    // Past the share's own 3 s, and before the minute's start at which its proof ends.
    await until(() => Date.now() - t > provenMs + 100, 'past the share\'s own proof', 5_000);
    assert.ok(Date.now() % minuteMs > 1_000, 'still in the minute before the proof ends');
    for (let i = 0; i < 3; i++) {
      const j = await conn(stratum.port, '192.0.2.60', `j${i}`);
      keep.push(j);
      j.sock.write(frame(9));
      await until(() => j.closed, `junk ${i} hung up`);
    }
    const probe = await conn(stratum.port, '192.0.2.60');
    keep.push(probe);
    await pause(100);
    assert.equal(probe.closed, false, 'not refused: proven at this minute\'s start');
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('round 10: a share taken does not clear the failures of before at its second; the address is refused to the next minute\'s start', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const admit = ({ header }) => {
    if (header[0] === 9) return { ok: false, reason: 'share_work' };
    if (header[0] === 40) return { ok: true };
    return { ok: false, reason: 'share_stale' };
  };
  const minuteMs = 2_000;
  const stratum = await startStratum({ node, proxy: 'v2', admit, minuteMs });
  const keep = [];
  try {
    const k = await conn(stratum.port, '192.0.2.61', 'k');
    keep.push(k);
    await until(() => Date.now() % minuteMs > 100 && Date.now() % minuteMs < 300, 'early in a minute', 4_000);
    const minute = Math.floor(Date.now() / minuteMs);
    const junk = async (i) => {
      const j = await conn(stratum.port, '192.0.2.61', `j${i}`);
      keep.push(j);
      j.sock.write(frame(9));
      await until(() => j.closed, `junk ${i} hung up`);
    };
    await junk(0);
    await junk(1);
    // The address's first share is taken, then its third failure comes, in the same minute.
    k.sock.write(frame(40));
    await until(() => k.lines.length >= 2, 'the share answered');
    assert.equal(k.lines[1].ok, true);
    await junk(2);
    assert.equal(Math.floor(Date.now() / minuteMs), minute, 'all in one minute');
    const soon = await conn(stratum.port, '192.0.2.61');
    keep.push(soon);
    await until(() => soon.closed, 'refused within the minute');
    // From the next minute's start it is proven: let in.
    await until(() => Math.floor(Date.now() / minuteMs) > minute && Date.now() % minuteMs > 150, 'into the next minute', 4_000);
    const later = await conn(stratum.port, '192.0.2.61');
    keep.push(later);
    await pause(100);
    assert.equal(later.closed, false, 'let in from the next minute\'s start');
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('round 10: a rig\'s next login takes its own last seat, never another rig\'s of its address', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const stratum = await startStratum({ node, proxy: 'v2', maxSockets: 4, pendingRoom: 1 });
  const keep = [];
  try {
    // Two rigs behind one address, the other's seat the oldest.
    const other = await conn(stratum.port, '192.0.2.80', 'rig2');
    const mine = await conn(stratum.port, '192.0.2.80', 'rig1');
    const b = [];
    for (let i = 0; i < 2; i++) b.push(await conn(stratum.port, '192.0.2.81', `b${i}`));
    keep.push(other, mine, ...b);
    const again = await conn(stratum.port, '192.0.2.80', 'rig1');
    keep.push(again);
    assert.equal(again.lines[0]?.ok, true, JSON.stringify(again.lines));
    await until(() => mine.closed || other.closed || b.some((s) => s.closed), 'a seat given up');
    await pause(50);
    assert.deepEqual({ mine: mine.closed, other: other.closed, b: b.map((s) => s.closed) }, { mine: true, other: false, b: [false, false] });
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('round 10: no hash is made ahead while the supply replay is hashing a block on the same threads', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const ahead = [];
  let replaying = true;
  const admit = () => {
    busy(30);
    return { ok: false, reason: 'share_stale' };
  };
  const hashAhead = (shares) => ahead.push(shares.length);
  const stratum = await startStratum({ node, proxy: 'v2', admit, hashAhead, aheadWidth: 4, aheadNow: () => !replaying });
  const keep = [];
  try {
    const rigs = [];
    for (let i = 0; i < 6; i++) rigs.push(await conn(stratum.port, `192.0.2.${110 + i}`, `r${i}`));
    keep.push(...rigs);
    for (let i = 0; i < 6; i++) rigs[i].sock.write(frame(10 + i));
    await until(() => rigs.every((s) => s.lines.length >= 2), 'every share answered', 10_000);
    assert.deepEqual(ahead, [], 'none made ahead while the replay hashes');
    replaying = false;
    for (let i = 0; i < 6; i++) rigs[i].sock.write(frame(20 + i));
    await until(() => rigs.every((s) => s.lines.length >= 3), 'every second share answered', 10_000);
    assert.ok(ahead.length > 0, 'made ahead once the replay is not hashing');
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('round 10: the look ahead lists turns in the order they are served, and passes over those it is told to', async () => {
  const { CheckTurns } = await import('../src/shear_fair.js');
  let now = 0;
  const turns = new CheckTurns({ now: () => now });
  // One group of three network blocks, an address each.
  const t1 = turns.join('U', 'a1', 'b1');
  const t2 = turns.join('U', 'a2', 'b2');
  const t3 = turns.join('U', 'a3', 'b3');
  const me = turns.join('v4:192.0.2.120');
  for (const t of [t1, t2, t3]) turns.want(t);
  // b1 is served; then b2 is next in the group's round.
  let r = turns.next();
  for (let i = 0; i < 100 && r.turn !== t1; i++) {
    now += r.waitMs ?? 1;
    r = turns.next();
  }
  assert.equal(r.turn, t1);
  turns.charge(t1, 1, false);
  now += 1000;
  turns.want(t1);
  turns.want(me);
  assert.deepEqual(turns.upcoming(me, 3), [t2, t3, t1]);
  assert.deepEqual(turns.upcoming(me, 2, (t) => t === t2), [t3, t1]);
});

test('round 10: the pool holds the port\'s look ahead while its supply replay steps', async () => {
  const { readFileSync } = await import('node:fs');
  const boot = readFileSync(new URL('../src/shear_boot.js', import.meta.url), 'utf8');
  assert.match(boot, /aheadNow: \(\) => supply === null \|\| !supply\.stepping,/);
});
