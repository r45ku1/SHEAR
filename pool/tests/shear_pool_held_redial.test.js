// A pool whose link to its Sentinel node goes, and that dials it again without starting again,
// holds on the new link what the node was told while no block named it (Owner rule: every
// transaction reaches the pools before its first confirmation, on a new or a dialled-again
// link). The transactions go into the Sentinel node's mempool alone (the node-level call
// tells no peer), so only the pool's asking on the new link can bring them.
import test from 'node:test';
import assert from 'node:assert/strict';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { itemDigest } from '../../crypto/qr/block.js';
import { honestQClaim } from '../../crypto/qr/dev_kit.js';
import { peerNode, closePeers, settled, newClock } from '../../crypto/qr_dev/peer_kit.js';

test.after(closePeers);

const digestOf = (x, tx) => itemDigest(tx, x.node.ledger.book).toString('hex');

async function mempoolOf(live) {
  const res = await fetch(`http://127.0.0.1:${live.statsPort}/api/mempool`);
  return res.json();
}

test('a pool whose link to its Sentinel node goes and is dialled again holds the spend and the claim the node holds, before any block, and asks for each once', async () => {
  const { startShearPool } = await import('../src/shear_boot.js');
  const clock = newClock();
  const up = await peerNode(clock);
  const [coin] = up.fund(1);
  while (up.miner.credits.length < 1) up.miner.mine({ pool: true });
  up.miner.settle();
  const claim = honestQClaim({ ledger: up.node.ledger, shares: up.miner.credits.splice(0, 1), addr: up.keys.address(0).addr, fee: 1n }).tx;
  const spend = up.spend(coin);
  let live = null;
  try {
    live = await startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port: up.port }, clock, stats: { host: '127.0.0.1', port: 0 } });
    await settled(() => up.peers.list().length === 1 && live.node.height === up.node.height, 'the pool linked and level');
    await new Promise((r) => { setTimeout(r, 300); });
    assert.equal((await mempoolOf(live)).pending, 0);
    const height = up.node.height;
    // Told the Sentinel node alone, after the pool's link asked: the pool does not hold them.
    for (const tx of [spend, claim]) assert.deepEqual(up.node.submitTx(tx), { ok: true });
    await new Promise((r) => { setTimeout(r, 300); });
    assert.equal((await mempoolOf(live)).pending, 0, 'nothing on the open link brings them');
    // The link goes; the pool dials again (it is not started again).
    const [{ key }] = up.peers.list();
    up.peers.disconnect(key);
    const from = Date.now();
    while ((await mempoolOf(live)).pending !== 2) {
      if (Date.now() - from > 20_000) throw new Error(`pending ${(await mempoolOf(live)).pending} at the pool after its link was dialled again`);
      await new Promise((r) => { setTimeout(r, 20); });
    }
    assert.deepEqual(live.node.mempool.entries.map((e) => e.id).sort(), [spend, claim].map((tx) => digestOf(up, tx)).sort());
    assert.deepEqual(await mempoolOf(live), { ok: true, pending: 2, tip: height, nodesOnline: 1 });
    assert.equal(up.node.height, height, 'no block was made');
    assert.deepEqual(up.faults(), []);
  } finally {
    if (live !== null) await live.close();
  }
});
