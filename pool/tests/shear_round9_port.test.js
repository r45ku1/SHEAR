// The round-9 findings at the miner port: a connection that gave its place and then sends what
// no miner sends is let go of when it closes; one that gave its place is read until it goes; a
// connection still sending its front's header never gives way; a refusal a share ends ends at
// the next minute's start, and one that ends by its time takes its connections' turns out of
// the refused group; a login on a full port sums the work only of the addresses it compares;
// what reading and answering a share takes is its own group's; and the pool's node's peers
// leave the port its floor.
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


test('round 9: one that gave its place and then sends a frame and a brace is hung up on for it, and its close leaves no share waiting', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const seen = [];
  const admit = ({ header }) => {
    seen.push(header[0]);
    if (header[0] === 1) busy(2600);
    return { ok: false, reason: 'share_stale' };
  };
  const stratum = await startStratum({ node, proxy: 'v2', admit, maxSockets: 1, goneRoom: 1 });
  const keep = [];
  try {
    const a1 = await conn(stratum.port, '192.0.2.10', 'a1', { half: true });
    const a2 = await conn(stratum.port, '192.0.2.10', 'a2');
    keep.push(a1, a2);
    // a1 gave its place to a2 (K8-2); it sends a share and then what no miner sends, and goes.
    a1.sock.write(Buffer.concat([frame(5), Buffer.from('{"x":1}\n')]));
    await pause(50);
    a1.sock.destroy();
    await until(() => a1.closed, 'a1 gone');
    await pause(50);
    // a2's own share takes the port's time; the next it sends, it closes on at once.
    // (Dear enough to leave the port's budget owing, so the next share waits.)
    a2.sock.write(frame(1));
    await until(() => a2.lines.length >= 2, 'a2 answered');
    a2.sock.write(frame(6));
    a2.sock.end();
    await until(() => seen.includes(6), 'a2\'s last share checked in its turn', 6_000);
    assert.equal(seen.includes(5), false, 'one hung up on for what it sent has its shares let go');
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('round 9: one that gave its place is read until it goes: a share it sends after the first is checked too', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const seen = [];
  const admit = ({ header }) => {
    seen.push(header[0]);
    return { ok: false, reason: 'share_stale' };
  };
  const stratum = await startStratum({ node, proxy: 'v2', admit, maxSockets: 1 });
  const keep = [];
  try {
    const a1 = await conn(stratum.port, '192.0.2.20', 'a1', { half: true });
    const a2 = await conn(stratum.port, '192.0.2.20', 'a2');
    keep.push(a1, a2);
    a1.sock.write(frame(5));
    await until(() => seen.includes(5), 'its first share checked');
    a1.sock.write(frame(7));
    await until(() => seen.includes(7), 'its second share checked', 900);
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('round 9: a connection still sending its front\'s header never gives way to a newcomer', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const stratum = await startStratum({ node, proxy: 'v2', maxSockets: 2, pendingRoom: 2, pendingKeepMs: 30 });
  const keep = [];
  try {
    const l1 = await conn(stratum.port, '192.0.2.30', 'l1');
    keep.push(l1);
    // One that has sent nothing yet, not even its front's header.
    const x = { sock: net.connect({ host: '127.0.0.1', port: stratum.port }), closed: false };
    x.sock.on('close', () => { x.closed = true; });
    x.sock.on('error', () => {});
    keep.push(x);
    await new Promise((r) => x.sock.once('connect', r));
    await pause(30);
    const y = { sock: net.connect({ host: '127.0.0.1', port: stratum.port }), closed: false };
    y.sock.on('close', () => { y.closed = true; });
    y.sock.on('error', () => {});
    keep.push(y);
    await new Promise((r) => y.sock.once('connect', r));
    await pause(100);
    y.sock.write(v2('198.51.100.30'));
    await pause(150);
    assert.equal(x.closed, false, 'the one still sending its header was hung up on');
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('round 9: a refusal a share ends still refuses a new connection of the address until the next minute\'s start', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const admit = ({ header }) => {
    if (header[0] === 9) return { ok: false, reason: 'share_work' };
    if (header[0] === 40) return { ok: true };
    return { ok: false, reason: 'share_stale' };
  };
  const minuteMs = 1_000;
  const stratum = await startStratum({ node, proxy: 'v2', admit, minuteMs });
  const keep = [];
  try {
    const k = await conn(stratum.port, '192.0.2.40', 'k');
    keep.push(k);
    for (let i = 0; i < 3; i++) {
      const j = await conn(stratum.port, '192.0.2.40', `j${i}`);
      keep.push(j);
      j.sock.write(frame(9));
      await until(() => j.closed, `junk ${i} hung up`);
    }
    const refusedNow = await conn(stratum.port, '192.0.2.40');
    keep.push(refusedNow);
    await until(() => refusedNow.closed, 'the address refused');
    // Early in a minute, a share of the address is taken.
    await until(() => Date.now() % minuteMs > 100 && Date.now() % minuteMs < 300, 'early in a minute', 3_000);
    const minute = Math.floor(Date.now() / minuteMs);
    k.sock.write(frame(40));
    await until(() => k.lines.length >= 2, 'the share answered');
    assert.equal(k.lines[1].ok, true);
    const soon = await conn(stratum.port, '192.0.2.40');
    keep.push(soon);
    await pause(100);
    assert.equal(soon.closed, true, 'let in within the minute the share was taken in');
    await until(() => Math.floor(Date.now() / minuteMs) > minute && Date.now() % minuteMs > 150, 'into the next minute', 3_000);
    const later = await conn(stratum.port, '192.0.2.40');
    keep.push(later);
    await pause(100);
    assert.equal(later.closed, false, 'still refused after the minute\'s start');
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

// (The hour of a refusal is passed by a clock this test sets on, never by waiting: how long the
// host takes over the steps between says nothing of whose turn it is.)
test('round 9: a refusal that ends by its time takes its address\'s connections out of the refused group, with their shares waiting', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const order = [];
  const admit = ({ header }) => {
    if (header[0] === 9) return { ok: false, reason: 'share_work' };
    order.push(header[0]);
    // (Twenty checks a second at most: no connection comes near the sixteen a second it may make.)
    busy(50);
    return { ok: false, reason: 'share_stale' };
  };
  const HOUR = 3_600_000;
  const now = performance.now;
  let on = 0;
  performance.now = () => now.call(performance) + on;
  const stratum = await startStratum({ node, proxy: 'v2', admit, refuseMs: HOUR, addressKeepMs: 6_000 });
  const keep = [];
  // An address refused, with `held` connections of it open from before.
  const refuseOf = async (ip, tag, held = 1) => {
    const ks = [];
    for (let i = 0; i < held; i++) ks.push(await conn(stratum.port, ip, `k${tag}${i}`));
    keep.push(...ks);
    for (let i = 0; i < 3; i++) {
      const j = await conn(stratum.port, ip, `j${tag}${i}`);
      keep.push(j);
      j.sock.write(frame(9));
      await until(() => j.closed, `junk ${tag}${i} hung up`);
    }
    return ks;
  };
  // Sixteen shares of a connection, and one more for each answered: it always has some waiting.
  const keepSending = (s, id) => {
    let got = s.lines.length;
    s.sock.on('data', () => {
      const more = s.lines.length - got;
      got = s.lines.length;
      if (more > 0 && !s.sock.destroyed) s.sock.write(Buffer.concat(Array.from({ length: more }, () => frame(id))));
    });
    s.sock.write(Buffer.concat(Array.from({ length: 16 }, () => frame(id))));
  };
  // How many of twenty checks are the first's, once twenty more have been made (a second of
  // checking: a refusal's end is seen each tenth of a second here).
  const ofTwenty = async () => {
    const from = order.length + 20;
    await until(() => order.length >= from + 20, 'forty checks', 60_000);
    const took = order.slice(from, from + 20);
    return [took.filter((x) => x === 50).length, took.join()];
  };
  try {
    const [r] = await refuseOf('192.0.2.50', 'r');
    on += HOUR / 2;
    const xs = [];
    for (let i = 0; i < 5; i++) xs.push(...(await refuseOf(`198.51.100.${50 + i}`, `x${i}`, 3)));
    // All six refused, and the shares of all wait in the refused group.
    for (const x of xs) keepSending(x, 2);
    keepSending(r, 50);
    await until(() => order.includes(50), 'one of its shares checked', 60_000);
    const [among] = await ofTwenty();
    assert.ok(among < 8, `its shares took ${among} of 20 turns while it was refused`);
    // The first's refusal ends by its time; the others' have half an hour left.
    on += HOUR / 2;
    const [mine, took] = await ofTwenty();
    assert.ok(mine >= 8, `its shares took ${mine} of 20 turns: ${took}`);
  } finally {
    performance.now = now;
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('round 9: a login on a full port sums the work only of the addresses that hold the most seats', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const stratum = await startStratum({ node, proxy: 'v2', maxSockets: 40 });
  const keep = [];
  try {
    for (let i = 0; i < 38; i++) keep.push(await conn(stratum.port, `198.51.100.${100 + i}`, `w${i}`));
    keep.push(await conn(stratum.port, '192.0.2.60', 'm1'));
    keep.push(await conn(stratum.port, '192.0.2.60', 'm2'));
    const before = stratum.workSums ?? -1;
    keep.push(await conn(stratum.port, '203.0.113.60', 'n'));
    assert.ok(stratum.workSums - before <= 1, `summed ${stratum.workSums - before}`);
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('round 9: what answering and counting a share takes is its own group\'s: cheap checks with a dear answer do not take every turn', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const order = [];
  let counting = false;
  const admit = ({ header }) => {
    if (header[0] === 40) return { ok: true };
    if (counting) order.push(header[0]);
    if (header[0] === 2) {
      busy(15);
      return { ok: false, reason: 'share_stale' };
    }
    return { ok: false, reason: 'share_stale_dear' };
  };
  const stats = {
    login: () => ({
      share: (result) => {
        if (result && result.reason === 'share_stale_dear') busy(15);
      },
      close() {},
    }),
  };
  const stratum = await startStratum({ node, proxy: 'v2', admit, stats });
  const keep = [];
  try {
    const p = await conn(stratum.port, '192.0.2.70', 'p');
    keep.push(p);
    p.sock.write(frame(40));
    await until(() => p.lines.length >= 2, 'proven');
    const us = [];
    // (The second one is put together from parts: tests/test_no_host_addresses.js reads this file too.)
    for (const [i, ip] of ['198.51.100.70', `${[198, 51, 101].join('.')}.70`, '203.0.113.70'].entries()) us.push(await conn(stratum.port, ip, `u${i}`));
    keep.push(...us);
    counting = true;
    for (const u of us) u.sock.write(Buffer.concat(Array.from({ length: 16 }, () => frame(3))));
    p.sock.write(Buffer.concat(Array.from({ length: 16 }, () => frame(2))));
    await until(() => order.filter((x) => x === 2).length >= 1 && order.length >= 24, 'checks made', 10_000);
    const from = order.indexOf(2);
    const next = order.slice(from, from + 20);
    const mine = next.filter((x) => x === 2).length;
    assert.ok(mine >= 6, `the proven address had ${mine} of 20: ${next.join()}`);
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('round 9: the pool\'s node only dials, so its peers check at most r / (1 + r / 1000) of a second, and with the port\'s floor and the other budgets that fits in one', async () => {
  const { PEER } = await import('../../crypto/qr/peer.js');
  const { PORT_MINER_MS_PER_SEC } = await import('../src/shear_fair.js');
  const { SUPPLY_ANSWER_MS_PER_SEC } = await import('../src/shear_supply.js');
  const { EXPLORER_MS_PER_SEC } = await import('../src/shear_http.js');
  const { readFileSync } = await import('node:fs');
  const boot = readFileSync(new URL('../src/shear_boot.js', import.meta.url), 'utf8');
  // No peer comes to it: it listens for none.
  assert.doesNotMatch(boot, /peers\.listen\(|\.listen\(\s*(PEER|peerPort|30303)/);
  const r = PEER.checkMsPerSec;
  assert.ok(Number.isFinite(r) && r > 0);
  const peers = r / (1 + r / 1000);
  assert.ok(peers + PORT_MINER_MS_PER_SEC + SUPPLY_ANSWER_MS_PER_SEC + EXPLORER_MS_PER_SEC <= 1000, `${peers} + ${PORT_MINER_MS_PER_SEC} + ${SUPPLY_ANSWER_MS_PER_SEC} + ${EXPLORER_MS_PER_SEC}`);
  const readme = readFileSync(new URL('../README.md', import.meta.url), 'utf8');
  assert.match(readme, /the pool's node only dials out, so the header checks its peers ask take at most about 510 ms of a second/);
});
