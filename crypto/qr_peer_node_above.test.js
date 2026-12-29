// A pool's node names the node above it, its own Sentinel node (`nodeAbove`). While that node
// is linked, what another peer it dialled (a seed) itself names or gives is not taken: the
// seed is not asked for its headers, a sync such a peer leads ends when the node above is
// linked, and a block such a peer gives fresh is not read. A seed still gives blocks of the
// run the node above leads when it is asked for them, and is told the pool's blocks. With
// the link to the node above gone, a seed leads as on any node. A node that names no node
// above (every Sentinel) asks every peer, as before.
import test from 'node:test';
import assert from 'node:assert/strict';

import { PEER_MSG as T, peerFrame, peerSay, shortBlock } from './qr/peer.js';
import { blockBody, headerId } from './qr/block.js';
import { shareTopTier } from './qr/share_dag.js';
import { honestNodeBlock, referenceVerifySpend } from './qr/dev_kit.js';
import { settled, same, newClock, closePeers, peerNode, join, part, rogue, fromBare, knock } from './qr_dev/peer_kit.js';

test.after(closePeers);

const tipOf = (x) => ({ t: T.tip, tip: x.node.tip.id, height: x.node.height, work: x.node.work });
const headersOf = (x, from) => ({ t: T.headers, from, headers: x.node.headers(from, x.node.height) });
const blockOf = (x, height) => peerFrame(peerSay.block(height, x.node.serve(height)));
async function caughtUp(r) {
  const before = r.asked(T.pong).length;
  r.send({ t: T.ping });
  await settled(() => r.asked(T.pong).length === before + 1, 'the ping answered');
}
// `up`, the node above; `pool`, a node that waits for no proof on its thread (as a pool's)
// and has dialled `up`; `other`, a node of the same chain that is linked to neither, with
// `ahead` blocks of its own that `up` does not hold; a coin of `up`'s to spend.
// named: whether `pool` names `up` as its node above.
async function three({ named = true, ahead = 1, held = false } = {}) {
  const clock = newClock();
  const up = await peerNode(clock);
  const other = await peerNode(clock);
  const gate = [];
  const proofLater = ({ pub, proof }) => new Promise((done) => { gate.push(() => done(referenceVerifySpend(pub, proof))); });
  // (held: a check of blocks ahead does not end until the test lets it; `stops` counts the
  // checks told to stop.)
  const aheads = { waiting: [], stops: 0, free: () => { for (const end of aheads.waiting.splice(0)) end(); } };
  const proofsAhead = (items) => {
    if (!held) return Promise.resolve(items.length);
    const made = new Promise((done) => { aheads.waiting.push(() => done(items.length)); });
    made.stop = () => { aheads.stops += 1; };
    return made;
  };
  const pool = await peerNode(clock, { allBeside: true, limits: { requestMs: 60_000 }, node: { proofLater, proofsAhead }, ...(named ? { nodeAbove: up.key } : {}) });
  await join(pool, up);
  await join(other, up);
  const coins = up.fund(1);
  // (held: the checks of the first blocks are let go; the test holds those that come after.)
  await settled(() => {
    aheads.free();
    return same(up, pool) && same(up, other);
  }, 'one chain');
  await part(other, up);
  const base = pool.node.height;
  const mined = [];
  for (let i = 0; i < ahead; i++) mined.push(other.mine().block);
  return { clock, up, other, pool, coins, gate, base, mined, aheads };
}
// A seed the pool dialled, which has `other`'s chain: it names its tip, and gives its headers
// if it is asked for them. Its blocks it gives only when the test says so.
async function seed(x) {
  const r = await rogue(x.pool, { listen: true });
  r.send(tipOf(x.other));
  await caughtUp(r);
  if (r.asked(T.getHeaders).length > 0) {
    r.send(headersOf(x.other, x.base + 1));
    await settled(() => r.asked(T.getBlocks).length > 0, 'asked for the blocks');
  }
  return r;
}
// `up` takes a payment and mines the block that names it and the block that holds it. The
// pool has no verdict on the payment when the second comes (its check has not ended).
async function twoBlocks(x) {
  assert.deepEqual(x.up.node.submitTx(x.up.spend(x.coins[0])), { ok: true });
  x.up.mine();
  await settled(() => x.gate.length === 1, 'the payment being checked at the pool');
  assert.equal(x.up.mine().txs.length, 1);
}

