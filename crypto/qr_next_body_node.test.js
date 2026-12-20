// R163 on QUILL, the canonical body (Owner ruling SY-12 A, C-947; SY-13 A, C-948: the share
// format stays, the only new bytes are the next-body root in the template; SY-14 A, C-949: the
// rule covers the body's transactions only; SY-27 A, C-1003: the next block may hold any part
// of the list, in the order named). Each block's template commits the digests of the
// transactions the next block may hold, in the canonical order (most levy per byte first, equal
// rates by digest); the block carries the list, and its bytes count toward the block's size. A
// child holds a part of that list, in the order named and in the canonical order, or no
// transaction at all (owner ruling C-859, D8 choice B). A list no one can meet in full (a
// transaction no one holds, one that no longer holds, a list out of order or over the room)
// costs its child only what cannot be held. A node pins the part of its tip's list the child can
// hold until the child is built: no replacement and no richer transaction puts one out (what is
// named past that room is held as any other, ME P2-1), and a list names only
// what still holds at the block after next. Checked where it is used: through the node,
// between peers, across a restart and a sync.
import test from 'node:test';
import assert from 'node:assert/strict';
import { itemDigest, nextBodyRoot, NO_NEXT_ROOT } from './qr/block.js';
import { MemoryStore } from './qr/store.js';
import { shareTopTier } from './qr/share_dag.js';
import { walletKeys, devNode, honestNodeMiner, honestQClaim, honestQTx, honestQReplace, honestQBatch, honestNodeBlock, attackNodeBlock, attackServed, honestQLockTx, honestLockStates, honestQReserve, attackQTx } from './qr/dev_kit.js';
import { blockBytes } from './qr/ledger.js';
import { referenceProofBytes, referenceVerifySpend, referenceVerifyBatch, referenceVerifyClaim, referenceVerifyReserve } from './qr/dev_kit.js';
import { settled, same, newClock, closePeers, peerNode, join } from './qr_dev/peer_kit.js';
import { PEER, peerFrame, peerSay, peerBlockMost } from './qr/peer.js';
import { MAX_NEXT_ITEMS, NEXT_DIGEST_BYTES, bodyRoot, bodyHolds } from './qr/block.js';
import { sizeMedian, SIZE_FLOOR_BYTES } from './qr/params.js';
import { QMempool } from './qr/mempool.js';

test.after(closePeers);

// A node with a miner that holds 32 final credits: three claims of them, each its own fee, and
// a fourth held back (`spare`).
function scene({ store, mempoolBytes } = {}) {
  const { node, clock } = devNode({ ...(store ? { store } : {}), ...(mempoolBytes ? { mempoolBytes } : {}) });
  const keys = walletKeys();
  const miner = honestNodeMiner({ node, keys, clock });
  while (miner.credits.length < 32) miner.mine();
  miner.settle();
  const to = keys.address(0);
  // A claim names the claim tree as the last block left it: `anchorAt` is that block.
  const anchorAt = node.ledger.freshAnchor().height;
  const claims = [10n, 30n, 20n].map((fee) => honestQClaim({ ledger: node.ledger, shares: miner.credits.splice(0, 8), addr: to.addr, fee }).tx);
  const spare = honestQClaim({ ledger: node.ledger, shares: miner.credits.splice(0, 8), addr: to.addr, fee: 1n }).tx;
  const digest = (tx) => itemDigest(tx, node.ledger.book);
  return { node, clock, keys, miner, claims, spare, digest, anchorAt };
}
const mineOn = (s, broken) => {
  const timeMs = s.node.tip.timeMs + 90_000n;
  s.clock.ms = timeMs;
  const opts = { node: s.node, keys: s.keys, timeMs, tier: shareTopTier(s.node.dag.bitsRule(s.node.tip, timeMs)) };
  return broken ? attackNodeBlock(opts, ...broken) : honestNodeBlock(opts);
};

// Transactions by digest: an assertion on these prints digests, never whole proofs.
const ids = (s, txs) => txs.map((tx) => s.digest(tx).toString('hex'));

test('a transaction sent now is named by the next block and held by the one after; the list is under the template', () => {
  const s = scene();
  assert.deepEqual(s.node.submitTx(s.claims[0]), { ok: true });
  const naming = s.miner.mine();
  assert.deepEqual(naming.txs, [], 'the tip named nothing, so this block holds nothing');
  assert.deepEqual(naming.block.next, [s.digest(s.claims[0])]);
  assert.ok(naming.block.template.nextRoot.equals(nextBodyRoot([s.digest(s.claims[0])])));
  assert.deepEqual(s.node.nextList(), [s.digest(s.claims[0])]);
  // The list's digests count toward the naming block's bytes (C-1003, PROT F2): 48 for each,
  // a body without its proofs included: its count may not leave them out.
  assert.equal(naming.block.template.bytes, 48n);
  assert.equal(s.node.ledger.checkBlock([], 47, 48).reason, 'block_bytes_claim');
  assert.equal(s.node.ledger.checkBlock([], 48, 48).ok, true);
  assert.throws(() => s.node.ledger.checkBlock([], null, -1), /qr_ledger_listed/);
  // `held` is for a mempool's whole transactions only: a boolean, never beside a count of a body
  // without its proofs.
  assert.throws(() => s.node.ledger.checkBlock([], 0, 0, true), /qr_ledger_held/);
  assert.throws(() => s.node.ledger.checkBlock([], null, 0, 1), /qr_ledger_held/);
  assert.throws(() => s.node.ledger.checkBlock([], null, 0, 'true'), /qr_ledger_held/);
  // A whole transaction, its proof there, checked as one of a body without proofs is malformed.
  const whole = s.claims[1];
  assert.equal(s.node.ledger.checkBlock([whole], blockBytes([whole], referenceProofBytes)).reason, 'malformed:pruned_proof');
  const holding = s.miner.mine();
  assert.deepEqual(holding.txs, [s.claims[0]]);
  assert.deepEqual(holding.block.next, []);
  assert.ok(holding.block.template.nextRoot.equals(NO_NEXT_ROOT));
  assert.equal(s.node.mempool.size, 0);
  // A body is held to its header with the root its block named, never a default: a state that
  // names none is refused, and another root does not hold.
  const h = s.node.height - 1;
  const { body } = s.node.block(h);
  const state = s.node.stateOf(h);
  assert.deepEqual(bodyHolds(s.node.block(h).header, body, state), { ok: true, proofs: true, delivery: true });
  const { nextRoot, ...none } = state;
  assert.ok(nextRoot.equals(naming.block.template.nextRoot));
  assert.throws(() => bodyRoot(body, none), /qr_bytes48:next_root/);
  assert.equal(bodyHolds(s.node.block(h).header, body, { ...state, nextRoot: NO_NEXT_ROOT }).reason, 'body_root');
});

test('the list is in the canonical order: most levy per byte first, equal rates by digest, never by arrival', () => {
  const s = scene();
  for (const tx of s.claims) assert.deepEqual(s.node.submitTx(tx), { ok: true });
  const naming = s.miner.mine();
  // Three claims of one size: their fees, 30, 20 and 10, give the order.
  const order = [s.claims[1], s.claims[2], s.claims[0]];
  assert.deepEqual(naming.block.next, order.map(s.digest));
  assert.deepEqual(s.miner.mine().txs, order);
});

test('a child may hold any part of the list in the order named (SY-27 A); one that holds another order, or what was not named, is refused', () => {
  const s = scene();
  for (const tx of s.claims) assert.deepEqual(s.node.submitTx(tx), { ok: true });
  s.miner.mine();
  const named = s.node.nextList();
  const order = [s.claims[1], s.claims[2], s.claims[0]];
  assert.deepEqual(named, order.map(s.digest));
  // All three, the first two swapped: out of the order named.
  assert.equal(s.node.acceptBlock(mineOn(s, ['txs', (txs) => [txs[1], txs[0], txs[2]]]).block).reason, 'body_order');
  // One the parent did not name, beside two it did.
  assert.equal(s.node.acceptBlock(mineOn(s, ['txs', (txs) => [txs[0], txs[1], s.spare]]).block).reason, 'next_body');
  // The empty block (C-859) and any part in the order named are valid: here the first and the
  // last, the middle one left to wait.
  const part = mineOn(s, ['txs', (txs) => [txs[0], txs[2]]]);
  assert.deepEqual(ids(s, part.block.txs), ids(s, [order[0], order[2]]));
  assert.equal(s.node.acceptBlock(part.block).ok, true);
  assert.equal(s.node.mempool.size, 1);
  // The one left is named again by the next honest block and held by the one after.
  assert.deepEqual(s.miner.mine().next, [s.digest(order[1])]);
  assert.deepEqual(ids(s, s.miner.mine().txs), ids(s, [order[1]]));
});

test('attack: a block whose list is not the one its template names is refused (next_list)', () => {
  const s = scene();
  for (const tx of s.claims) assert.deepEqual(s.node.submitTx(tx), { ok: true });
  const h = s.node.height;
  // The template names the honest list; the block carries a shorter one.
  const cut = mineOn(s);
  assert.equal(s.node.acceptBlock({ ...cut.block, next: cut.block.next.slice(1) }).reason, 'next_list');
  // The block carries the honest list; the template names another root.
  const root = mineOn(s, ['template', (t) => ({ ...t, nextRoot: NO_NEXT_ROOT })]);
  assert.equal(s.node.acceptBlock(root.block).reason, 'next_list');
  // A digest named twice.
  const twice = mineOn(s, ['next', (next) => [next[0], next[0]]]);
  assert.equal(s.node.acceptBlock(twice.block).reason, 'next_list');
  // The payout, asked directly, holds the list to its root by itself.
  const { txs, ...direct } = mineOn(s).block;
  assert.equal(s.node.payout.applyBlock(txs, { ...direct, next: direct.next.slice(1) }).reason, 'next_list');
  // A template whose bytes leave the list's digests out (C-1003, PROT F2).
  const uncounted = mineOn(s, ['template', (t) => ({ ...t, bytes: t.bytes - 48n * 3n })]);
  assert.equal(s.node.acceptBlock(uncounted.block).reason, 'block_template');
  assert.equal(s.node.height, h);
});

