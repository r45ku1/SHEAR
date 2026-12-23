// R150 (a withdrawal does not name its lock), on the QUILL rules (C-927), through QNode.submitTx,
// QNode.acceptBlock and QNode.serve on a developer node. A withdrawal spends its lock's leaf by a
// nullifier only the holder can make, against a root of the whole lock tree: what it shows is
// that root, the nullifier, its unit, the note it makes and the levy. Nothing in it is the lock's
// commitment, its leaf, a value public at the lock (such as the slot's rho, worked from the lock
// transaction's own nullifiers) or the lock transaction's digest; two withdrawals of two locks
// of one lock transaction share nothing but the root and the unit (whitepaper section 10).
import test from 'node:test';
import assert from 'node:assert/strict';
import { RESERVE_LOCK_UNITS } from './qr/params.js';
import { lockOutputRho, lockTxDigest } from './qr/lock.js';
import { firstLockLeaf } from './qr/reserve_tx.js';
import { shareTopTier } from './qr/share_dag.js';
import { blockBody, tierRoots } from './qr/block.js';
import {
  walletKeys, devNode, honestNodeMiner, honestNodeBlock, honestQClaim, honestQLockTx, honestLockStates, honestQReserve,
  attackQTx, attackDagWire, attackNodeBlock, referenceProofWire,
} from './qr/dev_kit.js';

const PI = RESERVE_LOCK_UNITS[0];

function scene() {
  const { node, clock } = devNode();
  const { ledger } = node;
  const alice = walletKeys();
  const miner = honestNodeMiner({ node, keys: alice, clock });
  let at = 10;
  const fresh = () => alice.address((at += 1));
  const coinOf = (note, a, index) => ({ keys: alice, note: { ...note, d: a.d }, index });
  const send = (...txs) => {
    for (const tx of txs) assert.deepEqual(node.submitTx(tx), { ok: true });
    // R163: the next block names them, and the block after it holds them.
    const mined = miner.mineIn(txs, { limit: ledger.blockBytesLimit() });
    assert.equal(mined.txs.length, txs.length);
    const height = node.height;
    miner.settle();
    return { r: mined.r, height, at: txs.map((tx) => miner.placed(mined, tx)) };
  };
  while (miner.credits.length < 24) miner.mine();
  miner.settle();
  const to = alice.address(0);
  const claims = Array.from({ length: 3 }, () => honestQClaim({ ledger, shares: miner.credits.splice(0, 8), addr: to.addr, fee: 10n }));
  const claimed = send(...claims.map((c) => c.tx));
  const coins = claims.map((c, i) => coinOf(c.note, to, claimed.at[i].positions[0]));
  const owner = fresh();
  const lockTx = honestQLockTx({ ledger, inputs: [coins[0]], locks: 2, unit: 0, owner: owner.addr, changeAddr: fresh().addr, fee: 100n });
  const locked = send(lockTx.tx);
  const held = honestLockStates({ built: lockTx, positions: locked.at[0].lockPositions, terms: locked.r.lockTerms, keys: alice, d: owner.d });
  // Epoch 0 runs out; the first deposit after it starts epoch 1, when the locks may come out.
  while (!ledger.reserveEpoch().waiting) miner.mine();
  const opener = honestQLockTx({ ledger, inputs: [coins[1]], locks: 1, unit: 0, owner: fresh().addr, changeAddr: fresh().addr, fee: 100n });
  send(opener.tx);
  assert.equal(ledger.reserveEpoch().epoch, 1);
  return { node, clock, ledger, alice, miner, fresh, send, lockTx, locked, held };
}

// Every 48-byte value the lock transaction made public, or that anyone can work out from it.
function lockPublic(s) {
  const { tx } = s.lockTx;
  const values = [...tx.lockCms, tx.changeCm, lockTxDigest(tx, s.ledger.book)];
  for (let j = 0; j < tx.lockCms.length; j++) {
    values.push(lockOutputRho(tx.nfs[0], tx.nfs[1], j));
    values.push(firstLockLeaf(tx.lockCms[j], s.locked.r.lockTerms));
  }
  return values;
}
const holdsAny = (bytes, values) => values.some((v) => bytes.includes(v));

