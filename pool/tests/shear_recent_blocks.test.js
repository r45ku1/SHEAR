// The last blocks this pool found, in the pool-wide stats answer (Owner GO C-1190): up to ten,
// the highest first, each with its id, its height, when the pool found it, how long after the
// pool's block before it, and whether it is confirmed. Nothing in a row says who found it: no
// worker name, no claim key, no tag and no connection.
import test from 'node:test';
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { encodeClaimTag } from '../../crypto/qr/claim_tag_text.js';

async function until(cond, ms = 120_000) {
  const from = Date.now();
  while (!cond()) {
    if (Date.now() - from > ms) throw new Error('waited_too_long');
    await new Promise((r) => setTimeout(r, 20));
  }
}
const id = (n) => n.toString(16).padStart(2, '0').repeat(48);

test('the pool keeps the last ten blocks it found, the highest first, with the time between them and no name', async () => {
  const { openShearStats, STATS_RECENT_BLOCKS } = await import('../src/shear_stats.js');
  assert.equal(STATS_RECENT_BLOCKS, 10);
  let at = 1_000_000;
  const stats = openShearStats({ now: () => at });
  assert.deepEqual(stats.pool().recentBlocks, []);
  const a = stats.login('Rig_Seven-07');
  const b = stats.login('other-rig');
  at += 61_000;
  a.share({ ok: true, block: true, blockId: id(5), blockHeight: 5 }, 8n);
  at += 183_000;
  b.share({ ok: true, block: true, blockId: id(6), blockHeight: 6 }, 8n);
  // The pool is read as it stood when the minute began: what changed in one is seen in the next.
  at += 60_000;
  // Each find is given to the minute (1_061_000 and 1_244_000 found), and the time between
  // them is whole minutes. The first block since the pool started has no block before it to
  // time from: null, not 0.
  assert.deepEqual(stats.pool().recentBlocks, [
    { id: id(6), height: 6, foundAt: 1_200_000, foundInMs: 180_000 },
    { id: id(5), height: 5, foundAt: 1_020_000, foundInMs: null },
  ]);
  // A share that is no block, a refused one, and a block told without its id or height add no row.
  a.share({ ok: true }, 8n);
  a.share({ ok: false, reason: 'low_work' });
  a.share({ ok: true, block: true }, 8n);
  a.share({ ok: true, block: true, blockId: 'zz', blockHeight: 7 }, 8n);
  a.share({ ok: true, block: true, blockId: id(7), blockHeight: -1 }, 8n);
  at += 60_000;
  assert.equal(stats.pool().recentBlocks.length, 2);
  assert.equal(stats.pool().blocks, 5);
  for (let h = 10; h < 22; h++) {
    at += 120_000;
    a.share({ ok: true, block: true, blockId: id(h), blockHeight: h }, 8n);
  }
  at += 60_000;
  const rows = stats.pool().recentBlocks;
  assert.deepEqual(rows.map((r) => r.height), [21, 20, 19, 18, 17, 16, 15, 14, 13, 12]);
  assert.ok(rows.every((r) => r.foundInMs === 120_000));
  for (const r of rows) assert.deepEqual(Object.keys(r), ['id', 'height', 'foundAt', 'foundInMs']);
  // A row is a copy: what a reader does to it is not in the next answer.
  rows[0].height = 0;
  assert.equal(stats.pool().recentBlocks[0].height, 21);
  // The list of the pool's blocks names no miner (its connected miners are listed apart).
  const text = JSON.stringify(stats.pool().recentBlocks);
  assert.ok(!text.includes('Rig_Seven') && !text.includes('other-rig'));
});

