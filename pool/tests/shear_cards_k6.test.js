// The Owner's rulings on the round-6 cards, at the miner port.
//   K6-1: on a full port where none may give way, a newcomer is still let in while fewer than one
//         in eight of the port's places are held by connections not logged in; at its login the
//         address with the most seats gives one up; past that bound newcomers are refused. With
//         PROXY, an address that is refused takes no one's place before its header is read.
//   K6-2: an address is proven for two hours after a share taken (memory only); its record is
//         kept two hours after its last connection, an unproven one's a minute; the records are
//         bounded by the port's room, the oldest unproven going first.
//   K6-3: an address is refused only after three shares fail their work within ten minutes, and
//         then for ten minutes; a proven address is never refused (its failing connection is
//         hung up as before).
//   K6-4: a found block is sent at once; the README says the network path can see the timing.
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

const BAD = 9;
const busy = (ms) => {
  const end = performance.now() + ms;
  while (performance.now() < end) { /* a check's cost */ }
};
// One connection of `ip` that logs in, sends one share and waits till it is hung up or answered.
async function fails(port, ip, worker) {
  const s = await conn(port, ip, worker);
  if (s.closed) return s;
  s.sock.write(frame(BAD));
  await until(() => s.closed || s.lines.length >= 2, `${worker} answered`);
  return s;
}

test('the cards\' figures are the Owner\'s: two hours proven, three failures in ten minutes, one in eight of the port for newcomers', async () => {
  const mod = await import('../src/shear_login.js');
  assert.equal(mod.PROVEN_MS, 2 * 60 * 60 * 1000);
  assert.equal(mod.ADDRESS_KEEP_MS, 60_000);
  assert.equal(mod.WORK_STRIKES, 3);
  assert.equal(mod.WORK_STRIKE_MS, 600_000);
  assert.equal(mod.WORK_REFUSE_MS, 600_000);
  const { node } = devNode();
  const stratum = await mod.startStratum({ node });
  try {
    assert.equal(stratum.maxSockets, 4619);
    assert.equal(stratum.pendingRoom, 577);
  } finally {
    await stratum.close();
  }
});

