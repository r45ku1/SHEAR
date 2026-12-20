// The pool's read-only stats service (COS-81): what the pool counts for each worker name, and
// the two HTTP paths that give it out, GET /api/stats and GET /api/miner/<tag>. What is
// proved: the counts follow what the pool said of each share; a name is matched exactly as
// written; the pool-wide answer names no worker; the service listens on this machine only,
// takes nothing in and reads no client address; and a rig that logs in and sends a share on
// the stratum port is seen under its name.
import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import net from 'node:net';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { claimKeySecret, claimKeyTag } from '../../crypto/qr/dins.js';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { shareFloorTier, tierWork } from '../../crypto/qr/share_dag.js';
import { walletKeys } from '../../crypto/qr/tx_build.js';

const HERE = dirname(fileURLToPath(import.meta.url));
const MIN = 60_000;

// One GET (or another method) on loopback: { status, headers, text, json }.
function ask(port, path, { method = 'GET', headers = {}, body = null } = {}) {
  return new Promise((resolve, reject) => {
    const req = http.request({ host: '127.0.0.1', port, path, method, headers, agent: false }, (res) => {
      let text = '';
      res.setEncoding('utf8');
      res.on('data', (d) => { text += d; });
      res.on('end', () => {
        let json = null;
        try {
          json = JSON.parse(text);
        } catch {
          json = null;
        }
        resolve({ status: res.statusCode, headers: res.headers, text, json });
      });
    });
    req.on('error', reject);
    req.setTimeout(8000, () => req.destroy(new Error('stats_timeout')));
    if (body !== null) req.write(body);
    req.end();
  });
}

function readLine(sock) {
  return new Promise((resolve, reject) => {
    let buf = '';
    const timer = setTimeout(() => reject(new Error('line_timeout')), 60_000);
    sock.on('data', function onData(chunk) {
      buf += chunk.toString('utf8');
      const nl = buf.indexOf('\n');
      if (nl < 0) return;
      clearTimeout(timer);
      sock.off('data', onData);
      resolve(buf.slice(0, nl));
    });
    sock.once('error', reject);
  });
}

async function until(what, check) {
  const end = Date.now() + 20_000;
  for (;;) {
    if (await check()) return;
    assert.ok(Date.now() < end, `timed out waiting for ${what}`);
    await new Promise((done) => setTimeout(done, 25));
  }
}

test('the pool counts for each worker name the shares it took, refused and found stale, the blocks, and a hashrate from the work it took', async () => {
  const { openShearStats, STATS_WINDOW_MS } = await import('../src/shear_stats.js');
  let at = 1_800_000_000_000;
  const stats = openShearStats({ now: () => at });
  assert.equal(stats.miner('rig-a'), null);
  assert.deepEqual(stats.pool(), { ok: true, miners: 0, connections: 0, hashrate: 0, accepted: 0, stale: 0, refused: 0, blocks: 0, since: at, workerCount: 0, poolNow: at, uptimeMs: 0, lastFoundAt: null, recentBlocks: [] });

  const start = at;
  const a = stats.login('rig-a');
  assert.deepEqual(stats.miner('rig-a'), {
    ok: true, tag: 'rig-a', connected: true, connections: 1, hashrate: 0, accepted: 0, stale: 0, refused: 0, blocks: 0, blocksSession: 0, firstSeen: start, lastSeen: start, since: start,
  });
  // Five minutes on: 300 shares of 1,024 hashes each were taken, one of them a block.
  for (let i = 0; i < 300; i++) {
    at = start + Math.floor((i * 5 * MIN) / 300);
    a.share(i === 7 ? { ok: true, block: true } : { ok: true }, 1024n);
  }
  at = start + 5 * MIN;
  a.share({ ok: false, reason: 'share_stale' });
  a.share({ ok: false, reason: 'share_work' });
  a.share({ ok: false, reason: 'malformed' });
  a.share(null);
  const seen = stats.miner('rig-a');
  assert.deepEqual([seen.accepted, seen.stale, seen.refused, seen.blocks, seen.blocksSession], [300, 1, 3, 1, 1]);
  // 300 x 1,024 hashes in 300 seconds.
  assert.equal(seen.hashrate, 1024);
  assert.equal(seen.lastSeen, at);
  assert.equal(seen.firstSeen, start);

  // A second rig under the same name is the same miner; another name is another.
  const a2 = stats.login('rig-a');
  const b = stats.login('rig-b');
  b.share({ ok: true }, 2048n);
  assert.equal(stats.miner('rig-a').connections, 2);
  assert.equal(stats.miner('rig-b').accepted, 1);
  assert.equal(stats.miner('rig-a').accepted, 300);
  const pool = stats.pool();
  assert.deepEqual([pool.miners, pool.connections, pool.accepted, pool.stale, pool.refused, pool.blocks], [2, 3, 301, 1, 3, 1]);

  // A name is matched exactly as it was given.
  assert.equal(stats.miner('Rig-a'), null);
  assert.equal(stats.miner('RIG-A'), null);
  assert.equal(stats.miner('rig-a '), null);
  assert.equal(stats.miner(undefined), null);
  const upper = stats.login('Rig-a');
  assert.equal(stats.miner('Rig-a').accepted, 0);
  assert.equal(stats.miner('rig-a').accepted, 300);
  upper.close();

  // Gone: not connected, a hashrate of none, and the counts stay. Closing twice counts once.
  a.close();
  a.close();
  assert.equal(stats.miner('rig-a').connections, 1);
  a2.close();
  at += 1000;
  const gone = stats.miner('rig-a');
  assert.deepEqual([gone.connected, gone.connections, gone.hashrate, gone.accepted, gone.lastSeen], [false, 0, 0, 300, at - 1000]);
  // What a closed connection says is not counted.
  a.share({ ok: true }, 1024n);
  assert.equal(stats.miner('rig-a').accepted, 300);

  // Work older than the window is not in the hashrate.
  at += 2 * STATS_WINDOW_MS;
  assert.equal(stats.miner('rig-b').hashrate, 0);
  assert.equal(stats.pool().hashrate, 0);
  b.close();
});