test('a parent that names a list out of the canonical order, or a transaction no one has, costs its child only what cannot be held', () => {
  const s = scene();
  for (const tx of s.claims) assert.deepEqual(s.node.submitTx(tx), { ok: true });
  // Its maker named the three in arrival order (fees 10, 30, 20). The parent is valid: its
  // list is only digests.
  const parent = mineOn(s, ['next', () => s.claims.map(s.digest)]);
  assert.equal(s.node.acceptBlock(parent.block).ok, true);
  assert.equal(s.node.acceptBlock(mineOn(s, ['txs', () => s.claims]).block).reason, 'body_order');
  // Two in the canonical order (fee 30 before fee 10), but against the order named.
  assert.equal(s.node.acceptBlock(mineOn(s, ['txs', () => [s.claims[1], s.claims[0]]]).block).reason, 'next_body');
  // The honest child holds the part that keeps both orders, walking the list as named: the
  // first, at fee 10; the two richer ones after it would break the canonical order. It names
  // those two again, in the canonical order, and its child holds them.
  const child = s.miner.mine();
  assert.deepEqual(ids(s, child.txs), ids(s, [s.claims[0]]));
  assert.deepEqual(child.next, [s.claims[1], s.claims[2]].map(s.digest));
  assert.deepEqual(ids(s, s.miner.mine().txs), ids(s, [s.claims[1], s.claims[2]]));
  // A block that names a digest no one holds, then the spare claim: its child holds the spare.
  assert.deepEqual(s.node.submitTx(s.spare), { ok: true });
  const ghost = mineOn(s, ['next', (n) => [Buffer.alloc(48, 7), ...n]]);
  assert.equal(s.node.acceptBlock(ghost.block).ok, true);
  assert.deepEqual(s.node.nextList().length, 2);
  assert.deepEqual(ids(s, s.miner.mine().txs), ids(s, [s.spare]));
});

test('a node that took the parent from a peer, whole or in short form, builds the child the parent named', async () => {
  const clock = newClock();
  const [a, b] = [await peerNode(clock), await peerNode(clock)];
  await join(a, b);
  const coins = a.fund(1);
  await settled(() => same(a, b), 'one chain');
  const spend = a.spend(coins[0]);
  assert.deepEqual(a.peers.submitTx(spend), { ok: true });
  await settled(() => b.node.mempool.size === 1, 'the spend relayed');
  const naming = a.mine();
  assert.deepEqual(naming.next, [itemDigest(spend, a.node.ledger.book)]);
  await settled(() => same(a, b), 'the naming block at b');
  assert.deepEqual(b.node.nextList(), naming.next);
  const child = b.mine();
  assert.deepEqual(child.txs, [spend]);
  await settled(() => same(a, b), 'the child at a');
  assert.deepEqual([a.faults(), b.faults()], [[], []]);
});

test('the list is kept with the block: a node opened again on its store, and a node that syncs the chain, build the named child', () => {
  const store = new MemoryStore();
  const s = scene({ store });
  assert.deepEqual(s.node.submitTx(s.claims[0]), { ok: true });
  s.miner.mine();
  const named = s.node.nextList();
  assert.equal(named.length, 1);
  // Opened again on the same store.
  const again = devNode({ store, clock: s.clock }).node;
  assert.deepEqual(again.nextList(), named);
  assert.deepEqual(again.payout.next, named);
  assert.throws(() => again.payout.load({ ...again.payout.dump(), next: [Buffer.alloc(47)] }), /qr_payout_load/);
  assert.deepEqual(again.submitTx(s.claims[0]), { ok: true });
  const m2 = honestNodeMiner({ node: again, keys: s.keys, clock: s.clock });
  assert.deepEqual(m2.mine().txs, [s.claims[0]]);
  // A node that syncs the chain from it.
  const fresh = devNode({ clock: s.clock }).node;
  const serve = (h) => again.serve(h);
  const synced = fresh.syncChain(again.headers(1, again.height), serve);
  assert.equal(synced.ok, true, synced.reason);
  assert.deepEqual(fresh.nextList(), again.nextList());
  // A served block whose list was changed is refused, and the sync with it.
  const other = devNode({ clock: s.clock }).node;
  const top = again.height;
  const bad = other.syncChain(again.headers(1, top), (h) => (h === top - 1 ? attackServed(again.serve(h), 'next', (n) => [...n, Buffer.alloc(48, 1)]) : again.serve(h)));
  assert.deepEqual([bad.ok, bad.reason, bad.height], [false, 'next_list', top - 1]);
});

test('a block that names a list is served within the bound a peer gives it from its head; a list longer than a block can hold is refused', () => {
  const s = scene();
  for (const tx of [...s.claims, s.spare]) assert.deepEqual(s.node.submitTx(tx), { ok: true });
  const naming = s.miner.mine();
  assert.equal(naming.next.length, 4);
  const h = s.node.height;
  const sizes = s.node.sizes(h);
  assert.equal(sizes.next, 4);
  // It holds none: its template counts the list's four digests, and sizes() the transactions.
  assert.equal(naming.block.template.bytes, 4n * 48n);
  assert.equal(sizes.bytes, 0);
  const wire = peerFrame(peerSay.block(h, s.node.serve(h)));
  const most = peerBlockMost(sizes.shares, sizes.txs, sizes.bytes, sizes.next, sizes.seats);
  assert.ok(wire.length <= most && most <= wire.length + 1024, `${wire.length} of ${most}`);
  // The largest message counts the longest list a block may name, and the most seats a block
  // may name (1,024 shares, each whole: SY-15 A).
  assert.equal(PEER.maxMessage, peerBlockMost(1024, MAX_NEXT_ITEMS, 48 * 1024 * 1024, MAX_NEXT_ITEMS, 1024));
  // No block names more transactions than a fresh block can hold.
  const fill = (n) => Array.from({ length: n }, (_, i) => { const d = Buffer.alloc(48); d.writeUInt32LE(i + 1); return d; });
  assert.equal(s.node.acceptBlock(mineOn(s, ['next', () => fill(MAX_NEXT_ITEMS + 1)]).block).reason, 'next_list');
  const full = mineOn(s, ['next', () => fill(MAX_NEXT_ITEMS)]);
  assert.equal(s.node.acceptBlock(full.block).ok, true);
});

test('a list names only what still holds at the block after next: a claim whose anchor leaves the window then is not named (C-1003, PROT F1)', () => {
  const s = scene();
  // The claims are anchored at the root the tip left; mine on until that root is the oldest the
  // next block may use, so the block after it may not.
  const at = s.anchorAt;
  while (s.node.height + 1 - at < 73) s.miner.mine();
  assert.deepEqual(s.node.submitTx(s.claims[0]), { ok: true });
  const naming = s.miner.mine();
  assert.deepEqual(naming.next, [], 'its child could not hold it');
  // It no longer holds now, and goes.
  assert.equal(s.node.mempool.size, 0);
});

// A node with two locks of the smallest unit made in epoch 0, epoch 0 run out and epoch 1 begun
// by a deposit: the locks may be withdrawn (as in qr_withdraw_unnamed_node). Three coins more
// (`spare`), and `lock(coin)`: a deposit of one lock of it, mined; the height of the block that
// holds it. `verifiers`: as devNode takes them.
function reserveScene({ verifiers } = {}) {
  const { node, clock } = devNode({ verifiers });
  const { ledger } = node;
  const keys = walletKeys();
  const miner = honestNodeMiner({ node, keys, clock });
  let at = 10;
  const fresh = () => keys.address((at += 1));
  const send = (...txs) => {
    for (const tx of txs) assert.deepEqual(node.submitTx(tx), { ok: true });
    const mined = miner.mineIn(txs, { limit: ledger.blockBytesLimit() });
    miner.settle();
    return { r: mined.r, at: txs.map((tx) => miner.placed(mined, tx)) };
  };
  while (miner.credits.length < 40) miner.mine();
  miner.settle();
  const to = keys.address(0);
  const claims = Array.from({ length: 5 }, () => honestQClaim({ ledger, shares: miner.credits.splice(0, 8), addr: to.addr, fee: 10n }));
  const claimed = send(...claims.map((c) => c.tx));
  const coins = claims.map((c, i) => ({ keys, note: { ...c.note, d: to.d }, index: claimed.at[i].positions[0] }));
  const owner = fresh();
  const lockTx = honestQLockTx({ ledger, inputs: [coins[0]], locks: 2, unit: 0, owner: owner.addr, changeAddr: fresh().addr, fee: 100n });
  const locked = send(lockTx.tx);
  const held = honestLockStates({ built: lockTx, positions: locked.at[0].lockPositions, terms: locked.r.lockTerms, keys, d: owner.d });
  while (!ledger.reserveEpoch().waiting) miner.mine();
  const lock = (coin) => {
    const { tx } = honestQLockTx({ ledger, inputs: [coin], locks: 1, unit: 0, owner: fresh().addr, changeAddr: fresh().addr, fee: 100n });
    assert.deepEqual(node.submitTx(tx), { ok: true });
    miner.mineIn([tx], { limit: ledger.blockBytesLimit() });
    return node.height;
  };
  lock(coins[1]);
  return { node, clock, ledger, miner, fresh, held, lock, spare: coins.slice(2), digest: (tx) => itemDigest(tx, ledger.book) };
}

