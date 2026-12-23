// What a node remembers of the blocks a sync refused (QNode #refusedAhead, syncChain) must never
// cost an honest block its place: a block that keeps every rule is taken once whatever stood in
// its way is gone, whoever gave what before it, and a node that holds a remembered refusal ends
// on the same chain, for the same reasons, as a node that never saw that block. A test that
// begins with a refusal ends with the honest block taken: the node's tip, and its state.
import test from 'node:test';
import assert from 'node:assert/strict';

import { headerId, blockBody, blockTxs, decodeHeader, pruneProofs, pruneDelivery, tierRoots, PROOF_PRUNE_DEPTH } from './qr/block.js';
import { HASH_AHEAD_LATER, HASH_AHEAD_DROP } from './qr/ledger.js';
import { shareTopTier, shareFloorTier, headerTier, tierWork, meetsWork, HEADER_AHEAD_MS } from './qr/share_dag.js';
import { MemoryStore } from './qr/store.js';
import { encodeState, decodeState } from './qr/state_codec.js';
import {
  devNode, devShareHash, walletKeys, honestNodeBlock, honestNodeMiner, honestDagShare, honestQClaim, honestQTx, honestQLockTx, honestQBatch,
  attackNodeBlock, attackServed, attackHeader, attackDagWire, attackQTx,
  referenceProofWire, referenceProofFromWire, referenceVerifySpend, referenceVerifyLock, referenceVerifyBatch, referenceVerifyClaim, referenceVerifyReserve,
} from './qr/dev_kit.js';

const REF = { spend: referenceVerifySpend, lock: referenceVerifyLock, batch: referenceVerifyBatch, claim: referenceVerifyClaim, reserve: referenceVerifyReserve };
const stateOf = (node) => encodeState(node.dumpState());
const hexes = (list) => list.map((b) => b.toString('hex'));
// What one giver sends: nothing of it is shared with what another sends.
const copyOf = (served) => decodeState(encodeState(served));
const bodyOf = (...txs) => blockBody(txs, referenceProofWire);
// A mined block as a peer serves it, with this body.
const servedOf = (block, body = bodyOf(...block.txs)) => ({ coinbase: block.coinbase, template: block.template, shares: block.shares, seats: block.seats, next: block.next, body });
const flipped = (b) => {
  const c = Buffer.from(b);
  c[c.length - 1] ^= 1;
  return c;
};
// One byte of a reference proof's wire bytes changed, so that it still reads: the first digit of
// the digest it is bound to (the last byte string in it).
const digestChanged = (wire) => {
  const c = Buffer.from(wire);
  const at = c.lastIndexOf('"$b":"') + 6;
  c[at] = c[at] === 0x30 ? 0x31 : 0x30;
  return c;
};

// A share's header with its nonce changed until it shows no work: the first such from `from` on.
function workless(header, from = 1n) {
  for (let i = from; ; i += 1n) {
    const other = attackHeader(header, 'nonce', (v) => v + i);
    if (!meetsWork(devShareHash(other), tierWork(headerTier(other)))) return { header: other, i };
  }
}

// Headers alone, each on the one before, on the block of this header at this height.
function headersAbove({ node, keys }, header, height, count) {
  const { bits, timeMs } = decodeHeader(header);
  let parent = { id: headerId(header), height, bits, timeMs };
  const out = [];
  while (out.length < count) {
    const at = parent.timeMs + 90_000n;
    const next = node.dag.bitsRule(parent, at);
    const made = honestDagShare({ dag: node.dag, keys, tier: shareTopTier(next), parent, timeMs: at, template: { ...node.block(1).template }, asBlock: true });
    out.push(made.wire.header);
    parent = { id: made.id, height: parent.height + 1, bits: next, timeMs: at };
  }
  return out;
}

// An honest chain. Up to `base` (T): a block of claims, a spend, a lock and a batch, each in a block
// of its own (`heights`). T names one more spend. On T: the honest next block, which holds that
// spend and seats a share, and two more on it (`next`: the three as they were mined). `other`:
// another honest block on T. `bad`: blocks really mined on T, each with one thing wrong of its own,
// and what each is refused for. `rival`: another honest send of the coin the next block's
// spend spends, held by no block.
let made = null;
function chain() {
  if (made) return made;
  // (A snapshot of every block, so that a node can be opened at any height: at().)
  const { node, clock } = devNode({ store: new MemoryStore({ snapshotEvery: 1, keepRecent: 1000 }) });
  const [alice, bob, carol] = [walletKeys(), walletKeys(), walletKeys()];
  const miner = honestNodeMiner({ node, keys: alice, clock });
  const send = (tx, ...more) => {
    for (const t of [tx, ...more]) assert.deepEqual(node.submitTx(t), { ok: true });
    const mined = miner.mineHeld({ limit: node.ledger.blockBytesLimit() });
    const { height } = node;
    miner.settle();
    return { mined, height };
  };
  while (miner.credits.length < 12) miner.mine();
  miner.settle();
  const { d, addr } = alice.address(0);
  // (The second coin, of eight shares, is large enough for a Reserve lock.)
  const claims = [1, 8, 1, 1, 1].map((n) => honestQClaim({ ledger: node.ledger, shares: miner.credits.splice(0, n), addr, fee: 1n }));
  const claimed = send(...claims.map((c) => c.tx));
  const coins = claims.map((c) => ({ keys: alice, note: { ...c.note, d }, index: miner.placed(claimed.mined, c.tx).positions[0] }));
  const pay = (coin, fee = 100n) => ({ inputs: [coin], fee, outputs: [{ addr: bob.address(1).addr, value: 1_000n }, { addr: alice.address(2).addr, value: coin.note.value - 1_000n - fee }] });
  const again = honestQTx({ ledger: node.ledger, ...pay(coins[0], 200n) }).tx;
  const spent = send(honestQTx({ ledger: node.ledger, ...pay(coins[0]) }).tx);
  const locked = send(honestQLockTx({ ledger: node.ledger, inputs: [coins[1]], locks: 1, unit: 0, owner: alice.address(5).addr, changeAddr: alice.address(6).addr, fee: 100n }).tx);
  const batched = send(honestQBatch({ ledger: node.ledger, spends: [pay(coins[2]), pay(coins[3])] }).batch);
  const fresh = honestQTx({ ledger: node.ledger, ...pay(coins[4]) }).tx;
  const rival = honestQTx({ ledger: node.ledger, ...pay(coins[4], 200n) }).tx;
  assert.deepEqual(node.submitTx(fresh), { ok: true });
  assert.equal(miner.mine({ limit: node.ledger.blockBytesLimit() }).next.length, 1);
  const base = node.height;

  const timeMs = node.tip.timeMs + 90_000n;
  clock.ms = timeMs;
  const tier = shareTopTier(node.dag.bitsRule(node.tip, timeMs));
  const opts = { node, keys: carol, timeMs, tier, limit: node.ledger.blockBytesLimit() };
  const seat = honestDagShare({ dag: node.dag, keys: bob, tier: 1, template: { ...node.block(base).template } });
  const first = honestNodeBlock({ ...opts, seats: [seat] });
  assert.deepEqual([first.txs.length, first.block.seats.length], [1, 1]);
  const other = honestNodeBlock(opts).block;

  // Two seats that show no work; a header that names another tier than its coinbase; a spend whose
  // proof is another's; a second send of a coin the chain has spent.
  const one = workless(seat.wire.header);
  const junk = [one.header, workless(seat.wire.header, one.i + 1n).header].map((header) => ({ ...seat.wire, header }));
  const over = (tx) => {
    const body = bodyOf(tx);
    const roots = tierRoots(body);
    // (A spend is as long as any other: the bytes and the count of the template stand.)
    const { block } = attackNodeBlock(opts, 'template', (t) => ({ ...t, coreRoot: roots.core, deliveryRoot: roots.delivery, proofRoot: roots.proof }));
    return attackDagWire(block, 'txs', () => [tx]);
  };
  const bad = [
    { kind: 'junk seats', reason: 'seat:share_work', block: attackNodeBlock(opts, 'seats', () => junk).block },
    { kind: 'a DAG reason', reason: 'share_tier', block: attackNodeBlock(opts, 'nonceTier', tier - 1).block },
    { kind: 'a failing proof', reason: 'spend_proof:refused', block: over(attackQTx(fresh, 'proof', () => again.proof)) },
    { kind: 'double_spend', reason: 'double_spend', block: over(again) },
  ].map((b) => ({ ...b, header: b.block.header, served: servedOf(b.block) }));

  const r = node.acceptBlock(first.block);
  assert.equal(r.ok, true, r.reason);
  const next = [first.block, miner.mine().block, miner.mine().block];
  assert.deepEqual(hexes(node.serve(base + 2).shares.map((s) => s.header)), hexes([seat.wire.header]));
  made = {
    node, clock, keys: carol, base, bad, next, other, rival, seat: seat.wire, tier, timeMs,
    heights: { claim: claimed.height, spend: spent.height, lock: locked.height, batch: batched.height },
    headers: node.headers(base + 1, base + 3), served: [1, 2, 3].map((i) => node.serve(base + i)),
  };
  return made;
}

