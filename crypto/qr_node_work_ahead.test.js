// The dear work of a sync done ahead of its checks and off the node's one thread
// (QNode.workAhead, QNode.hashesAhead): a node that catches up has the proofs of the blocks a
// peer served checked many at a time, and the hashes of their seats and of a run of headers
// made, while it goes on serving its wallets and peers; it then takes the blocks without
// running the verifier and the hash for each in turn. What a block must pass is unchanged.
import test from 'node:test';
import assert from 'node:assert/strict';

import { headerId, seatRoot, blockBody, blockTxs, decodeHeader, pruneProofs, pruneDelivery, tierRoots, NEXT_DIGEST_BYTES, PROOF_PRUNE_DEPTH } from './qr/block.js';
import { HASH_AHEAD, HASH_AHEAD_LATER, HASH_AHEAD_DROP, blockBytes } from './qr/ledger.js';
import { PROOFS_AHEAD_MOST, HASHES_AHEAD_MOST, SEATS_AHEAD_MOST } from './qr/node.js';
import { MAX_FRESH_BLOCK_BYTES } from './qr/params.js';
import { shareTopTier, shareFloorTier, headerTier, tierWork, meetsWork, dagRootAfter, HEADER_AHEAD_MS, MAX_BLOCK_SHARES } from './qr/share_dag.js';
import { encodeState } from './qr/state_codec.js';
import {
  devNode, devShareHash, walletKeys, attackServed, attackHeader, attackNodeBlock, honestNodeBlock, honestNodeMiner, honestDagShare, attackDagShare, honestQClaim, honestQTx, honestQLockTx, honestQBatch,
  honestLockStates, honestQReserve, attackDagWire, REFERENCE_RESERVE_VERIFIER_ID,
  referenceProofWire, referenceProofFromWire, referenceVerifySpend, referenceVerifyLock, referenceVerifyBatch, referenceVerifyClaim, referenceVerifyReserve,
} from './qr/dev_kit.js';

const REF = { spend: referenceVerifySpend, lock: referenceVerifyLock, batch: referenceVerifyBatch, claim: referenceVerifyClaim, reserve: referenceVerifyReserve };
const stateOf = (node) => encodeState(node.dumpState());

// A chain with a proof of every kind but the Reserve actions (reserveChain, below): six claims
// in one block, then a spend, a Reserve lock and a batch of two spends, each in a block of its
// own. Its second block seats a
// share, and so does its last. spare: a share like the first, that no block seats. rival: an
// honest send of the coin the spend spends, that no block holds.
let made = null;
function chain() {
  if (made) return made;
  const a = devNode();
  const alice = walletKeys();
  const bob = walletKeys();
  const { node } = a;
  const miner = honestNodeMiner({ node, keys: alice, clock: a.clock });
  const send = (...txs) => {
    for (const tx of txs) assert.deepEqual(node.submitTx(tx), { ok: true });
    const mined = miner.mineHeld({ limit: node.ledger.blockBytesLimit() });
    assert.equal(mined.txs.length, txs.length);
    miner.settle();
    return { mined, height: node.height };
  };
  miner.mine();
  const riding = honestDagShare({ dag: node.dag, keys: bob, tier: 1, template: { ...node.block(1).template } });
  const spare = honestDagShare({ dag: node.dag, keys: bob, tier: 1, template: { ...node.block(1).template } }).wire;
  assert.deepEqual(miner.mine({ seats: [riding] }).block.seats.map((s) => headerId(s.header)), [riding.id]);
  while (miner.credits.length < 13) miner.mine();
  miner.settle();
  const { d, addr } = alice.address(0);
  // (The second coin, of eight shares, is large enough for a Reserve lock.)
  const groups = [1, 8, 1, 1, 1, 1].map((n) => miner.credits.splice(0, n));
  const claims = groups.map((shares) => honestQClaim({ ledger: node.ledger, shares, addr, fee: 1n }));
  const claimed = send(...claims.map((c) => c.tx));
  const coins = claims.map((c) => ({ keys: alice, note: { ...c.note, d }, index: miner.placed(claimed.mined, c.tx).positions[0] }));
  const pay = (coin, fee = 100n) => ({ inputs: [coin], fee, outputs: [{ addr: bob.address(1).addr, value: 1_000n }, { addr: alice.address(2).addr, value: coin.note.value - 1_000n - fee }] });
  const spend = honestQTx({ ledger: node.ledger, ...pay(coins[0]) }).tx;
  const rival = honestQTx({ ledger: node.ledger, ...pay(coins[0], 200n) }).tx;
  send(spend);
  send(honestQLockTx({ ledger: node.ledger, inputs: [coins[1]], locks: 1, unit: 0, owner: alice.address(5).addr, changeAddr: alice.address(6).addr, fee: 100n }).tx);
  send(honestQBatch({ ledger: node.ledger, spends: [pay(coins[2]), pay(coins[3])] }).batch);
  miner.mine();
  const late = honestDagShare({ dag: node.dag, keys: bob, tier: 1, template: { ...node.block(node.height).template } });
  miner.mine({ seats: [late] });
  // (Where the proofs are: the heights of the blocks with items, in the order they were sent.)
  const held = Array.from({ length: node.height }, (_, i) => [i + 1, node.serve(i + 1).body.items.length]).filter(([, items]) => items > 0);
  assert.deepEqual(held.map(([, items]) => items), [6, 1, 1, 1]);
  made = { ...a, spend, rival, spare, heights: { claim: held[0][0], spend: held[1][0], batch: held[3][0] } };
  return made;
}
const KINDS = ['claim', 'claim', 'claim', 'claim', 'claim', 'claim', 'spend', 'lock', 'batch'];

// A node that takes the chain, with the proofs its verifiers were asked for and the lists it
// was handed to check ahead. bad(proof): a proof this node's verifier refuses, ahead or not.
function taker(clock, { ahead = true, bad = () => false, by = null, ...more } = {}) {
  const calls = { own: [], ahead: [] };
  const judge = (kind) => (pub, proof) => {
    calls.own.push(kind);
    return bad(proof) ? { ok: false, reason: 'refused' } : REF[kind](pub, proof);
  };
  const proofsAhead = by ?? (async (items) => {
    calls.ahead.push(items.map((i) => i.kind));
    await new Promise((done) => { setImmediate(done); });
    let n = 0;
    while (n < items.length && !bad(items[n].proof) && REF[items[n].kind](items[n].pub, items[n].proof).ok === true) n += 1;
    return n;
  });
  const { node } = devNode({
    clock,
    verifiers: { verifySpend: judge('spend'), verifyLock: judge('lock'), verifyBatch: judge('batch'), verifyClaim: judge('claim'), verifyReserve: judge('reserve') },
    ...(ahead ? { proofsAhead } : {}),
    ...more,
  });
  return { node, calls };
}
const servedOf = (h, from = 1) => Array.from({ length: h.node.height - from + 1 }, (_, i) => h.node.serve(from + i));
function headers(n, h) {
  const checked = n.node.checkHeaders(h.node.headers(1, h.node.height), 0);
  assert.equal(checked.ok, true, checked.reason);
  return checked.run;
}
// The work of these blocks done ahead, and waited for.
async function ahead(n, run, served, skip = 0) {
  const handle = n.node.workAhead(run, skip, served);
  assert.ok(handle.ready instanceof Promise && typeof handle.drop === 'function');
  await handle.ready;
  return handle;
}
const take = (n, h, run, opts) => n.node.syncChain(run, (height) => h.node.serve(height), opts);
// The same of the very blocks that were handed over ahead, from height 1, as a sync takes them.
const takeThese = (n, run, blocks) => n.node.syncChain(run, (height) => blocks[height - 1]);
const turn = () => new Promise((done) => { setImmediate(done); });

test('the proofs of served blocks are checked ahead in one list, of every kind, and the sync that takes the blocks runs no verifier for them', async () => {
  const h = chain();
  // Without it: every proof by the node's own verifier, one after another, as the sync goes.
  const plain = taker(h.clock, { ahead: false });
  assert.equal(plain.node.checksAhead, false);
  const none = await ahead(plain, headers(plain, h), servedOf(h));
  assert.equal(none.made, 0);
  assert.equal(take(plain, h, headers(plain, h)).ok, true);
  assert.deepEqual(plain.calls.own, KINDS);

  const n = taker(h.clock);
  assert.equal(n.node.checksAhead, true);
  const run = headers(n, h);
  const handle = n.node.workAhead(run, 0, servedOf(h));
  assert.equal(handle.made, 0, 'nothing waits before the check has ended');
  await handle.ready;
  assert.equal(handle.made, 9);
  assert.deepEqual(n.calls, { own: [], ahead: [KINDS] }, 'one list of every proof, and no verifier run yet');
  assert.deepEqual(take(n, h, run), { ok: true, height: h.node.height, pruned: 0, whole: h.node.height });
  assert.deepEqual(n.calls.own, [], 'the blocks were taken with no run of the verifier');
  assert.ok(stateOf(n.node).equals(stateOf(h.node)) && stateOf(n.node).equals(stateOf(plain.node)), 'the same state as a node that checked each proof itself');
  handle.drop();
  assert.ok(PROOFS_AHEAD_MOST <= 4096 && HASHES_AHEAD_MOST <= 4096, 'no more at once than the node keeps verdicts and hashes of');
});

test('a verdict made ahead is kept only for a check that asks for it: dropped, or with every proof checked anew, the verifier runs', async () => {
  const h = chain();
  const n = taker(h.clock);
  const run = headers(n, h);
  // Dropped before the blocks are taken: nothing of it is left.
  (await ahead(n, run, servedOf(h))).drop();
  // (And a check made anew does not read it: verifyAnew, the stem's way.)
  const held = await ahead(n, run, servedOf(h));
  assert.equal(held.made, 9);
  assert.equal(n.node.verifyAnew(() => take(n, h, run)).ok, true);
  assert.deepEqual(n.calls.own, KINDS, 'every proof by the verifier itself');
  assert.equal(n.calls.ahead.length, 2);
  held.drop();

  const m = taker(h.clock);
  const mRun = headers(m, h);
  const first = await ahead(m, mRun, servedOf(h));
  assert.equal(first.made, 9);
  first.drop();
  first.drop();
  assert.equal(first.made, 0);
  assert.equal(take(m, h, mRun).ok, true);
  assert.deepEqual(m.calls.own, KINDS, 'what was dropped is checked by the verifier itself');

  // Two checks of the same proofs at once: the second has nothing of its own to give or to
  // drop, and dropping it leaves the first's.
  const k = taker(h.clock);
  const kRun = headers(k, h);
  const a = k.node.workAhead(kRun, 0, servedOf(h));
  const b = k.node.workAhead(kRun, 0, servedOf(h));
  await Promise.all([a.ready, b.ready]);
  assert.deepEqual([a.made, b.made], [9, 0]);
  b.drop();
  assert.equal(take(k, h, kRun).ok, true);
  assert.deepEqual(k.calls.own, []);
  // What a check asked for is the node's own verdict from then on, as without this: dropping
  // the handle takes nothing from the node.
  a.drop();
  assert.equal(k.calls.ahead.length, 2);
});

test('a check that is let go before it has ended is stopped, and nothing of it waits', async () => {
  const h = chain();
  // A check that never ends by itself and can be stopped.
  let stops = 0;
  let free = null;
  const by = (items) => {
    const p = new Promise((done) => { free = () => done(items.length); });
    p.stop = () => { stops += 1; };
    return p;
  };
  const n = taker(h.clock, { by });
  const run = headers(n, h);
  const handle = n.node.workAhead(run, 0, servedOf(h));
  await turn();
  assert.equal(typeof free, 'function', 'the list was handed over');
  handle.drop();
  assert.equal(stops, 1, 'the check was told to stop');
  // It ends all the same, and says every proof verified: none waits.
  free();
  await handle.ready;
  assert.equal(handle.made, 0);
  assert.equal(take(n, h, run).ok, true);
  assert.deepEqual(n.calls.own, KINDS, 'every proof by the verifier itself');
});

test('a proof that does not verify is refused by the node\'s own verifier, for the same reason at the same block, ahead or not', async () => {
  const h = chain();
  const wire = referenceProofWire(h.spend.proof);
  const bad = (proof) => referenceProofWire(proof).equals(wire);
  const plain = taker(h.clock, { ahead: false, bad });
  const refused = take(plain, h, headers(plain, h));
  assert.deepEqual(refused, { ok: false, reason: 'spend_proof:refused', height: h.heights.spend });
  assert.deepEqual(plain.calls.own, KINDS.slice(0, 7));

  const n = taker(h.clock, { bad });
  const run = headers(n, h);
  const fresh = stateOf(n.node);
  const handle = await ahead(n, run, servedOf(h));
  assert.equal(handle.made, 6, 'those before the first that did not verify');
  assert.deepEqual(take(n, h, run), refused);
  assert.deepEqual(n.calls.own, ['spend'], 'the verifier ran for the proof that does not verify, and for no other');
  assert.ok(stateOf(n.node).equals(fresh), 'a refused sync changes nothing');
  handle.drop();
});

test('only proofs a checked header names are checked ahead, and a check that fails or lies gives nothing', async () => {
  const h = chain();
  const flip = (b) => {
    const c = Buffer.from(b);
    c[c.length - 1] ^= 1;
    return c;
  };
  const at = h.heights.claim - 1;
  const last = h.heights.batch - 1;
  // A proof, a core or a ciphertext the header does not name, a template or a coinbase that is
  // not under the header, a list of the next block's digests that is not well formed: that
  // block's proofs and those of the blocks after it are not handed over. (The sync refuses
  // the block.)
  const breaks = [
    ['proof', flip], ['core', flip], ['cts', (cts) => cts.map(flip)], ['template.proofRoot', flip], ['template.items', (x) => x + 1n], ['coinbase.commitment', flip],
    ['next', (next) => [...next, Buffer.alloc(1)]],
  ];
  for (const [field, breakIt] of breaks) {
    const n = taker(h.clock);
    const run = headers(n, h);
    const blocks = servedOf(h);
    blocks[at] = attackServed(blocks[at], field, breakIt);
    assert.equal((await ahead(n, run, blocks)).made, 0, field);
    assert.deepEqual(n.calls.ahead, [], field);
    // A later block that is not its header's: the blocks before it are checked.
    const later = servedOf(h);
    later[last] = attackServed(later[last], field, breakIt);
    const handle = await ahead(n, run, later);
    assert.equal(handle.made, 8, field);
    handle.drop();
  }
  // Proofs that are whole proofs, but not the ones the template names: two claims of the block
  // with each other's proof.
  {
    const n = taker(h.clock);
    const blocks = servedOf(h);
    const { items } = blocks[at].body;
    blocks[at] = attackServed(blocks[at], 'body', (body) => ({ ...body, items: body.items.map((item, i) => (i === 0 ? { ...item, proof: items[1].proof } : i === 1 ? { ...item, proof: items[0].proof } : item)) }));
    assert.equal((await ahead(n, headers(n, h), blocks)).made, 0);
    assert.deepEqual(n.calls.ahead, []);
  }
  // A block under another header.
  {
    const n = taker(h.clock);
    const blocks = servedOf(h);
    blocks[at] = blocks[at + 1];
    assert.equal((await ahead(n, headers(n, h), blocks)).made, 0);
    assert.deepEqual(n.calls.ahead, []);
  }
  // A check that throws, or says more than it was given, or no number: nothing waits, and
  // the node checks every proof itself.
  for (const by of [async () => { throw new Error('x'); }, () => { throw new Error('y'); }, async (items) => items.length + 1, async () => -1, async () => 1.5, async () => '9', () => 9n, async () => undefined]) {
    const n = taker(h.clock, { by });
    const run = headers(n, h);
    const handle = await ahead(n, run, servedOf(h));
    assert.equal(handle.made, 0);
    assert.equal(take(n, h, run).ok, true);
    assert.deepEqual(n.calls.own, KINDS);
  }
  // Not a run and blocks: nothing, and no fault.
  const n = taker(h.clock);
  const run = headers(n, h);
  for (const [r, skip, served] of [[undefined, 0, servedOf(h)], [null, 0, []], [{}, 0, servedOf(h)], [run, -1, servedOf(h)], [run, 1.5, servedOf(h)], [run, run.length, []], [run, 0, 'x'], [run, 0, [null]], [run, 0, [{}]], [run, 0, [...servedOf(h), servedOf(h)[0]]]]) {
    assert.equal((await ahead(n, r, served, skip)).made, 0);
  }
  assert.deepEqual(n.calls.ahead, []);
  // Only a function, or nothing, is a way to check ahead; the threads are 1 to 64.
  for (const not of [5, 'x', {}, true]) assert.throws(() => devNode({ clock: h.clock, proofsAhead: not }), /qr_node/);
  for (const not of [0, 65, 1.5, -1, '2', null]) assert.throws(() => devNode({ clock: h.clock, aheadThreads: not }), /qr_node/);
});

test('work is done ahead only for a run of headers this node checked, from its own tip, of a chain with the work it asks', async () => {
  const h = chain();
  const n = taker(h.clock);
  const run = headers(n, h);
  // A run another node checked.
  const other = taker(h.clock);
  assert.equal((await ahead(n, headers(other, h), servedOf(h))).made, 0);
  // Blocks that do not build on the node's tip.
  assert.equal((await ahead(n, run, servedOf(h, 2), 1)).made, 0);
  assert.deepEqual(n.calls.ahead, []);
  // A part of the run is taken: the rest is checked from there, and from nowhere else.
  const part = take(n, h, run, { take: h.heights.claim });
  assert.equal(part.ok, true, part.reason);
  assert.equal(n.node.height, h.heights.claim);
  assert.deepEqual(n.calls.own, KINDS.slice(0, 6));
  assert.equal((await ahead(n, run, servedOf(h))).made, 0);
  const rest = await ahead(n, run, servedOf(h, h.heights.claim + 1), h.heights.claim);
  assert.equal(rest.made, 3);
  assert.deepEqual(n.calls.ahead, [KINDS.slice(6)]);
  assert.equal(take(n, h, run, { skip: h.heights.claim }).ok, true);
  assert.deepEqual(n.calls.own, KINDS.slice(0, 6), 'no verifier run for the rest');
  rest.drop();
  // A chain with less work than the node asks of one whose old blocks it takes without
  // their proofs: headers that cost next to nothing buy no checks.
  const strict = taker(h.clock, { minPrunedWork: h.node.work + 1n });
  assert.equal((await ahead(strict, headers(strict, h), servedOf(h))).made, 0);
  assert.deepEqual(strict.calls.ahead, []);
  const enough = taker(h.clock, { minPrunedWork: h.node.work });
  assert.equal((await ahead(enough, headers(enough, h), servedOf(h))).made, 9);
});

