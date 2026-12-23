// R99 (pay more to speed up a waiting send), on the QUILL rules (C-927), through QNode.submitTx
// and QNode.acceptBlock on a developer node. Whitepaper section 3: a waiting send is sped up by
// a replacement with exactly the same spend tags and the same number of outputs, every output
// built afresh, a new proof, and the levy up by at least the current minimum levy, the hidden
// change falling by as much; section 4: a transaction whose spend tags are waiting is refused
// unless it is such a replacement, and no send is replaced more than three times. A mining
// claim is never replaced (section 5). The mempool is not consensus: each spend tag is still
// spent once on chain. Honest sends and replacements come from the builder kit
// (honestQTx, honestQReplace); each attack breaks one named field.
import test from 'node:test';
import assert from 'node:assert/strict';
import { LEVY_CAP_RHO, REPLACE_MIN_RAISE_RHO } from './qr/params.js';
import { shareTopTier } from './qr/share_dag.js';
import {
  walletKeys, devNode, honestNodeMiner, honestNodeBlock, honestQClaim, honestQTx, honestQReplace, attackQTx, referenceVerifySpend,
} from './qr/dev_kit.js';

// The ruled figures: at most three replacements, each raising the levy by at least 100 rho
// (Owner ruling SY-5 A, C-940; the figure is held to the code below, where the 100 is written
// out).
const MOST = 3;
const RAISE = REPLACE_MIN_RAISE_RHO;