// A node on this store that does its work ahead and says what it was asked: the proofs its own
// verifiers judged, the lists of proofs and of hashes made ahead, how many blocks it judged.
// fault(kind): what its verifiers do in place of judging (undefined: they judge); hashFault(header):
// whether its hash fails.
function taker({ store, clock, ...more } = {}) {
  const n = { own: [], ahead: [], hashed: [], judged: 0, fault: null, hashFault: null };
  const judge = (kind) => (pub, proof) => {
    n.own.push(kind);
    return n.fault?.(kind) ?? (REF[kind](pub, proof).ok === true ? { ok: true } : { ok: false, reason: 'refused' });
  };
  const proofsAhead = async (items) => {
    n.ahead.push(items.map((i) => i.kind));
    if (n.fault) return 0;
    let k = 0;
    while (k < items.length && REF[items[k].kind](items[k].pub, items[k].proof).ok === true) k += 1;
    return k;
  };
  const shareHash = (header) => {
    if (n.hashFault?.(header)) throw new Error('x');
    return devShareHash(header);
  };
  for (const mark of Object.getOwnPropertySymbols(devShareHash)) Object.defineProperty(shareHash, mark, { value: devShareHash[mark] });
  Object.defineProperty(shareHash, HASH_AHEAD_LATER, {
    value: (list) => {
      n.hashed.push(hexes(list));
      return Object.assign(Promise.resolve(list.length), { stop: () => {} });
    },
  });
  Object.defineProperty(shareHash, HASH_AHEAD_DROP, { value: () => 0 });
  n.node = devNode({
    clock, store, shareHash, proofsAhead,
    verifiers: { verifySpend: judge('spend'), verifyLock: judge('lock'), verifyBatch: judge('batch'), verifyClaim: judge('claim'), verifyReserve: judge('reserve') },
    ...more,
  }).node;
  const { payout } = n.node;
  const rule = payout.applyBlock;
  payout.applyBlock = (...args) => {
    n.judged += 1;
    return rule.apply(payout, args);
  };
  return n;
}
// Such a node that holds the honest chain up to this height, and has judged nothing since it opened.
function at(h, height = h.base, opts = {}) {
  const from = h.node.store;
  const store = new MemoryStore({ snapshotEvery: 1, keepRecent: 1000 });
  store.adopt({ heads: from.heads.slice(0, height), bodies: from.bodies.slice(0, height), snaps: new Map([...from.snaps].filter(([k]) => k <= height)), pruned: 0 });
  const n = taker({ store, clock: h.clock, ...opts });
  assert.equal(n.node.height, height);
  assert.deepEqual(did(n), { own: [], ahead: [], hashed: [], judged: 0 });
  return n;
}
// What it was asked since this was last read.
function did(n) {
  const { judged } = n;
  n.judged = 0;
  return { own: n.own.splice(0), ahead: n.ahead.splice(0), hashed: n.hashed.splice(0), judged };
}

// Blocks given as a peer gives them, on the block at height `from`: the headers checked anew, the
// work done ahead, the blocks taken (undefined: one that does not come).
async function give(n, from, headers, blocks) {
  const checked = n.node.checkHeaders(headers, from);
  assert.equal(checked.ok, true, checked.reason);
  const mine = blocks.map((b) => (b === undefined ? b : copyOf(b)));
  const handle = n.node.workAhead(checked.run, 0, mine);
  await handle.ready;
  const r = n.node.syncChain(checked.run, (height) => {
    const served = mine[height - from - 1];
    if (served === undefined) throw new Error('gone');
    return served;
  }, { take: Math.min(headers.length, blocks.length) });
  handle.drop();
  return r;
}
// The honest next block of T, or something else given for it.
const giveNext = (n, h, served = h.served[0]) => give(n, h.base, [h.headers[0]], [served]);
const giveBad = (n, h, b) => give(n, h.base, [b.header], [b.served]);
const refusal = (h, reason, height = h.base + 1) => ({ ok: false, reason, height });
// The node stands on the honest chain at this height, with the state it has there.
function stands(n, h, height, r) {
  assert.equal(r.ok, true, r.reason);
  assert.equal(n.node.halted, null);
  assert.deepEqual([n.node.height, n.node.tip.id.toString('hex')], [height, headerId(h.node.headers(height, height)[0]).toString('hex')]);
  assert.ok(encodeState(n.node.dumpState()).equals(encodeState(h.node.store.state(height).state)), 'the state of the honest chain there');
}
const taken = (n, h, r) => stands(n, h, h.base + 1, r);
// All the dear work of the honest next block done ahead, and none by the node's own verifier.
const fullWork = (h) => ({ own: [], ahead: [['spend']], hashed: [hexes([h.seat.header])], judged: 1 });

// Each: [what is given for the honest next block, what that is refused for]: refused each time, and
// the block as it is, from another giver, taken.
async function lieThenTruth(h, lies, opts = {}) {
  for (const [lie, reason] of lies) {
    const n = at(h, h.base, opts);
    for (const time of [1, 2]) assert.deepEqual(await giveNext(n, h, lie(copyOf(h.served[0]))), refusal(h, reason), `${reason}, time ${time}`);
    taken(n, h, await giveNext(n, h));
  }
}