for (const ahead of [1, 2]) {
  test(`a seed names a rival run of ${ahead} and gives no block of it: a pool's node takes the blocks of its node above as they come`, async () => {
    const x = await three({ ahead });
    const r = await seed(x);
    await twoBlocks(x);
    await settled(() => same(x.up, x.pool), 'the pool\'s node at its node above\'s tip');
    x.up.mine();
    await settled(() => same(x.up, x.pool), 'and at the next');
    assert.deepEqual([r.asked(T.getHeaders).length, r.asked(T.getBlocks).length, r.closed, x.pool.faults()], [0, 0, null, []]);
    assert.equal(x.pool.peers.checkingAhead(), false);
    for (const end of x.gate.splice(0)) end();
  });
}

test('a seed names a block before the node above does: a pool\'s node does not ask for it, and checks nothing for its tip', async () => {
  const x = await three();
  const r = await seed(x);
  assert.deepEqual([r.asked(T.getHeaders).length, x.pool.peers.checkingAhead(), x.pool.node.height], [0, false, x.base]);
  assert.deepEqual([r.closed, x.pool.faults()], [null, []]);
  // Its node above names it then: asked, and taken from it.
  await join(x.other, x.up);
  await settled(() => same(x.other, x.pool), 'the block, by the node above');
  assert.equal(r.asked(T.getHeaders).length, 0);
});

test('with the link to its node above gone a seed leads; when the node is linked again the seed\'s sync ends at once and the node above is followed', async () => {
  const x = await three({ ahead: 2 });
  await part(x.pool, x.up);
  const r = await seed(x);
  assert.deepEqual([r.asked(T.getHeaders).length, r.asked(T.getBlocks).length], [1, 1]);
  // The node above goes three blocks on meanwhile, and is linked again.
  for (let i = 0; i < 3; i++) x.up.mine();
  await join(x.pool, x.up);
  await settled(() => same(x.up, x.pool), 'the pool\'s node on its node above\'s chain');
  // What the seed still sends of its run is not kept, and it is not at fault.
  r.raw(blockOf(x.other, x.base + 1));
  await caughtUp(r);
  assert.ok(same(x.up, x.pool));
  assert.deepEqual([r.closed, x.pool.faults()], [null, []]);
});

test('a seed\'s blocks being checked when the node above is linked again: that check is stopped, and the node above is followed', async () => {
  const x = await three({ ahead: 0, held: true });
  await part(x.pool, x.up);
  // The seed's chain: a block that names a payment and the block that holds it.
  assert.deepEqual(x.other.node.submitTx(x.up.spend(x.coins[0])), { ok: true });
  x.other.mine();
  assert.equal(x.other.mine().txs.length, 1);
  const r = await seed(x);
  r.raw(blockOf(x.other, x.base + 1));
  await caughtUp(r);
  if (!x.pool.peers.checkingAhead()) r.raw(blockOf(x.other, x.base + 2));
  await settled(() => x.pool.peers.checkingAhead(), 'the seed\'s blocks being checked');
  assert.equal(x.aheads.stops, 0);
  for (let i = 0; i < 3; i++) x.up.mine();
  await join(x.pool, x.up);
  await settled(() => x.aheads.stops === 1, 'the check of the seed\'s blocks stopped');
  await settled(() => {
    x.aheads.free();
    return same(x.up, x.pool);
  }, 'the pool\'s node on its node above\'s chain');
  assert.deepEqual([r.closed, x.pool.faults()], [null, []]);
  for (const end of x.gate.splice(0)) end();
});

test('a seed asked for its headers while the link was gone answers after the node above is linked again: its run is not followed, and no block of it is asked for', async () => {
  const x = await three({ ahead: 5 });
  await part(x.pool, x.up);
  const r = await rogue(x.pool, { listen: true });
  r.send(tipOf(x.other));
  await settled(() => r.asked(T.getHeaders).length === 1, 'the seed asked for its headers');
  for (let i = 0; i < 3; i++) x.up.mine();
  // (Not read: the sync the seed was asked in ends when the node above is linked, so the
  // seed's headers are not so much as stated to the node. The node above's are.)
  const stated = [];
  const stateHeaders = x.pool.node.stateHeaders.bind(x.pool.node);
  x.pool.node.stateHeaders = (headers, ...rest) => {
    stated.push(headerId(headers[0]).toString('hex'));
    return stateHeaders(headers, ...rest);
  };
  await join(x.pool, x.up);
  // The seed's run has more work than the node above's.
  r.send(headersOf(x.other, x.base + 1));
  await settled(() => same(x.up, x.pool), 'the pool\'s node on its node above\'s chain');
  await caughtUp(r);
  delete x.pool.node.stateHeaders;
  assert.deepEqual([r.asked(T.getBlocks).length, r.closed, x.pool.faults()], [0, null, []]);
  assert.ok(stated.includes(headerId(x.up.node.headers(x.base + 1, x.base + 1)[0]).toString('hex')), 'the node above\'s headers were read');
  assert.ok(!stated.includes(headerId(x.mined[0].header).toString('hex')), 'the seed\'s headers were not read');
});

