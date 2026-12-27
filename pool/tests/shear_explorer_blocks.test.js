// The explorer's block answers (shear_http.js; Owner ruling C-1244 card P6): public facts of
// the blocks of the pool's node's chain, a block's height, id and time and nothing else.
// /api/explorer/recent gives the newest; /api/explorer/search finds one by height or id, or a
// range of heights, no longer than a set number; /api/explorer/block gives one by its id. A
// query that is no such question is refused with its reason.
import test from 'node:test';
import assert from 'node:assert/strict';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { peerNode, closePeers, settled, newClock } from '../../crypto/qr_dev/peer_kit.js';

test.afterEach(closePeers);

test('the pool answers block-only questions of its node\'s chain', async () => {
  const { startShearPool } = await import('../src/shear_boot.js');
  const http = await import('../src/shear_http.js');
  assert.ok(Number.isInteger(http.EXPLORER_RECENT) && http.EXPLORER_RECENT >= 1, 'EXPLORER_RECENT');
  assert.ok(Number.isInteger(http.EXPLORER_RANGE_MAX) && http.EXPLORER_RANGE_MAX >= 1, 'EXPLORER_RANGE_MAX');
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 6; i++) up.mine();
  const live = await startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port: up.port }, clock, stats: { host: '127.0.0.1', port: 0 } });
  try {
    await settled(() => live.node.height === 6, 'pool at its node\'s height');
    const ask = async (path) => {
      const r = await fetch(`http://127.0.0.1:${live.statsPort}${path}`);
      return { status: r.status, json: await r.json() };
    };
    const at = (h) => {
      const b = live.node.at(h);
      return { height: h, id: b.id.toString('hex'), time: Number(b.timeMs) };
    };
    const recent = await ask('/api/explorer/recent');
    assert.equal(recent.status, 200);
    const want = [];
    for (let h = 6; h >= 0 && want.length < http.EXPLORER_RECENT; h--) want.push(at(h));
    assert.deepEqual(recent.json, { ok: true, blocks: want });

    assert.deepEqual((await ask('/api/explorer/search?height=3')).json, { ok: true, blocks: [at(3)] });
    assert.deepEqual((await ask(`/api/explorer/search?id=${at(4).id}`)).json, { ok: true, blocks: [at(4)] });
    assert.deepEqual((await ask('/api/explorer/search?from=2&to=4')).json, { ok: true, blocks: [at(4), at(3), at(2)] });
    assert.deepEqual((await ask('/api/explorer/search?from=5')).json, { ok: true, blocks: [at(6), at(5)] });
    assert.deepEqual((await ask('/api/explorer/search?height=99')).json, { ok: true, blocks: [] });
    assert.deepEqual((await ask(`/api/explorer/search?id=${'ee'.repeat(48)}`)).json, { ok: true, blocks: [] });
    for (const bad of ['', '?height=x', '?height=-1', '?height=01', '?id=zz', '?from=4&to=2', `?from=0&to=${http.EXPLORER_RANGE_MAX}`, '?height=1&id=ab', '?other=1', '?height=1&height=2']) {
      const got = await ask(`/api/explorer/search${bad}`);
      assert.equal(got.status, 400, bad);
      assert.equal(got.json.ok, false, bad);
    }

    assert.deepEqual((await ask(`/api/explorer/block?id=${at(5).id}`)).json, { ok: true, block: at(5) });
    const unknown = await ask(`/api/explorer/block?id=${'ee'.repeat(48)}`);
    assert.deepEqual([unknown.status, unknown.json], [404, { ok: false, reason: 'unknown_block' }]);
    assert.equal((await ask('/api/explorer/block?id=zz')).status, 400);
  } finally {
    await live.close();
  }
});