// A proof-of-work hash with a way to make hashes off the caller's thread: the dev hash, and a
// record of what it was asked to make and to let go of.
function laterHash({ hold = false } = {}) {
  const log = { own: [], later: [], drops: [], stops: 0, free: [] };
  const f = (header) => {
    log.own.push(header);
    return devShareHash(header);
  };
  for (const mark of Object.getOwnPropertySymbols(devShareHash)) Object.defineProperty(f, mark, { value: devShareHash[mark] });
  Object.defineProperty(f, HASH_AHEAD_LATER, {
    configurable: true,
    value: (list, threads) => {
      log.later.push({ headers: list, threads });
      const p = hold ? new Promise((done) => { log.free.push(() => done(list.length)); }) : Promise.resolve(list.length);
      p.stop = () => { log.stops += 1; };
      return p;
    },
  });
  Object.defineProperty(f, HASH_AHEAD_DROP, { value: (list) => { log.drops.push(list); return 0; } });
  return { shareHash: f, log };
}
const hexes = (list) => list.map((b) => b.toString('hex'));

test('the hashes of a run of headers and of the seats of served blocks are made off the node\'s thread, on the threads it was given, before the proofs', async () => {
  const h = chain();
  const all = h.node.headers(1, h.node.height);
  const seats = servedOf(h).flatMap((s) => s.seats.map((seat) => seat.header));
  assert.ok(seats.length >= 1, 'the chain seats a share');

  const hash = laterHash();
  const n = taker(h.clock, { shareHash: hash.shareHash, aheadThreads: 3 });
  // A run of headers: made in one call, on three threads; the node then checks the headers.
  const made = n.node.hashesAhead(all);
  await made.ready;
  assert.deepEqual(hash.log.later.map((c) => [hexes(c.headers), c.threads]), [[hexes(all), 3]]);
  headers(n, h);
  // Let go: what no check asked for is given back to the hash.
  made.drop();
  assert.deepEqual(hash.log.drops.map(hexes), [hexes(all)]);
  // A header the node has hashed is not made again.
  await n.node.hashesAhead(all).ready;
  assert.equal(hash.log.later.length, 1);

  // The seats of the blocks served: before the list of proofs is handed over.
  const second = laterHash();
  const order = [];
  const by = async (items) => {
    order.push(second.log.later.length);
    return items.length;
  };
  const m = taker(h.clock, { shareHash: second.shareHash, aheadThreads: 2, by });
  const handle = await ahead(m, headers(m, h), servedOf(h));
  assert.deepEqual(second.log.later.map((c) => [hexes(c.headers), c.threads]), [[hexes(seats), 2]]);
  assert.deepEqual(order, [1], 'the hashes first, then the proofs: one kind of work at a time');
  assert.equal(handle.made, 9);
  handle.drop();
  assert.deepEqual(hexes(second.log.drops.at(-1)), hexes(seats));

  // A block that is not its header's: no hash is made for its seats or for those after it.
  const blocks = servedOf(h);
  const first = blocks.findIndex((s) => s.seats.length > 0);
  assert.equal(blocks.slice(0, first).every((s) => s.seats.length === 0), true);
  blocks[first] = attackServed(blocks[first], 'seats', () => []);
  const lone = laterHash();
  const j = taker(h.clock, { shareHash: lone.shareHash });
  await ahead(j, headers(j, h), blocks);
  assert.deepEqual(lone.log.later, []);
});

test('hashes are made ahead only by a node that does its work ahead, never while a check is made anew, and a drop before they are made stops them', async () => {
  const h = chain();
  const all = h.node.headers(1, h.node.height);
  // A node with no way to check proofs ahead makes no hash ahead: it is as it was.
  const off = laterHash();
  const plain = taker(h.clock, { ahead: false, shareHash: off.shareHash });
  const none = plain.node.hashesAhead(all);
  await none.ready;
  none.drop();
  assert.deepEqual([off.log.later, off.log.drops], [[], []]);
  // A hash with no such way: nothing, and no fault.
  const bare = taker(h.clock);
  await bare.node.hashesAhead(all).ready;
  // Not a list of headers, or none.
  const hash = laterHash({ hold: true });
  const n = taker(h.clock, { shareHash: hash.shareHash });
  for (const not of [undefined, null, 'x', [], 5]) await n.node.hashesAhead(not).ready;
  assert.deepEqual(hash.log.later, []);
  // While a check is made anew (the stem's way) no hash is made ahead.
  await n.node.verifyAnew(() => n.node.hashesAhead(all)).ready;
  assert.deepEqual(hash.log.later, []);
  // Dropped before the hashes are made: told to stop, and what was made is given back.
  const handle = n.node.hashesAhead(all);
  assert.equal(hash.log.later.length, 1);
  let ready = false;
  handle.ready.then(() => { ready = true; });
  await turn();
  assert.equal(ready, false, 'it waits for the hashes');
  handle.drop();
  assert.equal(hash.log.stops, 1);
  // (Those on their way are let go of when they are made: none is kept after that.)
  assert.deepEqual(hash.log.drops, []);
  hash.log.free[0]();
  await handle.ready;
  handle.drop();
  assert.deepEqual(hash.log.drops.map(hexes), [hexes(all)], 'once');
  // No more at once than the hash keeps.
  const many = Array.from({ length: HASHES_AHEAD_MOST + 5 }, (_, i) => {
    const b = Buffer.alloc(128);
    b.writeUInt32LE(i + 1, 0);
    return b;
  });
  const wide = laterHash();
  const w = taker(h.clock, { shareHash: wide.shareHash });
  await w.node.hashesAhead(many).ready;
  assert.equal(wide.log.later[0].headers.length, HASHES_AHEAD_MOST);
  // A way that throws: nothing, and no fault.
  const broken = laterHash();
  Object.defineProperty(broken.shareHash, HASH_AHEAD_LATER, { value: () => { throw new Error('x'); } });
  const b = taker(h.clock, { shareHash: broken.shareHash });
  await b.node.hashesAhead(all).ready;
  assert.equal(headers(b, h).length, h.node.height);
});

// A header's bytes that no node has hashed (a hash made ahead without a place on the chain, as
// a seat's is).
const raw = (i) => {
  const b = Buffer.alloc(128);
  b.writeUInt32LE(i + 1, 0);
  return b;
};
const flipped = (b) => {
  const c = Buffer.from(b);
  c[c.length - 1] ^= 1;
  return c;
};
const seatHeaders = (blocks) => blocks.flatMap((s) => s.seats.map((seat) => seat.header));
// A check of proofs that ends when it is told to: every proof verified.
function heldProofs() {
  const log = { lists: [], stops: 0, free: [] };
  const by = (items) => {
    log.lists.push(items.map((i) => i.kind));
    const p = new Promise((done) => { log.free.push(() => done(items.length)); });
    p.stop = () => { log.stops += 1; };
    return p;
  };
  return { by, log };
}

test('one piece of work ahead at a time for the whole node, in the order asked: a second list of hashes, a stretch and its proofs each wait their turn', async () => {
  const h = chain();
  const hash = laterHash({ hold: true });
  const proofs = heldProofs();
  const n = taker(h.clock, { shareHash: hash.shareHash, by: proofs.by });
  const run = headers(n, h);
  const asked = () => hash.log.later.map((c) => hexes(c.headers));
  const [one, two, three, four] = [[raw(1)], [raw(2), raw(3)], [raw(4)], [raw(5)]];
  const seats = seatHeaders(servedOf(h));
  assert.equal(seats.length, 2);

  const a = n.node.hashesAhead(one);
  assert.deepEqual(asked(), [hexes(one)], 'nothing else goes on: begun at once');
  const b = n.node.hashesAhead(two);
  const w = n.node.workAhead(run, 0, servedOf(h));
  let bReady = false;
  b.ready.then(() => { bReady = true; });
  await turn();
  assert.deepEqual(asked(), [hexes(one)]);
  hash.log.free[0]();
  await a.ready;
  await turn();
  assert.deepEqual(asked(), [hexes(one), hexes(two)]);
  assert.equal(bReady, false);
  hash.log.free[1]();
  await turn();
  assert.equal(bReady, true);
  assert.deepEqual(asked(), [hexes(one), hexes(two), hexes(seats)]);
  assert.deepEqual(proofs.log.lists, [], 'no proof while the hashes of its stretch are made');
  hash.log.free[2]();
  await turn();
  assert.deepEqual(proofs.log.lists, [KINDS]);
  // Hashes asked for while the proofs are checked wait for them.
  const c = n.node.hashesAhead(three);
  await turn();
  assert.equal(hash.log.later.length, 3);
  assert.equal(w.made, 0);
  proofs.log.free[0]();
  await w.ready;
  assert.equal(w.made, 9);
  await turn();
  assert.deepEqual(asked(), [hexes(one), hexes(two), hexes(seats), hexes(three)]);
  hash.log.free[3]();
  await c.ready;
  // Nothing goes on any more: the next is begun at once.
  const d = n.node.hashesAhead(four);
  assert.deepEqual(asked().at(-1), hexes(four));
  hash.log.free[4]();
  await d.ready;
  assert.deepEqual([hash.log.later.length, hash.log.stops, proofs.log.lists.length, proofs.log.stops], [5, 0, 1, 0]);
  w.drop();
});

test('work let go before its turn is never begun, and what was asked for after it takes its turn', async () => {
  const h = chain();
  const hash = laterHash({ hold: true });
  const proofs = heldProofs();
  const n = taker(h.clock, { shareHash: hash.shareHash, by: proofs.by });
  const run = headers(n, h);
  const asked = () => hash.log.later.map((c) => hexes(c.headers));
  const [one, two, three, four] = [[raw(1)], [raw(2)], [raw(3)], [raw(4)]];
  const seats = seatHeaders(servedOf(h));

  // Hashes, and a whole stretch, let go while the first hashes are made.
  const a = n.node.hashesAhead(one);
  const b = n.node.hashesAhead(two);
  const w = n.node.workAhead(run, 0, servedOf(h));
  const c = n.node.hashesAhead(three);
  b.drop();
  w.drop();
  hash.log.free[0]();
  await Promise.all([a.ready, b.ready, w.ready]);
  await turn();
  assert.deepEqual(asked(), [hexes(one), hexes(three)]);
  assert.deepEqual([hash.log.stops, hash.log.drops, proofs.log.lists], [0, [], []], 'nothing was begun, so nothing is stopped or given back');
  hash.log.free[1]();
  await c.ready;

  // A stretch let go when its hashes are made and its proofs wait for their turn.
  const x = n.node.workAhead(run, 0, servedOf(h));
  const y = n.node.hashesAhead(four);
  assert.deepEqual(asked().slice(2), [hexes(seats)]);
  hash.log.free[2]();
  await turn();
  assert.deepEqual(asked().slice(2), [hexes(seats), hexes(four)]);
  x.drop();
  assert.deepEqual(hash.log.drops.map(hexes), [hexes(seats)], 'the hashes no check asked for are given back');
  hash.log.free[3]();
  await Promise.all([x.ready, y.ready]);
  await turn();
  assert.deepEqual([x.made, proofs.log.lists, proofs.log.stops, hash.log.stops], [0, [], 0, 0]);
  // The node checks every proof itself.
  assert.equal(take(n, h, run).ok, true);
  assert.deepEqual(n.calls.own, KINDS);
});

// (A header named twice is counted twice and let go of twice.)
test('a header that comes twice in one list is let go of whole: nothing of it is kept, and the next piece of work for it counts as the first did', async () => {
  const h = chain();
  const [x, y] = [raw(1), raw(2)];
  const given = (hash) => hash.log.drops.splice(0).flat().map((b) => b.toString('hex'));
  const hash = laterHash({ hold: true });
  const n = taker(h.clock, { shareHash: hash.shareHash });
  const made = async () => {
    hash.log.free.at(-1)();
    await turn();
  };
  // Three times over: made, and then let go.
  for (let i = 0; i < 3; i++) {
    const twice = n.node.hashesAhead([x, y, x]);
    assert.equal(hash.log.later.length, i + 1, 'begun at once');
    await made();
    await twice.ready;
    assert.deepEqual(given(hash), []);
    assert.doesNotThrow(() => twice.drop());
    // (Once or twice: what counts is that both are given back.)
    assert.deepEqual([...new Set(given(hash))].sort(), hexes([x, y]).sort(), `time ${i + 1}`);
    twice.drop();
    assert.deepEqual(given(hash), [], 'a second drop gives nothing back');
  }
  // Let go before they are made.
  const early = n.node.hashesAhead([x, x]);
  assert.doesNotThrow(() => early.drop());
  assert.deepEqual(given(hash), []);
  await made();
  await early.ready;
  assert.deepEqual([...new Set(given(hash))], hexes([x]));
  // Another piece waits for the same header: it keeps the hash until it is let go as well.
  const first = n.node.hashesAhead([x, x]);
  const second = n.node.hashesAhead([x]);
  await made();
  await first.ready;
  assert.doesNotThrow(() => first.drop());
  assert.deepEqual(given(hash), [], 'the second still waits for it');
  await made();
  await second.ready;
  second.drop();
  assert.deepEqual(given(hash), hexes([x]));
});

test('a block mined with one seat named twice has its work done ahead and let go of with no fault, and is refused for the repeat', async () => {
  const { node, clock } = devNode();
  const keys = walletKeys();
  honestNodeMiner({ node, keys, clock }).mine();
  const seat = honestDagShare({ dag: node.dag, keys, tier: 1, template: { ...node.block(1).template } });
  const timeMs = node.tip.timeMs + 90_000n;
  clock.ms = timeMs;
  const { block } = attackNodeBlock({ node, keys, timeMs, seats: [seat], tier: shareTopTier(node.dag.bitsRule(node.tip, timeMs)) }, 'seats', ([wire]) => [wire, wire]);
  const served = [node.serve(1), { coinbase: block.coinbase, template: block.template, shares: block.shares, seats: block.seats, next: block.next, body: blockBody(block.txs, referenceProofWire) }];
  const hash = laterHash();
  const n = taker(clock, { shareHash: hash.shareHash });
  const checked = n.node.checkHeaders([...node.headers(1), block.header], 0);
  assert.equal(checked.ok, true, checked.reason);
  const own = seat.wire.header.toString('hex');
  // Let go before the blocks are taken, and then after they were refused.
  for (const refuse of [false, true]) {
    const handle = await ahead(n, checked.run, served);
    assert.deepEqual(hash.log.later.splice(0).map((c) => hexes(c.headers)), [[own, own]]);
    if (refuse) assert.deepEqual(n.node.syncChain(checked.run, (height) => served[height - 1]), { ok: false, reason: 'seat:share_repeat', height: 2 });
    assert.doesNotThrow(() => handle.drop());
    assert.deepEqual([...new Set(hash.log.drops.splice(0).flatMap(hexes))], [own]);
  }
});

// (The hash is told of what is let go whether or not the piece that is let go had its turn.)
test('headers two pieces of work wait for are given back when the last of them is let go, though that one never had its turn', async () => {
  const h = chain();
  const list = [raw(1), raw(2)];
  // The hashes made ahead that no check asked for and that were not given back.
  const left = (hash, made) => {
    const kept = new Set(made.flatMap(hexes));
    for (const header of hash.log.drops.flat()) kept.delete(header.toString('hex'));
    return [...kept];
  };
  {
    const hash = laterHash({ hold: true });
    const n = taker(h.clock, { shareHash: hash.shareHash });
    const first = n.node.hashesAhead(list);
    // (Another piece between the two: the second still waits when the first has been made.)
    const between = n.node.hashesAhead([raw(3)]);
    const second = n.node.hashesAhead(list);
    hash.log.free[0]();
    await first.ready;
    await turn();
    assert.equal(hash.log.later.length, 2, 'the piece between them has its turn');
    first.drop();
    assert.deepEqual(hash.log.drops, [], 'the second still waits for them');
    second.drop();
    hash.log.free[1]();
    await Promise.all([between.ready, second.ready]);
    assert.equal(hash.log.later.length, 2, 'the second was never begun');
    assert.deepEqual(hash.log.drops.map(hexes), [hexes(list)], 'given back, once');
    between.drop();
    assert.deepEqual(left(hash, [list, [raw(3)]]), []);
  }
  // The first let go while its hashes are made, and then the second.
  {
    const hash = laterHash({ hold: true });
    const n = taker(h.clock, { shareHash: hash.shareHash });
    const first = n.node.hashesAhead(list);
    const second = n.node.hashesAhead(list);
    first.drop();
    second.drop();
    assert.deepEqual([hash.log.stops, hash.log.drops], [1, []], 'they are on their way');
    hash.log.free[0]();
    await Promise.all([first.ready, second.ready]);
    assert.equal(hash.log.later.length, 1);
    assert.deepEqual(hash.log.drops.map(hexes), [hexes(list)]);
    assert.deepEqual(left(hash, [list]), []);
  }
});

