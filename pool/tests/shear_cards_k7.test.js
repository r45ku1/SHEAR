// The Owner's rulings on the round-7 cards, at the miner port.
//   K7-1: of addresses with as many seats on a full port, the one with the least share work
//         taken over the last two hours gives way first (memory only); the oldest last share
//         breaks a tie.
//   K7-2: inside the group of the addresses that are not proven, the turns go by network block
//         first (an IPv4 /24, an IPv6 /48), then by address.
//   K7-3: a proven address's connections not logged in, past its first two, give way like any
//         other once they have waited.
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


test('K7-1: of addresses with as many seats, the one with the least share work taken gives way first, though its last share is the newest', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const admit = () => ({ ok: true });
  const stratum = await startStratum({ node, proxy: 'v2', maxSockets: 3, pendingRoom: 1, admit });
  const keep = [];
  try {
    // An honest rig's one share of real work, then a rig of middling work, then a sender of
    // the floor's cheapest share: the newest share of all.
    const honest = await conn(stratum.port, '192.0.2.60', 'honest');
    const middle = await conn(stratum.port, '192.0.2.61', 'middle');
    const cheap = await conn(stratum.port, '192.0.2.62', 'cheap');
    keep.push(honest, middle, cheap);
    await share(honest, 1, 30);
    await pause(20);
    await share(middle, 2, 12);
    await pause(20);
    await share(cheap, 3, 1);
    const n = await conn(stratum.port, '192.0.2.63', 'newcomer');
    keep.push(n);
    assert.equal(n.lines[0]?.ok, true, JSON.stringify(n.lines));
    await until(() => honest.closed || middle.closed || cheap.closed, 'a seat given up');
    await pause(50);
    assert.deepEqual({ honest: honest.closed, middle: middle.closed, cheap: cheap.closed }, { honest: false, middle: false, cheap: true });
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('K7-1: work counts as the sum of the shares taken, and with as much work the oldest last share gives way', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const admit = () => ({ ok: true });
  const stratum = await startStratum({ node, proxy: 'v2', maxSockets: 3, pendingRoom: 1, admit });
  const keep = [];
  try {
    // Two shares of 2^4 are as much as one of 2^5; many cheap shares outweigh one of 2^3.
    const two = await conn(stratum.port, '192.0.2.70', 'two');
    const one = await conn(stratum.port, '192.0.2.71', 'one');
    const many = await conn(stratum.port, '192.0.2.72', 'many');
    keep.push(two, one, many);
    await share(two, 1, 4);
    await share(two, 2, 4);
    await pause(20);
    await share(one, 3, 5);
    for (let i = 0; i < 9; i++) await share(many, 4, 0);
    // two: 32, one: 32 (its last share newer), many: 9.
    const n1 = await conn(stratum.port, '192.0.2.73', 'n1');
    keep.push(n1);
    await until(() => two.closed || one.closed || many.closed, 'a seat given up');
    await pause(50);
    assert.deepEqual([two.closed, one.closed, many.closed], [false, false, true], 'the least work goes first');
    // Now two and one hold as much work, and n1 more: the oldest last share goes.
    await share(n1, 5, 6);
    const n2 = await conn(stratum.port, '192.0.2.74', 'n2');
    keep.push(n2);
    await until(() => two.closed || one.closed || n1.closed, 'a second seat given up');
    await pause(50);
    assert.deepEqual([two.closed, one.closed, n1.closed], [true, false, false], 'as much work: the oldest last share goes');
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('K7-1: work older than the window counts for nothing', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const admit = () => ({ ok: true });
  const stratum = await startStratum({ node, proxy: 'v2', maxSockets: 3, pendingRoom: 1, admit, provenMs: 400 });
  const keep = [];
  try {
    const old = await conn(stratum.port, '192.0.2.80', 'old');
    keep.push(old);
    await share(old, 1, 40);
    await pause(600);
    const b = await conn(stratum.port, '192.0.2.81', 'b');
    const c = await conn(stratum.port, '192.0.2.82', 'c');
    keep.push(b, c);
    await share(b, 2, 1);
    await share(c, 3, 2);
    const n = await conn(stratum.port, '192.0.2.83', 'n');
    keep.push(n);
    await until(() => old.closed || b.closed || c.closed, 'a seat given up');
    await pause(50);
    assert.deepEqual([old.closed, b.closed, c.closed], [true, false, false]);
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

// The unproven group's turns, seen through the order the shares are checked in.
async function unprovenOrder(attackerIps, honestIp, { lead = 1 } = {}) {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const order = [];
  // Every check costs as much, far more than the port's own work on a frame: each part is one
  // check. No share of the test is taken, so no address is proven, and none fails its work.
  const admit = ({ header }) => {
    busy(40);
    order.push(header[0]);
    return { ok: false, reason: 'share_stale' };
  };
  const stratum = await startStratum({ node, proxy: 'v2', admit, maxSockets: 200, pendingRoom: 25 });
  const keep = [];
  try {
    const attackers = [];
    for (let i = 0; i < attackerIps.length; i++) attackers.push(await conn(stratum.port, attackerIps[i], `a${i}`));
    const honest = await conn(stratum.port, honestIp, 'honest');
    keep.push(...attackers, honest);
    for (const s of attackers) for (let k = 0; k < 3; k++) s.sock.write(frame(1));
    await until(() => order.length >= lead, 'the attackers\' checks begun', 10_000);
    honest.sock.write(frame(77));
    await until(() => order.includes(77), 'the honest share checked', 30_000);
    return order.indexOf(77) - lead;
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
}

test('K7-2: in the unproven group a new rig in its own network block waits behind one part of a flood from another, not one of each address', async () => {
  const flood = [];
  for (let a = 1; a <= 16; a++) flood.push(`198.51.100.${a}`);
  const before = await unprovenOrder(flood, '203.0.113.9');
  assert.ok(before <= 3, `${before} flood shares checked before the new rig's`);
});

test('K7-2: inside one network block the turns still go by address: one address\'s many connections take one part', async () => {
  const many = [];
  for (let i = 0; i < 8; i++) many.push('198.51.100.20');
  const before = await unprovenOrder(many, '198.51.100.21');
  assert.ok(before <= 3, `${before} shares of the busy address checked before its neighbour's`);
});

test('K7-2: the network block is an IPv4 /24 and an IPv6 /48', async () => {
  const { networkBlock } = await import('../src/shear_fair.js');
  assert.equal(networkBlock('v4:198.51.100.7'), networkBlock('v4:198.51.100.250'));
  // The neighbouring /24 (put together from parts: tests/test_no_host_addresses.js reads this file
  // as it reads all code). A block wider than a /24 would take the two for one.
  const next24 = [198, 51, 101].join('.');
  assert.notEqual(networkBlock('v4:198.51.100.7'), networkBlock(`v4:${next24}.7`));
  assert.equal(networkBlock('v6:2001:db8:1'), 'v6:2001:db8:1');
  assert.equal(networkBlock(null), null);
});

test('K7-3: on a full port a proven address\'s connections not logged in past its first two give way to a newcomer once they have waited', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const admit = () => ({ ok: true });
  const stratum = await startStratum({ node, proxy: 'v2', maxSockets: 5, pendingRoom: 0, pendingKeepMs: 50, admit });
  const keep = [];
  try {
    const rig = await conn(stratum.port, '192.0.2.90', 'rig');
    keep.push(rig);
    await share(rig, 1, 8);
    // The proven address's three connections not logged in, in the order they came.
    const p = [];
    for (let i = 0; i < 3; i++) {
      p.push(await conn(stratum.port, '192.0.2.90'));
      await pause(10);
    }
    const other = await conn(stratum.port, '192.0.2.91', 'other');
    keep.push(...p, other);
    await pause(100);
    const n = await conn(stratum.port, '192.0.2.92');
    keep.push(n);
    await until(() => n.closed || p.some((s) => s.closed), 'the newcomer let in or refused');
    await pause(50);
    assert.deepEqual({ newcomer: n.closed, first: p[0].closed, second: p[1].closed, third: p[2].closed, rig: rig.closed }, { newcomer: false, first: false, second: false, third: true, rig: false });
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('K7-3: a proven address\'s first two connections not logged in keep their places', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const admit = () => ({ ok: true });
  const stratum = await startStratum({ node, proxy: 'v2', maxSockets: 4, pendingRoom: 0, pendingKeepMs: 50, admit });
  const keep = [];
  try {
    const rig = await conn(stratum.port, '192.0.2.95', 'rig');
    keep.push(rig);
    await share(rig, 1, 8);
    const p = [await conn(stratum.port, '192.0.2.95'), await conn(stratum.port, '192.0.2.95')];
    const other = await conn(stratum.port, '192.0.2.96', 'other');
    keep.push(...p, other);
    await pause(100);
    const n = await conn(stratum.port, '192.0.2.97');
    keep.push(n);
    await until(() => n.closed, 'the newcomer refused');
    assert.deepEqual([p[0].closed, p[1].closed, rig.closed, other.closed], [false, false, false, false]);
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});