test('with the link to its node above gone a seed\'s run is taken, as on any node', async () => {
  const x = await three({ ahead: 2 });
  await part(x.pool, x.up);
  const r = await seed(x);
  for (const m of r.asked(T.getBlocks)) for (let h = m.from; h < m.from + m.count; h++) r.raw(blockOf(x.other, h));
  await settled(() => same(x.other, x.pool), 'the seed\'s run taken');
  assert.deepEqual(x.pool.faults(), []);
});

test('a node that names no node above (every Sentinel) asks a peer it dialled for its headers while another is linked, as before', async () => {
  const x = await three({ named: false });
  const r = await seed(x);
  assert.deepEqual([r.asked(T.getHeaders).length, r.asked(T.getBlocks).length], [1, 1]);
  r.raw(blockOf(x.other, x.base + 1));
  await settled(() => same(x.other, x.pool), 'the block taken');
  assert.deepEqual(x.pool.faults(), []);
});

// A block given fresh, in short form, as a peer that mined or took it gives it.
const fresh = (x, r, block, height, work) => r.send(shortBlock(block, x.pool.node.proofWire, height, work));
const tipIs = (x, block) => x.pool.node.tip.id.equals(headerId(block.header));

test('a block a seed gives fresh is not read while the node above is linked: the tip stays, nothing is asked, no one is at fault; it is taken when the node above gives it', async () => {
  const x = await three();
  const r = await rogue(x.pool, { listen: true });
  // (Not read: not its header either, the first thing that is checked of such a block.)
  let headers = 0;
  const checkHeader = x.pool.node.checkHeader.bind(x.pool.node);
  x.pool.node.checkHeader = (header) => {
    headers += 1;
    return checkHeader(header);
  };
  fresh(x, r, x.mined[0], x.base + 1, x.other.node.work);
  await caughtUp(r);
  assert.equal(headers, 0);
  delete x.pool.node.checkHeader;
  assert.deepEqual([x.pool.node.height, tipIs(x, x.mined[0])], [x.base, false]);
  assert.deepEqual([r.asked(T.getHeaders).length, r.asked(T.getBlocks).length, r.asked(T.getParts).length, r.asked(T.getNamed).length, r.closed, x.pool.faults()], [0, 0, 0, 0, null, []]);
  // The seed's word of its tip is kept all the same: the pool counts its nodes by it.
  assert.equal(x.pool.peers.list().find((p) => p.key === r.key).height, x.base + 1);
  await join(x.other, x.up);
  await settled(() => same(x.other, x.pool), 'the block, by the node above');
});

test('a rival block a seed gives fresh while the node above\'s block is checked does not become the tip, and the check goes on: the node above\'s block is taken', async () => {
  const x = await three({ ahead: 0, held: true });
  const r = await rogue(x.pool, { listen: true });
  assert.deepEqual(x.up.node.submitTx(x.up.spend(x.coins[0])), { ok: true });
  x.up.mine();
  await settled(() => x.gate.length === 1 && x.pool.node.height === x.base + 1, 'the naming block at the pool, the payment being checked');
  // A rival for the next height, mined on the pool's own tip and given to no one yet.
  const timeMs = x.pool.node.tip.timeMs + 90_000n;
  if (timeMs > x.clock.ms) x.clock.ms = timeMs;
  const rival = honestNodeBlock({ node: x.pool.node, keys: x.other.keys, timeMs, pool: true, tier: shareTopTier(x.pool.node.dag.bitsRule(x.pool.node.tip, timeMs)) }).block;
  assert.equal(x.up.mine().txs.length, 1);
  await settled(() => x.pool.peers.checkingAhead(), 'the node above\'s block being checked');
  fresh(x, r, rival, x.base + 2, x.up.node.work);
  await caughtUp(r);
  assert.deepEqual([x.pool.node.height, tipIs(x, rival), x.pool.peers.checkingAhead(), x.aheads.stops], [x.base + 1, false, true, 0]);
  await settled(() => {
    x.aheads.free();
    return same(x.up, x.pool);
  }, 'the node above\'s block taken');
  assert.deepEqual([x.aheads.stops, r.closed, x.pool.faults()], [0, null, []]);
  for (const end of x.gate.splice(0)) end();
});

