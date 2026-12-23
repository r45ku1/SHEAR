// Sync from bodies without proofs (owner ruling C-845, item 5c; C-831 card B): a new node takes
// a chain whose blocks more than 1,000 below the tip have dropped their proofs. It checks every
// header first (links, time, difficulty, work), then every block's shares and every body
// against its header, proof root included, and builds the same state as a node that saw every
// proof. A body without proofs is taken only under 1,000 checked headers.
import test from 'node:test';
import assert from 'node:assert/strict';
import { rmSync, readdirSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';
import { H } from './qr/suite.js';
import { PROOF_PRUNE_DEPTH, pruneProofs, pruneDelivery, prunedTxs, decodeHeader, headerId } from './qr/block.js';
import { ASERT_HALFLIFE_MS, MIN_BITS } from './qr/difficulty.js';
import { meetsWork, blockWork } from './qr/share_dag.js';
import { DiskStore } from './qr/store.js';
import { encodeState } from './qr/state_codec.js';
import {
  walletKeys, devNode, devShareHash, honestNodeMiner, honestDagShare, attackNodeBlock, attackServed, attackHeader, settleNode, honestQClaim, honestQTx, honestQLockTx,
  referenceVerifySpend, referenceVerifyLock, referenceVerifyBatch, referenceVerifyClaim, referenceVerifyReserve,
} from './qr/dev_kit.js';

const here = dirname(fileURLToPath(import.meta.url));
const WORK = join(process.env.QUILL_WORK_DIR ?? here, `.qr-sync-unit-${process.pid}`);
test.after(() => rmSync(WORK, { recursive: true, force: true }));
const stateOf = (node) => encodeState(node.dumpState());

// A node that counts the proofs it checks.
function counting(opts = {}) {
  const calls = { n: 0 };
  const count = (verify) => (pub, proof) => {
    calls.n += 1;
    return verify(pub, proof);
  };
  const made = devNode({
    ...opts,
    verifiers: { verifySpend: count(referenceVerifySpend), verifyLock: count(referenceVerifyLock), verifyBatch: count(referenceVerifyBatch), verifyClaim: count(referenceVerifyClaim), verifyReserve: count(referenceVerifyReserve) },
  });
  return { ...made, calls };
}

// An archive node with a chain of more than 1,000 blocks: three claims, a spend and a Reserve
// lock near its start, one more spend near its tip, and a coin left unspent.
let made = null;
function archive() {
  if (made) return made;
  const a = devNode();
  const alice = walletKeys();
  const bob = walletKeys();
  const miner = honestNodeMiner({ node: a.node, keys: alice, clock: a.clock });
  const { node } = a;
  const send = (...txs) => {
    for (const tx of txs) assert.deepEqual(node.submitTx(tx), { ok: true });
    const mined = miner.mineHeld({ limit: node.ledger.blockBytesLimit() });
    assert.equal(mined.txs.length, txs.length);
    const height = node.height;
    const counted = node.ledger.sizes[node.ledger.sizes.length - 1];
    miner.settle();
    return { mined, height, counted };
  };
  // One of bob's shares rides in: the second block seats it and the third commits it (R163,
  // SY-15 A).
  const first = miner.mine();
  const riding = honestDagShare({ dag: node.dag, keys: bob, tier: 1, template: { ...node.block(1).template } });
  assert.deepEqual(miner.mine({ seats: [riding] }).block.seats.map((s) => headerId(s.header)), [riding.id]);
  assert.deepEqual(miner.mine().block.shares.map((s) => headerId(s.header)), [riding.id]);
  while (miner.credits.length < 11) miner.mine();
  miner.settle();
  const { d, addr } = alice.address(0);
  // Four coins: the second, of eight shares, is large enough for a Reserve lock.
  const groups = [miner.credits.splice(0, 1), miner.credits.splice(0, 8), miner.credits.splice(0, 1), miner.credits.splice(0, 1)];
  const claims = groups.map((shares) => honestQClaim({ ledger: node.ledger, shares, addr, fee: 1n }));
  const claimed = send(...claims.map((c) => c.tx));
  const coins = claims.map((c) => ({ keys: alice, note: { ...c.note, d }, index: miner.placed(claimed.mined, c.tx).positions[0] }));
  const spend = (ledger, coin, fee = 100n) => honestQTx({ ledger, inputs: [coin], fee, outputs: [{ addr: bob.address(1).addr, value: 1_000n }, { addr: alice.address(2).addr, value: coin.note.value - 1_000n - fee }] }).tx;
  const early = spend(node.ledger, coins[0]);
  const spent = send(early);
  const locked = send(honestQLockTx({ ledger: node.ledger, inputs: [coins[1]], locks: 1, unit: 0, owner: alice.address(5).addr, changeAddr: alice.address(6).addr, fee: 100n }).tx);
  const txsEarly = 6;
  while (node.height < locked.height + PROOF_PRUNE_DEPTH + 20) miner.mine();
  const late = send(spend(node.ledger, coins[2]));
  made = { ...a, alice, bob, miner, first, coins, spend, early, spentBytes: spent.counted, heights: { claim: claimed.height, spend: spent.height, lock: locked.height, late: late.height }, txsEarly };
  return made;
}

// What a peer serves for a sync: every header above `from`, and each block as the peer holds it.
const offer = (a, from = 0) => ({ headers: a.node.headers(from + 1, a.node.height), fetch: (h) => a.node.serve(h) });
const untouched = (n) => {
  assert.equal(n.node.height, 0);
  assert.equal(n.node.work, 0n);
  assert.equal(n.node.store.height(), 0);
  assert.deepEqual(n.node.store.states(), []);
  assert.equal(n.node.halted, null);
};

test('a new node syncs a chain whose old blocks have no proofs, and is the node that saw them all', () => {
  const a = archive();
  const top = a.node.height;
  const deep = top - PROOF_PRUNE_DEPTH;
  assert.ok(a.heights.lock <= deep && a.heights.late > deep);
  // The node pruned them by itself as its tip moved (C-1194).
  assert.equal(a.node.store.prunedTo(), deep);
  assert.equal(a.node.pruneProofs(), 0);
  assert.equal(a.node.block(a.heights.claim).body.items[0].proof, undefined);

  const n = counting({ clock: { ms: a.clock.ms } });
  const { headers, fetch } = offer(a);
  assert.equal(headers.length, top);
  const r = n.node.syncChain(headers, fetch);
  assert.deepEqual(r, { ok: true, height: top, pruned: deep, whole: PROOF_PRUNE_DEPTH });
  // The same node: state byte for byte, work, every block as the archive holds it.
  assert.ok(stateOf(n.node).equals(stateOf(a.node)));
  assert.equal(n.node.work, a.node.work);
  assert.deepEqual(n.node.tip, a.node.tip);
  for (let h = 1; h <= top; h++) assert.deepEqual(n.node.block(h), a.node.block(h), `block ${h}`);
  assert.equal(n.node.store.prunedTo(), deep);
  // No proof below the depth was there to check; the one above it was checked.
  assert.equal(n.calls.n, 1);
  for (let h = 1; h <= top; h++) assert.equal(n.node.checkBody(h, n.node.block(h).body).ok, true);

  // It goes on as that node: it knows what was spent where it saw no proof, takes a spend of a
  // coin from down there, and takes the block that mines it.
  assert.equal(n.node.submitTx(a.early).reason, 'double_spend');
  const tx = a.spend(n.node.ledger, a.coins[3]);
  assert.deepEqual(n.node.submitTx(tx), { ok: true });
  assert.deepEqual(a.node.submitTx(tx), { ok: true });
  // R163: the archive's next block names the spend and the one after it holds it; the node
  // takes both.
  const named = a.miner.mine({ limit: a.node.ledger.blockBytesLimit() });
  assert.deepEqual([named.txs.length, named.next.length], [0, 1]);
  n.clock.ms = a.clock.ms;
  assert.equal(n.node.acceptBlock(named.block).ok, true);
  const next = a.miner.mine();
  assert.equal(next.txs.length, 1);
  n.clock.ms = a.clock.ms;
  assert.equal(n.node.acceptBlock(next.block).ok, true);
  assert.equal(n.node.mempool.size, 0);
  assert.ok(stateOf(n.node).equals(stateOf(a.node)));
});

test('whole bodies are checked in full at any depth, and a node with a chain syncs on from its tip', () => {
  const a = archive();
  // A peer that kept every proof: a short chain with two claims in it.
  const full = counting();
  const blocks = [];
  const b = devNode();
  const miner = honestNodeMiner({ node: b.node, keys: a.bob, clock: b.clock });
  while (miner.credits.length < 2) blocks.push(miner.mine());
  settleNode(b.node, () => blocks.push(miner.mine()));
  const { addr } = a.bob.address(0);
  const claims = miner.credits.splice(0, 2).map((credit) => honestQClaim({ ledger: b.node.ledger, shares: [credit], addr, fee: 1n }));
  for (const c of claims) assert.deepEqual(b.node.submitTx(c.tx), { ok: true });
  blocks.push(miner.mineHeld({ limit: b.node.ledger.blockBytesLimit() }));
  while (b.node.height < 40) blocks.push(miner.mine());

  // A node that already has the first ten blocks syncs the rest, whole: every proof is checked.
  full.clock.ms = b.clock.ms;
  for (const m of blocks.slice(0, 10)) assert.equal(full.node.acceptBlock(m.block).ok, true);
  const before = full.calls.n;
  const r = full.node.syncChain(b.node.headers(11, b.node.height), (h) => b.node.serve(h));
  assert.deepEqual(r, { ok: true, height: b.node.height, pruned: 0, whole: b.node.height - 10 });
  assert.equal(full.calls.n - before, 2);
  assert.ok(stateOf(full.node).equals(stateOf(b.node)));
  assert.equal(full.node.work, b.node.work);
  assert.equal(full.node.store.prunedTo(), 0);
  // Headers that do not build on the node's tip are not a sync for it.
  assert.deepEqual(full.node.syncChain(b.node.headers(5, 9), (h) => b.node.serve(h)), { ok: false, reason: 'header_prev', height: full.node.height + 1 });
});

test('a sync that does not hold changes nothing: each fault is named and the node is as it was', () => {
  const a = archive();
  const top = a.node.height;
  const deep = top - PROOF_PRUNE_DEPTH;
  if (a.node.store.prunedTo() === 0) a.node.pruneProofs();
  const { headers, fetch } = offer(a);
  const fresh = () => devNode({ clock: { ms: a.clock.ms } });
  // The honest sync with one thing off: at `height`, what is served is changed by `breakIt`.
  const refused = (height, breakIt, list = headers) => {
    const n = fresh();
    let asked = 0;
    const r = n.node.syncChain(list, (h) => {
      asked += 1;
      return h === height ? breakIt(fetch(h)) : fetch(h);
    });
    assert.equal(r.ok, false);
    untouched(n);
    return { ...r, asked };
  };
  const flip = (buf, at) => {
    const out = Buffer.from(buf);
    out[at] ^= 1;
    return out;
  };

  // The headers are checked before any body is asked for.
  const cut = [...headers.slice(0, 50), ...headers.slice(51)];
  assert.deepEqual(refused(0, (x) => x, cut), { ok: false, reason: 'header_prev', height: 51, asked: 0 });
  // A last header whose work is not done: the same header with another nonce that misses.
  let light = headers[79];
  for (let at = 112; meetsWork(devShareHash(light), blockWork(decodeHeader(light).bits)); at = 112 + ((at - 111) % 6)) light = flip(light, at);
  assert.deepEqual(refused(0, (x) => x, [...headers.slice(0, 79), light]), { ok: false, reason: 'block_work', height: 80, asked: 0 });
  // A first header with easier bits than its parent gives, its work done at those.
  const b = fresh();
  const easy = attackNodeBlock({ node: b.node, keys: a.bob, tier: 4 }, 'bits', decodeHeader(headers[0]).bits - 65_536);
  assert.deepEqual(refused(0, (x) => x, [easy.block.header]), { ok: false, reason: 'share_bits', height: 1, asked: 0 });
  // A node whose clock is behind the chain's headers takes none of them yet.
  const slow = devNode();
  assert.equal(slow.node.syncChain(headers, fetch).reason, 'block_time_ahead');
  untouched(slow);

  // A body without proofs is taken only 1,000 blocks down.
  const early = refused(deep + 1, (got) => attackServed(got, 'body', pruneProofs));
  assert.deepEqual([early.reason, early.height], ['proofs_pruned_early', deep + 1]);
  // Fewer headers, the same bodies: block 30 is then not 1,000 down and its proofs are missed.
  const short = refused(0, (x) => x, headers.slice(0, deep));
  assert.equal(short.reason, 'proofs_pruned_early');
  // A node keeps the ciphertexts: a body without them is not taken.
  assert.equal(refused(a.heights.claim, (got) => attackServed(got, 'body', pruneDelivery)).reason, 'delivery_pruned');

  // What a body without proofs still binds: its cores, its ciphertexts, its proof root.
  const at = a.heights.spend;
  assert.equal(refused(at, (got) => attackServed(got, 'core', (core) => flip(core, 60))).reason, 'block_template');
  assert.equal(refused(at, (got) => attackServed(got, 'cts', ([first, second]) => [flip(first, 0), second])).reason, 'block_template');
  assert.equal(refused(at, (got) => attackServed(got, 'body.proofRoot', () => H('emptyLeaf'))).reason, 'block_template');
  assert.equal(refused(at, (got) => attackServed(got, 'body.items', () => [])).reason, 'block_template');
  // A proof slipped back into a body that says it has none.
  assert.match(refused(at, (got) => attackServed(got, 'proof', () => Buffer.alloc(8))).reason, /^malformed:/);
  // The shares, the seats and the coinbase are bound too: block 3 commits bob's share, block 2
  // seats it. Block 3 served without it is not what its template's DAG root names, and is
  // refused for that before it is judged (there is no exemption for an empty one).
  assert.equal(refused(3, (got) => attackServed(got, 'shares', () => [])).reason, 'dag_root');
  assert.equal(refused(2, (got) => attackServed(got, 'seats', () => [])).reason, 'seat_root');
  assert.equal(refused(at, (got) => attackServed(got, 'coinbase.commitment', () => H('emptyLeaf'))).reason, 'share_coinbase');
  // The size the block counted when it was whole is in its template, under the header (owner
  // ruling C-846): a peer serves no size of its own, and no other size fits the header.
  const served = fetch(at);
  // (R163: and the list the block names for the next, `next`, and the shares it seats, `seats`.)
  assert.deepEqual(Object.keys(served).sort(), ['body', 'coinbase', 'next', 'seats', 'shares', 'template']);
  assert.ok(a.spentBytes > 300_000);
  assert.equal(served.template.bytes, BigInt(a.spentBytes));
  for (const breakIt of [(n) => n + 1n, (n) => n - 1n, (n) => n * 2n, () => 0n]) {
    assert.equal(refused(at, (got) => attackServed(got, 'template.bytes', breakIt)).reason, 'share_coinbase');
  }
  assert.match(refused(at, (got) => attackServed(got, 'template.bytes', () => undefined)).reason, /^malformed:/);
  assert.match(refused(at, (got) => ({ ...got, bytes: a.spentBytes })).reason, /^malformed:/);
  // The ledger by itself never sizes such a body below the bytes it still shows.
  assert.equal(a.node.ledger.checkBlock(prunedTxs(served.body), 100).reason, 'block_bytes_claim');
  // A peer that fails, or serves something that is no block.
  assert.equal(refused(at, () => { throw new Error('gone'); }).reason, 'sync_fetch');
  assert.match(refused(at, () => null).reason, /^malformed:/);

  // The fault was at one height and everything before it had been applied: all of it is undone.
  const lateFault = refused(top, (got) => attackServed(got, 'template.noteRoot', () => H('emptyLeaf')));
  assert.deepEqual([lateFault.height, lateFault.asked], [top, top]);
});

test('a synced node on disk comes back as itself, with or without its snapshots', () => {
  const a = archive();
  if (a.node.store.prunedTo() === 0) a.node.pruneProofs();
  const dir = join(WORK, 'synced');
  const open = () => devNode({ store: new DiskStore({ dir, snapshotEvery: 100, keepRecent: 2 }), clock: { ms: a.clock.ms } });
  const n = open();
  const { headers, fetch } = offer(a);
  assert.equal(n.node.syncChain(headers, fetch).ok, true);
  assert.ok(stateOf(n.node).equals(stateOf(a.node)));

  const again = open();
  assert.equal(again.node.height, a.node.height);
  assert.ok(stateOf(again.node).equals(stateOf(a.node)));
  assert.equal(again.node.work, a.node.work);
  assert.equal(again.node.store.prunedTo(), a.node.store.prunedTo());

  // Every snapshot lost: the node applies its own stored chain again from block 1, the blocks
  // without proofs as they are, and gives up none of them.
  for (const f of readdirSync(join(dir, 'state'))) rmSync(join(dir, 'state', f));
  const rebuilt = open();
  assert.equal(rebuilt.node.height, a.node.height);
  assert.equal(rebuilt.node.replayed, a.node.height);
  assert.ok(stateOf(rebuilt.node).equals(stateOf(a.node)));
  assert.equal(rebuilt.node.work, a.node.work);
});

// A chain of more than 1,000 blocks that cost almost nothing: every block comes four hours
// after the one before, so the difficulty falls to its floor. A claim sits near its start.
let cheapMade = null;
function cheap() {
  if (cheapMade) return cheapMade;
  const f = devNode();
  const keys = walletKeys();
  const miner = honestNodeMiner({ node: f.node, keys, clock: f.clock });
  const late = () => miner.mine({ timeMs: f.node.tip.timeMs + 2n * ASERT_HALFLIFE_MS, limit: f.node.ledger.blockBytesLimit() });
  while (miner.credits.length < 1) late();
  settleNode(f.node, late);
  assert.deepEqual(f.node.submitTx(honestQClaim({ ledger: f.node.ledger, shares: miner.credits.splice(0, 1), addr: keys.address(0).addr, fee: 1n }).tx), { ok: true });
  // R163: the next block names the claim, the one after it holds it.
  const claimHeight = f.node.height + 2;
  assert.deepEqual([late().next.length, late().txs.length], [1, 1]);
  let last;
  while (f.node.height < claimHeight + PROOF_PRUNE_DEPTH + 1) last = late();
  assert.equal(decodeHeader(f.node.block(f.node.height).header).bits, MIN_BITS);
  assert.ok(f.node.store.prunedTo() >= claimHeight);
  assert.equal(f.node.block(claimHeight).body.items[0].proof, undefined);
  cheapMade = { ...f, claimHeight, last };
  return cheapMade;
}

test('a cheap chain of 1,001 blocks gets no body taken without its proofs, and keeps no node from a heavier chain', () => {
  const a = archive();
  if (a.node.store.prunedTo() === 0) a.node.pruneProofs();
  const f = cheap();
  assert.ok(f.node.height > PROOF_PRUNE_DEPTH && f.node.work * 2n < a.node.work);
  const honest = offer(a);
  const fake = offer(f);
  const clock = () => ({ ms: f.clock.ms });

  // A node told how much work a chain must show before a body may come without its proofs:
  // the cheap chain shows less, and nothing of it is taken. The real chain shows enough.
  const floor = a.node.work - 1n;
  const n = devNode({ clock: clock(), minPrunedWork: floor });
  assert.deepEqual(n.node.syncChain(fake.headers, fake.fetch), { ok: false, reason: 'pruned_work_floor', height: 1 });
  untouched(n);
  assert.equal(n.node.syncChain(honest.headers, honest.fetch).ok, true);
  assert.ok(stateOf(n.node).equals(stateOf(a.node)));
  // Only a network's node must be told; it cannot be left out or set to nothing there.
  assert.throws(() => devNode({ minPrunedWork: -1n }), /qr_node/);

  // A node that has seen the headers of a chain with more work takes no body without its
  // proofs from a chain with less, whatever it was told.
  const seen = devNode({ clock: clock() });
  assert.equal(seen.node.syncChain(honest.headers, () => { throw new Error('gone'); }).reason, 'sync_fetch');
  untouched(seen);
  assert.deepEqual(seen.node.syncChain(fake.headers, fake.fetch), { ok: false, reason: 'pruned_work_behind', height: 1 });
  untouched(seen);

  // A developer node with no floor and no other headers takes the cheap chain. It is then more
  // than 1,000 blocks up a chain the real one never touches: a block of the real chain names a
  // parent it cannot go back to. The real chain's headers from genesis show more work, so the
  // node leaves the cheap chain for it, whole.
  const dir = join(WORK, 'resync');
  const open = () => devNode({ store: new DiskStore({ dir, snapshotEvery: 200, keepRecent: 2 }), clock: clock() });
  let lost = open();
  assert.equal(lost.node.syncChain(fake.headers, fake.fetch).ok, true);
  assert.ok(stateOf(lost.node).equals(stateOf(f.node)));
  assert.equal(lost.node.acceptBlock(a.first.block).reason, 'block_orphan');
  // A chain from genesis that has no more work than the node's own is not taken, and no body
  // of it is asked for.
  const own = devNode({ clock: clock() });
  assert.equal(own.node.syncChain(honest.headers, honest.fetch).ok, true);
  const ownState = stateOf(own.node);
  assert.deepEqual(own.node.syncChain(fake.headers, () => assert.fail('asked')), { ok: false, reason: 'sync_not_heavier', height: 1 });
  assert.deepEqual(own.node.syncChain(honest.headers, () => assert.fail('asked')), { ok: false, reason: 'sync_not_heavier', height: 1 });
  assert.ok(stateOf(own.node).equals(ownState));

  // The heavier chain with one body changed on the way: the node is back on its own chain,
  // in memory and in its folder, exactly.
  const was = { state: stateOf(lost.node), height: lost.node.height, work: lost.node.work, last: lost.node.block(lost.node.height), pruned: lost.node.store.prunedTo() };
  const at = a.heights.late;
  const r = lost.node.syncChain(honest.headers, (h) => (h === at ? attackServed(honest.fetch(h), 'proof', () => Buffer.alloc(8)) : honest.fetch(h)));
  assert.equal(r.ok, false);
  assert.equal(r.height, at);
  const isOld = (x) => {
    assert.ok(stateOf(x.node).equals(was.state));
    assert.deepEqual([x.node.height, x.node.work, x.node.store.height(), x.node.store.prunedTo()], [was.height, was.work, was.height, was.pruned]);
    assert.deepEqual(x.node.block(was.height), was.last);
    assert.equal(x.node.halted, null);
    // It knows its own blocks as before.
    assert.equal(x.node.acceptBlock(f.last.block).reason, 'block_known');
  };
  isOld(lost);
  lost = open();
  isOld(lost);

  // Then the heavier chain as it is.
  const back = lost.node.syncChain(honest.headers, honest.fetch);
  const bare = a.node.store.prunedTo();
  assert.deepEqual(back, { ok: true, height: a.node.height, pruned: bare, whole: a.node.height - bare, left: was.height });
  const isNew = (x) => {
    assert.ok(stateOf(x.node).equals(stateOf(a.node)));
    assert.deepEqual([x.node.height, x.node.work, x.node.store.height(), x.node.store.prunedTo()], [a.node.height, a.node.work, a.node.height, a.node.store.prunedTo()]);
    for (let h = 1; h <= a.node.height; h += 97) assert.deepEqual(x.node.block(h), a.node.block(h), `block ${h}`);
    assert.deepEqual(x.node.block(a.node.height), a.node.block(a.node.height));
  };
  isNew(lost);
  const again = open();
  isNew(again);
  // And it goes on with that chain.
  const next = a.miner.mine();
  again.clock.ms = a.clock.ms > again.clock.ms ? a.clock.ms : again.clock.ms;
  assert.equal(again.node.acceptBlock(next.block).ok, true);
});

test('a sync may be taken a part at a time: every header is checked each time, and only the first blocks are taken', () => {
  // A node that syncs from a peer over a wire asks for blocks as it goes. It gives every
  // header it has not yet taken each time, so a body without proofs is still judged against
  // the whole chain of headers, and takes only as many blocks as it holds (`take`).
  const a = archive();
  const top = a.node.height;
  const deep = top - PROOF_PRUNE_DEPTH;
  a.node.pruneProofs();
  const n = counting({ clock: { ms: a.clock.ms } });
  const asked = [];
  const fetch = (h) => {
    asked.push(h);
    return a.node.serve(h);
  };
  const all = a.node.headers(1, top);
  assert.ok(deep > 60);
  const first = n.node.syncChain(all, fetch, { take: 50 });
  assert.deepEqual(first, { ok: true, height: 50, pruned: 50, whole: 0, more: top - 50 });
  assert.deepEqual([n.node.height, asked.length, asked.at(-1)], [50, 50, 50]);
  assert.deepEqual(n.node.block(50), a.node.block(50));
  // A part that does not hold leaves the node where the part before left it.
  const bent = (h) => (h === 58 ? attackServed(a.node.serve(h), 'template.noteRoot', () => H('emptyLeaf')) : a.node.serve(h));
  const at50 = stateOf(n.node);
  const bad = n.node.syncChain(all.slice(50), bent, { take: 10 });
  assert.equal(bad.ok, false);
  assert.equal(bad.height, 58);
  assert.deepEqual([n.node.height, n.node.store.height()], [50, 50]);
  assert.ok(stateOf(n.node).equals(at50));
  // The rest, in two parts; the last has the whole bodies and the one proof.
  const second = n.node.syncChain(all.slice(50), fetch, { take: deep - 50 + 5 });
  assert.deepEqual(second, { ok: true, height: deep + 5, pruned: deep - 50, whole: 5, more: top - deep - 5 });
  const third = n.node.syncChain(all.slice(deep + 5), fetch, { take: top - deep - 5 });
  assert.deepEqual(third, { ok: true, height: top, pruned: 0, whole: top - deep - 5, more: 0 });
  assert.ok(stateOf(n.node).equals(stateOf(a.node)));
  assert.equal(n.node.work, a.node.work);
  assert.equal(n.node.store.prunedTo(), deep);
  // A body without proofs is not taken under fewer than 1,000 of the headers given, however
  // the sync is cut: only the first block of a short run of headers.
  const m = counting({ clock: { ms: a.clock.ms } });
  assert.deepEqual(m.node.syncChain(all.slice(0, 900), fetch, { take: 1 }), { ok: false, reason: 'proofs_pruned_early', height: 1 });
  untouched(m);
  // A number of blocks that is none, or more than the headers given.
  for (const take of [0, -1, 1.5, top + 1, '3', null]) assert.deepEqual(m.node.syncChain(all, fetch, { take }), { ok: false, reason: 'malformed:sync', height: 0 });
  // A chain taken in place of the node's own is taken whole or not at all.
  const own = devNode();
  const ownMiner = honestNodeMiner({ node: own.node, keys: a.bob, clock: own.clock });
  ownMiner.mine();
  own.clock.ms = a.clock.ms;
  assert.deepEqual(own.node.syncChain(all, fetch, { take: 10 }), { ok: false, reason: 'sync_take', height: 1 });
  assert.equal(own.node.height, 1);
});

test('headers are checked once into a run, and a chain is taken from the run a part at a time', () => {
  // A node that syncs over a wire checks each header as it comes and keeps the checked run
  // (checkHeaders); the parts are then taken from the run, and no header is hashed again.
  const a = archive();
  const top = a.node.height;
  const deep = top - PROOF_PRUNE_DEPTH;
  a.node.pruneProofs();
  const all = a.node.headers(1, top);
  const fetch = (h) => a.node.serve(h);
  const hashing = () => {
    const seen = { n: 0 };
    const x = counting({ clock: { ms: a.clock.ms }, shareHash: (bytes) => ((seen.n += 1), devShareHash(bytes)) });
    return { ...x, seen };
  };
  // What one whole sync costs in hashes.
  const whole = hashing();
  assert.equal(whole.node.syncChain(all, fetch).ok, true);
  const n = hashing();
  const first = n.node.checkHeaders(all.slice(0, 500), 0);
  assert.equal(first.ok, true);
  assert.deepEqual([first.run.length, n.seen.n, first.run.tip.height], [500, 500, 500]);
  // A header that does not hold: named, and the run keeps what held before it.
  const bent = [all[500], attackHeader(all[501], 'bits', (bits) => bits + 1)];
  assert.deepEqual(n.node.checkHeaders(bent, first.run), { ok: false, reason: 'share_bits', height: 502 });
  assert.equal(first.run.length, 501);
  assert.deepEqual(n.node.checkHeaders([all[500]], first.run), { ok: false, reason: 'header_prev', height: 502 });
  const rest = n.node.checkHeaders(all.slice(501), first.run);
  assert.equal(rest.run, first.run);
  assert.deepEqual([rest.run.length, rest.run.work, rest.run.tip.id.equals(a.node.tip.id)], [top, a.node.work, true]);
  const run = rest.run;
  untouched(n);
  // Only a run this node checked is taken for one: not another node's, not a look-alike.
  const m = hashing();
  for (const given of [run, { base: run.base, headers: run.headers, chain: run.chain, cum: run.cum, length: top }]) {
    assert.deepEqual(m.node.syncChain(given, fetch, { take: 1 }), { ok: false, reason: 'malformed:sync', height: 0 });
    assert.equal(m.node.checkHeaders([], given).ok, false);
  }
  untouched(m);
  // A part is taken only on the node's tip.
  assert.deepEqual(n.node.syncChain(run, fetch, { take: 5, skip: 10 }), { ok: false, reason: 'header_prev', height: 1 });
  for (const skip of [-1, 1.5, top, '0', null]) assert.deepEqual(n.node.syncChain(run, fetch, { take: 1, skip }), { ok: false, reason: 'malformed:sync', height: 0 });
  assert.deepEqual(n.node.syncChain(all, fetch, { take: 1, skip: 1 }), { ok: false, reason: 'malformed:sync', height: 0 });
  untouched(n);
  const before = n.seen.n;
  // A part reads the run's headers where they are: it makes no copy of those still to come
  // (a copy for each part of a long sync is the square of its length; C-854 item 5).
  const copies = { n: 0 };
  for (const list of [run.headers, run.chain]) {
    Object.defineProperty(list, 'slice', { value(...at) {
      copies.n += 1;
      return Array.prototype.slice.apply(this, at);
    } });
  }
  assert.deepEqual(n.node.syncChain(run, fetch, { take: 50 }), { ok: true, height: 50, pruned: 50, whole: 0, more: top - 50 });
  assert.deepEqual(n.node.syncChain(run, fetch, { take: 5, skip: 49 }), { ok: false, reason: 'header_prev', height: 51 });
  assert.deepEqual(n.node.syncChain(run, fetch, { take: deep - 45, skip: 50 }), { ok: true, height: deep + 5, pruned: deep - 50, whole: 5, more: top - deep - 5 });
  assert.deepEqual(n.node.syncChain(run, fetch, { skip: deep + 5 }), { ok: true, height: top, pruned: 0, whole: top - deep - 5 });
  assert.equal(copies.n, 0);
  // Every block is stored under its own header, whichever part it came in.
  for (const h of [1, 50, 51, deep + 5, deep + 6, top]) assert.deepEqual(n.node.store.head(h).header, a.node.store.head(h).header, `height ${h}`);
  assert.ok(stateOf(n.node).equals(stateOf(a.node)));
  assert.equal(n.node.work, a.node.work);
  // In three parts the node hashed what one whole sync hashes, and no header twice.
  assert.equal(n.seen.n, whole.seen.n);
  assert.equal(before, top);
  // A run from genesis to a node with a chain of its own takes its place, whole or not at all.
  const own = devNode();
  honestNodeMiner({ node: own.node, keys: a.bob, clock: own.clock }).mine();
  own.clock.ms = a.clock.ms;
  const theirs = own.node.checkHeaders(all, 0);
  assert.equal(theirs.ok, true);
  assert.deepEqual(own.node.syncChain(theirs.run, fetch, { take: 10 }), { ok: false, reason: 'sync_take', height: 1 });
  assert.deepEqual(own.node.checkHeaders(all, 2), { ok: false, reason: 'malformed:qr_node_height', height: 1 });
  assert.equal(own.node.height, 1);
});

// Security audit #2: the floor alone is a figure; a cheap chain that meets it could feed a new
// node bodies without their proofs. A node with a checkpoint (crypto/qr_node_checkpoint.test.js)
// takes no chain without the pinned block, so a chain that forks below it feeds it nothing,
// whatever floor it was given; the real chain, pruned, still syncs.
test('a cheap chain of more than 1,000 blocks feeds a pinned node no body without its proofs, whatever floor it was given', () => {
  const a = archive();
  if (a.node.store.prunedTo() === 0) a.node.pruneProofs();
  const f = cheap();
  const honest = offer(a);
  const fake = offer(f);
  const clock = () => ({ ms: f.clock.ms });
  const checkpoint = { height: 5, id: headerId(a.node.headers(5, 5)[0]), work: a.node.store.head(5).work };
  assert.ok(!headerId(f.node.headers(5, 5)[0]).equals(checkpoint.id));
  // A floor the cheap chain meets: only the pin keeps it out.
  const n = devNode({ clock: clock(), minPrunedWork: 1n, checkpoint });
  assert.deepEqual(n.node.syncChain(fake.headers, fake.fetch), { ok: false, reason: 'header_checkpoint', height: 5 });
  untouched(n);
  const r = n.node.syncChain(honest.headers, honest.fetch);
  assert.equal(r.ok, true, r.reason);
  assert.ok(r.pruned > 0);
  assert.ok(stateOf(n.node).equals(stateOf(a.node)));
});