test('a list names a Reserve transaction only while both its anchors hold at the block after next: a withdrawal whose note or lock anchor leaves the window then is not named (C-1003, PROT F1; CA round 7 P3-3)', () => {
  const s = reserveScene();
  const { node, ledger, miner } = s;
  const hex = (list) => list.map((d) => d.toString('hex'));
  // Three anchors, as a withdrawal names them: the note tree and the lock tree as they stood at
  // each. Each is the last anchor kept (every ANCHOR_STEP blocks) before a deposit that grows
  // both trees: the anchor after it has other roots, so an anchor leaves the window on its own,
  // not under a root a newer anchor still shows.
  const anchors = [];
  for (const coin of s.spare) {
    const height = Math.floor((s.lock(coin) - 1) / 8) * 8;
    while (ledger.newestAnchor().height < height) miner.mine();
    anchors.push(ledger.newestAnchor());
    assert.equal(anchors.at(-1).height, height);
  }
  const [a0, a1, a2] = anchors;
  assert.ok(a0.size < a1.size && a1.size < a2.size && a0.lockSize < a1.lockSize && a1.lockSize < a2.lockSize, 'each deposit grew both trees');
  assert.ok(s.held.every((lock) => lock.index < a0.lockSize), 'the locks are under every anchor');
  // A withdrawal with its note anchor at `note` and its lock anchor at `lock` (newest: the
  // newest anchor the next block may use).
  const withdraw = (lock, note, lockAt) => {
    const newest = ledger.newestAnchor();
    return honestQReserve({ ledger, mode: 'withdraw', lock, addr: s.fresh().addr, fee: 100n, anchorSize: (note ?? newest).size, lockAnchorSize: (lockAt ?? newest).lockSize }).tx;
  };
  // Mine until the next block is `gap` blocks on from anchor `a`: at 73 it is the oldest the
  // next block may use, and the block after it may not.
  const upTo = (a, gap) => {
    while (node.height + 1 - a.height < gap) miner.mine();
    assert.equal(node.height + 1 - a.height, gap);
  };
  const naming = (tx) => {
    assert.deepEqual(node.submitTx(tx), { ok: true });
    return miner.mine();
  };
  // Inside the boundary: both anchors still hold at the block after next; the next block names
  // it, and its child holds it.
  upTo(a0, 72);
  const inside = withdraw(s.held[0], a0, a0);
  assert.deepEqual(hex(naming(inside).next), hex([s.digest(inside)]));
  // At the boundary, both anchors at a0: the next block may hold it, the block after it may not.
  const both = withdraw(s.held[1], a0, a0);
  const child = naming(both);
  assert.deepEqual(hex(child.txs.map(s.digest)), hex([s.digest(inside)]), 'the named withdrawal is held');
  assert.deepEqual(child.next, [], 'its child could not hold it');
  assert.equal(node.mempool.size, 0);
  // Its note anchor at the boundary, its lock anchor the newest: not named.
  upTo(a1, 73);
  assert.deepEqual(naming(withdraw(s.held[1], a1, null)).next, [], 'the note anchor leaves');
  assert.equal(node.mempool.size, 0);
  // Its lock anchor at the boundary, its note anchor the newest: not named.
  upTo(a2, 73);
  assert.deepEqual(naming(withdraw(s.held[1], null, a2)).next, [], 'the lock anchor leaves');
  assert.equal(node.mempool.size, 0);
  // The lock was never spent: a withdrawal of it on the newest anchors is named.
  const last = withdraw(s.held[1], null, null);
  assert.deepEqual(hex(naming(last).next), hex([s.digest(last)]));
});

test('a conflict offered in the open costs no Reserve proof check: a held Reserve transaction is checked by the rules alone in the walk (PROT round 10 P1-1, CA P2-1)', () => {
  // Every Reserve proof the node reads is counted.
  let calls = 0;
  const verifyReserve = (pub, proof) => {
    calls += 1;
    return referenceVerifyReserve(pub, proof);
  };
  const s = reserveScene({ verifiers: { verifyReserve } });
  const { node, ledger, miner } = s;
  const withdraw = (lock) => honestQReserve({ ledger, mode: 'withdraw', lock, addr: s.fresh().addr, fee: 100n }).tx;
  // Both locks' withdrawals held, and named by the tip.
  const held = s.held.map(withdraw);
  for (const tx of held) assert.deepEqual(node.submitTx(tx), { ok: true });
  const hex = (list) => new Set(list.map((d) => d.toString('hex')));
  assert.deepEqual(hex(miner.mine().next), hex(held.map(s.digest)));
  // Another withdrawal of the first lock, in the open (the verifier memo off): a conflict with a
  // named one, refused before its own proof is read, and no held proof is read again.
  const again = withdraw(s.held[0]);
  const at = calls;
  assert.deepEqual(node.verifyAnew(() => node.submitTx(again)), { ok: false, reason: 'replace_named' });
  assert.equal(calls - at, 0);
});

// Two coins for the miner's keys: claims of two fresh credits, mined.
function coins(s) {
  while (s.miner.credits.length < 2) s.miner.mine();
  s.miner.settle();
  const to = s.keys.address(0);
  const claims = s.miner.credits.splice(0, 2).map((credit) => honestQClaim({ ledger: s.node.ledger, shares: [credit], addr: to.addr, fee: 1n }));
  for (const c of claims) assert.deepEqual(s.node.submitTx(c.tx), { ok: true });
  const mined = s.miner.mineHeld({ limit: s.node.ledger.blockBytesLimit() });
  s.miner.settle();
  return claims.map((c) => ({ keys: s.keys, note: { ...c.note, d: to.d }, index: s.miner.placed(mined, c.tx).positions[0] }));
}

test('the builder reads the proofs of the child it builds: a held transaction with another transaction\'s proof is refused (ME round 10 ME10-1)', () => {
  const s = scene();
  const [c0, c1] = coins(s);
  const bob = walletKeys();
  const sendOf = (coin) => honestQTx({ ledger: s.node.ledger, inputs: [coin], outputs: [{ addr: bob.address(1).addr, value: 1_000n }, { addr: s.keys.address(2).addr, value: coin.note.value - 1_100n }], fee: 100n }).tx;
  const sent = sendOf(c0);
  const other = sendOf(c1);
  assert.deepEqual(s.node.submitTx(sent), { ok: true });
  assert.deepEqual(s.miner.mine().next, [s.digest(sent)]);
  // The child the builder makes holds the send. The same child with the send's proof swapped
  // for the other send's (one field; the digest, which the proof is not part of, still matches
  // the list) goes through the builder's own check (QPayout.candidate), which reads proofs.
  const swapped = attackQTx(sent, 'proof', () => other.proof);
  assert.deepEqual(ids(s, s.node.candidate({ timeMs: s.node.tip.timeMs + 90_000n }).txs), ids(s, [sent]));
  assert.throws(() => mineOn(s, ['txs', (txs) => txs.map((tx) => (tx === sent ? swapped : tx))]), /qr_build_candidate:spend_proof/);
});

test('the transactions the tip named are pinned until the child is built: a replacement of one is refused (replace_named)', () => {
  const s = scene();
  const inputs = coins(s);
  const bob = walletKeys();
  const total = inputs.reduce((sum, c) => sum + c.note.value, 0n);
  const outputs = [{ addr: bob.address(1).addr, value: 1_000n }, { addr: s.keys.address(2).addr, value: total - 1_000n - 100n }];
  const sent = honestQTx({ ledger: s.node.ledger, inputs, outputs, fee: 100n });
  assert.deepEqual(s.node.submitTx(sent.tx), { ok: true });
  // Before it is named, a replacement takes its place.
  const first = honestQReplace({ ledger: s.node.ledger, inputs, outputs, fee: 100n, replaced: 0 });
  assert.deepEqual(s.node.submitTx(first.tx), { ok: true });
  const naming = s.miner.mine();
  assert.deepEqual(naming.next, [s.digest(first.tx)]);
  // Named now: the copy the child may hold stays until the child is built.
  const second = honestQReplace({ ledger: s.node.ledger, inputs, outputs: first.outputs, fee: first.fee, replaced: first.replaced });
  assert.deepEqual(s.node.submitTx(second.tx), { ok: false, reason: 'replace_named' });
  assert.deepEqual(ids(s, s.miner.mine().txs), ids(s, [first.tx]));
});

test('a named transaction is not put out of a full mempool by a richer one; once its child is built it may be', () => {
  // A mempool with room for one claim.
  const probe = scene();
  const one = blockBytes([probe.claims[0]], referenceProofBytes);
  const s = scene({ mempoolBytes: one });
  assert.deepEqual(s.node.submitTx(s.claims[0]), { ok: true });
  // Not named yet: a richer claim (fee 20 over 10) takes its room.
  assert.deepEqual(s.node.submitTx(s.claims[2]), { ok: true });
  assert.equal(s.node.mempool.size, 1);
  const naming = s.miner.mine();
  assert.deepEqual(naming.next, [s.digest(s.claims[2])]);
  // Named: it stays, though the claim at fee 30 pays more.
  assert.deepEqual(s.node.submitTx(s.claims[1]), { ok: false, reason: 'mempool_full' });
  assert.deepEqual(ids(s, s.miner.mine().txs), ids(s, [s.claims[2]]));
  // Its child is built: the room is free again.
  assert.deepEqual(s.node.submitTx(s.claims[1]), { ok: true });
});

