// A waiting batch is replaced like a send (Owner ruling C-1005, SY-28 A item 9; Mining
// Economist round 6 SY6-4), through QNode.submitTx and a mined block on a developer node. A batch
// replacement shows exactly the waiting batch's spend tags (the same set over all its spends),
// has as many spends and each spend as many outputs, every output built afresh and a new proof;
// raises the batch's levy by at least REPLACE_MIN_RAISE_RHO once for each spend, within every
// levy rule a batch has (each spend under the cap, C-999; the batch floor, C-957); and counts
// toward the same three replacements as a send. A batch whose tags overlap a waiting send, or a
// send over a waiting batch's tag, stays a conflict; and a copy the tip named stays pinned
// (C-1003). Honest batches and replacements come from the builder kit (honestQBatch,
// honestQBatchReplace); each attack breaks one named field. Assertions compare digests and
// counts, never whole transactions.
import test from 'node:test';
import assert from 'node:assert/strict';
import { LEVY_CAP_RHO, REPLACE_MIN_RAISE_RHO, QR_REGTEST_BOOK as BOOK } from './qr/params.js';
import { itemDigest } from './qr/block.js';
import {
  walletKeys, devNode, honestNodeMiner, honestQClaim, honestQTx, honestQBatch, honestQBatchReplace, attackQTx, attackQBatch,
  referenceVerifyBatch,
} from './qr/dev_kit.js';

const MOST = 3;
const RAISE = REPLACE_MIN_RAISE_RHO;

function scene(n = 5) {
  // Every batch proof the node checks is counted.
  const dial = { calls: 0 };
  const verifyBatch = (pub, proof) => {
    dial.calls += 1;
    return referenceVerifyBatch(pub, proof);
  };
  const { node, clock } = devNode({ verifiers: { verifyBatch }, verifyMemo: 1 });
  const alice = walletKeys();
  const bob = walletKeys();
  const miner = honestNodeMiner({ node, keys: alice, clock });
  while (miner.credits.length < n + 1) miner.mine();
  miner.settle();
  const to = alice.address(0);
  const claims = miner.credits.splice(0, n).map((credit) => honestQClaim({ ledger: node.ledger, shares: [credit], addr: to.addr, fee: 1n }));
  for (const c of claims) assert.deepEqual(node.submitTx(c.tx), { ok: true });
  const mined = miner.mineHeld({ limit: node.ledger.blockBytesLimit() });
  miner.settle();
  const coins = claims.map((c) => ({ keys: alice, note: { ...c.note, d: to.d }, index: miner.placed(mined, c.tx).positions[0] }));
  return { node, clock, alice, bob, miner, coins, dial };
}

// One spend of `inputs` paying bob `pay` rho, the rest back to alice as change.
function spendOf(s, inputs, i = 0, fee = 100n, pay = 1_000n) {
  const total = inputs.reduce((sum, c) => sum + c.note.value, 0n);
  return { inputs, outputs: [{ addr: s.bob.address(1).addr, value: pay }, { addr: s.alice.address(2 + i).addr, value: total - pay - fee }], fee };
}
// A batch of one spend for each coin (or list of coins) in `groups`.
function batchOf(s, groups, fee = 100n) {
  const spends = groups.map((g, i) => spendOf(s, Array.isArray(g) ? g : [g], i, fee));
  return { spends, replaced: 0, ...honestQBatch({ ledger: s.node.ledger, spends }) };
}
const bump = (s, sent, more = {}) => honestQBatchReplace({ ledger: s.node.ledger, spends: sent.spends, replaced: sent.replaced, ...more });
const id = (tx) => itemDigest(tx, BOOK).toString('hex');
const ids = (list) => list.map(id);
const held = (node) => ids(node.mempool.select(node.ledger.blockBytesLimit()));
const tags = (node, tx) => [...node.ledger.shows(tx)].sort();
const levy = (batch) => batch.txs.reduce((sum, tx) => sum + tx.fee, 0n);
const outs = (batch) => batch.txs.flatMap((tx) => tx.cms.map((cm) => cm.toString('hex')));

