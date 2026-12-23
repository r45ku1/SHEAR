// Every part of a block is held to its header before it is judged, on the tip and in a sync.
// A part that is not the header's is refused for that alone, with no proof
// checked, no seat hashed and the same answer from every node (the peers' side of this is in
// qr_peer_proofs_ahead.test.js). And no honest block of any shape is refused for it, by any way it
// may come.
import test from 'node:test';
import assert from 'node:assert/strict';
import { rmSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';

import { REPLACE_MIN_RAISE_RHO } from './qr/params.js';
import { headerId, blockBody, blockTxs, decodeHeader, pruneProofs, PROOF_PRUNE_DEPTH } from './qr/block.js';
import { HASH_AHEAD_LATER, HASH_AHEAD_DROP } from './qr/ledger.js';
import { POOL_FEE_RATES_BPS, shareTopTier, shareFloorTier } from './qr/share_dag.js';
import { DiskStore } from './qr/store.js';
import { encodeState } from './qr/state_codec.js';
import {
  devNode, devShareHash, walletKeys, honestNodeBlock, honestNodeMiner, honestDagShare, honestQClaim, honestQTx, honestQLockTx, honestLockStates, honestQReserve, honestQBatch,
  attackServed, attackDagWire,
  referenceProofWire, referenceProofFromWire, referenceVerifySpend, referenceVerifyLock, referenceVerifyBatch, referenceVerifyClaim, referenceVerifyReserve,
} from './qr/dev_kit.js';

// This file's own folder, never a system temp folder; removed at the end.
const WORK = join(process.env.QUILL_WORK_DIR ?? dirname(fileURLToPath(import.meta.url)), `.qr-store-unit-held-${process.pid}`);
test.after(() => rmSync(WORK, { recursive: true, force: true }));

const REF = { spend: referenceVerifySpend, lock: referenceVerifyLock, batch: referenceVerifyBatch, claim: referenceVerifyClaim, reserve: referenceVerifyReserve };
const stateOf = (node) => encodeState(node.dumpState());
const hexOf = (b) => b.toString('hex');
const flipped = (b) => {
  const c = Buffer.from(b);
  c[c.length - 1] ^= 1;
  return c;
};
const inOrder = (wires) => [...wires].sort((a, b) => Buffer.compare(headerId(a.header), headerId(b.header)));
// A mined block as a peer serves it for a sync, and such a block as one that comes fresh.
const servedOf = (block) => ({ coinbase: block.coinbase, template: block.template, shares: block.shares, seats: block.seats, next: block.next, body: blockBody(block.txs, referenceProofWire) });
function freshOf(header, { body, coinbase, template, shares, seats, next }) {
  const txs = blockTxs(body, referenceProofFromWire);
  return { header, coinbase, template, shares, seats, next, txs };
}

// A node on this clock that counts what a block costs it: the runs of its verifiers, the headers
// hashed on its thread, the proofs and the hashes made ahead, how often it judged a block.
function counting(clock, more = {}) {
  const n = { runs: [], hashed: [], proofs: [], hashes: [], judged: 0 };
  const counted = (kind) => (pub, proof) => {
    n.runs.push(kind);
    return REF[kind](pub, proof);
  };
  const shareHash = (header) => {
    n.hashed.push(hexOf(header));
    return devShareHash(header);
  };
  for (const mark of Object.getOwnPropertySymbols(devShareHash)) Object.defineProperty(shareHash, mark, { value: devShareHash[mark] });
  Object.defineProperty(shareHash, HASH_AHEAD_LATER, {
    value: (list) => {
      n.hashes.push(...list.map(hexOf));
      return Object.assign(Promise.resolve(list.length), { stop: () => {} });
    },
  });
  Object.defineProperty(shareHash, HASH_AHEAD_DROP, { value: () => 0 });
  const proofsAhead = async (items) => {
    n.proofs.push(...items.map((i) => i.kind));
    return items.length;
  };
  n.node = devNode({
    clock, shareHash, proofsAhead,
    verifiers: { verifySpend: counted('spend'), verifyLock: counted('lock'), verifyBatch: counted('batch'), verifyClaim: counted('claim'), verifyReserve: counted('reserve') },
    ...more,
  }).node;
  const { payout } = n.node;
  const applyBlock = payout.applyBlock.bind(payout);
  payout.applyBlock = (...args) => {
    n.judged += 1;
    return applyBlock(...args);
  };
  return n;
}
// What it was asked since this was last read. (The header of the block that came, hashed with the
// check of the header before anything of the block is read, is left out: it is no part of the body.)
function did(n, header) {
  const own = header === undefined ? null : hexOf(header);
  const cost = { runs: n.runs.splice(0), hashed: n.hashed.splice(0).filter((x) => x !== own), proofs: n.proofs.splice(0), hashes: n.hashes.splice(0), judged: n.judged };
  n.judged = 0;
  return cost;
}
const NOTHING = { runs: [], hashed: [], proofs: [], hashes: [], judged: 0 };

// The two ways a block on a node's tip comes: { ok, reason }.
const WAYS = {
  fresh: async (n, header, served) => {
    let block;
    try {
      block = freshOf(header, served);
    } catch (e) {
      // (What no body can be read from never comes to the node as a block.)
      return { ok: false, reason: `malformed:${e.message}` };
    }
    const { ok, reason } = n.node.acceptBlock(block);
    return { ok, reason };
  },
  'in a sync': async (n, header, served) => {
    const checked = n.node.checkHeaders([header], n.node.height);
    assert.equal(checked.ok, true, checked.reason);
    const handle = n.node.workAhead(checked.run, 0, [served]);
    await handle.ready;
    const { ok, reason } = n.node.syncChain(checked.run, () => served);
    handle.drop();
    return { ok, reason };
  },
};

// An honest chain, and the honest next block on it, mined and not given to the maker: it holds one
// send and seats one share. held: another send, in no block; richer: one that takes its place in a
// mempool; stray: another honest share on the tip, seated by no block; claims: a block of claims.
let made = null;
function world() {
  if (made) return made;
  const { node, clock } = devNode();
  const [alice, bob] = [walletKeys(), walletKeys()];
  const { ledger } = node;
  const miner = honestNodeMiner({ node, keys: alice, clock });
  while (miner.credits.length < 2) miner.mine();
  miner.settle();
  const { d, addr } = alice.address(0);
  const claims = miner.credits.splice(0, 2).map((share) => honestQClaim({ ledger, shares: [share], addr, fee: 1n }));
  for (const c of claims) assert.deepEqual(node.submitTx(c.tx), { ok: true });
  const mined = miner.mineHeld({ limit: ledger.blockBytesLimit() });
  const claimed = node.height;
  miner.settle();
  const coins = claims.map((c) => ({ keys: alice, note: { ...c.note, d }, index: miner.placed(mined, c.tx).positions[0] }));
  const pay = (coin, fee) => honestQTx({ ledger, inputs: [coin], fee, outputs: [{ addr: bob.address(1).addr, value: 1_000n }, { addr: alice.address(2).addr, value: coin.note.value - 1_000n - fee }] }).tx;
  assert.deepEqual(node.submitTx(pay(coins[0], 100n)), { ok: true });
  assert.equal(miner.mine({ limit: ledger.blockBytesLimit() }).next.length, 1);
  const base = node.height;
  const share = () => honestDagShare({ dag: node.dag, keys: bob, tier: 1, template: { ...node.block(base).template } });
  const timeMs = node.tip.timeMs + 90_000n;
  clock.ms = timeMs;
  const { block } = honestNodeBlock({ node, keys: alice, seats: [share()], timeMs, tier: shareTopTier(node.dag.bitsRule(node.tip, timeMs)), limit: ledger.blockBytesLimit() });
  assert.deepEqual([block.txs.length, block.seats.length, block.shares.length], [1, 1, 0]);
  made = { node, clock, base, block, header: block.header, held: pay(coins[1], 100n), richer: pay(coins[1], 100n + REPLACE_MIN_RAISE_RHO), stray: share().wire, claims: node.serve(claimed) };
  return made;
}
// A counting node with the chain of that world.
function level(w) {
  const n = counting(w.clock);
  const r = n.node.syncChain(w.node.headers(1, w.base), (height) => w.node.serve(height));
  assert.equal(r.ok, true, r.reason);
  did(n);
  return n;
}
async function thenTaken(n, w, way, what) {
  assert.deepEqual(await WAYS[way](n, w.header, servedOf(w.block)), { ok: true, reason: undefined }, `${what}: the block as it is`);
  assert.deepEqual([n.node.height, n.node.tip.id], [w.base + 1, headerId(w.header)], what);
}

// ---- The same answer from every node ----

test('a body that is not the one the header names is refused for that alone: no proof check, and the same answer from every node, fresh and in a sync', async () => {
  const w = world();
  const knows = {
    'never saw it': () => {},
    // (As a node checks a stem: every proof anew, no verdict kept, and nothing of it taken into
    // the mempool.)
    'checked it as a stem': (n) => assert.equal(n.node.verifyAnew(() => n.node.mempool.checkOffered(w.held), false).ok, true),
    'holds it in its mempool': (n) => assert.deepEqual(n.node.submitTx(w.held), { ok: true }),
    'held it once, and kept its verdict': (n) => {
      assert.deepEqual(n.node.submitTx(w.held), { ok: true });
      assert.deepEqual(n.node.submitTx(w.richer), { ok: true });
      assert.deepEqual(n.node.mempool.entries.map((e) => e.tx), [w.richer]);
    },
  };
  const told = servedOf(attackDagWire(w.block, 'txs', () => [w.held]));
  for (const way of Object.keys(WAYS)) {
    const seen = [];
    for (const [what, know] of Object.entries(knows)) {
      const n = level(w);
      know(n);
      did(n);
      const answers = [];
      for (const time of [1, 2]) answers.push([await WAYS[way](n, w.header, told), did(n, w.header).runs, time]);
      seen.push([what, answers]);
      await thenTaken(n, w, way, `${way}, ${what}`);
    }
    const [[, stranger]] = seen;
    assert.deepEqual(stranger, [1, 2].map((time) => [{ ok: false, reason: 'block_template' }, [], time]), way);
    for (const [what, answers] of seen) assert.deepEqual(answers, stranger, `${way}, a node that ${what}`);
  }
});

test('shares or seats that are not the ones the header names are refused for that alone: no hash of them, and the same answer from every node, fresh and in a sync', async () => {
  const w = world();
  const knows = {
    'never saw it': () => {},
    'checked it as a stem': (n) => assert.equal(n.node.verifyAnew(() => n.node.dag.checkShares([w.stray], n.node.dag.tip.bits, { has: () => false, add: () => {} }), false).ok, true),
    'holds it in its pool': (n) => assert.equal(n.node.submitShare(w.stray).ok, true),
  };
  const lies = [
    ['a seat swapped', 'seat_root', attackDagWire(w.block, 'seats', () => [w.stray])],
    ['a seat more', 'seat_root', attackDagWire(w.block, 'seats', (seats) => inOrder([...seats, w.stray]))],
    ['a share more', 'dag_root', attackDagWire(w.block, 'shares', (shares) => inOrder([...shares, w.stray]))],
  ];
  for (const way of Object.keys(WAYS)) {
    for (const [lie, reason, block] of lies) {
      for (const [what, know] of Object.entries(knows)) {
        const n = level(w);
        know(n);
        did(n);
        for (const time of [1, 2]) {
          assert.deepEqual([await WAYS[way](n, w.header, servedOf(block)), did(n, w.header)], [{ ok: false, reason }, NOTHING], `${way}, ${lie}, a node that ${what}, time ${time}`);
        }
        await thenTaken(n, w, way, `${way}, ${lie}, ${what}`);
      }
    }
  }
});

// ---- What an untrue body costs ----

test('an untrue part under an honest header is refused with no proof checked, no seat hashed and nothing judged, on the node\'s thread or ahead of it, however often it is given; the block as it is, is then taken', async () => {
  const w = world();
  const [other] = blockBody([w.held], referenceProofWire).items;
  const lies = [
    ['an item added', 'block_template', (s) => attackServed(s, 'body.items', (items) => [...items, other])],
    ['its item dropped', 'block_template', (s) => attackServed(s, 'body.items', () => [])],
    ['its item given twice', 'block_template', (s) => attackServed(s, 'body.items', ([item]) => [item, item])],
    ['the proof of another send', 'block_template', (s) => attackServed(s, 'proof', () => other.proof)],
    ['a byte of its core', 'block_template', (s) => attackServed(s, 'core', flipped)],
    ['a byte of a ciphertext', 'block_template', (s) => attackServed(s, 'cts', ([a, b]) => [a, flipped(b)])],
    ['the body of another block', 'block_template', (s) => attackServed(s, 'body', () => w.claims.body)],
    ['a seat with another coinbase', 'block_parts', (s) => attackServed(s, 'seats', ([seat]) => [attackDagWire(seat, 'coinbase', (cb) => attackDagWire(cb, 'commitment', flipped))])],
    ['a part more in its coinbase', 'block_parts', (s) => attackServed(s, 'coinbase', (cb) => ({ ...cb, more: 1n }))],
    ['a share more', 'dag_root', (s) => attackServed(s, 'shares', () => [w.stray])],
    ['no seat', 'seat_root', (s) => attackServed(s, 'seats', () => [])],
    ['another template', 'share_coinbase', (s) => attackServed(s, 'template.noteRoot', flipped)],
  ];
  for (const way of Object.keys(WAYS)) {
    for (const [what, reason, lie] of lies) {
      const n = level(w);
      for (const time of [1, 2]) {
        assert.deepEqual([await WAYS[way](n, w.header, lie(servedOf(w.block))), did(n, w.header)], [{ ok: false, reason }, NOTHING], `${way}, ${what}, time ${time}`);
      }
      await thenTaken(n, w, way, `${way}, ${what}`);
    }
  }
});

// ---- Every honest block is taken ----

// A chain with every shape of block the kit can make, each mined by the node's own miner and taken
// by that node: the first two blocks, shares seated one at a time, through a pool and out of the
// node's own share pool, a block that seats 40, empty blocks, claims, a send, locks, the three Reserve
// transactions, a batch. `shapes`: the heights of the blocks that hold transactions.
let all = null;
function everyShape() {
  if (all) return all;
  const { node, clock } = devNode();
  const { ledger } = node;
  const [alice, bob, pool] = [walletKeys(), walletKeys(), walletKeys()];
  const miner = honestNodeMiner({ node, keys: alice, clock });
  const shapes = {};
  const coinOf = (note, at, index) => ({ keys: alice, note: { ...note, d: alice.address(at).d }, index });
  const send = (what, ...list) => {
    for (const tx of list) assert.deepEqual(node.submitTx(tx), { ok: true }, what);
    const mined = miner.mineIn(list, { limit: ledger.blockBytesLimit() });
    assert.equal(mined.txs.length, list.length, what);
    shapes[what] = node.height;
    miner.settle();
    return { r: mined.r, at: list.map((tx) => miner.placed(mined, tx)) };
  };
  for (let i = 0; miner.credits.length < 40; i++) {
    const template = node.height > 0 ? { ...node.block(node.height).template } : null;
    miner.mine({ seats: template && i % 2 === 0 ? [honestDagShare({ dag: node.dag, keys: bob, tier: i % 5, template, ...(i % 6 === 0 ? { feeBps: POOL_FEE_RATES_BPS[i % 4], poolKeys: pool } : {}) })] : [] });
  }
  const template = { ...node.block(node.height).template };
  miner.mine({ seats: Array.from({ length: 40 }, () => honestDagShare({ dag: node.dag, keys: bob, tier: 1, template })) });
  shapes.seats = node.height;
  // A share of the node's own pool, seated by the block its own miner makes.
  const timeMs = node.tip.timeMs + 60_000n;
  clock.ms = timeMs;
  const pooled = honestDagShare({ dag: node.dag, keys: bob, timeMs, tier: shareFloorTier(node.dag.bitsRule(node.tip, timeMs)), template: { ...node.candidate({ timeMs, seats: [] }).template } });
  assert.equal(node.submitShare(pooled.wire).ok, true);
  assert.deepEqual(miner.mine({ pool: true }).block.seats.map((s) => headerId(s.header)), [pooled.id]);
  miner.settle();

  const credits = miner.credits.splice(0, 40);
  const claims = Array.from({ length: 5 }, (_, i) => honestQClaim({ ledger, shares: credits.slice(8 * i, 8 * i + 8), addr: alice.address(0).addr, fee: 10n }));
  const claimed = send('claims', ...claims.map((c) => c.tx));
  const coins = claims.map((c, i) => coinOf(c.note, 0, claimed.at[i].positions[0]));
  const pay = (coin) => ({ inputs: [coin], fee: 100n, outputs: [{ addr: bob.address(1).addr, value: 1_000n }, { addr: alice.address(2).addr, value: coin.note.value - 1_100n }] });
  const spend = honestQTx({ ledger, ...pay(coins[0]) });
  const spent = send('a send', spend.tx);
  const change = coinOf(spend.notes[1], 2, spent.at[0].positions[1]);
  const owner = alice.address(5);
  const lock = (coin) => honestQLockTx({ ledger, inputs: [coin], locks: 1, unit: 0, owner: owner.addr, changeAddr: alice.address(6).addr, fee: 100n });
  const lockedState = (built, { r, at }) => honestLockStates({ built, positions: at[0].lockPositions, terms: r.lockTerms, keys: alice, d: owner.d })[0];
  const one = lock(coins[1]);
  const first = lockedState(one, send('a lock', one.tx));
  while ((ledger.lastEndedPeriod(0) ?? -1n) < first.lock.next) miner.mine();
  const stake = honestQReserve({ ledger, mode: 'claim', lock: first, addr: alice.address(7).addr, fee: 100n });
  const staked = send('a Reserve claim', stake.tx);
  while (!ledger.reserveEpoch().waiting) miner.mine();
  const two = lock(coins[2]);
  const opener = lockedState(two, send('the lock that opens an epoch', two.tx));
  send('a vote', honestQReserve({ ledger, mode: 'vote', lock: opener, choice: 'up', input: change, addr: alice.address(8).addr, fee: 100n }).tx);
  send('a withdrawal', honestQReserve({ ledger, mode: 'withdraw', lock: { ...stake.next, index: staked.at[0].lockPositions[0] }, addr: alice.address(9).addr, fee: 100n }).tx);
  send('a batch', honestQBatch({ ledger, spends: [pay(coins[3]), pay(coins[4])] }).batch);
  all = { node, clock, alice, shapes, top: node.height, headers: node.headers(1, node.height) };
  return all;
}
function endsAs(node, w, what) {
  assert.deepEqual([node.height, node.tip.id], [w.top, w.node.tip.id], what);
  assert.ok(stateOf(node).equals(stateOf(w.node)), what);
}

test('every honest block is taken fresh and in a sync, by a node that was given bad copies of each first as by one that was not, and both end on the miner\'s tip and state', async () => {
  const w = everyShape();
  const [lied, clean] = [counting(w.clock), counting(w.clock)];
  const ways = Object.keys(WAYS);
  for (let height = 1; height <= w.top; height++) {
    const header = w.headers[height - 1];
    const served = () => w.node.serve(height);
    const own = served().body.items.length > 0;
    const copies = [
      ['block_template', (s) => attackServed(s, 'body', () => (own ? { ...s.body, items: s.body.items.slice(1) } : w.node.serve(w.shapes.claims).body))],
      ['block_parts', (s) => attackServed(s, 'coinbase', (cb) => ({ ...cb, more: 1n }))],
      // (The shares it commits left out, or its own header's among them where it commits none.)
      ['dag_root', (s) => attackServed(s, 'shares', (shares) => (shares.length > 0 ? [] : [{ header, coinbase: s.coinbase, template: s.template }]))],
    ];
    did(lied);
    // (Bad copies of the first blocks, of every one with anything in it, and of one in 25 of the rest.)
    const { body, shares, seats } = served();
    if (height > 3 && height % 25 !== 0 && body.items.length + shares.length + seats.length === 0) copies.length = 0;
    for (const [reason, copy] of copies) {
      for (const way of ways) assert.deepEqual([await WAYS[way](lied, header, copy(served())), did(lied, header)], [{ ok: false, reason }, NOTHING], `block ${height}, ${way}, ${reason}`);
    }
    // (One way at one node and the other at the other, turn about.)
    for (const [i, n] of [lied, clean].entries()) {
      const way = ways[(height + i) % 2];
      assert.deepEqual(await WAYS[way](n, header, served()), { ok: true, reason: undefined }, `block ${height}, ${way}`);
      assert.deepEqual(n.node.tip.id, headerId(header), `block ${height}, ${way}`);
    }
  }
  endsAs(lied.node, w, 'given bad copies');
  endsAs(clean.node, w, 'given none');
});

test('every honest block is taken in one sync, and in one whose blocks come without their proofs, deep enough for that', async () => {
  const w = everyShape();
  const whole = counting(w.clock);
  const r = whole.node.syncChain(w.headers, (height) => w.node.serve(height));
  assert.equal(r.ok, true, `block ${r.height}: ${r.reason}`);
  endsAs(whole.node, w, 'in one sync');

  // Headers alone on top, each on the one before, until every block of the chain is deep enough.
  const list = [...w.headers];
  const { dag } = w.node;
  const { bits, timeMs: last } = decodeHeader(list.at(-1));
  let parent = { id: headerId(list.at(-1)), height: w.top, bits, timeMs: last };
  while (list.length < w.top + PROOF_PRUNE_DEPTH) {
    const timeMs = parent.timeMs + 90_000n;
    const next = dag.bitsRule(parent, timeMs);
    const made1 = honestDagShare({ dag, keys: w.alice, tier: shareTopTier(next), parent, timeMs, template: { ...w.node.block(1).template }, asBlock: true });
    list.push(made1.wire.header);
    parent = { id: made1.id, height: parent.height + 1, bits: next, timeMs };
  }
  const bare = counting({ ms: parent.timeMs });
  const checked = bare.node.checkHeaders(list, 0);
  assert.equal(checked.ok, true, checked.reason);
  const b = bare.node.syncChain(checked.run, (height) => attackServed(w.node.serve(height), 'body', pruneProofs), { take: w.top });
  assert.deepEqual([b.ok, b.height, b.pruned], [true, w.top, w.top], b.reason);
  assert.deepEqual(did(bare).runs, [], 'no proof came, and none was checked');
  endsAs(bare.node, w, 'without proofs');
});

test('honest blocks read back from a folder and served by a node opened on it are taken, fresh and in a sync, and the node opened on it mines on with its own miner', async () => {
  const w = everyShape();
  const open = () => devNode({ store: new DiskStore({ dir: join(WORK, 'served') }), clock: { ms: w.clock.ms } });
  const first = open().node;
  const r = first.syncChain(w.headers, (height) => w.node.serve(height));
  assert.equal(r.ok, true, r.reason);
  first.close();
  const { node, clock } = open();
  try {
    endsAs(node, w, 'opened on its folder');
    const [fresh, synced] = [counting(clock), counting(clock)];
    for (let height = 1; height <= w.top; height++) {
      assert.deepEqual(await WAYS.fresh(fresh, w.headers[height - 1], node.serve(height)), { ok: true, reason: undefined }, `block ${height}`);
    }
    const s = synced.node.syncChain(node.headers(1, w.top), (height) => node.serve(height));
    assert.equal(s.ok, true, `block ${s.height}: ${s.reason}`);
    // Its own miner's blocks, handed over as the miner made them.
    const miner = honestNodeMiner({ node, keys: walletKeys(), clock });
    for (let i = 0; i < 2; i++) {
      const { block } = miner.mine({ pool: true });
      for (const n of [fresh, synced]) assert.equal(n.node.acceptBlock(block).ok, true);
    }
    for (const n of [fresh, synced]) {
      assert.deepEqual([n.node.height, n.node.tip.id], [w.top + 2, node.tip.id]);
      assert.ok(stateOf(n.node).equals(stateOf(node)));
    }
  } finally {
    node.close();
  }
});
