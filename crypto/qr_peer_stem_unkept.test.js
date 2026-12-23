// What a check of something on the stem makes is not kept (crypto/qr/peer.js #stemCheck, #stemIn):
// no verdict of a proof, no hash. So a block is judged with the
// same checks at every node, whatever is still on its stem. What is taken into the open is checked
// and kept as every node keeps it. (The node's side: qr_node_pow_once.test.js; the pool's:
// pool/tests/shear_share.test.js.)
import test from 'node:test';
import assert from 'node:assert/strict';

import { PEER_MSG as T, peerFrame, peerSay, shortBlock } from './qr/peer.js';
import { HASH_ANEW } from './qr/ledger.js';
import { blockBody, decodeHeader, headerId, itemDigest } from './qr/block.js';
import { blockWork, shareFloorTier } from './qr/share_dag.js';
import { walletKeys, devShareHash, honestDagShare, referenceProofWire, referenceVerifySpend } from './qr/dev_kit.js';
import { settled, newClock, closePeers, peerNode, rogue, peerTime, readAll } from './qr_dev/peer_kit.js';

test.after(closePeers);

const hexOf = (b) => b.toString('hex');
const KNOWN = { ok: false, reason: 'known' };

// ---- The chain, and what is on stems ---------------------------------------------------------

// A miner's node `h` with everything mined at the start: its chain up to `base`; `things`, three
// payments (kind 'tx') or three shares (kind 'share') built on that tip; `before`, the blocks that
// come before `block`; and `block`, really mined, which holds the first payment or seats the first
// share. (A block holds what its parent named, so a payment has one block before it.)
const worlds = new Map();
function world(kind) {
  if (!worlds.has(kind)) worlds.set(kind, makeWorld(kind));
  return worlds.get(kind);
}
async function makeWorld(kind) {
  const h = await peerNode(newClock(), { name: `miner-${kind}` });
  const { node } = h;
  if (kind === 'tx') {
    const things = h.fund(3).map((coin) => h.spend(coin));
    const base = node.height;
    assert.deepEqual(node.submitTx(things[0]), { ok: true });
    const mine = () => h.mine({ limit: node.ledger.blockBytesLimit() }).block;
    const before = [mine()];
    assert.deepEqual(before[0].next.map(hexOf), [hexOf(itemDigest(things[0], node.ledger.book))]);
    const block = mine();
    assert.deepEqual([block.txs.length, block.seats.length, block.next.length], [1, 0, 0]);
    return { kind, h, base, things, before, block, wires: things.map((tx) => blockBody([tx], referenceProofWire).items[0]) };
  }
  h.mine();
  h.mine();
  const base = node.height;
  const timeMs = node.tip.timeMs + 60_000n;
  h.clock.ms = timeMs;
  const tier = shareFloorTier(node.dag.bitsRule(node.tip, timeMs));
  const made = [0, 1, 2].map(() => honestDagShare({ dag: node.dag, keys: walletKeys(), timeMs, tier, template: { ...node.candidate({ timeMs, seats: [] }).template } }));
  const { block } = h.mine({ pool: false, seats: [made[0]] });
  assert.deepEqual([block.txs.length, block.seats.length, block.shares.length], [0, 1, 0]);
  const wires = made.map((share) => share.wire);
  return { kind, h, base, things: wires, before: [], block, wires };
}

// A stand-in hash that keeps what it made as the real one does (pow.js): a header asked for again
// is not hashed again, unless it is made anew (HASH_ANEW), and what it is told not to keep it does
// not. onMake(header): each hash made.
function keepingHash(onMake) {
  const kept = new Map();
  const make = (header, keep) => {
    onMake(header);
    const hash = devShareHash(header);
    if (keep) kept.set(hexOf(header), hash);
    return Buffer.from(hash);
  };
  const shareHash = (header, keep = true) => (kept.has(hexOf(header)) ? Buffer.from(kept.get(hexOf(header))) : make(header, keep));
  for (const mark of Object.getOwnPropertySymbols(devShareHash)) Object.defineProperty(shareHash, mark, { value: devShareHash[mark] });
  Object.defineProperty(shareHash, HASH_ANEW, { value: (header, keep = true) => make(header, keep) });
  return shareHash;
}