test('on a full port where none may give way a newcomer is let in under the bound, its login makes room from the address with the most seats, and past the bound one is refused', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const stratum = await startStratum({ node, proxy: 'v2', maxSockets: 4, pendingRoom: 2, pendingKeepMs: 60_000 });
  const keep = [];
  try {
    const a1 = await conn(stratum.port, '192.0.2.40', 'a1');
    const a2 = await conn(stratum.port, '192.0.2.40', 'a2');
    const b1 = await conn(stratum.port, '192.0.2.41', 'b1');
    const young = await conn(stratum.port, '192.0.2.42');
    keep.push(a1, a2, b1, young);
    await pause(30);
    // Full, and the one not logged in is too young to give way: under the bound, let in.
    const n1 = await conn(stratum.port, '192.0.2.43');
    keep.push(n1);
    await pause(60);
    assert.equal(n1.closed, false, 'let in under the bound');
    // Two not logged in now: the bound is met, the next is refused.
    const n2 = await conn(stratum.port, '192.0.2.44');
    keep.push(n2);
    await until(() => n2.closed, 'refused past the bound');
    // n1 logs in: the address with the most seats gives one up (its oldest).
    n1.sock.write(`${JSON.stringify({ worker: 'n1' })}\n`);
    await until(() => n1.lines.length > 0, 'n1 answered');
    assert.equal(n1.lines[0].ok, true, JSON.stringify(n1.lines));
    await until(() => a1.closed, 'a1 gave its seat');
    assert.deepEqual([a2.closed, b1.closed, young.closed], [false, false, false]);
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('with PROXY, a refused address takes no one\'s place: a waiting connection gives way only to a newcomer whose header shows it may come', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const admit = ({ header }) => (header[0] === BAD ? { ok: false, reason: 'share_work' } : { ok: true });
  const stratum = await startStratum({ node, proxy: 'v2', maxSockets: 3, pendingRoom: 0, pendingKeepMs: 50, admit });
  const keep = [];
  try {
    // An address refused for three shares that failed their work.
    for (let i = 0; i < 3; i++) keep.push(await fails(stratum.port, '192.0.2.50', `x${i}`));
    const refusedNow = await conn(stratum.port, '192.0.2.50', 'x-again');
    keep.push(refusedNow);
    await until(() => refusedNow.closed, 'the address refused');
    // A full port of connections not logged in, all old enough to give way.
    const waiting = [];
    for (const ip of ['192.0.2.51', '192.0.2.52', '192.0.2.53']) waiting.push(await conn(stratum.port, ip));
    keep.push(...waiting);
    await pause(100);
    const x = await conn(stratum.port, '192.0.2.50');
    keep.push(x);
    await until(() => x.closed, 'the refused newcomer hung up');
    await pause(50);
    assert.deepEqual(waiting.map((s) => s.closed), [false, false, false], 'no one gave way to it');
    // One that may come takes the oldest's place.
    const y = await conn(stratum.port, '192.0.2.54', 'y');
    keep.push(y);
    assert.equal(y.lines[0]?.ok, true, JSON.stringify(y.lines));
    await until(() => waiting[0].closed, 'the oldest gave way');
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('an address is refused only at its third share that fails its work within the window, and then for its time', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const admit = () => ({ ok: false, reason: 'share_work' });
  const stratum = await startStratum({ node, proxy: 'v2', admit, strikeMs: 400, refuseMs: 400 });
  const keep = [];
  try {
    // Two failures, then the window passes: no refusal, and the count begins again.
    keep.push(await fails(stratum.port, '192.0.2.60', 'r1'), await fails(stratum.port, '192.0.2.60', 'r2'));
    await pause(450);
    keep.push(await fails(stratum.port, '192.0.2.60', 'r3'), await fails(stratum.port, '192.0.2.60', 'r4'));
    const third = await conn(stratum.port, '192.0.2.60', 'r5');
    keep.push(third);
    assert.equal(third.lines[0]?.ok, true, 'two failures in the window refuse nothing');
    third.sock.write(frame(BAD));
    await until(() => third.closed, 'r5 hung up');
    const after = await conn(stratum.port, '192.0.2.60', 'r6');
    keep.push(after);
    await until(() => after.closed, 'refused at the third');
    assert.deepEqual(after.lines, []);
    // Another address is let in; this one again once its time is out.
    const other = await conn(stratum.port, '192.0.2.61', 'o');
    keep.push(other);
    assert.equal(other.lines[0]?.ok, true);
    await pause(450);
    const later = await conn(stratum.port, '192.0.2.60', 'r7');
    keep.push(later);
    assert.equal(later.lines[0]?.ok, true, 'let in once its time is out');
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('a proven address is never refused: its failing connections are hung up, and it is let in again', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const admit = ({ header }) => (header[0] === BAD ? { ok: false, reason: 'share_work' } : { ok: true });
  // (A proof is judged as it stood at a minute's start: a short minute, so one passes.)
  const stratum = await startStratum({ node, proxy: 'v2', admit, addressKeepMs: 50, minuteMs: 50 });
  const keep = [];
  try {
    const p = await conn(stratum.port, '192.0.2.70', 'p');
    keep.push(p);
    p.sock.write(frame(1));
    await until(() => p.lines.length === 2, 'its share taken');
    assert.equal(p.lines[1].ok, true);
    // Proven past the unproven record's time (two hours by default).
    await pause(120);
    for (let i = 0; i < 4; i++) {
      const s = await fails(stratum.port, '192.0.2.70', `p${i}`);
      keep.push(s);
      assert.equal(s.lines[1]?.reason, 'share_work', JSON.stringify(s.lines));
      await until(() => s.closed, 'hung up');
    }
    const again = await conn(stratum.port, '192.0.2.70', 'p-again');
    keep.push(again);
    assert.equal(again.lines[0]?.ok, true, 'a proven address is let in');
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('a proven address\'s record is kept its time after its last connection, an unproven one\'s a minute; past the room the oldest unproven go first', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const admit = ({ header }) => (header[0] === BAD ? { ok: false, reason: 'share_work' } : { ok: true });
  const stratum = await startStratum({ node, proxy: 'v2', admit, maxSockets: 2, addressKeepMs: 100, provenMs: 600, minuteMs: 50 });
  const keep = [];
  try {
    const p = await conn(stratum.port, '192.0.2.80', 'p');
    keep.push(p);
    p.sock.write(frame(1));
    await until(() => p.lines.length === 2, 'its share taken');
    p.sock.destroy();
    const u = await conn(stratum.port, '192.0.2.81', 'u');
    keep.push(u);
    u.sock.destroy();
    await until(() => stratum.addressCount === 2 && stratum.room().live === 0, 'both gone');
    // Two more unproven ones go: past the room, the oldest unproven go first, the proven stays.
    for (const ip of ['192.0.2.82', '192.0.2.83']) {
      const s = await conn(stratum.port, ip, `x${ip}`);
      keep.push(s);
      s.sock.destroy();
      await until(() => stratum.room().live === 0, 'gone');
    }
    await pause(30);
    assert.ok(stratum.addressCount <= 2, `${stratum.addressCount} records past a room of 2`);
    // The proven record is still there: its address is never refused (proven at this minute's
    // start: a short minute has passed since its share).
    await pause(60);
    for (let i = 0; i < 3; i++) {
      const s = await fails(stratum.port, '192.0.2.80', `pf${i}`);
      keep.push(s);
      await until(() => s.closed, 'hung up');
    }
    const back = await conn(stratum.port, '192.0.2.80', 'p-back');
    keep.push(back);
    assert.equal(back.lines[0]?.ok, true, 'the proven record was kept');
    back.sock.destroy();
    await until(() => stratum.room().live === 0, 'gone');
    // An unproven record goes after its minute; the proven one is kept till its time.
    await pause(250);
    assert.equal(stratum.addressCount, 1, 'only the proven record is left');
    await pause(500);
    assert.equal(stratum.addressCount, 0, 'and it goes in its time');
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});
