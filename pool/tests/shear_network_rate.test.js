// The `hashrate` of GET /api/stats is the network's (COS-88): the work of the chain's last 144
// blocks, or of every block while the chain has fewer, over the time those blocks took (from
// the block before the first of them, or genesis, to the tip). It is read from the chain, so
// it does not fall to nothing when no share has come for a while, and it is the same whoever
// found the blocks. What the pool's own rigs gave in the last ten minutes is `poolHashrate`.
// A chain with no block has no figure: null.
import test from 'node:test';
import assert from 'node:assert/strict';

// A chain as the reckoning reads it: block i (height i + 1) at blocks[i].timeMs with its work.
function chainOf(genesisMs, blocks) {
  const cum = [];
  let sum = 0n;
  for (const b of blocks) cum.push(sum += b.work);
  const reads = { at: 0, head: 0 };
  const node = {
    blocks,
    reads,
    genesis: { timeMs: BigInt(genesisMs) },
    get height() { return node.blocks.length; },
    get work() { return node.blocks.length === 0 ? 0n : cum[node.blocks.length - 1]; },
    get tip() { return node.blocks.length === 0 ? node.genesis : { timeMs: BigInt(node.blocks[node.blocks.length - 1].timeMs) }; },
    at(h) {
      reads.at += 1;
      if (h < 1 || h > node.blocks.length) throw new Error('qr_node_height');
      return { timeMs: BigInt(node.blocks[h - 1].timeMs) };
    },
    store: {
      head(h) {
        reads.head += 1;
        if (h < 1 || h > node.blocks.length) throw new Error('qr_store_height');
        return { work: cum[h - 1] };
      },
    },
    push(b) {
      node.blocks.push(b);
      cum.push((cum.length ? cum[cum.length - 1] : 0n) + b.work);
    },
  };
  return node;
}

test('a chain of 144 blocks or fewer is averaged over every block, from genesis to the tip', async () => {
  const { networkRate, NETWORK_RATE_BLOCKS } = await import('../src/shear_http.js');
  assert.equal(NETWORK_RATE_BLOCKS, 144);
  const born = 1_800_000_000_000;
  const node = chainOf(born, []);
  // No block yet: no figure, and not a nought.
  assert.deepEqual(networkRate(node), { hashrate: null, windowMs: null, blocks: null });
  // Ten blocks of 9,000 hashes, 90 seconds apart: 100 hashes a second.
  for (let i = 1; i <= 10; i++) node.push({ timeMs: born + i * 90_000, work: 9000n });
  assert.deepEqual(networkRate(node), { hashrate: 100, windowMs: 900_000, blocks: 10 });
  // The figure is the chain's: it is the same however long ago the tip was found.
  assert.deepEqual(networkRate(node), { hashrate: 100, windowMs: 900_000, blocks: 10 });
  // A slow block of more work moves it.
  node.push({ timeMs: born + 900_000 + 300_000, work: 30_000n });
  assert.deepEqual(networkRate(node), { hashrate: 100, windowMs: 1_200_000, blocks: 11 });
  // Exactly 144 blocks: still from genesis.
  while (node.height < 144) node.push({ timeMs: Number(node.tip.timeMs) + 90_000, work: 9000n });
  const all = networkRate(node);
  assert.equal(all.blocks, 144);
  assert.equal(all.windowMs, Number(node.tip.timeMs) - born);
  assert.equal(all.hashrate, (Number(node.work) * 1000) / all.windowMs);
});

test('a longer chain is averaged over its last 144 blocks alone', async () => {
  const { networkRate } = await import('../src/shear_http.js');
  const born = 1_800_000_000_000;
  // 300 blocks, 90 seconds apart: the first 200 of 1,000 hashes, then 100 of 5,000.
  const node = chainOf(born, []);
  for (let h = 1; h <= 300; h++) node.push({ timeMs: born + h * 90_000, work: h <= 200 ? 1000n : 5000n });
  // Blocks 157..300: 44 of the old and 100 of the new, over the 144 gaps from block 156.
  const work = 44 * 1000 + 100 * 5000;
  assert.deepEqual(networkRate(node), { hashrate: (work * 1000) / (144 * 90_000), windowMs: 144 * 90_000, blocks: 144 });
  // Two reads of the chain, not a walk over it.
  assert.deepEqual(node.reads, { at: 1, head: 1 });
  // The next block moves the span on by one: block 157 leaves it.
  node.push({ timeMs: born + 300 * 90_000 + 30_000, work: 5000n });
  assert.deepEqual(networkRate(node), { hashrate: ((work - 1000 + 5000) * 1000) / (143 * 90_000 + 30_000), windowMs: 143 * 90_000 + 30_000, blocks: 144 });
  // A node that cannot be read gives no figure.
  node.at = () => { throw new Error('qr_store'); };
  assert.deepEqual(networkRate(node), { hashrate: null, windowMs: null, blocks: null });
});
