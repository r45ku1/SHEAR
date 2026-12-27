// The pages against the pool's own stats service: each page's script (support/page_vm.mjs) sends
// its requests just as it makes them to a pool on the developer book. And the block the service
// opens by its height and id, however far down the chain it is (Owner ruling C-1244 card P6).
import test from 'node:test';
import assert from 'node:assert/strict';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { peerNode, closePeers, settled, newClock } from '../../crypto/qr_dev/peer_kit.js';
import { pageVm } from './support/page_vm.mjs';

test.afterEach(closePeers);

const repo = join(dirname(fileURLToPath(import.meta.url)), '../..');
const HTML = join(repo, 'pool/public/explorer.html');
// The page's real requests take real time: wait for what it paints.
async function painted(page, check, what) {
  const end = Date.now() + 10_000;
  for (;;) {
    await page.settle();
    if (check()) return;
    if (Date.now() > end) throw new Error(`not ${what} in time`);
    await new Promise((r) => setTimeout(r, 10));
  }
}

const rowsOf = (html) => [...html.matchAll(/<tr><td class="mono">([^<]*)<\/td>/g)].map((m) => m[1]);

test('the explorer page searches and opens blocks through the pool\'s own answers', async () => {
  const { startShearPool } = await import('../src/shear_boot.js');
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 6; i++) up.mine();
  const live = await startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port: up.port }, clock, stats: { host: '127.0.0.1', port: 0 } });
  try {
    await settled(() => live.node.height === 6, 'pool at its node\'s height');
    const id = (h) => live.node.at(h).id.toString('hex');
    const base = `http://127.0.0.1:${live.statsPort}`;
    const page = pageVm(HTML, { pathname: '/explorer.html', search: `?block=${id(2)}&height=2`, base });
    await painted(page, () => /^height {2}2\n/.test(page.byId('tx-cli').textContent), 'the block view of block 2');
    assert.match(page.byId('tx-cli').textContent, new RegExp(`\\nid {6}${id(2)}\\n`));

    const search = async (fields) => {
      for (const f of ['q-height', 'q-id', 'q-from', 'q-to']) page.byId(f).value = fields[f] ?? '';
      await page.ctx.runSearch();
      await painted(page, () => page.byId('tx-status').textContent !== '', 'a search answer');
      return rowsOf(page.body('#ex-txs tbody').innerHTML);
    };
    assert.deepEqual(await search({ 'q-height': '3' }), ['3']);
    assert.deepEqual(await search({ 'q-id': id(4) }), ['4']);
    assert.deepEqual(await search({ 'q-from': '2', 'q-to': '4' }), ['4', '3', '2']);
    assert.deepEqual(await search({ 'q-to': '1' }), ['1', '0']);
    assert.equal(page.byId('tx-status').textContent, '2 block(s) from 0 to 1');
    for (const a of page.asked) assert.doesNotMatch(a.query, /(^|&)_=/, `${a.path}?${a.query}`);
  } finally {
    await live.close();
  }
});

test('a block opens by its height and id at any height, and by its id among the recent ones', async () => {
  const { startShearPool } = await import('../src/shear_boot.js');
  const http = await import('../src/shear_http.js');
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 4; i++) up.mine();
  const live = await startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port: up.port }, clock, stats: { host: '127.0.0.1', port: 0 } });
  try {
    await settled(() => live.node.height === 4, 'pool at its node\'s height');
    const ask = async (path) => {
      const r = await fetch(`http://127.0.0.1:${live.statsPort}${path}`);
      return { status: r.status, json: await r.json() };
    };
    const at = (h) => ({ height: h, id: live.node.at(h).id.toString('hex'), time: Number(live.node.at(h).timeMs) });
    // Height and id: the block at that height is that block, or the answer is 404.
    assert.deepEqual((await ask(`/api/explorer/block?id=${at(1).id}&height=1`)).json, { ok: true, block: at(1) });
    assert.deepEqual((await ask(`/api/explorer/block?height=1&id=${at(1).id}`)).json, { ok: true, block: at(1) });
    const other = await ask(`/api/explorer/block?id=${at(2).id}&height=1`);
    assert.deepEqual([other.status, other.json], [404, { ok: false, reason: 'unknown_block' }]);
    const beyond = await ask(`/api/explorer/block?id=${at(2).id}&height=9`);
    assert.equal(beyond.status, 404);
    for (const bad of [`?id=${at(1).id}&height=01`, `?id=${at(1).id}&height=x`, '?height=1', `?id=${at(1).id}&height=1&x=1`]) {
      assert.equal((await ask(`/api/explorer/block${bad}`)).status, 400, bad);
    }
    // A range given by its end alone is the EXPLORER_RANGE_MAX heights up to it.
    assert.deepEqual((await ask('/api/explorer/search?to=2')).json, { ok: true, blocks: [at(2), at(1), at(0)] });
    assert.equal((await ask(`/api/explorer/search?to=${http.EXPLORER_RANGE_MAX + 5}`)).json.blocks.length, 5);
    assert.equal((await ask('/api/explorer/search?to=x')).status, 400);
  } finally {
    await live.close();
  }
});
