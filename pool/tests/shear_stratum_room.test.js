// The miner port's room, by the round-5 lanes. A connection that gives its place to another
// keeps the shares it had read: they are checked and counted in its turns, even where its
// answers were not being read when it gave way (it is answered nothing more, so nothing holds
// it), and once it closes its seat and its fee are let go.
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
// A logged-in connection from `ip`; `lines` collects what it reads while it reads.
async function loggedIn(port, worker, ip) {
  const sock = net.connect({ host: '127.0.0.1', port });
  const s = { sock, lines: 0, closed: false, buf: '' };
  sock.on('data', (chunk) => {
    s.buf += chunk.toString('latin1');
    for (let nl = s.buf.indexOf('\n'); nl >= 0; nl = s.buf.indexOf('\n')) {
      s.lines += 1;
      s.buf = s.buf.slice(nl + 1);
    }
  });
  sock.on('close', () => { s.closed = true; });
  sock.on('error', () => {});
  await new Promise((r) => sock.once('connect', r));
  sock.write(v2(ip));
  sock.write(`${JSON.stringify({ worker })}\n`);
  await until(() => s.lines > 0, `${worker} logged in`);
  return s;
}

test('a connection held for its unread answers, made to give its place, has its shares checked and counted and its seat let go', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  // Each answer is long, so a miner that does not read soon fills its part of the serving
  // space and is held.
  const LONG = 'r'.repeat(512 * 1024);
  const counts = new Map();
  const closedSeats = [];
  const stats = {
    login(worker) {
      counts.set(worker, 0);
      return { share: () => counts.set(worker, counts.get(worker) + 1), close: () => closedSeats.push(worker) };
    },
  };
  const stratum = await startStratum({ node, proxy: 'v2', maxSockets: 3, stats, admit: () => ({ ok: false, reason: LONG }) });
  const keep = [];
  try {
    // Two seats of one address, both held with shares waiting; one seat of another.
    const a = await loggedIn(stratum.port, 'rig-a', '192.0.2.10');
    const a2 = await loggedIn(stratum.port, 'rig-a2', '192.0.2.10');
    const b = await loggedIn(stratum.port, 'rig-b', '192.0.2.20');
    keep.push(a, a2, b);
    for (const s of [a, a2]) {
      s.sock.pause();
      s.sock.write(Buffer.alloc(SHARE_WIRE * 16, 0x01));
    }
    await pause(1_500);
    assert.ok(counts.get('rig-a') < 16, `rig-a is held with shares waiting (${counts.get('rig-a')} checked)`);
    // A login on the full port: the oldest seat of the address with the most gives way.
    keep.push(await loggedIn(stratum.port, 'rig-c', '192.0.2.30'));
    // Its shares are checked all the same, and counted under its name.
    await until(() => counts.get('rig-a') === 16, `rig-a's 16 shares counted (${counts.get('rig-a')})`);
    // Once it is gone, its seat is let go.
    a.sock.destroy();
    await until(() => closedSeats.includes('rig-a'), "rig-a's seat let go");
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('a share the pool takes after its connection has gone counts as the address\'s last share all the same', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  // Who is checked, in order: y's share, then x's three.
  const plan = [];
  const admit = () => {
    const next = plan.shift() ?? { ok: false, reason: 'stale' };
    if (next.slowMs) {
      const end = performance.now() + next.slowMs;
      while (performance.now() < end);
    }
    return next.result;
  };
  const stratum = await startStratum({ node, proxy: 'v2', maxSockets: 2, admit });
  const keep = [];
  try {
    plan.push({ result: { ok: true } });
    const y = await loggedIn(stratum.port, 'rig-y', '192.0.2.40');
    keep.push(y);
    y.sock.write(Buffer.alloc(SHARE_WIRE, 0x01));
    await until(() => y.lines > 1, "y's share answered");
    await pause(20);
    for (let i = 0; i < 10; i++) plan.push({ slowMs: 60, result: { ok: false, reason: 'stale' } });
    plan.push({ result: { ok: true } });
    const x = await loggedIn(stratum.port, 'rig-x', '192.0.2.50');
    // Ten shares checked slowly, then a good one: x goes while the slow ones are checked, so
    // the good one is checked once x has gone.
    x.sock.end(Buffer.alloc(SHARE_WIRE * 11, 0x01));
    await until(() => x.closed && plan.length === 0, "x's shares checked after it went");
    // x again, and a login on the full port: of two addresses of one seat each, the one whose
    // last share is older (y's) gives way.
    const x2 = await loggedIn(stratum.port, 'rig-x2', '192.0.2.50');
    keep.push(x2);
    const z = await loggedIn(stratum.port, 'rig-z', '192.0.2.60');
    keep.push(z);
    await until(() => y.closed || x2.closed, 'one gave way');
    assert.equal(y.closed, true, 'y, whose last share is older, gives way');
    assert.equal(x2.closed, false);
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});