// A node with more held than a block has room for, all built through the builder kit: sends A
// (the richest) and B, nine claims K and two claims D (the poorest), and a claim N held back.
// In the canonical order: A, the Ks (most levy first), B, the Ds.
function crowded({ mempoolBytes } = {}) {
  const { node, clock } = devNode(mempoolBytes ? { mempoolBytes } : {});
  const keys = walletKeys();
  const miner = honestNodeMiner({ node, keys, clock });
  const s = { node, clock, keys, miner, digest: (tx) => itemDigest(tx, node.ledger.book) };
  const [coinA, coinB] = coins(s);
  while (miner.credits.length < 12) miner.mine();
  miner.settle();
  const to = keys.address(0);
  const claim = (fee) => honestQClaim({ ledger: node.ledger, shares: miner.credits.splice(0, 1), addr: to.addr, fee }).tx;
  const bob = walletKeys();
  const send = (coin, fee) => {
    const outputs = [{ addr: bob.address(1).addr, value: 1_000n }, { addr: keys.address(2).addr, value: coin.note.value - 1_000n - fee }];
    return { tx: honestQTx({ ledger: node.ledger, inputs: [coin], outputs, fee }).tx, coin, outputs, fee };
  };
  const A = send(coinA, 1_000_000n);
  const B = send(coinB, 10_000n);
  const K = Array.from({ length: 9 }, (_, i) => claim(100_000n + 1_000n * BigInt(i)));
  const D = [claim(100n), claim(200n)];
  const N = claim(50_000n);
  return { ...s, A, B, K, D, N, held: [A.tx, B.tx, ...K, ...D] };
}

test('only the part of the list its child can hold is pinned: a named transaction past the room goes out or is replaced as any other (ME P2-1)', () => {
  // A mempool the held transactions fill to the byte.
  const probe = crowded();
  for (const tx of probe.held) assert.deepEqual(probe.node.submitTx(tx), { ok: true });
  const s = crowded({ mempoolBytes: probe.node.mempool.bytes });
  for (const tx of s.held) assert.deepEqual(s.node.submitTx(tx), { ok: true });
  assert.equal(s.node.mempool.bytes, s.node.mempool.maxBytes);
  // Its tip names all of them, in the canonical order: more than its child has room for.
  const fits = [s.A.tx, ...[...s.K].reverse()];
  const past = [s.B.tx, s.D[1], s.D[0]];
  const naming = mineOn(s, ['next', () => [...fits, ...past].map(s.digest)]);
  assert.equal(s.node.acceptBlock(naming.block).ok, true);
  assert.deepEqual(s.node.nextList(), [...fits, ...past].map(s.digest));
  const room = Math.min(sizeMedian(s.node.ledger.sizes), s.node.ledger.blockBytesLimit());
  const bytes = (txs) => blockBytes(txs, referenceProofBytes);
  assert.ok(bytes(fits) <= room, 'A and the Ks fit the room');
  for (const tx of past) assert.ok(bytes([...fits, tx]) > room, 'B and the Ds are past it');
  const held = () => new Set(s.node.mempool.entries.map((e) => e.id));
  const id = (tx) => s.digest(tx).toString('hex');
  // Inside the room: pinned. A replacement of A is refused, and A stays.
  const bumpA = honestQReplace({ ledger: s.node.ledger, inputs: [s.A.coin], outputs: s.A.outputs, fee: s.A.fee, replaced: 0 });
  assert.deepEqual(s.node.submitTx(bumpA.tx), { ok: false, reason: 'replace_named' });
  assert.ok(held().has(id(s.A.tx)));
  // Past the room: a richer claim puts the poorest named one (a D, fee 100) out of the full
  // mempool, and nothing the child can hold goes.
  assert.deepEqual(s.node.submitTx(s.N), { ok: true });
  assert.equal(held().has(id(s.D[0])), false);
  for (const tx of fits) assert.ok(held().has(id(tx)), 'a pinned transaction stays');
  // Past the room: a replacement of B takes its place.
  const bumpB = honestQReplace({ ledger: s.node.ledger, inputs: [s.B.coin], outputs: s.B.outputs, fee: s.B.fee, replaced: 0 });
  assert.deepEqual(s.node.submitTx(bumpB.tx), { ok: true });
  assert.deepEqual([held().has(id(s.B.tx)), held().has(id(bumpB.tx))], [false, true]);
  // What is pinned is what the honest child holds.
  assert.deepEqual(ids(s, s.miner.mine().txs), ids(s, fits));
});

test('an honest builder sets room aside for its own list first; the child holds the part of the list that fits what is left, in the order named, and the chain takes it (C-1003, PROT F3; ME P3-1)', () => {
  const s = scene();
  for (const tx of s.claims) assert.deepEqual(s.node.submitTx(tx), { ok: true });
  const order = [s.claims[1], s.claims[2], s.claims[0]];
  assert.deepEqual(s.miner.mine().next, order.map(s.digest));
  // Room for two claims. The list's 48 bytes for the claim the child can take come first, so
  // two claims no longer fit: the block holds the first named and names the other two.
  const two = blockBytes(order.slice(0, 2), referenceProofBytes);
  const timeMs = s.node.tip.timeMs + 90_000n;
  const made = s.node.candidate({ timeMs, limit: two });
  assert.deepEqual([ids(s, made.txs), made.next], [ids(s, order.slice(0, 1)), order.slice(1).map(s.digest)]);
  const first = s.miner.mine({ limit: two });
  assert.deepEqual(ids(s, first.txs), ids(s, order.slice(0, 1)));
  assert.deepEqual(first.next, order.slice(1).map(s.digest), 'the list is not starved while the child can take a transaction');
  assert.ok(first.block.template.bytes <= BigInt(two));
  // The block after holds the other two: all three are held within two blocks.
  const second = s.miner.mine({ limit: two });
  assert.deepEqual(ids(s, second.txs), ids(s, order.slice(1)));
  assert.deepEqual(second.next, [], 'nothing is left to name');
  assert.ok(second.block.template.bytes <= BigInt(two));
  assert.equal(s.node.mempool.size, 0);
});

// A tip's list whose first twelve fill a block's room (the floor median) to within 53 bytes,
// over one digest and under two: a send, batches of five, four, three (three of them) and two
// (five of them) spends, and A, a claim; then B, a send, smaller than A; all named in the
// canonical order. And W, a richer claim, waits unnamed. Every transaction is built through the
// builder kit. The mempool holds all fourteen and is full for one claim more. `verifiers`: as
// devNode takes them.
function tight({ verifiers } = {}) {
  const { node, clock } = devNode({ mempoolBytes: SIZE_FLOOR_BYTES + 1_200_000, verifiers });
  const keys = walletKeys();
  const bob = walletKeys();
  const miner = honestNodeMiner({ node, keys, clock });
  const s = { node, clock, keys, miner, digest: (tx) => itemDigest(tx, node.ledger.book) };
  while (miner.credits.length < 36) miner.mine();
  miner.settle();
  const to = keys.address(0);
  const claim = (fee) => honestQClaim({ ledger: node.ledger, shares: miner.credits.splice(0, 1), addr: to.addr, fee });
  // Thirty coins, in three blocks: a block's room holds ten claims.
  const coins = [];
  for (const n of [10, 10, 10]) {
    const made = Array.from({ length: n }, () => claim(1n));
    for (const c of made) assert.deepEqual(node.submitTx(c.tx), { ok: true });
    const mined = miner.mineHeld({ limit: node.ledger.blockBytesLimit() });
    miner.settle();
    for (const c of made) coins.push({ keys, note: { ...c.note, d: to.d }, index: miner.placed(mined, c.tx).positions[0] });
  }
  const spend = (coin, fee, i = 0) => ({ inputs: [coin], outputs: [{ addr: bob.address(1).addr, value: 1_000n }, { addr: keys.address(2 + i).addr, value: coin.note.value - 1_000n - fee }], fee });
  const send = (coin, fee) => {
    const sp = spend(coin, fee);
    return { tx: honestQTx({ ledger: node.ledger, ...sp }).tx, fee, sp };
  };
  const batch = (part, fee) => ({ tx: honestQBatch({ ledger: node.ledger, spends: part.map((coin, i) => spend(coin, fee, i)) }).batch, fee: fee * BigInt(part.length) });
  const claimed = (fee) => ({ tx: claim(fee).tx, fee });
  const A = claimed(1_500n);
  const B = send(coins[29], 700n);
  // Each pays less levy per byte than the one before it.
  const named = [
    send(coins[0], 12_000n), batch(coins.slice(1, 6), 2_400n), batch(coins.slice(6, 10), 2_200n),
    batch(coins.slice(10, 13), 2_300n), batch(coins.slice(13, 16), 1_800n), batch(coins.slice(16, 19), 1_400n),
    batch(coins.slice(19, 21), 1_500n), batch(coins.slice(21, 23), 1_200n), batch(coins.slice(23, 25), 950n),
    batch(coins.slice(25, 27), 760n), batch(coins.slice(27, 29), 700n), A, B,
  ];
  return { ...s, named, A, B, W: claimed(100_000n), X: claimed(20_000n), Y: claimed(30_000n) };
}

