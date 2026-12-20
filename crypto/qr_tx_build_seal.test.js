// The honest builders seal each note to its receiver (owner ruling C-1069, PL-4 B; C-769 rule 4:
// the builder kit follows the rule). An output that names its receiver's she1 parts (`to`: the
// diversifier and the delivery keys, from payTo) gets a delivery ciphertext the receiver opens as
// the very note the chain holds; anyone else opens nothing. Built through the node, mined and
// read back from the blocks.
import test from 'node:test';
import assert from 'node:assert/strict';
import { walletKeys, devNode, honestNodeMiner, honestQClaim, honestQTx, honestQBatch, honestQLockTx, payTo } from './qr/dev_kit.js';
import { deliveryKeys, openNote } from './qr/note_seal.js';
import { noteCommit } from './qr/note.js';
import { DELIVERY_CT_BYTES } from './qr/params.js';

const run = (n, seed) => Buffer.from(Array.from({ length: n }, (_, i) => (seed + 13 * i) & 0xff));

// The note `note` opened from `ct` with `seed`'s delivery keys: the same note, or null.
function opens(seed, ct, note) {
  const got = openNote(deliveryKeys(seed, 0), ct);
  if (got === null) return null;
  assert.equal(got.value, note.value);
  assert.ok(got.asset.equals(note.asset));
  assert.ok(got.r.equals(note.r));
  return got;
}

test('payTo gives what a she1 carries: the address, its diversifier and the delivery keys', () => {
  const alice = walletKeys(run(32, 0x11));
  const to = payTo(alice, 4);
  const k = deliveryKeys(alice.seed, 0);
  assert.ok(to.addr.equals(alice.address(4).addr));
  assert.ok(to.d.equals(alice.address(4).d));
  assert.ok(to.xPublic.equals(k.xPublic));
  assert.ok(to.hqcPublic.equals(k.hqcPublic));
  assert.equal(payTo(alice, 4, 3).xPublic.equals(k.xPublic), false, 'slot 3 has keys of its own');
  assert.ok(payTo(alice, 4, 3).xPublic.equals(deliveryKeys(alice.seed, 3).xPublic));
});

test('a claim, a spend, a lock\'s change and a batch: each note opens for its receiver only, as the chain holds it', () => {
  const { node, clock } = devNode();
  const { ledger } = node;
  const alice = walletKeys(run(32, 0x11));
  const bob = walletKeys(run(32, 0x77));
  const miner = honestNodeMiner({ node, keys: alice, clock });
  while (miner.credits.length < 11) miner.mine();
  miner.settle();
  const mineIn = (txs) => {
    for (const tx of txs) assert.ok(node.submitTx(tx).ok);
    const mined = miner.mineIn(txs, { limit: ledger.blockBytesLimit() });
    assert.equal(mined.txs.length, txs.length);
    return mined;
  };

  // Claims to alice, sealed to her: three of one share each, one of eight (enough to lock pi SHE).
  const claims = [1, 1, 1, 8].map((n, i) => honestQClaim({ ledger, shares: miner.credits.splice(0, n), addr: payTo(alice, i).addr, to: payTo(alice, i), fee: 10n }));
  const claimed = mineIn(claims.map((c) => c.tx));
  miner.settle();
  for (const c of claims) {
    assert.equal(c.tx.ct.length, DELIVERY_CT_BYTES);
    assert.ok(opens(alice.seed, c.tx.ct, c.note).d.equals(c.note.d ?? payTo(alice, claims.indexOf(c)).d));
    assert.equal(opens(bob.seed, c.tx.ct, c.note), null);
    assert.ok(noteCommit(c.note).equals(c.tx.cm));
  }
  const coin = (c, i) => ({ keys: alice, note: { ...c.note, d: payTo(alice, i).d }, index: miner.placed(claimed, c.tx).positions[0] });
  const coins = claims.map(coin);

  // A spend: 1,000 to bob, the change back to alice; each sealed to its own receiver.
  const pay = (c, i) => ({ inputs: [c], fee: 100n, outputs: [
    { addr: payTo(bob, i).addr, value: 1_000n, to: payTo(bob, i) },
    { addr: payTo(alice, 20 + i).addr, value: c.note.value - 1_100n, to: payTo(alice, 20 + i) },
  ] });
  const spend = honestQTx({ ledger, ...pay(coins[0], 1) });
  mineIn([spend.tx]);
  assert.ok(opens(bob.seed, spend.tx.cts[0], spend.notes[0]));
  assert.equal(opens(alice.seed, spend.tx.cts[0], spend.notes[0]), null);
  assert.ok(opens(alice.seed, spend.tx.cts[1], spend.notes[1]));
  assert.equal(opens(bob.seed, spend.tx.cts[1], spend.notes[1]), null);

  // A batch of two spends: every output sealed.
  const batch = honestQBatch({ ledger, spends: [pay(coins[1], 2), pay(coins[2], 3)] });
  mineIn([batch.batch]);
  for (const [i, t] of batch.batch.txs.entries()) {
    assert.ok(opens(bob.seed, t.cts[0], batch.notes[i][0]));
    assert.ok(opens(alice.seed, t.cts[1], batch.notes[i][1]));
  }

  // A lock: the change note is sealed to its receiver.
  const lock = honestQLockTx({ ledger, inputs: [coins[3]], locks: 1, unit: 0, owner: payTo(alice, 30).addr, changeAddr: payTo(alice, 31).addr, changeTo: payTo(alice, 31), fee: 100n });
  mineIn([lock.tx]);
  assert.ok(opens(alice.seed, lock.tx.cts[0], lock.change));
  assert.equal(opens(bob.seed, lock.tx.cts[0], lock.change), null);
});

test('without a receiver the ciphertexts stay opaque bytes, as before', () => {
  const alice = walletKeys(run(32, 0x11));
  const { node, clock } = devNode();
  const miner = honestNodeMiner({ node, keys: alice, clock });
  while (miner.credits.length < 1) miner.mine();
  miner.settle();
  const c = honestQClaim({ ledger: node.ledger, shares: miner.credits.splice(0, 1), addr: alice.address(0).addr, fee: 10n });
  assert.equal(openNote(deliveryKeys(alice.seed, 0), c.tx.ct), null);
});