test('a waiting batch is replaced up to three times, each with the same spend tags, outputs built afresh and a levy at least 100 rho per spend higher; the block holds the last copy only', () => {
  const s = scene();
  const { node } = s;
  let sent = batchOf(s, s.coins.slice(0, 2));
  assert.deepEqual(node.submitTx(sent.batch), { ok: true });
  const seen = new Set(outs(sent.batch));
  for (let k = 1; k <= MOST; k++) {
    const next = bump(s, sent);
    assert.deepEqual(tags(node, next.batch), tags(node, sent.batch), 'the same spend tags, dummies included');
    assert.equal(next.batch.txs.length, sent.batch.txs.length);
    next.batch.txs.forEach((tx, i) => assert.equal(tx.cms.length, sent.batch.txs[i].cms.length));
    for (const cm of outs(next.batch)) assert.ok(!seen.has(cm), 'every output built afresh');
    outs(next.batch).forEach((cm) => seen.add(cm));
    assert.equal(levy(next.batch), levy(sent.batch) + RAISE * 2n);
    next.spends.forEach((sp, i) => {
      assert.equal(sp.outputs[0].value, sent.spends[i].outputs[0].value, 'the payee is paid the same');
      assert.equal(sp.outputs[1].value, sent.spends[i].outputs[1].value - RAISE, 'each spend\'s change pays its raise');
      assert.equal(sp.fee, sent.spends[i].fee + RAISE);
    });
    assert.equal(next.replaced, k);
    assert.deepEqual(node.submitTx(next.batch), { ok: true }, `replacement ${k}`);
    assert.deepEqual(held(node), [id(next.batch)], 'the copy it replaced is gone');
    assert.equal(node.mempool.size, 1);
    sent = next;
  }
  // A fourth is refused, though it is otherwise as good (a wallet that lost count), and the third stays.
  const fourth = bump(s, { ...sent, replaced: 0 });
  assert.deepEqual(node.submitTx(fourth.batch), { ok: false, reason: 'replace_limit' });
  assert.deepEqual(held(node), [id(sent.batch)]);
  // The block takes the third; the tags are spent once, and nothing of them waits.
  const mined = s.miner.mineHeld({ limit: node.ledger.blockBytesLimit() });
  assert.deepEqual(ids(mined.txs), [id(sent.batch)]);
  assert.equal(node.mempool.size, 0);
  const again = node.submitTx(fourth.batch);
  assert.equal(again.ok, false, 'on chain now: no copy is taken');
  assert.notEqual(again.reason, 'replace_limit');
});

test('a batch replacement raises the levy by at least 100 rho for each spend: 199 more over two spends is refused, 200 more in any split is taken', () => {
  const s = scene();
  const { node } = s;
  const sent = batchOf(s, s.coins.slice(0, 2));
  assert.deepEqual(node.submitTx(sent.batch), { ok: true });
  // 99 rho more on each spend, the change 99 rho less: every output built again, the tags the same.
  const short = (raises) => honestQBatch({ ledger: node.ledger, spends: sent.spends.map((sp, i) => ({ ...sp, outputs: [sp.outputs[0], { ...sp.outputs[1], value: sp.outputs[1].value - raises[i] }], fee: sp.fee + raises[i] })) });
  assert.deepEqual(node.submitTx(short([99n, 99n]).batch), { ok: false, reason: 'replace_levy' });
  // 100 on one spend and 99 on the other: under 100 rho per spend in all.
  assert.deepEqual(node.submitTx(short([100n, 99n]).batch), { ok: false, reason: 'replace_levy' });
  // The same levy, every output rebuilt.
  assert.deepEqual(node.submitTx(short([0n, 0n]).batch), { ok: false, reason: 'replace_levy' });
  assert.deepEqual(held(node), [id(sent.batch)]);
  // The wallet does not build it.
  assert.throws(() => bump(s, sent, { raises: [99n, 99n] }), /qr_build_replace_raise/);
  assert.throws(() => bump(s, sent, { raises: [100n, 99n] }), /qr_build_replace_raise/);
  // 200 rho more, all of it on one spend (C-957: the batch's levy split any way), is taken.
  const lopsided = bump(s, sent, { raises: [2n * RAISE, 0n] });
  assert.equal(levy(lopsided.batch), levy(sent.batch) + 2n * RAISE);
  assert.equal(lopsided.spends[1].outputs[1].value, sent.spends[1].outputs[1].value, 'a spend raised by nothing keeps its change');
  assert.deepEqual(node.submitTx(lopsided.batch), { ok: true });
  assert.deepEqual(held(node), [id(lopsided.batch)]);
});