// (What a peer is charged is counted by these two calls.)
test('a stretch says when each part of its work begins and has ended, and not while another piece of work has its turn between them', async () => {
  const h = chain();
  const hash = laterHash({ hold: true });
  const proofs = heldProofs();
  const n = taker(h.clock, { shareHash: hash.shareHash, by: proofs.by });
  const run = headers(n, h);
  const log = [];
  const say = (what) => () => { log.push(what); };
  const a = n.node.hashesAhead([raw(1)], undefined, say('first begins'));
  const w = n.node.workAhead(run, 0, servedOf(h), say('part begins'), say('part ended'));
  await turn();
  assert.deepEqual(log.splice(0), ['first begins'], 'the stretch waits its turn');
  hash.log.free[0]();
  await turn();
  assert.deepEqual(log.splice(0), ['part begins'], 'its hashes');
  // Asked for while its hashes are made: it comes before the stretch's proofs.
  const b = n.node.hashesAhead([raw(2)], undefined, say('other begins'));
  hash.log.free[1]();
  await turn();
  // (Both in one turn of the loop, whichever is told first.)
  assert.deepEqual(log.splice(0).sort(), ['other begins', 'part ended']);
  assert.deepEqual(proofs.log.lists, []);
  hash.log.free[2]();
  await turn();
  assert.deepEqual(log.splice(0), ['part begins'], 'its proofs');
  assert.equal(proofs.log.lists.length, 1);
  proofs.log.free[0]();
  await Promise.all([a.ready, b.ready, w.ready]);
  assert.deepEqual([log, w.made], [['part ended'], 9]);
  w.drop();
});

test('work ahead that throws or fails does not hold up what waits after it', async () => {
  const h = chain();
  const asked = [];
  const plan = [() => { throw new Error('x'); }, () => Promise.reject(new Error('y')), () => { throw new Error('z'); }];
  const hash = laterHash();
  Object.defineProperty(hash.shareHash, HASH_AHEAD_LATER, {
    value: (list) => {
      asked.push(hexes(list));
      return plan.length > 0 ? plan.shift()() : Promise.resolve(list.length);
    },
  });
  let lists = 0;
  const n = taker(h.clock, { shareHash: hash.shareHash, by: () => { lists += 1; throw new Error('w'); } });
  const run = headers(n, h);
  const [one, two, three, four, five] = [[raw(1)], [raw(2)], [raw(3)], [raw(4)], [raw(5)]];
  const jobs = [one, two, three, four].map((list) => n.node.hashesAhead(list));
  const w = n.node.workAhead(run, 0, servedOf(h));
  await Promise.all([...jobs.map((j) => j.ready), w.ready]);
  assert.deepEqual(asked, [hexes(one), hexes(two), hexes(three), hexes(four), hexes(seatHeaders(servedOf(h)))]);
  assert.deepEqual([lists, w.made], [1, 0]);
  await n.node.hashesAhead(five).ready;
  assert.deepEqual(asked.at(-1), hexes(five));
});

test('of headers said to go onto a block or a run only those that join it are hashed ahead, and the check says what it says without it', async () => {
  const h = chain();
  const all = h.node.headers(1, h.node.height);
  const same = (r) => ({ ok: r.ok, reason: r.reason, height: r.height, length: r.run?.length });
  const plain = taker(h.clock, { ahead: false });
  // What is handed over of these headers, said to go onto the genesis block.
  const handed = async (list) => {
    const hash = laterHash();
    const n = taker(h.clock, { shareHash: hash.shareHash });
    await n.node.hashesAhead(list, 0).ready;
    const got = same(n.node.checkHeaders(list, 0));
    assert.deepEqual(got, same(plain.node.checkHeaders(list, 0)));
    return { later: hash.log.later.map((c) => hexes(c.headers)), got };
  };
  const whole = await handed(all);
  assert.deepEqual(whole.later, [hexes(all)]);
  assert.deepEqual(whole.got, { ok: true, reason: undefined, height: undefined, length: all.length });
  const breaks = [
    ['prev', flipped, 'header_prev'], ['bits', (bits) => bits + 1, 'share_bits'],
    ['timeMs', (ms) => ms + 1_000_000_000n, 'block_time_ahead'], ['timeMs', () => 0n, 'share_time'],
  ];
  for (const [field, breakIt, reason] of breaks) {
    for (const k of [0, 1, 5, all.length - 1]) {
      const list = all.map((x, i) => (i === k ? attackHeader(x, field, breakIt) : x));
      const { later, got } = await handed(list);
      assert.deepEqual(later, k === 0 ? [] : [hexes(all.slice(0, k))], `${field} of header ${k + 1}`);
      assert.deepEqual([got.ok, got.reason, got.height], [false, reason, k + 1]);
    }
  }
  // A header with another nonce joins by all it shows: it is hashed, and nothing after it (the
  // next builds on the header it was).
  const other = all.map((x, i) => (i === 5 ? attackHeader(x, 'nonce', (v) => v + 1n) : x));
  assert.deepEqual((await handed(other)).later, [hexes(other.slice(0, 6))]);
  // What is no header ends them.
  assert.deepEqual((await handed([...all.slice(0, 3), Buffer.alloc(5), ...all.slice(3)])).later, [hexes(all.slice(0, 3))]);

  // Onto a run this node checked: the headers after it, and no others.
  const m = Math.floor(all.length / 2);
  const hash = laterHash();
  const n = taker(h.clock, { shareHash: hash.shareHash });
  const { run } = n.node.checkHeaders(all.slice(0, m), 0);
  assert.equal(run.length, m);
  const later = () => hash.log.later.splice(0).map((c) => hexes(c.headers));
  await n.node.hashesAhead(all.slice(m), run).ready;
  assert.deepEqual(later(), [hexes(all.slice(m))]);
  await n.node.hashesAhead(all.slice(m + 1), run).ready;
  assert.deepEqual(later(), []);
  // Onto a run of another node, a height this node does not have, another block of its chain, or
  // nothing it knows: none.
  const foreign = plain.node.checkHeaders(all.slice(0, m), 0).run;
  for (const onto of [foreign, m, 1, -1, 0.5, 0, null, 'x', {}]) {
    await n.node.hashesAhead(all.slice(m), onto).ready;
    assert.deepEqual(later(), []);
  }
  // Onto the height of a block it has taken.
  assert.equal(take(n, h, run).ok, true);
  assert.equal(n.node.height, m);
  await n.node.hashesAhead(all.slice(m), m).ready;
  assert.deepEqual(later(), [hexes(all.slice(m))]);
  assert.deepEqual(same(n.node.checkHeaders(all.slice(m), run)), { ok: true, reason: undefined, height: undefined, length: all.length });
});

test('a block mined with more seats than the bound has them all hashed ahead where it comes first in its stretch, no more than the bound where it does not, and is refused as without it', async () => {
  assert.equal(SEATS_AHEAD_MOST, 256);
  const { node, clock } = devNode();
  const keys = walletKeys();
  honestNodeMiner({ node, keys, clock }).mine();
  const seat = honestDagShare({ dag: node.dag, keys, tier: 1, template: { ...node.block(1).template } }).wire;
  const timeMs = node.tip.timeMs + 90_000n;
  clock.ms = timeMs;
  // Its seats are under its seat root, and its header's work is done over them: only the
  // seats are not shares.
  const junk = Array.from({ length: SEATS_AHEAD_MOST + 44 }, (_, i) => ({ ...seat, header: attackHeader(seat.header, 'nonce', (v) => v + BigInt(i + 1)) }));
  const { block } = attackNodeBlock({ node, keys, timeMs, tier: shareTopTier(node.dag.bitsRule(node.tip, timeMs)) }, 'seats', () => junk);
  const served = [node.serve(1), { coinbase: block.coinbase, template: block.template, shares: block.shares, seats: block.seats, next: block.next, body: blockBody(block.txs, referenceProofWire) }];
  // skip: how many of the two blocks the node has taken before the stretch is handed over.
  const sync = async (n, skip = 0) => {
    const checked = n.node.checkHeaders([...node.headers(1), block.header], 0);
    assert.equal(checked.ok, true, checked.reason);
    const fetch = (height) => served[height - 1];
    if (skip > 0) assert.equal(n.node.syncChain(checked.run, fetch, { take: skip }).ok, true);
    const handle = n.node.workAhead(checked.run, skip, served.slice(skip));
    await handle.ready;
    const r = n.node.syncChain(checked.run, fetch, { skip });
    handle.drop();
    return r;
  };
  const plain = await sync(taker(clock, { ahead: false }));
  assert.deepEqual([plain.ok, plain.height], [false, 2]);
  const hash = laterHash();
  assert.deepEqual(await sync(taker(clock, { shareHash: hash.shareHash })), plain);
  const most = hexes(junk.slice(0, SEATS_AHEAD_MOST).map((s) => s.header));
  assert.deepEqual(hash.log.later.map((c) => hexes(c.headers)), [most]);
  assert.deepEqual(hash.log.drops.map(hexes), [most]);
  // First in its stretch: every one of its seats.
  const first = laterHash();
  assert.deepEqual(await sync(taker(clock, { shareHash: first.shareHash }), 1), plain);
  const every = hexes(junk.map((s) => s.header));
  assert.deepEqual(first.log.later.map((c) => hexes(c.headers)), [every]);
  assert.deepEqual(first.log.drops.map(hexes), [every]);
});

test('the seats of the first block of a stretch are all hashed ahead, those of later blocks only while the stretch has fewer than the bound', async () => {
  const { node, clock } = devNode();
  const keys = walletKeys();
  const miner = honestNodeMiner({ node, keys, clock });
  // Honest blocks that seat honest shares, each at the lowest tier.
  for (const count of [0, 200, 100, 260, 30]) {
    const timeMs = node.tip.timeMs + 90_000n;
    clock.ms = timeMs;
    const made = node.candidate({ timeMs, seats: [] });
    assert.equal(made.ok, true, made.reason);
    const seats = Array.from({ length: count }, () => honestDagShare({ dag: node.dag, keys, tier: shareFloorTier(made.bits), template: made.template, timeMs }));
    assert.equal(miner.mine({ seats, timeMs }).block.seats.length, count);
  }
  const h = { node, clock };
  const hash = laterHash();
  const n = taker(clock, { shareHash: hash.shareHash });
  const run = headers(n, h);
  assert.equal(take(n, h, run, { take: 1 }).ok, true);
  const seatsOf = (height) => hexes(seatHeaders([node.serve(height)]));
  // What is handed over of the blocks from this height on, `count` of them.
  const handed = async (from, count) => {
    const handle = await ahead(n, run, servedOf(h, from).slice(0, count), from - 1);
    handle.drop();
    return hash.log.later.splice(0).map((c) => hexes(c.headers));
  };
  assert.deepEqual(await handed(2, 2), [[...seatsOf(2), ...seatsOf(3).slice(0, SEATS_AHEAD_MOST - 200)]]);
  assert.equal(take(n, h, run, { take: 2, skip: 1 }).ok, true);
  // The first seats more than the bound by itself: all of its own, and none of the next.
  assert.deepEqual(await handed(4, 2), [seatsOf(4)]);
  assert.equal(seatsOf(4).length, 260);
  assert.equal(take(n, h, run, { skip: 3 }).ok, true);
  assert.ok(stateOf(n.node).equals(stateOf(node)));
});

test('a block whose seats are not the ones its template names has none hashed ahead, nor any block after it, and no proof of theirs is checked', async () => {
  const h = chain();
  const seats = seatHeaders(servedOf(h));
  const first = servedOf(h).findIndex((s) => s.seats.length > 0);
  assert.ok(first < h.heights.claim - 1, 'before every proof');
  // Another honest share in its place, and its own header with one field changed.
  for (const breakIt of [() => [h.spare], ([seat]) => [{ ...seat, header: attackHeader(seat.header, 'nonce', (v) => v + 1n) }], ([seat]) => [seat, h.spare]]) {
    const hash = laterHash();
    const n = taker(h.clock, { shareHash: hash.shareHash });
    const blocks = servedOf(h);
    blocks[first] = attackServed(blocks[first], 'seats', breakIt);
    assert.equal((await ahead(n, headers(n, h), blocks)).made, 0);
    assert.deepEqual([hash.log.later, n.calls.ahead], [[], []]);
  }
  // A seat put into a later block that names none: what is before it is done, and nothing of
  // it or after it.
  const hash = laterHash();
  const n = taker(h.clock, { shareHash: hash.shareHash });
  const blocks = servedOf(h);
  const at = h.heights.batch - 1;
  assert.deepEqual(blocks[at].seats, []);
  blocks[at] = attackServed(blocks[at], 'seats', () => [h.spare]);
  assert.equal((await ahead(n, headers(n, h), blocks)).made, 8);
  assert.deepEqual(hash.log.later.map((c) => hexes(c.headers)), [hexes(seats.slice(0, 1))]);
  assert.deepEqual(n.calls.ahead, [KINDS.slice(0, 8)]);
});

test('no work is done ahead for a chain lighter than one this node has seen, and a run taken in part counts only what is left of it', async () => {
  const h = chain();
  const n = taker(h.clock);
  const run = headers(n, h);
  const light = n.node.checkHeaders(h.node.headers(1, h.node.height - 1), 0).run;
  const lightBlocks = servedOf(h).slice(0, -1);
  assert.equal(n.node.bestWork, 0n);
  const before = await ahead(n, light, lightBlocks);
  assert.equal(before.made, 9);
  before.drop();
  // A sync of the heavier chain that gets no block: the node has seen its work all the same.
  assert.deepEqual(n.node.syncChain(run, () => { throw new Error('gone'); }), { ok: false, reason: 'sync_fetch', height: 1 });
  assert.deepEqual([n.node.height, n.node.bestWork], [0, h.node.work]);
  assert.equal((await ahead(n, light, lightBlocks)).made, 0);
  assert.equal(n.calls.ahead.length, 1, 'no list for the lighter chain');
  // The heaviest it has seen is not lighter than itself.
  assert.equal((await ahead(n, run, servedOf(h))).made, 9);

  // A part taken: the work of the chain is what the node has and what is left of the run.
  const at = h.heights.claim;
  for (const [more, made] of [[1n, 0], [0n, 3]]) {
    const p = taker(h.clock, { minPrunedWork: h.node.work + more });
    const pRun = headers(p, h);
    assert.equal(take(p, h, pRun, { take: at }).ok, true);
    assert.equal((await ahead(p, pRun, servedOf(h, at + 1), at)).made, made);
    assert.deepEqual(p.calls.ahead, made === 0 ? [] : [KINDS.slice(6)]);
  }
});

test('verdicts made ahead that a check asked for keep to the bound of the memo, as those the verifier made', async () => {
  const h = chain();
  const at = h.heights.claim;
  const claims = blockTxs(h.node.serve(at).body, referenceProofFromWire);
  assert.equal(claims.length, 6);
  // How often the verifier has run after each of these claims is checked again, by a node that
  // keeps two verdicts of a kind and has checked the six claims once: it took their block, and
  // went back before it when the next one did not come.
  const again = async (doAhead) => {
    const n = taker(h.clock, { ahead: doAhead, verifyMemo: 2 });
    const run = headers(n, h);
    assert.equal(take(n, h, run, { take: at - 1 }).ok, true);
    const handle = await ahead(n, run, servedOf(h, at), at - 1);
    assert.equal(handle.made, doAhead ? 9 : 0);
    const r = n.node.syncChain(run, (height) => {
      if (height > at) throw new Error('gone');
      return h.node.serve(height);
    }, { skip: at - 1 });
    assert.deepEqual(r, { ok: false, reason: 'sync_fetch', height: at + 1 });
    assert.equal(n.node.height, at - 1);
    assert.deepEqual(n.calls.own, doAhead ? [] : KINDS.slice(0, 6));
    n.calls.own.length = 0;
    const runs = [5, 4, 3, 5, 3, 4, 0].map((i) => {
      const checked = n.node.ledger.checkBlock([claims[i]]);
      assert.equal(checked.ok, true, checked.reason);
      return n.calls.own.length;
    });
    handle.drop();
    return runs;
  };
  // The two newest are kept; each older one is checked again and takes the place of the one
  // used longest ago.
  const want = [0, 0, 1, 2, 2, 3, 4];
  assert.deepEqual(await again(false), want);
  assert.deepEqual(await again(true), want);
});

// (A block a sync refused has its work ahead done once.)
// A share's header with its nonce changed until it shows no work: the first such from `from` on.
function workless(header, from = 1n) {
  for (let i = from; ; i += 1n) {
    const other = attackHeader(header, 'nonce', (v) => v + i);
    if (!meetsWork(devShareHash(other), tierWork(headerTier(other)))) return { header: other, i };
  }
}