// The same block as one that comes fresh: its transactions read, and no body.
function freshOf(header, served) {
  const { body, ...parts } = copyOf(served);
  const txs = blockTxs(body, referenceProofFromWire);
  return { header, ...parts, txs };
}
const fresh = (n, header, served) => n.node.acceptBlock(freshOf(header, served));
const freshNext = (n, h, served = h.served[0]) => fresh(n, h.headers[0], served);
const freshBad = (n, b) => fresh(n, b.header, b.served);
// An answer without the place in the block it is of, which a refusal from memory does not say.
const said = ({ ok, reason }) => ({ ok, reason });
const no = (reason) => ({ ok: false, reason });
const NOTHING = { own: [], ahead: [], hashed: [], judged: 0 };
// The hashes made on the node's own thread since this was last asked.
function onThread(n) {
  const list = [];
  n.hashFault = (header) => {
    list.push(header.toString('hex'));
    return false;
  };
  return () => list.splice(0);
}
// A node that does no work ahead.
const WITHOUT = { proofsAhead: undefined };
// What is not the honest next block's own under its header, each otherwise readable, and what it is
// refused for, fresh and in a sync: a part that is not the header's, whatever a rule of the ledger or
// a verifier would have said of it (a block is held to its header before it is judged).
const changedCommitment = (seat) => attackDagWire(seat, 'coinbase', (cb) => attackDagWire(cb, 'commitment', flipped));
const untrue = (h) => [
  [(served) => attackServed(served, 'body', () => bodyOf(h.rival)), 'block_template'],
  [(served) => attackServed(served, 'body.items', (items) => items.slice(1)), 'block_template'],
  [(served) => attackServed(served, 'body', () => h.node.serve(h.heights.spend).body), 'block_template'],
  [(served) => attackServed(served, 'proof', digestChanged), 'block_template'],
  [(served) => attackServed(served, 'cts', ([a, b]) => [a, flipped(b)]), 'block_template'],
  [(served) => attackServed(served, 'core', flipped), 'block_template'],
  [(served) => attackServed(served, 'seats', ([seat]) => [changedCommitment(seat)]), 'block_parts'],
  [(served) => attackServed(served, 'seats', ([seat]) => [{ ...seat, more: 1n }]), 'block_parts'],
  [(served) => attackServed(served, 'seats', () => []), 'seat_root'],
  [(served) => attackServed(served, 'shares', (shares) => [...shares, { header: h.headers[0], coinbase: served.coinbase, template: served.template }]), 'dag_root'],
  [(served) => attackServed(served, 'coinbase', (cb) => ({ ...cb, more: 1n })), 'block_parts'],
  [(served) => attackServed(served, 'next', () => [Buffer.alloc(48, 7)]), 'next_list'],
];
// What of a node can fail while it judges the honest next block, and what that block is then refused
// for; and the node mended.
const FAULTS = [
  ['seat:pow_error', (n, h) => { n.hashFault = (header) => header.equals(h.seat.header); }],
  ...['verifier_error', 'no_verifier', 'public_inputs'].map((reason) => [`spend_proof:${reason}`, (n) => { n.fault = () => ({ ok: false, reason }); }]),
  ['malformed:x', (n) => { n.fault = () => { throw new Error('x'); }; }],
  ['malformed:x', (n) => { n.node.dag.checkBlock = () => { throw new Error('x'); }; }],
];
function mend(n) {
  n.hashFault = null;
  n.fault = null;
  delete n.node.dag.checkBlock;
}
// Three blocks: the second seats a share dated ahead of the clock at it and at the third, which
// commits it. `come`: when its time has come.
function earlyChain() {
  const { node, clock } = devNode({ store: new MemoryStore({ snapshotEvery: 1, keepRecent: 1000 }) });
  const keys = walletKeys();
  honestNodeMiner({ node, keys, clock }).mine();
  const [second, third] = [1n, 2n].map((k) => node.tip.timeMs + k * 90_000n);
  const come = second + 200_000n;
  assert.ok(come > third + HEADER_AHEAD_MS);
  const early = honestDagShare({ dag: node.dag, keys, tier: shareFloorTier(node.dag.bitsRule(node.tip, come)), timeMs: come, template: { ...node.block(1).template } });
  // (Made and taken by a node whose clock is as far.)
  clock.ms = come;
  for (const [seats, timeMs] of [[[early], second], [[], third]]) {
    const r = node.acceptBlock(honestNodeBlock({ node, keys, seats, timeMs, tier: shareTopTier(node.dag.bitsRule(node.tip, timeMs)) }).block);
    assert.equal(r.ok, true, r.reason);
  }
  assert.deepEqual(hexes(node.serve(3).shares.map((s) => s.header)), hexes([early.wire.header]));
  return { node, clock, come, steps: [[2, second, 'seat:share_time_ahead'], [3, third, 'share_time_ahead']] };
}

// ---- What no memory may do: keep an honest block from being taken. ----

// (A transaction's kind as a caller of acceptBlock wrote it is no part of the bytes its body's roots
// are of, where the kind is `spend`, or is on a spend inside a batch. On a spend it leaves the block
// no byte count, so the block is not its header's and is not judged; inside a batch the block reads as
// its header's, is judged and is refused by name. Neither refusal is the block's.)
test('an honest block given fresh with a kind written on a spend in it is taken when it is given as it is, fresh or in a sync', async () => {
  const h = chain();
  const marks = [
    [h.heights.batch, 'tx_kind', 1, ([batch, ...rest]) => [attackQTx(batch, 'txs', (list) => list.map((one, i) => (i === 0 ? { ...one, kind: 'spend' } : one))), ...rest]],
    [h.base + 1, 'malformed:bytes', 0, ([tx, ...rest]) => [{ ...tx, kind: 'spend' }, ...rest]],
  ];
  for (const [height, reason, judged, mark] of marks) {
    const [header] = h.node.headers(height, height);
    const served = h.node.serve(height);
    const ways = [(n) => fresh(n, header, served), (n) => give(n, height - 1, [header], [served])];
    for (const [i, way] of ways.entries()) {
      const n = at(h, height - 1);
      const marked = attackDagWire(freshOf(header, served), 'txs', mark);
      // (The same each time: nothing is remembered of it.)
      for (const time of [1, 2]) {
        assert.deepEqual(said(n.node.acceptBlock(marked)), no(reason), `time ${time}`);
        assert.equal(did(n).judged, judged, `${reason}, time ${time}`);
      }
      const r = await way(n);
      assert.deepEqual([r.ok, r.reason], [true, undefined], `block ${height}, ${i === 0 ? 'fresh' : 'in a sync'}`);
      stands(n, h, height, r);
    }
  }
});

// (A DiskStore reads a head from its folder each time. No rule of a block asks for the head of the
// block just taken, so a read of it that fails must not leave a sync half way.)
test('honest blocks are taken in one sync though the store cannot read back the heads of those just taken', async () => {
  const h = chain();
  const n = at(h);
  const { store } = n.node;
  const { head } = store;
  store.head = (height) => {
    if (height > h.base) throw Object.assign(new Error('x'), { code: 'EIO' });
    return head.call(store, height);
  };
  let r = null;
  let threw = null;
  try {
    r = await give(n, h.base, h.headers, h.served);
  } catch (e) {
    threw = e.code ?? e.message;
  } finally {
    delete store.head;
  }
  assert.equal(threw, null, 'nothing is thrown out of a sync');
  stands(n, h, h.base + 3, r);
});

// (A verifier's `public_inputs` is said where the public inputs could not be written, whatever threw:
// the node's own memo of verdicts does not keep it as one, node.js remember.)
test('an honest block refused because the public inputs of its proof could not be written is taken when it is given again', async () => {
  const h = chain();
  const n = at(h);
  n.fault = () => ({ ok: false, reason: 'public_inputs' });
  assert.deepEqual(await giveNext(n, h), refusal(h, 'spend_proof:public_inputs'));
  n.fault = null;
  taken(n, h, await giveNext(n, h));
});

// (What is thrown while a seat is read is named `seat:malformed:`, not `malformed:`: share_dag.js
// readShare. The seat stands in for a fault of the node, such as memory that was not there: it
// reads whole when the work ahead reads it, throws while the block is judged, and is whole again.)
test('an honest block refused because reading one of its seats failed while it was judged is taken when it is given again', async () => {
  const h = chain();
  const n = at(h);
  const served = copyOf(h.served[0]);
  const { coinbase } = served.seats[0];
  const { commitment } = coinbase;
  let down = false;
  Object.defineProperty(coinbase, 'commitment', {
    enumerable: true,
    get: () => {
      if (down) throw new Error('x');
      return commitment;
    },
  });
  const checked = n.node.checkHeaders([h.headers[0]], h.base);
  assert.equal(checked.ok, true, checked.reason);
  const handle = n.node.workAhead(checked.run, 0, [served]);
  await handle.ready;
  down = true;
  assert.deepEqual(n.node.syncChain(checked.run, () => served), refusal(h, 'seat:malformed:x'));
  down = false;
  handle.drop();
  taken(n, h, await giveNext(n, h));
});

// (A body 1,000 blocks deep is taken without its proofs, under the work on top of it: no proof of it
// is asked for. A node that was given the same block whole before, and refused it for its proof,
// must not part from the others there.)
test('a block refused for its proof and then given without its proofs, deep enough for that, gets the same answer from a node that refused it before and from one that never saw it', async () => {
  const h = chain();
  const b = h.bad.find(({ kind }) => kind === 'a failing proof');
  const list = [b.header, ...headersAbove(h, b.header, h.base + 1, PROOF_PRUNE_DEPTH)];
  const clock = { ms: decodeHeader(list.at(-1)).timeMs };
  const [x, y] = [at(h, h.base, { clock }), at(h, h.base, { clock })];
  assert.deepEqual(await giveBad(x, h, b), refusal(h, b.reason));
  const bare = attackServed(b.served, 'body', pruneProofs);
  const said = [];
  for (const n of [x, y]) said.push(await give(n, h.base, list, [bare]));
  assert.deepEqual(said[0], said[1]);
  assert.deepEqual(x.node.tip.id, y.node.tip.id);
  assert.ok(stateOf(x.node).equals(stateOf(y.node)));
});