test('what is pinned is what the honest child holds when it sets room aside for its own list, both ways (ME round 8 P3-1, CA P2-1)', () => {
  const s = tight();
  const room = Math.min(sizeMedian(s.node.ledger.sizes), s.node.ledger.blockBytesLimit());
  const bytes = (txs) => blockBytes(txs, referenceProofBytes);
  const list = s.named.map((t) => t.tx);
  const A = s.A.tx;
  const B = s.B.tx;
  // The list is in the canonical order: most levy per byte first.
  for (let i = 1; i < list.length; i++) assert.ok(s.named[i - 1].fee * BigInt(bytes([list[i]])) > s.named[i].fee * BigInt(bytes([list[i - 1]])), `canonical at ${i}`);
  // Up to A the list fits the room, with more than one digest to spare and less than two; B is
  // smaller than A.
  const fits = list.slice(0, 12);
  assert.ok(room - bytes(fits) >= NEXT_DIGEST_BYTES && room - bytes(fits) < 2 * NEXT_DIGEST_BYTES);
  assert.ok(bytes([B]) < bytes([A]));
  for (const tx of [...list, s.W.tx]) assert.deepEqual(s.node.submitTx(tx), { ok: true });
  const naming = mineOn(s, ['next', () => list.map(s.digest)]);
  assert.equal(s.node.acceptBlock(naming.block).ok, true);
  // The honest child sets 96 bytes aside, a digest for each of W and B (what the block after
  // could take beside the first twelve): A no longer fits, and B, after it, does. It holds the
  // first eleven and B, and names W and A for the block after.
  const child = [...list.slice(0, 11), B];
  const made = s.node.candidate({ timeMs: s.node.tip.timeMs + 90_000n });
  assert.deepEqual(ids(s, made.txs), ids(s, child));
  assert.deepEqual(made.next, [s.W.tx, A].map(s.digest));
  const held = () => new Set(s.node.mempool.entries.map((e) => e.id));
  const id = (tx) => s.digest(tx).toString('hex');
  // B, which the child holds, is pinned: its replacement is refused.
  const bumpB = honestQReplace({ ledger: s.node.ledger, ...s.B.sp, replaced: 0 });
  assert.deepEqual(s.node.submitTx(bumpB.tx), { ok: false, reason: 'replace_named' });
  // A, which it does not hold, is not: a richer claim puts it out of the full mempool.
  assert.ok(s.node.mempool.bytes + bytes([s.X.tx]) > s.node.mempool.maxBytes, 'full for one claim more');
  assert.deepEqual(s.node.submitTx(s.X.tx), { ok: true });
  assert.equal(held().has(id(A)), false);
  // Every one the child holds pays less per byte than X, and none of them goes: a richer claim
  // puts out X, which is not named.
  assert.ok(s.node.mempool.bytes + bytes([s.Y.tx]) > s.node.mempool.maxBytes, 'full for one claim more');
  assert.deepEqual(s.node.submitTx(s.Y.tx), { ok: true });
  assert.equal(held().has(id(s.X.tx)), false);
  // The named transactions that refused a replacement or eviction are exactly those the honest
  // child holds, and it holds them.
  assert.deepEqual(ids(s, list.filter((tx) => held().has(id(tx)))), ids(s, child));
  assert.deepEqual(ids(s, s.miner.mine().txs), ids(s, child));
});

test('an unnamed transaction taken without putting one out moves the pin as it moves the honest child (ME round 9 P3-1)', () => {
  const s = tight();
  const list = s.named.map((t) => t.tx);
  const B = s.B.tx;
  for (const tx of list) assert.deepEqual(s.node.submitTx(tx), { ok: true });
  const naming = mineOn(s, ['next', () => list.map(s.digest)]);
  assert.equal(s.node.acceptBlock(naming.block).ok, true);
  const timeMs = s.node.tip.timeMs + 90_000n;
  // Without W the block after could take only B beside the first twelve: 48 bytes are set aside,
  // A still fits, and the child holds the first twelve.
  assert.deepEqual(ids(s, s.node.candidate({ timeMs }).txs), ids(s, list.slice(0, 12)));
  // A bump of the first send is refused: the pin is worked out and kept.
  const bumpFirst = honestQReplace({ ledger: s.node.ledger, ...s.named[0].sp, replaced: 0 });
  assert.deepEqual(s.node.submitTx(bumpFirst.tx), { ok: false, reason: 'replace_named' });
  // W is taken with room to spare: nothing goes out.
  const size = s.node.mempool.size;
  assert.deepEqual(s.node.submitTx(s.W.tx), { ok: true });
  assert.equal(s.node.mempool.size, size + 1);
  // Now the child sets 96 bytes aside (W and B): A no longer fits, and B does.
  const child = [...list.slice(0, 11), B];
  assert.deepEqual(ids(s, s.node.candidate({ timeMs }).txs), ids(s, child));
  // The pin moved with it: B, which the child holds now, is pinned.
  const bumpB = honestQReplace({ ledger: s.node.ledger, ...s.B.sp, replaced: 0 });
  assert.deepEqual(s.node.submitTx(bumpB.tx), { ok: false, reason: 'replace_named' });
});

test('a conflict offered in the open costs no proof check, whatever the tip named; an add into a full mempool costs its own proof alone (PROT round 9 P1-1)', () => {
  // Every spend, batch and claim proof the node reads is counted.
  let calls = 0;
  const counted = (verify) => (pub, proof) => {
    calls += 1;
    return verify(pub, proof);
  };
  const s = tight({ verifiers: { verifySpend: counted(referenceVerifySpend), verifyBatch: counted(referenceVerifyBatch), verifyClaim: counted(referenceVerifyClaim) } });
  const list = s.named.map((t) => t.tx);
  const bytes = (txs) => blockBytes(txs, referenceProofBytes);
  for (const tx of [...list, s.W.tx]) assert.deepEqual(s.node.submitTx(tx), { ok: true });
  const naming = mineOn(s, ['next', () => list.map(s.digest)]);
  assert.equal(s.node.acceptBlock(naming.block).ok, true);
  // In the open (peer.js opens every relayed transaction with the verifier memo off): X into the
  // full mempool, the first offer since the tip named the list. It puts out A (named, not held).
  assert.ok(s.node.mempool.bytes + bytes([s.X.tx]) > s.node.mempool.maxBytes, 'full for one claim more');
  let at = calls;
  assert.deepEqual(s.node.verifyAnew(() => s.node.submitTx(s.X.tx)), { ok: true });
  const add = calls - at;
  // A bump of B (held by the child), the first offer since X was taken: refused before its own
  // proof is read.
  const bumpB = honestQReplace({ ledger: s.node.ledger, ...s.B.sp, replaced: 0 });
  at = calls;
  assert.deepEqual(s.node.verifyAnew(() => s.node.submitTx(bumpB.tx)), { ok: false, reason: 'replace_named' });
  const conflict = calls - at;
  // X's own proof, and no proof of what the mempool holds.
  assert.deepEqual({ add, conflict }, { add: 1, conflict: 0 });
  // The builder takes the same child, and the chain takes it.
  const child = [...list.slice(0, 11), s.B.tx];
  assert.deepEqual(ids(s, s.node.candidate({ timeMs: s.node.tip.timeMs + 90_000n }).txs), ids(s, child));
  assert.deepEqual(ids(s, s.miner.mine().txs), ids(s, child));
});

test('the pinned part of the list is walked once for a tip and a mempool as they stand, not once for each transaction offered (PROT P3-2)', () => {
  const s = scene();
  const one = blockBytes([s.claims[0]], referenceProofBytes);
  // A tip's list that counts the walks over it.
  let walks = 0;
  const counted = (txs) => {
    const list = txs.map(s.digest);
    list[Symbol.iterator] = function () {
      walks += 1;
      return Array.prototype[Symbol.iterator].call(this);
    };
    return list;
  };
  let tipList = counted([s.claims[2]]);
  const pool = new QMempool({ ledger: s.node.ledger, maxBytes: one, named: () => tipList });
  assert.deepEqual(pool.add(s.claims[0]), { ok: true });
  // Full: the claim at fee 20 puts out the one at fee 10, which is not named.
  assert.deepEqual(pool.add(s.claims[2]), { ok: true });
  // Named and held now: the claim at fee 30, offered three times, is refused each time, from one
  // walk of the list.
  const before = walks;
  for (let i = 0; i < 3; i++) assert.deepEqual(pool.add(s.claims[1]), { ok: false, reason: 'mempool_full' });
  assert.equal(walks - before, 1);
  // A new tip whose list does not name it: the list is walked again, and the richer claim takes
  // its room.
  tipList = counted([s.claims[0]]);
  assert.deepEqual(pool.add(s.claims[1]), { ok: true });
  assert.deepEqual(ids(s, pool.entries.map((e) => e.tx)), ids(s, [s.claims[1]]));
});

test('the pinned part follows the room when a block moves the median, though the tip list is the same (PROT P3-2)', () => {
  const { node, clock } = devNode();
  const keys = walletKeys();
  const miner = honestNodeMiner({ node, keys, clock });
  const s = { node, digest: (tx) => itemDigest(tx, node.ledger.book) };
  const to = keys.address(0);
  const claim = (fee) => honestQClaim({ ledger: node.ledger, shares: miner.credits.splice(0, 1), addr: to.addr, fee }).tx;
  // Final credits for fifty-one batches of eleven claims, and thirteen more.
  while (miner.credits.length < 51 * 11 + 13) miner.mine();
  miner.settle();
  const floor = sizeMedian(node.ledger.sizes);
  // Each block names eleven claims and holds the eleven its parent named: over the floor.
  const big = () => {
    for (let i = 0; i < 11; i++) assert.deepEqual(node.submitTx(claim(1n)), { ok: true });
    return miner.mine({ limit: node.ledger.blockBytesLimit() });
  };
  big();
  for (let i = 0; i < 49; i++) assert.equal(big().txs.length, 11);
  assert.equal(sizeMedian(node.ledger.sizes), floor, 'forty-nine blocks over the floor do not move the median');
  // A full mempool of eleven claims, all named by a list that stays the same array: ten fit
  // the floor's room, the eleventh (the poorest) is past it.
  const K = Array.from({ length: 11 }, (_, i) => claim(1_000n + BigInt(i)));
  const list = [...K].reverse().map(s.digest);
  const pool = new QMempool({ ledger: node.ledger, maxBytes: blockBytes(K, referenceProofBytes), named: () => list });
  for (const tx of K) assert.deepEqual(pool.add(tx), { ok: true });
  assert.ok(blockBytes(K.slice(1), referenceProofBytes) <= floor && blockBytes(K, referenceProofBytes) > floor);
  const poor = claim(10n);
  const rich = claim(5_000n);
  assert.deepEqual(pool.add(poor), { ok: false, reason: 'mempool_full' });
  // The fiftieth block over the floor moves the median: the room now holds all eleven.
  assert.equal(big().txs.length, 11);
  assert.ok(sizeMedian(node.ledger.sizes) >= blockBytes(K, referenceProofBytes));
  assert.equal(pool.afterBlock(), 0);
  // So the eleventh is pinned now, and the richer claim may not put it out.
  assert.deepEqual(pool.add(rich), { ok: false, reason: 'mempool_full' });
  assert.deepEqual(ids(s, pool.entries.map((e) => e.tx)), ids(s, K));
});

