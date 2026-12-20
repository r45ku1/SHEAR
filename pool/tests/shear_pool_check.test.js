// The pool says which host it is (C-1146). A wallet's "My pool -> Check" posts to
// /api/mineview/challenge and takes the pool only when the answer names the host the user set
// (wallet/lib/pool_self_check.dart: `ok` true and `poolHost` equal to that host; `poolFee` is
// shown beside it). What is proved: a pool given its public host answers that post with the
// host and its fee and nothing else; it reads nothing of the request; a pool given no host
// has no such path; and the host comes from SHEAR_POOL_HOST, a plain host name only.
import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';

const CHECK = '/api/mineview/challenge';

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
    req.setTimeout(8000, () => req.destroy(new Error('check_timeout')));
    if (body !== null) req.write(body);
    req.end();
  });
}

test('a pool given its public host answers the wallet check with that host and its fee, and reads nothing of the request', async () => {
  const { openShearStats } = await import('../src/shear_stats.js');
  const { startStatsHttp } = await import('../src/shear_http.js');
  const stats = openShearStats();
  const node = { height: 7 };
  const live = await startStatsHttp({ stats, node, book: QR_REGTEST_NAME, publicHost: 'pool.example.org', feeBps: 0 });
  try {
    // What the wallet sends: one random tag that names no miner.
    const got = await ask(live.port, CHECK, { method: 'POST', headers: { 'content-type': 'application/json' }, body: '{"tag":"m0a1b2c3d"}' });
    assert.equal(got.status, 200);
    assert.match(got.headers['content-type'], /^application\/json/);
    assert.equal(got.headers['cache-control'], 'no-store');
    assert.deepEqual(got.json, { ok: true, poolHost: 'pool.example.org', poolFee: '0%' });

    // Nothing of the request is read: any body, or none, gets the same answer, and the tag
    // becomes no miner of the pool's.
    for (const body of [null, '', 'not json', '{"tag":"Rig_One-01","accepted":9}', 'x'.repeat(4096)]) {
      const r = await ask(live.port, CHECK, { method: 'POST', body, headers: { 'x-real-ip': '203.0.113.9', cookie: 'a=b' } });
      assert.equal(r.status, 200, String(body).slice(0, 20));
      assert.deepEqual(r.json, got.json);
      assert.equal(r.text.includes('203.0.113.9'), false);
    }
    assert.equal(stats.miner('m0a1b2c3d'), null);
    assert.equal(stats.miner('Rig_One-01'), null);
    assert.equal(stats.pool().miners, 0);

    // That path takes a POST and nothing else; the read-only paths still take a GET only.
    for (const method of ['GET', 'PUT', 'DELETE', 'HEAD', 'OPTIONS']) {
      const r = await ask(live.port, CHECK, { method });
      assert.equal(r.status, 405, method);
      assert.equal(r.headers.allow, 'POST');
    }
    for (const path of ['/api/stats', '/api/miner/Rig_One-01', '/', '/api/mineview/session', '/api/mineview/stats', '/api/mineview/revoke', `${CHECK}/`]) {
      const r = await ask(live.port, path, { method: 'POST', body: '{}' });
      assert.equal(r.status, 405, path);
      assert.equal(r.headers.allow, 'GET');
    }
    const all = await ask(live.port, '/api/stats');
    assert.equal(all.status, 200);
    assert.equal(all.text.includes('pool.example.org'), false);
  } finally {
    await live.close();
  }
});

test('the fee a pool states is the fee it opened, and a pool given no host has no check path', async () => {
  const { openShearStats } = await import('../src/shear_stats.js');
  const { startStatsHttp } = await import('../src/shear_http.js');
  const stats = openShearStats();
  const node = { height: 1 };
  for (const [feeBps, text] of [[0, '0%'], [50, '0.5%'], [100, '1%'], [150, '1.5%'], [200, '2%']]) {
    const live = await startStatsHttp({ stats, node, publicHost: 'pool.example.org:8443', feeBps });
    try {
      const r = await ask(live.port, CHECK, { method: 'POST', body: '{"tag":"m00000000"}' });
      assert.deepEqual(r.json, { ok: true, poolHost: 'pool.example.org:8443', poolFee: text }, text);
    } finally {
      await live.close();
    }
  }
  const plain = await startStatsHttp({ stats, node });
  try {
    const r = await ask(plain.port, CHECK, { method: 'POST', body: '{"tag":"m00000000"}' });
    assert.equal(r.status, 405);
    assert.equal(r.headers.allow, 'GET');
    const g = await ask(plain.port, CHECK);
    assert.equal(g.status, 404);
    assert.deepEqual(g.json, { ok: false, reason: 'not_found' });
  } finally {
    await plain.close();
  }
  // A host that is no plain host name, or a fee the pool cannot open, starts nothing.
  for (const publicHost of ['', 'Pool.Example.org', 'https://pool.example.org', 'pool.example.org/', 'pool example', 'a@b', 7]) {
    assert.throws(() => startStatsHttp({ stats, node, publicHost }), (e) => e.code === 'pool_host_refused', String(publicHost));
  }
  for (const feeBps of [-1, 25, 250, 1.5, '50']) {
    assert.throws(() => startStatsHttp({ stats, node, publicHost: 'pool.example.org', feeBps }), (e) => e.code === 'pool_host_refused', String(feeBps));
  }
});

test('the pool process takes its public host from SHEAR_POOL_HOST, a plain host name only', async () => {
  const { poolHostName } = await import('../src/main.js');
  assert.equal(poolHostName(''), null);
  assert.equal(poolHostName('pool.example.org'), 'pool.example.org');
  assert.equal(poolHostName('pool.example.org:8443'), 'pool.example.org:8443');
  for (const bad of ['Pool.Example.org', 'https://pool.example.org', 'pool.example.org/', 'pool.example.org:0', 'pool.example.org:70000', 'a b', '.org', 'a..b', '-a.org']) {
    assert.throws(() => poolHostName(bad), (e) => e.code === 'pool_host_refused', bad);
  }
});
