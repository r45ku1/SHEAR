// The stats service and the miner port answer after a listener error, and an address's record
// of its last share is let go on a quiet port.
import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import { devNode } from '../../crypto/qr/dev_kit.js';

const pause = (ms) => new Promise((r) => setTimeout(r, ms));

test('the stats service answers after a listener error', async () => {
  const { startStatsHttp } = await import('../src/shear_http.js');
  // The server the service listens on, as it listens.
  const servers = [];
  const listen = net.Server.prototype.listen;
  net.Server.prototype.listen = function (...args) {
    servers.push(this);
    return listen.apply(this, args);
  };
  let http;
  try {
    const stats = { pool: () => ({ ok: true, recentBlocks: [], hashrate: 0 }), miner: () => null };
    const node = { height: 0, index: new Map(), at: () => ({ id: Buffer.alloc(48), timeMs: 0n }), mempool: { size: 0 } };
    http = await startStatsHttp({ stats, node, port: 0 });
  } finally {
    net.Server.prototype.listen = listen;
  }
  try {
    assert.equal(servers.length, 1);
    // A listener error, as the server is given one.
    servers[0].emit('error', Object.assign(new Error('accept EMFILE'), { code: 'EMFILE' }));
    const res = await fetch(`http://127.0.0.1:${http.port}/api/mempool`);
    assert.equal(res.status, 200);
  } finally {
    await http.close();
  }
});

test('an address\'s record of its last share is let go a while after its last connection, on a port no one joins', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const stratum = await startStratum({ node, proxy: false, addressKeepMs: 100 });
  try {
    const sock = net.connect({ host: '127.0.0.1', port: stratum.port });
    sock.on('error', () => {});
    await new Promise((r) => sock.once('connect', r));
    sock.write('{"worker":"rig-q"}\n');
    await pause(200);
    assert.equal(stratum.addressCount, 1, 'the connection\'s address is held while it is up');
    sock.destroy();
    // No one joins after it: the record goes all the same.
    await pause(600);
    assert.equal(stratum.addressCount, 0);
  } finally {
    await stratum.close();
  }
});

test('a share the pool could not hash (its own fault) is checked again in its turn before it is answered (round 5)', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { SHARE_WIRE } = await import('../src/shear_fair.js');
  const { node } = devNode();
  let calls = 0;
  const counted = [];
  const stats = { login: () => ({ share: (r) => counted.push(r && r.ok), close: () => {} }) };
  const stratum = await startStratum({ node, proxy: false, stats, admit: () => (++calls === 1 ? { ok: false, reason: 'pow_error' } : { ok: true }) });
  try {
    const sock = net.connect({ host: '127.0.0.1', port: stratum.port });
    sock.on('error', () => {});
    let buf = '';
    sock.on('data', (c) => { buf += c.toString('latin1'); });
    await new Promise((r) => sock.once('connect', r));
    sock.write('{"worker":"rig-p"}\n');
    const end = Date.now() + 4_000;
    while (buf.split('\n').length < 2 && Date.now() < end) await pause(5);
    sock.write(Buffer.alloc(SHARE_WIRE, 0x01));
    while (buf.split('\n').length < 3 && Date.now() < end) await pause(5);
    await pause(100);
    const answers = buf.split('\n').slice(1, -1).map((l) => JSON.parse(l));
    assert.deepEqual(answers.map((a) => a.ok), [true], JSON.stringify(answers));
    assert.equal(calls, 2);
    sock.destroy();
  } finally {
    await stratum.close();
  }
});