test('a Reserve transaction the block after next would refuse is not taken, and nothing else waits: a vote at the first block of a cutoff, a vote or a withdrawal at the first block after an epoch ends (reserve_clock; round 12 P3-2, round 13)', () => {
  const s = reserveScene();
  const { node, ledger, miner } = s;
  const hex = (list) => new Set(list.map((d) => d.toString('hex')));
  const { start } = ledger.reserveEpoch();
  const NET = ledger.reserve;
  const vote = (lock, coin) => honestQReserve({ ledger, mode: 'vote', lock, choice: 'up', input: coin, addr: s.fresh().addr, fee: 100n }).tx;
  const out = (lock) => honestQReserve({ ledger, mode: 'withdraw', lock, addr: s.fresh().addr, fee: 100n }).tx;
  const pay = (coin) => honestQTx({ ledger, inputs: [coin], fee: 100n, outputs: [{ addr: s.fresh().addr, value: 1000n }, { addr: s.fresh().addr, value: coin.note.value - 1100n }] }).tx;
  // A transaction offered now is held two blocks on at the soonest (R163). The next block is the
  // last of the vote window: a vote built now names epoch 1's ballot, which the block after next,
  // the first of the cutoff, does not take. It is not taken, so it is never shown; the wallet
  // builds it again after the next block, for the next ballot.
  while (ledger.height + 1 - start < NET.voteBlocks) miner.mine();
  assert.deepEqual(node.submitTx(vote(s.held[1], s.spare[0])), { ok: false, reason: 'reserve_clock' });
  assert.equal(node.mempool.size, 0);
  // A withdrawal names the same epoch at both blocks, and a send has no Reserve clock: both are
  // taken, and named.
  const w = out(s.held[0]);
  const p = pay(s.spare[1]);
  assert.deepEqual([node.submitTx(w), node.submitTx(p)], [{ ok: true }, { ok: true }]);
  assert.deepEqual(hex(miner.mine().next), hex([s.digest(w), s.digest(p)]));
  // The next block is the last of the epoch: the block after next waits, where no vote is taken
  // and a withdrawal names the next epoch. Neither is taken; a send is.
  while (ledger.height + 1 - start < NET.epochBlocks) miner.mine();
  assert.deepEqual(node.submitTx(vote(s.held[1], s.spare[0])), { ok: false, reason: 'reserve_clock' });
  assert.deepEqual(node.submitTx(out(s.held[1])), { ok: false, reason: 'reserve_clock' });
  const q = pay(s.spare[2]);
  assert.deepEqual(node.submitTx(q), { ok: true });
  assert.deepEqual(hex(miner.mine().next), hex([s.digest(q)]));
  // While the epoch waits nothing moves: a withdrawal built then is taken and named.
  assert.equal(ledger.reserveEpoch().waiting, true);
  const later = out(s.held[1]);
  assert.deepEqual(node.submitTx(later), { ok: true });
  assert.deepEqual(hex(miner.mine().next), hex([s.digest(later)]));
});

test('a Reserve transaction the tip named is judged by the next block, which holds it: offered again after a reorg, or fetched by a node that lacked it (round 14 P2-1)', () => {
  const s = reserveScene();
  const { node, ledger, miner } = s;
  const { start } = ledger.reserveEpoch();
  const NET = ledger.reserve;
  // Two blocks before the last of the vote window: a vote built now is held in that last block.
  while (ledger.height + 2 - start < NET.voteBlocks) miner.mine();
  const v = honestQReserve({ ledger, mode: 'vote', lock: s.held[1], choice: 'up', input: s.spare[0], addr: s.fresh().addr, fee: 100n }).tx;
  assert.deepEqual(node.submitTx(v), { ok: true });
  assert.deepEqual(miner.mine().next.map((d) => d.toString('hex')), [s.digest(v).toString('hex')]);
  // The tip named v for the next block, the last of the window, which takes it. Offered fresh,
  // the ledger would refuse it: the block after next is the cutoff's first.
  assert.deepEqual(ledger.checkOffered(v), { ok: false, reason: 'reserve_clock' });
  // A vote the tip did not name is still refused, though the tip named one.
  const other = honestQReserve({ ledger, mode: 'vote', lock: s.held[0], choice: 'up', input: s.spare[1], addr: s.fresh().addr, fee: 100n }).tx;
  assert.deepEqual(node.submitTx(other), { ok: false, reason: 'reserve_clock' });
  // Offered again as after a reorg (QMempool.afterReorg, on the same tip here): the mempool
  // takes it as the next block does.
  node.mempool.afterReorg();
  assert.equal(node.mempool.size, 1);
  // A node that lacked it fetches it for the tip's list (or has it relayed late): its mempool,
  // on the same tip, takes it too.
  const lacked = new QMempool({ ledger, named: () => node.payout.next });
  // A copy of it with another proof has the same digest (the digest leaves the proof out), so
  // the tip names it too; it is read in full all the same, and refused (round 15 P3-1).
  const forged = attackQTx(v, 'proof', () => other.proof);
  assert.equal(lacked.tipNames(forged), true);
  assert.deepEqual(lacked.add(forged), { ok: false, reason: 'reserve_proof:binding' });
  assert.deepEqual(lacked.add(v), { ok: true });
  // And the next block holds it.
  assert.ok(miner.mine().txs.includes(v));
});

test('the tip list is read once for each tip, not once for each offer: a mempool asked of many transactions looks at each named digest once (round 15 P3-2)', () => {
  const { node, clock } = devNode();
  const keys = walletKeys();
  const miner = honestNodeMiner({ node, keys, clock });
  while (miner.credits.length < 3) miner.mine();
  miner.settle();
  const to = keys.address(0);
  const txs = miner.credits.splice(0, 3).map((credit) => honestQClaim({ ledger: node.ledger, shares: [credit], addr: to.addr, fee: 1n }).tx);
  // A tip list of a hundred digests, each counting how often it is looked at, and the first
  // transaction's digest among them.
  let looks = 0;
  const counted = (d) => {
    const b = Buffer.from(d);
    b.equals = function (o) { looks += 1; return Buffer.prototype.equals.call(this, o); };
    b.toString = function (...a) { looks += 1; return Buffer.prototype.toString.apply(this, a); };
    return b;
  };
  const make = (tx, last = null) => [
    itemDigest(tx, node.ledger.book),
    ...Array.from({ length: last === null ? 99 : 98 }, (_, i) => Buffer.alloc(NEXT_DIGEST_BYTES, i + 1)),
    ...(last === null ? [] : [itemDigest(last, node.ledger.book)]),
  ].map(counted);
  let list = make(txs[0]);
  const pool = new QMempool({ ledger: node.ledger, named: () => list });
  for (let round = 0; round < 20; round++) assert.deepEqual(txs.map((tx) => pool.tipNames(tx)), [true, false, false]);
  assert.ok(looks <= 100, `looked ${looks} times at a list of 100`);
  // A new tip, a new list naming another transaction: read once again, and answered from the new
  // list, not the old one (round 16 P3-1: a set never rebuilt, or rebuilt only when the length
  // changes, still says the first).
  list = make(txs[1]);
  for (let round = 0; round < 20; round++) assert.deepEqual(txs.map((tx) => pool.tipNames(tx)), [false, true, false]);
  assert.ok(looks <= 200, `looked ${looks} times at two lists of 100`);
  // A third tip whose list starts as the second's did and names the third transaction last: a
  // set kept by the list's first digest still says the second's (round 17 CA P3-4).
  list = make(txs[1], txs[2]);
  for (let round = 0; round < 20; round++) assert.deepEqual(txs.map((tx) => pool.tipNames(tx)), [false, true, true]);
  assert.ok(looks <= 300, `looked ${looks} times at three lists of 100`);
  // A fourth tip whose list has the third's length, first and last digests, and names the first
  // transaction in its middle: a set kept by any of those still says the third's (round 18).
  list = make(txs[1], txs[2]);
  list[50] = counted(itemDigest(txs[0], node.ledger.book));
  for (let round = 0; round < 20; round++) assert.deepEqual(txs.map((tx) => pool.tipNames(tx)), [true, true, true]);
  assert.ok(looks <= 400, `looked ${looks} times at four lists of 100`);
});

