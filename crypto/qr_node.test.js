// The node's chain (C-843 item 4b): the difficulty rule, a block's header bound to its body and
// to the ledger after it, the mempool, and proof pruning 1,000 blocks below the tip (C-831 card
// B). Driven through QNode.acceptBlock, QNode.submitTx and QNode.candidate on a developer node.
import test from 'node:test';
import assert from 'node:assert/strict';
import { QR_REGTEST, RHO_PER_SHE } from './qr/params.js';
import { bitsAfter, bitsRuleOf, BLOCK_INTERVAL_MS, ASERT_HALFLIFE_MS, MIN_BITS, MAX_BITS } from './qr/difficulty.js';
import { blockBody, bodyHolds, bodyAllowed, pruneProofs, pruneDelivery, decodeHeader, headerId, itemDigest, nextBodyRoot, NO_SEAT_ROOT, PROOF_PRUNE_DEPTH, NEXT_DIGEST_BYTES } from './qr/block.js';
import { coinbaseDigest, shareTopTier } from './qr/share_dag.js';
import { HEADER_AHEAD_MS } from './qr/node.js';
import { QMempool } from './qr/mempool.js';
import {
  walletKeys, devNode, honestNodeMiner, honestNodeBlock, attackNodeBlock, attackDagWire, honestDagShare, honestQClaim, honestQTx, honestQReplace, attackQTx,
  referenceProofWire, REFERENCE_SPEND_PROOF_BYTES,
} from './qr/dev_kit.js';

const SHE = RHO_PER_SHE;

// A developer node with a miner (alice). fund(n) mines until n of her shares are final, anchors
// them, claims each into one note in one block and anchors the notes: n spendable coins.
function scene(opts) {
  const { node, clock } = devNode(opts);
  const alice = walletKeys();
  const bob = walletKeys();
  const miner = honestNodeMiner({ node, keys: alice, clock });
  const s = { node, clock, alice, bob, miner };
  s.fund = (n) => {
    while (miner.credits.length < n) miner.mine();
    miner.settle();
    const { d, addr } = alice.address(0);
    const claims = miner.credits.splice(0, n).map((credit) => honestQClaim({ ledger: node.ledger, shares: [credit], addr, fee: 1n }));
    for (const c of claims) assert.deepEqual(node.submitTx(c.tx), { ok: true });
    const mined = miner.mineHeld({ limit: node.ledger.blockBytesLimit() });
    assert.equal(mined.txs.length, n);
    s.claimHeight = node.height;
    miner.settle();
    return claims.map((c) => ({ keys: alice, note: { ...c.note, d }, index: miner.placed(mined, c.tx).positions[0] }));
  };
  s.spend = (coin, fee = 100n, to = bob) => honestQTx({
    ledger: node.ledger, inputs: [coin], fee,
    outputs: [{ addr: to.address(1).addr, value: 1_000n }, { addr: alice.address(2).addr, value: coin.note.value - 1_000n - fee }],
  }).tx;
  return s;
}

test('difficulty follows the parent: on schedule the genesis bits, one bit for every two hours ahead or behind', () => {
  const genesis = { bits: 17 * 65536, timeMs: 1_800_000_000_000n };
  assert.equal(BLOCK_INTERVAL_MS, 90_000n);
  assert.equal(ASERT_HALFLIFE_MS, 7_200_000n);
  const at = (height, offMs = 0n) => bitsAfter(genesis, { height, timeMs: genesis.timeMs + BigInt(height) * BLOCK_INTERVAL_MS + offMs });
  assert.equal(at(0), genesis.bits);
  assert.equal(at(5_000), genesis.bits);
  // Two hours ahead of the schedule: twice the work. Two hours behind: half.
  assert.equal(at(500, -ASERT_HALFLIFE_MS), genesis.bits + 65536);
  assert.equal(at(500, ASERT_HALFLIFE_MS), genesis.bits - 65536);
  // One block interval behind: 90 s / 2 h of a bit, to the nearest 1/65536.
  assert.equal(at(500, BLOCK_INTERVAL_MS), genesis.bits - 819);
  assert.equal(at(500, -BLOCK_INTERVAL_MS), genesis.bits + 819);
  assert.equal(at(500, 100n * ASERT_HALFLIFE_MS), MIN_BITS);
  assert.equal(at(500, -100n * ASERT_HALFLIFE_MS), MAX_BITS);
  // A header's own time does not move its target; it must be after its parent's.
  const rule = bitsRuleOf(genesis);
  const parent = { height: 7, timeMs: genesis.timeMs + 7n * BLOCK_INTERVAL_MS };
  assert.equal(rule(parent, parent.timeMs + 1n), genesis.bits);
  assert.equal(rule(parent, parent.timeMs + 10n * ASERT_HALFLIFE_MS), genesis.bits);
  assert.equal(rule(parent, parent.timeMs), null);
  assert.equal(rule(parent, parent.timeMs - 1n), null);
  assert.throws(() => bitsAfter(genesis, { height: -1, timeMs: 0n }), /qr_difficulty/);
});

