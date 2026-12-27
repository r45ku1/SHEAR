// The Owner's rulings on the round-5 cards, at the miner port (the refusal of K5-3 is K6-3's
// now: shear_cards_k6.test.js).
//   K5-2: on a full port a new connection replaces only a connection that has waited at least
//         two seconds without logging in, and never one whose address had a share accepted in
//         the last minute's record; with none such the newcomer is refused. Counts are of the
//         connections not logged in only.
//   K5-3: an address whose share fails its work check is refused new connections for ten
//         minutes (memory only); the addresses with no share accepted in the last minute share
//         one turn group, and one with a share accepted keeps its own.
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
// A share frame whose header's first byte names who sent it.
const frame = (id) => {
  const f = Buffer.alloc(SHARE_WIRE, 0x01);
  f[0] = id;
  return f;
};

test('the waits of the cards are the Owner\'s: two seconds, the last minute, ten minutes', async () => {
  const mod = await import('../src/shear_login.js');
  assert.equal(mod.PENDING_KEEP_MS, 2_000);
  assert.equal(mod.ADDRESS_KEEP_MS, 60_000);
  assert.equal(mod.WORK_REFUSE_MS, 600_000);
});

test('on a full port a newcomer is refused while every connection not logged in has waited less than its time, and the waiting ones are kept', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const stratum = await startStratum({ node, proxy: 'v2', maxSockets: 3, pendingKeepMs: 400 });
  const keep = [];
  try {
    for (const ip of ['192.0.2.2', '192.0.2.3', '192.0.2.4']) keep.push(await conn(stratum.port, ip));
    await pause(50);
    const late = await conn(stratum.port, '192.0.2.9');
    keep.push(late);
    await until(() => late.closed, 'the newcomer refused');
    assert.deepEqual(late.lines, []);
    await pause(50);
    assert.deepEqual(keep.slice(0, 3).map((s) => s.closed), [false, false, false]);
    // Once they have waited their time, a newcomer takes the place of the oldest of them.
    await pause(450);
    const next = await conn(stratum.port, '192.0.2.10', 'rig-next');
    keep.push(next);
    assert.equal(next.lines[0].ok, true, JSON.stringify(next.lines));
    await until(() => keep[0].closed, 'the oldest waiting one gave its place');
    assert.deepEqual([keep[1].closed, keep[2].closed], [false, false]);
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('a connection not logged in whose address had a share accepted in the last minute is never made to give its place; counts are of those not logged in', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const stratum = await startStratum({ node, proxy: 'v2', maxSockets: 3, pendingKeepMs: 300, admit: () => ({ ok: true }) });
  const keep = [];
  try {
    // A miner with a share taken, and its next connection not logged in yet (ShearK-Miner dials
    // its next job's while its seat is up); and another address's connection not logged in.
    const a = await conn(stratum.port, '192.0.2.20', 'rig-a');
    keep.push(a);
    a.sock.write(frame(1));
    await until(() => a.lines.length === 2, 'rig-a\'s share answered');
    assert.equal(a.lines[1].ok, true);
    const a2 = await conn(stratum.port, '192.0.2.20');
    const b = await conn(stratum.port, '192.0.2.21');
    keep.push(a2, b);
    await pause(400);
    // The newcomer takes b's place, not a2's, though a2's address holds two connections.
    const c = await conn(stratum.port, '192.0.2.22');
    keep.push(c);
    await until(() => b.closed, 'b gave its place');
    await pause(50);
    assert.equal(a2.closed, false, 'the proven address\'s waiting connection is kept');
    // With none that may give its place (c waited too little, a2 is kept), the next is refused.
    const d = await conn(stratum.port, '192.0.2.23');
    keep.push(d);
    await until(() => d.closed, 'the newcomer refused');
    assert.deepEqual([a.closed, a2.closed, c.closed], [false, false, false]);
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('addresses with no share accepted share one turn: a proven miner\'s share waits behind no queue of fresh addresses', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const PROVEN = 99;
  const order = [];
  const admit = ({ header }) => {
    const until = performance.now() + 12;
    while (performance.now() < until) { /* a check's cost */ }
    order.push(header[0]);
    return header[0] === PROVEN ? { ok: true } : { ok: false, reason: 'share_stale' };
  };
  const stratum = await startStratum({ node, proxy: 'v2', admit });
  const keep = [];
  try {
    const p = await conn(stratum.port, '192.0.2.99', 'rig-p');
    keep.push(p);
    p.sock.write(frame(PROVEN));
    await until(() => p.lines.length === 2, 'the proven share answered');
    const fresh = [];
    for (let i = 1; i <= 20; i++) fresh.push(await conn(stratum.port, `198.51.100.${i}`, `rig-${i}`));
    keep.push(...fresh);
    for (let i = 0; i < 20; i++) fresh[i].sock.write(Buffer.concat([frame(i + 1), frame(i + 1), frame(i + 1), frame(i + 1)]));
    await until(() => order.length >= 6, 'the fresh shares being checked');
    const from = order.length;
    p.sock.write(frame(PROVEN));
    await until(() => order.lastIndexOf(PROVEN) >= from, 'the proven share checked again', 10_000);
    const before = order.lastIndexOf(PROVEN) - from;
    assert.ok(before <= 3, `${before} fresh shares checked first`);
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});