test('a Reserve transaction taken before the clock reached it and left out of the list is not named while its rules move (round 14 P3-1)', () => {
  const s = reserveScene();
  const { node, ledger, miner } = s;
  const { start } = ledger.reserveEpoch();
  const NET = ledger.reserve;
  while (ledger.height + 2 - start < NET.voteBlocks) miner.mine();
  const v = honestQReserve({ ledger, mode: 'vote', lock: s.held[1], choice: 'up', input: s.spare[0], addr: s.fresh().addr, fee: 100n }).tx;
  assert.deepEqual(node.submitTx(v), { ok: true });
  // A block whose list has no room: v is held, not named.
  assert.deepEqual(miner.mine({ limit: 1 }).next, []);
  assert.equal(ledger.reserveMoves('vote'), true);
  assert.equal(node.mempool.size, 1);
  assert.deepEqual(node.mempool.select(ledger.blockBytesLimit()), []);
  assert.deepEqual(miner.mine().next, []);
});

test('with every node holding it from its offer, a vote offered four blocks before the last block of its window outlasts any one block that leaves it out of its body and its list, and one offered three blocks before dies if block L - 1 does (round 17)', () => {
  // L: the last block of the vote window, the last that may hold a vote cast in it. The vote is
  // offered at tip L - offered; the block at L - out is made by a maker that leaves everything
  // out of its body and its list. The height of the block that held the vote, or null.
  const run = (offered, out) => {
    const s = reserveScene();
    const { node, ledger, miner } = s;
    const L = ledger.reserveEpoch().start + ledger.reserve.voteBlocks;
    assert.ok(ledger.height < L - offered);
    while (ledger.height < L - offered) miner.mine();
    const v = honestQReserve({ ledger, mode: 'vote', lock: s.held[1], choice: 'up', input: s.spare[0], addr: s.fresh().addr, fee: 100n }).tx;
    assert.deepEqual(node.submitTx(v), { ok: true });
    let held = null;
    while (ledger.height < L + 2) {
      const block = ledger.height + 1 === L - out ? miner.mine({ limit: 1 }) : miner.mine();
      if (block.txs.includes(v)) held = ledger.height;
    }
    return { held, L };
  };
  // Offered four blocks before L: the block after, which would name it, or the one after that,
  // which would hold it, leaves it out, and a later block still holds it by L.
  for (const out of [3, 2]) {
    const { held, L } = run(4, out);
    assert.ok(held !== null && held <= L, `offered at L - 4, left out at L - ${out}: held at ${held}, L ${L}`);
  }
  // With no block leaving it out, it is held two blocks on; offered three blocks before L, the
  // block that would hold it leaves it out of its body and its list, and nothing holds it.
  const fair = run(3, -10);
  assert.equal(fair.held, fair.L - 1);
  assert.equal(run(3, 1).held, null);
});

// A Reserve transaction of the second held lock offered at tip L - offered, and the blocks at
// L - n, for each n in `outs`, made by a maker that leaves everything out of its body and its
// list (limit: 1). L: the last block that may hold it, the last of the vote window for a vote
// cast in it (paid from the first spare coin), the last of the epoch for a withdrawal. Mined
// to L + 2. held: the height of the block that held it, or null; kept: the last tip at which
// the mempool still held it.
function leftOut(mode, offered, outs) {
  const s = reserveScene();
  const { node, ledger, miner } = s;
  const L = ledger.reserveEpoch().start + (mode === 'vote' ? ledger.reserve.voteBlocks : ledger.reserve.epochBlocks);
  assert.ok(ledger.height < L - offered);
  while (ledger.height < L - offered) miner.mine();
  const more = mode === 'vote' ? { choice: 'up', input: s.spare[0] } : {};
  const tx = honestQReserve({ ledger, mode, lock: s.held[1], addr: s.fresh().addr, fee: 100n, ...more }).tx;
  assert.deepEqual(node.submitTx(tx), { ok: true });
  let held = null;
  let kept = ledger.height;
  while (ledger.height < L + 2) {
    const block = outs.includes(L - (ledger.height + 1)) ? miner.mine({ limit: 1 }) : miner.mine();
    if (block.txs.includes(tx)) held = ledger.height;
    if (node.mempool.entries.some((e) => e.tx === tx)) kept = ledger.height;
  }
  return { held, kept, L, s, tx };
}

test('a vote cast in the cutoff and left out past the last block of the epoch is refused while the next epoch waits (reserve_waiting), the block that holds its first deposit included; once that deposit is held, the same vote is taken again, named and held', () => {
  const s = reserveScene();
  const { node, ledger, miner } = s;
  // L: the last block of the epoch. Three blocks before it, inside the cutoff, a vote counts for
  // the next epoch's ballot.
  const L = ledger.reserveEpoch().start + ledger.reserve.epochBlocks;
  while (ledger.height < L - 3) miner.mine();
  const { epoch } = ledger.reserveEpoch();
  assert.equal(ledger.voteEpoch(), epoch + 1, 'the cutoff');
  const v = honestQReserve({ ledger, mode: 'vote', lock: s.held[1], choice: 'up', input: s.spare[0], addr: s.fresh().addr, fee: 100n }).tx;
  assert.equal(v.num, BigInt(epoch + 2));
  assert.deepEqual(node.submitTx(v), { ok: true });
  // Every block to L leaves it out of its body and its list. It is held to tip L - 1 (block L
  // may still take it) and dropped at tip L, when the next epoch waits.
  const kept = [];
  while (ledger.height < L) {
    const block = miner.mine({ limit: 1 });
    assert.deepEqual([block.txs, block.next], [[], []]);
    kept.push(node.mempool.size);
  }
  assert.deepEqual(kept, [1, 1, 0]);
  assert.equal(ledger.reserveEpoch().waiting, true);
  assert.deepEqual(node.submitTx(v), { ok: false, reason: 'reserve_waiting' });
  // A block with no deposit: still waiting, still refused.
  miner.mine();
  assert.deepEqual(node.submitTx(v), { ok: false, reason: 'reserve_waiting' });
  // A deposit, named by the next block: the block that holds it starts the epoch and takes no
  // vote, so the vote is refused while the tip names the deposit.
  const deposit = honestQLockTx({ ledger, inputs: [s.spare[1]], locks: 1, unit: 0, owner: s.fresh().addr, changeAddr: s.fresh().addr, fee: 100n }).tx;
  assert.deepEqual(node.submitTx(deposit), { ok: true });
  assert.deepEqual(miner.mine().next, [s.digest(deposit)]);
  assert.deepEqual(node.submitTx(v), { ok: false, reason: 'reserve_waiting' });
  assert.ok(miner.mine().txs.includes(deposit));
  assert.equal(ledger.height, L + 3);
  assert.deepEqual(ledger.reserveEpoch(), { epoch: epoch + 1, start: L + 2, waiting: false });
  // The epoch runs: the same vote (it names the epoch after the next, as it did) is taken,
  // named and held, in the ballot it was cast for.
  assert.equal(ledger.voteEpoch(), epoch + 1);
  assert.deepEqual(node.submitTx(v), { ok: true });
  assert.deepEqual(miner.mine().next, [s.digest(v)]);
  assert.ok(miner.mine().txs.includes(v));
  assert.equal(ledger.height, L + 5);
  assert.deepEqual([ledger.ballotCount().epoch, ledger.ballotCount().up], [epoch + 1, 1]);
});

test('with every node holding it from its offer, a withdrawal offered four blocks before the last block of its epoch outlasts any one block that leaves it out, as a vote in its window, and one offered three blocks before dies if block L - 1 does; one left out past that block names an epoch gone and is never taken again (reserve_epoch)', () => {
  // Offered four blocks before L, the last block of the epoch: one block that leaves it out,
  // the one that would name it or the one that would hold it, delays it a block, and it is
  // still held by L.
  const at3 = leftOut('withdraw', 4, [3]);
  assert.equal(at3.held, at3.L - 1);
  const at2 = leftOut('withdraw', 4, [2]);
  assert.equal(at2.held, at2.L);
  // Offered three blocks before L: held at L - 1 when no block leaves it out; the block at L - 1
  // that would hold it leaves it out, and nothing holds it.
  const fair = leftOut('withdraw', 3, []);
  assert.equal(fair.held, fair.L - 1);
  const killed = leftOut('withdraw', 3, [1]);
  assert.equal(killed.held, null);
  // Not named at tip L - 1 (the block after next names the next epoch), held there for block L,
  // and dropped at tip L.
  assert.equal(killed.kept, killed.L - 1);
  const { s, tx } = killed;
  const { node, ledger } = s;
  assert.equal(ledger.reserveEpoch().waiting, true);
  assert.deepEqual(node.submitTx(tx), { ok: false, reason: 'reserve_epoch' });
  // Nor once a deposit starts the next epoch: it names the epoch that ended.
  s.lock(s.spare[1]);
  assert.equal(ledger.reserveEpoch().waiting, false);
  assert.deepEqual(node.submitTx(tx), { ok: false, reason: 'reserve_epoch' });
  // The lock was never spent: a withdrawal built again, for the epoch that runs, is held.
  const again = honestQReserve({ ledger, mode: 'withdraw', lock: s.held[1], addr: s.fresh().addr, fee: 100n }).tx;
  assert.deepEqual(node.submitTx(again), { ok: true });
  assert.ok(s.miner.mineIn([again]).txs.includes(again));
});