// A node's first block, a block on it whose twelve seats show no work (its header's work is done
// over them), and a node that has the first. lead: the honest share those twelve were made from
// is seated before them; swapped: that one and another honest share are, in the wrong order;
// good: so many other honest shares are, in order; stale: a share on a block this chain has not is
// seated first; rides: the first block seats a share, which the second commits; late: an honest share dated ahead of the clock
// is seated too, 'first' or 'last' of all (come: when its time has come);
// own: what else is wrong with the block (REFUSED_BEFORE);
// offered: a list for how many hashes the node's own thread is given at once, each time it is;
// reason: what the block is refused for. given(): the second block given as a peer gives it, in a
// run of headers checked anew, its work done ahead and the block refused: the lists of hashes made
// ahead for it (served, why: another thing served in its place, and what that is refused for;
// above: the headers of the run after its own). hashed(): the hashes the node asked for one at a
// time since this was last asked; handed(): the lists hashed ahead since then, but for given()'s.
function noWorkSeats({ lead = false, swapped = false, good = 0, stale = false, rides = false, late = null, own = null, offered = null, reason = 'seat:share_work' } = {}) {
  const { node, clock } = devNode();
  const keys = walletKeys();
  const riding = () => {
    const at = node.tip.timeMs + 90_000n;
    return honestDagShare({ dag: node.dag, keys, tier: shareFloorTier(node.dag.bitsRule(node.tip, at)), timeMs: at, template: { ...node.candidate({ timeMs: at, seats: [] }).template } });
  };
  honestNodeMiner({ node, keys, clock }).mine(rides ? { seats: [riding()] } : {});
  const seat = honestDagShare({ dag: node.dag, keys, tier: 1, template: { ...node.block(1).template } }).wire;
  const junk = [];
  for (let from = 1n; junk.length < 12;) {
    const { header, i } = workless(seat.header, from);
    junk.push({ ...seat, header });
    from = i + 1n;
  }
  if (lead) junk.unshift(seat);
  if (swapped) {
    const other = honestDagShare({ dag: node.dag, keys, tier: 1, template: { ...node.block(1).template } }).wire;
    junk.unshift(...[seat, other].sort((a, b) => Buffer.compare(headerId(b.header), headerId(a.header))));
  }
  if (good > 0) {
    const others = Array.from({ length: good }, () => honestDagShare({ dag: node.dag, keys, tier: 1, template: { ...node.block(1).template } }).wire);
    junk.unshift(...others.sort((a, b) => Buffer.compare(headerId(a.header), headerId(b.header))));
  }
  if (stale) junk.unshift(attackDagShare({ dag: node.dag, keys, tier: 1, template: { ...node.block(1).template } }, 'prev', Buffer.alloc(48, 7)).wire);
  const timeMs = node.tip.timeMs + 90_000n;
  const come = timeMs + 200_000n;
  if (late) {
    const early = honestDagShare({ dag: node.dag, keys, tier: shareFloorTier(node.dag.bitsRule(node.tip, come)), timeMs: come, template: { ...node.block(1).template } }).wire;
    if (late === 'first') junk.unshift(early);
    else junk.push(early);
  }
  clock.ms = timeMs;
  const opts = { node, keys, timeMs, tier: shareTopTier(node.dag.bitsRule(node.tip, timeMs)) };
  let { block } = attackNodeBlock(opts, 'seats', () => junk);
  if (own) block = own({ block, seat, opts });
  const truth = { coinbase: block.coinbase, template: block.template, shares: block.shares, seats: block.seats, next: block.next, body: blockBody(block.txs, referenceProofWire) };
  const hash = laterHash();
  if (offered) Object.defineProperty(hash.shareHash, HASH_AHEAD, { value: (list) => { offered.push(list.length); return list.length; } });
  const n = taker(clock, { shareHash: hash.shareHash });
  assert.equal(n.node.syncChain(node.headers(1), () => node.serve(1)).ok, true);
  const given = async (served = truth, why = reason, above = []) => {
    const checked = n.node.checkHeaders([block.header, ...above], 1);
    assert.equal(checked.ok, true, checked.reason);
    const handle = await ahead(n, checked.run, [served]);
    assert.deepEqual(n.node.syncChain(checked.run, () => served, { take: 1 }), { ok: false, reason: why, height: 2 });
    handle.drop();
    return hash.log.later.splice(0).map((c) => hexes(c.headers));
  };
  return { node, clock, keys, n, come, given, hashed: () => hexes(hash.log.own.splice(0)), handed: () => hash.log.later.splice(0).map((c) => hexes(c.headers)), truth, header: block.header, every: hexes(junk.map((s) => s.header)) };
}

test('a block that seats shares with no work has them hashed ahead once: refused, and given again by whoever, no hash is made ahead for it, and it is refused for the same reason', async () => {
  const { n, given, every } = noWorkSeats();
  assert.deepEqual(await given(), [every], 'the first time: every one of its seats');
  for (const time of [2, 3]) assert.deepEqual(await given(), [], `time ${time}`);
  assert.deepEqual([n.calls.ahead, n.node.height], [[], 1]);
});

test('a block with junk seats costs the node\'s own thread one round of hashes, once: given again it costs none', async () => {
  const offered = [];
  const { given, every } = noWorkSeats({ offered });
  assert.deepEqual(await given(), [every]);
  assert.deepEqual(offered.splice(0), [4], 'four of its twelve');
  for (const time of [2, 3]) {
    assert.deepEqual(await given(), []);
    assert.deepEqual(offered.splice(0), [], `time ${time}`);
  }
});

// (Whatever is untrue of the parts a block is judged by up to its seats, and however often it is
// given, no seat of it is hashed: only what its header names is.)
test('a block that seats shares with no work, given with a part that is not its own, has no seat hashed ahead at all; given as it is, it has them hashed once', async () => {
  const h = chain();
  const items = (change) => (served) => attackServed(served, 'body', () => ({ items: h.node.serve(h.heights.claim).body.items.map((item) => ({ ...item, ...change })) }));
  // Each: what is untrue, and what the sync then refuses it for.
  const lies = [
    // What the sync itself looks at first: its list, its body's tiers.
    [(served) => attackServed(served, 'next', () => [Buffer.alloc(47)]), 'malformed:next'],
    [(served) => attackServed(served, 'template.nextRoot', () => undefined), 'malformed:next_root'],
    [(served) => attackServed(served, 'next', () => [Buffer.alloc(48, 7)]), 'next_list'],
    [(served) => attackServed(served, 'body', pruneDelivery), 'delivery_pruned'],
    // What cannot be read of its coinbase, its body and its template.
    [(served) => attackServed(served, 'coinbase.tier', () => 99), 'malformed:qr_tier'],
    [items({ kind: 9 }), 'malformed:qr_tx_kind'],
    [items({ proof: undefined }), 'malformed:qr_body_pruned'],
    [items({ core: null }), 'malformed:qr_body_item'],
    [(served) => attackServed(items({})(served), 'cts', () => []), 'malformed:qr_body_cts'],
    [(served) => attackServed(served, 'template', (t) => ({ ...t, coinbase: t.noteRoot })), 'malformed:share'],
    // What is not under its header, and seats that are not the ones it names.
    [(served) => attackServed(served, 'template.noteRoot', flipped), 'share_coinbase'],
    [(served) => attackServed(served, 'seats', () => []), 'seat_root'],
    [(served) => attackServed(served, 'seats', ([first, ...rest]) => [{ ...first, more: 1n }, ...rest]), 'block_parts'],
    [(served) => attackServed(served, 'seats', ([first, ...rest]) => [attackDagWire(first, 'header', (header) => attackHeader(header, 'reserved', () => Buffer.alloc(8, 1))), ...rest]), 'malformed:qr_header_reserved'],
    [(served) => attackServed(served, 'seats', ([first, ...rest]) => [attackDagWire(first, 'coinbase', (cb) => attackDagWire(cb, 'commitment', flipped)), ...rest]), 'block_parts'],
    [(served, header) => attackServed(served, 'shares', (shares) => [...shares, { header, coinbase: served.coinbase, template: served.template }]), 'dag_root'],
    // A part in its coinbase that no coinbase has.
    [(served) => attackServed(served, 'coinbase', (cb) => ({ ...cb, more: 1n })), 'block_parts'],
    // Its body without the proofs, far too early for that.
    [(served) => attackServed(served, 'body', pruneProofs), 'proofs_pruned_early'],
  ];
  for (const [lie, why] of lies) {
    const { n, given, truth, header, every } = noWorkSeats();
    for (const time of [1, 2]) assert.deepEqual(await given(lie(truth, header), why), [], `${why}, time ${time}`);
    assert.deepEqual(await given(), [every], `after ${why}, the block as it is`);
    assert.deepEqual(await given(), [], `after ${why}, the block once more`);
    assert.deepEqual([n.calls.ahead, n.node.height], [[], 1]);
  }
});

// (A block is held to its header, body and all, before a seat of it is judged. So a body that
// is another block's has no seat hashed for it, whatever the seats are, and says nothing of the block.)
test('a block that seats shares it may not, given with a body that is not its own, is refused for the body with no seat hashed ahead, whichever rule of a seat it breaks; as it is, it has them hashed once', async () => {
  const h = chain();
  for (const how of [{}, { lead: true, reason: 'seat:share_commitment_seen' }, { swapped: true, reason: 'seat_order' }]) {
    const { n, given, truth, every } = noWorkSeats(how);
    const lie = attackServed(truth, 'body', () => h.node.serve(h.heights.claim).body);
    for (const time of [1, 2]) assert.deepEqual(await given(lie, 'block_template'), [], `the other body, time ${time}`);
    assert.deepEqual(await given(), [every], 'the block as it is: every one of its seats');
    assert.deepEqual(await given(), [], 'the block once more');
    assert.deepEqual(await given(lie, 'block_template'), [], 'the other body after it');
    assert.deepEqual([n.calls.ahead, n.node.height], [[], 1]);
  }
});

// The same block, its header's work done once more with something else of its own wrong that the
// share DAG asks for before it looks at a seat: the block, and what it is then refused for.
const mineAgain = ({ node, keys, tier, timeMs }, template, ...broken) => attackDagShare({ dag: node.dag, keys, tier, timeMs, template, asBlock: true }, ...broken).wire;
const REFUSED_BEFORE = [
  // Its own coinbase has the commitment of the first block's.
  { own: ({ block, opts }) => ({ ...block, ...mineAgain(opts, block.template, 'commitment', opts.node.serve(1).coinbase.commitment) }), reason: 'share_commitment_seen' },
  // Its header names another tier than its coinbase.
  { own: ({ block, opts }) => ({ ...block, ...mineAgain(opts, block.template, 'nonceTier', opts.tier - 1) }), reason: 'share_tier' },
  // It commits a share its parent did not seat, under its own DAG root.
  {
    own: ({ block, seat, opts }) => {
      const { shares, template } = attackNodeBlock(opts, 'shares', () => [seat]).block;
      return { ...block, shares, ...honestDagShare({ dag: opts.node.dag, keys: opts.keys, tier: opts.tier, timeMs: opts.timeMs, template: { ...block.template, dagRoot: template.dagRoot }, asBlock: true }).wire };
    },
    reason: 'share_seats',
  },
];

// (None of these is a verdict on a seat, and no seat is hashed when the block is judged. The block
// is remembered all the same.)
test('a block with junk seats that the share DAG refuses before it looks at them has them hashed ahead once as it is, and never with a body that is not its own', async () => {
  const h = chain();
  for (const how of REFUSED_BEFORE) {
    const { n, given, truth, every } = noWorkSeats(how);
    const lie = attackServed(truth, 'body', () => h.node.serve(h.heights.claim).body);
    for (const time of [1, 2]) assert.deepEqual(await given(lie, 'block_template'), [], `${how.reason}, the other body, time ${time}`);
    assert.deepEqual(await given(), [every], `${how.reason}, the block as it is: every one of its seats`);
    for (const time of [2, 3]) assert.deepEqual(await given(), [], `${how.reason}, time ${time}`);
    assert.deepEqual(await given(lie, 'block_template'), [], `${how.reason}, the other body after it`);
    assert.deepEqual([n.calls.ahead, n.node.height], [[], 1]);
  }
});

test('a block mined over a DAG root its shares do not give has nothing hashed ahead however often it is given', async () => {
  const own = ({ block, opts: { node, keys, tier, timeMs } }) => ({ ...block, ...honestDagShare({ dag: node.dag, keys, tier, timeMs, template: { ...block.template, dagRoot: flipped(block.template.dagRoot) }, asBlock: true }).wire });
  const { n, given } = noWorkSeats({ own, reason: 'dag_root' });
  for (const time of [1, 2]) assert.deepEqual(await given(), [], `time ${time}`);
  assert.equal(n.node.height, 1);
});

// Headers alone, each on the one before, on the block of this header at this height: as many as a
// body must have on top of it to come without its proofs.
function headersAbove({ node, keys, clock }, header, height, count = PROOF_PRUNE_DEPTH) {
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
  clock.ms = parent.timeMs;
  return out;
}

test('a block deep enough to come without its proofs has its seats hashed ahead', async () => {
  const { node, clock } = devNode();
  const keys = walletKeys();
  const miner = honestNodeMiner({ node, keys, clock });
  miner.mine();
  const seat = honestDagShare({ dag: node.dag, keys, tier: 1, template: { ...node.block(1).template } });
  miner.mine({ seats: [seat] });
  const [header] = node.headers(2, 2);
  const above = headersAbove({ node, keys, clock }, header, 2);
  const hash = laterHash();
  const n = taker(clock, { shareHash: hash.shareHash });
  assert.equal(n.node.syncChain(node.headers(1, 1), () => node.serve(1)).ok, true);
  const checked = n.node.checkHeaders([header, ...above], 1);
  assert.equal(checked.ok, true, checked.reason);
  const served = attackServed(node.serve(2), 'body', pruneProofs);
  const handle = await ahead(n, checked.run, [served]);
  assert.deepEqual(hash.log.later.map((c) => hexes(c.headers)), [hexes([seat.wire.header])]);
  const r = n.node.syncChain(checked.run, () => served, { take: 1 });
  assert.deepEqual([r.ok, r.height, r.pruned], [true, 2, 1], r.reason);
  handle.drop();
});

test('a block that seats shares it may not, come without its proofs where it may, has them hashed ahead once; with a body that cannot be read it has none hashed', async () => {
  const h = chain();
  const [whole] = h.node.serve(h.heights.claim).body.items;
  for (const how of [{}, { swapped: true, reason: 'seat_order' }, REFUSED_BEFORE[0]]) {
    const made = noWorkSeats(how);
    const { n, given, truth, header, every } = made;
    const above = headersAbove(made, header, 2);
    const bare = attackServed(truth, 'body', pruneProofs);
    // An item that carries its proof still, in a body that has dropped them.
    const unread = attackServed(bare, 'body.items', () => [whole]);
    for (const time of [1, 2]) assert.deepEqual(await given(unread, 'malformed:qr_body_tier', above), [], `unread, time ${time}`);
    assert.deepEqual(await given(bare, undefined, above), [every], 'the first time: every one of its seats');
    for (const time of [2, 3]) assert.deepEqual(await given(bare, undefined, above), [], `time ${time}`);
    assert.deepEqual([n.calls.ahead, n.node.height], [[], 1]);
  }
});

// (A body without its proofs still shows the roots its template names. Where it is another's, the
// block is refused for it and not remembered, and the blocks after it are not judged, so no work is
// done ahead for them.)
test('no work is done ahead for what comes after a block whose body, come without its proofs, is not its own', async () => {
  const { node, clock } = devNode();
  const keys = walletKeys();
  const miner = honestNodeMiner({ node, keys, clock });
  miner.mine();
  miner.mine();
  const seat = honestDagShare({ dag: node.dag, keys, tier: 1, template: { ...node.block(2).template } });
  miner.mine({ seats: [seat] });
  const own = node.headers(2, 3);
  const above = headersAbove({ node, keys, clock }, own[1], 3);
  const hash = laterHash();
  const n = taker(clock, { shareHash: hash.shareHash });
  assert.equal(n.node.syncChain(node.headers(1, 1), () => node.serve(1)).ok, true);
  const blocks = [2, 3].map((height) => attackServed(node.serve(height), 'body', pruneProofs));
  const given = async (served) => {
    const checked = n.node.checkHeaders([...own, ...above], 1);
    assert.equal(checked.ok, true, checked.reason);
    const handle = await ahead(n, checked.run, served);
    const { ok, reason, height } = n.node.syncChain(checked.run, (at) => served[at - 2], { take: 2 });
    handle.drop();
    return [ok, reason, height, hash.log.later.splice(0).map((c) => hexes(c.headers))];
  };
  const lie = [attackServed(blocks[0], 'body.proofRoot', flipped), blocks[1]];
  for (const time of [1, 2]) assert.deepEqual(await given(lie), [false, 'block_template', 2, []], `time ${time}`);
  assert.deepEqual(await given(blocks), [true, undefined, 3, [hexes([seat.wire.header])]], 'the blocks as they are');
});

test('a block come without its proofs that is all its header names, and is refused after its seats, is remembered: what comes after it has its work done ahead once', async () => {
  const { node, clock } = devNode();
  const keys = walletKeys();
  honestNodeMiner({ node, keys, clock }).mine();
  const seat = honestDagShare({ dag: node.dag, keys, tier: 1, template: { ...node.block(1).template } }).wire;
  const timeMs = node.tip.timeMs + 90_000n;
  clock.ms = timeMs;
  const top = (parent, at) => shareTopTier(node.dag.bitsRule(parent, at));
  // Its template names a note root the ledger does not give; its body is its own.
  const { block } = attackNodeBlock({ node, keys, timeMs, tier: top(node.tip, timeMs) }, 'template', (t) => ({ ...t, noteRoot: flipped(t.noteRoot) }));
  const body = pruneProofs(blockBody(block.txs, referenceProofWire));
  const first = { coinbase: block.coinbase, template: block.template, shares: block.shares, seats: block.seats, next: block.next, body };
  // A block on it that seats a share.
  const parent = { id: headerId(block.header), height: 2, bits: decodeHeader(block.header).bits, timeMs };
  const later = timeMs + 90_000n;
  const template = { ...block.template, dagRoot: dagRootAfter(block.template.dagRoot, [parent.id]), seatRoot: seatRoot([headerId(seat.header)]) };
  const { wire } = honestDagShare({ dag: node.dag, keys, tier: top(parent, later), parent, timeMs: later, template, asBlock: true });
  const second = { coinbase: wire.coinbase, template, shares: [], seats: [seat], next: block.next, body };
  const above = headersAbove({ node, keys, clock }, wire.header, 3);
  const hash = laterHash();
  const n = taker(clock, { shareHash: hash.shareHash });
  assert.equal(n.node.syncChain(node.headers(1, 1), () => node.serve(1)).ok, true);
  for (const lists of [[hexes([seat.header])], [], []]) {
    const checked = n.node.checkHeaders([block.header, wire.header, ...above], 1);
    assert.equal(checked.ok, true, checked.reason);
    const served = [first, second];
    const handle = await ahead(n, checked.run, served);
    assert.deepEqual(hash.log.later.splice(0).map((c) => hexes(c.headers)), lists);
    assert.deepEqual(n.node.syncChain(checked.run, (at) => served[at - 2], { take: 2 }), { ok: false, reason: 'block_template', height: 2 });
    handle.drop();
  }
});