test('the names kept are bounded: the name seen longest ago with no connection gives way, and a connected name never does', async () => {
  const { openShearStats, STATS_MINERS_MAX } = await import('../src/shear_stats.js');
  assert.ok(Number.isInteger(STATS_MINERS_MAX) && STATS_MINERS_MAX >= 1024);
  let at = 1_800_000_000_000;
  const stats = openShearStats({ now: () => at, max: 3 });
  const one = stats.login('one');
  at += 1;
  const two = stats.login('two');
  at += 1;
  const three = stats.login('three');
  // Every name has a connection: a fourth is not counted, and no one gives way.
  at += 1;
  const four = stats.login('four');
  four.share({ ok: true }, 8n);
  four.close();
  assert.equal(stats.miner('four'), null);
  assert.equal(stats.pool().connections, 3);
  // Two leave; the one that left first gives way to the next name.
  one.close();
  at += 1;
  two.close();
  at += 1;
  const five = stats.login('five');
  assert.equal(stats.miner('one'), null);
  assert.notEqual(stats.miner('two'), null);
  assert.notEqual(stats.miner('three'), null);
  assert.notEqual(stats.miner('five'), null);
  three.close();
  five.close();
  assert.throws(() => stats.login(''), /stats_tag/);
});

test('the stats service answers GET /api/stats and GET /api/miner/<tag> and nothing else, names no worker to one who did not ask, and reads no client address', async () => {
  const { openShearStats } = await import('../src/shear_stats.js');
  const { startStatsHttp } = await import('../src/shear_http.js');
  const stats = openShearStats();
  const node = { height: 7 };
  const live = await startStatsHttp({ stats, node, book: QR_REGTEST_NAME });
  try {
    assert.equal(live.host, '127.0.0.1');
    const rig = stats.login('Rig_One-01');
    rig.share({ ok: true }, 4096n);
    rig.share({ ok: false, reason: 'share_stale' });

    const got = await ask(live.port, '/api/miner/Rig_One-01?_=123');
    assert.equal(got.status, 200);
    assert.match(got.headers['content-type'], /^application\/json/);
    assert.equal(got.headers['cache-control'], 'no-store');
    assert.equal(got.headers['x-content-type-options'], 'nosniff');
    assert.deepEqual(Object.keys(got.json).sort(), ['accepted', 'blocks', 'blocksSession', 'connected', 'connections', 'firstSeen', 'hashrate', 'lastSeen', 'ok', 'refused', 'since', 'stale', 'tag']);
    assert.deepEqual([got.json.ok, got.json.tag, got.json.connected, got.json.accepted, got.json.stale], [true, 'Rig_One-01', true, 1, 1]);
    assert.ok(got.json.hashrate > 0);

    // Exactly as written: another case is another name, and it is not known.
    for (const path of ['/api/miner/rig_one-01', '/api/miner/RIG_ONE-01', '/api/miner/Rig_One-0', '/api/miner/nobody']) {
      const r = await ask(live.port, path);
      assert.equal(r.status, 404, path);
      assert.deepEqual(r.json, { ok: false, reason: 'unknown_miner' }, path);
    }
    // Text that is no worker name gets the same answer as a name not seen.
    for (const path of ['/api/miner/', '/api/miner/a%20b', '/api/miner/%zz', '/api/miner/she1abc', '/api/miner/0123456789abcdef0123456789abcdef', `/api/miner/${'x'.repeat(33)}`, '/api/miner/a/b', '/api/miner/..%2f..%2fetc']) {
      const r = await ask(live.port, path);
      assert.equal(r.status, 404, path);
      assert.deepEqual(r.json, { ok: false, reason: 'unknown_miner' }, path);
    }

    // The pool as a whole: figures, and no worker's name.
    const all = await ask(live.port, '/api/stats');
    assert.equal(all.status, 200);
    assert.deepEqual(Object.keys(all.json).sort(), ['accepted', 'bits', 'bitsPacked', 'blockBits', 'blocks', 'book', 'connections', 'hashrate', 'height', 'lastFoundAt', 'liveMinBits', 'maxBits', 'miners', 'nodesOnline', 'ok', 'poolNow', 'recentBlocks', 'refused', 'shareBits', 'since', 'stale', 'targetBlockIntervalMs', 'uptimeMs', 'workerCount']);
    assert.deepEqual([all.json.ok, all.json.miners, all.json.connections, all.json.accepted, all.json.stale, all.json.height, all.json.book], [true, 1, 1, 1, 1, 7, QR_REGTEST_NAME]);
    assert.equal(all.text.includes('Rig_One-01'), false);

    // Nothing else is served, and nothing is taken in.
    for (const path of ['/', '/api', '/api/', '/api/miners/Rig_One-01', '/api/stats/', '/api/statsx', '/fingerprint', '/miner/Rig_One-01']) {
      const r = await ask(live.port, path);
      assert.equal(r.status, 404, path);
      assert.deepEqual(r.json, { ok: false, reason: 'not_found' }, path);
    }
    for (const method of ['POST', 'PUT', 'DELETE', 'HEAD', 'OPTIONS']) {
      const r = await ask(live.port, '/api/miner/Rig_One-01', { method, body: method === 'POST' ? '{"accepted":9}' : null });
      assert.equal(r.status, 405, method);
      assert.equal(r.headers.allow, 'GET');
    }
    assert.equal(stats.miner('Rig_One-01').accepted, 1);
    // A forwarded address changes nothing in the answer, and is in none of it.
    const fwd = await ask(live.port, '/api/miner/Rig_One-01', { headers: { 'x-real-ip': '203.0.113.9', 'x-forwarded-for': '203.0.113.9', cookie: 'a=b' } });
    assert.equal(fwd.status, 200);
    assert.equal(fwd.text.includes('203.0.113.9'), false);
    rig.close();
  } finally {
    await live.close();
  }

  // On this machine only: any other address is refused before anything listens.
  for (const host of ['0.0.0.0', '::', 'localhost', '192.0.2.1', '']) {
    assert.throws(() => startStatsHttp({ stats, node, host }), (e) => e.code === 'stats_refused', host);
  }
  assert.throws(() => startStatsHttp({ stats, node, port: 70000 }), (e) => e.code === 'stats_refused');

  // The source keeps to it: no log line, no client address, no forwarded header, no wallet name.
  for (const file of ['shear_http.js', 'shear_stats.js']) {
    const code = readFileSync(join(HERE, '..', 'src', file), 'utf8').split('\n').filter((l) => !l.trim().startsWith('//')).join('\n');
    for (const word of ['console.', 'remoteAddress', 'remotePort', 'x-forwarded', 'x-real-ip', 'writeFileSync', 'appendFile', 'commitment', 'payCode']) {
      assert.equal(code.toLowerCase().includes(word.toLowerCase()), false, `${file}: ${word}`);
    }
  }
});