test('a block on a node: its header commits to its body, its coinbase, its shares and the ledger after it', () => {
  const s = scene();
  const { node, miner } = s;
  const [coin, other] = s.fund(2);
  assert.equal(node.ledger.credited + [...node.payout.pending.values()].reduce((a, b) => a + b, 0n), node.payout.paid);
  const tx = s.spend(coin);
  assert.deepEqual(node.submitTx(tx), { ok: true });
  // R163: the next block names tx, the block after it holds it. Bob's share, sent now, is seated
  // by the block that names tx and committed by the block that holds it (R163, SY-15 A).
  const share = honestDagShare({ dag: node.dag, keys: s.bob, tier: 0, template: { ...node.block(node.height).template } });
  assert.deepEqual(miner.mine({ seats: [share] }).next, [itemDigest(tx, node.ledger.book)]);
  assert.deepEqual(node.block(node.height).seats.map((w) => headerId(w.header)), [share.id]);
  assert.equal(node.block(node.height).shares.length, 0);
  const mined = miner.mine();
  assert.deepEqual(mined.txs, [tx]);
  assert.equal(node.mempool.size, 0);

  // What the header commits to is what the node now holds.
  const height = node.height;
  const stored = node.block(height);
  // It seats no share, so its seat root is the root of none.
  const state = { ...node.ledger.state(), dagRoot: mined.r.dagRoot, nextRoot: nextBodyRoot(mined.next), seatRoot: NO_SEAT_ROOT, coinbase: coinbaseDigest(mined.wire.coinbase) };
  assert.deepEqual(bodyHolds(stored.header, blockBody([tx], referenceProofWire), state), { ok: true, proofs: true, delivery: true });
  assert.deepEqual(node.stateOf(height), state);
  assert.deepEqual(decodeHeader(stored.header).prev, node.block(height - 1).id);
  assert.deepEqual(node.tip.id, stored.id);
  assert.deepEqual(stored.shares.map((w) => headerId(w.header)), [share.id]);
  assert.equal(stored.seats.length, 0);

  // A header mined over any other template is refused: each part is the chain's, not the miner's.
  const base = { node, keys: s.alice, tier: shareTopTier(QR_REGTEST.genesisBits) };
  const tx2 = s.spend(other);
  assert.deepEqual(node.submitTx(tx2), { ok: true });
  // R163: a block names tx2 first, so the block under attack is one that holds it.
  assert.deepEqual(miner.mine().next, [itemDigest(tx2, node.ledger.book)]);
  s.clock.ms = node.tip.timeMs + 90_000n;
  const before = { height: node.height, pool: node.mempool.size, state: node.ledger.state(), root: node.dag.root, paid: node.payout.paid };
  const refused = (block) => {
    const r = node.acceptBlock(block);
    assert.equal(r.ok, false);
    assert.deepEqual({ height: node.height, pool: node.mempool.size, state: node.ledger.state(), root: node.dag.root, paid: node.payout.paid }, before);
    return r.reason;
  };
  const flip = (b) => { const c = Buffer.from(b); c[0] ^= 1; return c; };
  for (const part of ['coreRoot', 'deliveryRoot', 'proofRoot', 'noteRoot', 'claimRoot', 'lockRoot']) {
    assert.equal(refused(attackNodeBlock(base, 'template', (t) => ({ ...t, [part]: flip(t[part]) })).block), 'block_template', part);
  }
  for (const part of ['items', 'nullifiers', 'claimNullifiers', 'bytes']) {
    assert.equal(refused(attackNodeBlock(base, 'template', (t) => ({ ...t, [part]: t[part] + 1n })).block), 'block_template', part);
  }
  // The honest header with other transactions than it was mined over.
  const honest = honestNodeBlock(base);
  assert.deepEqual(honest.txs, [tx2]);
  assert.equal(refused(attackDagWire(honest.block, 'txs', () => [])), 'block_template');
  // (Held to its header before a proof of it is checked.)
  assert.equal(refused(attackDagWire(honest.block, 'txs', (t) => [attackQTx(t[0], 'fee', (f) => f + 1n)])), 'block_template');
  assert.equal(refused(attackDagWire(honest.block, 'extra', () => 1)), 'malformed:block');
  assert.equal(refused({ ...honest.wire, shares: [] }), 'malformed:block');
  // A header too far ahead of the node's clock waits; the same block is taken in time.
  s.clock.ms = decodeHeader(honest.block.header).timeMs - HEADER_AHEAD_MS - 1n;
  assert.equal(refused(honest.block), 'block_time_ahead');
  s.clock.ms += 1n;
  assert.equal(node.acceptBlock(honest.block).ok, true);
  assert.equal(node.mempool.size, 0);
});