test('a withdrawal shows nothing of the lock it ends: not its commitment, leaf, slot or lock transaction', () => {
  const s = scene();
  const { node, ledger } = s;
  const outs = s.held.map((lock) => honestQReserve({ ledger, mode: 'withdraw', lock, addr: s.fresh().addr, fee: 100n }));
  for (const w of outs) assert.equal(w.note.value, PI - 100n);
  const { height } = s.send(...outs.map((w) => w.tx));
  // What any node serves of the block that took them: each withdrawal's core and ciphertext.
  const { body } = node.serve(height);
  const items = body.items;
  assert.equal(items.length, 2);
  const known = lockPublic(s);
  for (const it of items) {
    assert.ok(!holdsAny(it.core, known), 'the core names nothing of the lock');
    for (const ct of it.cts) assert.ok(!holdsAny(ct, known), 'nor does the ciphertext');
  }
  // The two withdrawals of two locks of one lock transaction share only the root of the whole
  // lock tree and what every withdrawal of a pi SHE lock shows.
  const [w0, w1] = outs.map((w) => w.tx);
  assert.ok(w0.lockAnchor.equals(w1.lockAnchor));
  assert.ok(!w0.lockNf.equals(w1.lockNf));
  assert.ok(!w0.cm.equals(w1.cm));
  assert.deepEqual([w0.unit, w0.mode], [w1.unit, w1.mode]);
  assert.ok(ledger.lockTree.size > s.lockTx.tx.lockCms.length, 'the root is of every lock, the opener\'s too');
});

test('attack: a withdrawal that names its lock in place of the nullifier is refused at the mempool and in a block', () => {
  const s = scene();
  const { node, ledger } = s;
  const w = honestQReserve({ ledger, mode: 'withdraw', lock: s.held[0], addr: s.fresh().addr, fee: 100n });
  const named = [
    s.lockTx.tx.lockCms[0],
    firstLockLeaf(s.lockTx.tx.lockCms[0], s.locked.r.lockTerms),
    lockOutputRho(s.lockTx.tx.nfs[0], s.lockTx.tx.nfs[1], 0),
  ];
  for (const v of named) assert.deepEqual(node.submitTx(attackQTx(w.tx, 'lockNf', () => v)), { ok: false, reason: 'reserve_proof:binding' });
  assert.equal(node.mempool.size, 0);
  assert.deepEqual(node.submitTx(w.tx), { ok: true });
  // R163: the next block names the withdrawal, and the block after it, built here, holds it.
  assert.equal(s.miner.mine({ limit: ledger.blockBytesLimit() }).next.length, 1);
  const timeMs = node.tip.timeMs + 90_000n;
  s.clock.ms = timeMs;
  const made = honestNodeBlock({ node, keys: s.alice, timeMs, tier: shareTopTier(node.dag.bitsRule(node.tip, timeMs)), limit: ledger.blockBytesLimit() });
  const at = made.txs.indexOf(w.tx);
  const height = node.height;
  const block = attackDagWire(made.block, 'txs', (list) => list.map((tx, i) => (i === at ? attackQTx(tx, 'lockNf', () => named[0]) : tx)));
  // (Under the honest header it is not the header's: refused before a proof is checked.)
  assert.deepEqual(node.acceptBlock(block), { ok: false, reason: 'block_template', index: -1 });
  // And in a block really mined over that body, so that its header names it: the ledger says why.
  const roots = tierRoots(blockBody(block.txs, referenceProofWire));
  const mined = attackNodeBlock({ node, keys: s.alice, timeMs, tier: shareTopTier(node.dag.bitsRule(node.tip, timeMs)), limit: ledger.blockBytesLimit() }, 'template', (t) => ({ ...t, coreRoot: roots.core, deliveryRoot: roots.delivery, proofRoot: roots.proof })).block;
  assert.deepEqual(node.acceptBlock(attackDagWire(mined, 'txs', () => block.txs)), { ok: false, reason: 'reserve_proof:binding', index: at });
  assert.equal(node.height, height);
  assert.equal(node.acceptBlock(made.block).ok, true);
});