test('attack: what is not a valid batch replacement is refused, and the waiting batch stays', () => {
  const s = scene();
  const { node } = s;
  const sent = batchOf(s, s.coins.slice(0, 2));
  assert.deepEqual(node.submitTx(sent.batch), { ok: true });
  const keep = () => assert.deepEqual(held(node), [id(sent.batch)]);
  // The same batch again is a duplicate, not a replacement.
  assert.deepEqual(node.submitTx(sent.batch), { ok: false, reason: 'mempool_conflict' });
  keep();
  const next = bump(s, sent);
  // A spend's output count changed: one output fewer, or one more. Refused as the same fault
  // of a send is (a spend has two outputs; the shape is checked before any rule).
  const sendTx = honestQTx({ ledger: node.ledger, ...spendOf(s, [s.coins[4]]) }).tx;
  const sendShape = node.submitTx(attackQTx(sendTx, 'cms', (cms) => [cms[0]])).reason;
  assert.deepEqual(node.submitTx(attackQBatch(next.batch, 0, 'cms', (cms) => [cms[0]])), { ok: false, reason: sendShape });
  assert.deepEqual(node.submitTx(attackQBatch(next.batch, 1, 'cms', (cms) => [...cms, cms[0]])), { ok: false, reason: 'malformed:qr_tx_shape:cms' });
  keep();
  // An output of the waiting batch shown again, in its own spend or in another.
  assert.deepEqual(node.submitTx(attackQBatch(next.batch, 0, 'cms', (cms) => [sent.batch.txs[0].cms[0], cms[1]])), { ok: false, reason: 'replace_output_repeat' });
  assert.deepEqual(node.submitTx(attackQBatch(next.batch, 1, 'cms', (cms) => [cms[0], sent.batch.txs[0].cms[1]])), { ok: false, reason: 'replace_output_repeat' });
  keep();
  // A raise over the levy cap of a spend (C-999).
  assert.deepEqual(node.submitTx(attackQBatch(next.batch, 0, 'fee', () => LEVY_CAP_RHO + 1n)), { ok: false, reason: 'levy_cap' });
  // A replacement without a new proof: the waiting batch's proof does not cover it.
  assert.deepEqual(node.submitTx(attackQTx(next.batch, 'proof', () => sent.batch.proof)), { ok: false, reason: 'batch_proof:binding' });
  keep();
  // The honest replacement still goes in.
  assert.deepEqual(node.submitTx(next.batch), { ok: true });
  assert.deepEqual(held(node), [id(next.batch)]);
});

test('attack: a batch with one tag fewer, a spend fewer or one other tag is a conflict, not a replacement', () => {
  const s = scene();
  const { node } = s;
  const sent = batchOf(s, s.coins.slice(0, 3));
  assert.deepEqual(node.submitTx(sent.batch), { ok: true });
  const keep = () => assert.deepEqual(held(node), [id(sent.batch)]);
  const next = bump(s, sent);
  // One tag fewer: a spend that shows its first tag twice.
  assert.deepEqual(node.submitTx(attackQBatch(next.batch, 0, 'nfs', (nfs) => [nfs[0], nfs[0]])), { ok: false, reason: 'mempool_conflict' });
  // A spend fewer: the first two coins of the three, at a levy well raised.
  assert.deepEqual(node.submitTx(batchOf(s, s.coins.slice(0, 2), 1_000n).batch), { ok: false, reason: 'mempool_conflict' });
  // One other tag: the first spend takes a fresh coin as its second input in place of its dummy.
  const other = batchOf(s, [[s.coins[0], s.coins[3]], s.coins[1], s.coins[2]], 1_000n);
  const diff = tags(node, other.batch).filter((t) => !tags(node, sent.batch).includes(t));
  assert.equal(diff.length, 1, 'exactly one tag differs');
  assert.deepEqual(node.submitTx(other.batch), { ok: false, reason: 'mempool_conflict' });
  // The same tags and one spend more: a fresh coin besides.
  assert.deepEqual(node.submitTx(batchOf(s, s.coins.slice(0, 4), 1_000n).batch), { ok: false, reason: 'mempool_conflict' });
  keep();
});

test('a send over a waiting batch\'s tags, or a batch over a waiting send\'s, stays a conflict', () => {
  const s = scene();
  const { node } = s;
  const sent = batchOf(s, s.coins.slice(0, 2));
  assert.deepEqual(node.submitTx(sent.batch), { ok: true });
  // A send of one coin of the batch, with exactly that spend's two tags, at a levy well raised.
  const send = honestQTx({ ledger: node.ledger, ...spendOf(s, [s.coins[0]], 0, 1_000n) });
  assert.ok(tags(node, send.tx).every((t) => tags(node, sent.batch).includes(t)), 'the send shows two of the batch\'s tags');
  assert.deepEqual(node.submitTx(send.tx), { ok: false, reason: 'mempool_conflict' });
  assert.deepEqual(held(node), [id(sent.batch)]);
  // A waiting send, and a batch that spends its coin and another.
  const lone = honestQTx({ ledger: node.ledger, ...spendOf(s, [s.coins[2]]) });
  assert.deepEqual(node.submitTx(lone.tx), { ok: true });
  assert.deepEqual(node.submitTx(batchOf(s, [s.coins[2], s.coins[3]], 1_000n).batch), { ok: false, reason: 'mempool_conflict' });
  // A batch whose tags overlap the waiting batch and the waiting send at once.
  assert.deepEqual(node.submitTx(batchOf(s, [s.coins[0], s.coins[1], s.coins[2]], 1_000n).batch), { ok: false, reason: 'mempool_conflict' });
  assert.deepEqual(held(node).sort(), [id(sent.batch), id(lone.tx)].sort());
});