test('the mempool holds what the ledger would take: first seen keeps a nullifier, mined and stale transactions leave', () => {
  const s = scene();
  const { node, miner } = s;
  const [a, b, c] = s.fund(3);
  const txA = s.spend(a, 100n);
  assert.deepEqual(node.submitTx(txA), { ok: true });
  assert.deepEqual(node.submitTx(txA), { ok: false, reason: 'mempool_conflict' });
  // What the ledger refuses never enters.
  assert.match(node.submitTx(attackQTx(s.spend(b), 'fee', (f) => f + 1n)).reason, /^spend_proof:/);
  assert.equal(node.submitTx({ kind: 'nothing' }).ok, false);
  assert.equal(node.mempool.size, 1);

  // The selection: most levy per byte first, within the byte limit.
  const txB = s.spend(b, 300n);
  const txC = s.spend(c, 200n);
  assert.deepEqual(node.submitTx(txB), { ok: true });
  assert.deepEqual(node.submitTx(txC), { ok: true });
  assert.deepEqual(node.mempool.select(), [txB, txC, txA]);
  const one = node.mempool.entries[0].bytes;
  assert.ok(one > REFERENCE_SPEND_PROOF_BYTES);
  assert.deepEqual(node.mempool.select(2 * one), [txB, txC]);
  assert.deepEqual(node.mempool.select(one - 1), []);

  // A block takes two; they leave the mempool and the third stays. (R163: the limit bounds the
  // list a block names; the block after it holds that list. SY-27 A: the limit is that block's
  // room too, for what it holds and its list's digests. ME P3-1: the builder sets aside a
  // digest's room for the third first, so with room for the two and one digest it holds the
  // two and names the third.)
  const named = miner.mine({ limit: 2 * one });
  assert.deepEqual(named.txs, []);
  assert.deepEqual(named.next, [txB, txC].map((t) => itemDigest(t, node.ledger.book)));
  const mined = miner.mine({ limit: 2 * one + NEXT_DIGEST_BYTES });
  assert.deepEqual(mined.next, [itemDigest(txA, node.ledger.book)]);
  assert.deepEqual(mined.txs, [txB, txC]);
  assert.deepEqual(node.mempool.select(), [txA]);
  // A transaction whose anchor has grown too old is dropped when the next block arrives.
  for (let i = 0; i < 80 && node.mempool.size > 0; i++) miner.mine({ limit: 0 });
  assert.equal(node.mempool.size, 0);
  assert.equal(node.ledger.checkBlock([txA]).reason, 'anchor_unknown');
  assert.equal(node.mempool.bytes, 0);
  assert.equal(node.mempool.keys.size, 0);
});