test('with the link to its node above gone a block a seed gives fresh is taken, as on any node', async () => {
  const x = await three();
  await part(x.pool, x.up);
  const r = await rogue(x.pool, { listen: true });
  fresh(x, r, x.mined[0], x.base + 1, x.other.node.work);
  await settled(() => tipIs(x, x.mined[0]), 'the seed\'s block taken');
  assert.deepEqual(x.pool.faults(), []);
});

test('a node that names no node above takes a block a peer it dialled gives fresh while another is linked, as before', async () => {
  const x = await three({ named: false });
  const r = await rogue(x.pool, { listen: true });
  fresh(x, r, x.mined[0], x.base + 1, x.other.node.work);
  await settled(() => tipIs(x, x.mined[0]), 'the block taken');
  assert.deepEqual(x.pool.faults(), []);
});

// A pool's node `n` whose node above, `up`, is not linked, and a seed `r` that gave it a block
// fresh: `n` lacks the payment the block holds and has asked `r` for it. give(): `r` sends it.
async function partsAwaited() {
  const clock = newClock();
  const relays = () => 0.5;
  const h = await peerNode(clock, { random: relays });
  const up = await peerNode(clock, { random: relays });
  // (Not a node that waits for no proof on its thread: it asks for a payment it lacks as a part.)
  const n = await peerNode(clock, { random: relays, limits: { requestMs: 60_000 }, nodeAbove: up.key });
  await join(n, h);
  await join(up, h);
  const coins = h.fund(1);
  await settled(() => same(n, h) && same(up, h), 'one chain');
  const one = h.spend(coins[0]);
  assert.deepEqual(h.node.submitTx(one), { ok: true });
  await part(n, h);
  await part(up, h);
  // The block that names the payment reaches n from a peer that does not hold it; the block
  // that holds it then comes fresh from a seed, and n asks that seed for the payment.
  const naming = h.mine({ limit: h.node.ledger.blockBytesLimit() }).block;
  await fromBare(n, naming, h.node.height, h.node.work);
  const timeMs = h.node.tip.timeMs + 90_000n;
  if (timeMs > clock.ms) clock.ms = timeMs;
  const block = honestNodeBlock({ node: h.node, keys: h.keys, timeMs, pool: true, tier: shareTopTier(h.node.dag.bitsRule(h.node.tip, timeMs)), limit: h.node.ledger.blockBytesLimit() }).block;
  assert.equal(block.txs.length, 1);
  const r = await rogue(n, { listen: true });
  r.send(shortBlock(block, h.node.proofWire, h.node.height + 1, h.node.work + 1n));
  await settled(() => r.asked(T.getParts).length === 1, 'asked for the payment');
  const give = () => r.send(peerSay.parts(headerId(block.header), [], [blockBody([one], h.node.proofWire).items[0]]));
  return { up, n, r, block, give };
}
const rowOf = (n, key) => [...n.peers.peers].find((p) => p.key === key);

test('a block a seed gave fresh while the link was gone, its parts still awaited when the node above is linked again, is not taken when they come, and no one is at fault', async () => {
  const { up, n, r, block, give } = await partsAwaited();
  const at = n.node.height;
  await join(n, up);
  give();
  await caughtUp(r);
  assert.deepEqual([n.node.height, n.node.tip.id.equals(headerId(block.header)), r.closed, n.faults()], [at, false, null, []]);
  // The seed is free for the next thing: a ping was answered, and nothing waits of it.
  assert.equal(r.asked(T.getParts).length, 1);
  const row = rowOf(n, r.key);
  assert.equal(Boolean(row.pending || row.asked), false);
});