// A node on the chain of that world up to `base`, on a clock of its own that steps on by `step.ms`
// with each run of its verifier and each hash it makes. It dialled one peer (its edge), and one
// came (`giver`). ahead: it checks the proofs of a sync ahead. draw: what its random draws give
// (0.5: it passes on the stems of each peer; 0.1: it opens them).
async function nodeOf(w, { ahead = false, draw = 0.5, limits = {} } = {}) {
  const time = peerTime();
  const step = { ms: 0 };
  const did = { runs: 0, ahead: 0, hashed: [] };
  const verifySpend = (pub, proof) => {
    did.runs += 1;
    time.ms += step.ms;
    return referenceVerifySpend(pub, proof);
  };
  const shareHash = keepingHash((header) => {
    did.hashed.push(hexOf(header));
    time.ms += step.ms;
  });
  const proofsAhead = async (items) => {
    did.ahead += items.length;
    return items.length;
  };
  const n = await peerNode(w.h.clock, { time, random: () => draw, limits: { askHeld: 0, ...limits }, node: { verifiers: { verifySpend }, shareHash, ...(ahead ? { proofsAhead } : {}) } });
  const r = n.node.syncChain(w.h.node.headers(1, w.base), (height) => w.h.node.serve(height));
  assert.equal(r.ok, true, r.reason);
  Object.assign(n, { time, step, did });
  n.edge = await rogue(n, { listen: true });
  n.giver = await paidUp(n, '127.0.111.1');
  reset(n);
  return n;
}
function reset(n) {
  n.did.runs = 0;
  n.did.ahead = 0;
  n.did.hashed.length = 0;
}
// A peer from this address that has made up what a new connection owes.
async function paidUp(n, from) {
  const r = await rogue(n, { from });
  n.time.to(n.time.ms + 3000);
  return r;
}

// What the node did for the first payment or share of the world: runs of the verifier (and proofs
// handed over to be checked ahead), or hashes of that share's header.
const costOf = (n, w) => (w.kind === 'tx' ? n.did.runs + n.did.ahead : n.did.hashed.filter((x) => x === hexOf(w.wires[0].header)).length);
// Is the i-th thing on the node's stem, or held in the open?
const nameOf = (n, w, value) => (w.kind === 'tx' ? hexOf(itemDigest(value, n.node.ledger.book)) : hexOf(headerId(value.header)));
const onStem = (n, w, i = 0) => [...n.peers.stem.values()].some((s) => nameOf(n, w, s.value) === nameOf(n, w, w.things[i]));
const inOpen = (n, w, i = 0) => (w.kind === 'tx' ? n.node.mempool.entries.some((e) => e.id === nameOf(n, w, w.things[i])) : n.node.shares.has(headerId(w.wires[i].header)));

// The ways a thing comes to a node.
const own = (n, w, i = 0) => assert.equal((w.kind === 'tx' ? n.peers.submitTx(w.things[i]) : n.peers.submitShare(w.wires[i])).ok, true);
// (On a wallet's link: an asker, whose hand-in is checked anew.)
const linked = (n, w, i = 0) => assert.equal(n.peers.submitTx(w.things[i], null, n.peers.askers.of('here')).ok, true);
const say = (n, w, i, stem) => n.giver.send(peerSay.relay(w.kind, w.wires[i], stem));
async function given(n, w, i = 0) {
  say(n, w, i, true);
  await settled(() => onStem(n, w, i), 'held on the stem');
}
async function told(n, w, i = 0) {
  say(n, w, i, false);
  await settled(() => inOpen(n, w, i), 'taken in the open');
}

// ---- The block -------------------------------------------------------------------------------