// (Refused for the clock it is no verdict, and no one is at fault: its seats are hashed ahead once
// its time has come.)
test('a block with a seat, or a share, dated ahead of the clock has no seat hashed ahead until its time has come', async () => {
  const { node, clock } = devNode();
  const keys = walletKeys();
  honestNodeMiner({ node, keys, clock }).mine();
  const template = { ...node.block(1).template };
  const [second, third] = [1n, 2n].map((k) => node.tip.timeMs + k * 90_000n);
  // Seated by the second block and committed by the third, and ahead of the clock at both.
  const come = second + 200_000n;
  assert.ok(come > third + HEADER_AHEAD_MS);
  const early = honestDagShare({ dag: node.dag, keys, tier: shareFloorTier(node.dag.bitsRule(node.tip, come)), timeMs: come, template });
  // (Made and taken by a node whose clock is as far.)
  clock.ms = come;
  const mine = (seat, timeMs) => {
    const { block } = honestNodeBlock({ node, keys, seats: [seat], timeMs, tier: shareTopTier(node.dag.bitsRule(node.tip, timeMs)) });
    const r = node.acceptBlock(block);
    assert.equal(r.ok, true, r.reason);
  };
  mine(early, second);
  const other = honestDagShare({ dag: node.dag, keys, tier: shareFloorTier(node.dag.bitsRule(node.tip, third)), timeMs: third, template: { ...node.block(2).template } });
  mine(other, third);
  assert.deepEqual(hexes(node.serve(3).shares.map((s) => s.header)), hexes([early.wire.header]));

  const hash = laterHash();
  const n = taker(clock, { shareHash: hash.shareHash });
  assert.equal(n.node.syncChain(node.headers(1, 1), () => node.serve(1)).ok, true);
  const given = async (at) => {
    const checked = n.node.checkHeaders(node.headers(at, at), at - 1);
    assert.equal(checked.ok, true, checked.reason);
    const served = node.serve(at);
    const handle = await ahead(n, checked.run, [served]);
    const { ok, reason } = n.node.syncChain(checked.run, () => served);
    handle.drop();
    return [ok, reason, hash.log.later.splice(0).map((c) => hexes(c.headers))];
  };
  for (const [at, timeMs, seat, reason] of [[2, second, early, 'seat:share_time_ahead'], [3, third, other, 'share_time_ahead']]) {
    clock.ms = timeMs;
    for (const time of [1, 2]) assert.deepEqual(await given(at), [false, reason, []], `block ${at}, time ${time}`);
    clock.ms = come;
    assert.deepEqual(await given(at), [true, undefined, [hexes([seat.wire.header])]], `block ${at}, when its time has come`);
  }
  assert.ok(stateOf(n.node).equals(stateOf(node)));
});

test('a block refused in a later part of a run is the one that gets no work ahead again', async () => {
  const h = chain();
  const wire = referenceProofWire(h.spend.proof);
  const n = taker(h.clock, { bad: (proof) => referenceProofWire(proof).equals(wire) });
  const run = headers(n, h);
  const skip = h.heights.claim;
  assert.equal(take(n, h, run, { take: skip }).ok, true);
  const blocks = servedOf(h);
  for (const lists of [[KINDS.slice(6)], [], []]) {
    const handle = await ahead(n, run, blocks.slice(skip), skip);
    assert.deepEqual(n.calls.ahead.splice(0), lists);
    assert.deepEqual(n.node.syncChain(run, (height) => blocks[height - 1], { skip }), { ok: false, reason: 'spend_proof:refused', height: h.heights.spend });
    handle.drop();
  }
  assert.equal(n.node.height, skip);
});

test('no more than 1,024 refused blocks are remembered: with one more the oldest has its work done ahead again', async () => {
  const { node, clock } = devNode();
  const keys = walletKeys();
  honestNodeMiner({ node, keys, clock }).mine();
  const seat = honestDagShare({ dag: node.dag, keys, tier: 1, template: { ...node.block(1).template } }).wire;
  const one = workless(seat.header);
  const junk = [one.header, workless(seat.header, one.i + 1n).header].map((header) => ({ ...seat, header }));
  const timeMs = node.tip.timeMs + 90_000n;
  clock.ms = timeMs;
  const tier = shareTopTier(node.dag.bitsRule(node.tip, timeMs));
  const { block } = attackNodeBlock({ node, keys, timeMs, tier }, 'seats', () => junk);
  // Blocks on the first, each of its own header and coinbase, all with those two seats.
  const another = () => {
    const { wire } = honestDagShare({ dag: node.dag, keys, tier, timeMs, template: block.template, asBlock: true });
    return { header: wire.header, served: { coinbase: wire.coinbase, template: wire.template, shares: block.shares, seats: block.seats, next: block.next, body: blockBody(block.txs, referenceProofWire) } };
  };
  const hash = laterHash();
  const n = taker(clock, { shareHash: hash.shareHash });
  assert.equal(n.node.syncChain(node.headers(1), () => node.serve(1)).ok, true);
  const made = async ({ header, served }, refuse) => {
    const checked = n.node.checkHeaders([header], 1);
    assert.equal(checked.ok, true, checked.reason);
    const handle = await ahead(n, checked.run, [served]);
    if (refuse) assert.deepEqual(n.node.syncChain(checked.run, () => served), { ok: false, reason: 'seat:share_work', height: 2 });
    handle.drop();
    return hash.log.later.splice(0).map((c) => hexes(c.headers));
  };
  // (The first seat is hashed by the first check and kept; the second is never asked for.)
  const left = [hexes([junk[1].header])];
  const blocks = Array.from({ length: 1025 }, another);
  for (const [i, b] of blocks.slice(0, 1024).entries()) assert.deepEqual(await made(b, true), i === 0 ? [hexes(junk.map((s) => s.header))] : left);
  assert.deepEqual(await made(blocks[0], false), [], 'the oldest of 1,024 is remembered');
  assert.deepEqual(await made(blocks[1024], true), left);
  assert.deepEqual(await made(blocks[0], false), left, 'and forgotten with one more');
  for (const i of [1, 1024]) assert.deepEqual(await made(blocks[i], false), [], `block ${i}`);
});

// (The first seat shows its work; the next, with the same commitment, is refused before its hash.)
test('a block that seats an honest share and then shares with no work that claim its commitment has them hashed ahead once, though no seat is refused for its work', async () => {
  const { n, given, every } = noWorkSeats({ lead: true, reason: 'seat:share_commitment_seen' });
  assert.deepEqual(await given(), [every], 'the first time: every one of its seats');
  for (const time of [2, 3]) assert.deepEqual(await given(), [], `time ${time}`);
  assert.deepEqual([n.calls.ahead, n.node.height], [[], 1]);
});

test('a block refused for a rule of the ledger before its proof is asked for has that proof handed over ahead once', async () => {
  const h = chain();
  const { node, clock } = h;
  const timeMs = node.tip.timeMs + 90_000n;
  // Its template is of a second send of a coin the chain has spent, and its header's work is
  // done over it: only the ledger's rule is broken.
  const body = blockBody([h.rival], referenceProofWire);
  const roots = tierRoots(body);
  const { block } = attackNodeBlock({ node, keys: walletKeys(), timeMs, tier: shareTopTier(node.dag.bitsRule(node.tip, timeMs)) }, 'template', (t) => ({
    ...t, coreRoot: roots.core, deliveryRoot: roots.delivery, proofRoot: roots.proof, items: 1n, bytes: BigInt(blockBytes([h.rival], node.ledger.proofBytes)) + t.bytes,
  }));
  const served = { coinbase: block.coinbase, template: block.template, shares: block.shares, seats: block.seats, next: block.next, body };
  assert.equal(block.txs.length, 0, 'the honest block holds none');
  assert.equal(block.template.bytes, BigInt(blockBytes([h.rival], node.ledger.proofBytes) + NEXT_DIGEST_BYTES * block.next.length));
  const n = taker(clock);
  assert.equal(take(n, h, headers(n, h)).ok, true);
  const at = node.height;
  const own = n.calls.own.length;
  const before = clock.ms;
  clock.ms = timeMs;
  try {
    for (const lists of [[['spend']], [], []]) {
      const checked = n.node.checkHeaders([block.header], at);
      assert.equal(checked.ok, true, checked.reason);
      const handle = await ahead(n, checked.run, [served]);
      assert.deepEqual(n.calls.ahead.splice(0), lists);
      assert.deepEqual(n.node.syncChain(checked.run, () => served), { ok: false, reason: 'double_spend', height: at + 1 });
      handle.drop();
    }
  } finally {
    clock.ms = before;
  }
  assert.deepEqual([n.calls.own.length, n.node.height], [own, at], 'no verifier run for it');
});

test('a block whose proof does not hold, once refused, has no proof handed over ahead again, nor has any block after it, and no seat after it is hashed', async () => {
  const h = chain();
  const wire = referenceProofWire(h.spend.proof);
  const hash = laterHash();
  const n = taker(h.clock, { bad: (proof) => referenceProofWire(proof).equals(wire), shareHash: hash.shareHash });
  const refused = { ok: false, reason: 'spend_proof:refused', height: h.heights.spend };
  const given = async () => {
    const run = headers(n, h);
    const blocks = servedOf(h);
    const handle = await ahead(n, run, blocks);
    assert.deepEqual(takeThese(n, run, blocks), refused);
    handle.drop();
    return [n.calls.ahead.splice(0), hash.log.later.splice(0).map((c) => hexes(c.headers))];
  };
  assert.deepEqual(await given(), [[KINDS], [hexes(seatHeaders(servedOf(h)))]]);
  // (The claims before it, and the seat of the second block, were judged by the first sync: the
  // node keeps those. The lock, the batch and the last seat are after the refused block.)
  for (const time of [2, 3]) assert.deepEqual(await given(), [[], []], `time ${time}`);
  assert.deepEqual(n.calls.own, ['spend'], 'and the node\'s own verifier refused it once: the verdict is kept');
});

test('a block refused for a proof its verifier gave no verdict on has its work done ahead again', async () => {
  const h = chain();
  let down = true;
  let runs = 0;
  const verifySpend = (pub, proof) => {
    runs += 1;
    return down ? { ok: false, reason: 'verifier_error' } : REF.spend(pub, proof);
  };
  const verifiers = { verifySpend, verifyLock: REF.lock, verifyBatch: REF.batch, verifyClaim: REF.claim, verifyReserve: REF.reserve };
  const lists = [];
  const by = async (items) => {
    lists.push(items.map((i) => i.kind));
    const at = items.findIndex((i) => i.kind === 'spend');
    return down ? at : items.length;
  };
  const n = taker(h.clock, { by, verifiers });
  const blocks = servedOf(h);
  for (const [time, list] of [KINDS, KINDS.slice(6), KINDS.slice(6)].entries()) {
    down = time < 2;
    const run = headers(n, h);
    const handle = await ahead(n, run, blocks);
    assert.deepEqual(lists.splice(0), [list], `time ${time + 1}`);
    const r = takeThese(n, run, blocks);
    assert.deepEqual([r.ok, r.reason], down ? [false, 'spend_proof:verifier_error'] : [true, undefined]);
    handle.drop();
  }
  assert.equal(runs, 2, 'no verdict is kept, and none is a run more than one a time');
});

test('the good blocks before a refused one still have their work done ahead when the stretch is given again, the refused one and those after it none', async () => {
  const h = chain();
  const wire = referenceProofWire(h.spend.proof);
  // (A node that keeps two verdicts of a kind: of the six claims before the refused spend, four
  // are to be checked again.)
  const n = taker(h.clock, { bad: (proof) => referenceProofWire(proof).equals(wire), verifyMemo: 2 });
  const refused = { ok: false, reason: 'spend_proof:refused', height: h.heights.spend };
  const first = headers(n, h);
  const blocks = servedOf(h);
  const handle = await ahead(n, first, blocks);
  assert.deepEqual(takeThese(n, first, blocks), refused);
  handle.drop();
  assert.deepEqual(n.calls.ahead.splice(0), [KINDS]);
  const again = headers(n, h);
  const next = await ahead(n, again, servedOf(h));
  assert.deepEqual(n.calls.ahead, [KINDS.slice(0, 4)]);
  assert.equal(next.made, 4);
  assert.deepEqual(take(n, h, again), refused);
  next.drop();
});

test('a block that did not come (sync_fetch) is not taken for a refused one: its work is done ahead again', async () => {
  const h = chain();
  const hash = laterHash();
  const n = taker(h.clock, { shareHash: hash.shareHash });
  const seats = seatHeaders(servedOf(h));
  const run = headers(n, h);
  const blocks = servedOf(h);
  const handle = await ahead(n, run, blocks);
  const at = h.heights.spend;
  assert.deepEqual(n.node.syncChain(run, (height) => {
    if (height === at) throw new Error('gone');
    return blocks[height - 1];
  }), { ok: false, reason: 'sync_fetch', height: at });
  handle.drop();
  assert.deepEqual([n.calls.ahead.splice(0), hash.log.later.splice(0).map((c) => hexes(c.headers))], [[KINDS], [hexes(seats)]]);
  // (What the sync judged before that block, the claims and the first seat, the node keeps.)
  const again = headers(n, h);
  const next = await ahead(n, again, servedOf(h));
  assert.deepEqual([n.calls.ahead, hash.log.later.map((c) => hexes(c.headers))], [[KINDS.slice(6)], [hexes(seats.slice(1))]]);
  assert.equal(take(n, h, again).ok, true);
  assert.deepEqual(n.calls.own, []);
  next.drop();
});

test('a block refused for a hash the node could not make (no verdict on it) has its work done ahead again', async () => {
  const h = chain();
  const seats = seatHeaders(servedOf(h));
  const seated = servedOf(h).findIndex((s) => s.seats.length > 0) + 1;
  const hash = laterHash();
  let down = true;
  const shareHash = (header) => {
    if (down && header.equals(seats[0])) throw new Error('x');
    return hash.shareHash(header);
  };
  for (const mark of Object.getOwnPropertySymbols(hash.shareHash)) Object.defineProperty(shareHash, mark, { value: hash.shareHash[mark] });
  const n = taker(h.clock, { shareHash });
  const blocks = servedOf(h);
  for (const want of [{ ok: false, reason: 'seat:pow_error', height: seated }, { ok: true, height: h.node.height, pruned: 0, whole: h.node.height }]) {
    const run = headers(n, h);
    const handle = await ahead(n, run, blocks);
    assert.deepEqual([n.calls.ahead.splice(0), hash.log.later.splice(0).map((c) => hexes(c.headers))], [[KINDS], [hexes(seats)]]);
    assert.deepEqual(takeThese(n, run, blocks), want);
    handle.drop();
    down = false;
  }
  assert.deepEqual(n.calls.own, []);
});

test('a block refused for being ahead of the clock has its work done ahead again', async () => {
  const h = chain();
  const { clock } = h;
  const n = taker(clock);
  const blocks = servedOf(h);
  const run = headers(n, h);
  const handle = await ahead(n, run, blocks);
  const before = clock.ms;
  // The machine's clock is set back after the headers were checked.
  clock.ms = 0n;
  try {
    assert.deepEqual(takeThese(n, run, blocks), { ok: false, reason: 'block_time_ahead', height: 1 });
  } finally {
    clock.ms = before;
  }
  handle.drop();
  const again = headers(n, h);
  const next = await ahead(n, again, blocks);
  assert.deepEqual(n.calls.ahead, [KINDS, KINDS]);
  assert.equal(takeThese(n, again, blocks).ok, true);
  assert.deepEqual(n.calls.own, []);
  next.drop();
});

// (What a peer serves under an honest header may be anything: the refusal is of what it served, not
// of the block, which keeps its work ahead.)
test('an honest block a peer served falsely, and so refused, still has its work done ahead when another peer serves it as it is', async () => {
  const h = chain();
  const seats = seatHeaders(servedOf(h));
  const seated = servedOf(h).findIndex((s) => s.seats.length > 0) + 1;
  // Each lie: the block it is told of, the part, what it is made, the reason, the seats hashed
  // ahead then (those of the blocks before it, and none of its own, whatever part of it is
  // untrue; what follows gets no work ahead, and no proof of its own is checked), and the seats
  // left to hash after it.
  const early = [seats[0]];
  const late = seats.slice(1);
  assert.equal(seated < h.heights.claim && late.length === 1, true);
  const lies = [
    // A share more than the block commits (its own header's).
    [h.heights.claim, 'shares', (shares, served, header) => [...shares, { header, coinbase: served.coinbase, template: served.template }], 'dag_root', early, late],
    // The share the block commits, with a coinbase that is not under its header.
    [seated + 1, 'shares', ([share]) => [attackDagWire(share, 'coinbase', (cb) => attackDagWire(cb, 'commitment', flipped))], 'share_coinbase', early, late],
    // A body that holds nothing, and its own without the proofs, far too early for that.
    [h.heights.claim, 'body', (body) => ({ ...body, items: [] }), 'block_template', early, late],
    [h.heights.claim, 'body', pruneProofs, 'proofs_pruned_early', early, late],
    // A part in its coinbase that no coinbase has.
    [h.heights.claim, 'coinbase', (cb) => ({ ...cb, more: 1n }), 'block_parts', early, late],
    // The body of another block, under the header of the block with the first seat.
    [seated, 'body', () => h.node.serve(h.heights.spend).body, 'block_template', [], seats],
    // A seat with no work in place of the honest one its template names: not the list it names.
    [seated, 'seats', ([seat]) => [{ ...seat, header: workless(seat.header).header }], 'seat_root', [], seats],
    // The honest seat's own header, with a coinbase that is not under it.
    [seated, 'seats', ([seat]) => [attackDagWire(seat, 'coinbase', (cb) => attackDagWire(cb, 'commitment', flipped))], 'block_parts', [], seats],
  ];
  for (const [at, field, breakIt, reason, did, left] of lies) {
    const hash = laterHash();
    const n = taker(h.clock, { shareHash: hash.shareHash });
    const blocks = servedOf(h);
    const [header] = h.node.headers(at, at);
    blocks[at - 1] = attackServed(blocks[at - 1], field, (part) => breakIt(part, blocks[at - 1], header));
    const given = headers(n, h);
    const lied = await ahead(n, given, blocks);
    assert.deepEqual(takeThese(n, given, blocks), { ok: false, reason, height: at });
    lied.drop();
    assert.deepEqual([n.calls.ahead.splice(0), hash.log.later.splice(0).map((c) => hexes(c.headers))], [[], did.length > 0 ? [hexes(did)] : []], reason);
    const run = headers(n, h);
    const handle = await ahead(n, run, servedOf(h));
    assert.deepEqual([n.calls.ahead, hash.log.later.map((c) => hexes(c.headers))], [[KINDS], [hexes(left)]], reason);
    assert.equal(take(n, h, run).ok, true);
    assert.deepEqual(n.calls.own, [], reason);
    handle.drop();
  }
});

