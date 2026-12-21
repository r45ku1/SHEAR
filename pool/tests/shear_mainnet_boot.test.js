// The mainnet pool: it opens mainnet's pinned genesis (an empty ledger, no pay code), stands
// behind the Sentinel node it is given, and is the pool a start with no network named gives
// (Owner rulings D1 and D4). It takes no start of its own: mainnet has one genesis.
import test from 'node:test';
import assert from 'node:assert/strict';
import { QR_NETWORKS, pinnedGenesis, pinnedCheckpoint } from '../../crypto/qr/params.js';
import { RESERVE_MAINNET } from '../../crypto/qr/reserve.js';
import { hashBackendName, setHashBackend } from '../../crypto/shear_hash.js';
import { startShearPool } from '../src/shear_boot.js';
import { DEFAULT_BOOK } from '../src/main.js';

// No node listens here: the pool dials it and keeps dialling. A start does not wait for it.
const sentinel = { host: '127.0.0.1', port: 1 };

test('the mainnet pool opens the pinned genesis on an empty ledger, behind its Sentinel node', async () => {
  const pin = pinnedGenesis('mainnet');
  setHashBackend('interpreter');
  const live = await startShearPool({ book: QR_NETWORKS.mainnet.name, sentinel });
  try {
    assert.equal(live.book, 'shear-mainnet-q1');
    assert.ok(live.node.genesis.id.equals(pin.id));
    assert.equal(live.node.genesis.timeMs, 1797811200000n);
    assert.equal(live.node.genesis.bits, 0x00110000);
    assert.ok(live.node.network.book.equals(pin.book));
    assert.equal(live.node.network.name, 'shear-mainnet-q1');
    assert.equal(live.node.network.genesisNote, null);
    assert.equal(live.node.network.genesisPay, null);
    assert.equal(live.node.network.reserve, RESERVE_MAINNET);
    assert.equal(live.node.ledger.tree.size, 0);
    assert.equal(live.node.height, 0);
    // The pool's node holds the mainnet pin, and the floor for a body without its proofs is the
    // network's, 1,001 blocks at the genesis bits (Owner card D1, option A).
    const cp = pinnedCheckpoint('mainnet');
    assert.equal(live.node.checkpoint.height, cp.height);
    assert.ok(live.node.checkpoint.id.equals(cp.id));
    assert.equal(live.node.checkpoint.work, cp.work);
    assert.equal(live.node.minPrunedWork, 131_203_072n);
    // The node it would follow is not there, so it gives no work: the pool is not consensus.
    assert.equal(live.ready(), false);
    assert.equal(hashBackendName(), 'jit');
  } finally {
    await live.close();
  }
});

test('the mainnet pool without a Sentinel node does not start', async () => {
  await assert.rejects(() => startShearPool({ book: QR_NETWORKS.mainnet.name }), (e) => e.code === 'book_unready');
});

test('the mainnet pool takes no genesis of its own', async () => {
  await assert.rejects(() => startShearPool({ book: QR_NETWORKS.mainnet.name, genesis: '2026-12-21T00:00:00Z', sentinel }), (e) => e.code === 'book_unready');
  await assert.rejects(() => startShearPool({ book: QR_NETWORKS.mainnet.name, genesisPay: 'she1x', sentinel }), (e) => e.code === 'book_unready');
});

test('a pool started with no network named is the mainnet pool', () => {
  assert.equal(DEFAULT_BOOK, 'shear-mainnet-q1');
});