test('a full mempool makes room only for a transaction that pays more per byte', () => {
  const s = scene();
  const { node } = s;
  const coins = s.fund(4);
  const txs = [300n, 200n, 400n, 100n].map((fee, i) => s.spend(coins[i], fee));
  // (Room for two spends and not three: a spend is counted at 472,734 bytes, its proof at the
  // size measured over SHA-384, C-899.)
  const pool = new QMempool({ ledger: node.ledger, maxBytes: 1_000_000 });
  assert.deepEqual(pool.add(txs[0]), { ok: true });
  assert.deepEqual(pool.add(txs[1]), { ok: true });
  // Full: a richer one pushes out the poorest, a poorer one is refused.
  assert.deepEqual(pool.add(txs[2]), { ok: true });
  assert.deepEqual(pool.select(), [txs[2], txs[0]]);
  assert.deepEqual(pool.add(txs[3]), { ok: false, reason: 'mempool_full' });
  assert.equal(pool.size, 2);
  assert.ok(pool.bytes <= 1_000_000 && pool.bytes > 900_000);
  assert.throws(() => new QMempool({ ledger: node.ledger, maxBytes: 0 }), /qr_mempool/);
});

test('the mempool tells of each transaction it holds no more, once, whatever the reason, and of no other', () => {
  const s = scene();
  const { node, miner } = s;
  const [a, b, c, d, e] = s.fund(5);
  const out = [];
  const poolOf = (more = {}) => {
    const pool = new QMempool({ ledger: node.ledger, ...more });
    pool.onOut = (tx) => out.push(tx);
    return pool;
  };
  const told = (txs, why) => {
    assert.equal(out.length, txs.length, why);
    txs.forEach((tx, i) => assert.equal(out[i], tx, why));
    out.length = 0;
  };

  // Out to make room (room for two spends and not three), and replaced.
  const full = poolOf({ maxBytes: 1_000_000 });
  const outputs = [{ addr: s.bob.address(1).addr, value: 1_000n }, { addr: s.alice.address(2).addr, value: a.note.value - 1_300n }];
  const first = honestQTx({ ledger: node.ledger, inputs: [a], outputs, fee: 300n }).tx;
  const low = s.spend(b, 200n);
  const high = s.spend(c, 400n);
  assert.deepEqual([full.add(first), full.add(low)], [{ ok: true }, { ok: true }]);
  told([], 'taken');
  assert.deepEqual(full.add(high), { ok: true });
  told([low], 'out to make room');
  assert.deepEqual(full.add(s.spend(d, 100n)), { ok: false, reason: 'mempool_full' });
  assert.deepEqual(full.add(s.spend(a, 300n)), { ok: false, reason: 'replace_levy' });
  told([], 'refused on the way in');
  const next = honestQReplace({ ledger: node.ledger, inputs: [a], outputs, fee: 300n, replaced: 0 }).tx;
  assert.deepEqual(full.add(next), { ok: true });
  told([first], 'replaced');

  // One that listens and fails changes nothing.
  full.onOut = () => { throw new Error('listener'); };
  const richest = s.spend(d, 2_000n);
  assert.deepEqual(full.add(richest), { ok: true });
  assert.deepEqual([full.size, full.entries.some((x) => x.tx === richest), full.bytes], [2, true, full.entries.reduce((sum, x) => sum + x.bytes, 0)]);

  // After a block: the mined one and the one whose coin another spent; what stays is not told.
  const after = poolOf();
  const mined = s.spend(a);
  const other = s.spend(b);
  const rival = s.spend(b, 150n);
  const stays = s.spend(c);
  for (const tx of [mined, rival, stays]) assert.deepEqual(after.add(tx), { ok: true });
  for (const tx of [mined, other]) assert.deepEqual(node.submitTx(tx), { ok: true });
  miner.mineHeld({ limit: node.ledger.blockBytesLimit() });
  assert.equal(node.mempool.size, 0);
  assert.equal(after.afterBlock(), 2);
  told([mined, rival], 'mined, and spent by another');
  assert.equal(after.afterBlock(), 0);
  told([], 'nothing more to drop');
  assert.deepEqual(after.entries.map((x) => x.tx), [stays]);

  // After a reorg: what the ledger takes no more, and what there is no room for now. What is
  // held again is not told, nor is one of the left blocks that is not taken.
  const back = poolOf();
  const [p, q, r] = [s.spend(c, 120n), s.spend(d, 200n), s.spend(e, 300n)];
  for (const tx of [p, q]) assert.deepEqual(back.add(tx), { ok: true });
  assert.deepEqual(node.submitTx(p), { ok: true });
  miner.mineHeld({ limit: node.ledger.blockBytesLimit() });
  assert.equal(back.afterReorg([r, mined]), 1);
  told([p], 'mined on the new chain');
  assert.deepEqual(back.entries.map((x) => x.tx), [q, r]);
  back.maxBytes = back.entries[0].bytes + 10;
  assert.equal(back.afterReorg(), 0);
  told([q], 'no room for it beside a richer one');
  assert.equal(back.add(q).reason, 'mempool_full');
  back.maxBytes = 1;
  back.afterReorg();
  told([r], 'no room for it at all');

  // Too old: its anchor holds no more.
  back.maxBytes = 1_000_000;
  assert.deepEqual(back.add(q), { ok: true });
  for (let i = 0; i < 80 && back.size > 0; i++) {
    miner.mine({ limit: 0 });
    back.afterBlock();
  }
  assert.equal(back.size, 0);
  told([q], 'too old');
});