// (A body is held to its header before the ledger judges it.)
test('a body that is not the block\'s own, though it keeps every rule of the ledger, has no proof checked ahead and none by the node\'s own verifier, however often it is given', async () => {
  const h = chain();
  const n = taker(h.clock);
  const at = h.heights.spend;
  const blocks = servedOf(h);
  // (An honest send of the coin the block's own spends, that no block holds.)
  blocks[at - 1] = attackServed(blocks[at - 1], 'body', () => blockBody([h.rival], referenceProofWire));
  for (const ahead1 of [[KINDS.slice(0, 6)], [], []]) {
    const run = headers(n, h);
    const handle = await ahead(n, run, blocks);
    assert.deepEqual(n.calls.ahead.splice(0), ahead1);
    assert.deepEqual(takeThese(n, run, blocks), { ok: false, reason: 'block_template', height: at });
    assert.deepEqual(n.calls.own, []);
    handle.drop();
  }
});

// --- A block refused before, given again ---------------------------------------------------------
// (What is given is read, and where it is again what its header names it is refused from memory:
// no hash, no verifier run, no judging. Anything untrue beside a header is refused for that, and not
// judged either. A block whose refusal was no answer of its own judging is judged again.)

// How often the node's payout has judged a block since this was last asked.
function judges(n) {
  const { payout } = n.node;
  const applyBlock = payout.applyBlock.bind(payout);
  let times = 0;
  payout.applyBlock = (...args) => {
    times += 1;
    return applyBlock(...args);
  };
  return () => {
    const did = times;
    times = 0;
    return did;
  };
}
// This node with the first `at` blocks of the chain, and no more of its headers seen.
function upTo(n, h, at) {
  const checked = n.node.checkHeaders(h.node.headers(1, at), 0);
  assert.equal(checked.ok, true, checked.reason);
  const r = take(n, h, checked.run);
  assert.equal(r.ok, true, r.reason);
  n.calls.own.length = 0;
  return n;
}
// These blocks given as a peer gives them, on the block at height `from`: the headers checked
// anew, the work done ahead, the blocks taken (undefined: one that does not come).
async function give(n, from, list, blocks) {
  const checked = n.node.checkHeaders(list, from);
  assert.equal(checked.ok, true, checked.reason);
  const handle = await ahead(n, checked.run, blocks);
  const r = n.node.syncChain(checked.run, (height) => {
    const served = blocks[height - from - 1];
    if (served === undefined) throw new Error('gone');
    return served;
  }, { take: Math.min(list.length, blocks.length) });
  handle.drop();
  return r;
}
// A block on this node's tip over a changed template, its work done, with a body of these
// transactions.
function minedOver(node, change, txs = []) {
  const timeMs = node.tip.timeMs + 90_000n;
  const { block } = attackNodeBlock({ node, keys: walletKeys(), timeMs, tier: shareTopTier(node.dag.bitsRule(node.tip, timeMs)) }, 'template', change);
  assert.equal(block.txs.length, 0, 'the honest block holds none');
  return { timeMs, header: block.header, served: { coinbase: block.coinbase, template: block.template, shares: block.shares, seats: block.seats, next: block.next, body: blockBody(txs, referenceProofWire) } };
}
// One whose template is of these transactions, whatever the ledger makes of them.
function minedWith(node, txs) {
  const roots = tierRoots(blockBody(txs, referenceProofWire));
  return minedOver(node, (t) => ({ ...t, coreRoot: roots.core, deliveryRoot: roots.delivery, proofRoot: roots.proof, items: BigInt(txs.length), bytes: BigInt(blockBytes(txs, node.ledger.proofBytes)) + t.bytes }), txs);
}
// The clock at `ms` while this runs.
async function atTime(clock, ms, run) {
  const before = clock.ms;
  clock.ms = ms;
  try {
    await run();
  } finally {
    clock.ms = before;
  }
}

test('a block the share DAG refused, given again as it is, is refused for the same reason at the same height with no hash made and nothing judged', async () => {
  for (const how of [{}, { lead: true, reason: 'seat:share_commitment_seen' }, { swapped: true, reason: 'seat_order' }, ...REFUSED_BEFORE]) {
    const offered = [];
    const { n, given, hashed, every } = noWorkSeats({ ...how, offered });
    const judged = judges(n);
    const why = how.reason ?? 'seat:share_work';
    assert.deepEqual(await given(), [every], why);
    assert.equal(judged(), 1, why);
    offered.length = 0;
    hashed();
    // (given() holds it to the reason and the height.)
    for (const time of [2, 3, 4]) assert.deepEqual([await given(), offered, hashed(), judged()], [[], [], [], 0], `${why}, time ${time}`);
    assert.deepEqual([n.calls, n.node.height], [{ own: [], ahead: [] }, 1]);
  }
});

test('a block with junk seats that comes without its proofs, given again, is refused from memory with no hash made', async () => {
  const offered = [];
  const made = noWorkSeats({ offered });
  const { n, given, hashed, truth, header, every } = made;
  const above = headersAbove(made, header, 2);
  const bare = attackServed(truth, 'body', pruneProofs);
  const judged = judges(n);
  assert.deepEqual([await given(bare, undefined, above), judged()], [[every], 1]);
  offered.length = 0;
  hashed();
  // (The headers above it are hashed once, with the first check of them.)
  for (const time of [2, 3]) assert.deepEqual([await given(bare, undefined, above), offered, hashed(), judged()], [[], [], [], 0], `time ${time}`);
  assert.equal(n.node.height, 1);
});

test('a block refused for a rule of the ledger, given again as it is, is refused from memory; given with a part that is not its own it is refused for that part, not judged, and stays remembered', async () => {
  const h = chain();
  const at = h.node.height;
  const { timeMs, header, served } = minedWith(h.node, [h.rival]);
  const n = upTo(taker(h.clock), h, at);
  const judged = judges(n);
  const refused = (reason) => ({ ok: false, reason, height: at + 1 });
  const lies = [
    // Another body under its own seats, a share it does not commit, a part no coinbase has.
    ['body', (body) => ({ ...body, items: [] }), 'block_template'],
    // (In the order shares are given in: refused for the DAG root, not for the order.)
    ['shares', (shares) => [...shares, { header, coinbase: served.coinbase, template: served.template }].sort((a, b) => Buffer.compare(headerId(a.header), headerId(b.header))), 'dag_root'],
    ['coinbase', (cb) => ({ ...cb, more: 1n }), 'block_parts'],
  ];
  await atTime(h.clock, timeMs, async () => {
    // A lie given first is not remembered against the block.
    for (const [field, breakIt, reason] of lies) {
      assert.deepEqual(await give(n, at, [header], [attackServed(served, field, breakIt)]), refused(reason));
      assert.equal(judged(), 0, reason);
    }
    assert.deepEqual(await give(n, at, [header], [served]), refused('double_spend'));
    assert.deepEqual([judged(), n.calls.ahead.splice(0)], [1, [['spend']]]);
    for (const time of [2, 3]) {
      assert.deepEqual(await give(n, at, [header], [served]), refused('double_spend'));
      assert.equal(judged(), 0, `time ${time}`);
    }
    for (const [field, breakIt, reason] of lies) {
      const lie = attackServed(served, field, breakIt);
      for (const time of [1, 2]) {
        assert.deepEqual(await give(n, at, [header], [lie]), refused(reason));
        assert.equal(judged(), 0, `${reason}, time ${time}`);
      }
      assert.deepEqual(await give(n, at, [header], [served]), refused('double_spend'), `after ${reason}`);
      assert.equal(judged(), 0, `after ${reason}`);
    }
  });
  assert.deepEqual([n.calls, n.node.height], [{ own: [], ahead: [] }, at]);
});

// (A copy with another body is refused for the body, before memory is asked and before it is judged:
// it neither makes nor ends what is remembered of the block.)
test('a block the share DAG refused is refused from memory as it is; under another body, or with shares not its own, it is refused for those with nothing judged and no hash made, whichever came first', async () => {
  const h = chain();
  for (const first of ['another body', 'its own']) {
    const offered = [];
    const { n, given, hashed, truth, header, every } = noWorkSeats({ offered });
    const judged = judges(n);
    const lie = attackServed(truth, 'body', () => h.node.serve(h.heights.claim).body);
    const other = attackServed(truth, 'body', () => h.node.serve(h.heights.spend).body);
    const shares = attackServed(lie, 'shares', (list) => [...list, { header, coinbase: truth.coinbase, template: truth.template }]);
    const lies = [[lie, 'block_template'], [other, 'block_template'], [shares, 'dag_root']];
    const refused = async (when) => {
      hashed();
      for (const time of [1, 2]) {
        for (const [served, why] of lies) assert.deepEqual([await given(served, why), offered, judged()], [[], [], 0], `${why}, ${when}, time ${time}`);
      }
    };
    if (first === 'another body') await refused('before the block');
    assert.deepEqual([await given(), judged()], [[every], 1], first);
    offered.length = 0;
    await refused('after the block');
    hashed();
    assert.deepEqual([await given(), offered, hashed(), judged()], [[], [], [], 0], 'and it stays remembered');
  }
});

test('good blocks taken with a block remembered as refused are undone as when it was judged, and it alone is not judged again', async () => {
  const h = chain();
  const wire = referenceProofWire(h.spend.proof);
  const from = 2;
  const at = h.heights.spend;
  const n = upTo(taker(h.clock, { bad: (proof) => referenceProofWire(proof).equals(wire) }), h, from);
  const before = stateOf(n.node);
  const { work } = n.node;
  const list = h.node.headers(from + 1, h.node.height);
  const blocks = servedOf(h, from + 1);
  const judged = judges(n);
  for (const [did, own] of [[at - from, ['spend']], [at - from - 1, []], [at - from - 1, []]]) {
    assert.deepEqual(await give(n, from, list, blocks), { ok: false, reason: 'spend_proof:refused', height: at });
    assert.deepEqual([judged(), n.calls.own.splice(0)], [did, own]);
    assert.ok(stateOf(n.node).equals(before), 'the state it had');
    assert.deepEqual([n.node.height, n.node.work], [from, work]);
  }
  // The good blocks by themselves are taken.
  const good = await give(n, from, list.slice(0, at - from - 1), blocks.slice(0, at - from - 1));
  assert.deepEqual([good.ok, good.height], [true, at - 1], good.reason);
});

test('the honest block on the same parent as a block remembered as refused, and those after it, are taken with all their work done ahead', async () => {
  const h = chain();
  const at = h.heights.claim - 1;
  const maker = upTo(taker(h.clock), h, at);
  const { header, served } = minedOver(maker.node, (t) => ({ ...t, noteRoot: flipped(t.noteRoot) }));
  const hash = laterHash();
  const n = upTo(taker(h.clock, { shareHash: hash.shareHash }), h, at);
  for (const time of [1, 2]) assert.deepEqual(await give(n, at, [header], [served]), { ok: false, reason: 'block_template', height: at + 1 }, `time ${time}`);
  assert.deepEqual([n.calls.ahead, hash.log.later], [[], []]);
  const blocks = servedOf(h, at + 1);
  const r = await give(n, at, h.node.headers(at + 1, h.node.height), blocks);
  assert.deepEqual([r.ok, r.height], [true, h.node.height], r.reason);
  assert.deepEqual([n.calls, hash.log.later.map((c) => hexes(c.headers))], [{ own: [], ahead: [KINDS] }, [hexes(seatHeaders(blocks))]]);
  assert.ok(stateOf(n.node).equals(stateOf(h.node)));
});

test('an honest block that was given with a part not its own, or did not come, is not refused from memory', async () => {
  const h = chain();
  const i = h.heights.spend - 1;
  const list = h.node.headers(1, h.node.height);
  const blocks = servedOf(h);
  const lie = blocks.map((served, j) => (j === i ? attackServed(served, 'body', (body) => ({ ...body, items: [] })) : served));
  const gone = blocks.map((served, j) => (j === i ? undefined : served));
  for (const [bad, reason] of [[lie, 'block_template'], [gone, 'sync_fetch']]) {
    const n = taker(h.clock);
    const judged = judges(n);
    for (const time of [1, 2]) {
      assert.deepEqual(await give(n, 0, list, bad), { ok: false, reason, height: h.heights.spend });
      // (The blocks before it are judged, and it is not.)
      assert.equal(judged(), i, `${reason}, time ${time}`);
    }
    const r = await give(n, 0, list, blocks);
    assert.deepEqual([r.ok, r.height, judged()], [true, h.node.height, h.node.height], r.reason);
  }
});

// (What a node throws in the middle of a check is no verdict on the block: a file that could not be
// opened, memory that was not there. Nor is a verifier it does not have. The block is remembered,
// for the work ahead it had, and no more.)
test('an honest block refused because something of the node failed while it was judged gets no work ahead again, is judged each time it is given, and is taken once the node can', async () => {
  const h = chain();
  const list = h.node.headers(1, h.node.height);
  const blocks = servedOf(h);
  const [, , lockAt] = blocks.flatMap((served, i) => (served.body.items.length > 0 ? [i + 1] : []));
  const failing = (fail) => {
    const x = { runs: 0, down: true };
    x.verifySpend = (pub, proof) => {
      x.runs += 1;
      return x.down ? fail() : REF.spend(pub, proof);
    };
    return x;
  };
  const thrown = failing(() => { throw new Error('x'); });
  const without = failing(() => ({ ok: false, reason: 'no_verifier' }));
  const cases = [
    { reason: 'malformed:x', at: h.heights.spend, verifiers: { verifySpend: thrown.verifySpend }, first: KINDS, mend: () => { thrown.down = false; }, runs: () => thrown.runs },
    { reason: 'spend_proof:no_verifier', at: h.heights.spend, verifiers: { verifySpend: without.verifySpend }, first: KINDS, mend: () => { without.down = false; }, runs: () => without.runs },
    // (A ledger with no verifier for a lock at all, until it is given one.)
    { reason: 'lock_proof:no_verifier', at: lockAt, verifiers: { verifyLock: undefined }, first: KINDS.filter((kind) => kind !== 'lock'), mend: (n) => { n.node.ledger.verifyLock = REF.lock; } },
  ];
  for (const { reason, at, verifiers, first, mend, runs } of cases) {
    const lists = [];
    const by = async (items) => {
      lists.push(items.map((i) => i.kind));
      return 0;
    };
    const n = taker(h.clock, { by, verifiers: { verifySpend: REF.spend, verifyLock: REF.lock, verifyBatch: REF.batch, verifyClaim: REF.claim, verifyReserve: REF.reserve, ...verifiers } });
    const judged = judges(n);
    for (const time of [1, 2, 3]) {
      assert.deepEqual(await give(n, 0, list, blocks), { ok: false, reason, height: at });
      assert.deepEqual([lists.splice(0), judged()], [time === 1 ? [first] : [], at], `${reason}, time ${time}`);
      if (runs) assert.equal(runs(), time, `${reason}: asked each time`);
    }
    mend(n);
    const r = await give(n, 0, list, blocks);
    assert.deepEqual([r.ok, r.height, judged(), lists], [true, h.node.height, h.node.height, []], r.reason);
  }
});

// (How much work this node has seen is its own affair, and no part of the block.)
test('an honest block come without its proofs, refused before it was judged because the node had seen headers with more work, is not remembered: given again under those headers it has its work done ahead, and is judged and taken', async () => {
  const { node, clock } = devNode();
  const keys = walletKeys();
  const miner = honestNodeMiner({ node, keys, clock });
  miner.mine();
  const seat = honestDagShare({ dag: node.dag, keys, tier: 1, template: { ...node.block(1).template } });
  miner.mine({ seats: [seat] });
  const [header] = node.headers(2, 2);
  const longer = [header, ...headersAbove({ node, keys, clock }, header, 2, PROOF_PRUNE_DEPTH + 1)];
  const hash = laterHash();
  const n = taker(clock, { shareHash: hash.shareHash });
  assert.equal(n.node.syncChain(node.headers(1, 1), () => node.serve(1)).ok, true);
  const judged = judges(n);
  const served = attackServed(node.serve(2), 'body', pruneProofs);
  const checked = n.node.checkHeaders(longer.slice(0, -1), 1);
  assert.equal(checked.ok, true, checked.reason);
  const handle = await ahead(n, checked.run, [served]);
  assert.deepEqual(hash.log.later.splice(0).map((c) => hexes(c.headers)), [hexes([seat.wire.header])]);
  // The longer run's headers come meanwhile, and its blocks do not.
  assert.deepEqual(await give(n, 1, longer, [undefined]), { ok: false, reason: 'sync_fetch', height: 2 });
  assert.deepEqual(n.node.syncChain(checked.run, () => served, { take: 1 }), { ok: false, reason: 'pruned_work_behind', height: 2 });
  handle.drop();
  assert.equal(judged(), 0);
  const r = await give(n, 1, longer, [served]);
  assert.deepEqual([r.ok, r.height, r.pruned, judged(), hash.log.later.map((c) => hexes(c.headers))], [true, 2, 1, 1, [hexes([seat.wire.header])]], r.reason);
});