const servedOf = (block) => ({ coinbase: block.coinbase, template: block.template, shares: block.shares, seats: block.seats, next: block.next, body: blockBody(block.txs, referenceProofWire) });
const eventsOf = (n, type) => n.events.filter((e) => e.type === type);
const workWith = (n, block) => n.node.work + blockWork(decodeHeader(block.header).bits);
// A peer tells the block fresh, in short form, and gives each part the node asks for.
async function fresh(n, block) {
  const r = await paidUp(n, '127.0.112.1');
  const seen = eventsOf(n, 'block').length;
  const { items } = servedOf(block).body;
  r.send(shortBlock(block, referenceProofWire, n.node.height + 1, workWith(n, block)));
  let answered = 0;
  await settled(() => {
    for (; answered < r.asked(T.getParts).length; answered += 1) {
      const ask = r.asked(T.getParts)[answered];
      r.send(peerSay.parts(ask.id, ask.shares.map((i) => block.shares[i]), ask.txs.map((i) => items[i]), ask.seats.map((i) => block.seats[i])));
    }
    return eventsOf(n, 'block').length > seen;
  }, 'judged fresh');
}
// A peer names the block as its tip, and gives it in a sync.
async function inSync(n, block) {
  const r = await paidUp(n, '127.0.112.1');
  const at = n.node.height + 1;
  const seen = eventsOf(n, 'sync').length;
  const answered = [0, 0];
  r.send({ t: T.tip, tip: headerId(block.header), height: at, work: workWith(n, block) });
  await settled(() => {
    for (; answered[0] < r.asked(T.getHeaders).length; answered[0] += 1) r.send({ t: T.headers, from: at, headers: [block.header] });
    for (; answered[1] < r.asked(T.getBlocks).length; answered[1] += 1) r.raw(peerFrame(peerSay.block(at, servedOf(block))));
    return eventsOf(n, 'sync').length > seen && n.peers.sync === null;
  }, 'the sync over');
}
const WAYS = [['fresh', fresh, {}], ['in a sync', inSync, {}], ['in a sync, its proofs checked ahead', inSync, { ahead: true }]];

// The blocks before the block, taken straight by the node: it asks no peer for what they name, so
// what is on stems stays there.
function upTo(n, w) {
  for (const block of w.before) assert.equal(n.node.acceptBlock(block).ok, true);
}
// The node is given the block: what that cost it, and what its giver sees.
async function judged(n, w, give) {
  reset(n);
  n.step.ms = 40;
  const from = n.time.ms;
  await give(n, w.block);
  n.step.ms = 0;
  const out = { cost: costOf(n, w), took: n.time.ms - from, charged: n.peers.checkTime.cost.cur, faults: n.faults() };
  assert.ok(n.node.tip.id.equals(headerId(w.block.header)), 'the block is taken');
  return out;
}

const WHAT = { tx: 'a payment', share: 'a share' };
const DOES = { tx: 'holds', share: 'seats' };
for (const kind of ['tx', 'share']) {
  test(`a mined block that ${DOES[kind]} ${WHAT[kind]} still on stems is judged alike by every node: the same checks, the same time, the same answer, fresh and in a sync`, async () => {
    const w = await world(kind);
    // (Each: how it came to know the thing, and how many checks of its own that was: a second copy and a
    // second hand-in are checked as the first was, and nothing of those checks is kept either.)
    const copy = async (n, i) => {
      const other = await paidUp(n, '127.0.113.1');
      other.send(peerSay.relay(w.kind, w.wires[0], true));
      await settled(() => costOf(n, w) === i, 'the copy checked');
    };
    const knows = {
      'never saw it': [async () => {}, 0],
      'was given it by a peer': [given, 1],
      'made it': [own, 1],
      'was given it by two peers': [async (n) => {
        await given(n, w);
        await copy(n, 2);
      }, 2],
      'made it, then was given it by a peer': [async (n) => {
        own(n, w);
        await copy(n, 2);
      }, 2],
      ...(kind === 'tx' ? {
        'had it of a wallet link': [linked, 1],
        'had it of a wallet link twice': [async (n) => {
          linked(n, w);
          assert.deepEqual(n.peers.submitTx(w.things[0], null, n.peers.askers.of('here')), KNOWN);
        }, 2],
      } : {}),
      'made it, and handed it in again': [async (n) => {
        own(n, w);
        assert.deepEqual(kind === 'tx' ? n.peers.submitTx(w.things[0]) : n.peers.submitShare(w.wires[0]), KNOWN);
      }, 2],
    };
    for (const [way, give, more] of WAYS) {
      const seen = {};
      for (const [what, [learn, checks]] of Object.entries(knows)) {
        const n = await nodeOf(w, more);
        await learn(n, w);
        assert.equal(costOf(n, w), checks, `${way}, a node that ${what}: its own check of it`);
        upTo(n, w);
        assert.deepEqual([onStem(n, w), inOpen(n, w)], [what !== 'never saw it', false], `${way}, a node that ${what}`);
        seen[what] = await judged(n, w, give);
      }
      const stranger = seen['never saw it'];
      assert.deepEqual([stranger.cost, stranger.faults], [1, []], way);
      for (const [what, out] of Object.entries(seen)) assert.deepEqual(out, stranger, `${way}, a node that ${what}`);
    }
  });
}

