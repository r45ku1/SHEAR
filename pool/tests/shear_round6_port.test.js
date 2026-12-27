// The miner port, by the round-6 lanes.
//   - A share that fails its work refuses its address on every path: from a connection that has
//     closed, or given its place, too; and the address's other shares from closed connections go
//     with it.
//   - One address holds at most GONE_PER_ADDRESS closed connections with shares waiting, so no
//     address fills the room the port keeps for them all.
//   - The one group of unproven addresses takes its turns by address, then by connection.
//   - A loopback address (the port with no PROXY setting behind a forwarder) is never refused.
//   - A share the pool could not hash twice is not counted against its miner, and the pool says
//     so once.
//   - The address record is kept from its last share taken, from a closed connection too.
//   - Jobs are made by the pool's own clock, with no login.
//   - The turns' wait is reckoned at the rate the budget comes back at; the thread's busy time
//     before the port started is no peer time.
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

test('the bound on an address\'s closed connections with shares waiting is the front\'s per-address limit', async () => {
  const { GONE_PER_ADDRESS } = await import('../src/shear_login.js');
  assert.equal(GONE_PER_ADDRESS, 64);
});

test('shares that fail their work from connections that have closed refuse their address, and its other closed shares are still checked', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const checked = [];
  // The lead's check sends the rigs' shares and closes them, then takes more than the port's
  // budget: no one is checked until it comes back, so every rig has closed before its share is.
  let rigs = [];
  const admit = ({ header }) => {
    if (header[0] === 50) {
      for (let i = 0; i < rigs.length; i++) rigs[i].sock.end(frame(i + 1));
      busy(2_300);
    }
    checked.push(header[0]);
    return header[0] === 50 ? { ok: true } : { ok: false, reason: 'share_work' };
  };
  const stratum = await startStratum({ node, proxy: 'v2', admit });
  const keep = [];
  try {
    const first = await conn(stratum.port, '192.0.2.50', 'rig-first');
    keep.push(first);
    const list = [];
    for (let i = 1; i <= 5; i++) list.push(await conn(stratum.port, '192.0.2.40', `rig-${i}`));
    keep.push(...list);
    rigs = list;
    first.sock.write(frame(50));
    await until(() => rigs.every((s) => s.closed), 'the rigs closed');
    await until(() => checked.length >= 2, 'a closed share checked', 10_000);
    await pause(300);
    // Refused at its third failure (the Owner's card K6-3); the shares its closed connections
    // already sent are still checked, in the refused group (round 7).
    await until(() => checked.filter((x) => x !== 50).length === 5, 'every closed share checked', 10_000);
    const again = await conn(stratum.port, '192.0.2.40', 'rig-again');
    keep.push(again);
    await until(() => again.closed, 'the address refused');
    assert.deepEqual(again.lines, []);
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('one address holds no more than its bound of closed connections with shares waiting; another\'s are kept', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const checked = [];
  let send = () => {};
  const admit = ({ header }) => {
    if (header[0] === 60) {
      send();
      busy(2_300);
    }
    checked.push(header[0]);
    return { ok: false, reason: 'share_stale' };
  };
  const stratum = await startStratum({ node, proxy: 'v2', admit, gonePerAddress: 3 });
  const keep = [];
  try {
    const lead = await conn(stratum.port, '192.0.2.60', 'rig-lead');
    keep.push(lead);
    const many = [];
    for (let i = 1; i <= 6; i++) many.push(await conn(stratum.port, '192.0.2.61', `m-${i}`));
    const other = await conn(stratum.port, '192.0.2.62', 'other');
    keep.push(...many, other);
    send = () => {
      for (let i = 0; i < 6; i++) many[i].sock.end(frame(i + 1));
      other.sock.end(frame(99));
    };
    lead.sock.write(frame(60));
    await until(() => many.every((s) => s.closed) && other.closed, 'all closed');
    await until(() => checked.includes(99), 'the other address\'s closed share checked', 10_000);
    await pause(200);
    const fromMany = checked.filter((x) => x >= 1 && x <= 6).length;
    assert.equal(fromMany, 3, `${fromMany} of one address's closed shares checked`);
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('the unproven addresses take their turns by address: one address\'s many connections hold no other unproven address back', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const order = [];
  const admit = ({ header }) => {
    busy(12);
    order.push(header[0]);
    return { ok: false, reason: 'share_stale' };
  };
  const stratum = await startStratum({ node, proxy: 'v2', admit });
  const keep = [];
  try {
    const crowd = [];
    for (let i = 1; i <= 20; i++) crowd.push(await conn(stratum.port, '198.51.100.7', `c-${i}`));
    const lone = await conn(stratum.port, '198.51.100.8', 'lone');
    keep.push(...crowd, lone);
    for (let i = 0; i < 20; i++) crowd[i].sock.write(Buffer.concat([frame(1), frame(1), frame(1), frame(1)]));
    await until(() => order.length >= 4, 'the crowd being checked');
    const from = order.length;
    lone.sock.write(frame(77));
    await until(() => order.lastIndexOf(77) >= from, 'the lone share checked', 10_000);
    const before = order.lastIndexOf(77) - from;
    assert.ok(before <= 3, `${before} of the crowd's shares checked first`);
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('with no PROXY setting a loopback address is never refused: a forwarder\'s miners are not all shut out by one share', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const stratum = await startStratum({ node, admit: () => ({ ok: false, reason: 'share_work' }) });
  const keep = [];
  try {
    const a = await conn(stratum.port, null, 'rig-a');
    keep.push(a);
    a.sock.write(frame(3));
    await until(() => a.closed, 'a hung up for its share');
    const b = await conn(stratum.port, null, 'rig-b');
    keep.push(b);
    assert.equal(b.lines[0]?.ok, true, JSON.stringify(b.lines));
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('a share the pool could not hash twice is not counted against its miner, and the pool says so once until a hash works', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const counted = [];
  const said = [];
  let fault = true;
  const stats = { login: () => ({ share: (r) => counted.push(r && r.reason), close: () => {} }) };
  const admit = () => (fault ? { ok: false, reason: 'pow_error' } : { ok: true });
  const stratum = await startStratum({ node, stats, admit, onHashFault: (why) => said.push(why) });
  const keep = [];
  try {
    const a = await conn(stratum.port, null, 'rig-a');
    keep.push(a);
    a.sock.write(Buffer.concat([frame(1), frame(2)]));
    await until(() => a.lines.length === 3, 'both answered');
    assert.deepEqual(a.lines.slice(1).map((l) => l.reason), ['pow_error', 'pow_error']);
    assert.deepEqual(counted, [], 'nothing counted against the miner');
    assert.deepEqual(said, ['pow_error'], 'said once');
    fault = false;
    a.sock.write(frame(3));
    await until(() => a.lines.length === 4, 'answered');
    fault = true;
    a.sock.write(frame(4));
    await until(() => a.lines.length === 5, 'answered');
    assert.deepEqual(said, ['pow_error', 'pow_error'], 'said again after a hash worked');
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('an address record is kept from its last share taken, from a closed connection too', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  let rig = null;
  let takenAt = null;
  const admit = ({ header }) => {
    if (header[0] === 80) {
      // The lead's check closes the rig, then takes more than the port's budget: the rig's
      // share is taken well after it closed.
      rig.sock.end(frame(1));
      busy(2_300);
    } else takenAt = performance.now();
    return { ok: true };
  };
  // (Its share taken, the address is proven: its record is kept provenMs after it goes.)
  const stratum = await startStratum({ node, proxy: 'v2', admit, addressKeepMs: 250, provenMs: 250 });
  const keep = [];
  try {
    const lead = await conn(stratum.port, '192.0.2.71', 'lead');
    rig = await conn(stratum.port, '192.0.2.70', 'rig-a');
    keep.push(lead, rig);
    lead.sock.write(frame(80));
    await until(() => takenAt !== null && rig.closed, 'the closed rig\'s share taken', 10_000);
    await pause(120);
    assert.equal(stratum.addressCount, 2, 'the rig\'s record is kept from its share');
    await pause(400);
    assert.equal(stratum.addressCount, 1, 'and goes in its time');
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('the port makes its job by its own clock: a candidate is made with no one logged in', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  let candidates = 0;
  const made = node.candidate.bind(node);
  node.candidate = (...args) => {
    candidates += 1;
    return made(...args);
  };
  const stratum = await startStratum({ node });
  try {
    await pause(300);
    assert.ok(candidates >= 1, 'a job made with no login');
    const before = candidates;
    const a = await conn(stratum.port, null, 'rig-a');
    a.sock.destroy();
    assert.equal(candidates, before, 'a login makes none');
  } finally {
    await stratum.close();
  }
});

test('the turns\' wait is reckoned at the rate the budget comes back at while peer time is taken out', async () => {
  const fair = await import('../src/shear_fair.js');
  const c = { t: 0, peer: 0 };
  const turns = new fair.CheckTurns({ now: () => c.t, peerMs: () => c.peer });
  const t = turns.join('a');
  turns.want(t);
  // A lump of peer time, then a dear check: the budget is owed.
  c.peer += 2_000;
  const got = turns.next();
  assert.ok(got.turn);
  c.t += 3_000;
  turns.charge(got.turn, 3_000, true);
  const w = turns.next();
  assert.ok(w.waitMs > 0, JSON.stringify(w));
  c.t += w.waitMs;
  const after = turns.next();
  assert.ok(after.turn, `after its wait the turn may go: ${JSON.stringify(after)}`);
});

test('the thread\'s busy time before the port started is no peer time', async () => {
  const fair = await import('../src/shear_fair.js');
  let b = 5_000;
  const turns = { checkedMs: 0 };
  const other = fair.otherThreadMs(() => b, turns);
  assert.equal(other(), 0);
  b += 10;
  assert.equal(other(), 10);
});