test('a node that does no work ahead judges a refused block once, and refuses it from memory each time it is given again', async () => {
  const h = chain();
  const at = h.node.height;
  const { timeMs, header, served } = minedWith(h.node, [h.rival]);
  const n = upTo(taker(h.clock, { ahead: false }), h, at);
  const judged = judges(n);
  await atTime(h.clock, timeMs, async () => {
    for (const time of [1, 2, 3]) {
      assert.deepEqual(await give(n, at, [header], [served]), { ok: false, reason: 'double_spend', height: at + 1 });
      assert.equal(judged(), time === 1 ? 1 : 0, `time ${time}`);
    }
  });
  assert.deepEqual([n.calls, n.node.height], [{ own: [], ahead: [] }, at]);
});

// This block as one that comes fresh: its transactions read, and no body.
function freshOf(header, { body, ...parts }) {
  const txs = blockTxs(body, referenceProofFromWire);
  return { header, ...parts, txs };
}

test('a block with junk seats that comes fresh on the tip costs the node\'s own thread one round of hashes, once, and the honest block on the same parent is taken', () => {
  for (const how of [{}, ...REFUSED_BEFORE]) {
    const offered = [];
    const { node, clock, keys, n, hashed, truth, header } = noWorkSeats({ ...how, offered });
    const judged = judges(n);
    const why = how.reason ?? 'seat:share_work';
    const once = () => {
      const { ok, reason } = n.node.acceptBlock(freshOf(header, truth));
      return [ok, reason, judged()];
    };
    assert.deepEqual(once(), [false, why, 1]);
    // (What is refused before its seats are looked at has none hashed.)
    assert.deepEqual(offered.splice(0), how.reason ? [] : [4], why);
    hashed();
    for (const time of [2, 3]) assert.deepEqual([once(), offered, hashed()], [[false, why, 0], [], []], `${why}, time ${time}`);
    const { block } = honestNodeBlock({ node, keys, timeMs: clock.ms, tier: shareTopTier(node.dag.bitsRule(node.tip, clock.ms)) });
    const r = n.node.acceptBlock(block);
    assert.deepEqual([r.ok, n.node.height], [true, 2], r.reason);
  }
});

// --- One seat of a block changed by its giver ----------------------------------------------------

const seatChanged = (k, breakIt) => (served) => attackServed(served, 'seats', (seats) => seats.map((seat, i) => (i === k ? breakIt(seat) : seat)));
const otherCoinbase = (seat) => attackDagWire(seat, 'coinbase', (cb) => attackDagWire(cb, 'commitment', flipped));

test('an honest block given with one of its seats changed has no seat hashed and is not judged, is not remembered, and is then taken as it is with every seat hashed ahead', async () => {
  const { node, clock } = devNode();
  const keys = walletKeys();
  const miner = honestNodeMiner({ node, keys, clock });
  miner.mine();
  miner.mine({ seats: Array.from({ length: 5 }, () => honestDagShare({ dag: node.dag, keys, tier: 1, template: { ...node.block(1).template } })) });
  const truth = node.serve(2);
  const every = hexes(seatHeaders([truth]));
  assert.equal(every.length, 5);
  const cases = [
    [4, otherCoinbase, 'block_parts'], [2, otherCoinbase, 'block_parts'], [0, otherCoinbase, 'block_parts'],
    [4, (seat) => ({ ...seat, more: 1n }), 'block_parts'],
  ];
  for (const [k, breakIt, reason] of cases) {
    const hash = laterHash();
    const n = taker(clock, { shareHash: hash.shareHash });
    assert.equal(n.node.syncChain(node.headers(1, 1), () => node.serve(1)).ok, true);
    const judged = judges(n);
    // The seats hashed ahead for this block, those hashed on the node's thread when it is taken,
    // and how often it was judged.
    const given = async (served) => {
      const checked = n.node.checkHeaders(node.headers(2, 2), 1);
      assert.equal(checked.ok, true, checked.reason);
      hash.log.own.length = 0;
      const handle = await ahead(n, checked.run, [served]);
      const made = hash.log.later.splice(0).flatMap((c) => hexes(c.headers));
      const r = n.node.syncChain(checked.run, () => served);
      handle.drop();
      return { ok: r.ok, reason: r.reason, made, thread: hexes(hash.log.own.splice(0)).filter((x) => !made.includes(x)), judged: judged() };
    };
    const lie = seatChanged(k, breakIt)(truth);
    const what = `seat ${k + 1}, ${reason}`;
    for (const time of [1, 2]) assert.deepEqual(await given(lie), { ok: false, reason, made: [], thread: [], judged: 0 }, `${what}, time ${time}`);
    assert.deepEqual(await given(truth), { ok: true, reason: undefined, made: every, thread: [], judged: 1 }, `${what}, then the block as it is`);
    assert.ok(stateOf(n.node).equals(stateOf(node)));
  }
});

// (The giver mined the block, and changes its last seat so that it is never read as its header's.)
test('a block mined with junk seats and given with its last seat changed has no seat hashed however often it is given; as it is, its seats are hashed ahead once and it is judged once', async () => {
  const offered = [];
  const made = noWorkSeats({ offered });
  const { n, given, hashed, truth, every } = made;
  const judged = judges(n);
  const lie = seatChanged(truth.seats.length - 1, otherCoinbase)(truth);
  hashed();
  assert.deepEqual([await given(lie, 'block_parts'), offered, judged()], [[], [], 0]);
  // (The block's own header is hashed with the first check of it, and none of its seats.)
  assert.deepEqual(hashed().filter((x) => every.includes(x)), []);
  for (const time of [2, 3]) assert.deepEqual([await given(lie, 'block_parts'), offered, hashed(), judged()], [[], [], [], 0], `time ${time}`);
  assert.deepEqual([await given(), offered.splice(0), judged()], [[every], [4], 1], 'the block as it is');
  hashed();
  assert.deepEqual([await given(), offered, hashed(), judged()], [[], [], [], 0], 'the block once more');
  assert.deepEqual([await given(lie, 'block_parts'), offered, hashed(), judged()], [[], [], [], 0], 'the copy after it');
  assert.deepEqual(await strangerSays(made), { ok: false, reason: 'seat:share_work', height: 2 });
});

// What a node that never saw this block (noWorkSeats) says of it.
async function strangerSays({ node, clock, header, truth }) {
  const m = taker(clock);
  const r = m.node.syncChain(node.headers(1, 1), () => node.serve(1));
  assert.equal(r.ok, true, r.reason);
  return give(m, 1, [header], [truth]);
}
// The same block as one that comes fresh: [ok, reason].
function freshly({ n, header }, served) {
  const { ok, reason } = n.node.acceptBlock(freshOf(header, served));
  return [ok, reason];
}

test('a block refused for a junk seat behind honest ones is judged once and then refused from memory; given with any one of its seats changed, before the junk or after it, it is refused for the seat with no hash made and nothing judged', async () => {
  const last = 13;
  for (const first of ['the block', 'the copies']) {
    const offered = [];
    const made = noWorkSeats({ good: 2, offered });
    const { n, given, hashed, truth, every } = made;
    assert.equal(every.length, last + 1);
    const judged = judges(n);
    // (The third seat is the first that shows no work.)
    const copies = async (when) => {
      for (const k of [3, last, 5, 2, 1]) {
        const lie = seatChanged(k, otherCoinbase)(truth);
        for (const time of [1, 2]) {
          assert.deepEqual([await given(lie, 'block_parts'), offered, judged()], [[], [], 0], `seat ${k + 1}, ${when}, in a sync, time ${time}`);
          assert.deepEqual([freshly(made, lie), offered, judged()], [[false, 'block_parts'], [], 0], `seat ${k + 1}, ${when}, fresh, time ${time}`);
        }
      }
    };
    if (first === 'the copies') await copies('before the block');
    assert.deepEqual([await given(), judged()], [[every], 1], first);
    offered.length = 0;
    hashed();
    await copies('after the block');
    assert.deepEqual([await given(), judged()], [[], 0], 'it stays remembered');
    assert.deepEqual([freshly(made, truth), judged()], [[false, 'seat:share_work'], 0], 'fresh too');
    assert.deepEqual([offered, hashed()], [[], []]);
    assert.deepEqual(await strangerSays(made), { ok: false, reason: 'seat:share_work', height: 2 });
  }
});

// (Nothing the header names was refused: anyone can change a seat of any block. The copy costs no
// hash at all, on the node's thread or off it, and its giver is hung up on for it.)
test('a block with junk seats given with a seat before them changed is refused for that seat with no hash made and nothing judged, and is not remembered; the block as it is, is then judged once', async () => {
  for (const [how, k] of [[{}, 0], [{ lead: true, reason: 'seat:share_commitment_seen' }, 1]]) {
    const offered = [];
    const made = noWorkSeats({ ...how, offered });
    const { n, given, hashed, truth, every } = made;
    const judged = judges(n);
    const lie = seatChanged(k, otherCoinbase)(truth);
    const what = `seat ${k + 1}`;
    for (const time of [1, 2, 3]) {
      assert.deepEqual([await given(lie, 'block_parts'), offered, judged()], [[], [], 0], `${what}, time ${time}`);
      // (The first time, the block's header is hashed with the check of it.)
      if (time === 1) assert.deepEqual(hashed().filter((x) => every.includes(x)), [], what);
      else assert.deepEqual(hashed(), [], `${what}, time ${time}`);
    }
    assert.deepEqual([await given(), judged()], [[every], 1], what);
    offered.length = 0;
    hashed();
    assert.deepEqual([await given(), offered, hashed(), judged()], [[], [], [], 0], what);
    assert.deepEqual(await strangerSays(made), { ok: false, reason: how.reason ?? 'seat:share_work', height: 2 });
  }
});

// --- Junk seats beside a seat dated ahead of the clock -------------------------------------------

const LATE = 'seat:share_time_ahead';
// A block (noWorkSeats) given in a sync or fresh, and refused for this: the lists hashed ahead.
async function givenAs(way, made, served, why) {
  if (way === 'in a sync') return made.given(served, why);
  assert.deepEqual(freshly(made, served), [false, why]);
  return [];
}

test('a block whose first seat is dated ahead of the clock, with junk seats after it, is judged once until that time, and each giving after the first costs no hash; when the time has come it is refused for the junk, and remembered for that', async () => {
  const h = chain();
  const copies = [
    ['as it is', (truth) => truth],
  ];
  // (Its body is held to its header like any block's, before its time too: the time may come
  // while the block is judged. A copy with another body is refused for that, at no hash.)
  const otherBody = (truth) => attackServed(truth, 'body', () => h.node.serve(h.heights.claim).body);
  for (const ways of [['in a sync', 'fresh'], ['fresh', 'in a sync']]) {
    for (const [what, copy] of copies) {
      const offered = [];
      const made = noWorkSeats({ late: 'first', reason: LATE, offered });
      const { n, clock, come, hashed, truth, every } = made;
      const judged = judges(n);
      const served = copy(truth);
      // (A seat that is not whole is not the header's, whenever it is given: no hash, not judged.)
      const changed = seatChanged(truth.seats.length - 1, otherCoinbase)(truth);
      const refused = async (when) => {
        for (const way of ways) assert.deepEqual([await givenAs(way, made, changed, 'block_parts'), offered, judged()], [[], [], 0], `its last seat changed, ${way}, ${when}`);
        for (const way of ways) assert.deepEqual([await givenAs(way, made, otherBody(truth), 'block_template'), offered, judged()], [[], [], 0], `another body, ${way}, ${when}`);
      };
      await refused('first');
      assert.deepEqual([await givenAs(ways[0], made, served, LATE), offered.splice(0), judged()], [[], [3], 1], `${what}, ${ways[0]}`);
      hashed();
      for (const [i, way] of [...ways, ...ways].entries()) {
        for (const again of [served, truth]) assert.deepEqual([await givenAs(way, made, again, LATE), offered, hashed(), judged()], [[], [], [], 0], `${what}, ${way}, time ${i + 2}`);
      }
      await refused('while it is remembered');
      // Its time has come.
      clock.ms = come;
      await refused('when its time has come');
      const did = await givenAs(ways[0], made, truth, 'seat:share_work');
      assert.deepEqual([did, judged()], [ways[0] === 'fresh' ? [] : [every], 1], `${what}, ${ways[0]}, its time has come`);
      offered.length = 0;
      hashed();
      for (const way of ways) assert.deepEqual([await givenAs(way, made, truth, 'seat:share_work'), offered, hashed(), judged()], [[], [], [], 0], `${what}, ${way}, remembered for the junk`);
      assert.equal(n.node.height, 1);
    }
  }
});

// (However far ahead the date is, the same holds.)
test('a block with junk seats and its last seat dated ahead of the clock is judged once, and each giving after the first costs no hash', async () => {
  for (const ways of [['in a sync', 'fresh'], ['fresh', 'in a sync']]) {
    const offered = [];
    const made = noWorkSeats({ late: 'last', offered });
    const judged = judges(made.n);
    await givenAs(ways[0], made, made.truth, 'seat:share_work');
    assert.deepEqual([offered.splice(0), judged()], [[4], 1], ways[0]);
    made.hashed();
    for (const way of [...ways, ...ways]) assert.deepEqual([await givenAs(way, made, made.truth, 'seat:share_work'), offered, made.hashed(), judged()], [[], [], [], 0], `${ways[0]}, then ${way}`);
  }
});

test('a copy with a part that is not its own does not end what is remembered of a block with a seat dated ahead of the clock: the block given again after it costs no hash', async () => {
  for (const way of ['in a sync', 'fresh']) {
    const offered = [];
    const made = noWorkSeats({ late: 'first', reason: LATE, offered });
    const { n, hashed, truth, header } = made;
    const judged = judges(n);
    await givenAs(way, made, truth, LATE);
    assert.deepEqual([offered.splice(0), judged()], [[3], 1], way);
    hashed();
    const lie = attackServed(truth, 'shares', (shares) => [...shares, { header, coinbase: truth.coinbase, template: truth.template }]);
    for (const time of [1, 2]) {
      assert.deepEqual([await givenAs(way, made, lie, 'dag_root'), offered, judged()], [[], [], 0], `${way}, the copy, time ${time}`);
      assert.deepEqual([await givenAs(way, made, truth, LATE), offered, hashed(), judged()], [[], [], [], 0], `${way}, the block, time ${time}`);
    }
  }
});

// --- A block refused before its seats, or for one of them, given with a later seat changed ------

const WAYS = ['in a sync', 'in a sync with no work done ahead', 'fresh'];
// This block given to a node on its tip in one of these ways: [ok, reason].
async function byWay(way, n, header, served) {
  let r;
  if (way === 'fresh') r = n.node.acceptBlock(freshOf(header, served));
  else if (way === 'in a sync') r = await give(n, n.node.height, [header], [served]);
  else {
    const checked = n.node.checkHeaders([header], n.node.height);
    assert.equal(checked.ok, true, checked.reason);
    r = n.node.syncChain(checked.run, () => served);
  }
  return [r.ok, r.reason];
}
// The same with what it cost: the seats handed over ahead, the rounds offered on the node's
// thread, the hashes asked for one at a time but for the block's own header's, how often it judged.
function costOf({ n, hashed, handed }, offered) {
  const judged = judges(n);
  // (What the node hashed while it was set up is no cost of a block given to it: the header of
  // the first block it took, and that block's seat where it has one. noWorkSeats.)
  hashed();
  handed();
  return async (way, header, served) => {
    const said = await byWay(way, n, header, served);
    const own = header.toString('hex');
    return [said, handed(), offered.splice(0), hashed().filter((x) => x !== own), judged()];
  };
}
// The honest block on the same parent (which seats a share), as a peer serves it.
function honestBeside({ node, keys, clock }) {
  const seat = honestDagShare({ dag: node.dag, keys, tier: 1, template: { ...node.block(1).template } });
  const { block } = honestNodeBlock({ node, keys, seats: [seat], timeMs: clock.ms, tier: shareTopTier(node.dag.bitsRule(node.tip, clock.ms)) });
  assert.equal(block.seats.length, 1);
  return { header: block.header, served: { coinbase: block.coinbase, template: block.template, shares: block.shares, seats: block.seats, next: block.next, body: blockBody(block.txs, referenceProofWire) } };
}
async function honestTaken(made, way) {
  const { header, served } = honestBeside(made);
  assert.deepEqual(await byWay(way, made.n, header, served), [true, undefined], way);
  assert.deepEqual([made.n.node.height, made.n.node.tip.id], [2, headerId(header)]);
}

// (Its own coinbase has the commitment of a share it commits: refused at that share.)
const REFUSED_AT_SHARE = { rides: true, own: ({ block, opts }) => ({ ...block, ...mineAgain(opts, block.template, 'commitment', opts.node.serve(1).seats[0].coinbase.commitment) }), reason: 'share_commitment_seen' };

test('a mined block refused before its seats are looked at, given with a seat changed again and again, costs no hash and is not judged; as it is, it is judged once, and then refused from memory for the reason a node that never saw it gives', async () => {
  for (const how of [...REFUSED_BEFORE, REFUSED_AT_SHARE]) {
    for (const first of WAYS) {
      const offered = [];
      const made = noWorkSeats({ ...how, offered });
      const { truth, header, every } = made;
      const cost = costOf(made, offered);
      const what = `${how.reason}, first ${first}`;
      const lie = seatChanged(truth.seats.length - 1, otherCoinbase)(truth);
      const no = [false, how.reason];
      const copies = async (when) => {
        for (const served of [lie, lie, seatChanged(0, otherCoinbase)(truth)]) {
          for (const way of [first, ...WAYS]) assert.deepEqual(await cost(way, header, served), [[false, 'block_parts'], [], [], [], 0], `${what}, a copy ${when}, ${way}`);
        }
      };
      await copies('before the block');
      assert.deepEqual(await cost(first, header, truth), [no, first === 'in a sync' ? [every] : [], [], [], 1], what);
      for (const way of WAYS) assert.deepEqual(await cost(way, header, truth), [no, [], [], [], 0], `${what}, then ${way}`);
      await copies('after the block');
      for (const way of WAYS) assert.deepEqual(await cost(way, header, truth), [no, [], [], [], 0], `${what}, after the copies, ${way}`);
      assert.deepEqual(await strangerSays(made), { ok: false, reason: how.reason, height: 2 }, what);
      await honestTaken(made, first);
    }
  }
});

