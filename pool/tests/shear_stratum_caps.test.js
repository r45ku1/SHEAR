// The miner port's room: how many connections it holds, and how long a connection may take to
// log in. Its serving space is shared out over the live connections (shear_fair.js), and no
// connection's share is ever less than one share's bytes, so the port holds at most as many
// connections as the space has shares. With the port full (Owner ruling C-1244 card P2), a
// new login takes the place of the logged-in connection that has been quiet longest, with no
// timer: a quiet miner is never hung up while there is room. A connection that has not
// logged in within the login time is hung up; one that has is never hung up for being quiet
// or slow to read (C-873). Each may connect again at once: nothing of it is kept.
import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import { QHEADER_LEN } from '../../crypto/qr/block.js';
import { COINBASE_LEN } from '../../crypto/qr/share_dag.js';
import { devNode } from '../../crypto/qr/dev_kit.js';

const SHARE_WIRE = QHEADER_LEN + COINBASE_LEN;

// A socket on the port, with the lines it is sent and whether it was closed.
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
async function loggedIn(port, worker) {
  const s = await open(port);
  s.sock.write(`${JSON.stringify({ worker })}\n`);
  await until(() => s.lines.length > 0 || s.closed, `${worker} answered`);
  assert.equal(s.lines[0] && s.lines[0].ok, true, worker);
  return s;
}

test('no connection\'s serving share is less than one share, and the port holds no more connections than that allows', async () => {
  const { fairServeBytes, MAX_SOCKETS, SERVE_BUDGET } = await import('../src/shear_fair.js');
  assert.equal(MAX_SOCKETS, Math.floor(SERVE_BUDGET / SHARE_WIRE));
  assert.ok(fairServeBytes(MAX_SOCKETS) >= SHARE_WIRE);
  // Past that count (an operator who set the cap higher) the share is still one share.
  for (const live of [MAX_SOCKETS + 1, 10_000, 1_000_000]) assert.equal(fairServeBytes(live), SHARE_WIRE, String(live));
  assert.equal(fairServeBytes(1), SERVE_BUDGET);
});

test('with the port full, a new login takes the place of the connection quiet longest', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { MAX_SOCKETS } = await import('../src/shear_fair.js');
  const { node } = devNode();
  const keep = [];
  const stratum = await startStratum({ node, maxSockets: 2 });
  try {
    const a = await loggedIn(stratum.port, 'rig-a');
    await pause(30);
    const b = await loggedIn(stratum.port, 'rig-b');
    keep.push(a, b);
    // a has been quiet since its login, longer than b.
    await pause(30);
    const c = await loggedIn(stratum.port, 'rig-c');
    keep.push(c);
    await until(() => a.closed, 'the connection quiet longest gave way');
    await pause(50);
    assert.equal(b.closed, false);
    assert.equal(c.closed, false);
    // b is now quiet longest: the next login takes its place.
    const d = await loggedIn(stratum.port, 'rig-d');
    keep.push(d);
    await until(() => b.closed, 'the next quiet one gave way');
    assert.equal(c.closed, false);
    assert.equal(d.closed, false);
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
  // By default the cap is the one the serving space gives.
  const plain = await startStratum({ node });
  try {
    assert.equal(plain.maxSockets, MAX_SOCKETS);
  } finally {
    await plain.close();
  }
});

test('with the port full, one that does not log in takes no one\'s place, and the next to come takes its', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const keep = [];
  // (One not logged in gives way only once it has waited its time: 40 ms here.)
  const stratum = await startStratum({ node, maxSockets: 2, pendingKeepMs: 40 });
  try {
    const a = await loggedIn(stratum.port, 'rig-a');
    const b = await loggedIn(stratum.port, 'rig-b');
    keep.push(a, b);
    const idle = await open(stratum.port);
    keep.push(idle);
    await pause(50);
    // A newer one that has not logged in either: the older of the two gives way.
    const next = await open(stratum.port);
    keep.push(next);
    await until(() => idle.closed, 'the older one not logged in gave way');
    assert.deepEqual(idle.lines, []);
    assert.equal(next.closed, false);
    assert.equal(a.closed, false);
    assert.equal(b.closed, false);
    next.sock.write('{"worker":"rig-next"}\n');
    await until(() => next.lines.length > 0, 'the newer one logged in');
    assert.equal(next.lines[0].ok, true);
    await until(() => a.closed, 'its login took the place of the one quiet longest');
    assert.equal(b.closed, false);
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('a connection that does not log in within the login time is hung up, and a quiet one that did is kept', async () => {
  const { startStratum, LOGIN_MS } = await import('../src/shear_login.js');
  assert.ok(Number.isInteger(LOGIN_MS) && LOGIN_MS > 0 && LOGIN_MS <= 30_000);
  const { node } = devNode();
  const keep = [];
  const stratum = await startStratum({ node, loginMs: 200 });
  try {
    const silent = await open(stratum.port);
    const half = await open(stratum.port);
    keep.push(silent, half);
    half.sock.write('{"worker":"ri');
    const quiet = await loggedIn(stratum.port, 'rig-quiet');
    keep.push(quiet);
    await until(() => silent.closed && half.closed, 'both hung up', 3_000);
    assert.deepEqual(silent.lines, []);
    assert.deepEqual(half.lines, []);
    // Logged in and saying nothing, for longer than the login time: still connected.
    await pause(600);
    assert.equal(quiet.closed, false);
    // Each may come again at once.
    keep.push(await loggedIn(stratum.port, 'rig-again'));
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});