test('a row is confirmed at nine blocks, pending before, and gone when the chain no longer holds the block', async () => {
  const { recentBlocksOf, CONFIRMED_BLOCKS } = await import('../src/shear_http.js');
  assert.equal(CONFIRMED_BLOCKS, 9);
  const chain = new Map([[12, id(12)], [13, id(13)], [20, id(20)]]);
  const node = { height: 20, store: { head: (h) => { if (!chain.has(h)) throw new Error('qr_store_height'); return { id: Buffer.from(chain.get(h), 'hex') }; } } };
  const row = (h, hexId = id(h)) => ({ id: hexId, height: h, foundAt: 1_000 + h, foundInMs: null });
  // Height 12 at tip 20 is the ninth block counting itself; height 13 is the eighth.
  assert.deepEqual(recentBlocksOf(node, [row(20), row(13), row(12)]), [
    { ...row(20), status: 'pending' }, { ...row(13), status: 'pending' }, { ...row(12), status: 'confirmed' },
  ]);
  for (const r of recentBlocksOf(node, [row(20)])) assert.deepEqual(Object.keys(r), ['id', 'height', 'foundAt', 'foundInMs', 'status']);
  // Another block stands at that height now (a reorg): the pool's block is not on the chain, and is not shown.
  assert.deepEqual(recentBlocksOf(node, [row(20), row(13, id(99))]).map((r) => r.height), [20]);
  // Above the node's tip (the chain went back): not shown either.
  assert.deepEqual(recentBlocksOf({ ...node, height: 15 }, [row(20), row(12)]).map((r) => [r.height, r.status]), [[12, 'pending']]);
  // A block that cannot be read is not called confirmed.
  const blind = { height: 40, store: { head: () => { throw new Error('EIO'); } } };
  assert.deepEqual(recentBlocksOf(blind, [row(12)]), [{ ...row(12), status: 'pending' }]);
  assert.deepEqual(recentBlocksOf(node, []), []);
});

test('GET /api/stats lists the blocks a live pool found, each the chain\'s own block, and names no miner', async () => {
  const { poolMiner, dialPool } = await import('../../sheark-miner/quill/pool.js');
  const { startShearPool } = await import('../src/shear_boot.js');
  const { STATS_MINUTE_MS } = await import('../src/shear_stats.js');
  const live = await startShearPool({ book: QR_REGTEST_NAME, stats: { host: '127.0.0.1', port: 0 } });
  const read = async () => {
    const res = await fetch(`http://127.0.0.1:${live.statsPort}/api/stats`);
    const text = await res.text();
    return { text, json: JSON.parse(text) };
  };
  const claimKey = randomBytes(48);
  const miner = poolMiner({
    dial: () => dialPool({ host: '127.0.0.1', port: live.port, worker: 'Rig_Seven-07', book: live.book }),
    claimKey,
    keep: () => true,
    hashBatch: async () => [],
  });
  try {
    assert.deepEqual((await read()).json.recentBlocks, []);
    miner.start();
    await until(() => live.stats.pool().blocks >= 12);
    await miner.stop();
    const { text, json } = await read();
    const rows = json.recentBlocks;
    assert.equal(rows.length, 10);
    for (let i = 0; i < rows.length; i++) {
      const r = rows[i];
      assert.deepEqual(Object.keys(r), ['id', 'height', 'foundAt', 'foundInMs', 'status']);
      // The chain's own block at that height.
      assert.equal(r.id, live.node.block(r.height).id.toString('hex'));
      assert.match(r.id, /^[0-9a-f]{96}$/);
      assert.equal(r.status, live.node.height - r.height + 1 >= 9 ? 'confirmed' : 'pending');
      if (i > 0) {
        assert.ok(r.height < rows[i - 1].height);
        assert.equal(rows[i - 1].foundInMs, rows[i - 1].foundAt - r.foundAt);
      }
      // Given to the minute: no later than now, and no earlier than the minute the pool began.
      assert.ok(r.foundAt <= json.poolNow && r.foundAt >= Math.floor(json.since / STATS_MINUTE_MS) * STATS_MINUTE_MS);
      assert.equal(r.foundAt % STATS_MINUTE_MS, 0);
    }
    assert.equal(rows[0].foundAt, json.lastFoundAt);
    assert.ok(rows.some((r) => r.status === 'confirmed') && rows.some((r) => r.status === 'pending'));
    // Nothing of the miner: not its worker name, its claim key in either form, or the word for one.
    const blocksText = JSON.stringify(json.recentBlocks);
    for (const no of ['Rig_Seven', claimKey.toString('hex'), encodeClaimTag(claimKey), 'finder', 'worker"', 'tag', 'claim']) assert.ok(!blocksText.includes(no), no);
    for (const no of [claimKey.toString('hex'), encodeClaimTag(claimKey), 'finder', 'worker"', 'claim']) assert.ok(!text.includes(no), no);
    assert.ok(!text.includes('Rig_Seven'));
  } finally {
    await miner.stop();
    await live.close();
  }
});
