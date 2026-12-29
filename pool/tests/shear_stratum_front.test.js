// The miner port behind the TLS front, and its room, by the Owner's answers to round 4.
// The front (stock nginx, `proxy_protocol on`) tells the port each miner's address in a PROXY
// v1 line; the port reads that line strictly (SHEAR_STRATUM_PROXY=v1), or a v2 header
// (SHEAR_STRATUM_PROXY=v2), and holds the address in memory only. An IPv6 address goes by its
// /48. With the port full, a login takes the place of a seat of the address with the most
// seats, and of those addresses the one whose last accepted share is oldest: logging in again
// makes no address less quiet. A new connection on a full port takes the place of a
// connection not yet logged in, that has waited its time, of the address with the most
// connections not logged in.
import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import { devNode } from '../../crypto/qr/dev_kit.js';
import { SHARE_WIRE } from '../src/shear_fair.js';

const SIG = Buffer.from([0x0d, 0x0a, 0x0d, 0x0a, 0x00, 0x0d, 0x0a, 0x51, 0x55, 0x49, 0x54, 0x0a]);
// The PROXY v1 line nginx sends for a TCP connection from `ip` to the front's port 1111.
function v1(ip) {
  if (ip === null) return Buffer.from('PROXY UNKNOWN\r\n');
  return net.isIPv4(ip) ? Buffer.from(`PROXY TCP4 ${ip} 127.0.0.1 40000 1111\r\n`) : Buffer.from(`PROXY TCP6 ${ip} ::1 40000 1111\r\n`);
}
// A PROXY v2 header for a TCP connection from an IPv4 address.
function v2(ip) {
  const body = Buffer.concat([Buffer.from(ip.split('.').map(Number)), Buffer.from([127, 0, 0, 1]), Buffer.from([0x9c, 0x40, 0x04, 0x57])]);
  return Buffer.concat([SIG, Buffer.from([0x21, 0x11, 0x00, body.length]), body]);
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
async function loggedIn(port, worker, first = null) {
  const s = await open(port, first);
  s.sock.write(`${JSON.stringify({ worker })}\n`);
  await until(() => s.lines.length > 0 || s.closed, `${worker} answered`);
  assert.equal(s.lines[0] && s.lines[0].ok, true, worker);
  return s;
}

test('a PROXY v1 line is read strictly: TCP4, TCP6 or UNKNOWN, checked addresses and ports, at most 107 bytes', async () => {
  const { readProxyV1, PROXY_V1_MAX } = await import('../src/shear_login.js');
  assert.equal(PROXY_V1_MAX, 107);
  const ok = (text, address) => {
    const got = readProxyV1(Buffer.from(`${text}rest`));
    assert.deepEqual(got, { ok: true, length: Buffer.byteLength(text), address }, JSON.stringify(text));
  };
  ok('PROXY TCP4 192.0.2.7 127.0.0.1 40000 1111\r\n', '192.0.2.7');
  ok('PROXY TCP4 0.0.0.0 255.255.255.255 0 65535\r\n', '0.0.0.0');
  ok('PROXY TCP6 2001:db8:1:2::9 ::1 40000 1111\r\n', '2001:db8:1:2::9');
  ok('PROXY TCP6 ::ffff:192.0.2.4 ::1 1 1111\r\n', '::ffff:192.0.2.4');
  ok('PROXY UNKNOWN\r\n', null);
  ok('PROXY UNKNOWN ffff::1 ::1 1 2\r\n', null);
  // Not whole yet: more is asked for.
  for (const part of ['P', 'PROXY', 'PROXY TCP4 192.0.2.7 127.0.0.1 40000 1111', 'PROXY TCP4 192.0.2.7 127.0.0.1 40000 1111\r']) {
    assert.ok(readProxyV1(Buffer.from(part)).need !== undefined, JSON.stringify(part));
  }
  // Anything else is refused, at once where the first bytes already tell.
  const bad = [
    'proxy TCP4 192.0.2.7 127.0.0.1 40000 1111\r\n',
    'PROXY TCP4 192.0.2.7 127.0.0.1 40000 1111\n',
    'PROXY TCP4  192.0.2.7 127.0.0.1 40000 1111\r\n',
    'PROXY TCP4 192.0.2.7 127.0.0.1 40000 1111 \r\n',
    'PROXY TCP4 256.0.2.7 127.0.0.1 40000 1111\r\n',
    'PROXY TCP4 192.0.2.07 127.0.0.1 40000 1111\r\n',
    'PROXY TCP4 192.0.2 127.0.0.1 40000 1111\r\n',
    'PROXY TCP4 2001:db8::1 ::1 40000 1111\r\n',
    'PROXY TCP6 192.0.2.7 127.0.0.1 40000 1111\r\n',
    'PROXY TCP6 2001:db8:::1 ::1 40000 1111\r\n',
    'PROXY TCP4 192.0.2.7 127.0.0.1 65536 1111\r\n',
    'PROXY TCP4 192.0.2.7 127.0.0.1 040000 1111\r\n',
    'PROXY TCP4 192.0.2.7 127.0.0.1 40000\r\n',
    'PROXY UDP4 192.0.2.7 127.0.0.1 40000 1111\r\n',
    'PROXY UNKNOWN\x00\r\n',
    `PROXY UNKNOWN ${'x'.repeat(100)}\r\n`,
    '{"worker":"rig"}\n',
  ];
  for (const text of bad) assert.deepEqual(readProxyV1(Buffer.from(text)), { ok: false }, JSON.stringify(text));
  // A v2 header is no v1 line, and a line with no end is refused past 107 bytes.
  assert.deepEqual(readProxyV1(v2('192.0.2.7')), { ok: false });
  assert.deepEqual(readProxyV1(Buffer.from(`PROXY UNKNOWN ${'x'.repeat(93)}`)), { ok: false });
});

test('behind the stock front, a connection is taken only with its PROXY v1 line, and each mode refuses the other', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const one = await startStratum({ node, proxy: 'v1' });
  const two = await startStratum({ node, proxy: 'v2' });
  const keep = [];
  try {
    keep.push(await loggedIn(one.port, 'rig-v4', v1('192.0.2.7')));
    keep.push(await loggedIn(one.port, 'rig-v6', v1('2001:db8:1:2::9')));
    keep.push(await loggedIn(one.port, 'rig-unknown', v1(null)));
    // The line may come in pieces.
    const cut = await open(one.port, v1('198.51.100.4').subarray(0, 9));
    await pause(20);
    cut.sock.write(v1('198.51.100.4').subarray(9));
    cut.sock.write('{"worker":"rig-cut"}\n');
    await until(() => cut.lines.length > 0, 'the cut line answered');
    assert.equal(cut.lines[0].ok, true);
    keep.push(cut);
    for (const [port, first] of [
      [one.port, v2('192.0.2.7')],
      [one.port, Buffer.from('{"worker":"rig-plain"}\n')],
      [one.port, Buffer.from('PROXY TCP4 192.0.2.300 127.0.0.1 1 1111\r\n')],
      [two.port, v1('192.0.2.7')],
    ]) {
      const s = await open(port, first);
      s.sock.write('{"worker":"rig-x"}\n');
      await until(() => s.closed, 'a connection with the wrong header hung up');
      assert.deepEqual(s.lines, []);
    }
    keep.push(await loggedIn(two.port, 'rig-two', v2('192.0.2.7')));
  } finally {
    for (const s of keep) s.sock.destroy();
    await one.close();
    await two.close();
  }
  // Any other mode is no mode.
  for (const proxy of [true, 'v3', 'V1', 1]) await assert.rejects(async () => startStratum({ node, proxy }), /pool_proxy/, String(proxy));
});