test('when the parts of a block that is not taken come from a seed, the node looks at its peers anew at once: the seed, level with it, is asked for what it holds without another word of anyone', async () => {
  const { up, n, r, give } = await partsAwaited();
  await join(n, up);
  // All there is to say between the node and its node above is said, and no look at the peers is
  // put off: whatever is asked of the seed from here on comes of the seed's own words.
  await settled(() => same(up, n) && rowOf(n, up.key).heldDone === true && n.peers.considerTimer === null, 'the node above level, and asked for what it holds');
  // The seed names the node's own tip. It is still asked for the parts, so it is asked nothing more.
  r.send(tipOf(n));
  await caughtUp(r);
  assert.deepEqual([r.asked(T.getParts).length, r.asked(T.getHeld).length], [1, 0]);
  give();
  await settled(() => r.asked(T.getHeld).length === 1, 'the seed asked for what it holds');
  assert.deepEqual([r.closed, n.faults()], [null, []]);
});

test('a run whose leader, the node above, went and is linked again with a newer tip is not left to a seed: the node above is asked anew', async () => {
  const clock = newClock();
  const h = await peerNode(clock);
  const n = await peerNode(clock, { limits: { requestMs: 60_000 } });
  await join(n, h);
  h.fund(1);
  await settled(() => same(n, h), 'one chain');
  await part(n, h);
  const base = n.node.height;
  h.mine();
  h.mine();
  // Two peers that have h's chain and say what the test makes them say: the node above, and a seed.
  const above = await rogue(n, { listen: true });
  n.peers.nodeAbove = above.key;
  const seed = await rogue(n, { listen: true });
  n.peers.limits.maxBlocksAsk = 1;
  above.send(tipOf(h));
  await settled(() => above.asked(T.getHeaders).length === 1, 'the node above asked for its headers');
  seed.send(tipOf(h));
  above.send(headersOf(h, base + 1));
  await settled(() => above.asked(T.getBlocks).length === 1 && seed.asked(T.getBlocks).length === 1, 'each asked for a block of the run');
  assert.equal(seed.asked(T.getHeaders).length, 0);
  // The node above goes, and is linked again one block on. The seed gives nothing.
  n.peers.disconnect(above.key);
  await settled(() => above.closed !== null, 'the node above gone');
  h.mine();
  const dialled = n.peers.connect('127.0.0.1', above.port);
  await settled(() => above.isOpen(), 'linked again');
  above.hello({ tip: h.node.tip.id, height: h.node.height, work: h.node.work });
  await dialled;
  await settled(() => above.asked(T.getHeaders).length === 2, 'the node above asked anew');
  assert.deepEqual([seed.asked(T.getHeaders).length, seed.closed, n.faults()], [0, null, []]);
});

test('a node above that says it no longer has a block, having named a newer tip, is asked for that tip at once', async () => {
  const clock = newClock();
  const h = await peerNode(clock);
  const n = await peerNode(clock, { limits: { requestMs: 60_000 } });
  await join(n, h);
  h.fund(1);
  await settled(() => same(n, h), 'one chain');
  await part(n, h);
  const base = n.node.height;
  h.mine();
  const first = tipOf(h);
  const heads = headersOf(h, base + 1);
  const above = await rogue(n, { listen: true });
  n.peers.nodeAbove = above.key;
  above.send(first);
  await settled(() => above.asked(T.getHeaders).length === 1, 'the node above asked for its headers');
  above.send(heads);
  await settled(() => above.asked(T.getBlocks).length === 1, 'asked for the block');
  // Its tip moves on, and the block it was asked for it has no more.
  h.mine();
  above.send(tipOf(h));
  await caughtUp(above);
  above.send({ t: T.gone, what: 0 });
  await settled(() => above.asked(T.getHeaders).length === 2, 'the node above asked for its new tip');
  assert.deepEqual([above.closed, n.faults()], [null, []]);
});

test('two seeds name more while the node above is linked: neither is asked, and when the link goes one of them leads', async () => {
  const x = await three();
  const a = await rogue(x.pool, { listen: true });
  const b = await rogue(x.pool, { listen: true });
  a.send(tipOf(x.other));
  b.send(tipOf(x.other));
  await caughtUp(a);
  await caughtUp(b);
  assert.deepEqual([a.asked(T.getHeaders).length, b.asked(T.getHeaders).length, x.pool.peers.sync], [0, 0, null]);
  x.pool.peers.disconnect(x.up.key);
  await settled(() => a.asked(T.getHeaders).length + b.asked(T.getHeaders).length >= 1, 'a seed asked for its headers');
  assert.deepEqual([a.closed, b.closed, x.pool.faults()], [null, null, []]);
});

