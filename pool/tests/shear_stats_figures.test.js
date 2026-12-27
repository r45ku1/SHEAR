// The pool-wide stats answer (GET /api/stats) also gives the figures a pool page shows (Owner
// ruling C-1182): the next block's target, the share floor, the pool's uptime and clock, and
// when it last found a block. Every one is read from the pool's node or its own counts, and a
// figure that is not known is null, never a number. No worker name is in the answer.
import test from 'node:test';
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
import { BLOCK_INTERVAL_MS, MIN_BITS, MAX_BITS } from '../../crypto/qr/difficulty.js';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { shareFloorTier } from '../../crypto/qr/share_dag.js';

const KEYS = [
  'accepted', 'bits', 'bitsPacked', 'blockBits', 'blocks', 'book', 'connections', 'feeBps', 'hashrate', 'hashrateBlocks', 'hashrateWindowMs', 'height', 'lastFoundAt', 'liveMinBits', 'maxBits',
  'miners', 'nodesOnline', 'ok', 'poolHashrate', 'poolNow', 'recentBlocks', 'refused', 'shareBits', 'since', 'stale', 'targetBlockIntervalMs', 'uptimeMs', 'workerCount',
];

async function until(cond, ms = 60_000) {
  const from = Date.now();
  while (!cond()) {
    if (Date.now() - from > ms) throw new Error('waited_too_long');
    await new Promise((r) => setTimeout(r, 20));
  }
}

test('the pool-wide answer gives the chain and clock figures of a live pool, and names no worker', async () => {
  const { poolMiner, dialPool } = await import('../../sheark-miner/quill/pool.js');
  const { startShearPool } = await import('../src/shear_boot.js');
  const { STATS_MINUTE_MS } = await import('../src/shear_stats.js');
  const live = await startShearPool({ book: QR_REGTEST_NAME, stats: { host: '127.0.0.1', port: 0 } });
  const read = async () => {
    const res = await fetch(`http://127.0.0.1:${live.statsPort}/api/stats`);
    const text = await res.text();
    return { text, json: JSON.parse(text) };
  };
  const miner = poolMiner({
    dial: () => dialPool({ host: '127.0.0.1', port: live.port, worker: 'Rig_Seven-07', book: live.book }),
    claimKey: randomBytes(48),
    keep: () => true,
    hashBatch: async () => [],
  });
  try {
    const before = Date.now();
    const first = (await read()).json;
    assert.deepEqual(Object.keys(first).sort(), KEYS);
    const packed = live.node.dag.bitsRule(live.node.dag.tip, live.node.dag.tip.timeMs + 1n);
    assert.equal(first.bitsPacked, packed);
    assert.equal(first.bits, packed / 65536);
    assert.equal(first.blockBits, first.bits);
    assert.equal(first.shareBits, shareFloorTier(packed));
    assert.equal(first.liveMinBits, MIN_BITS / 65536);
    assert.equal(first.maxBits, MAX_BITS / 65536);
    assert.ok(first.liveMinBits <= first.bits && first.bits <= first.maxBits);
    assert.equal(first.targetBlockIntervalMs, Number(BLOCK_INTERVAL_MS));
    assert.equal(first.targetBlockIntervalMs, 90_000);
    // The fee the pool takes, in basis points: this pool opened none.
    assert.equal(first.feeBps, 0);
    assert.ok(first.poolNow >= before && first.poolNow <= Date.now());
    assert.equal(first.uptimeMs, first.poolNow - first.since);
    assert.ok(first.uptimeMs >= 0);
    // No block found yet: no time is given for one.
    assert.equal(first.lastFoundAt, null);
    assert.equal(first.workerCount, 0);
    miner.start();
    await until(() => live.stats.pool().blocks >= 1);
    await miner.stop();
    const { json: after, text } = await read();
    // Given to the minute: no earlier than the minute the read began in.
    assert.ok(after.lastFoundAt >= Math.floor(before / STATS_MINUTE_MS) * STATS_MINUTE_MS && after.lastFoundAt <= after.poolNow);
    assert.equal(after.workerCount, after.connections);
    assert.equal(after.blocks, live.stats.pool().blocks);
    assert.equal(after.height, live.node.height);
    assert.equal(after.bitsPacked, live.node.dag.bitsRule(live.node.dag.tip, live.node.dag.tip.timeMs + 1n));
    // The pool as a whole names no worker.
    assert.ok(!text.includes('Rig_Seven-07'));
    assert.ok(!text.includes('claim') && !text.includes('worker"'));
    assert.ok(!('workers' in after));
  } finally {
    await miner.stop();
    await live.close();
  }
});

test('a figure the pool cannot read from its node is null, never a number', async () => {
  const { openShearStats } = await import('../src/shear_stats.js');
  const { startStatsHttp } = await import('../src/shear_http.js');
  const live = await startStatsHttp({ stats: openShearStats(), node: { height: 7 }, book: QR_REGTEST_NAME });
  try {
    const got = await (await fetch(`http://127.0.0.1:${live.port}/api/stats`)).json();
    assert.deepEqual(Object.keys(got).sort(), KEYS);
    assert.deepEqual([got.bits, got.bitsPacked, got.blockBits, got.shareBits, got.lastFoundAt], [null, null, null, null, null]);
    assert.equal(got.height, 7);
  } finally {
    await live.close();
  }
});