// ---- What leaves the stem into the open ------------------------------------------------------

// The stems of this node wait one second from now on (as good as sure to be the longest there is).
const shortWait = (n) => Object.assign(n.peers.limits, { embargoMeanMs: 1e15, embargoMaxMs: 1000 });
const waitOver = (n) => n.time.to(n.time.ms + 1000);
// Every way from the stem into the open. [what the node is made with, how the first thing goes]
const OPENINGS = {
  'its own, its wait over': [{}, async (n, w) => {
    shortWait(n);
    own(n, w);
    waitOver(n);
  }],
  'given by a peer, its wait over': [{}, async (n, w) => {
    shortWait(n);
    await given(n, w);
    waitOver(n);
  }],
  'its own, then told in the open by a peer': [{}, async (n, w) => {
    own(n, w);
    await told(n, w);
  }],
  'given by a peer, then told in the open by a peer': [{}, async (n, w) => {
    await given(n, w);
    await told(n, w);
  }],
  'given by a peer whose stems it opens': [{ draw: 0.1 }, async (n, w) => say(n, w, 0, true)],
  'its own, then given by a peer whose stems it opens': [{ draw: 0.1 }, async (n, w) => {
    own(n, w);
    assert.equal(onStem(n, w), true);
    say(n, w, 0, true);
  }],
  'given by a peer, then put out of a full stem pool by another': [{ limits: { stemPoolMax: 1 } }, async (n, w) => {
    await given(n, w);
    await given(n, w, 1);
  }],
  'its own, then put out of a full stem pool by another of its own': [{ limits: { stemPoolMax: 1 } }, async (n, w) => {
    own(n, w);
    own(n, w, 1);
  }],
  'given by a peer to a stem pool full of its own': [{ limits: { stemPoolMax: 1 } }, async (n, w) => {
    own(n, w, 1);
    say(n, w, 0, true);
  }],
};
for (const kind of ['tx', 'share']) {
  test(`${WHAT[kind]} that left a node's stem into the open, by any way, is kept as checked there: a block that ${DOES[kind]} it then costs that node what it costs one that only saw it in the open, no check of it`, async () => {
    const w = await world(kind);
    for (const [way, give] of WAYS.slice(0, 2)) {
      const seen = {};
      for (const [what, [more, go]] of Object.entries({ 'only told in the open': [{}, told], ...OPENINGS })) {
        const n = await nodeOf(w, more);
        await go(n, w);
        await settled(() => inOpen(n, w), `in the open: ${what}`);
        assert.equal(onStem(n, w), false, what);
        upTo(n, w);
        assert.equal(inOpen(n, w), true, what);
        seen[what] = await judged(n, w, give);
      }
      const other = seen['only told in the open'];
      assert.deepEqual([other.cost, other.faults], [0, []], way);
      for (const [what, out] of Object.entries(seen)) assert.deepEqual(out, other, `${way}, ${what}`);
    }
  });
}

test('a payment whose stem ended at a node with no room for it was not taken into the open there and was told to no one: a mined block that holds it costs that node what it costs one that never saw it', async () => {
  const w = await world('tx');
  const ends = { 'its own, its wait over': OPENINGS['its own, its wait over'], 'given by a peer, its wait over': OPENINGS['given by a peer, its wait over'], 'given by a peer whose stems it opens': OPENINGS['given by a peer whose stems it opens'] };
  for (const [way, give] of WAYS.slice(0, 2)) {
    const seen = {};
    for (const [what, [more, go]] of Object.entries({ 'never saw it': [{}, async () => {}], ...ends })) {
      const n = await nodeOf(w, more);
      // (The mempool is full for a payment of any size.)
      n.node.mempool.maxBytes = 10;
      await go(n, w);
      if (what !== 'never saw it') {
        await settled(() => eventsOf(n, 'open').length === 1, `its stem ended: ${what}`);
        assert.deepEqual(eventsOf(n, 'open').map((e) => [e.ok, e.reason]), [[false, 'mempool_full']], what);
        await readAll([n.edge, n.giver]);
        assert.deepEqual([n.edge, n.giver].map((r) => r.asked(T.tx).filter((m) => !m.stem).length), [0, 0], `told to no one: ${what}`);
      }
      assert.deepEqual([onStem(n, w), inOpen(n, w)], [false, false], what);
      upTo(n, w);
      seen[what] = await judged(n, w, give);
    }
    const stranger = seen['never saw it'];
    assert.deepEqual([stranger.cost, stranger.faults], [1, []], way);
    for (const [what, out] of Object.entries(seen)) assert.deepEqual(out, stranger, `${way}, ${what}`);
  }
});