test('the address a v1 line names is the one its turns and its room go by', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const stratum = await startStratum({ node, proxy: 'v1', maxSockets: 3 });
  const keep = [];
  try {
    const b = await loggedIn(stratum.port, 'rig-b', v1('198.51.100.1'));
    const a1 = await loggedIn(stratum.port, 'rig-a1', v1('192.0.2.7'));
    const a2 = await loggedIn(stratum.port, 'rig-a2', v1('192.0.2.7'));
    keep.push(b, a1, a2);
    keep.push(await loggedIn(stratum.port, 'rig-c', v1('203.0.113.5')));
    await until(() => a1.closed || a2.closed, 'a seat of the address with two gave way');
    await pause(50);
    assert.equal(b.closed, false);
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('an IPv6 address goes by its /48, an IPv4 one by itself', async () => {
  const { addressKey } = await import('../src/shear_fair.js');
  assert.equal(addressKey('2001:db8:1:2::9'), 'v6:2001:db8:1');
  assert.equal(addressKey('2001:db8:1:ffff:1:2:3:4'), addressKey('2001:db8:1::1'));
  assert.notEqual(addressKey('2001:db8:2::1'), addressKey('2001:db8:1::1'));
  assert.equal(addressKey('192.0.2.7'), 'v4:192.0.2.7');
  assert.notEqual(addressKey('192.0.2.8'), addressKey('192.0.2.7'));
  // An IPv4 address written as IPv6 in any form is that IPv4 address.
  const four = ['::ffff:192.0.2.7', '0:0:0:0:0:ffff:192.0.2.7', '0::ffff:192.0.2.7', '::FFFF:C000:207', '0:0:0:0:0:ffff:c000:207'];
  for (const form of four) assert.equal(addressKey(form), 'v4:192.0.2.7', form);
  // A zone names a link, not a host: the address goes by its /48 all the same.
  assert.equal(addressKey('fe80::1%eth0'), 'v6:fe80:0:0');
  assert.equal(addressKey('2001:db8:1::9%2'), 'v6:2001:db8:1');
  // An embedded IPv4 tail in a plain IPv6 address is two of its words.
  assert.equal(addressKey('2001:db8:1::192.0.2.7'), 'v6:2001:db8:1');
  // Not addresses at all.
  for (const bad of ['192.0.2.256', '::ffff:192.0.2.256', '1::2::3', '2001:db8:1:2:3:4:5:6:7', 'fe80::1%', '%eth0', 'v4:192.0.2.4']) assert.equal(addressKey(bad), null, bad);
});

test('of addresses with as many seats, the one whose last accepted share is oldest gives way: logging in again buys nothing', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const stratum = await startStratum({ node, proxy: 'v2', maxSockets: 3, admit: () => ({ ok: true }) });
  const keep = [];
  try {
    // h did work; x and y only logged in, after it.
    const h = await loggedIn(stratum.port, 'rig-h', v2('192.0.2.10'));
    h.sock.write(Buffer.alloc(SHARE_WIRE, 0x01));
    await until(() => h.lines.length > 1, 'h answered');
    await pause(20);
    const x = await loggedIn(stratum.port, 'rig-x', v2('192.0.2.20'));
    await pause(20);
    const y = await loggedIn(stratum.port, 'rig-y', v2('192.0.2.30'));
    keep.push(h, x, y);
    await pause(20);
    keep.push(await loggedIn(stratum.port, 'rig-w', v2('192.0.2.40')));
    await until(() => x.closed || y.closed || h.closed, 'one gave way');
    await pause(50);
    assert.equal(h.closed, false, 'the address that did work stays');
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('an address keeps its last accepted share while its miner dials its next job', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const stratum = await startStratum({ node, proxy: 'v2', maxSockets: 3, admit: () => ({ ok: true }) });
  const keep = [];
  try {
    // ShearK-Miner closes its connection, then dials again for the next job.
    const h1 = await loggedIn(stratum.port, 'rig-h', v2('192.0.2.10'));
    h1.sock.write(Buffer.alloc(SHARE_WIRE, 0x01));
    await until(() => h1.lines.length > 1, 'h answered');
    h1.sock.destroy();
    await pause(50);
    // Its new connection is the oldest login of all: by login time it would be the quietest.
    const h2 = await loggedIn(stratum.port, 'rig-h', v2('192.0.2.10'));
    await pause(20);
    const x = await loggedIn(stratum.port, 'rig-x', v2('192.0.2.20'));
    await pause(20);
    const y = await loggedIn(stratum.port, 'rig-y', v2('192.0.2.30'));
    keep.push(x, h2, y);
    await pause(20);
    keep.push(await loggedIn(stratum.port, 'rig-w', v2('192.0.2.40')));
    await until(() => x.closed || y.closed || h2.closed, 'one gave way');
    await pause(50);
    assert.equal(h2.closed, false, 'the address that did work stays');
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});

test('a new connection on a full port takes the place of one not logged in of the address with the most connections', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  // (One not logged in gives way only once it has waited its time: 40 ms here.)
  const stratum = await startStratum({ node, proxy: 'v2', maxSockets: 3, pendingKeepMs: 40 });
  const keep = [];
  try {
    // a came first; b holds two connections, neither logged in.
    const a = await open(stratum.port, v2('192.0.2.10'));
    await pause(20);
    const b1 = await open(stratum.port, v2('192.0.2.20'));
    await pause(20);
    const b2 = await open(stratum.port, v2('192.0.2.20'));
    keep.push(a, b1, b2);
    await pause(50);
    const c = await open(stratum.port, v2('192.0.2.30'));
    keep.push(c);
    await until(() => a.closed || b1.closed || b2.closed, 'one gave way');
    await pause(50);
    assert.equal(a.closed, false, 'the address with one connection keeps it');
    assert.equal(b1.closed, true, 'the oldest of the address with two gave way');
  } finally {
    for (const s of keep) s.sock.destroy();
    await stratum.close();
  }
});
