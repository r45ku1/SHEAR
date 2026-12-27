// ShearK-Miner on a pool over TLS (C-1183 item 1): `shear-k --pool host:443` reaches the pool's
// miner port through the TLS edge, with the certificate checked and no ALPN, and a pickup key
// is refused on a connection anyone on the path could read.
import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import tls from 'node:tls';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { spawnSync } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { encodeClaimTag } from '../../crypto/qr/claim_tag_text.js';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { pickupKeys, encodePickupKey } from '../../crypto/qr/share_pickup.js';
import { minerConfig, MinerConfigError, USAGE } from '../quill/config.js';

const at = { platform: 'linux', env: {}, home: '/home/tester' };
const claim = encodeClaimTag(randomBytes(48));
const pickup = encodePickupKey(pickupKeys(randomBytes(32)));

test('port 443 and --tls mean TLS; a pickup key is refused on a plain connection to another machine', () => {
  const cfg = (...more) => minerConfig(['--claim-key', claim, ...more], at);
  assert.deepEqual(cfg('--pool', 'pool.example:443').pool, { host: 'pool.example', port: 443, tls: true });
  assert.deepEqual(cfg('--pool', 'pool.example:3334').pool, { host: 'pool.example', port: 3334, tls: false });
  assert.deepEqual(cfg('--pool', 'pool.example:3334', '--tls').pool, { host: 'pool.example', port: 3334, tls: true });
  const refused = (argv, why) => assert.throws(() => cfg(...argv), (e) => e instanceof MinerConfigError && why.test(e.message), argv.join(' '));
  refused(['--tls'], /--pool/);
  refused(['--tls=yes', '--pool', 'pool.example:3334'], /takes no value/);
  // The upload token of a share's answer must not cross a network in the clear.
  refused(['--pool', 'pool.example:3334', '--pickup-key', pickup], /TLS/);
  assert.equal(cfg('--pool', 'pool.example:3334', '--tls', '--pickup-key', pickup).pickupKey, pickup);
  assert.equal(cfg('--pool', 'pool.example:443', '--pickup-key', pickup).pickupKey, pickup);
  // This machine's own pool is reached without leaving it.
  for (const host of ['127.0.0.1', 'localhost']) {
    assert.equal(cfg('--pool', `${host}:3333`, '--pickup-key', pickup, '--pool-api', 'http://127.0.0.1:8088').pickupKey, pickup);
  }
  assert.match(USAGE, /--tls/);
});

test('over TLS the miner is given a job and its share is taken; a certificate that does not check is refused', async () => {
  const { poolMiner, dialPool } = await import('../quill/pool.js');
  const { startShearPool } = await import('../../pool/src/shear_boot.js');
  const dir = mkdtempSync(join(tmpdir(), 'sheark-tls-'));
  const made = spawnSync('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', join(dir, 'key.pem'), '-out', join(dir, 'cert.pem'), '-days', '2', '-subj', '/CN=localhost', '-addext', 'subjectAltName=DNS:localhost'], { encoding: 'utf8', timeout: 60_000 });
  assert.equal(made.status, 0, made.stderr);
  const cert = readFileSync(join(dir, 'cert.pem'));
  // The pool's counts and boxes are read as the minute began: the test holds the pool's clock and reads in the minute after.
  const { STATS_MINUTE_MS } = await import('../../pool/src/shear_stats.js');
  let t = 1_800_000_000_000;
  const live = await startShearPool({ book: QR_REGTEST_NAME, statsNow: () => t });
  // The TLS edge in front of the pool's plain miner port, as the pool server has it.
  // `sent` counts every byte a client sends inside TLS: a login is such bytes, so 0 says no worker
  // name left the miner.
  const alpn = [];
  let sent = 0;
  const edge = tls.createServer({ key: readFileSync(join(dir, 'key.pem')), cert }, (socket) => {
    alpn.push(socket.alpnProtocol);
    socket.on('data', (d) => { sent += d.length; });
    const up = net.connect(live.port, '127.0.0.1');
    socket.on('error', () => up.destroy());
    up.on('error', () => socket.destroy());
    socket.pipe(up).pipe(socket);
  });
  await new Promise((r) => edge.listen(0, '127.0.0.1', r));
  const port = edge.address().port;
  const taken = [];
  const miner = poolMiner({
    dial: () => dialPool({ host: 'localhost', port, worker: 'rig-tls', book: live.book, tls: true, ca: cert }),
    claimKey: randomBytes(48),
    keep: () => true,
    hashBatch: async () => [],
    onAccepted: (e) => taken.push(e),
  });
  try {
    // Unknown issuer, and a name the certificate is not for: no job, and nothing was logged in.
    await assert.rejects(dialPool({ host: 'localhost', port, worker: 'rig-tls', book: live.book, tls: true, timeoutMs: 5_000 }), /CERT|SELF_SIGNED|UNABLE/);
    await assert.rejects(dialPool({ host: '127.0.0.1', port, worker: 'rig-tls', book: live.book, tls: true, ca: cert, timeoutMs: 5_000 }), /ALTNAME|CERT/);
    // A plain dial of the TLS port gets no job either.
    await assert.rejects(dialPool({ host: 'localhost', port, worker: 'rig-tls', book: live.book, timeoutMs: 3_000 }));
    // (The pool's counts are read as the minute began, so they could not say it: the edge does.)
    await new Promise((r) => setTimeout(r, 300));
    assert.equal(sent, 0, 'a refused dial sent nothing inside TLS: no login, no worker name');
    t += STATS_MINUTE_MS;
    assert.equal(live.stats.pool().accepted, 0);
    miner.start();
    const from = Date.now();
    while (taken.length < 2) {
      if (Date.now() - from > 60_000) throw new Error('waited_too_long');
      await new Promise((r) => setTimeout(r, 20));
    }
    await miner.stop();
    // (The pool answers for no worker name by itself any more: its own total says it.)
    t += STATS_MINUTE_MS;
    assert.equal(live.stats.pool().accepted, miner.stats.shares);
    assert.ok(sent > 0, 'the count at the edge sees a login that is sent');
    assert.equal(miner.stats.refused, 0);
    // No ALPN was offered: the edge tells a miner from a browser by that.
    assert.ok(alpn.length >= 2 && alpn.every((a) => a === false));
  } finally {
    await miner.stop();
    await new Promise((r) => edge.close(r));
    await live.close();
    rmSync(dir, { recursive: true, force: true });
  }
});
