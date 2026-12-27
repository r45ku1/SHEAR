// The Owner's rulings on the round-8 cards, at the miner port.
//   K8-1: the port's checks run several at once: the hashes of the next shares waiting are made
//         together on the hash's own threads (at most the cores less one, up to four), and a
//         pool that dials its Sentinel node alone does not hash its own shares again when their
//         open copy comes back.
//   K8-2: one job per login; on a full port a login whose address holds another logged-in
//         connection with no share waiting takes that one's place first.
//   K8-3: the newcomers' places are shared by network block: with none that may give way, a
//         newcomer takes the place of the youngest connection not logged in of the block that
//         holds the most of them, where that block holds more than an even share.
//   K8-4: a share that fails its work costs a proven address four parts in all.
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
async function conn(port, ip, worker = null) {
  const sock = net.connect({ host: '127.0.0.1', port });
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


test('K8-1: before a check the hashes of the next shares waiting are made together, at most the width at once, and each check then finds its hash made', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const made = new Set();
  let dear = 0;
  const ahead = [];
  const admit = ({ header }) => {
    if (!made.has(header.toString('hex'))) {
      dear += 1;
      busy(30);
    }
    return { ok: false, reason: 'share_stale' };
  };
  const hashAhead = (shares) => {
    ahead.push(shares.length);
    busy(30);
    for (const s of shares) made.add(s.header.toString('hex'));
  };
  const stratum = await startStratum({ node, proxy: 'v2', admit, hashAhead, aheadWidth: 4 });
  const keep = [];
  try {
    const rigs = [];
    for (let i = 0; i < 8; i++) rigs.push(await conn(stratum.port, `192.0.2.${180 + i}`, `r${i}`));
    keep.push(...rigs);
    // A lead check holds the port while every rig's share comes in.
    for (let i = 0; i < 8; i++) rigs[i].sock.write(frame(10 + i));
    await until(() => rigs.every((s) => s.lines.length >= 2), 'every share answered', 10_000);
    assert.ok(ahead.length > 0, 'no hashes made ahead');
    assert.ok(ahead.every((n) => n >= 2 && n <= 4), `batches ${ahead.join()}`);
    assert.ok(dear <= 2, `${dear} checks hashed alone`);
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('K8-1: the pool\'s own way ahead gives the node\'s several-core hash the headers that pass all a share shows without its hash, two or more', async () => {
  const { nodeAhead } = await import('../src/shear_login.js');
  const { HASH_AHEAD } = await import('../../crypto/qr/ledger.js');
  const calls = [];
  const hash = () => Buffer.alloc(32, 1);
  Object.defineProperty(hash, HASH_AHEAD, { value: (headers) => calls.push(headers.map((h) => h[0])) });
  const node = { dag: { shareHash: hash, shareBefore: (s) => (s.header[0] === 9 ? { ok: false, reason: 'share_parent' } : { ok: true }) } };
  const share = (id) => ({ header: Buffer.alloc(128, id), coinbase: {}, template: {} });
  const ahead = nodeAhead(node);
  ahead([share(1), share(9), share(2)]);
  ahead([share(3), share(9)]);
  assert.deepEqual(calls, [[1, 2]]);
  // A node whose hash has no such way, or one that throws, is no fault.
  assert.doesNotThrow(() => nodeAhead({ dag: { shareHash: () => null, shareBefore: () => ({ ok: true }) } })([share(1), share(2)]));
  Object.defineProperty(hash, 'x', { value: 1 });
  const bad = () => null;
  Object.defineProperty(bad, HASH_AHEAD, { value: () => { throw new Error('x'); } });
  assert.doesNotThrow(() => nodeAhead({ dag: { shareHash: bad, shareBefore: () => ({ ok: true }) } })([share(1), share(2)]));
});

// A pool that dials seeds makes the hash of a miner's share anew at its check, whatever was made
// before (shear_boot.js poolShareHash, crypto/qr/node.js hashOnce: HASH_ANEW), so that its check
// costs its thread what a peer's share costs. A hash made ahead for it would be made twice.
test('K8-1: where the node\'s hash is made anew at every check, nothing is hashed ahead: no header is hashed twice', async () => {
  const { nodeAhead } = await import('../src/shear_login.js');
  const { poolShareHash } = await import('../src/shear_boot.js');
  const { HASH_AHEAD, HASH_ANEW } = await import('../../crypto/qr/ledger.js');
  const { devShareHash } = await import('../../crypto/qr/dev_kit.js');
  let ahead = 0;
  const hash = (header) => devShareHash(header);
  Object.defineProperty(hash, HASH_AHEAD, { value: () => { ahead += 1; } });
  Object.defineProperty(hash, HASH_ANEW, { value: (header) => devShareHash(header) });
  // (The node's own memo in front of the hash keeps the mark.)
  const { node } = devNode({ shareHash: hash });
  assert.equal(typeof node.dag.shareHash[HASH_ANEW], 'function');
  const share = (id) => ({ header: Buffer.alloc(128, id), coinbase: {}, template: {} });
  const all = { dag: { shareHash: node.dag.shareHash, shareBefore: () => ({ ok: true }) } };
  nodeAhead(all)([share(1), share(2), share(3)]);
  assert.equal(ahead, 0, 'hashed ahead where the check hashes anew');
  // The pool's own hash: made anew with seeds, and not without.
  assert.equal(typeof poolShareHash([{ host: '127.0.0.1', port: 1 }])[HASH_ANEW], 'function');
  assert.equal(poolShareHash([])[HASH_ANEW], undefined);
});

test('K8-1: the width is the cores less one, at most four, at least one', async () => {
  const { portAheadWidth, PORT_AHEAD_MAX } = await import('../src/shear_login.js');
  assert.equal(PORT_AHEAD_MAX, 4);
  assert.deepEqual([1, 2, 3, 4, 5, 8, 32].map(portAheadWidth), [1, 1, 2, 3, 4, 4, 4]);
});

test('K8-1: a pool that dials its Sentinel node alone hashes its own shares once; one that dials seeds too hashes their open copies anew', async () => {
  const { poolShareHash } = await import('../src/shear_boot.js');
  const { shearHashPow } = await import('../../crypto/qr/pow.js');
  const { HASH_ANEW, HASH_AHEAD, HASH_AHEAD_DROP, REAL_POW } = await import('../../crypto/qr/ledger.js');
  assert.equal(poolShareHash([{ host: '192.0.2.1', port: 30303 }]), shearHashPow);
  const alone = poolShareHash([]);
  assert.notEqual(alone, shearHashPow);
  assert.equal(alone[HASH_ANEW], undefined, 'no way past what is kept');
  assert.equal(alone[REAL_POW], true);
  assert.equal(alone[HASH_AHEAD], shearHashPow[HASH_AHEAD]);
  assert.equal(alone[HASH_AHEAD_DROP], shearHashPow[HASH_AHEAD_DROP]);
  const header = Buffer.alloc(128, 7);
  assert.deepEqual(alone(header), shearHashPow(header));
  // The mainnet node is opened with it.
  const { readFileSync } = await import('node:fs');
  const src = readFileSync(new URL('../src/shear_boot.js', import.meta.url), 'utf8');
  assert.match(src, /shareHash: poolShareHash\(/);
});

test('K8-2: on a full port a login takes the place of its own address\'s other logged-in connection first, before any other address\'s', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const stratum = await startStratum({ node, proxy: 'v2', maxSockets: 4, pendingRoom: 1 });
  const keep = [];
  try {
    const a1 = await conn(stratum.port, '192.0.2.200', 'a1');
    const b = [];
    for (let i = 0; i < 3; i++) b.push(await conn(stratum.port, '192.0.2.201', `b${i}`));
    keep.push(a1, ...b);
    // A's rig dials again for its next job, under its own name.
    const a2 = await conn(stratum.port, '192.0.2.200', 'a1');
    keep.push(a2);
    assert.equal(a2.lines[0]?.ok, true, JSON.stringify(a2.lines));
    await until(() => a1.closed || b.some((s) => s.closed), 'a seat given up');
    await pause(50);
    assert.deepEqual([a1.closed, ...b.map((s) => s.closed)], [true, false, false, false]);
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('K8-3: on a full port with none that may give way, a newcomer takes the place of the youngest waiting connection of the network block that holds more than an even share', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const stratum = await startStratum({ node, proxy: 'v2', maxSockets: 4, pendingRoom: 2, pendingKeepMs: 60_000 });
  const keep = [];
  try {
    const c1 = await conn(stratum.port, '192.0.2.210', 'c1');
    const c2 = await conn(stratum.port, '192.0.2.211', 'c2');
    const f1 = await conn(stratum.port, '198.51.100.1');
    await pause(20);
    const f2 = await conn(stratum.port, '198.51.100.2');
    keep.push(c1, c2, f1, f2);
    await pause(50);
    // A newcomer of the flood's block takes no place: it is refused.
    const same = await conn(stratum.port, '198.51.100.3');
    keep.push(same);
    await until(() => same.closed, 'one more of the flood\'s block refused');
    // One of another block takes the youngest of the flood's.
    const n = await conn(stratum.port, '203.0.113.5');
    keep.push(n);
    await until(() => n.closed || f2.closed, 'the newcomer let in or refused');
    await pause(50);
    assert.deepEqual({ newcomer: n.closed, older: f1.closed, younger: f2.closed }, { newcomer: false, older: false, younger: true });
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('K8-3: a proven address\'s first two waiting count among their block\'s: proven addresses that fill the waiting places do not keep out a newcomer of another block', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const admit = () => {
    return { ok: true };
  };
  const stratum = await startStratum({ node, proxy: 'v2', admit, maxSockets: 4, pendingRoom: 2, pendingKeepMs: 60_000 });
  const keep = [];
  try {
    const a = await conn(stratum.port, '192.0.2.250', 'pa');
    const b = await conn(stratum.port, '198.51.100.250', 'pb');
    keep.push(a, b);
    a.sock.write(frame(40));
    b.sock.write(frame(41));
    await until(() => a.lines.length >= 2 && b.lines.length >= 2, 'both proven');
    // Each proven address holds a waiting connection (one of its first two).
    const wa = await conn(stratum.port, '192.0.2.250');
    await pause(20);
    const wb = await conn(stratum.port, '198.51.100.250');
    keep.push(wa, wb);
    await pause(50);
    const n = await conn(stratum.port, '203.0.113.250', 'n');
    keep.push(n);
    await until(() => n.closed || wa.closed || wb.closed, 'the newcomer let in or refused');
    await pause(50);
    assert.deepEqual({ newcomer: n.closed, older: wa.closed, younger: wb.closed }, { newcomer: false, older: false, younger: true });
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('K8-4: in the turns, a group owing parts is passed over for them: a proven address sending junk takes a quarter of the turns', async () => {
  const { CheckTurns } = await import('../src/shear_fair.js');
  let now = 0;
  const turns = new CheckTurns({ now: () => now });
  const junk = turns.join('v4:192.0.2.220');
  const honest = turns.join('v4:192.0.2.221');
  const got = [];
  // A check every 100 ms: both stay under their attempt cap (SHARES_PER_SECOND), so both are
  // open at every turn (a turn left alone open takes the free time, owing or not).
  for (let i = 0; i < 400 && got.length < 80; i++) {
    turns.want(junk);
    turns.want(honest);
    const r = turns.next();
    if (!r.turn) {
      now += r.waitMs ?? 1;
      continue;
    }
    now += 100;
    turns.charge(r.turn, 10, true);
    got.push(r.turn === junk ? 'j' : 'h');
    if (r.turn === junk) turns.owe(junk, 3);
  }
  const j = got.filter((x) => x === 'j').length;
  const h = got.length - j;
  assert.ok(j * 3 <= h + 3 && j * 5 >= h - 5, `junk ${j}, honest ${h}`);
});

test('K8-4: the parts owed stay with the address when all its connections go and it comes again', async () => {
  const { CheckTurns } = await import('../src/shear_fair.js');
  let now = 0;
  const turns = new CheckTurns({ now: () => now });
  const first = turns.join('v4:192.0.2.230');
  turns.owe(first, 3);
  turns.leave(first);
  const again = turns.join('v4:192.0.2.230');
  const other = turns.join('v4:192.0.2.231');
  const got = [];
  for (let i = 0; i < 100 && got.length < 4; i++) {
    turns.want(again);
    turns.want(other);
    const r = turns.next();
    if (!r.turn) {
      now += r.waitMs ?? 1;
      continue;
    }
    now += 10;
    turns.charge(r.turn, 10, true);
    got.push(r.turn === again ? 'a' : 'o');
  }
  assert.deepEqual(got.slice(0, 3), ['o', 'o', 'o'], got.join());
});

test('K8-4: at the port a proven address\'s shares that fail their work cost it parts: an honest address\'s shares are checked about three times as often', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const order = [];
  const admit = ({ header }) => {
    busy(20);
    order.push(header[0]);
    if (header[0] === 40 || header[0] === 41) return { ok: true };
    return header[0] === 9 ? { ok: false, reason: 'share_work' } : { ok: false, reason: 'share_stale' };
  };
  // A proof is seen to begin only at a minute's start (shear_login.js provenAtMinute): an address
  // whose share was taken in this very minute is still refused at its third share that fails its
  // work, to the minute's end, and its shares then take the refused group's turns, where no part
  // is owed. This card is about an address that IS proven, so the test lets a minute's start
  // pass after the two shares are taken (the port's minute is set short for it), and says at its
  // end that the address was never refused. (Without that wait the test raced the refusal: on a
  // busy machine two junk shares are checked in one visit, the third strike comes sooner, and
  // the count below went over.)
  const minuteMs = 300;
  const stratum = await startStratum({ node, proxy: 'v2', admit, minuteMs });
  const keep = [];
  try {
    const p0 = await conn(stratum.port, '192.0.2.240', 'p0');
    const h0 = await conn(stratum.port, '192.0.2.241', 'h0');
    keep.push(p0, h0);
    p0.sock.write(frame(40));
    h0.sock.write(frame(41));
    await until(() => p0.lines.length >= 2 && h0.lines.length >= 2, 'both proven');
    const minute = Math.floor(Date.now() / minuteMs);
    await until(() => Math.floor(Date.now() / minuteMs) > minute, 'into the next minute');
    order.length = 0;
    const junk = [];
    const honest = [];
    for (let i = 0; i < 12; i++) junk.push(await conn(stratum.port, '192.0.2.240', `j${i}`));
    for (let i = 0; i < 3; i++) honest.push(await conn(stratum.port, '192.0.2.241', `h${i + 1}`));
    keep.push(...junk, ...honest);
    for (const s of junk) s.sock.write(frame(9));
    for (const s of honest) for (let k = 0; k < 4; k++) s.sock.write(frame(2));
    await until(() => order.filter((x) => x === 2).length >= 12, 'the honest shares checked', 20_000);
    const before = order.slice(0, order.lastIndexOf(2) + 1);
    const j = before.filter((x) => x === 9).length;
    assert.ok(j <= 6, `${j} junk checks among the first ${before.length}: ${before.join()}`);
    // Every junk share is checked in the end, and the address is let in still: it was not refused.
    await until(() => order.filter((x) => x === 9).length === 12, 'every junk share checked', 20_000);
    const later = await conn(stratum.port, '192.0.2.240', 'p1');
    keep.push(later);
    assert.equal(later.closed, false, 'a proven address is never refused for its junk');
    assert.ok(later.lines.length > 0, 'and its new connection is given a job');
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});