test('a mined block refused for one of its seats is refused from memory as it is, and under any copy with a seat changed for that seat, with no hash made and nothing judged, whichever came first', async () => {
  // Each: the block, its seat that is refused, and how many of the first four are offered.
  const cases = [[{}, 0, 4], [{ swapped: true, reason: 'seat_order' }, 1, 4], [{ stale: true, reason: 'seat_stale' }, 0, 3]];
  for (const [how, at, round] of cases) {
    for (const first of WAYS) {
      for (const changed of [false, true]) {
        const offered = [];
        const made = noWorkSeats({ ...how, offered });
        const { truth, header, every } = made;
        const cost = costOf(made, offered);
        const no = [false, how.reason ?? 'seat:share_work'];
        const what = `${no[1]}, first ${first}, ${changed ? 'its copies before it' : 'as it is'}`;
        const last = truth.seats.length - 1;
        const lie = seatChanged(last, otherCoinbase)(truth);
        const copies = async (when) => {
          for (const served of [lie, seatChanged(at + 1, otherCoinbase)(truth)]) {
            for (const way of [first, ...WAYS]) assert.deepEqual(await cost(way, header, served), [[false, 'block_parts'], [], [], [], 0], `${what}, a copy ${when}, ${way}`);
          }
        };
        if (changed) await copies('before the block');
        const [said, ahead1, rounds, , judged] = await cost(first, header, truth);
        assert.deepEqual([said, ahead1, rounds, judged], [no, first === 'in a sync' ? [every] : [], [round], 1], what);
        await copies('after the block');
        for (const way of WAYS) assert.deepEqual(await cost(way, header, truth), [no, [], [], [], 0], `${what}, then ${way}`);
        assert.deepEqual(await strangerSays(made), { ok: false, reason: no[1], height: 2 }, what);
        await honestTaken(made, first);
      }
    }
  }
});

test('an honest block given with a seat list its template does not name is refused for the list with no hash made and nothing judged, however often it is given, and is then taken as it is', async () => {
  for (const how of [{ late: 'first', reason: LATE }, {}]) {
    for (const way of WAYS) {
      const offered = [];
      const made = noWorkSeats({ ...how, offered });
      const { header, served } = honestBeside(made);
      const cost = costOf(made, offered);
      const { seats } = made.truth;
      // Each: the list given, and what it is refused for.
      const lists = [
        [seats, 'seat_root'],
        [seats.slice(0, 4), 'seat_root'],
        [[...served.seats, ...seats], 'seat_root'],
        [[], 'seat_root'],
        [new Array(MAX_BLOCK_SHARES + 1).fill(seats[0]), 'seat_count'],
        [[attackDagWire(seats[0], 'header', (b) => b.subarray(1)), ...seats.slice(1)], 'malformed:qr_header_len'],
      ];
      for (const [list, reason] of lists) {
        const lie = attackServed(served, 'seats', () => list);
        for (const time of [1, 2, 3]) assert.deepEqual(await cost(way, header, lie), [[false, reason], [], [], [], 0], `${reason}, ${way}, time ${time}`);
      }
      const [said, , , , judged] = await cost(way, header, served);
      assert.deepEqual([said, judged, made.n.node.tip.id], [[true, undefined], 1, headerId(header)], way);
    }
  }
});

// (Seats before the refusal, and whatever is not the header's: only a verdict on what the header
// names may be kept.)
test('an honest block whose bad copies came first, with a seat, a share or a part of its own changed, or its seats another block\'s or in another order, is judged and taken by every way, on the tip and with the state of a node that saw none of them', async () => {
  const { node, clock } = devNode();
  const keys = walletKeys();
  const miner = honestNodeMiner({ node, keys, clock });
  miner.mine();
  for (const height of [1, 2]) miner.mine({ seats: Array.from({ length: 3 }, () => honestDagShare({ dag: node.dag, keys, tier: 1, template: { ...node.block(height).template } })) });
  const [header] = node.headers(3, 3);
  const truth = node.serve(3);
  assert.deepEqual([truth.shares.length, truth.seats.length], [3, 3]);
  const every = hexes(seatHeaders([truth]));
  const copies = [
    ['its second seat changed', seatChanged(1, otherCoinbase), 'block_parts'],
    ['a part more in its last seat', seatChanged(2, (seat) => ({ ...seat, more: 1n })), 'block_parts'],
    ['a share changed', (served) => attackServed(served, 'shares', ([one, ...rest]) => [otherCoinbase(one), ...rest]), 'share_coinbase'],
    ['a share left out', (served) => attackServed(served, 'shares', (shares) => shares.slice(1)), 'dag_root'],
    ['another coinbase', (served) => attackServed(served, 'coinbase.commitment', flipped), 'share_coinbase'],
    ['another template', (served) => attackServed(served, 'template.noteRoot', flipped), 'share_coinbase'],
    ['the seats of another block', (served) => attackServed(served, 'seats', () => node.serve(2).seats), 'seat_root'],
    ['its seats in another order', (served) => attackServed(served, 'seats', (seats) => [...seats].reverse()), 'seat_root'],
  ];
  const opened = () => {
    const hash = laterHash();
    const n = taker(clock, { shareHash: hash.shareHash });
    const r = n.node.syncChain(node.headers(1, 2), (height) => node.serve(height));
    assert.equal(r.ok, true, r.reason);
    hash.log.own.length = 0;
    return { n, hash, judged: judges(n) };
  };
  const taken = async ({ n, hash, judged }, way, what) => {
    judged();
    hash.log.own.length = 0;
    hash.log.later.length = 0;
    assert.deepEqual(await byWay(way, n, header, truth), [true, undefined], what);
    assert.equal(judged(), 1, what);
    // (Its work ahead is not given up either: no seat of it is hashed on the thread.)
    const made = hash.log.later.flatMap((c) => hexes(c.headers));
    if (way === 'in a sync') assert.deepEqual(hexes(hash.log.own).filter((x) => every.includes(x) && !made.includes(x)), [], what);
    assert.deepEqual(n.node.tip.id, node.tip.id, what);
    assert.ok(stateOf(n.node).equals(stateOf(node)), what);
  };
  for (const then of WAYS) {
    await taken(opened(), then, `no copy, ${then}`);
    for (const before of WAYS) {
      // One bad copy, twice.
      for (const [name, bend, reason] of copies) {
        const x = opened();
        const what = `${name}, ${before}, then ${then}`;
        for (const time of [1, 2]) assert.deepEqual(await byWay(before, x.n, header, bend(truth)), [false, reason], `${what}, time ${time}`);
        await taken(x, then, what);
      }
      // All of them, one after another: each is answered as a node that saw none of the others does.
      for (const list of [copies, [...copies].reverse()]) {
        const x = opened();
        for (const [name, bend, reason] of list) assert.deepEqual(await byWay(before, x.n, header, bend(truth)), [false, reason], `after others: ${name}, ${before}`);
        await taken(x, then, `all, ${before}, then ${then}`);
      }
    }
  }
});

test('a mined block refused before its seats, given with a share that is not its own, is refused for the share each time, with no hash made and nothing judged; it is judged and remembered once its own parts and shares are given', async () => {
  const how = REFUSED_BEFORE.find(({ reason }) => reason === 'share_tier');
  for (const way of WAYS) {
    const offered = [];
    const made = noWorkSeats({ ...how, offered });
    const { truth, header } = made;
    const cost = costOf(made, offered);
    const no = [false, how.reason];
    const lie = attackServed(truth, 'shares', (shares) => [...shares, { header, coinbase: truth.coinbase, template: truth.template }]);
    for (const time of [1, 2]) assert.deepEqual(await cost(way, header, lie), [[false, 'dag_root'], [], [], [], 0], `${way}, time ${time}`);
    assert.equal((await cost(way, header, truth)).at(-1), 1, way);
    assert.deepEqual(await cost(way, header, truth), [no, [], [], [], 0], way);
    assert.deepEqual(await cost(way, header, lie), [[false, 'dag_root'], [], [], [], 0], way);
    await honestTaken(made, way);
  }
});

// --- A block whose template counts more bytes than a fresh block may -----------------------------

// (Such a template is never read as its header's: underHeader, `block_bytes`. The block is refused for
// that before it is judged, and there is nothing to remember.)
test('a block mined over a template that counts more bytes than a fresh block may has nothing done ahead and is refused for its bytes, not judged, each time it is given, in a sync and fresh', async () => {
  const over = BigInt(MAX_FRESH_BLOCK_BYTES) + 1n;
  const h = chain();
  const at = h.node.height;
  const { timeMs, header, served } = minedOver(h.node, (t) => ({ ...t, bytes: over }));
  assert.equal(h.node.templateFault(header, served.coinbase, served.template), 'block_bytes');
  const n = upTo(taker(h.clock), h, at);
  const judged = judges(n);
  await atTime(h.clock, timeMs, async () => {
    for (const time of [1, 2]) {
      assert.deepEqual(await give(n, at, [header], [served]), { ok: false, reason: 'block_bytes', height: at + 1 });
      assert.equal(judged(), 0, `in a sync, time ${time}`);
      const { ok, reason } = n.node.acceptBlock(freshOf(header, served));
      assert.deepEqual([ok, reason, judged()], [false, 'block_bytes', 0], `fresh, time ${time}`);
    }
  });
  assert.deepEqual([n.calls, n.node.height], [{ own: [], ahead: [] }, at]);

  // With junk seats: none is hashed ahead or on the node's thread, and the block is not judged.
  const own = ({ block, opts }) => ({ ...block, ...honestDagShare({ dag: opts.node.dag, keys: opts.keys, tier: opts.tier, timeMs: opts.timeMs, template: { ...block.template, bytes: over }, asBlock: true }).wire });
  const offered = [];
  const junk = noWorkSeats({ own, offered });
  const times = judges(junk.n);
  for (const time of [1, 2]) assert.deepEqual([await junk.given(undefined, 'block_bytes'), offered, times()], [[], [], 0], `junk seats, time ${time}`);
});

// (Whole, its proof is what it is refused for; without its proofs, its template.) A node that
// remembers one form answers the other as a node with no memory does: it judges it.
test('a block that would be refused for one thing whole and for another without its proofs is answered from memory only in the form it was refused in', async () => {
  const h = chain();
  const at = h.heights.spend - 1;
  const wire = referenceProofWire(h.spend.proof);
  const bad = (proof) => referenceProofWire(proof).equals(wire);
  const maker = upTo(taker(h.clock), h, at);
  const { header, served } = minedWith(maker.node, [h.spend]);
  const bare = attackServed(served, 'body', pruneProofs);
  const clock = { ms: h.clock.ms };
  const list = [header, ...headersAbove({ node: maker.node, keys: walletKeys(), clock }, header, at + 1)];
  const reasonOf = (given) => (given === served ? 'spend_proof:refused' : 'block_template');
  await atTime(h.clock, clock.ms, async () => {
    // Whole first: the whole block is judged once; the bare one each time it comes.
    {
      const n = upTo(taker(h.clock, { bad }), h, at);
      const judged = judges(n);
      for (const [given, did] of [[served, 1], [bare, 1], [served, 0], [bare, 1], [served, 0]]) {
        assert.deepEqual(await give(n, at, list, [given]), { ok: false, reason: reasonOf(given), height: at + 1 });
        assert.equal(judged(), did, `whole first, ${reasonOf(given)}`);
      }
    }
    // Bare first: each form still gets its own reason, never the other's.
    {
      const n = upTo(taker(h.clock, { bad }), h, at);
      for (const given of [bare, served, bare, served]) {
        assert.deepEqual(await give(n, at, list, [given]), { ok: false, reason: reasonOf(given), height: at + 1 });
      }
    }
  });
});

// A chain whose block at height `at` holds two Reserve transactions, a vote and a stake claim,
// each of a lock of its own. Before it: three claims in one block, and the lock transaction.
let reserveMade = null;
function reserveChain() {
  if (reserveMade) return reserveMade;
  const a = devNode();
  const { node } = a;
  const { ledger } = node;
  const alice = walletKeys();
  const miner = honestNodeMiner({ node, keys: alice, clock: a.clock });
  const send = (...txs) => {
    for (const tx of txs) assert.deepEqual(node.submitTx(tx), { ok: true });
    const mined = miner.mineHeld({ limit: ledger.blockBytesLimit() });
    assert.equal(mined.txs.length, txs.length);
    const at = node.height;
    miner.settle();
    return { mined, at };
  };
  while (miner.credits.length < 24) miner.mine();
  miner.settle();
  const { d, addr } = alice.address(0);
  const claims = Array.from({ length: 3 }, () => honestQClaim({ ledger, shares: miner.credits.splice(0, 8), addr, fee: 1n }));
  const claimed = send(...claims.map((c) => c.tx));
  const coins = claims.map((c) => ({ keys: alice, note: { ...c.note, d }, index: miner.placed(claimed.mined, c.tx).positions[0] }));
  const owner = alice.address(5);
  const built = honestQLockTx({ ledger, inputs: coins.slice(0, 2), locks: 2, unit: 0, owner: owner.addr, changeAddr: alice.address(6).addr, fee: 100n });
  const locked = send(built.tx);
  const held = honestLockStates({ built, positions: miner.placed(locked.mined, built.tx).lockPositions, terms: locked.mined.r.lockTerms, keys: alice, d: owner.d });
  // Until the first period the locks are held for has ended.
  while ((ledger.lastEndedPeriod(0) ?? -1n) < held[1].lock.next) miner.mine();
  const vote = honestQReserve({ ledger, mode: 'vote', choice: 'up', lock: held[0], input: coins[2], addr: alice.address(7).addr, fee: 100n });
  const claim = honestQReserve({ ledger, mode: 'claim', lock: held[1], addr: alice.address(8).addr, fee: 100n });
  assert.ok(claim.mint > 0n);
  const { at } = send(vote.tx, claim.tx);
  assert.deepEqual(blockTxs(node.serve(at).body, referenceProofFromWire).map((tx) => tx.mode).sort(), ['claim', 'vote']);
  reserveMade = { ...a, at };
  return reserveMade;
}
const BEFORE_RESERVE = ['claim', 'claim', 'claim', 'lock'];
const RESERVE = ['reserve', 'reserve'];
// A node that has taken every block before the one with the Reserve transactions.
function atReserve(h, opts) {
  const n = taker(h.clock, opts);
  const run = headers(n, h);
  assert.equal(take(n, h, run, { take: h.at - 1 }).ok, true);
  assert.deepEqual(n.calls.own.splice(0), BEFORE_RESERVE);
  return { n, run };
}

// (A Reserve proof is checked ahead like any other.)
test('the Reserve proofs of served blocks are checked ahead with what the chain mints for them, and the sync that takes the block runs no verifier for them', async () => {
  const h = reserveChain();
  const plain = atReserve(h, { ahead: false });
  assert.equal(take(plain.n, h, plain.run, { skip: h.at - 1 }).ok, true);
  assert.deepEqual(plain.n.calls.own, RESERVE);

  const { n, run } = atReserve(h);
  const handle = await ahead(n, run, servedOf(h, h.at), h.at - 1);
  assert.equal(handle.made, 2);
  assert.deepEqual(n.calls, { own: [], ahead: [RESERVE] });
  assert.equal(take(n, h, run, { skip: h.at - 1 }).ok, true);
  assert.deepEqual(n.calls.own, [], 'the block was taken with no run of the verifier');
  assert.ok(stateOf(n.node).equals(stateOf(plain.n.node)) && stateOf(n.node).equals(stateOf(h.node)), 'the same state');
  handle.drop();

  // Handed over with the blocks before it, from the first: as the ledger stands then the chain
  // would take neither action, so neither proof is checked ahead, and the verifier judges both.
  const m = taker(h.clock);
  const mRun = headers(m, h);
  const early = await ahead(m, mRun, servedOf(h));
  assert.equal(early.made, 4);
  assert.deepEqual(m.calls.ahead, [BEFORE_RESERVE]);
  assert.equal(take(m, h, mRun).ok, true);
  assert.deepEqual(m.calls.own, RESERVE);
  early.drop();
});

// (No chain gives this: what is minted for one transaction is the same whenever the chain would
// take it. The rule that says it is stood in while the work is handed over.)
test('a verdict made ahead for a Reserve proof serves only the public inputs it was made for: where the chain mints something else the verifier runs, and what it refuses is refused', async () => {
  const h = reserveChain();
  const isReserve = (proof) => Object.hasOwn(proof, REFERENCE_RESERVE_VERIFIER_ID);
  for (const bad of [() => false, isReserve]) {
    // (The check ahead says every proof verified, whatever it was given.)
    const lists = [];
    const by = async (items) => {
      lists.push(items);
      return items.length;
    };
    const { n, run } = atReserve(h, { by, bad });
    const { ledger } = n.node;
    const right = blockTxs(h.node.serve(h.at).body, referenceProofFromWire).map((tx) => ledger.proofCheck(tx).pub.mint);
    const rule = ledger.reserveMint;
    ledger.reserveMint = (...args) => {
      const minted = rule.apply(ledger, args);
      return minted.reason ? minted : { ...minted, mint: minted.mint + 1n };
    };
    const handle = await ahead(n, run, servedOf(h, h.at), h.at - 1);
    delete ledger.reserveMint;
    assert.equal(ledger.reserveMint, rule);
    assert.deepEqual(lists.map((items) => items.map((i) => [i.kind, i.pub.mint])), [right.map((mint) => ['reserve', mint + 1n])]);
    assert.equal(handle.made, 2, 'two verdicts wait');
    const r = take(n, h, run, { skip: h.at - 1 });
    if (bad === isReserve) {
      assert.deepEqual(r, { ok: false, reason: 'reserve_proof:refused', height: h.at });
      assert.deepEqual(n.calls.own, ['reserve']);
    } else {
      assert.equal(r.ok, true, r.reason);
      assert.deepEqual(n.calls.own, RESERVE, 'each by the verifier itself');
    }
    handle.drop();
  }
});
