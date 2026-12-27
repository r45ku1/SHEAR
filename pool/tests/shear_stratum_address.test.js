// The miner port by address (Owner ruling C-1246, cards Q1 and Q2, option A each). Behind
// the TLS front the pool is told each connection's address in a PROXY header (v2 here; the
// v1 line in shear_stratum_front.test.js), held in memory only and never logged or saved;
// without the front it is the socket's own. An IPv4 address is one address, an IPv6 one is
// its /48. The connections of one address share one
// turn at the checking time, and one whose share fails its work (share_work, which no honest
// miner sends) is hung up. With the port full, a login takes the place of the quietest
// logged-in connection of the address that holds the most seats; only a share that did its
// work makes a connection less quiet, and one with a share waiting is the last of its
// address to go. A login line cut in many pieces is read in good time.
import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import { devNode } from '../../crypto/qr/dev_kit.js';
import { SHARE_WIRE } from '../src/shear_fair.js';

const SIG = Buffer.from([0x0d, 0x0a, 0x0d, 0x0a, 0x00, 0x0d, 0x0a, 0x51, 0x55, 0x49, 0x54, 0x0a]);
// A PROXY v2 header for a TCP connection from `ip` (IPv4 or IPv6) to the front.
function proxyHeader(ip, { cmd = 0x21 } = {}) {
  if (cmd === 0x20) return Buffer.concat([SIG, Buffer.from([0x20, 0x00, 0x00, 0x00])]);
  if (net.isIPv4(ip)) {
    const body = Buffer.concat([Buffer.from(ip.split('.').map(Number)), Buffer.from([127, 0, 0, 1]), Buffer.from([0x9c, 0x40, 0x04, 0x57])]);
    return Buffer.concat([SIG, Buffer.from([cmd, 0x11, 0x00, body.length]), body]);
  }
  const words = (a) => {
    const [head, tail = ''] = a.split('::');
    const h = head ? head.split(':') : [];
    const t = tail ? tail.split(':') : [];
    const all = [...h, ...Array(8 - h.length - t.length).fill('0'), ...t];
    return Buffer.from(all.flatMap((w) => [parseInt(w, 16) >> 8, parseInt(w, 16) & 0xff]));
  };
  const body = Buffer.concat([words(ip), words('::1'), Buffer.from([0x9c, 0x40, 0x04, 0x57])]);
  return Buffer.concat([SIG, Buffer.from([cmd, 0x21, 0x00, body.length]), body]);
}
function open(port, first = null) {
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
    sock.once('connect', () => {
      if (first !== null) sock.write(first);
      resolve(s);
    });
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
async function loggedIn(port, worker, ip = null) {
  const s = await open(port, ip === null ? null : proxyHeader(ip));
  s.sock.write(`${JSON.stringify({ worker })}\n`);
  await until(() => s.lines.length > 0 || s.closed, `${worker} answered`);
  assert.equal(s.lines[0] && s.lines[0].ok, true, worker);
  return s;
}

test('behind the front, a connection is taken only with its PROXY v2 header', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const stratum = await startStratum({ node, proxy: 'v2' });
  const keep = [];
  try {
    keep.push(await loggedIn(stratum.port, 'rig-v4', '192.0.2.7'));
    keep.push(await loggedIn(stratum.port, 'rig-v6', '2001:db8:1:2::9'));
    // The front's own check of the port (LOCAL) is a connection like any other.
    const local = await open(stratum.port, proxyHeader(null, { cmd: 0x20 }));
    local.sock.write('{"worker":"rig-local"}\n');
    await until(() => local.lines.length > 0, 'local answered');
    assert.equal(local.lines[0].ok, true);
    keep.push(local);
    // No header, a header broken in any part: hung up with no line.
    for (const first of [Buffer.from('{"worker":"rig-plain"}\n'), Buffer.concat([SIG.subarray(0, 11), Buffer.from('x')]), Buffer.concat([SIG, Buffer.from([0x31, 0x11, 0x00, 0x0c]), Buffer.alloc(12)]), Buffer.concat([SIG, Buffer.from([0x21, 0x11, 0x00, 0x04]), Buffer.alloc(4)])]) {
      const s = await open(stratum.port, first);
      s.sock.write('{"worker":"rig-x"}\n');
      await until(() => s.closed, 'a connection with no good header hung up');
      assert.deepEqual(s.lines, []);
    }
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('with the port full, a login takes the place of the quietest seat of the address with the most seats', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const stratum = await startStratum({ node, proxy: 'v2', maxSockets: 3 });
  const keep = [];
  try {
    // y is the quietest of all, but its address holds one seat; x's holds two.
    const y = await loggedIn(stratum.port, 'rig-y', '198.51.100.1');
    await pause(20);
    const x1 = await loggedIn(stratum.port, 'rig-x1', '192.0.2.7');
    await pause(20);
    const x2 = await loggedIn(stratum.port, 'rig-x2', '192.0.2.7');
    keep.push(y, x1, x2);
    await pause(20);
    const z = await loggedIn(stratum.port, 'rig-z', '203.0.113.5');
    keep.push(z);
    await until(() => x1.closed, 'the quietest seat of the address with the most seats gave way');
    await pause(50);
    assert.equal(y.closed, false);
    assert.equal(x2.closed, false);
    assert.equal(z.closed, false);
    // An IPv6 /48 is one address: two of its seats are the most now.
    const v1 = await loggedIn(stratum.port, 'rig-v1', '2001:db8:1:2::1');
    keep.push(v1);
    await until(() => [y, x2, z].some((s) => s.closed), 'room for v1');
    const v2 = await loggedIn(stratum.port, 'rig-v2', '2001:db8:1:2:ffff::2');
    keep.push(v2);
    const w = await loggedIn(stratum.port, 'rig-w', '203.0.113.99');
    keep.push(w);
    await until(() => v1.closed || v2.closed, 'a seat of the /48 gave way');
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('a frame that did no work leaves a connection as quiet as it was', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const stratum = await startStratum({ node, maxSockets: 2, admit: () => ({ ok: false, reason: 'malformed' }) });
  const keep = [];
  try {
    const a = await loggedIn(stratum.port, 'rig-a');
    await pause(20);
    const b = await loggedIn(stratum.port, 'rig-b');
    keep.push(a, b);
    await pause(20);
    a.sock.write(Buffer.alloc(SHARE_WIRE, 0xff));
    await until(() => a.lines.length > 1, 'a answered');
    const c = await loggedIn(stratum.port, 'rig-c');
    keep.push(c);
    await until(() => a.closed, 'a, quiet longest for all its frame, gave way');
    assert.equal(b.closed, false);
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('a share that fails its work hangs its connection up, after its answer; no other refusal does', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  let reason = 'share_stale';
  const stratum = await startStratum({ node, admit: () => ({ ok: false, reason }) });
  try {
    const a = await loggedIn(stratum.port, 'rig-a');
    a.sock.write(Buffer.alloc(SHARE_WIRE, 0x01));
    await until(() => a.lines.length > 1, 'a stale share answered');
    await pause(50);
    assert.equal(a.closed, false);
    reason = 'share_work';
    a.sock.write(Buffer.alloc(SHARE_WIRE, 0x02));
    await until(() => a.closed, 'hung up for a share with no work');
    assert.deepEqual(a.lines[2], { ok: false, reason: 'share_work' });
  } finally {
    await stratum.close();
  }
});

test('a login line cut in many pieces is read in good time', async () => {
  const { lineReader } = await import('../src/shear_login.js');
  const read = lineReader(1 << 20);
  const from = Date.now();
  const one = Buffer.from('x');
  for (let i = 0; i < 400_000; i++) assert.equal(read.push(one), null);
  const got = read.push(Buffer.from('y\nrest'));
  assert.equal(Date.now() - from < 3_000, true, `${Date.now() - from} ms`);
  assert.equal(got.line.length, 400_001);
  assert.equal(got.rest.toString(), 'rest');
  // Past its length: refused, whatever the cut.
  const short = lineReader(10);
  assert.equal(short.push(Buffer.from('12345')), null);
  assert.equal(short.push(Buffer.from('678901')), 'long');
});

test('an IPv4 address carried as IPv6 is keyed as that IPv4 address, in every form it is written', async () => {
  const { addressKey } = await import('../src/shear_fair.js');
  const { readProxyV2 } = await import('../src/shear_login.js');
  for (const form of ['::ffff:192.0.2.4', '::FFFF:c000:204', '0:0:0:0:0:ffff:c000:204', '0000:0000:0000:0000:0000:ffff:c000:0204']) {
    assert.equal(addressKey(form), 'v4:192.0.2.4', form);
  }
  const read = readProxyV2(proxyHeader('::ffff:c000:204'));
  assert.equal(read.ok, true);
  assert.equal(addressKey(read.address), 'v4:192.0.2.4');
  assert.equal(addressKey('2001:db8:1:2::9'), 'v6:2001:db8:1');
});

test('a login whose job cannot be read from the chain is told so and hung up; the port goes on', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  let fail = true;
  const real = (await import('../src/shear_job.js')).jobCache(node);
  const jobs = { current: () => { if (fail) throw new Error('EIO'); return real.current(); } };
  const stratum = await startStratum({ node, jobs });
  try {
    const s = await open(stratum.port);
    s.sock.write('{"worker":"rig-a"}\n');
    await until(() => s.closed, 'the login hung up');
    assert.deepEqual(s.lines, [{ ok: false, reason: 'chain_unread' }]);
    fail = false;
    const t = await loggedIn(stratum.port, 'rig-b');
    t.sock.destroy();
  } finally {
    await stratum.close();
  }
});
