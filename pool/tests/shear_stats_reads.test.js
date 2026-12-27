// What the chain answers of the stats service cost: /api/stats and the circulation answer read
// the chain once for each state of the chain and of the replay, however many ask.
import test from 'node:test';
import assert from 'node:assert/strict';
import { peerNode, closePeers, newClock } from '../../crypto/qr_dev/peer_kit.js';

test.afterEach(async () => {
  await closePeers();
});

// A chain of `tip` blocks whose every head read is counted.
function chain(tip) {
  const head = (h) => ({ id: Buffer.alloc(48, h % 256), timeMs: BigInt(1_797_811_200_000 + h * 90_000), work: BigInt(h) * 1000n });
  const view = {
    reads: 0,
    height: tip,
    index: new Map(),
    genesis: { timeMs: 1_797_811_200_000n },
    get work() { return BigInt(view.height) * 1000n; },
    get tip() { return head(view.height); },
    at(h) {
      view.reads += 1;
      return head(h);
    },
    store: { head(h) { view.reads += 1; return head(h); } },
    mempool: { size: 0 },
  };
  return view;
}

test('/api/stats reads the chain once for each tip, however many ask', async () => {
  const { startStatsHttp } = await import('../src/shear_http.js');
  const rows = Array.from({ length: 10 }, (_, i) => ({ id: Buffer.alloc(48, (400 + i) % 256).toString('hex'), height: 400 + i, foundAt: 0, foundInMs: 0 }));
  const stats = { pool: () => ({ ok: true, recentBlocks: rows, hashrate: 0 }), miner: () => null };
  const node = chain(500);
  const http = await startStatsHttp({ stats, node, port: 0 });
  try {
    const get = async () => (await fetch(`http://127.0.0.1:${http.port}/api/stats`)).json();
    const first = await get();
    const once = node.reads;
    assert.ok(once > 0, 'the first answer reads the chain');
    for (let i = 0; i < 40; i++) assert.deepEqual(await get(), first);
    assert.equal(node.reads, once, `40 more answers on one tip read the chain ${node.reads - once} times`);
    // A new tip is read again, once.
    node.height = 501;
    const next = await get();
    assert.equal(next.height, 501);
    const twice = node.reads;
    assert.ok(twice > once);
    for (let i = 0; i < 10; i++) await get();
    assert.equal(node.reads, twice);
  } finally {
    await http.close();
  }
});

test('the circulation answer reads the chain once for each state of the chain and the replay, after a deep reorg too', async () => {
  const { openShearSupply } = await import('../src/shear_supply.js');
  const up = await peerNode(newClock());
  for (let i = 0; i < 20; i++) up.mine();
  const { node } = up;
  let reads = 0;
  // After `reorg`, every block from 3 up is another block than the one replayed (the block
  // below's bytes stand in), so no result the replay holds is on the chain.
  let reorg = false;
  const moved = (h) => (reorg && h >= 3 ? h - 1 : h);
  const view = {
    network: node.network,
    block: (h) => node.block(moved(h)),
    at: (h) => {
      reads += 1;
      return node.at(moved(h));
    },
    get height() { return 20; },
    get tip() { return node.tip; },
    ledger: node.ledger,
  };
  const supply = openShearSupply({ node: view, start: false, sliceMs: 0 });
  try {
    for (let i = 0; i < 20; i++) await supply.tick();
    assert.equal(supply.read().height, 20);
    reorg = true;
    // One tick: the replay goes again from genesis, and the answer looks through what it holds.
    await supply.tick();
    const first = supply.read();
    const once = reads;
    for (let i = 0; i < 50; i++) assert.deepEqual(supply.read(), first);
    assert.equal(reads, once, `50 more answers on one state read the chain ${reads - once} times`);
    // The replay moves on: read again.
    await supply.tick();
    supply.read();
    assert.ok(reads > once);
  } finally {
    supply.close();
  }
});