// ---- (i) The clock. ----

test('an honest block refused for the clock, its own time or that of a share or a seat in it, is taken once the clock has come, though it was read as its header\'s before the clock went back', async () => {
  const h = earlyChain();
  const { node, clock, come } = h;
  const n = at(h, 1);
  for (const [height, timeMs, reason] of h.steps) {
    const headers = node.headers(height, height);
    const served = node.serve(height);
    clock.ms = timeMs;
    for (const time of [1, 2]) assert.deepEqual(await give(n, height - 1, headers, [served]), { ok: false, reason, height }, `time ${time}`);
    // Its headers checked and its work done ahead with the clock where it should be, and the block
    // judged with the clock set back: before the share's time, and before the block's own.
    for (const [back, why] of [[timeMs, reason], [0n, 'block_time_ahead']]) {
      clock.ms = come;
      const { run } = n.node.checkHeaders(headers, height - 1);
      const handle = n.node.workAhead(run, 0, [served]);
      await handle.ready;
      clock.ms = back;
      assert.deepEqual(n.node.syncChain(run, () => served), { ok: false, reason: why, height });
      handle.drop();
    }
    assert.deepEqual(n.node.checkHeaders(headers, height - 1), { ok: false, reason: 'block_time_ahead', height });
    clock.ms = come;
    stands(n, h, height, await give(n, height - 1, headers, [served]));
  }
});

// ---- (ii) What could not be checked. ----

test('an honest block whose seat or header could not be hashed, or whose proof its verifier gave no verdict on, is taken once that is over', async () => {
  const h = chain();
  // The hash of its seat.
  const n = at(h);
  n.hashFault = (header) => header.equals(h.seat.header);
  for (const time of [1, 2]) assert.deepEqual(await giveNext(n, h), refusal(h, 'seat:pow_error'), `time ${time}`);
  n.hashFault = null;
  taken(n, h, await giveNext(n, h));
  // The hash of its own header.
  const m = at(h);
  m.hashFault = () => true;
  assert.deepEqual(m.node.checkHeaders([h.headers[0]], h.base), refusal(h, 'pow_error'));
  m.hashFault = null;
  taken(m, h, await giveNext(m, h));
  // The verifier.
  const k = at(h);
  k.fault = () => ({ ok: false, reason: 'verifier_error' });
  for (const time of [1, 2]) assert.deepEqual(await giveNext(k, h), refusal(h, 'spend_proof:verifier_error'), `time ${time}`);
  k.fault = null;
  taken(k, h, await giveNext(k, h));
});

test('an honest block refused by a node that had no verifier for a proof of its kind is taken once the node has it', async () => {
  const h = chain();
  for (const [kind, name] of [['claim', 'verifyClaim'], ['lock', 'verifyLock'], ['batch', 'verifyBatch']]) {
    const height = h.heights[kind];
    const n = at(h, height - 1);
    const { ledger } = n.node;
    const verifier = ledger[name];
    assert.equal(typeof verifier, 'function');
    const once = () => give(n, height - 1, h.node.headers(height, height), [h.node.serve(height)]);
    ledger[name] = undefined;
    for (const time of [1, 2]) assert.deepEqual(await once(), refusal(h, `${kind}_proof:no_verifier`, height), `time ${time}`);
    ledger[name] = verifier;
    stands(n, h, height, await once());
  }
});

// ---- (iii), (iv), (v) An honest header with something else beside it. ----

test('an honest block given without its proofs too early, or with a proof or its ciphertexts absent, is taken when it is given whole', async () => {
  await lieThenTruth(chain(), [
    [(served) => attackServed(served, 'body', pruneProofs), 'proofs_pruned_early'],
    [(served) => attackServed(served, 'proof', () => undefined), 'malformed:qr_body_pruned'],
    [(served) => attackServed(served, 'body', pruneDelivery), 'delivery_pruned'],
  ]);
});

test('an honest block whose body was cut short or changed on the way is taken when another giver gives it as it is', async () => {
  await lieThenTruth(chain(), [
    // Its one item dropped.
    [(served) => attackServed(served, 'body.items', (items) => items.slice(1)), 'block_template'],
    // One byte of its proof: the proof does not read, and reads but does not hold.
    [(served) => attackServed(served, 'proof', flipped), 'malformed:qr_state_form'],
    [(served) => attackServed(served, 'proof', digestChanged), 'block_template'],
    // One byte of its core: the last, the high byte of its levy, and one of its first four.
    [(served) => attackServed(served, 'core', flipped), 'block_template'],
    [(served) => attackServed(served, 'core', (core) => Buffer.concat([flipped(core.subarray(0, 1)), core.subarray(1)])), 'malformed:qr_tx_magic'],
    // One byte of a ciphertext, which its proof is bound to, and a ciphertext cut short.
    [(served) => attackServed(served, 'cts', ([a, b]) => [a, flipped(b)]), 'block_template'],
    [(served) => attackServed(served, 'cts', ([a, b]) => [a, b.subarray(1)]), 'malformed:qr_body_cts'],
  ]);
});

test('an honest block given with one of its claims dropped is taken when it is given whole', async () => {
  const h = chain();
  const height = h.heights.claim;
  const n = at(h, height - 1);
  const served = h.node.serve(height);
  const once = (what) => give(n, height - 1, h.node.headers(height, height), [what]);
  assert.ok(served.body.items.length > 1);
  const cut = attackServed(served, 'body.items', (items) => items.slice(1));
  for (const time of [1, 2]) assert.deepEqual(await once(cut), refusal(h, 'block_template', height), `time ${time}`);
  stands(n, h, height, await once(served));
});

test('an honest header given with another body that can be read, not its own, does not keep the block from being taken with its own', async () => {
  const h = chain();
  await lieThenTruth(h, [
    // An honest send of the same coin, that keeps every rule of the ledger; the bodies of other blocks.
    [(served) => attackServed(served, 'body', () => bodyOf(h.rival)), 'block_template'],
    [(served) => attackServed(served, 'body', () => h.node.serve(h.heights.spend).body), 'block_template'],
    [(served) => attackServed(served, 'body', () => h.node.serve(h.heights.claim).body), 'block_template'],
  ]);
});

// ---- (vi) The chain changes. ----

test('an honest block given while the node\'s tip is not its parent is not judged, and is taken when its parent is the tip', async () => {
  const h = chain();
  const n = at(h, h.base - 1);
  // The node has the headers of T and of the block on it, and not T itself.
  const { run } = n.node.checkHeaders(h.node.headers(h.base, h.base + 1), h.base - 1);
  assert.equal(run.length, 2);
  const served = copyOf(h.served[0]);
  for (const time of [1, 2]) {
    const handle = n.node.workAhead(run, 1, [served]);
    await handle.ready;
    assert.deepEqual(n.node.syncChain(run, () => served, { skip: 1 }), refusal(h, 'header_prev', h.base), `time ${time}`);
    handle.drop();
  }
  assert.equal(n.node.acceptBlock(h.next[0]).reason, 'block_orphan');
  assert.deepEqual(did(n), { own: [], ahead: [], hashed: [], judged: 0 });
  stands(n, h, h.base, await give(n, h.base - 1, h.node.headers(h.base, h.base), [h.node.serve(h.base)]));
  did(n);
  taken(n, h, await giveNext(n, h));
  assert.deepEqual(did(n), fullWork(h));
});

test('a block whose headers were checked on a tip the node then left for another block is not judged, and the node goes over to it with the next', async () => {
  const h = chain();
  const n = at(h);
  const { run } = n.node.checkHeaders([h.headers[0]], h.base);
  const served = copyOf(h.served[0]);
  assert.equal(n.node.acceptBlock(h.other).ok, true);
  did(n);
  const handle = n.node.workAhead(run, 0, [served]);
  await handle.ready;
  assert.deepEqual(n.node.syncChain(run, () => served), refusal(h, 'header_prev', h.base + 2));
  handle.drop();
  assert.deepEqual(did(n), { own: [], ahead: [], hashed: [], judged: 0 });
  assert.deepEqual(n.node.acceptBlock(h.next[0]), { ok: true, side: true, id: headerId(h.headers[0]) });
  stands(n, h, h.base + 2, n.node.acceptBlock(h.next[1]));
});