test('a verdict made ahead for a sync that is then given up is let go of, also where the node\'s own wallet handed the payment in meanwhile: the block costs both nodes the same', async () => {
  const w = await world('tx');
  const seen = {};
  for (const [what, learn] of Object.entries({ 'never saw it': async () => {}, 'made it': own })) {
    const n = await nodeOf(w, { ahead: true });
    upTo(n, w);
    const checked = n.node.checkHeaders([w.block.header], n.node.height);
    assert.equal(checked.ok, true, checked.reason);
    const handle = n.node.workAhead(checked.run, 0, [servedOf(w.block)]);
    await handle.ready;
    assert.equal(handle.made, 1, what);
    await learn(n, w);
    assert.equal(onStem(n, w), what === 'made it');
    // The sync ends without the block.
    handle.drop();
    seen[what] = await judged(n, w, fresh);
  }
  assert.equal(seen['never saw it'].cost, 1);
  assert.deepEqual(seen['made it'], seen['never saw it']);
});

// ---- The wallet's own link -------------------------------------------------------------------

test('a payment the wallet hands in while the node holds it on its stem is known, whoever gave it to the stem, and each hand-in costs the check it costs a node that does not hold it; one held in the open is known at no check', async () => {
  const w = await world('tx');
  const handIn = (n) => {
    reset(n);
    n.step.ms = 40;
    const from = n.time.ms;
    const said = n.peers.submitTx(w.things[0]);
    n.step.ms = 0;
    return [said, n.did.runs, n.time.ms - from];
  };
  const [first, runs, took] = handIn(await nodeOf(w));
  assert.deepEqual([first, runs, took], [{ ok: true }, 1, 40], 'a node that does not hold it');
  for (const [what, learn] of Object.entries({ own, given })) {
    const n = await nodeOf(w);
    await learn(n, w);
    assert.equal(n.did.runs, 1, what);
    for (let time = 1; time <= 3; time++) assert.deepEqual(handIn(n), [KNOWN, runs, took], `${what}, time ${time}`);
    assert.deepEqual([n.peers.stem.size, onStem(n, w), n.faults()], [1, true, []], what);
  }
  const open = await nodeOf(w);
  await told(open, w);
  for (let time = 1; time <= 3; time++) assert.deepEqual(handIn(open), [KNOWN, 0, 0], `in the open, time ${time}`);
});

test('a payment the node holds no more, and never had in the open, costs a check each time the wallet hands it in', async () => {
  // (It is the wallet's own link, which has its own bound on how often it may hand one in.)
  const w = await world('tx');
  const n = await nodeOf(w);
  n.node.mempool.maxBytes = 10;
  shortWait(n);
  for (let time = 1; time <= 3; time++) {
    reset(n);
    own(n, w);
    assert.deepEqual([n.did.runs, onStem(n, w)], [1, true], `time ${time}`);
    // Its wait ends, and there is no room for it: held no more.
    waitOver(n);
    assert.deepEqual([onStem(n, w), inOpen(n, w), eventsOf(n, 'open').length], [false, false, time]);
  }
});

