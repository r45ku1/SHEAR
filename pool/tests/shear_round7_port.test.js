// The miner port, by the round-7 lanes.
//   - The open connections of an address once refused take their turns in one group of all the
//     refused addresses, not among the unproven ones: refused addresses together take one part.
//   - An address once proven takes all its connections' turns in its own group.
//   - A turn is found without going over every waiting connection.
//   - A port that cannot listen leaves no clock running.
//   - No job is made while the pool may give none.
//   - An address record goes within a second of its time.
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
  if (ip !== null) sock.write(v2(ip));
  if (worker !== null) {
    sock.write(`${JSON.stringify({ worker })}\n`);
    await until(() => s.lines.length > 0 || s.closed, `${worker} answered`);
  }
  return s;
}
const frame = (id) => {
  const f = Buffer.alloc(SHARE_WIRE, 0x01);
  f[0] = id;
  return f;
};
const busy = (ms) => {
  const end = performance.now() + ms;
  while (performance.now() < end) { /* a check's cost */ }
};


test('the open connections of refused addresses take their turns together: how long an unproven miner waits does not grow with how many addresses are refused', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const order = [];
  // Every check costs as much, and far more than the port's own work on a frame, so each
  // group's part is one check.
  const admit = ({ header }) => {
    busy(40);
    order.push(header[0]);
    return header[0] === 77 ? { ok: false, reason: 'share_stale' } : { ok: false, reason: 'share_work' };
  };
  const stratum = await startStratum({ node, proxy: 'v2', admit, workStrikes: 1 });
  const keep = [];
  try {
    const attackers = [];
    // Each attacker address's frames name it.
    for (let a = 1; a <= 12; a++) for (let i = 0; i < 3; i++) attackers.push({ a, ...(await conn(stratum.port, `198.51.100.${a}`, `a${a}-${i}`)) });
    const honest = await conn(stratum.port, '203.0.113.7', 'honest');
    keep.push(...attackers, honest);
    for (const s of attackers) s.sock.write(frame(s.a));
    // Each attacker address is refused at its first check: once every one has had one.
    await until(() => new Set(order).size >= 12, 'every attacker address refused', 10_000);
    const from = order.length;
    honest.sock.write(frame(77));
    await until(() => order.lastIndexOf(77) >= from, 'the honest share checked', 10_000);
    const before = order.lastIndexOf(77) - from;
    // (Twelve refused addresses each taking a turn would put twelve first; together they take
    // one part a round, and the unproven group's debt is at most one part.)
    assert.ok(before <= 6, `${before} refused addresses' shares checked first: ${order.join()}`);
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('an address once proven takes all its connections\' turns in its own group: it has one part, not one more among the unproven', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const order = [];
  // Every check costs as much, so each group's part is one check.
  const admit = ({ header }) => {
    busy(10);
    order.push(header[0]);
    return header[0] === 50 ? { ok: true } : { ok: false, reason: 'share_stale' };
  };
  const stratum = await startStratum({ node, proxy: 'v2', admit });
  const keep = [];
  try {
    const c1 = await conn(stratum.port, '198.51.100.20', 'c1');
    const c2 = await conn(stratum.port, '198.51.100.20', 'c2');
    const u = await conn(stratum.port, '203.0.113.20', 'u');
    keep.push(c1, c2, u);
    c1.sock.write(Buffer.concat([frame(50), ...Array(12).fill(frame(51))]));
    c2.sock.write(Buffer.concat(Array(12).fill(frame(52))));
    u.sock.write(Buffer.concat(Array(16).fill(frame(60))));
    await until(() => order.length >= 24, 'checks', 15_000);
    const after = order.slice(order.indexOf(50) + 1, order.indexOf(50) + 21);
    const fromU = after.filter((x) => x === 60).length;
    assert.ok(fromU >= 8, `the unproven address had ${fromU} of 20 checks after the other became proven: ${after.join()}`);
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('a turn is found without going over every waiting connection', async () => {
  const fair = await import('../src/shear_fair.js');
  const c = { t: 0 };
  const turns = new fair.CheckTurns({ now: () => c.t, rateMsPerSec: 1_000_000, minerMsPerSec: 500_000, burstMs: 1_000_000, capPerSec: 1_000_000 });
  for (let i = 0; i < 30_000; i++) turns.want(turns.join(`a${i}`));
  const from = performance.now();
  for (let i = 0; i < 3_000; i++) {
    const got = turns.next();
    assert.ok(got.turn);
    turns.charge(got.turn, 0.001, true);
  }
  const took = performance.now() - from;
  assert.ok(took < 150, `${took.toFixed(0)} ms for 3000 turns among 30000`);
});

test('a port that cannot listen leaves no clock running', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const first = await startStratum({ node });
  let candidates = 0;
  const made = node.candidate.bind(node);
  try {
    await assert.rejects(startStratum({ node, port: first.port }));
    await first.close();
    node.candidate = (...args) => {
      candidates += 1;
      return made(...args);
    };
    await pause(300);
    assert.equal(candidates, 0, 'a clock of the port that never listened made a job');
  } finally {
    node.candidate = made;
    await first.close().catch(() => {});
  }
});

test('no job is made while the pool may give none, and one is once it may', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  let candidates = 0;
  const made = node.candidate.bind(node);
  node.candidate = (...args) => {
    candidates += 1;
    return made(...args);
  };
  let may = false;
  const stratum = await startStratum({ node, ready: () => may });
  try {
    await pause(300);
    assert.equal(candidates, 0, 'a job made while the pool is syncing');
    may = true;
    await until(() => candidates >= 1, 'a job once it may');
  } finally {
    await stratum.close();
  }
});

test('an address record goes within a short while of its time, not up to a quarter of it later', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const stratum = await startStratum({ node, proxy: 'v2', addressKeepMs: 600 });
  try {
    const s = await conn(stratum.port, '192.0.2.95', 'rig');
    s.sock.destroy();
    await until(() => stratum.room().live === 0, 'gone');
    const at = performance.now();
    await until(() => stratum.addressCount === 0, 'the record gone', 3_000);
    const lived = performance.now() - at;
    assert.ok(lived < 640, `the record lived ${lived.toFixed(0)} ms past a time of 600`);
  } finally {
    await stratum.close();
  }
});

test('on a full port a connection with a share waiting keeps no seat by it: of the address that gives one up, its oldest goes', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const admit = () => {
    busy(200);
    return { ok: false, reason: 'share_stale' };
  };
  const stratum = await startStratum({ node, proxy: 'v2', admit, maxSockets: 3 });
  const keep = [];
  try {
    const a1 = await conn(stratum.port, '192.0.2.100', 'a1');
    const a2 = await conn(stratum.port, '192.0.2.100', 'a2');
    const c0 = await conn(stratum.port, '192.0.2.101', 'c0');
    const b = await conn(stratum.port, '192.0.2.102');
    keep.push(a1, a2, c0, b);
    // While c0's share is checked, a1's waits; then b logs in.
    c0.sock.write(frame(1));
    a1.sock.write(frame(2));
    b.sock.write(`${JSON.stringify({ worker: 'b' })}\n`);
    await until(() => b.lines.length > 0, 'b answered');
    assert.equal(b.lines[0].ok, true);
    await until(() => a1.closed || a2.closed, 'a seat of the address with the most given up');
    assert.equal(a1.closed, true, 'the oldest of its connections went, its share waiting notwithstanding');
    assert.equal(a2.closed, false);
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('while the pool cannot hash it gives no job, and gives jobs again once its own hash works', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  let works = false;
  const stratum = await startStratum({ node, admit: () => ({ ok: false, reason: 'pow_error' }), hashCheck: () => works, hashRecheckMs: 100 });
  const keep = [];
  try {
    const a = await conn(stratum.port, null, 'rig-a');
    keep.push(a);
    a.sock.write(frame(1));
    await until(() => a.lines.length === 2, 'answered');
    const b = await conn(stratum.port, null, 'rig-b');
    keep.push(b);
    assert.deepEqual(b.lines[0], { ok: false, reason: 'hash_fault' });
    await until(() => b.closed, 'hung up');
    works = true;
    await pause(250);
    const c = await conn(stratum.port, null, 'rig-c');
    keep.push(c);
    assert.equal(c.lines[0]?.ok, true, JSON.stringify(c.lines));
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('the pool\'s own hash check hashes a header on its tip and tells a hash that fails', async () => {
  const { selfHash } = await import('../src/shear_job.js');
  const { node } = devNode();
  assert.equal(selfHash(node), true);
  const real = node.dag.shareHash;
  node.dag.shareHash = () => { throw new Error('backend'); };
  try {
    assert.equal(selfHash(node), false);
  } finally {
    node.dag.shareHash = real;
  }
});

test('a refused address\'s shares already read on closed connections are still checked and counted, in the refused group, and its honest ones taken end its refusal', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const checked = [];
  let rigs = [];
  const admit = ({ header }) => {
    if (header[0] === 50) {
      for (let i = 0; i < rigs.length; i++) rigs[i].sock.end(frame(i + 1));
      busy(2_300);
      return { ok: true };
    }
    checked.push(header[0]);
    // The first is junk; the others are a neighbour's honest shares.
    return header[0] === 1 ? { ok: false, reason: 'share_work' } : { ok: true };
  };
  // (A minute of 300 ms: the refusal a share ends lasts to the next minute's start.)
  const minuteMs = 300;
  const stratum = await startStratum({ node, proxy: 'v2', admit, workStrikes: 1, minuteMs });
  const keep = [];
  try {
    const lead = await conn(stratum.port, '192.0.2.110', 'lead');
    keep.push(lead);
    const list = [];
    for (let i = 1; i <= 5; i++) list.push(await conn(stratum.port, '192.0.2.111', `rig-${i}`));
    keep.push(...list);
    rigs = list;
    lead.sock.write(frame(50));
    await until(() => checked.length === 5, 'every closed share checked', 10_000);
    assert.deepEqual([...checked].sort(), [1, 2, 3, 4, 5]);
    // The neighbour's honest shares taken prove the address: a proven address is refused no
    // more from the next minute's start.
    const minute = Math.floor(Date.now() / minuteMs);
    await until(() => Math.floor(Date.now() / minuteMs) > minute && Date.now() % minuteMs > 30, 'the next minute', 2_000);
    const again = await conn(stratum.port, '192.0.2.111', 'rig-again');
    keep.push(again);
    assert.equal(again.closed, false, 'proven: let in');
    assert.equal(again.lines[0]?.ok, true, JSON.stringify(again.lines));
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('with the room for closed connections full, a proven address\'s closing connection keeps its shares in place of an unproven one\'s', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const checked = [];
  let send = () => {};
  const admit = ({ header }) => {
    if (header[0] === 50) {
      send();
      busy(2_300);
      return { ok: true };
    }
    checked.push(header[0]);
    return header[0] === 40 ? { ok: true } : { ok: false, reason: 'share_stale' };
  };
  // Room for four closed connections with shares waiting.
  const stratum = await startStratum({ node, proxy: 'v2', admit, goneRoom: 4 });
  const keep = [];
  try {
    // A proven address: its share taken.
    const p = await conn(stratum.port, '192.0.2.120', 'p');
    keep.push(p);
    p.sock.write(frame(40));
    await until(() => p.lines.length === 2, 'p\'s share taken');
    const lead = await conn(stratum.port, '192.0.2.121', 'lead');
    keep.push(lead);
    const junk = [];
    for (let i = 0; i < 5; i++) junk.push(await conn(stratum.port, '198.51.100.30', `j${i}`));
    keep.push(...junk);
    send = () => {
      for (const s of junk) s.sock.end(frame(9));
      p.sock.end(frame(41));
    };
    lead.sock.write(frame(50));
    await until(() => checked.includes(41), 'the proven address\'s closed share checked', 10_000);
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('the pool\'s own machine is not held to one address\'s bound of closed connections: it stands for every miner behind a front', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const checked = [];
  let rigs = [];
  const admit = ({ header }) => {
    if (header[0] === 50) {
      for (let i = 0; i < rigs.length; i++) rigs[i].sock.end(frame(i + 1));
      busy(2_300);
      return { ok: true };
    }
    checked.push(header[0]);
    return { ok: false, reason: 'share_stale' };
  };
  const stratum = await startStratum({ node, admit, gonePerAddress: 2 });
  const keep = [];
  try {
    const lead = await conn(stratum.port, null, 'lead');
    keep.push(lead);
    const list = [];
    for (let i = 1; i <= 5; i++) list.push(await conn(stratum.port, null, `rig-${i}`));
    keep.push(...list);
    rigs = list;
    lead.sock.write(frame(50));
    await until(() => checked.length === 5, 'every closed share checked', 10_000);
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});