// (A node leaves T only for a chain with more work, and comes back only to one with more again: T is
// then never its tip a second time. T is the block's parent again where the node checks a chain
// from genesis beside its own, which is how the block is judged once more here.)
test('blocks refused on T are refused for the same reasons when the node has gone over to another chain, and the node goes back to the honest chain on T', async () => {
  const h = chain();
  const [x, y] = [at(h), at(h)];
  for (const b of h.bad) assert.deepEqual(await giveBad(x, h, b), refusal(h, b.reason), b.kind);
  // Another chain, from the block below T: two blocks.
  const clock = { ms: h.clock.ms };
  const side = at(h, h.base - 1, { clock });
  const miner = honestNodeMiner({ node: side.node, keys: walletKeys(), clock });
  const [s1, s2] = [miner.mine(), miner.mine()];
  assert.deepEqual(x.node.acceptBlock(s1.block), { ok: true, side: true, id: s1.id });
  const over = x.node.acceptBlock(s2.block);
  assert.equal(over.ok, true, over.reason);
  assert.deepEqual([over.reorg.fork, over.reorg.left, over.reorg.taken], [h.base - 1, 1, 2]);
  const there = stateOf(x.node);
  assert.ok(there.equals(stateOf(side.node)));

  // The chain up to T, the block, and a header on it: more work than the node's own.
  const below = h.node.headers(1, h.base);
  for (const b of h.bad) {
    const { run, reason } = x.node.checkHeaders([...below, b.header, ...headersAbove(h, b.header, h.base + 1, 1)], 0);
    assert.ok(run, reason);
    const r = x.node.syncChain(run, (height) => (height <= h.base ? h.node.serve(height) : copyOf(b.served)));
    assert.deepEqual(r, refusal(h, b.reason), b.kind);
    assert.deepEqual(r, await giveBad(y, h, b), 'as a node that never saw it says');
    assert.ok(stateOf(x.node).equals(there), 'and the node is where it was');
  }

  // Back to the chain on T.
  assert.deepEqual(x.node.acceptBlock(h.next[0]), { ok: true, side: true, id: headerId(h.headers[0]) });
  const back = x.node.acceptBlock(h.next[1]);
  stands(x, h, h.base + 2, back);
  assert.deepEqual([back.reorg.fork, back.reorg.left, back.reorg.taken], [h.base - 1, 2, 3]);
  stands(y, h, h.base + 2, await give(y, h.base, h.headers.slice(0, 2), h.served.slice(0, 2)));
  for (const b of h.bad) assert.deepEqual(await giveBad(x, h, b), await giveBad(y, h, b), b.kind);
  for (const n of [x, y]) stands(n, h, h.base + 3, await give(n, h.base + 2, h.headers.slice(2), h.served.slice(2)));
});

test('a node that holds a remembered refusal of a block and one that never saw it end on the same tip for the same reasons, in whatever order the block and the honest chain come, and the honest block beside it has all its work done ahead', async () => {
  const h = chain();
  // B: the refused block, each time from another giver; a number: that many blocks of the honest
  // chain in one stretch.
  const orders = [['B', 'B', 3], [3, 'B'], [1, 'B', 2], ['B', 1, 'B', 2, 'B'], ['B', 1, 1, 'B', 1]];
  for (const b of h.bad) {
    for (const order of orders) {
      const what = `${b.kind}: ${order.join(' ')}`;
      const [x, y] = [at(h), at(h)];
      assert.deepEqual(await giveBad(x, h, b), refusal(h, b.reason), what);
      const said = [];
      for (const n of [x, y]) {
        const answers = [];
        let height = h.base;
        for (const step of order) {
          did(n);
          if (step === 'B') {
            const r = await giveBad(n, h, b);
            // (On T it is refused for what is wrong with it; past T it does not join the tip.)
            assert.deepEqual(r, height === h.base ? refusal(h, b.reason) : refusal(h, 'header_prev', height + 1), what);
            answers.push(r);
            continue;
          }
          const from = height - h.base;
          const r = await give(n, height, h.headers.slice(from, from + step), h.served.slice(from, from + step));
          height += step;
          stands(n, h, height, r);
          if (from === 0) assert.deepEqual(did(n), { ...fullWork(h), judged: step }, what);
          answers.push(r);
        }
        assert.equal(height, h.base + 3);
        said.push(answers);
      }
      assert.deepEqual(said[0], said[1], what);
      assert.deepEqual(x.node.tip.id, y.node.tip.id, what);
      assert.ok(stateOf(x.node).equals(stateOf(y.node)), what);
    }
  }
});

// ---- (vii) The bad copy first. ----

test('an honest block whose bad copy came first is taken from the next giver, with all its work done ahead', async () => {
  const h = chain();
  const work = fullWork(h);
  const [header] = h.headers;
  // Each: the untrue part and the reason. Nothing at all is done for the bad copy: no seat of it is
  // hashed ahead, though they are the block's own, no proof is checked, and it is not judged.
  const lies = [
    [(served) => attackServed(served, 'shares', (shares) => [...shares, { header, coinbase: served.coinbase, template: served.template }]), 'dag_root'],
    [(served) => attackServed(served, 'coinbase', (cb) => ({ ...cb, more: 1n })), 'block_parts'],
    [(served) => attackServed(served, 'seats', ([seat]) => [attackDagWire(seat, 'coinbase', (cb) => attackDagWire(cb, 'commitment', flipped))]), 'block_parts'],
    [(served) => attackServed(served, 'seats', ([seat]) => [{ ...seat, header: workless(seat.header).header }]), 'seat_root'],
    [(served) => attackServed(served, 'body', () => bodyOf(h.rival)), 'block_template'],
    [(served) => attackServed(served, 'body', pruneProofs), 'proofs_pruned_early'],
    [(served) => attackServed(served, 'body.items', (items) => items.map((item) => ({ ...item, kind: 9 }))), 'malformed:qr_tx_kind'],
  ];
  for (const [lie, reason] of lies) {
    const n = at(h);
    assert.deepEqual(await giveNext(n, h, lie(copyOf(h.served[0]))), refusal(h, reason));
    assert.deepEqual(did(n), NOTHING, `${reason}: nothing done for the bad copy`);
    taken(n, h, await giveNext(n, h));
    assert.deepEqual(did(n), work, reason);
  }
});

// ---- (viii) The memory itself. ----

test('no more than 1,024 refused blocks are answered from memory: with one more the oldest is judged again, and the honest block on the same parent is taken', async () => {
  const h = chain();
  const [{ block, served, reason }] = h.bad;
  // Blocks on T, each of its own header and coinbase, all with the seats that show no work.
  const blocks = Array.from({ length: 1025 }, () => {
    const { wire } = honestDagShare({ dag: h.node.dag, keys: h.keys, tier: h.tier, parent: h.node.at(h.base), timeMs: h.timeMs, template: block.template, asBlock: true });
    return { header: wire.header, served: { ...served, coinbase: wire.coinbase } };
  });
  const n = at(h);
  const judged = async (b) => {
    did(n);
    assert.deepEqual(await giveBad(n, h, b), refusal(h, reason));
    return did(n).judged;
  };
  for (const b of blocks.slice(0, 1024)) assert.equal(await judged(b), 1);
  assert.equal(await judged(blocks[0]), 0, 'the oldest of 1,024 is remembered');
  assert.equal(await judged(blocks[1024]), 1);
  for (const i of [1, 1024]) assert.equal(await judged(blocks[i]), 0, `block ${i}`);
  assert.equal(await judged(blocks[0]), 1, 'and forgotten with one more');
  taken(n, h, await giveNext(n, h));
});