function scene(n = 3) {
  // Every spend proof the node checks is counted.
  const dial = { calls: 0 };
  const verifySpend = (pub, proof) => {
    dial.calls += 1;
    return referenceVerifySpend(pub, proof);
  };
  const { node, clock } = devNode({ verifiers: { verifySpend }, verifyMemo: 1 });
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

// A send of `inputs` paying bob `pay` rho, the rest back to alice as change.
function sendOf(s, inputs, fee = 100n, pay = 1_000n) {
  const total = inputs.reduce((sum, c) => sum + c.note.value, 0n);
  const outputs = [{ addr: s.bob.address(1).addr, value: pay }, { addr: s.alice.address(2).addr, value: total - pay - fee }];
  return { inputs, outputs, fee, replaced: 0, ...honestQTx({ ledger: s.node.ledger, inputs, outputs, fee }) };
}
const bump = (s, sent, raise = RAISE) => ({ inputs: sent.inputs, ...honestQReplace({ ledger: s.node.ledger, inputs: sent.inputs, outputs: sent.outputs, fee: sent.fee, replaced: sent.replaced, raise }) });
const held = (node) => node.mempool.select(node.ledger.blockBytesLimit());
const hexes = (list) => list.map((b) => b.toString('hex'));

test('a waiting send is replaced up to three times, each with the same spend tags, outputs built afresh and a levy at least the minimum higher', () => {
  const s = scene();
  const { node } = s;
  let sent = sendOf(s, s.coins.slice(0, 2));
  assert.deepEqual(node.submitTx(sent.tx), { ok: true });
  const seenCms = new Set(hexes(sent.tx.cms));
  for (let k = 1; k <= MOST; k++) {
    const next = bump(s, sent);
    assert.deepEqual(hexes(next.tx.nfs), hexes(sent.tx.nfs), 'the same spend tags, dummy included');
    assert.equal(next.tx.cms.length, sent.tx.cms.length);
    for (const cm of hexes(next.tx.cms)) assert.ok(!seenCms.has(cm), 'every output built afresh');
    hexes(next.tx.cms).forEach((cm) => seenCms.add(cm));
    assert.equal(next.tx.fee, sent.tx.fee + RAISE);
    assert.equal(next.outputs[0].value, sent.outputs[0].value, 'the payee is paid the same');
    assert.equal(next.outputs[1].value, sent.outputs[1].value - RAISE, 'the change pays the raise');
    assert.deepEqual(node.submitTx(next.tx), { ok: true }, `replacement ${k}`);
    assert.deepEqual(held(node), [next.tx], 'the copy it replaced is gone');
    assert.equal(node.mempool.size, 1);
    sent = next;
  }
  // A fourth is refused, though it is otherwise as good, and the third stays.
  const fourth = honestQReplace({ ledger: node.ledger, inputs: sent.inputs, outputs: sent.outputs, fee: sent.fee, raise: RAISE, replaced: 0 });
  assert.deepEqual(node.submitTx(fourth.tx), { ok: false, reason: 'replace_limit' });
  assert.deepEqual(held(node), [sent.tx]);
  // The block takes the third; the tags are spent once, and nothing of them waits.
  const mined = s.miner.mineHeld({ limit: node.ledger.blockBytesLimit() });
  assert.deepEqual(mined.txs, [sent.tx]);
  assert.equal(node.mempool.size, 0);
  assert.equal(node.submitTx(fourth.tx).ok, false, 'on chain now: no copy is taken');
  assert.notEqual(node.submitTx(fourth.tx).reason, 'replace_limit');
});

// A fourth copy, from a wallet that has lost count (the node's count is the one that holds).
const another = (s, sent) => honestQReplace({ ledger: s.node.ledger, inputs: sent.inputs, outputs: sent.outputs, fee: sent.fee, raise: RAISE, replaced: 0 });
// A send replaced three times, waiting on `s`'s node.
function thrice(s, inputs) {
  let sent = sendOf(s, inputs);
  assert.deepEqual(s.node.submitTx(sent.tx), { ok: true });
  for (let k = 1; k <= MOST; k++) {
    sent = bump(s, sent);
    assert.deepEqual(s.node.submitTx(sent.tx), { ok: true }, `replacement ${k}`);
  }
  return sent;
}

test('the count of three outlives the copy leaving the mempool: a copy that made room for richer sends, and a reorg that gives the send back', () => {
  // Room for two sends only, once the coins are mined (the room devNode's mempoolBytes sets).
  const t = scene(3);
  t.node.mempool.maxBytes = 2 * t.node.ledger.checkBlock([sendOf(t, [t.coins[0]]).tx]).bytes;
  const third = thrice(t, [t.coins[0]]);
  // Two sends that pay more take the room; the third copy makes room for them.
  for (const coin of t.coins.slice(1)) assert.deepEqual(t.node.submitTx(sendOf(t, [coin], 1_000n).tx), { ok: true });
  assert.equal(t.node.mempool.size, 2);
  assert.ok(!held(t.node).includes(third.tx), 'the third copy made room');
  t.miner.mineHeld({ limit: t.node.ledger.blockBytesLimit() });
  assert.equal(t.node.mempool.size, 0);
  // A fourth copy comes after it: still the fourth.
  const fourth = another(t, third);
  assert.deepEqual(t.node.submitTx(fourth.tx), { ok: false, reason: 'replace_limit' });
  // The third itself, given again, is taken: it is the copy that was counted.
  assert.deepEqual(t.node.submitTx(third.tx), { ok: true });
  assert.deepEqual(t.node.submitTx(fourth.tx), { ok: false, reason: 'replace_limit' });

  // A reorg: the block that mined the third copy is left, and the copy comes back.
  const a = scene(1);
  const b = devNode({ clock: { ms: a.clock.ms } });
  assert.equal(b.node.syncChain(a.node.headers(1, a.node.height), (h) => a.node.serve(h)).ok, true);
  const last = thrice(a, [a.coins[0]]);
  // R163: a's next block names the third copy, and b takes that block too; a's block after it
  // holds the copy.
  const named = a.miner.mine({ limit: a.node.ledger.blockBytesLimit() });
  assert.equal(named.next.length, 1);
  if (b.clock.ms < a.clock.ms) b.clock.ms = a.clock.ms;
  assert.equal(b.node.acceptBlock(named.block).ok, true);
  const fork = a.node.height;
  const mined = a.miner.mine();
  assert.deepEqual(mined.txs, [last.tx]);
  const side = [];
  for (let k = 0; k < 2; k++) {
    const timeMs = (side.length ? side[side.length - 1].timeMs : a.node.block(fork).header.readBigUInt64LE(100)) + 90_000n;
    const made = honestNodeBlock({ node: b.node, keys: walletKeys(), timeMs, tier: shareTopTier(b.node.dag.bitsRule(b.node.tip, timeMs)) });
    b.clock.ms = timeMs > b.clock.ms ? timeMs : b.clock.ms;
    assert.equal(b.node.acceptBlock(made.block).ok, true);
    side.push({ block: made.block, timeMs });
  }
  for (const { block, timeMs } of side) {
    if (a.clock.ms < timeMs) a.clock.ms = timeMs;
    a.node.acceptBlock(block);
  }
  assert.equal(a.node.tip.id.equals(b.node.tip.id), true, 'a went over to the branch');
  assert.deepEqual(held(a.node), [last.tx], 'the third copy is back');
  assert.deepEqual(a.node.submitTx(another(a, last).tx), { ok: false, reason: 'replace_limit' });
});

test('a replaced copy is kept for those that were shown it no longer than its coin is unspent and its replacement held: not once a block or a branch the node goes over to spends the coin, nor once the replacement makes room for others', () => {
  const kept = (t) => t.node.mempool.aside.map((e) => e.tx);
  const replaced = (t) => {
    const first = sendOf(t, [t.coins[0]]);
    const second = bump(t, first);
    for (const { tx } of [first, second]) assert.deepEqual(t.node.submitTx(tx), { ok: true });
    assert.deepEqual([kept(t), held(t.node)], [[first.tx], [second.tx]]);
    return second;
  };
  // Mined.
  const m = scene(1);
  replaced(m);
  m.miner.mineHeld({ limit: m.node.ledger.blockBytesLimit() });
  assert.deepEqual([kept(m), held(m.node)], [[], []]);
  // Mined on a branch the node goes over to.
  const a = scene(1);
  const b = devNode({ clock: { ms: a.clock.ms } });
  assert.equal(b.node.syncChain(a.node.headers(1, a.node.height), (h) => a.node.serve(h)).ok, true);
  const second = replaced(a);
  assert.deepEqual(b.node.submitTx(second.tx), { ok: true });
  const fork = a.node.height;
  a.miner.mine();
  assert.equal(kept(a).length, 1);
  const other = honestNodeMiner({ node: b.node, keys: walletKeys(), clock: b.clock });
  const side = [1, 2].map(() => other.mine({ limit: b.node.ledger.blockBytesLimit() }));
  assert.equal(side.flatMap((x) => x.txs).length, 1);
  if (a.clock.ms < b.clock.ms) a.clock.ms = b.clock.ms;
  for (const { block } of side) a.node.acceptBlock(block);
  assert.ok(a.node.height === fork + 2 && a.node.tip.id.equals(b.node.tip.id), 'a went over to the branch');
  assert.deepEqual([kept(a), held(a.node)], [[], []]);
  // Out to make room.
  const t = scene(3);
  t.node.mempool.maxBytes = 2 * t.node.ledger.checkBlock([sendOf(t, [t.coins[0]]).tx]).bytes;
  replaced(t);
  const more = t.coins.slice(1).map((coin) => sendOf(t, [coin], 1_000n).tx);
  for (const tx of more) assert.deepEqual(t.node.submitTx(tx), { ok: true });
  assert.deepEqual([kept(t), t.node.mempool.size, more.every((tx) => held(t.node).includes(tx))], [[], 2, true]);
});

test('a send still waiting is never forgotten by the count: the record of copies fills with other sends, and the waiting send keeps its count', () => {
  const t = scene(4);
  // A record of one send only (MEMPOOL_COPIES_MAX in a node), so that the next send fills it.
  t.node.mempool.copiesMax = 1;
  const third = thrice(t, [t.coins[0]]);
  for (const coin of t.coins.slice(1, 3)) assert.deepEqual(t.node.submitTx(sendOf(t, [coin]).tx), { ok: true });
  assert.ok(held(t.node).includes(third.tx), 'the third copy still waits');
  // A fourth copy of the waiting send: still the fourth.
  assert.deepEqual(t.node.submitTx(another(t, third).tx), { ok: false, reason: 'replace_limit' });
  // Once mined the sends wait nowhere, and the next send to come makes the record forget the
  // oldest of them: the waiting send's count, kept till now, is gone (C-935 item 3).
  const keys = t.node.mempool.entries.find((e) => e.tx === third.tx).keys;
  assert.equal(t.node.mempool.copyNumber(third.tx, keys), 3);
  t.miner.mineHeld({ limit: t.node.ledger.blockBytesLimit() });
  assert.equal(t.node.mempool.size, 0);
  assert.deepEqual(t.node.submitTx(sendOf(t, [t.coins[3]]).tx), { ok: true });
  assert.equal(t.node.mempool.copyNumber(third.tx, keys), 0);
});

test('a replacement raises the levy by at least 100 rho: 99 more is refused, 100 more is taken (SY-5 A, C-940)', () => {
  const s = scene();
  const { node } = s;
  assert.equal(REPLACE_MIN_RAISE_RHO, 100n, 'the Owner\'s figure, the v12 weight floor');
  const sent = sendOf(s, s.coins.slice(0, 2));
  assert.deepEqual(node.submitTx(sent.tx), { ok: true });
  // 99 rho more, the change 99 rho less: every output built again, the spend tags the same.
  const short = honestQTx({ ledger: node.ledger, inputs: sent.inputs, outputs: [sent.outputs[0], { ...sent.outputs[1], value: sent.outputs[1].value - 99n }], fee: sent.fee + 99n });
  assert.deepEqual(node.submitTx(short.tx), { ok: false, reason: 'replace_levy' });
  assert.deepEqual(held(node), [sent.tx]);
  // The wallet does not build it.
  assert.throws(() => honestQReplace({ ledger: node.ledger, inputs: sent.inputs, outputs: sent.outputs, fee: sent.fee, raise: 99n }), /qr_build_replace_raise/);
  // The minimum is taken, as the wallet builds it by default.
  const enough = honestQReplace({ ledger: node.ledger, inputs: sent.inputs, outputs: sent.outputs, fee: sent.fee });
  assert.equal(enough.fee, sent.fee + 100n);
  assert.deepEqual(node.submitTx(enough.tx), { ok: true });
  assert.deepEqual(held(node), [enough.tx]);
});

test('attack: what is not a valid replacement is refused, and the waiting copy stays', () => {
  const s = scene();
  const { node } = s;
  const sent = sendOf(s, s.coins.slice(0, 2));
  assert.deepEqual(node.submitTx(sent.tx), { ok: true });
  const keep = () => assert.deepEqual(held(node), [sent.tx]);
  // The same body again is a duplicate, not a replacement.
  assert.deepEqual(node.submitTx(sent.tx), { ok: false, reason: 'mempool_conflict' });
  keep();
  // A levy that does not rise by the minimum: the same levy, with every output rebuilt.
  const flat = honestQTx({ ledger: node.ledger, inputs: sent.inputs, outputs: sent.outputs, fee: sent.fee });
  assert.deepEqual(node.submitTx(flat.tx), { ok: false, reason: 'replace_levy' });
  // A lower levy.
  const lower = honestQTx({ ledger: node.ledger, inputs: sent.inputs, outputs: [sent.outputs[0], { ...sent.outputs[1], value: sent.outputs[1].value + 50n }], fee: sent.fee - 50n });
  assert.deepEqual(node.submitTx(lower.tx), { ok: false, reason: 'replace_levy' });
  keep();
  // An output of the waiting copy shown again, one or both.
  const next = bump(s, sent);
  assert.deepEqual(node.submitTx(attackQTx(next.tx, 'cms', (cms) => [sent.tx.cms[0], cms[1]])), { ok: false, reason: 'replace_output_repeat' });
  assert.deepEqual(node.submitTx(attackQTx(next.tx, 'cms', (cms) => [cms[0], sent.tx.cms[1]])), { ok: false, reason: 'replace_output_repeat' });
  keep();
  // Only some of the same spend tags: one coin of the two, with another.
  const partial = sendOf(s, [s.coins[0], s.coins[2]], 500n);
  assert.deepEqual(node.submitTx(partial.tx), { ok: false, reason: 'mempool_conflict' });
  keep();
  // A raise over the levy cap.
  assert.deepEqual(node.submitTx(attackQTx(next.tx, 'fee', () => LEVY_CAP_RHO + 1n)), { ok: false, reason: 'levy_cap' });
  // A replacement without a new proof: the waiting copy's proof does not cover it.
  assert.deepEqual(node.submitTx(attackQTx(next.tx, 'proof', () => sent.tx.proof)), { ok: false, reason: 'spend_proof:binding' });
  keep();
  // The honest replacement still goes in.
  assert.deepEqual(node.submitTx(next.tx), { ok: true });
  assert.deepEqual(held(node), [next.tx]);
});

test('attack: a mining claim is never replaced', () => {
  const s = scene(1);
  const { node, miner } = s;
  const [credit] = miner.credits.splice(0, 1);
  const to = s.alice.address(3).addr;
  const first = honestQClaim({ ledger: node.ledger, shares: [credit], addr: to, fee: 10n });
  assert.deepEqual(node.submitTx(first.tx), { ok: true });
  const more = honestQClaim({ ledger: node.ledger, shares: [credit], addr: to, fee: 500n });
  assert.deepEqual(node.submitTx(more.tx), { ok: false, reason: 'mempool_conflict' });
  assert.deepEqual(held(node), [first.tx]);
});

test('a block holds one copy only: a block with the waiting copy and its replacement is refused', () => {
  const s = scene();
  const { node } = s;
  const sent = sendOf(s, s.coins.slice(0, 2));
  assert.deepEqual(node.submitTx(sent.tx), { ok: true });
  // R163: the tip names the waiting copy, so the block made on it holds it.
  assert.equal(s.miner.mine({ limit: node.ledger.blockBytesLimit() }).next.length, 1);
  const timeMs = node.tip.timeMs + 90_000n;
  s.clock.ms = timeMs;
  const made = honestNodeBlock({ node, keys: s.alice, timeMs, tier: shareTopTier(node.dag.bitsRule(node.tip, timeMs)), limit: node.ledger.blockBytesLimit() });
  assert.deepEqual(made.txs, [sent.tx]);
  const next = bump(s, sent);
  // The copy the tip named is pinned until its child is built (C-1003): the replacement waits.
  assert.deepEqual(node.submitTx(next.tx), { ok: false, reason: 'replace_named' });
  // The second copy shows the nullifiers the first spends in the same block (ledger rulesRefuse).
  const both = node.ledger.checkBlock([sent.tx, next.tx]);
  assert.deepEqual([both.ok, both.reason, both.index], [false, 'double_spend', 1]);
  // The block made with the named copy is a valid block: the mempool is not consensus.
  assert.equal(node.acceptBlock(made.block).ok, true);
  assert.equal(node.mempool.size, 0);
  // Its coins are spent on chain now: the replacement is refused for good, by the ledger, as a
  // spend of nullifiers the chain holds (the mempool holds nothing it could conflict with).
  assert.deepEqual(node.submitTx(next.tx), { ok: false, reason: 'double_spend' });
});

test('the wallet refuses a speed-up it cannot pay or may not make, before anything is sent', () => {
  const s = scene();
  const { node } = s;
  const sent = sendOf(s, s.coins.slice(0, 1));
  const args = { ledger: node.ledger, inputs: sent.inputs, outputs: sent.outputs, fee: sent.fee, replaced: 0 };
  // The change is smaller than the raise, or nothing.
  assert.throws(() => honestQReplace({ ...args, raise: sent.outputs[1].value + 1n }), /qr_build_replace_change/);
  const noChange = { ...args, outputs: [sent.outputs[0], { ...sent.outputs[1], value: 0n }] };
  assert.throws(() => honestQReplace({ ...noChange, raise: RAISE }), /qr_build_replace_change/);
  // The send pays the cap already, or the raise would pass it.
  assert.throws(() => honestQReplace({ ...args, fee: LEVY_CAP_RHO, raise: RAISE }), /qr_build_replace_cap/);
  assert.throws(() => honestQReplace({ ...args, raise: LEVY_CAP_RHO - sent.fee + 1n }), /qr_build_replace_cap/);
  // A raise under the minimum, and a fourth replacement.
  assert.throws(() => honestQReplace({ ...args, raise: RAISE - 1n }), /qr_build_replace_raise/);
  assert.throws(() => honestQReplace({ ...args, replaced: MOST, raise: RAISE }), /qr_build_replace_limit/);
  // The change equal to the raise is paid, and the change note then holds nothing.
  const small = sendOf(s, s.coins.slice(0, 1), 100n, s.coins[0].note.value - 600n);
  assert.equal(small.outputs[1].value, 500n);
  const all = honestQReplace({ ledger: node.ledger, inputs: small.inputs, outputs: small.outputs, fee: small.fee, raise: 500n });
  assert.equal(all.outputs[1].value, 0n);
  assert.equal(all.fee, 600n);
  assert.equal(all.replaced, 1);
  assert.deepEqual(node.submitTx(small.tx), { ok: true });
  assert.deepEqual(node.submitTx(all.tx), { ok: true });
});

test('attack: a spend of a waiting tag that is no valid replacement is refused before any proof is checked; a replacement costs one check', () => {
  const s = scene();
  const { node, dial } = s;
  const sent = sendOf(s, s.coins.slice(0, 2));
  assert.deepEqual(node.submitTx(sent.tx), { ok: true });
  const next = bump(s, sent);
  const refusedFree = [
    [sent.tx, 'mempool_conflict'],
    [honestQTx({ ledger: node.ledger, inputs: sent.inputs, outputs: sent.outputs, fee: sent.fee }).tx, 'replace_levy'],
    [attackQTx(next.tx, 'cms', (cms) => [sent.tx.cms[0], cms[1]]), 'replace_output_repeat'],
    [sendOf(s, [s.coins[0], s.coins[2]], 500n).tx, 'mempool_conflict'],
  ];
  for (const [tx, reason] of refusedFree) {
    dial.calls = 0;
    assert.deepEqual(node.submitTx(tx), { ok: false, reason });
    assert.equal(dial.calls, 0, `${reason}: no verifier ran`);
  }
  dial.calls = 0;
  assert.deepEqual(node.submitTx(next.tx), { ok: true });
  assert.equal(dial.calls, 1, 'a bump needs a new proof, checked once');
});
