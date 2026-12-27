// The round-8 lanes' findings at the miner port.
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
    if (Date.now() > end) throw new Error(`not ${typeof what === 'function' ? what() : what}`);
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


test('an address proven while it is refused is refused no more from the next minute\'s start: its new connection is let in and given work, and its turns leave the refused group', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const admit = ({ header }) => (header[0] === 9 ? { ok: false, reason: 'share_work' } : { ok: true });
  // (A minute of 300 ms: the refusal a share ends lasts to the next minute's start.)
  const minuteMs = 300;
  const stratum = await startStratum({ node, proxy: 'v2', admit, workStrikes: 1, minuteMs });
  const keep = [];
  try {
    // A rig of the address, logged in; a neighbour behind the same address sends junk.
    const rig = await conn(stratum.port, '192.0.2.130', 'rig');
    const junk = await conn(stratum.port, '192.0.2.130', 'junk');
    keep.push(rig, junk);
    junk.sock.write(frame(9));
    await until(() => junk.closed, 'the junk sender hung up');
    const refusedNow = await conn(stratum.port, '192.0.2.130');
    keep.push(refusedNow);
    await until(() => refusedNow.closed, 'the address refused');
    // The rig's share is taken: the address is proven.
    rig.sock.write(frame(40));
    await until(() => rig.lines.length >= 2, 'the rig\'s share answered');
    assert.equal(rig.lines[1].ok, true, JSON.stringify(rig.lines));
    // ShearK-Miner dials again for its next job, from the next minute's start.
    const minute = Math.floor(Date.now() / minuteMs);
    await until(() => Math.floor(Date.now() / minuteMs) > minute && Date.now() % minuteMs > 30, 'the next minute', 2_000);
    const again = await conn(stratum.port, '192.0.2.130', 'rig-again');
    keep.push(again);
    assert.equal(again.closed, false, 'let in');
    assert.equal(again.lines[0]?.ok, true, JSON.stringify(again.lines));
    assert.ok(again.lines[0].job, 'given work');
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('a proven address at its own bound of closed connections takes no other address\'s place in the room for them', async () => {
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
  // Room for two closed connections with shares waiting, one of each address.
  const stratum = await startStratum({ node, proxy: 'v2', admit, goneRoom: 2, gonePerAddress: 1 });
  const keep = [];
  try {
    const p1 = await conn(stratum.port, '192.0.2.140', 'p1');
    const p2 = await conn(stratum.port, '192.0.2.140', 'p2');
    keep.push(p1, p2);
    p1.sock.write(frame(40));
    await until(() => p1.lines.length === 2, 'the proven address\'s share taken');
    const lead = await conn(stratum.port, '192.0.2.141', 'lead');
    const u = await conn(stratum.port, '198.51.100.40', 'u');
    keep.push(lead, u);
    // While the lead's check runs, the unproven address's connection and the proven address's
    // first close with a share each (the room is full, the proven address at its bound); once
    // they have, and while the port's budget comes back, the proven address's second.
    send = () => {
      u.sock.end(frame(9));
      p1.sock.end(frame(41));
    };
    lead.sock.write(frame(50));
    await until(() => u.closed && p1.closed, 'the first two closed');
    await pause(50);
    p2.sock.end(frame(42));
    await until(() => checked.includes(41) || checked.includes(42), () => `the proven address's closed share checked: ${checked.join()} u ${u.closed} p ${p1.closed} ${p2.closed}`, 10_000);
    await pause(300);
    assert.ok(checked.includes(9), `the unproven address's share kept its place: ${checked.join()}`);
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('with the room for closed connections full of proven addresses\' only, a proven address\'s closing connection takes the place of one of the address holding the most', async () => {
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
    return header[0] >= 40 && header[0] < 50 ? { ok: true } : { ok: false, reason: 'share_stale' };
  };
  // Room for three closed connections with shares waiting.
  const stratum = await startStratum({ node, proxy: 'v2', admit, goneRoom: 3 });
  const keep = [];
  try {
    // A proven address with three connections, and an honest proven rig of another.
    const f = [];
    for (let i = 0; i < 3; i++) f.push(await conn(stratum.port, '192.0.2.150', `f${i}`));
    const h = await conn(stratum.port, '192.0.2.151', 'h');
    keep.push(...f, h);
    f[0].sock.write(frame(40));
    h.sock.write(frame(41));
    await until(() => f[0].lines.length === 2 && h.lines.length === 2, 'both proven');
    const lead = await conn(stratum.port, '192.0.2.152', 'lead');
    keep.push(lead);
    // While the lead's check runs, the three of the first close with a share each (the room is
    // full), then the honest rig's.
    send = () => {
      for (const s of f) s.sock.end(frame(1));
    };
    lead.sock.write(frame(50));
    await until(() => f.every((s) => s.closed), 'the first address\'s three closed');
    await pause(50);
    h.sock.end(frame(42));
    await until(() => checked.includes(42), () => `the honest rig's closed share checked: ${checked.join()}`, 10_000);
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('a share that comes just after its connection gave its place to another is still checked', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const checked = [];
  const admit = ({ header }) => {
    checked.push(header[0]);
    return { ok: true };
  };
  const stratum = await startStratum({ node, proxy: 'v2', admit, maxSockets: 2, pendingRoom: 1 });
  const keep = [];
  try {
    // A rig whose socket stays open for writing once the pool ends its side, as a miner's is in
    // the moment before it reads that the pool did.
    const sock = net.connect({ host: '127.0.0.1', port: stratum.port, allowHalfOpen: true });
    const rig = { sock, lines: [], closed: false, buf: '', ended: false };
    sock.on('data', (chunk) => {
      rig.buf += chunk.toString('latin1');
      for (let nl = rig.buf.indexOf('\n'); nl >= 0; nl = rig.buf.indexOf('\n')) {
        rig.lines.push(JSON.parse(rig.buf.slice(0, nl)));
        rig.buf = rig.buf.slice(nl + 1);
      }
    });
    sock.on('error', () => {});
    sock.on('close', () => { rig.closed = true; });
    // Its share goes out the moment the pool's end comes in.
    sock.on('end', () => {
      rig.ended = true;
      sock.end(frame(61));
    });
    await new Promise((r) => sock.once('connect', r));
    sock.write(v2('192.0.2.160'));
    sock.write(`${JSON.stringify({ worker: 'rig' })}\n`);
    await until(() => rig.lines.length > 0, 'the rig logged in');
    const other = await conn(stratum.port, '192.0.2.161', 'other');
    keep.push({ sock }, other);
    // A third login on a port of two: the rig, the address with as many seats and the least
    // work, the oldest, gives way.
    const n = await conn(stratum.port, '192.0.2.162', 'n');
    keep.push(n);
    await until(() => rig.ended, 'the rig gave its place');
    await until(() => checked.includes(61), () => `the rig's last share checked: ${checked.join()}`, 5_000);
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('behind PROXY, connections still sending their headers are not counted as places that may give way', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const stratum = await startStratum({ node, proxy: 'v2', maxSockets: 2, pendingRoom: 1, pendingKeepMs: 50 });
  const keep = [];
  try {
    const a = await conn(stratum.port, '192.0.2.170', 'a');
    const b = await conn(stratum.port, '192.0.2.171', 'b');
    keep.push(a, b);
    // Connections that send no header: the first is let in under the bound; once it is old, it
    // is no place that may give way to the next, since it is itself still sending its header.
    const raw = [];
    for (let i = 0; i < 6; i++) {
      const sock = net.connect({ host: '127.0.0.1', port: stratum.port });
      const r = { sock, closed: false };
      sock.on('close', () => { r.closed = true; });
      sock.on('error', () => {});
      await new Promise((res) => sock.once('connect', res));
      raw.push(r);
      await pause(80);
    }
    keep.push(...raw);
    await pause(100);
    const open = raw.filter((r) => !r.closed).length;
    assert.ok(open <= 1, `${open} connections with no header held at once past a full port`);
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});