test('the first reason a block was refused for is the one kept, whatever is given under its header after that', async () => {
  const h = chain();
  const b = h.bad.find(({ kind }) => kind === 'a failing proof');
  const n = at(h);
  assert.deepEqual(await giveBad(n, h, b), refusal(h, b.reason));
  assert.equal(did(n).judged, 1);
  // Another body under its header is refused for not being its own, not judged, and changes nothing.
  assert.deepEqual(await give(n, h.base, [b.header], [attackServed(b.served, 'body', () => bodyOf(h.rival))]), refusal(h, 'block_template'));
  assert.equal(did(n).judged, 0);
  assert.deepEqual(await giveBad(n, h, b), refusal(h, b.reason));
  assert.equal(did(n).judged, 0);
  taken(n, h, await giveNext(n, h));

  // First refused for a fault of the node: that is kept, and is no answer. It is judged each time.
  const m = at(h);
  m.fault = () => { throw new Error('x'); };
  assert.deepEqual(await giveBad(m, h, b), refusal(h, 'malformed:x'));
  m.fault = null;
  did(m);
  for (const time of [1, 2]) {
    assert.deepEqual(await giveBad(m, h, b), refusal(h, b.reason), `time ${time}`);
    const { ahead, judged } = did(m);
    assert.deepEqual([ahead, judged], [[], 1], `time ${time}`);
  }
  taken(m, h, await giveNext(m, h));
});

test('a node opened again on the same store remembers no refusal: it judges each block afresh, and takes an honest one it had refused', async () => {
  const h = chain();
  const n = at(h);
  // A verifier that is wrong about an honest proof: its verdict is a verdict, until the node is opened
  // with one that is right.
  n.fault = () => ({ ok: false, reason: 'refused' });
  assert.deepEqual(await giveNext(n, h), refusal(h, 'spend_proof:refused'));
  n.fault = null;
  for (const b of h.bad) assert.deepEqual(await giveBad(n, h, b), refusal(h, b.reason), b.kind);
  did(n);
  for (const b of h.bad) assert.deepEqual(await giveBad(n, h, b), refusal(h, b.reason), b.kind);
  assert.equal(did(n).judged, 0, 'from memory');
  const { store } = n.node;
  n.node.close();

  const again = taker({ store, clock: h.clock });
  assert.equal(again.node.height, h.base);
  for (const b of h.bad) {
    did(again);
    assert.deepEqual(await giveBad(again, h, b), refusal(h, b.reason), b.kind);
    assert.equal(did(again).judged, 1, b.kind);
  }
  taken(again, h, await giveNext(again, h));
  assert.deepEqual(did(again), fullWork(h));
});

// ---- (ix) A fault while an honest block is judged. ----

test('an honest block refused once because something of the node threw while it was judged gets no work ahead again, and is judged again and taken', async () => {
  const h = chain();
  // What throws once: the verifier, and the check of its shares.
  const faults = [
    (n) => {
      n.fault = () => { throw new Error('x'); };
      return () => { n.fault = null; };
    },
    (n) => {
      n.node.dag.checkBlock = () => { throw new Error('x'); };
      return () => { delete n.node.dag.checkBlock; };
    },
  ];
  for (const [i, fail] of faults.entries()) {
    const n = at(h);
    const mend = fail(n);
    assert.deepEqual(await giveNext(n, h), refusal(h, 'malformed:x'), `fault ${i}`);
    mend();
    did(n);
    taken(n, h, await giveNext(n, h));
    assert.deepEqual(did(n), { own: ['spend'], ahead: [], hashed: [], judged: 1 }, `fault ${i}`);
  }
});

// ---- (x) What the sync says of a body without its proofs before it judges the block. ----

test('an honest block come without its proofs, refused for the work its headers show, is taken when it is given again under headers that show enough', async () => {
  const h = chain();
  const longer = [h.headers[0], ...headersAbove(h, h.headers[0], h.base + 1, PROOF_PRUNE_DEPTH + 1)];
  const shorter = longer.slice(0, -1);
  const clock = { ms: decodeHeader(longer.at(-1)).timeMs };
  const bare = attackServed(h.served[0], 'body', pruneProofs);
  const done = { ok: true, height: h.base + 1, pruned: 1, whole: 0, more: longer.length - 1 };

  // Less than the node has seen headers show. The block is read as its header's first, and the
  // longer run's headers come before it is judged.
  const n = at(h, h.base, { clock });
  const { run } = n.node.checkHeaders(shorter, h.base);
  const served = copyOf(bare);
  const handle = n.node.workAhead(run, 0, [served]);
  await handle.ready;
  assert.deepEqual(did(n).hashed, [hexes([h.seat.header])], 'read as its header\'s');
  assert.deepEqual(await give(n, h.base, longer, [undefined]), refusal(h, 'sync_fetch'));
  for (const time of [1, 2]) assert.deepEqual(n.node.syncChain(run, () => served, { take: 1 }), refusal(h, 'pruned_work_behind'), `time ${time}`);
  handle.drop();
  assert.equal(did(n).judged, 0);
  const r = await give(n, h.base, longer, [bare]);
  assert.deepEqual(r, done);
  taken(n, h, r);

  // Less than the node asks of any chain.
  const plain = at(h, h.base, { clock });
  const floor = plain.node.work + plain.node.checkHeaders(longer, h.base).run.work;
  const m = at(h, h.base, { clock, minPrunedWork: floor });
  for (const time of [1, 2]) assert.deepEqual(await give(m, h.base, shorter, [bare]), refusal(h, 'pruned_work_floor'), `time ${time}`);
  const s = await give(m, h.base, longer, [bare]);
  assert.deepEqual(s, done);
  taken(m, h, s);
});

// ---- (xi) A body without its proofs, each part of it. ----

// (Each untrue body differs from the block's own in what one comparison of the reading asks: its
// cores, its ciphertexts, the proof root it kept. The dropped item changes the cores and the
// ciphertexts too, so no honest block shows the count alone: the block mined with a wrong count does.)
test('an honest block deep enough to come without its proofs, given so with one part of its body changed, is refused that time only, and taken when another giver gives it as it is', async () => {
  const h = chain();
  const next = h.base + 1;
  const { claim } = h.heights;
  const deep = (height) => {
    const [header] = h.node.headers(height, height);
    const list = [header, ...headersAbove(h, header, height, PROOF_PRUNE_DEPTH)];
    return { list, end: decodeHeader(list.at(-1)).timeMs, bare: attackServed(h.node.serve(height), 'body', pruneProofs) };
  };
  const runs = new Map([next, claim].map((height) => [height, deep(height)]));
  assert.ok(runs.get(claim).bare.body.items.length > 1);
  const lies = [
    ['a core', next, (bare) => attackServed(bare, 'core', flipped), 'block_template'],
    ['a ciphertext', next, (bare) => attackServed(bare, 'cts', ([a, b]) => [a, flipped(b)]), 'block_template'],
    ['the proof root', next, (bare) => attackServed(bare, 'body.proofRoot', flipped), 'block_template'],
    ['an item', claim, (bare) => attackServed(bare, 'body.items', (items) => items.slice(1)), 'block_template'],
  ];
  for (const [what, height, lie, reason] of lies) {
    const { list, end, bare } = runs.get(height);
    const n = at(h, height - 1, { clock: { ms: end } });
    for (const time of [1, 2]) {
      assert.deepEqual(await give(n, height - 1, list, [lie(copyOf(bare))]), refusal(h, reason, height), `${what}, time ${time}`);
      assert.equal(did(n).judged, 0, `${what}, time ${time}`);
    }
    const r = await give(n, height - 1, list, [bare]);
    assert.deepEqual([r.ok, r.reason, r.pruned], [true, undefined, 1], what);
    stands(n, h, height, r);
  }
});