test('a vote cast in the cutoff and dropped at its epoch end is linked by what its lock and its note in do next: a send of its note in during the wait leaves it refused as double_spend, and another vote of its lock once the epoch runs shows the same lock nullifier and leaves it refused as lock_spent (round 21)', () => {
  const s = reserveScene();
  const { node, ledger, miner } = s;
  const L = ledger.reserveEpoch().start + ledger.reserve.epochBlocks;
  while (ledger.height < L - 3) miner.mine();
  const { epoch } = ledger.reserveEpoch();
  const v = honestQReserve({ ledger, mode: 'vote', lock: s.held[1], choice: 'up', input: s.spare[0], addr: s.fresh().addr, fee: 100n }).tx;
  assert.deepEqual(node.submitTx(v), { ok: true });
  while (ledger.height < L) miner.mine({ limit: 1 });
  assert.equal(node.mempool.size, 0);
  assert.deepEqual(node.submitTx(v), { ok: false, reason: 'reserve_waiting' });
  // In the wait, a send of the vote's note in: it shows the nullifier the vote showed.
  const coin = s.spare[0];
  const send = honestQTx({ ledger, inputs: [coin], outputs: [{ addr: s.fresh().addr, value: 1_000n }, { addr: s.fresh().addr, value: coin.note.value - 1_100n }], fee: 100n }).tx;
  assert.ok(send.nfs.some((nf) => nf.equals(v.noteNf)), 'the send shows the dropped vote\'s note nullifier');
  assert.deepEqual(node.submitTx(send), { ok: true });
  for (let i = 0; !ledger.spent.has(v.noteNf.toString('hex')); i += 1) {
    assert.ok(i < 4, 'held within four blocks');
    miner.mine();
  }
  // A deposit starts the next epoch.
  const deposit = honestQLockTx({ ledger, inputs: [s.spare[1]], locks: 1, unit: 0, owner: s.fresh().addr, changeAddr: s.fresh().addr, fee: 100n }).tx;
  assert.deepEqual(node.submitTx(deposit), { ok: true });
  for (let i = 0; ledger.reserveEpoch().waiting; i += 1) {
    assert.ok(i < 4, 'held within four blocks');
    miner.mine();
  }
  assert.equal(ledger.reserveEpoch().epoch, epoch + 1);
  assert.deepEqual(node.submitTx(v), { ok: false, reason: 'double_spend' });
  // Once the epoch runs, another vote of the same lock, from another coin: it shows the lock
  // nullifier the dropped vote showed, and once held the dropped vote is refused for its lock.
  const again = honestQReserve({ ledger, mode: 'vote', lock: s.held[1], choice: 'down', input: s.spare[2], addr: s.fresh().addr, fee: 100n }).tx;
  assert.ok(again.lockNf.equals(v.lockNf), 'the same lock nullifier');
  assert.ok(!again.noteNf.equals(v.noteNf));
  assert.deepEqual(node.submitTx(again), { ok: true });
  for (let i = 0; !ledger.lockSpent.has(v.lockNf.toString('hex')); i += 1) {
    assert.ok(i < 4, 'held within four blocks');
    miner.mine();
  }
  assert.deepEqual(node.submitTx(v), { ok: false, reason: 'lock_spent' });
});


test('two blocks that leave a window vote out kill one offered four blocks before the last block of its window when they are L - 1 and one of L - 3 and L - 2, or L - 2 and L; left out at L - 3 and L - 2 it is still held at L, at L - 3 and L it was held at L - 1, and at L - 1 and L it was held at L - 2; a vote killed so is refused in the cutoff (reserve_epoch)', () => {
  const early = leftOut('vote', 4, [3, 2]);
  assert.equal(early.held, early.L);
  const ends = leftOut('vote', 4, [3, 0]);
  assert.equal(ends.held, ends.L - 1);
  const late = leftOut('vote', 4, [1, 0]);
  assert.equal(late.held, late.L - 2);
  for (const outs of [[3, 1], [2, 1], [2, 0]]) {
    const { held, kept, L, s, tx } = leftOut('vote', 4, outs);
    assert.equal(held, null, `left out at L - ${outs.join(' and L - ')}`);
    assert.equal(kept, L - 1);
    assert.deepEqual(s.node.submitTx(tx), { ok: false, reason: 'reserve_epoch' });
  }
});

test('a claim named by a block and left out by the next, the last that could name it, dies when its anchor leaves the window: no block names it again, it is dropped once the next block is 74 past its anchor, and refused after (anchor_unknown)', () => {
  const s = scene();
  const { node } = s;
  const at = s.anchorAt;
  const claim = s.claims[0];
  // L: the last block that may hold it, 73 past its anchor. Offered at tip L - 3, named by the
  // block at L - 2.
  const L = at + 73;
  while (node.height < L - 3) s.miner.mine();
  assert.deepEqual(node.submitTx(claim), { ok: true });
  assert.deepEqual(s.miner.mine().next, [s.digest(claim)]);
  // The block at L - 1, which would hold it, leaves it out of its body and its list.
  const out = s.miner.mine({ limit: 1 });
  assert.deepEqual([out.txs, out.next], [[], []]);
  // The block at L may still hold it, but its parent did not name it, and it names it not: its
  // child could not hold it.
  assert.equal(node.mempool.size, 1);
  assert.equal(node.ledger.checkBlock([claim]).ok, true);
  const last = s.miner.mine();
  assert.equal(node.height, L);
  assert.deepEqual([last.txs, last.next], [[], []]);
  assert.equal(node.mempool.size, 0);
  assert.deepEqual(node.submitTx(claim), { ok: false, reason: 'anchor_unknown' });
  s.miner.mine();
  assert.deepEqual(node.submitTx(claim), { ok: false, reason: 'anchor_unknown' });
});

test('the design names the Reserve clock rule for what a node takes and names (round 13)', async () => {
  const { readFileSync } = await import('node:fs');
  const doc = readFileSync(new URL('../docs/qr/QR-DESIGN.md', import.meta.url), 'utf8');
  assert.match(doc, /`QLedger\.reserveMoves`/);
  assert.match(doc, /`reserve_clock`/);
  assert.match(doc, /`QMempool\.checkOffered`/);
});

test('the design names the one case where two actions of one lock are linked, wherever it says they are not, and states only what the cases above measure (rounds 16 to 21)', async () => {
  const { readFileSync } = await import('node:fs');
  const doc = readFileSync(new URL('../docs/qr/QR-DESIGN.md', import.meta.url), 'utf8').replace(/\s+/g, ' ');
  // The lock nullifier, ballot tag and unit lines name the exception, every way (a dead vote,
  // withdrawal or claim), not a bare "cannot be linked" or "stays hidden".
  assert.doesNotMatch(doc, /two actions of one lock cannot be linked\./);
  assert.doesNotMatch(doc, /tags of different ballots or locks cannot be linked\./);
  assert.match(doc, /two actions of one lock cannot be linked, save one case: a vote, a withdrawal or a claim shown and never held/);
  assert.doesNotMatch(doc, /save one case: a lock transaction shown/);
  assert.match(doc, /tags of different ballots or locks cannot be linked, save the case of the lock nullifier above \(a dead vote, withdrawal or claim and the lock's next action\)/);
  assert.match(doc, /The unit stays hidden: the proof shows the lock is of one of the two units, not which \(save the case of the lock nullifier above: a dead vote, withdrawal or claim is linked to the lock's next action/);
  assert.match(doc, /a dead vote's ballot tag, or a dead claim's or withdrawal's unit, to the lock's next action/);
  // The rule in general, with no exception for the cutoff vote: one that does not come back is
  // linked as any dead one (round 21).
  assert.match(doc, /Any shown transaction that no block holds while it is still good dies, and its inputs stay unspent/);
  assert.doesNotMatch(doc, /dies, save a vote cast in the cutoff/);
  assert.match(doc, /an anchor leaves the window first \(`anchor_unknown`; `lock_anchor_unknown` for a Reserve transaction's lock anchor\)/);
  // The cutoff vote that can come back: what it needs to be taken again, and what a spend of
  // its lock or note in shows until it is held (rounds 18 to 21).
  assert.doesNotMatch(doc, /left out at its epoch's end does not die/);
  assert.match(doc, /A vote cast in the cutoff and left out at its epoch's end is the one that can come back: it is dropped and refused while the next epoch waits for its first deposit/);
  assert.match(doc, /the same transaction is taken while its anchors hold, its note in is unspent \(`double_spend`\) and its lock leaf is unspent \(a claim, a withdrawal or another vote of the lock in the meantime spends it: `lock_spent`/);
  assert.match(doc, /Until it is held it is linked as a dead one: a Reserve transaction of the lock, in the wait or after it, shows the lock nullifier the dropped vote showed, so it is linked to that vote's ballot tag and choice, and a spend of its note in is linked to it by that note's nullifier/);
  // The measured margins, each as the cases above measure it (rounds 20 and 21).
  assert.match(doc, /a window vote or a withdrawal offered at tip L-4 is still held by L when any one block leaves it out of its body and its list/);
  assert.match(doc, /a window vote offered at L-4 is also held when blocks L-3 and L-2 both leave it out, or L-3 and L, or L-1 and L, and dies when L-1 and one of L-3 and L-2 do, or L-2 and L/);
  assert.match(doc, /one offered at L-3 dies if block L-1 leaves it out/);
  assert.doesNotMatch(doc, /but not when L-1 and one other do/);
  assert.match(doc, /Block makers who leave a shown transaction out of enough blocks can always kill it/);
  assert.match(doc, /a wallet offers its vote or withdrawal at least four blocks before the window closes/);
  // And the measuring cases say what they measure: the margin with every node holding the
  // transaction from its offer, not a bound on what one block maker can do (round 19).
  const self = readFileSync(new URL(import.meta.url), 'utf8');
  assert.doesNotMatch(self, /one block maker can kill a (vote|withdrawal) alone only if/);
  assert.doesNotMatch(doc, /No wallet policy avoids this/);
  assert.doesNotMatch(doc, /Only a vote named for the last block/);
  assert.doesNotMatch(doc, /makes sure no one block maker can cause it/);
});