// (PAF-4.) A node with two edges whose epoch has begun with a hand-in of its own (the second thing of the
// world): what is its own goes by one slot, and what a peer gives it from now on by the other. Its stems
// wait an hour, and its links are never asked whether they are there.
async function twoEdges(w, { via } = {}) {
  const n = await nodeOf(w, { limits: { embargoMeanMs: 1e15, embargoMaxMs: 3_600_000, idleMs: 1e9 } });
  n.second = await rogue(n, { listen: true, via });
  n.time.to(n.time.ms + 3000);
  n.draw = 0.9;
  n.peers.random = () => n.draw;
  own(n, w, 1);
  n.draw = 0.3;
  return n;
}
// Hand the first thing in as the wallet or the miner does: what the node answers, what its edges are
// sent for it (that of the node's own slot, and the other), byte for byte, and what the checks cost.
async function handedIn(n, w) {
  const edges = [n.edge, n.second];
  await readAll(edges);
  reset(n);
  const had = edges.map((r) => r.frames.length);
  const said = w.kind === 'tx' ? n.peers.submitTx(w.things[0]) : n.peers.submitShare(w.wires[0]);
  await readAll(edges);
  const sent = edges.map((r, i) => r.frames.slice(had[i]).filter((f, j) => [T.tx, T.share].includes(r.got[had[i] + j].t)).map(hexOf));
  const { slots, self } = n.peers.epoch;
  const at = edges.findIndex((r) => r.key === slots[self].key);
  assert.ok(at >= 0, 'the node has an edge in its own slot');
  return { said, own: sent[at], other: sent[1 - at], cost: costOf(n, w) };
}
const heldOf = (n, w) => [...n.peers.stem.values()].find((s) => nameOf(n, w, s.value) === nameOf(n, w, w.things[0]));
for (const kind of ['tx', 'share']) {
  test(`${WHAT[kind]} handed in while the node holds it on its stem goes to the edge of the node's own slot as a first hand-in does at a node that never saw it: the same bytes, the same check, once to an edge; its slot and its wait stay as they were`, async () => {
    const w = await world(kind);
    const stranger = await twoEdges(w);
    const first = await handedIn(stranger, w);
    assert.deepEqual([first.said, first.own.length, first.other, first.cost], [{ ok: true }, 1, [], 1], 'a node that never saw it');
    const knows = {
      'was given it by a peer': given,
      'made it in the epoch before': async (n) => {
        own(n, w);
        // The next epoch begins, and the node's own slot has another edge.
        const { epoch } = n.peers;
        n.draw = 0.9;
        n.time.to(n.time.ms + 640_000);
        assert.notEqual(n.peers.epoch, epoch);
        n.draw = 0.3;
      },
    };
    const nodes = { 'never saw it before': stranger };
    for (const [what, learn] of Object.entries(knows)) {
      const n = await twoEdges(w);
      await learn(n, w);
      const held = heldOf(n, w);
      const { timer, slot } = held;
      const out = await handedIn(n, w);
      assert.deepEqual(out, { ...first, said: KNOWN }, `a node that ${what}`);
      assert.equal(heldOf(n, w), held, what);
      assert.ok(held.timer === timer && held.slot === slot, `its wait and its slot as they were: ${what}`);
      nodes[what] = n;
    }
    // Handed in once more, it is checked once more, and that edge, which has it, is not sent it again.
    for (const [what, n] of Object.entries(nodes)) {
      assert.deepEqual(await handedIn(n, w), { said: KNOWN, own: [], other: [], cost: 1 }, `once more, a node that ${what}`);
      assert.deepEqual([n.peers.stem.size, inOpen(n, w), n.faults()], [2, false, []], what);
    }
  });
}