// (The reading of such a block holds its lists, its shares, its seats and its own parts to the header
// as it does a whole one's: nothing is hashed ahead for it, and nothing of it is judged or kept.)
test('an honest block deep enough to come without its proofs, given so with a seat, a share, its own coinbase or one of its lists changed, is refused for that alone each time, at no work, and taken when it is given as it is', async () => {
  const h = chain();
  const more = (x) => attackDagWire(x, 'more', () => 1n);
  const parent = h.node.at(h.base);
  const timeMs = parent.timeMs + 60_000n;
  const stray = honestDagShare({ dag: h.node.dag, keys: h.keys, parent, timeMs, tier: shareFloorTier(h.node.dag.bitsRule(parent, timeMs)), template: { ...h.node.block(h.base).template } }).wire;
  const own = [
    ['a part more in its own coinbase', 'coinbase', more, 'block_parts'],
    ['another commitment in its own coinbase', 'coinbase', (cb) => attackDagWire(cb, 'commitment', flipped), 'share_coinbase'],
    ['a list that names one more', 'next', (next) => [...next, Buffer.alloc(48, 7)], 'next_list'],
  ];
  const cases = [
    // A block that names one transaction.
    [h.base, [...own, ['a list that names another', 'next', ([digest]) => [flipped(digest)], 'next_list'], ['a list that names none', 'next', () => [], 'next_list']]],
    // One that holds a transaction and seats a share.
    [h.base + 1, [
      ...own,
      ['a seat with another commitment', 'seats', ([seat]) => [changedCommitment(seat)], 'block_parts'],
      ['a seat with a part more', 'seats', ([seat]) => [more(seat)], 'block_parts'],
      ['no seat', 'seats', () => [], 'seat_root'],
      ['another seat in its place', 'seats', () => [stray], 'seat_root'],
    ]],
    // One that commits a share.
    [h.base + 2, [
      ...own,
      ['a share with another commitment', 'shares', ([share]) => [changedCommitment(share)], 'share_coinbase'],
      ['a share with a part more', 'shares', ([share]) => [more(share)], 'malformed:share'],
      ['no share', 'shares', () => [], 'dag_root'],
      ['another share in its place', 'shares', () => [stray], 'dag_root'],
      ['a seat it has not', 'seats', () => [stray], 'seat_root'],
    ]],
  ];
  assert.deepEqual(cases.map(([height]) => {
    const { next, body, seats, shares } = h.node.serve(height);
    return [next.length, body.items.length, seats.length, shares.length];
  }), [[1, 0, 0, 0], [0, 1, 1, 0], [0, 0, 0, 1]]);
  for (const [height, lies] of cases) {
    const [header] = h.node.headers(height, height);
    const list = [header, ...headersAbove(h, header, height, PROOF_PRUNE_DEPTH)];
    const whole = h.node.serve(height);
    const bare = attackServed(whole, 'body', pruneProofs);
    const clock = { ms: decodeHeader(list.at(-1)).timeMs };
    for (const [form, given, headers] of [['without its proofs', bare, list], ['whole', whole, [header]]]) {
      for (const [what, field, lie, reason] of lies) {
        const say = `block ${height}, ${form}: ${what}`;
        const n = at(h, height - 1, { clock });
        for (const time of [1, 2]) {
          assert.deepEqual(await give(n, height - 1, headers, [attackServed(copyOf(given), field, lie)]), refusal(h, reason, height), `${say}, time ${time}`);
          assert.deepEqual(did(n), NOTHING, `${say}, time ${time}`);
        }
        const r = await give(n, height - 1, headers, [given]);
        assert.equal(did(n).judged, 1, say);
        stands(n, h, height, r);
      }
    }
  }
});

test('a block mined with a wrong count of its items is not read as its header\'s when it comes without its proofs: it is refused each time, and not judged', async () => {
  const h = chain();
  const { block } = attackNodeBlock({ node: at(h).node, keys: h.keys, timeMs: h.timeMs, tier: h.tier }, 'template', (t) => ({ ...t, items: t.items + 1n }));
  const list = [block.header, ...headersAbove(h, block.header, h.base + 1, PROOF_PRUNE_DEPTH)];
  const bare = attackServed(servedOf(block), 'body', pruneProofs);
  const n = at(h, h.base, { clock: { ms: decodeHeader(list.at(-1)).timeMs } });
  for (const time of [1, 2]) {
    assert.deepEqual(await give(n, h.base, list, [bare]), refusal(h, 'block_template'));
    assert.equal(did(n).judged, 0, `time ${time}`);
  }
  taken(n, h, await giveNext(n, h));
});

// ---- (xii) A block that comes fresh on the tip. ----

test('a mined bad block given fresh again is refused for the same reason and not judged again, and the honest block on the same parent is taken', () => {
  const h = chain();
  for (const b of h.bad) {
    const n = at(h);
    const made = onThread(n);
    assert.deepEqual(said(freshBad(n, b)), no(b.reason), b.kind);
    assert.equal(did(n).judged, 1, b.kind);
    made();
    for (const time of [2, 3]) {
      assert.deepEqual(said(freshBad(n, b)), no(b.reason), `${b.kind}, time ${time}`);
      assert.deepEqual([did(n), made()], [NOTHING, []], `${b.kind}, time ${time}`);
    }
    taken(n, h, freshNext(n, h));
  }
});

test('an honest block refused fresh for the clock is taken fresh once its time, or that of a share or a seat in it, has come', () => {
  const h = chain();
  const clock = { ms: h.timeMs - HEADER_AHEAD_MS - 1n };
  const n = at(h, h.base, { clock });
  for (const time of [1, 2]) assert.deepEqual(said(freshNext(n, h)), no('block_time_ahead'), `time ${time}`);
  clock.ms = h.timeMs;
  taken(n, h, freshNext(n, h));

  const e = earlyChain();
  const m = at(e, 1);
  for (const [height, timeMs, reason] of e.steps) {
    const [header] = e.node.headers(height, height);
    const served = e.node.serve(height);
    e.clock.ms = timeMs;
    for (const time of [1, 2]) assert.deepEqual(said(fresh(m, header, served)), no(reason), `${reason}, time ${time}`);
    e.clock.ms = e.come;
    stands(m, e, height, fresh(m, header, served));
  }
});

test('an honest block that seats or commits a share dated ahead of the clock is judged once before its time, however it is given, and is taken the moment its time has come, fresh and in a sync, with its work done ahead', async () => {
  for (const opts of [{}, WITHOUT]) {
    for (const before of ['fresh', 'sync']) {
      for (const then of ['fresh', 'sync']) {
        const e = earlyChain();
        const n = at(e, 1, opts);
        const made = onThread(n);
        for (const [height, timeMs, reason] of e.steps) {
          const what = `${opts === WITHOUT ? 'no work ahead, ' : ''}block ${height}, ${before}, then ${then}`;
          const headers = e.node.headers(height, height);
          const served = e.node.serve(height);
          const once = (way) => (way === 'fresh' ? fresh(n, headers[0], served) : give(n, height - 1, headers, [served]));
          e.clock.ms = timeMs;
          assert.deepEqual(said(await once(before)), no(reason), what);
          assert.deepEqual(did(n), { ...NOTHING, judged: 1 }, what);
          made();
          // (To the last millisecond before a header of that date may be taken.)
          for (const ms of [timeMs, e.come - HEADER_AHEAD_MS - 1n]) {
            e.clock.ms = ms;
            for (const way of ['fresh', 'sync']) {
              assert.deepEqual(said(await once(way)), no(reason), `${what}, again ${way}`);
              assert.deepEqual([did(n), made()], [NOTHING, []], `${what}, again ${way}`);
            }
          }
          e.clock.ms = e.come - HEADER_AHEAD_MS;
          stands(n, e, height, await once(then));
          const seats = served.seats.map((s) => s.header);
          assert.deepEqual(did(n), { ...NOTHING, hashed: opts !== WITHOUT && then === 'sync' && seats.length > 0 ? [hexes(seats)] : [], judged: 1 }, what);
        }
      }
    }
  }
});