test('proofs are dropped only 1,000 blocks below the tip, and a newer block without its proofs is refused', () => {
  const s = scene();
  const { node, miner } = s;
  assert.equal(PROOF_PRUNE_DEPTH, 1000);
  const [coin] = s.fund(1);
  const tx = s.spend(coin);
  assert.deepEqual(node.submitTx(tx), { ok: true });
  miner.mineIn([tx]);
  const height = node.height;
  const whole = node.block(height).body;
  const noProofs = pruneProofs(whole);
  const state = node.stateOf(height);
  const header = node.block(height).header;

  while (node.height < height + PROOF_PRUNE_DEPTH - 1) miner.mine();
  // 999 blocks below the tip: the block must be whole.
  node.pruneProofs();
  assert.equal(node.block(height).body.proofRoot, undefined);
  assert.equal(node.block(height).body.items[0].proof.length > 0, true);
  assert.deepEqual(node.checkBody(height, whole), { ok: true, proofs: true, delivery: true });
  assert.deepEqual(node.checkBody(height, noProofs), { ok: false, reason: 'proofs_pruned_early' });
  assert.deepEqual(node.checkBody(height, pruneDelivery(noProofs)), { ok: false, reason: 'proofs_pruned_early' });
  assert.deepEqual(node.checkBody(height, pruneDelivery(whole)), { ok: false, reason: 'delivery_pruned_early' });
  assert.deepEqual(bodyAllowed(header, noProofs, state, height, height), { ok: false, reason: 'proofs_pruned_early' });
  // The claim block below it is already 1,000 deep and was pruned.
  assert.ok(s.claimHeight < height);
  assert.notEqual(node.block(s.claimHeight).body.proofRoot, undefined);
  assert.equal(node.block(s.claimHeight).body.items[0].proof, undefined);

  // 1,000 blocks below the tip: the proofs may go, the root stays under the header.
  miner.mine();
  assert.deepEqual(node.checkBody(height, noProofs), { ok: true, proofs: false, delivery: true });
  assert.deepEqual(node.checkBody(height, whole), { ok: true, proofs: true, delivery: true });
  // The node has done so by itself (C-1194): the job is marked done up to this block.
  assert.equal(node.store.prunedTo(), height);
  const kept = node.block(height).body;
  assert.equal(kept.items[0].proof, undefined);
  assert.deepEqual(kept.proofRoot, noProofs.proofRoot);
  assert.deepEqual(bodyHolds(header, kept, state), { ok: true, proofs: false, delivery: true });
  assert.equal(node.pruneProofs(), 0);
  // A body that is not this block's is refused at any depth; so is a height the node has not.
  assert.deepEqual(node.checkBody(height, { ...noProofs, proofRoot: state.noteRoot }), { ok: false, reason: 'body_root' });
  assert.deepEqual(node.checkBody(height - 1, noProofs), { ok: false, reason: 'body_root' });
  assert.deepEqual(node.checkBody(node.height + 1, noProofs), { ok: false, reason: 'body_height' });
  // The newest blocks are whole.
  assert.equal(node.block(node.height).body.proofRoot, undefined);
  assert.equal(node.block(height + 1).body.proofRoot, undefined);
});