test('a check that ends after the node above came back with a newer tip: the rest of the run is not left to a seed, the node above is asked anew', async () => {
  const clock = newClock();
  const h = await peerNode(clock);
  const gate = [];
  const proofLater = ({ pub, proof }) => new Promise((done) => { gate.push(() => done(referenceVerifySpend(pub, proof))); });
  const waiting = [];
  let stops = 0;
  const free = () => { for (const end of waiting.splice(0)) end(); };
  const proofsAhead = (items) => {
    const made = new Promise((done) => { waiting.push(() => done(items.length)); });
    made.stop = () => { stops += 1; };
    return made;
  };
  const n = await peerNode(clock, { allBeside: true, limits: { requestMs: 60_000 }, node: { proofLater, proofsAhead } });
  await join(n, h);
  const coins = h.fund(1);
  await settled(() => {
    free();
    return same(n, h);
  }, 'one chain');
  // The block that names a payment, at both; then, at h alone, the block that holds it and one more.
  assert.deepEqual(h.node.submitTx(h.spend(coins[0])), { ok: true });
  h.mine();
  await settled(() => {
    free();
    return gate.length === 1 && same(n, h);
  }, 'the naming block at n, the payment being checked');
  await part(n, h);
  const base = n.node.height;
  assert.equal(h.mine().txs.length, 1);
  h.mine();
  const above = await rogue(n, { listen: true });
  n.peers.nodeAbove = above.key;
  const seed = await rogue(n, { listen: true });
  n.peers.limits.maxBlocksAsk = 1;
  above.send(tipOf(h));
  await settled(() => above.asked(T.getHeaders).length === 1, 'the node above asked for its headers');
  seed.send(tipOf(h));
  above.send(headersOf(h, base + 1));
  await settled(() => above.asked(T.getBlocks).length === 1 && seed.asked(T.getBlocks).length === 1, 'each asked for a block of the run');
  assert.deepEqual([above.asked(T.getBlocks)[0].from, seed.asked(T.getBlocks)[0].from], [base + 1, base + 2]);
  // The node above gives the first, which is checked; the seed gives nothing.
  above.raw(blockOf(h, base + 1));
  await settled(() => n.peers.checkingAhead(), 'the first block being checked');
  // The node above goes, and is linked again one block on, while the check is on.
  n.peers.disconnect(above.key);
  await settled(() => above.closed !== null, 'the node above gone');
  h.mine();
  const dialled = n.peers.connect('127.0.0.1', above.port);
  await settled(() => above.isOpen(), 'linked again');
  above.hello({ tip: h.node.tip.id, height: h.node.height, work: h.node.work });
  await dialled;
  await caughtUp(above);
  assert.deepEqual([n.peers.checkingAhead(), stops, above.asked(T.getHeaders).length], [true, 0, 1]);
  // The check ends: the block is taken, and the node above is asked for its chain as it is now.
  free();
  await settled(() => above.asked(T.getHeaders).length === 2, 'the node above asked anew');
  assert.deepEqual([n.node.height, seed.closed, n.faults()], [base + 1, null, []]);
  for (const end of gate.splice(0)) end();
});

test('a node that names no node above: a connection that goes before it has greeted makes the node look at no peer anew', async () => {
  const clock = newClock();
  const n = await peerNode(clock, { limits: { askHeld: 0 } });
  // A peer the node dialled, level with it, which it has not asked for what it holds.
  const r = await rogue(n, { listen: true });
  await caughtUp(r);
  assert.equal(r.asked(T.getHeld).length, 0);
  n.peers.limits.askHeld = 1;
  const k = knock(n);
  await settled(() => n.peers.peers.size === 2, 'the connection at the node');
  k.socket.destroy();
  await settled(() => n.events.some((e) => e.type === 'closed' && e.key === null), 'the connection gone');
  await caughtUp(r);
  assert.equal(r.asked(T.getHeld).length, 0);
});

test('when the link to its node above goes with no sync on, a seed that named more before is asked at once, without another word of it', async () => {
  const x = await three();
  const r = await seed(x);
  assert.equal(r.asked(T.getHeaders).length, 0);
  await part(x.pool, x.up);
  await settled(() => r.asked(T.getHeaders).length === 1, 'the seed asked for its headers');
});

test('the node above is named by its key, or not at all', async () => {
  const clock = newClock();
  for (const bad of ['', 7, ['127.0.0.1:1']]) await assert.rejects(peerNode(clock, { nodeAbove: bad }), /qr_peers/);
  await peerNode(clock, { nodeAbove: null });
});