test('a batch the tip named stays pinned: its replacement is refused replace_named until the block holds it (C-1003)', () => {
  const s = scene();
  const { node } = s;
  const sent = batchOf(s, s.coins.slice(0, 2));
  assert.deepEqual(node.submitTx(sent.batch), { ok: true });
  const named = s.miner.mine({ limit: node.ledger.blockBytesLimit() });
  assert.deepEqual(named.next.map((d) => d.toString('hex')), [id(sent.batch)]);
  assert.deepEqual(node.submitTx(bump(s, sent).batch), { ok: false, reason: 'replace_named' });
  assert.deepEqual(held(node), [id(sent.batch)]);
  const mined = s.miner.mine({ limit: node.ledger.blockBytesLimit() });
  assert.deepEqual(ids(mined.txs), [id(sent.batch)]);
  assert.equal(node.mempool.size, 0);
});

test('attack: a spend of a waiting batch\'s tag that is no valid replacement is refused before any proof is checked; a replacement costs one check', () => {
  const s = scene();
  const { node, dial } = s;
  const sent = batchOf(s, s.coins.slice(0, 2));
  assert.deepEqual(node.submitTx(sent.batch), { ok: true });
  const next = bump(s, sent);
  const flat = honestQBatch({ ledger: node.ledger, spends: sent.spends });
  const refusedFree = [
    [sent.batch, 'mempool_conflict'],
    [flat.batch, 'replace_levy'],
    [attackQBatch(next.batch, 1, 'cms', (cms) => [sent.batch.txs[1].cms[0], cms[1]]), 'replace_output_repeat'],
    [batchOf(s, [s.coins[0], s.coins[2]], 1_000n).batch, 'mempool_conflict'],
  ];
  for (const [tx, reason] of refusedFree) {
    dial.calls = 0;
    assert.deepEqual(node.submitTx(tx), { ok: false, reason });
    assert.equal(dial.calls, 0, `${reason}: no verifier ran`);
  }
  dial.calls = 0;
  assert.deepEqual(node.submitTx(next.batch), { ok: true });
  assert.equal(dial.calls, 1, 'a bump needs a new proof, checked once');
});

test('the wallet refuses a batch speed-up it cannot pay or may not make, before anything is sent', () => {
  const s = scene(3);
  const sent = batchOf(s, s.coins.slice(0, 2));
  // A raise a spend's change cannot pay, or a raise on a spend with no change.
  assert.throws(() => bump(s, sent, { raises: [sent.spends[0].outputs[1].value + 1n, RAISE] }), /qr_build_replace_change/);
  const noChange = { ...sent, spends: [sent.spends[0], { ...sent.spends[1], outputs: [sent.spends[1].outputs[0], { ...sent.spends[1].outputs[1], value: 0n }] }] };
  assert.throws(() => bump(s, noChange), /qr_build_replace_change/);
  // A spend's levy past the cap.
  assert.throws(() => bump(s, sent, { raises: [LEVY_CAP_RHO - sent.spends[0].fee + 1n, RAISE] }), /qr_build_replace_cap/);
  // A raise under the minimum, a raise list of the wrong length, and a fourth replacement.
  assert.throws(() => bump(s, sent, { raises: [RAISE] }), /qr_build_replace_raise/);
  assert.throws(() => bump(s, sent, { raises: [RAISE, -1n, 2n * RAISE] }), /qr_build_replace_raise/);
  assert.throws(() => bump(s, { ...sent, replaced: MOST }), /qr_build_replace_limit/);
  // A raise on a spend of no change is refused even when another spend pays the whole raise.
  assert.throws(() => bump(s, noChange, { raises: [RAISE, RAISE] }), /qr_build_replace_change/);
  const allOnFirst = bump(s, noChange, { raises: [2n * RAISE, 0n] });
  assert.equal(allOnFirst.replaced, 1);
  assert.equal(allOnFirst.spends[1].outputs[1].value, 0n);
});