test('a copy of an honest block that claims a seat dated ahead of the clock, which its template does not name, does not keep the block from being taken, nor one that waited for its own time once that has come', async () => {
  // A share on this block of the chain, dated far ahead.
  const strayOn = ({ node, keys }, height, timeMs) => {
    const parent = node.at(height);
    return honestDagShare({ dag: node.dag, keys, parent, timeMs, tier: shareFloorTier(node.dag.bitsRule(parent, timeMs)), template: { ...node.block(height).template } }).wire;
  };
  // (It is refused for the list, before a seat of it is looked at.)
  const why = 'seat_root';
  const h = chain();
  const claimed = attackServed(h.served[0], 'seats', () => [strayOn(h, h.base, h.clock.ms + 10_000_000n)]);
  for (const bad of [freshNext, giveNext]) {
    for (const way of [freshNext, giveNext]) {
      const n = at(h);
      for (const time of [1, 2]) {
        assert.deepEqual(said(await bad(n, h, claimed)), no(why), `time ${time}`);
        assert.deepEqual(did(n), NOTHING, `time ${time}`);
      }
      taken(n, h, await way(n, h));
      if (way === giveNext) assert.deepEqual(did(n), fullWork(h));
    }
  }
  // A block that seats a share dated ahead of its own, refused for that and remembered.
  for (const bad of ['fresh', 'sync']) {
    for (const way of ['fresh', 'sync']) {
      const e = earlyChain();
      const n = at(e, 1);
      const [[height, timeMs, reason]] = e.steps;
      const headers = e.node.headers(height, height);
      const served = e.node.serve(height);
      const once = (as, what) => (as === 'fresh' ? fresh(n, headers[0], what) : give(n, height - 1, headers, [what]));
      const stray = strayOn({ node: e.node, keys: h.keys }, 1, e.come + 10_000_000n);
      e.clock.ms = timeMs;
      assert.deepEqual(said(await once(bad, served)), no(reason));
      e.clock.ms = e.come;
      for (const seats of [[stray], [...served.seats, stray]]) assert.deepEqual(said(await once(bad, attackServed(served, 'seats', () => seats))), no(why), bad);
      stands(n, e, height, await once(way, served));
    }
  }
});

test('an honest block refused fresh because something of the node failed while it was judged is taken fresh once that is over', () => {
  const h = chain();
  for (const [reason, fail] of [...FAULTS, ['pow_error', (n) => { n.hashFault = () => true; }]]) {
    const n = at(h);
    fail(n, h);
    for (const time of [1, 2]) assert.deepEqual(said(freshNext(n, h)), no(reason), `${reason}, time ${time}`);
    mend(n);
    taken(n, h, freshNext(n, h));
  }
});

test('an honest header given fresh with something beside it that is not its own does not keep the block from being taken as it is, fresh or in a sync', async () => {
  const h = chain();
  for (const [lie, reason] of untrue(h)) {
    for (const way of [freshNext, giveNext]) {
      const n = at(h);
      for (const time of [1, 2]) assert.deepEqual(said(freshNext(n, h, lie(copyOf(h.served[0])))), no(reason), `${reason}, time ${time}`);
      taken(n, h, await way(n, h));
    }
    // And the other way round: the untrue one in a sync, the block as it is fresh.
    const n = at(h);
    assert.deepEqual(await giveNext(n, h, lie(copyOf(h.served[0]))), refusal(h, reason));
    taken(n, h, freshNext(n, h));
  }
});

test('a block refused fresh is refused from memory in a sync, and one refused in a sync is refused from memory fresh', async () => {
  const h = chain();
  for (const opts of [{}, WITHOUT]) {
    for (const b of h.bad) {
      const n = at(h, h.base, opts);
      assert.deepEqual(said(freshBad(n, b)), no(b.reason), b.kind);
      did(n);
      assert.deepEqual(await giveBad(n, h, b), refusal(h, b.reason), b.kind);
      assert.deepEqual(did(n), NOTHING, `${b.kind}: fresh, then in a sync`);
      taken(n, h, await giveNext(n, h));

      const m = at(h, h.base, opts);
      assert.deepEqual(await giveBad(m, h, b), refusal(h, b.reason), b.kind);
      did(m);
      assert.deepEqual(said(freshBad(m, b)), no(b.reason), b.kind);
      assert.deepEqual(did(m), NOTHING, `${b.kind}: in a sync, then fresh`);
      taken(m, h, freshNext(m, h));
    }
  }
});

test('a node that remembers a refused block and one that never saw it, given the same things fresh and in a sync in the same order, give the same answers and end on the same tip', async () => {
  const h = chain();
  // F, S: the refused block, fresh and in a sync; f, s: the next block of the honest chain, so.
  const orders = ['FSfsFs', 'SFsfSf', 'FFsSsf', 'fFSss', 'SfFFsf'];
  for (const b of h.bad) {
    for (const order of orders) {
      for (const before of ['F', 'S']) {
        const what = `${b.kind}: ${before}, then ${order}`;
        const [x, y] = [at(h), at(h)];
        assert.equal((before === 'F' ? freshBad(x, b) : await giveBad(x, h, b)).reason, b.reason, what);
        const answers = [];
        for (const n of [x, y]) {
          const list = [];
          let i = 0;
          for (const step of order) {
            const r = await {
              F: () => freshBad(n, b),
              S: () => giveBad(n, h, b),
              f: () => fresh(n, h.headers[i], h.served[i]),
              s: () => give(n, h.base + i, [h.headers[i]], [h.served[i]]),
            }[step]();
            if (step === 'f' || step === 's') {
              i += 1;
              stands(n, h, h.base + i, r);
            } else if (i === 0) assert.deepEqual(said(r), no(b.reason), what);
            list.push([r.ok, r.reason, r.side]);
          }
          assert.equal(i, 3);
          answers.push(list);
        }
        assert.deepEqual(answers[0], answers[1], what);
        assert.deepEqual(x.node.tip.id, y.node.tip.id, what);
        assert.ok(stateOf(x.node).equals(stateOf(y.node)), what);
      }
    }
  }
});

// ---- (xiii) No work done ahead: a node that does none, and a run none was done for. ----

// The headers checked and the blocks taken, with no work ahead asked for.
function giveUnread(n, h, header, served, height = h.base + 1) {
  const checked = n.node.checkHeaders([header], height - 1);
  assert.equal(checked.ok, true, checked.reason);
  return n.node.syncChain(checked.run, () => copyOf(served));
}

test('a block refused in a sync no work was done ahead for is refused from memory when it is given again, with no hash made, and the honest block on the same parent is taken', async () => {
  const h = chain();
  assert.equal(at(h, h.base, WITHOUT).node.checksAhead, false);
  const ways = [[WITHOUT, giveBad], [WITHOUT, (n, _, b) => giveUnread(n, h, b.header, b.served)], [{}, (n, _, b) => giveUnread(n, h, b.header, b.served)]];
  for (const b of h.bad) {
    for (const [opts, way] of ways) {
      const n = at(h, h.base, opts);
      const made = onThread(n);
      assert.deepEqual(await way(n, h, b), refusal(h, b.reason), b.kind);
      assert.equal(did(n).judged, 1, b.kind);
      made();
      for (const time of [2, 3]) {
        assert.deepEqual(await way(n, h, b), refusal(h, b.reason), `${b.kind}, time ${time}`);
        assert.deepEqual([did(n), made()], [NOTHING, []], `${b.kind}, time ${time}`);
      }
      taken(n, h, giveUnread(n, h, h.headers[0], h.served[0]));
    }
  }
});

test('a node that does no work ahead takes an honest block it refused for something given beside its header, for a fault of its own or for the clock', async () => {
  const h = chain();
  await lieThenTruth(h, untrue(h), WITHOUT);
  for (const [reason, fail] of FAULTS) {
    const n = at(h, h.base, WITHOUT);
    fail(n, h);
    for (const time of [1, 2]) assert.deepEqual(await giveNext(n, h), refusal(h, reason), `${reason}, time ${time}`);
    mend(n);
    taken(n, h, await giveNext(n, h));
  }
  // The clock set back after its header was checked.
  const clock = { ms: h.timeMs };
  const n = at(h, h.base, { ...WITHOUT, clock });
  const { run } = n.node.checkHeaders([h.headers[0]], h.base);
  clock.ms = 0n;
  for (const time of [1, 2]) assert.deepEqual(n.node.syncChain(run, () => copyOf(h.served[0])), refusal(h, 'block_time_ahead'), `time ${time}`);
  clock.ms = h.timeMs;
  taken(n, h, await giveNext(n, h));
  // A share or a seat of it dated ahead.
  const e = earlyChain();
  const m = at(e, 1, WITHOUT);
  for (const [height, timeMs, reason] of e.steps) {
    const once = () => give(m, height - 1, e.node.headers(height, height), [e.node.serve(height)]);
    e.clock.ms = timeMs;
    for (const time of [1, 2]) assert.deepEqual(await once(), refusal(e, reason, height), `${reason}, time ${time}`);
    e.clock.ms = e.come;
    stands(m, e, height, await once());
  }
});