for (const kind of ['tx', 'share']) {
  test(`${WHAT[kind]} handed in while the link of the node's own edge has no room goes to that edge when its socket next takes something, at a node that holds it for another edge as at one that never saw it: the same bytes, once, and nothing to the other edge`, async () => {
    const w = await world(kind);
    const seen = {};
    for (const [what, learn] of Object.entries({ 'never saw it': async () => {}, 'was given it by a peer': given })) {
      const n = await twoEdges(w);
      await learn(n, w);
      const edges = [n.edge, n.second];
      await readAll(edges);
      reset(n);
      const had = edges.map((r) => r.frames.length);
      const sent = () => edges.map((r, i) => r.frames.slice(had[i]).filter((f, j) => [T.tx, T.share].includes(r.got[had[i] + j].t)).map(hexOf));
      const { slots, self } = n.peers.epoch;
      const at = edges.findIndex((r) => r.key === slots[self].key);
      assert.ok(at >= 0, 'the node has an edge in its own slot');
      if (what !== 'never saw it') assert.notEqual(heldOf(n, w).edge, slots[self], 'held for the other edge');
      const room = n.peers.limits.serveBytes;
      n.peers.limits.serveBytes = 0;
      const said = kind === 'tx' ? n.peers.submitTx(w.things[0]) : n.peers.submitShare(w.wires[0]);
      // (The edges take something, and there is no room yet: it waits on.)
      await readAll(edges);
      assert.deepEqual(sent(), [[], []], `no room yet: ${what}`);
      n.peers.limits.serveBytes = room;
      await readAll(edges);
      await settled(() => sent()[at].length > 0, `sent when there is room: ${what}`, 3000);
      for (let i = 0; i < 2; i++) await readAll(edges);
      seen[what] = { own: sent()[at], other: sent()[1 - at], cost: costOf(n, w) };
      assert.deepEqual(said, what === 'never saw it' ? { ok: true } : KNOWN, what);
      assert.deepEqual([n.peers.stem.size, inOpen(n, w), n.faults()], [2, false, []], what);
    }
    const first = seen['never saw it'];
    assert.deepEqual([first.own.length, first.other, first.cost], [1, [], 1]);
    assert.deepEqual(seen['was given it by a peer'], first);
  });
}

// (A held stem's `avoid`: C-935 item 1.)
for (const kind of ['tx', 'share']) {
  test(`${WHAT[kind]} on the stem never goes back to an address group that gave it, when it is handed in again either: with the edge of the node's own slot in such a group nothing is sent and nothing waits, and the hand-in is known after its one check`, async () => {
    const w = await world(kind);
    const ownEdge = (n) => n.peers.epoch.slots[n.peers.epoch.self];
    const endOf = (n) => [n.edge, n.second].find((r) => r.key === ownEdge(n).key);
    const scenes = {
      'given by that edge itself': async () => {
        const n = await twoEdges(w);
        n.giver = endOf(n);
        return n;
      },
      'given by another peer of that edge\'s group': async () => {
        // (Two edges of two groups, by the group rule of a public network.)
        const n = await twoEdges(w, { via: '127.0.9.1' });
        n.peers.ownMachineGroups = false;
        n.giver = await paidUp(n, ownEdge(n).host.replace(/\.1$/, '.2'));
        return n;
      },
      'the node\'s own, come back by that edge in the next epoch': async () => {
        const n = await twoEdges(w);
        own(n, w);
        const { epoch } = n.peers;
        n.draw = 0.9;
        n.time.to(n.time.ms + 640_000);
        assert.notEqual(n.peers.epoch, epoch);
        n.draw = 0.3;
        // (Something else of its own gives the slots of this epoch their edges.)
        own(n, w, 2);
        n.giver = endOf(n);
        return n;
      },
    };
    for (const [what, make] of Object.entries(scenes)) {
      const n = await make();
      reset(n);
      await given(n, w);
      await readAll([n.giver]);
      assert.equal(costOf(n, w), 1, `the copy was read: ${what}`);
      const held = heldOf(n, w);
      const { edge, timer, slot } = held;
      const mine = ownEdge(n);
      assert.ok(edge && edge !== mine && !held.sent.has(mine), `on its way by the other edge, and never sent to this one: ${what}`);
      const was = [n.peers.stem.size, eventsOf(n, 'stem').length];
      // With no room on the links, and then with room.
      const room = n.peers.limits.serveBytes;
      for (const bytes of [0, room, room]) {
        n.peers.limits.serveBytes = bytes;
        assert.deepEqual(await handedIn(n, w), { said: KNOWN, own: [], other: [], cost: 1 }, `${what}, room ${bytes}`);
        assert.equal(ownEdge(n), mine, what);
        assert.equal(mine.stemsWait.size, 0, `nothing waits for that edge: ${what}`);
      }
      assert.deepEqual([n.peers.stem.size, eventsOf(n, 'stem').length], was, `no stem event: ${what}`);
      assert.ok(heldOf(n, w) === held && held.edge === edge && held.timer === timer && held.slot === slot, `held as it was: ${what}`);
      assert.deepEqual([inOpen(n, w), n.faults()], [false, []], what);
    }
  });
}