test('a rig that logs in on the stratum port and sends a share is seen under its worker name, and is not connected once it has gone', async () => {
  const { mineShearShare } = await import('../../sheark-miner/shear_mine.mjs');
  const { startShearPool } = await import('../src/shear_boot.js');
  const tag = claimKeyTag(claimKeySecret(walletKeys().sk, 0));
  const live = await startShearPool({ book: QR_REGTEST_NAME, stats: { host: '127.0.0.1', port: 0 } });
  const dir = mkdtempSync(join(tmpdir(), 'shear-stats-'));
  const socks = [];
  try {
    assert.ok(live.statsPort > 0 && live.statsPort !== live.port);
    assert.equal((await ask(live.statsPort, '/api/miner/Rig-A1')).status, 404);

    const sock = net.connect({ host: '127.0.0.1', port: live.port });
    socks.push(sock);
    await new Promise((done, failed) => { sock.once('connect', done); sock.once('error', failed); });
    const loginWait = readLine(sock);
    sock.write('{"worker":"Rig-A1"}\n');
    const login = JSON.parse(await loginWait);
    assert.equal(login.ok, true, login.reason);
    const first = (await ask(live.statsPort, '/api/miner/Rig-A1')).json;
    assert.deepEqual([first.ok, first.tag, first.connected, first.connections, first.accepted], [true, 'Rig-A1', true, 1, 0]);

    const tier = shareFloorTier(login.job.bits);
    const replyWait = readLine(sock);
    mineShearShare({ job: login.job, tag, tier, feeBps: 0, poolCommitment: Buffer.alloc(48), dir, send: (bytes) => sock.write(bytes) });
    assert.equal(JSON.parse(await replyWait).ok, true);
    const after = (await ask(live.statsPort, '/api/miner/Rig-A1')).json;
    assert.equal(after.accepted + after.blocks >= 1, true);
    assert.equal(after.accepted, 1);
    assert.equal(after.refused + after.stale, 0);
    assert.ok(after.hashrate > 0);
    // One share in the first minute: its work over a minute, and not rounded to none.
    assert.equal(after.hashrate, (Number(tierWork(tier)) * 1000) / 60_000);
    // Another case of the name is not this miner.
    assert.equal((await ask(live.statsPort, '/api/miner/rig-a1')).status, 404);
    const all = (await ask(live.statsPort, '/api/stats'));
    assert.deepEqual([all.json.miners, all.json.connections, all.json.accepted, all.json.book, all.json.height], [1, 1, 1, QR_REGTEST_NAME, live.node.height]);
    assert.equal(all.text.includes('Rig-A1'), false);

    // A share the pool refuses is counted as refused, not as taken.
    const refusedWait = readLine(sock);
    sock.write(Buffer.alloc(227, 0xff));
    assert.equal(JSON.parse(await refusedWait).ok, false);
    assert.deepEqual([(await ask(live.statsPort, '/api/miner/Rig-A1')).json.refused, (await ask(live.statsPort, '/api/miner/Rig-A1')).json.accepted], [1, 1]);

    sock.destroy();
    await until('the rig to be seen gone', async () => (await ask(live.statsPort, '/api/miner/Rig-A1')).json.connected === false);
    const gone = (await ask(live.statsPort, '/api/miner/Rig-A1')).json;
    assert.deepEqual([gone.connections, gone.hashrate, gone.accepted], [0, 0, 1]);
  } finally {
    for (const s of socks) s.destroy();
    rmSync(dir, { recursive: true, force: true });
    await live.close();
  }
  // With no stats address given a pool has no such service.
  const plain = await startShearPool({ book: QR_REGTEST_NAME });
  try {
    assert.equal(plain.statsPort, null);
  } finally {
    await plain.close();
  }
});

test('the pool process takes its stats address from SHEAR_STATS, on this machine only', async () => {
  const { statsAddress } = await import('../src/main.js');
  assert.equal(statsAddress(''), null);
  assert.deepEqual(statsAddress('127.0.0.1:8088'), { host: '127.0.0.1', port: 8088 });
  assert.deepEqual(statsAddress('[::1]:8088'), { host: '::1', port: 8088 });
  for (const bad of ['0.0.0.0:8088', '[::]:8088', 'localhost:8088', '192.0.2.1:8088', '127.0.0.1', '127.0.0.1:0', ':8088', '8088']) {
    assert.throws(() => statsAddress(bad), (e) => e.code === 'stats_refused', bad);
  }
});
