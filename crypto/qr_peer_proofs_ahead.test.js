// A node that catches up does not stand still while proofs are checked (crypto/qr/peer.js
// #proofsAhead, #take, #rest): the proofs of the blocks that wait their turn are checked ahead,
// off the node's one thread (QNode.workAhead), and the node goes on greeting and answering its
// peers meanwhile; the blocks are then taken a few at a time, without a run of the verifier for
// each proof, and a wallet link on the same machine is answered all the while.
import test from 'node:test';
import assert from 'node:assert/strict';

import { PEER, PEER_MSG as T, peerFrame, peerSay, shortBlock } from './qr/peer.js';
import { HASH_AHEAD, HASH_AHEAD_DROP, HASH_AHEAD_LATER } from './qr/ledger.js';
import { SEATS_AHEAD_MOST } from './qr/node.js';
import { REPLACE_MIN_RAISE_RHO } from './qr/params.js';
import { HEADER_AHEAD_MS, shareFloorTier, shareTopTier, headerTier, meetsWork, tierWork, blockWork } from './qr/share_dag.js';
import { blockBody, decodeHeader, headerId, tierRoots } from './qr/block.js';
import { attackDagWire, attackHeader, attackNodeBlock, attackQTx, attackServed, devShareHash, honestDagShare, referenceProofWire, referenceVerifySpend, referenceVerifyLock, referenceVerifyBatch, referenceVerifyClaim } from './qr/dev_kit.js';
import { pause, settled, same, newClock, closePeers, peerNode, join, part, rogue, peerTime } from './qr_dev/peer_kit.js';

test.after(closePeers);

const REF = { spend: referenceVerifySpend, lock: referenceVerifyLock, batch: referenceVerifyBatch, claim: referenceVerifyClaim };

const tipOf = (x) => ({ t: T.tip, tip: x.node.tip.id, height: x.node.height, work: x.node.work });
const headersOf = (x, from) => ({ t: T.headers, from, headers: x.node.headers(from, x.node.height) });
const asks = (r) => r.asked(T.getHeaders).length;
const blockAsks = (r) => r.asked(T.getBlocks);
// Answer what the rogue was last asked for with x's blocks (`bend`: what becomes of each).
const give = (r, x, bend = (served) => served) => {
  const { from, count } = blockAsks(r).at(-1);
  for (let h = from; h < from + count; h++) r.raw(peerFrame(peerSay.block(h, bend(x.node.serve(h), h))));
};

// Three spends, one after another, each named by one block and held by the next, and a block
// on top. Returns the first of these blocks (it holds no transaction).
function spends(h, coins) {
  let first = null;
  for (const coin of coins) {
    assert.deepEqual(h.node.submitTx(h.spend(coin)), { ok: true });
    first ??= h.mine();
    h.mineHeld();
  }
  h.mine();
  return first;
}
// A node with a chain that holds proofs: three claims in one block, three spends in the next
// blocks, and `more` blocks with none.
async function source(clock, more = 0) {
  const h = await peerNode(clock);
  spends(h, h.fund(3));
  for (let i = 0; i < more; i++) h.mine();
  return h;
}
// A way to check ahead that the test holds: each list waits until it is let go. `refuses`: a
// kind of proof it says does not verify. `stops`: how often a check was told to stop (it goes
// on all the same, and ends when the test lets it go).
function gated(refuses = null) {
  const gate = {
    lists: [],
    stops: 0,
    free: () => {
      for (const list of gate.lists) list.free();
    },
    proofsAhead: (items) => {
      let done;
      const made = new Promise((resolve) => { done = resolve; });
      made.stop = () => { gate.stops += 1; };
      let held = true;
      gate.lists.push({
        items,
        free: () => {
          if (!held) return;
          held = false;
          let n = 0;
          while (n < items.length && items[n].kind !== refuses && REF[items[n].kind](items[n].pub, items[n].proof).ok === true) n += 1;
          done(n);
        },
      });
      return made;
    },
  };
  return gate;
}
const kinds = (gate) => gate.lists.map((list) => list.items.map((i) => i.kind));

// Two nodes level with each other and parted, the first with three coins to spend: what it
// mines next is less than one stretch of a sync, so its proofs come in one list.
async function level(clock, { refuses = null, node = {}, ...more } = {}) {
  const h = await peerNode(clock);
  const coins = h.fund(3);
  const gate = gated(refuses);
  const n = await peerNode(clock, { ...more, node: { proofsAhead: gate.proofsAhead, ...node } });
  await join(n, h);
  await settled(() => {
    gate.free();
    return same(n, h) && n.peers.sync === null;
  }, 'level');
  await part(n, h);
  assert.deepEqual([n.faults(), gate.stops], [[], 0]);
  gate.lists.length = 0;
  return { h, n, gate, coins, base: n.node.height };
}
// Does a verdict made ahead still wait in the node? The proofs of h's blocks past the node's
// tip are checked ahead once more: a proof whose verdict waits is passed over, and is not
// among those made. [made now, proofs the blocks hold].
async function unasked(n, h, gate) {
  const at = n.node.height;
  const checked = n.node.checkHeaders(h.node.headers(at + 1, h.node.height), at);
  assert.equal(checked.ok, true, checked.reason);
  const served = Array.from({ length: h.node.height - at }, (_, i) => h.node.serve(at + 1 + i));
  const before = gate.lists.length;
  const handle = n.node.workAhead(checked.run, 0, served);
  let over = false;
  handle.ready.then(() => { over = true; });
  await settled(() => {
    for (const list of gate.lists.slice(before)) list.free();
    return over;
  }, 'checked once more');
  gate.lists.length = before;
  const { made } = handle;
  handle.drop();
  return [made, served.reduce((sum, { body }) => sum + body.items.length, 0)];
}

test('while the proofs of a sync are checked the node greets and answers its peers, and it takes the blocks with no run of the verifier', async () => {
  const clock = newClock();
  const h = await source(clock);
  const gate = gated();
  const n = await peerNode(clock, { node: { proofsAhead: gate.proofsAhead } });
  await join(n, h);
  await settled(() => gate.lists.length === 1, 'the proofs handed over');
  // The blocks before the stretch with the first proof are taken (a stretch with no proof has
  // none to hand over); the stretch with proofs waits, and no verifier has run.
  const at = n.node.height;
  assert.ok(gate.lists[0].items.length >= 3 && at < h.node.height, 'the proofs of the stretch that came, in one list');
  assert.equal(n.calls.n, 0);
  // Meanwhile: another node dials in and is greeted, and a peer that asks for headers is answered.
  const other = await peerNode(clock);
  await join(other, n);
  const r = await rogue(n, { from: '127.0.44.1' });
  r.send({ t: T.getHeaders, locator: [{ height: 0, id: n.node.genesis.id }] });
  await settled(() => r.got.some((m) => m.t === T.headers), 'answered while the proofs are checked');
  await pause(50);
  assert.deepEqual([n.node.height, n.calls.n, gate.lists.length], [at, 0, 1], 'one check at a time, and the blocks wait for it');
  // The check ends: the blocks are taken.
  await settled(() => {
    gate.free();
    return same(n, h);
  }, 'the chain');
  assert.equal(n.calls.n, 0, 'no run of the verifier for a proof checked ahead');
  assert.deepEqual(kinds(gate).flat(), ['claim', 'claim', 'claim', 'spend', 'spend', 'spend'], 'every proof of the chain was checked ahead, once and in order');
  assert.deepEqual([n.faults(), gate.stops], [[], 0]);
  assert.equal(n.peers.sync, null);
});

test('the node says whether blocks for its tip wait to be taken: not before a sync, while their proofs are checked, and no more once a block came another way', async () => {
  const clock = newClock();
  const h = await source(clock);
  const gate = gated();
  const n = await peerNode(clock, { node: { proofsAhead: gate.proofsAhead } });
  assert.equal(n.peers.checkingAhead(), false);
  await join(n, h);
  await settled(() => gate.lists.length === 1, 'the proofs handed over');
  assert.deepEqual([n.peers.sync !== null, n.peers.checkingAhead()], [true, true]);
  // A block of the node's own on its tip: the blocks that wait no longer go there.
  n.mine();
  assert.equal(n.peers.checkingAhead(), false);
  gate.free();
});

test('a pool\'s node whose node above goes and is linked again while that node\'s blocks are checked keeps the check: nothing is handed over a second time, and the blocks are taken when it ends', async () => {
  const clock = newClock();
  const h = await source(clock);
  const gate = gated();
  // (With this bound a stretch is asked for only when none waits, so each is a whole one.)
  const n = await peerNode(clock, { limits: { syncAheadBytes: 1 }, node: { proofsAhead: gate.proofsAhead }, nodeAbove: h.key });
  await join(n, h);
  await settled(() => gate.lists.length === 1, 'the proofs handed over');
  // The three claims are in one block of the stretch that is checked, past the first blocks taken
  // of it: were the rest of the stretch let go between two takes, they would be checked again.
  const at = n.node.height;
  const claims = 1 + Array.from({ length: h.node.height }, (_, i) => h.node.serve(i + 1).body.items.length).indexOf(3);
  assert.ok(claims > at + PEER.takeBlocks && claims <= at + PEER.maxBlocksAsk, `the claims in block ${claims}, the node at ${at}`);
  await part(n, h);
  await join(n, h);
  await pause(150);
  assert.deepEqual([gate.lists.length, gate.stops, n.peers.checkingAhead()], [1, 0, true]);
  // (More than one stretch may come: each has its own check, and none is of the first's blocks again.)
  await settled(() => {
    gate.free();
    return same(n, h);
  }, 'the blocks taken');
  assert.deepEqual([gate.stops, n.faults()], [0, []]);
  assert.deepEqual(kinds(gate).flat(), ['claim', 'claim', 'claim', 'spend', 'spend', 'spend'], 'every proof handed over once');
});

test('a pool\'s node that took a block of its own while its node above\'s blocks were checked asks that node again: it is on that node\'s chain with no new block and no new link', async () => {
  const clock = newClock();
  const h = await source(clock, 1);
  const gate = gated();
  const n = await peerNode(clock, { node: { proofsAhead: gate.proofsAhead }, nodeAbove: h.key });
  await join(n, h);
  await settled(() => gate.lists.length === 1, 'the proofs handed over');
  assert.ok(h.node.height >= 2);
  n.mine();
  await settled(() => {
    gate.free();
    return same(n, h);
  }, 'the node above\'s chain taken');
  assert.deepEqual(n.faults(), []);
});

test('blocks that came are taken when their check ends, though the peer that gave them has gone', async () => {
  const clock = newClock();
  const h = await source(clock);
  const gate = gated();
  const n = await peerNode(clock, { node: { proofsAhead: gate.proofsAhead } });
  await join(n, h);
  await settled(() => gate.lists.length === 1, 'the proofs handed over');
  const at = n.node.height;
  // The one peer of the sync goes. The blocks it gave wait for their check still.
  await part(n, h);
  await pause(50);
  assert.deepEqual([n.node.height, n.calls.n, n.faults(), gate.lists.length, gate.stops], [at, 0, [], 1, 0]);
  // (More than one stretch may have come: each has its own check.)
  await settled(() => {
    gate.free();
    return n.node.height > at && n.peers.sync === null;
  }, 'the blocks that came taken, and the sync over');
  assert.deepEqual([n.calls.n, n.faults()], [0, []]);
  // It comes again: what is left of the chain is taken.
  await join(n, h);
  await settled(() => {
    gate.free();
    return same(n, h);
  }, 'the chain');
  assert.equal(n.calls.n, 0);
});

test('blocks whose proofs do not verify are refused as before: the peer that gave them is hung up on, and the time of the check is its own', async () => {
  const clock = newClock();
  const time = peerTime();
  // This node's verifier, ahead or not, refuses every spend: the chain cannot be taken past
  // the first block with one.
  let own = 0;
  const refuse = () => {
    own += 1;
    return { ok: false, reason: 'refused' };
  };
  const { h, n, gate, coins, base } = await level(clock, { refuses: 'spend', node: { verifiers: { verifySpend: refuse } }, time });
  assert.equal(n.peers.checkTime.cost.cur, 0, 'the clock stood still: no check has cost anything');
  spends(h, coins);
  await join(n, h);
  await settled(() => gate.lists.length === 1, 'the proofs handed over');
  // The check takes five seconds of the node's clock.
  time.to(time.ms + 5000);
  assert.deepEqual([n.faults(), own], [[], 0]);
  gate.free();
  await settled(() => n.faults().length > 0, 'the fault');
  assert.deepEqual(n.faults(), ['sync:spend_proof:refused']);
  assert.equal(own, 1, 'the verifier itself refused the proof, once');
  assert.deepEqual(kinds(gate), [['spend', 'spend', 'spend']], 'each proof handed over once');
  assert.equal(n.node.height, base, 'the blocks taken with the one that did not hold are not taken');
  // The five seconds are charged: the next connection starts with that check to make up, and
  // the time for the peers the node dialled is as low as it goes.
  assert.equal(n.peers.checkTime.cost.cur, 5000);
  assert.equal(n.peers.checkTime.out.ms, -n.peers.limits.checkBurstMs);
});

// (The work ahead of a refused block is done once, whoever gives it.)
test('a block refused for a proof is checked ahead once: the next peer that gives it is hung up on for the same reason, with no proof handed over', async () => {
  const clock = newClock();
  const refuse = () => ({ ok: false, reason: 'refused' });
  const { h, n, gate, coins, base } = await level(clock, { refuses: 'spend', node: { verifiers: { verifySpend: refuse } } });
  spends(h, coins);
  for (const [i, from] of ['127.0.46.1', '127.0.47.1'].entries()) {
    const r = await rogue(n, { from });
    r.send(tipOf(h));
    await settled(() => asks(r) === 1, 'asked for headers');
    r.send(headersOf(h, base + 1));
    await settled(() => blockAsks(r).length === 1, 'asked for blocks');
    give(r, h);
    await settled(() => {
      gate.free();
      return r.closed !== null && n.peers.sync === null;
    }, 'hung up on');
    assert.deepEqual(n.faults(), Array(i + 1).fill('sync:spend_proof:refused'));
    assert.deepEqual([kinds(gate), n.node.height], [[['spend', 'spend', 'spend']], base], `peer ${i + 1}`);
  }
});

// Two level nodes, and a block on them mined with six seats that show no work. handed: the lists
// of seats the second node hands over to be hashed ahead. dial(): a peer that names that block as
// its tip. answer(r, served): what that peer was asked for and has not answered yet, with the block
// as `served`. opts: of the second node (level).
async function junkSeats(clock, opts = {}) {
  const { h, n } = await level(clock, opts);
  const { node } = h;
  const at = node.height + 1;
  const timeMs = node.tip.timeMs + 90_000n;
  clock.ms = timeMs;
  const seat = honestDagShare({ dag: node.dag, keys: h.keys, tier: 1, template: { ...node.block(node.height).template } }).wire;
  const junk = [];
  for (let i = 1n; junk.length < 6; i += 1n) {
    const header = attackHeader(seat.header, 'nonce', (v) => v + i);
    if (!meetsWork(devShareHash(header), tierWork(headerTier(header)))) junk.push({ ...seat, header });
  }
  const { block } = attackNodeBlock({ node, keys: h.keys, timeMs, tier: shareTopTier(node.dag.bitsRule(node.tip, timeMs)) }, 'seats', () => junk);
  const truth = { coinbase: block.coinbase, template: block.template, shares: block.shares, seats: block.seats, next: block.next, body: blockBody(block.txs, referenceProofWire) };
  const handed = [];
  const hashesAhead = n.node.hashesAhead.bind(n.node);
  n.node.hashesAhead = (headers, onto, onTurn) => {
    // (A list of seats goes onto nothing; a peer's headers do.)
    if (onto === undefined) handed.push(headers.map((b) => b.toString('hex')));
    return hashesAhead(headers, onto, onTurn);
  };
  const dial = async (from) => {
    const r = await rogue(n, { from });
    r.told = [0, 0];
    r.send({ t: T.tip, tip: headerId(block.header), height: at, work: node.work + blockWork(decodeHeader(block.header).bits) });
    return r;
  };
  const answer = (r, served = truth) => {
    if (r.closed !== null) return;
    for (; r.told[0] < asks(r); r.told[0] += 1) r.send({ t: T.headers, from: at, headers: [block.header] });
    for (; r.told[1] < blockAsks(r).length; r.told[1] += 1) r.raw(peerFrame(peerSay.block(at, served)));
  };
  return { h, n, block, truth, header: block.header, handed, every: junk.map((s) => s.header.toString('hex')), dial, answer };
}

// (Owner ruling, 22 Dec 2026: the seats of a block are hashed ahead once, whoever gives it.)
test('a block mined with junk seats that several peers give, at once or one after another, has its seats hashed ahead once in all, and each peer that gives it is hung up on', async () => {
  for (const together of [true, false]) {
    const { n, handed, every, dial, answer } = await junkSeats(newClock());
    const base = n.node.height;
    const froms = ['127.0.52.1', '127.0.53.1', '127.0.54.1'];
    for (const group of together ? [froms] : froms.map((from) => [from])) {
      const rs = [];
      for (const from of group) rs.push(await dial(from));
      await settled(() => {
        for (const r of rs) answer(r);
        return rs.every((r) => r.closed !== null) && n.peers.sync === null;
      }, 'hung up on');
      assert.deepEqual(handed, [every], together ? 'at once' : group[0]);
    }
    assert.deepEqual([n.faults(), n.node.height], [Array(3).fill('sync:seat:share_work'), base]);
  }
});

test('changed copies of a block mined with junk seats buy no hash at all, whichever part is untrue, its body too; the block as it is has its seats hashed ahead once', async () => {
  const { h, n, truth, header, handed, every, dial, answer } = await junkSeats(newClock());
  const base = n.node.height;
  // (A block of this chain with transactions: its body is another's, but can be read.)
  const full = Array.from({ length: base }, (_, i) => h.node.serve(i + 1)).find(({ body }) => body.items.length > 0);
  const other = attackServed(truth, 'body', () => full.body);
  const copies = [
    [attackServed(truth, 'shares', (shares) => [...shares, { header, coinbase: truth.coinbase, template: truth.template }]), /^sync:dag_root$/, []],
    [attackServed(truth, 'coinbase', (cb) => ({ ...cb, more: 1n })), /^sync:block_parts$/, []],
    [attackServed(truth, 'body', () => attackServed(full, 'core', (core) => core.subarray(1)).body), /^sync:malformed:/, []],
    [other, /^sync:block_template$/, []],
    [other, /^sync:block_template$/, []],
    [truth, /^sync:seat:share_work$/, [every]],
  ];
  for (const [i, [served, reason, lists]] of copies.entries()) {
    const r = await dial(`127.0.${60 + i}.1`);
    await settled(() => {
      answer(r, served);
      return r.closed !== null && n.peers.sync === null;
    }, `copy ${i} refused`);
    assert.equal(n.faults().length, i + 1);
    assert.match(n.faults()[i], reason);
    assert.deepEqual(handed, lists, `copy ${i}`);
  }
  assert.equal(n.node.height, base);
});

// How often this node has judged a block since this was last asked. From then on, on the node's
// clock (which stands still but for this): each take of blocks of a sync, and each block that
// comes fresh, lasts `cost.ms`; and the reading of blocks in workAhead lasts `cost.read`, spent
// before any work begins. So what a peer is charged for each can be told.
function watched(n, time, cost) {
  const { payout } = n.node;
  const applyBlock = payout.applyBlock.bind(payout);
  let times = 0;
  payout.applyBlock = (...args) => {
    times += 1;
    return applyBlock(...args);
  };
  for (const [name, part] of [['syncChain', 'ms'], ['acceptBlock', 'ms'], ['workAhead', 'read']]) {
    const own = n.node[name].bind(n.node);
    n.node[name] = (...args) => {
      time.ms += cost[part];
      return own(...args);
    };
  }
  return () => {
    const did = times;
    times = 0;
    return did;
  };
}

// (Each peer comes from an address of its own, and first makes up what a new connection owes.)
test('a block mined with junk seats is judged for the first peer that gives it alone: each peer after it is hung up on for the same fault and charged the same way, with no hash made and no verifier run', async () => {
  const hashed = [];
  const offered = [];
  const shareHash = (header) => {
    hashed.push(header);
    return devShareHash(header);
  };
  for (const mark of Object.getOwnPropertySymbols(devShareHash)) Object.defineProperty(shareHash, mark, { value: devShareHash[mark] });
  Object.defineProperty(shareHash, HASH_AHEAD, { value: (list) => { offered.push(list.length); return list.length; } });
  const time = peerTime();
  const { n, handed, every, dial, answer } = await junkSeats(newClock(), { time, node: { shareHash } });
  const base = n.node.height;
  const runs = n.calls.n;
  const cost = { ms: 0, read: 0 };
  const judged = watched(n, time, cost);
  assert.equal(n.peers.checkTime.cost.cur, 0);
  for (const [i, from] of ['127.0.71.1', '127.0.72.1', '127.0.73.1'].entries()) {
    // (More for each: the dearest of late is what the node keeps.)
    cost.ms = 40 + 10 * i;
    cost.read = 5 + i;
    hashed.length = 0;
    offered.length = 0;
    const r = await dial(from);
    time.to(time.ms + 3000);
    await settled(() => {
      answer(r);
      return r.closed !== null && n.peers.sync === null;
    }, `peer ${i + 1} hung up on`);
    assert.deepEqual([n.faults(), judged(), n.peers.checkTime.cost.cur], [Array(i + 1).fill('sync:seat:share_work'), i === 0 ? 1 : 0, cost.ms + cost.read], `peer ${i + 1}`);
    if (i > 0) assert.deepEqual([hashed, offered], [[], []], `peer ${i + 1}`);
  }
  assert.deepEqual([handed, n.calls.n, n.node.height], [[every], runs, base]);
});

test('a block refused for a proof is judged for the first peer that gives it alone: each peer after it is hung up on for the same fault and charged the same way, with no verifier run', async () => {
  let runs = 0;
  const verifySpend = () => {
    runs += 1;
    return { ok: false, reason: 'refused' };
  };
  const time = peerTime();
  const { h, n, gate, coins, base } = await level(newClock(), { refuses: 'spend', node: { verifiers: { verifySpend } }, time });
  spends(h, coins);
  // (The block before the refused one holds, and is judged each time.)
  assert.deepEqual([1, 2].map((i) => h.node.serve(base + i).body.items.length), [0, 1]);
  const cost = { ms: 0, read: 0 };
  const judged = watched(n, time, cost);
  for (const [i, from] of ['127.0.74.1', '127.0.75.1', '127.0.76.1'].entries()) {
    cost.ms = 40 + 10 * i;
    cost.read = 5 + i;
    const r = await rogue(n, { from });
    r.send(tipOf(h));
    time.to(time.ms + 3000);
    await settled(() => asks(r) === 1, 'asked for headers');
    r.send(headersOf(h, base + 1));
    await settled(() => blockAsks(r).length === 1, 'asked for blocks');
    give(r, h);
    await settled(() => {
      gate.free();
      return r.closed !== null && n.peers.sync === null;
    }, 'hung up on');
    assert.deepEqual([n.faults(), judged(), n.peers.checkTime.cost.cur], [Array(i + 1).fill('sync:spend_proof:refused'), i === 0 ? 2 : 1, cost.ms + cost.read], `peer ${i + 1}`);
    assert.deepEqual([runs, kinds(gate), n.node.height], [1, [['spend', 'spend', 'spend']], base], `peer ${i + 1}`);
  }
});

// A mined block as a peer serves it for a sync.
const servedOf = (block) => ({ coinbase: block.coinbase, template: block.template, shares: block.shares, seats: block.seats, next: block.next, body: blockBody(block.txs, referenceProofWire) });
const blockEvents = (n) => n.events.filter((e) => e.type === 'block');
const syncEvents = (n) => n.events.filter((e) => e.type === 'sync');
const hungUp = (r) => settled(() => r.closed !== null, 'hung up on');
// A peer from this address, on a node whose clock the test holds (`time`), that has made up what
// a new connection owes.
async function paidUp(n, from, time) {
  const r = await rogue(n, { from });
  time.to(time.ms + 3000);
  return r;
}
// Such a peer tells this block, on the node's tip, fresh: in short form, and gives each part the
// node asks for (of `parts`: the block's own unless given). Returns once the node has judged it.
async function freshFrom(n, block, from, time, parts = block) {
  const r = await paidUp(n, from, time);
  const seen = blockEvents(n).length;
  const txs = servedOf(parts).body.items;
  r.send(shortBlock(block, referenceProofWire, n.node.height + 1, n.node.work + blockWork(decodeHeader(block.header).bits)));
  let told = 0;
  await settled(() => {
    for (; r.closed === null && told < r.asked(T.getParts).length; told += 1) {
      const ask = r.asked(T.getParts)[told];
      r.send(peerSay.parts(ask.id, ask.shares.map((i) => parts.shares[i]), ask.txs.map((i) => txs[i]), ask.seats.map((i) => parts.seats[i])));
    }
    return blockEvents(n).length > seen;
  }, 'judged fresh');
  return r;
}
// Such a peer names this block as its tip and gives it in a sync, as `served`. Returns once that
// sync is over.
async function syncFrom(n, block, from, time, served = servedOf(block)) {
  const r = await paidUp(n, from, time);
  const at = n.node.height + 1;
  const seen = syncEvents(n).length;
  const told = [0, 0];
  r.send({ t: T.tip, tip: headerId(block.header), height: at, work: n.node.work + blockWork(decodeHeader(block.header).bits) });
  await settled(() => {
    for (; r.closed === null && told[0] < asks(r); told[0] += 1) r.send({ t: T.headers, from: at, headers: [block.header] });
    for (; r.closed === null && told[1] < blockAsks(r).length; told[1] += 1) r.raw(peerFrame(peerSay.block(at, served)));
    return syncEvents(n).length > seen && n.peers.sync === null;
  }, 'the sync over');
  return r;
}

test('a block mined with junk seats that comes fresh is judged for the first peer that gives it alone: each is hung up on and charged the time its copy took, the later ones with no seat hashed; the honest block is then taken, and costs its giver nothing', async () => {
  const hashed = [];
  const offered = [];
  const shareHash = (header) => {
    hashed.push(header.toString('hex'));
    return devShareHash(header);
  };
  for (const mark of Object.getOwnPropertySymbols(devShareHash)) Object.defineProperty(shareHash, mark, { value: devShareHash[mark] });
  Object.defineProperty(shareHash, HASH_AHEAD, { value: (list) => { offered.push(list.length); return list.length; } });
  const time = peerTime();
  const { h, n, block, handed } = await junkSeats(newClock(), { time, node: { shareHash } });
  const base = n.node.height;
  const runs = n.calls.n;
  const cost = { ms: 0, read: 0 };
  const judged = watched(n, time, cost);
  assert.equal(n.peers.checkTime.cost.cur, 0);
  for (const [i, from] of ['127.0.81.1', '127.0.82.1', '127.0.83.1'].entries()) {
    // (More for each: the dearest of late is what the node keeps.)
    cost.ms = 40 + 10 * i;
    hashed.length = 0;
    offered.length = 0;
    await hungUp(await freshFrom(n, block, from, time));
    assert.deepEqual([n.faults(), judged(), n.peers.checkTime.cost.cur], [Array(i + 1).fill('block:seat:share_work'), i === 0 ? 1 : 0, cost.ms], `peer ${i + 1}`);
    // (Not the block's own header either: the node keeps the hash it made of it for the first.)
    if (i > 0) assert.deepEqual([hashed, offered], [[], []], `peer ${i + 1}`);
  }
  assert.deepEqual([handed, n.calls.n, n.node.height, n.peers.sync], [[], runs, base, null]);
  cost.ms = 500;
  const good = await freshFrom(n, h.mine().block, '127.0.84.1', time);
  assert.ok(same(n, h));
  assert.deepEqual([n.faults().length, good.closed, n.peers.checkTime.cost.cur], [3, null, 60]);
});

test('a block with a proof that fails that comes fresh is judged for the first peer that gives it alone: each is hung up on and charged the time its copy took, the later ones with no verifier run; the honest block is then taken, and costs its giver nothing', async () => {
  const time = peerTime();
  const { h, n, coins } = await level(newClock(), { time });
  // The spend the next block holds, and that block with another spend's proof on it.
  const tx = h.spend(coins[0]);
  const again = h.spend(coins[1]);
  assert.deepEqual(h.node.submitTx(tx), { ok: true });
  const naming = n.peers.acceptBlock(h.mine().block);
  assert.equal(naming.ok, true, naming.reason);
  const base = n.node.height;
  const bent = attackQTx(tx, 'proof', () => again.proof);
  const roots = tierRoots(blockBody([bent], referenceProofWire));
  const timeMs = h.node.tip.timeMs + 90_000n;
  h.clock.ms = timeMs;
  const mined = attackNodeBlock({ node: h.node, keys: h.keys, timeMs, tier: shareTopTier(h.node.dag.bitsRule(h.node.tip, timeMs)) }, 'template', (t) => ({ ...t, coreRoot: roots.core, deliveryRoot: roots.delivery, proofRoot: roots.proof }));
  assert.equal(mined.txs.length, 1);
  const bad = attackDagWire(mined.block, 'txs', () => [bent]);
  const runs = n.calls.n;
  const cost = { ms: 0, read: 0 };
  const judged = watched(n, time, cost);
  assert.equal(n.peers.checkTime.cost.cur, 0);
  for (const [i, from] of ['127.0.85.1', '127.0.86.1', '127.0.87.1'].entries()) {
    cost.ms = 40 + 10 * i;
    await hungUp(await freshFrom(n, bad, from, time));
    // (The proof is another spend's: the verifier says it is not bound to this one.)
    assert.deepEqual([n.faults(), judged(), n.peers.checkTime.cost.cur], [Array(i + 1).fill('block:spend_proof:binding'), i === 0 ? 1 : 0, cost.ms], `peer ${i + 1}`);
    assert.deepEqual([n.calls.n, n.node.height], [runs + 1, base], `peer ${i + 1}`);
  }
  cost.ms = 500;
  const honest = h.mineHeld();
  assert.deepEqual(honest.txs, [tx]);
  const good = await freshFrom(n, honest.block, '127.0.88.1', time);
  assert.ok(same(n, h));
  assert.deepEqual([n.faults().length, good.closed, n.peers.checkTime.cost.cur], [3, null, 60]);
});

test('a block refused when it came fresh is refused from memory in a sync, and the time it took to read is charged to the peer that gave it there; and fresh once more', async () => {
  const time = peerTime();
  const { n, block, handed } = await junkSeats(newClock(), { time });
  const base = n.node.height;
  const cost = { ms: 0, read: 0 };
  const judged = watched(n, time, cost);
  const faults = [];
  // (In the sync nothing but the reading takes time.)
  for (const [i, [give, ms, read, fault]] of [[freshFrom, 40, 0, 'block:seat:share_work'], [syncFrom, 0, 55, 'sync:seat:share_work'], [freshFrom, 70, 0, 'block:seat:share_work']].entries()) {
    Object.assign(cost, { ms, read });
    await hungUp(await give(n, block, `127.0.${89 + i}.1`, time));
    faults.push(fault);
    assert.deepEqual([n.faults(), judged(), n.peers.checkTime.cost.cur], [faults, i === 0 ? 1 : 0, ms + read], `peer ${i + 1}`);
  }
  assert.deepEqual([handed, n.node.height], [[], base]);
});

// h mines a block that seats a share dated ahead of the clock (made and taken with the clock as
// far as that share), and the clock is then set to the block's own time. come: the share's time.
function lateSeat(h) {
  const { node, clock } = h;
  const timeMs = node.tip.timeMs + 90_000n;
  const come = timeMs + 200_000n;
  assert.ok(come > timeMs + HEADER_AHEAD_MS);
  const early = honestDagShare({ dag: node.dag, keys: h.keys, tier: shareFloorTier(node.dag.bitsRule(node.tip, come)), timeMs: come, template: { ...node.block(node.height).template } });
  clock.ms = come;
  const { block } = h.mine({ pool: false, seats: [early] });
  assert.deepEqual([block.seats.length, decodeHeader(block.header).timeMs], [1, timeMs]);
  clock.ms = timeMs;
  return { block, come };
}

test('a block refused in a sync for a seat dated ahead of the clock costs its giver the time it took, with no fault and no hanging up; when the clock has come the same block from the same peer is taken', async () => {
  const clock = newClock();
  const time = peerTime();
  const { h, n, base } = await level(clock, { time });
  const { come } = lateSeat(h);
  const cost = { ms: 70, read: 5 };
  const judged = watched(n, time, cost);
  assert.equal(n.peers.checkTime.cost.cur, 0);
  const r = await rogue(n, { from: '127.0.92.1' });
  const before = syncEvents(n).length;
  r.send(tipOf(h));
  await settled(() => asks(r) === 1, 'asked for headers');
  r.send(headersOf(h, base + 1));
  await settled(() => blockAsks(r).length === 1, 'asked for blocks');
  give(r, h);
  await settled(() => syncEvents(n).length > before && n.peers.sync === null, 'refused');
  assert.deepEqual(syncEvents(n).slice(before).map((e) => [e.ok, e.reason]), [[false, 'seat:share_time_ahead']]);
  assert.deepEqual([n.faults(), r.closed, judged(), n.node.height, n.peers.checkTime.cost.cur], [[], null, 1, base, 75]);
  // The clock comes, and the peer's tip moves (it is asked nothing more until then).
  Object.assign(cost, { ms: 0, read: 0 });
  clock.ms = come;
  h.mine();
  time.to(time.ms + 3000);
  r.send(tipOf(h));
  await settled(() => asks(r) === 2, 'asked for headers again');
  r.send(headersOf(h, base + 1));
  await settled(() => blockAsks(r).length === 2, 'asked for the blocks again');
  assert.equal(blockAsks(r)[1].from, base + 1);
  give(r, h);
  await settled(() => same(n, h) && n.peers.sync === null, 'the chain');
  assert.deepEqual([n.faults(), r.closed, n.peers.checkTime.cost.cur], [[], null, 75]);
});

test('a block that comes fresh and is refused for a seat dated ahead of the clock costs its giver the time it took, with no fault and no hanging up; when the clock has come the same block from the same peer is taken', async () => {
  const clock = newClock();
  const time = peerTime();
  const { h, n, base } = await level(clock, { time });
  const { block, come } = lateSeat(h);
  const cost = { ms: 80, read: 0 };
  const judged = watched(n, time, cost);
  const r = await freshFrom(n, block, '127.0.93.1', time);
  assert.deepEqual(blockEvents(n).map((e) => [e.ok, e.reason]), [[false, 'seat:share_time_ahead']]);
  assert.deepEqual([n.faults(), r.closed, judged(), n.node.height, n.peers.checkTime.cost.cur], [[], null, 1, base, 80]);
  // The node asks that peer for its chain. By the time the block comes that way its time has come.
  cost.ms = 0;
  await settled(() => asks(r) === 1, 'asked for headers');
  clock.ms = come;
  r.send(headersOf(h, base + 1));
  await settled(() => blockAsks(r).length === 1, 'asked for blocks');
  give(r, h);
  await settled(() => same(n, h) && n.peers.sync === null, 'the block taken');
  assert.deepEqual([n.faults(), r.closed, n.peers.checkTime.cost.cur], [[], null, 80]);
});

// (Owner ruling: a branch may be most of it other peers' blocks.)
test('a block that completes a branch, refused when the branch is judged, does not charge the peer that gave it fresh the time that took, and no one is at fault', async () => {
  const clock = newClock();
  const time = peerTime();
  const { h, n } = await level(clock, { time });
  // The node's own next block, and a branch beside it: its first block seats a share dated ahead
  // of the clock, its second commits that share.
  n.mine();
  const { block: first, come } = lateSeat(h);
  clock.ms = come;
  const { block: second } = h.mine({ pool: false });
  clock.ms = decodeHeader(second.header).timeMs;
  assert.ok(come > clock.ms + HEADER_AHEAD_MS);
  const held = n.peers.acceptBlock(first);
  assert.deepEqual([held.ok, held.side], [true, true], held.reason);
  const { tip } = n.node;
  watched(n, time, { ms: 80, read: 0 });
  assert.equal(n.peers.checkTime.cost.cur, 0);
  const r = await freshFrom(n, second, '127.0.99.1', time);
  assert.deepEqual(blockEvents(n).map((e) => [e.ok, e.reason]), [[false, 'reorg_refused:seat:share_time_ahead']]);
  assert.deepEqual([n.faults(), r.closed, n.peers.checkTime.cost.cur, n.node.tip.id], [[], null, 0, tip.id]);
});

// h's first two blocks past the one it shares with n, and n's own beside them: a heavier branch n
// cannot take yet, for its first block seats a share dated ahead of the clock (until `come`).
function lateBranch(n, h) {
  n.mine();
  const { block: first, come } = lateSeat(h);
  h.clock.ms = come;
  const { block: second } = h.mine({ pool: false });
  h.clock.ms = decodeHeader(second.header).timeMs;
  return { first, second, come };
}
// This peer, asked for headers for the `nth` time, gives x's chain from this height on, and its blocks.
// Returns what the sync said, once it is over.
async function gives(n, r, x, from, nth = 1) {
  await settled(() => asks(r) === nth, 'asked for headers');
  const before = syncEvents(n).length;
  const had = blockAsks(r).length;
  r.send(headersOf(x, from));
  await settled(() => blockAsks(r).length > had, 'asked for blocks');
  give(r, x);
  await settled(() => syncEvents(n).length > before && n.peers.sync === null, 'the sync over');
  return syncEvents(n).slice(before).map((e) => [e.ok, e.reason]);
}

test('a branch refused a moment ago, given in a sync on the same tip, is not judged again and costs its giver nothing; when its time has come it is taken, and costs its giver nothing', async () => {
  const clock = newClock();
  const time = peerTime();
  const { h, n, base } = await level(clock, { time });
  const { first, second, come } = lateBranch(n, h);
  assert.equal(n.peers.acceptBlock(first).side, true);
  const { tip } = n.node;
  const cost = { ms: 80, read: 0 };
  const judged = watched(n, time, cost);
  const r = await freshFrom(n, second, '127.0.99.1', time);
  assert.deepEqual(blockEvents(n).map((e) => [e.ok, e.reason]), [[false, 'reorg_refused:seat:share_time_ahead']]);
  assert.ok(judged() > 0, 'the branch was judged');
  // The node asks that peer for its chain.
  assert.deepEqual(await gives(n, r, h, base + 1), [[false, 'reorg_tried']]);
  assert.deepEqual([judged(), n.faults(), r.closed, n.peers.checkTime.cost.cur, n.node.tip.id], [0, [], null, 0, tip.id]);
  // Its time has come, and more than the wait has passed.
  clock.ms = come;
  const other = await paidUp(n, '127.0.100.1', time);
  other.send(tipOf(h));
  assert.deepEqual(await gives(n, other, h, base + 1), [[true, undefined]]);
  assert.ok(same(n, h));
  assert.deepEqual([n.faults(), other.closed, n.peers.checkTime.cost.cur], [[], null, 0]);
});

// (A refusal that can name a fault of the node itself is no verdict on the branch. Its first giver is
// hung up on, as before; an answer for which nothing was judged names no one's fault.)
test('a branch refused once for a reason that can be the node\'s own fault: a second peer that gives it within 30 s is not hung up on, not held off and not charged, and nothing is judged; after 30 s, or when the tip has moved, the branch is tried again and taken', async () => {
  const faults = [
    // (What is thrown while the branch's first block is judged.)
    ['malformed:x', false, (n, fault, first) => {
      const { dag } = n.node;
      const rule = dag.checkBlock;
      dag.checkBlock = (block, ...more) => {
        if (fault.on && block.header.equals(first.header)) {
          fault.on = false;
          throw new Error('x');
        }
        return rule.call(dag, block, ...more);
      };
    }],
    // (Public inputs of the payment in its second block that the node could not write.)
    ['spend_proof:public_inputs', true, () => {}],
  ];
  for (const [reason, pays, set] of faults) {
    for (const then of ['30 s', 'the tip']) {
      const say = reason + ', ' + then;
      const clock = newClock();
      const time = peerTime();
      const fault = { on: false };
      const verifySpend = (pub, proof) => {
        if (!fault.on) return referenceVerifySpend(pub, proof);
        fault.on = false;
        return { ok: false, reason: 'public_inputs' };
      };
      const { h, n, coins, base } = await level(clock, { time, node: { verifiers: { verifySpend } } });
      n.mine();
      if (pays) assert.deepEqual(h.node.submitTx(h.spend(coins[0])), { ok: true });
      const first = h.mine().block;
      const second = h.mine().block;
      assert.deepEqual([first.txs.length, second.txs.length], [0, pays ? 1 : 0], say);
      const { tip } = n.node;
      set(n, fault, first);
      fault.on = true;
      const cost = { ms: 0, read: 0 };
      const judged = watched(n, time, cost);
      const one = await paidUp(n, '127.0.120.1', time);
      one.send(tipOf(h));
      assert.deepEqual(await gives(n, one, h, base + 1), [[false, 'reorg_refused:' + reason]], say);
      await hungUp(one);
      assert.deepEqual([n.faults(), fault.on, n.node.tip.id, n.node.halted], [['sync:reorg_refused:' + reason], false, tip.id, null], say);
      assert.ok(judged() > 0, say);
      const heldOff = [...n.peers.falseUntil.keys()];
      assert.equal(heldOff.length, 1, say);
      // The second peer, at once: whatever its blocks take is not charged to it.
      cost.ms = 80;
      const two = await paidUp(n, '127.0.121.1', time);
      two.send(tipOf(h));
      assert.deepEqual(await gives(n, two, h, base + 1), [[false, 'reorg_tried']], say);
      assert.deepEqual([judged(), n.faults().length, two.closed, n.peers.checkTime.cost.cur, n.node.tip.id], [0, 1, null, 0, tip.id], say);
      assert.deepEqual([...n.peers.falseUntil.keys()], heldOff, say);
      cost.ms = 0;
      if (then === '30 s') {
        clock.ms += 30_000n;
        const three = await paidUp(n, '127.0.122.1', time);
        three.send(tipOf(h));
        assert.deepEqual(await gives(n, three, h, base + 1), [[true, undefined]], say);
        assert.equal(three.closed, null, say);
      } else {
        // (The node's tip moves, and that peer's chain goes on past it, all within a few ms.)
        const now = clock.ms;
        n.mine({ gapMs: 1n });
        while (h.node.work <= n.node.work) h.mine({ gapMs: 1n });
        assert.ok(clock.ms - now < 1_000n, say);
        two.send(tipOf(h));
        assert.deepEqual(await gives(n, two, h, base + 1, 2), [[true, undefined]], say);
      }
      assert.ok(same(n, h), say);
      assert.deepEqual([n.faults().length, two.closed, n.node.halted], [1, null, null], say);
    }
  }
});

// The developer hash, with the headers it was asked for one at a time and the length of each round
// it was offered ahead on the node's thread.
function countedHash() {
  const hashed = [];
  const offered = [];
  const shareHash = (header) => {
    hashed.push(header.toString('hex'));
    return devShareHash(header);
  };
  for (const mark of Object.getOwnPropertySymbols(devShareHash)) Object.defineProperty(shareHash, mark, { value: devShareHash[mark] });
  Object.defineProperty(shareHash, HASH_AHEAD, { value: (list) => { offered.push(list.length); return list.length; } });
  return { hashed, offered, shareHash };
}
// Seats of no honest block, on x's block at this height: three that show no work, and (late) one
// dated far ahead of the clock before them.
function strayList(x, height, late) {
  const { node } = x;
  const parent = node.at(height);
  const on = { dag: node.dag, keys: x.keys, parent, template: { ...node.block(height).template } };
  const seat = honestDagShare({ ...on, tier: 1 }).wire;
  const list = [];
  for (let i = 1n; list.length < 3; i += 1n) {
    const header = attackHeader(seat.header, 'nonce', (v) => v + i);
    if (!meetsWork(devShareHash(header), tierWork(headerTier(header)))) list.push({ ...seat, header });
  }
  const timeMs = x.clock.ms + 10_000_000n;
  if (late) list.unshift(honestDagShare({ ...on, timeMs, tier: shareFloorTier(node.dag.bitsRule(parent, timeMs)) }).wire);
  return list;
}
const hexOf = (seats) => seats.map((s) => s.header.toString('hex'));

test('an honest block told fresh with a seat list its template does not name costs no seat hash: each giver is hung up on and charged, though the first seat is dated ahead of the clock; the block as it is, is then taken', async () => {
  for (const late of [true, false]) {
    const { hashed, offered, shareHash } = countedHash();
    const time = peerTime();
    const { h, n, base } = await level(newClock(), { time, node: { shareHash } });
    const list = strayList(h, base, late);
    const { block } = h.mine({ pool: false });
    const told = attackDagWire(block, 'seats', () => list);
    const cost = { ms: 0, read: 0 };
    const judged = watched(n, time, cost);
    for (const [i, from] of ['127.0.101.1', '127.0.102.1', '127.0.103.1'].entries()) {
      cost.ms = 40 + 10 * i;
      const r = await freshFrom(n, told, from, time);
      assert.deepEqual(blockEvents(n).map((e) => [e.ok, e.reason]), Array(i + 1).fill([false, 'seat_root']), `peer ${i + 1}`);
      await hungUp(r);
      assert.deepEqual([n.faults(), judged(), n.peers.checkTime.cost.cur, n.node.height], [Array(i + 1).fill('block:seat_root'), 0, cost.ms, base], `peer ${i + 1}`);
      assert.deepEqual([offered, hexOf(list).filter((x) => hashed.includes(x))], [[], []], `peer ${i + 1}`);
    }
    const good = await freshFrom(n, block, '127.0.104.1', time);
    assert.ok(same(n, h));
    assert.deepEqual([n.faults().length, good.closed], [3, null]);
  }
});

test('a peer that gives a sync a block with a seat list its template does not name is hung up on, with no seat hashed: the peer whose headers they are is asked on, and the chain is taken though its tip does not move', async () => {
  for (const late of [true, false]) {
    const clock = newClock();
    const b = await peerNode(clock);
    for (let i = 0; i < 7; i++) b.mine();
    const list = strayList(b, 3, late);
    const bend = (served, height) => (height === 4 ? attackServed(served, 'seats', () => list) : served);
    // Each block this peer is asked for from now on, until the node has the chain.
    const bring = async (n, r) => {
      let told = 0;
      await settled(() => {
        for (; r.closed === null && told < blockAsks(r).length; told += 1) {
          const { from, count } = blockAsks(r)[told];
          for (let height = from; height < from + count; height++) r.raw(peerFrame(peerSay.block(height, b.node.serve(height))));
        }
        return same(n, b) && n.peers.sync === null;
      }, 'the chain');
    };
    const leads = async (n) => {
      const r = await rogue(n, { listen: true });
      r.send(tipOf(b));
      await settled(() => asks(r) === 1, 'asked for headers');
      r.send(headersOf(b, n.node.height + 1));
      await settled(() => blockAsks(r).length === 1, 'asked for blocks');
      return r;
    };
    // From a peer that helps: it names a block of the chain as its tip, and is asked for blocks 4 to 6.
    {
      const { hashed, offered, shareHash } = countedHash();
      const n = await peerNode(clock, { limits: { requestMs: 60_000 }, node: { shareHash } });
      n.peers.limits.maxBlocksAsk = 3;
      const helper = await rogue(n, { from: '127.0.105.1' });
      const lead = await leads(n);
      const { id, work } = b.node.store.head(6);
      helper.send({ t: T.tip, tip: id, height: 6, work });
      await settled(() => blockAsks(helper).length === 1, 'the helper asked for blocks');
      assert.deepEqual([blockAsks(lead)[0].from, blockAsks(helper)[0].from, blockAsks(helper)[0].count], [1, 4, 3]);
      give(helper, b, bend);
      await bring(n, lead);
      await hungUp(helper);
      assert.deepEqual([n.faults(), lead.closed], [['sync:seat_root'], null]);
      assert.deepEqual([offered, hexOf(list).filter((x) => hashed.includes(x))], [[], []]);
    }
    // From the peer whose headers they are: another gives the chain.
    {
      const { hashed, offered, shareHash } = countedHash();
      const n = await peerNode(clock, { limits: { requestMs: 60_000 }, node: { shareHash } });
      const liar = await leads(n);
      give(liar, b, bend);
      await settled(() => syncEvents(n).some((e) => !e.ok), 'refused');
      assert.deepEqual(syncEvents(n).filter((e) => !e.ok).map((e) => e.reason), ['seat_root']);
      await hungUp(liar);
      await bring(n, await leads(n));
      assert.deepEqual(n.faults(), ['sync:seat_root']);
      assert.deepEqual([offered, hexOf(list).filter((x) => hashed.includes(x))], [[], []]);
    }
  }
});

test('whatever bad copies were refused before it, fresh or in a sync, the honest block of that height from another peer is taken, fresh and in a sync, and told on', async () => {
  for (const give of [freshFrom, syncFrom]) {
    const time = peerTime();
    const { h, n, block: junk } = await junkSeats(newClock(), { time });
    const base = n.node.height;
    // An honest peer of the node, level with it.
    const other = await peerNode(h.clock);
    await join(other, n);
    await settled(() => same(other, n), 'the other peer level');
    // The honest block, which seats a share; and a copy of it with another coinbase in that seat.
    const { node } = h;
    const seat = honestDagShare({ dag: node.dag, keys: h.keys, tier: 1, template: { ...node.block(node.height).template } });
    const { block } = h.mine({ pool: false, seats: [seat] });
    assert.equal(block.seats.length, 1);
    const bent = [attackDagWire(block.seats[0], 'coinbase', (cb) => attackDagWire(cb, 'commitment', () => Buffer.alloc(48, 3)))];
    await hungUp(await freshFrom(n, junk, '127.0.94.1', time));
    await hungUp(await syncFrom(n, junk, '127.0.95.1', time));
    await hungUp(await freshFrom(n, block, '127.0.96.1', time, { ...block, seats: bent }));
    await hungUp(await syncFrom(n, block, '127.0.97.1', time, attackServed(servedOf(block), 'seats', () => bent)));
    const faults = ['block:seat:share_work', 'sync:seat:share_work', 'block:block_parts', 'sync:block_parts'];
    assert.deepEqual([n.faults(), n.node.height, other.node.height], [faults, base, base], give.name);
    const good = await give(n, block, '127.0.98.1', time);
    assert.ok(same(n, h), give.name);
    await settled(() => same(other, h), `${give.name}: told on`);
    assert.deepEqual([n.faults(), other.faults(), good.closed], [faults, [], null], give.name);
  }
});

test('a node that is closed while proofs are checked stops the check, begins no other and takes nothing, and no verdict of it waits', async () => {
  const clock = newClock();
  const { h, n, gate, coins, base } = await level(clock);
  spends(h, coins);
  await join(n, h);
  await settled(() => gate.lists.length === 1, 'the proofs handed over');
  await n.peers.close();
  await pause(50);
  assert.deepEqual([gate.stops, gate.lists.length], [1, 1], 'told to stop once, and no check begun by the closing');
  // The check ends all the same, and says every proof verified.
  gate.free();
  await pause(50);
  assert.deepEqual([n.node.height, n.calls.n, gate.lists.length, n.faults()], [base, 0, 1, []]);
  assert.deepEqual(await unasked(n, h, gate), [3, 3]);
});

test('when a stretch is refused for something that is no proof, the verdicts of its later proofs are let go', async () => {
  const clock = newClock();
  const { h, n, gate, coins, base } = await level(clock);
  spends(h, coins);
  const r = await rogue(n, { from: '127.0.45.1' });
  r.send(tipOf(h));
  await settled(() => asks(r) === 1, 'asked for headers');
  r.send(headersOf(h, base + 1));
  await settled(() => blockAsks(r).length === 1, 'asked for blocks');
  assert.equal(blockAsks(r)[0].from, base + 1);
  // The blocks are the honest node's own. The machine's clock is set back while their proofs are
  // checked: the first of them is now ahead of it, and the stretch is refused for that.
  assert.equal(h.node.serve(base + 1).body.items.length, 0);
  give(r, h);
  await settled(() => gate.lists.length === 1, 'the proofs handed over');
  assert.deepEqual(kinds(gate), [['spend', 'spend', 'spend']]);
  const before = clock.ms;
  clock.ms = 0n;
  gate.free();
  const refusals = () => n.events.filter((e) => e.type === 'sync' && !e.ok).map((e) => e.reason);
  await settled(() => refusals().length > 0 && n.peers.sync === null, 'refused');
  clock.ms = before;
  // (No verdict on the blocks: no one is at fault.)
  assert.deepEqual([refusals(), n.faults(), r.closed], [['block_time_ahead'], [], null]);
  assert.deepEqual([n.node.height, n.calls.n, gate.lists.length], [base, 0, 1]);
  assert.deepEqual(await unasked(n, h, gate), [3, 3]);
});

test('a node that moves another way while proofs are checked ends the sync with no one at fault, and no verdict of it waits', async () => {
  const clock = newClock();
  const { h, n, gate, coins, base } = await level(clock);
  const first = spends(h, coins);
  await join(n, h);
  await settled(() => gate.lists.length === 1, 'the proofs handed over');
  // The first block of the stretch comes another way (the node's own miner found it, say).
  const taken = n.peers.acceptBlock(first.block);
  assert.equal(taken.ok, true, taken.reason);
  await pause(50);
  assert.deepEqual([n.node.height, gate.lists.length, gate.stops], [base + 1, 1, 0], 'the check goes on');
  gate.free();
  await settled(() => n.peers.sync === null, 'the sync is over');
  await pause(50);
  assert.deepEqual([n.node.height, n.calls.n, n.faults(), gate.lists.length], [base + 1, 0, [], 1]);
  assert.deepEqual(await unasked(n, h, gate), [3, 3]);
  // The peer comes again: the rest is checked ahead anew, and taken.
  await part(n, h);
  await join(n, h);
  await settled(() => {
    gate.free();
    return same(n, h);
  }, 'the chain');
  assert.deepEqual([kinds(gate).flat().length, n.calls.n, n.faults()], [6, 0, []]);
});

test('a node that moved another way gives the check up when the next blocks of the sync come: it is stopped at once, no peer is at fault, and the chain is taken by a new sync', async () => {
  const clock = newClock();
  const { h, n, gate, coins, base } = await level(clock);
  const first = spends(h, coins);
  assert.ok(h.node.height - base < PEER.maxBlocksAsk, 'the proofs are all in the first stretch');
  while (h.node.height - base < 2 * PEER.maxBlocksAsk) h.mine();
  const r = await rogue(n, { from: '127.0.50.1' });
  r.send(tipOf(h));
  await settled(() => asks(r) === 1, 'asked for headers');
  r.send(headersOf(h, base + 1));
  await settled(() => blockAsks(r).length === 1, 'asked for the first stretch');
  give(r, h);
  // The first stretch is checked, and the second is asked for meanwhile: it is on its way.
  await settled(() => gate.lists.length === 1 && blockAsks(r).length === 2, 'the proofs handed over, and the second stretch asked for');
  assert.deepEqual(blockAsks(r).map(({ from, count }) => [from, count]), [[base + 1, PEER.maxBlocksAsk], [base + 1 + PEER.maxBlocksAsk, PEER.maxBlocksAsk]]);
  // The first block comes another way (the node's own miner found it, say).
  const taken = n.peers.acceptBlock(first.block);
  assert.equal(taken.ok, true, taken.reason);
  await pause(50);
  assert.deepEqual([n.node.height, gate.lists.length, gate.stops], [base + 1, 1, 0], 'nothing came for the sync yet');
  // The second stretch comes. The check is of no use now: it is told to stop, though the test
  // has not let it end.
  give(r, h);
  await settled(() => gate.stops === 1, 'the check told to stop while it is held');
  await pause(50);
  assert.deepEqual([n.peers.sync, n.node.height, gate.lists.length, gate.stops], [null, base + 1, 1, 1]);
  assert.deepEqual([n.faults(), r.closed], [[], null], 'the peer did nothing wrong');
  // The check ends late: it takes nothing, and no verdict of it waits.
  gate.free();
  await pause(50);
  assert.deepEqual([n.node.height, n.calls.n, gate.lists.length], [base + 1, 0, 1]);
  assert.deepEqual(await unasked(n, h, gate), [3, 3]);
  // A new sync takes the rest, its proofs checked ahead anew.
  await join(n, h);
  await settled(() => {
    gate.free();
    return same(n, h);
  }, 'the chain');
  assert.deepEqual([kinds(gate).flat().length, n.calls.n, n.faults(), r.closed], [6, 0, [], null]);
});

// (With every block of the sync there already, no block comes that would tell. The block
// that came another way does not make the node look again by itself; the next word of a peer
// does: the tip it names, or its next block in short form.)
test('a node that moved another way gives the check up at the next word of a peer, though no block of the sync is to come: it is stopped at once, no peer is at fault, and the chain is taken by a new sync', async () => {
  for (const word of ['tip', 'block']) {
    const clock = newClock();
    const { h, n, gate, coins, base } = await level(clock);
    const first = spends(h, coins);
    assert.ok(h.node.height - base < PEER.maxBlocksAsk, 'one stretch');
    let r = null;
    if (word === 'tip') {
      r = await rogue(n, { from: '127.0.52.1' });
      r.send(tipOf(h));
      await settled(() => asks(r) === 1, 'asked for headers');
      r.send(headersOf(h, base + 1));
      await settled(() => blockAsks(r).length === 1, 'asked for blocks');
      give(r, h);
    } else await join(n, h);
    await settled(() => gate.lists.length === 1, `${word}: the proofs handed over`);
    const s = n.peers.sync;
    assert.deepEqual([s.have.size, s.asks.size, s.top], [h.node.height - base, 0, h.node.height - base], 'no block of the sync is to come');
    // The first block comes another way (the node's own miner found it, say).
    const taken = n.peers.acceptBlock(first.block);
    assert.equal(taken.ok, true, taken.reason);
    await pause(50);
    assert.deepEqual([n.node.height, gate.lists.length, gate.stops, n.peers.sync === s], [base + 1, 1, 0, true], `${word}: no word of a peer yet`);
    // The peer's chain goes on, and it says so. The test has not let the check end.
    h.mine();
    if (r) r.send(tipOf(h));
    await settled(() => gate.stops === 1, `${word}: the check told to stop while it is held`, 5_000);
    assert.deepEqual([n.peers.sync === s, n.node.height, n.faults()], [false, base + 1, []], word);
    // The stopped check ends late (the stand-in ends only when it is let go): it takes nothing.
    gate.free();
    await pause(50);
    assert.deepEqual([n.node.height, n.calls.n], [base + 1, 0], word);
    // A new sync asks for the rest, and hands its proofs over anew.
    if (r) {
      await settled(() => asks(r) === 2, 'asked for headers again');
      r.send(headersOf(h, base + 2));
      await settled(() => blockAsks(r).length === 2, 'asked for the rest');
      assert.equal(blockAsks(r)[1].from, base + 2);
      give(r, h);
    }
    await settled(() => gate.lists.length === 2, `${word}: the proofs of the rest handed over`);
    await settled(() => {
      gate.free();
      return same(n, h) && n.peers.sync === null;
    }, `${word}: the chain`);
    assert.deepEqual([kinds(gate).flat().length, gate.stops, n.calls.n, n.faults(), r?.closed ?? null], [6, 1, 0, [], null], word);
  }
});

test('a heavier chain that takes the sync over while proofs are checked stops the check: its late end takes nothing and leaves no verdict, and the heavier chain is taken', async () => {
  const clock = newClock();
  const { h, n, gate, coins, base } = await level(clock, { limits: { requestMs: 60_000, syncGraceMs: 60 } });
  // Another node goes on from the same block, and further.
  const b = await peerNode(clock);
  await join(b, h);
  await settled(() => same(b, h), 'the other node level too');
  await part(b, h);
  spends(h, coins);
  while (b.node.work <= h.node.work) b.mine();
  assert.ok(b.node.height - base <= PEER.maxBlocksAsk, 'one stretch');
  // Both chains' peers are asked for headers; the lighter answers first and brings its blocks.
  const light = await rogue(n, { from: '127.0.46.1' });
  const heavy = await rogue(n, { listen: true });
  light.send(tipOf(h));
  heavy.send(tipOf(b));
  await settled(() => asks(light) === 1 && asks(heavy) === 1, 'both asked for headers');
  light.send(headersOf(h, base + 1));
  await settled(() => blockAsks(light).length === 1, 'the lighter run is begun with');
  give(light, h);
  await settled(() => gate.lists.length === 1, 'the proofs handed over');
  assert.equal(gate.stops, 0);
  // The heavier chain's headers come: the sync begins again with it.
  heavy.send(headersOf(b, base + 1));
  await settled(() => blockAsks(heavy).length === 1, 'the heavier run takes over');
  assert.deepEqual([blockAsks(heavy)[0].from, gate.stops, gate.lists.length], [base + 1, 1, 1]);
  // The old check ends late.
  gate.free();
  await pause(50);
  assert.deepEqual([n.node.height, n.calls.n, gate.lists.length, n.faults()], [base, 0, 1, []]);
  assert.deepEqual(await unasked(n, h, gate), [3, 3]);
  give(heavy, b);
  await settled(() => same(n, b), 'the heavier chain');
  assert.deepEqual([n.calls.n, gate.lists.length, gate.stops, n.faults(), light.closed, heavy.closed], [0, 1, 1, [], null, null]);
});

// (The node keeps the hashes made ahead for a run it gives up for a heavier one: the runs may begin
// with the same block. `drops`: laterHash lets go of what no check asked for, as the hash itself does.
// The node does one piece of work ahead at a time, so the work of a run that is whole while proofs
// are checked is looked at after them. Here it is looked at with no wait, so that a run takes over in
// that time. `maxHeaders` of 1, so that each answer but an empty one is followed by another ask, and
// the heavier runs' last, empty answers come when the test says.)
test('a block that seats shares has them hashed ahead once in all, though the sync is taken over twice by heavier runs that begin with that block and each brings it again', async () => {
  const clock = newClock();
  const hash = laterHash({ drops: true });
  const { h, n, gate, coins, base } = await level(clock, { limits: { requestMs: 60_000, syncGraceMs: 60, maxHeaders: 1 }, node: { shareHash: hash.shareHash } });
  const { node } = n;
  const hashesAhead = node.hashesAhead.bind(node);
  node.hashesAhead = (headers, onto, onTurn) => (onto === undefined ? hashesAhead(headers) : hashesAhead([], onto, onTurn));
  const template = { ...h.node.block(h.node.height).template };
  const seats = [0, 1].map(() => honestDagShare({ dag: h.node.dag, keys: h.keys, tier: 1, template }));
  assert.equal(h.mine({ pool: false, seats }).block.seats.length, 2);
  // Two more nodes on that block; then all three go on from it, each further than the one before,
  // and each with the same send (its proof holds a check of the stretch).
  const others = [];
  for (let i = 0; i < 2; i++) {
    const x = await peerNode(clock);
    await join(x, h);
    await settled(() => same(x, h), 'level');
    await part(x, h);
    others.push(x);
  }
  const tx = h.spend(coins[0]);
  const runs = [h, ...others];
  for (const [i, x] of runs.entries()) {
    assert.deepEqual(x.node.submitTx(tx), { ok: true });
    x.mineHeld();
    while (i > 0 && x.node.work <= runs[i - 1].node.work) x.mine();
    assert.ok(x.node.height - base <= PEER.maxBlocksAsk, 'one stretch');
  }
  const own = new Set(hexOf(seats.map((s) => s.wire)));
  const handed = () => hash.log.later.map((list) => list.map((b) => b.toString('hex')).filter((x) => own.has(x)).length).filter((count) => count > 0);
  hash.log.later.length = 0;
  hash.log.own.length = 0;
  // Every run's peer is asked for headers. The heavier two give theirs one at a time, and leave the
  // last ask, for what comes after them, without an answer: their runs are not whole yet.
  const peers = [await rogue(n, { from: '127.0.105.1' }), await rogue(n, { from: '127.0.106.1' }), await rogue(n, { from: '127.0.107.1' })];
  for (const [i, r] of peers.entries()) r.send(tipOf(runs[i]));
  await settled(() => peers.every((r) => asks(r) === 1), 'all asked for headers');
  for (const i of [1, 2]) {
    for (let height = base + 1; height <= runs[i].node.height; height++) {
      const had = asks(peers[i]);
      peers[i].send({ t: T.headers, from: height, headers: runs[i].node.headers(height, height) });
      await settled(() => asks(peers[i]) === had + 1, `run ${i + 1}: asked for what comes after`);
    }
  }
  assert.deepEqual([handed(), peers.map((r) => blockAsks(r).length)], [[], [0, 0, 0]]);
  // The lightest run is whole first; then the others, one by one, each while the proofs of the run
  // before it are checked. Each brings its blocks.
  assert.ok(runs[0].node.height - base > 1);
  for (const [i, r] of peers.entries()) {
    r.send(i === 0 ? headersOf(runs[0], base + 1) : { t: T.headers, from: runs[i].node.height + 1, headers: [] });
    await settled(() => blockAsks(r).length === 1, `run ${i + 1} is followed`);
    assert.deepEqual([blockAsks(r)[0].from, gate.lists.length, gate.stops], [base + 1, i, i], `run ${i + 1}: the check of the run before it is told to stop`);
    give(r, runs[i]);
    // (The check of a run given up ends late; the next one's is begun after it.)
    await settled(() => {
      for (const list of gate.lists.slice(0, i)) list.free();
      return gate.lists.length === i + 1;
    }, `the proofs of run ${i + 1} handed over`);
    assert.deepEqual([handed(), n.node.height], [[2], base], `run ${i + 1}`);
  }
  await settled(() => {
    gate.free();
    return same(n, runs[2]) && n.peers.sync === null;
  }, 'the heaviest chain');
  assert.deepEqual([handed(), hexOf(seats.map((s) => s.wire)).filter((x) => hash.log.own.some((b) => b.toString('hex') === x))], [[2], []]);
  assert.deepEqual([n.faults(), peers.map((r) => r.closed)], [[], [null, null, null]]);
});

test('the hashes made ahead for a sync that ends, taken over by no other run, are let go of', async () => {
  const clock = newClock();
  const hash = laterHash({ drops: true });
  const { h, n, gate, coins } = await level(clock, { node: { shareHash: hash.shareHash } });
  const first = h.mine();
  const seat = honestDagShare({ dag: h.node.dag, keys: h.keys, tier: 1, template: { ...h.node.block(h.node.height).template } });
  h.mine({ pool: false, seats: [seat] });
  spends(h, coins);
  const [own] = hexOf([seat.wire]);
  await join(n, h);
  await settled(() => gate.lists.length === 1, 'the proofs handed over');
  assert.equal(hash.log.later.flat().filter((b) => b.toString('hex') === own).length, 1);
  assert.equal(hash.log.dropped.includes(own), false);
  // The node moves another way: the sync ends.
  assert.equal(n.peers.acceptBlock(first.block).ok, true);
  gate.free();
  await settled(() => n.peers.sync === null, 'the sync is over');
  assert.equal(hash.log.dropped.includes(own), true);
  assert.deepEqual(n.faults(), []);
});

test('while proofs are checked no more blocks are asked for than may wait: past the bound the stretch that is checked is all the node holds', async () => {
  const clock = newClock();
  const h = await source(clock, 60);
  const gate = gated();
  // (With this bound anything that waits is too much: only what the node needs next is asked for.)
  const n = await peerNode(clock, { limits: { syncAheadBytes: 1 }, node: { proofsAhead: gate.proofsAhead } });
  await join(n, h);
  await settled(() => gate.lists.length === 1, 'the proofs handed over');
  const held = () => {
    const s = n.peers.sync;
    return { next: s.next, front: s.front, top: s.top, have: s.have.size, bytes: s.bytes, asks: s.asks.size };
  };
  const at = held();
  assert.ok(at.next + 2 * PEER.maxBlocksAsk < h.node.height && at.bytes > 1, 'much of the chain is still to come');
  assert.deepEqual(at, { next: n.node.height, front: at.next + 16, top: at.next + 16, have: 16, bytes: at.bytes, asks: 0 });
  await pause(100);
  assert.deepEqual(held(), at, 'nothing more came or was asked for');
  await pause(100);
  assert.deepEqual([held(), gate.lists.length], [at, 1]);
  await settled(() => {
    gate.free();
    return same(n, h);
  }, 'the chain');
  assert.deepEqual([n.calls.n, n.faults()], [0, []]);
});

test('within the bound the blocks after a stretch are asked for while it is checked; however many came, no more than one stretch is checked ahead at a time, and a few blocks are taken at a time', async () => {
  const clock = newClock();
  const h = await source(clock, 60);
  const gate = gated();
  const n = await peerNode(clock, { node: { proofsAhead: gate.proofsAhead } });
  const units = [];
  const workAhead = n.node.workAhead.bind(n.node);
  n.node.workAhead = (run, skip, served, ...more) => {
    units.push([skip, served.length]);
    return workAhead(run, skip, served, ...more);
  };
  const takes = [];
  const syncChain = n.node.syncChain.bind(n.node);
  n.node.syncChain = (run, fetch, opts) => {
    takes.push([opts.skip, opts.take]);
    return syncChain(run, fetch, opts);
  };
  await join(n, h);
  await settled(() => gate.lists.length === 1, 'the proofs handed over');
  const checking = units.length;
  // The rest of the chain is short, well within the bound: all of it comes meanwhile.
  await settled(() => n.peers.sync.front === h.node.height && n.peers.sync.asks.size === 0, 'the rest of the chain');
  const s = n.peers.sync;
  assert.deepEqual([s.have.size, s.top, units.length, gate.lists.length], [h.node.height - s.next, h.node.height, checking, 1]);
  assert.ok(s.have.size > 2 * PEER.maxBlocksAsk && s.bytes <= n.peers.limits.syncAheadBytes);
  await settled(() => {
    gate.free();
    return same(n, h);
  }, 'the chain');
  // Each block once and in order, by 16 at most; and where more waited, by 16.
  const inOrder = (parts) => parts.reduce((next, [skip, length]) => {
    assert.equal(skip, next);
    return next + length;
  }, 0);
  assert.equal(inOrder(units), h.node.height);
  assert.ok(units.every(([, length]) => length >= 1 && length <= 16), JSON.stringify(units));
  assert.ok(units.slice(checking, -1).length >= 1 && units.slice(checking, -1).every(([, length]) => length === 16), JSON.stringify(units));
  assert.equal(inOrder(takes), h.node.height);
  assert.ok(takes.every(([, take]) => take >= 1 && take <= 4), JSON.stringify(takes));
  assert.deepEqual([kinds(gate).flat().length, n.calls.n, n.faults()], [6, 0, []]);
});

test('a node that syncs takes a few blocks in a turn of its loop, and what else waits on its thread runs between: a reader on the same machine is answered all through the sync', async (t) => {
  assert.equal(PEER.takeBlocks, 4);
  const clock = newClock();
  const h = await source(clock, 40);
  const top = h.node.height;
  for (const [limits, most] of [[{}, 4], [{ takeBlocks: 1 }, 1]]) {
    // (One stretch on its way at a time: then no blocks come in the turn after one in which
    // some were taken by the node's own turn, and a turn takes once.)
    const n = await peerNode(clock, { limits: { syncAheadBytes: 1, ...limits }, node: { proofsAhead: async (items) => items.length } });
    // What a wallet link reads of the chain.
    const read = () => {
      const { height, tip } = n.node;
      assert.equal(tip.height, height);
      if (height > 0) assert.equal(n.node.serve(1).body.items.length, h.node.serve(1).body.items.length);
      return height;
    };
    // One reader looks once in every turn of the loop, another by a timer.
    const seen = [];
    let on = true;
    const look = () => {
      if (!on) return;
      seen.push(read());
      if (seen.at(-1) < top) setImmediate(look);
    };
    const timed = [];
    let last = performance.now();
    let longest = 0;
    const timer = setInterval(() => {
      const now = performance.now();
      const height = read();
      if (height > 0 && height < top) {
        timed.push(height);
        longest = Math.max(longest, now - last);
      }
      last = now;
    }, 1);
    try {
      setImmediate(look);
      await join(n, h);
      await settled(() => same(n, h) && seen.at(-1) === top, 'the chain');
    } finally {
      on = false;
      clearInterval(timer);
    }
    const steps = seen.slice(1).map((height, i) => height - seen[i]);
    assert.equal(seen[0], 0);
    assert.equal(Math.max(...steps), most, 'no more blocks than that from one turn to the next');
    assert.equal(Math.min(...steps), 0);
    assert.ok(new Set(seen).size - 1 >= Math.ceil(top / most), `the reader ran after every take: ${new Set(seen).size} heights of ${top}`);
    assert.ok(timed.length >= 1, 'the reader by the clock ran in the middle of the sync');
    t.diagnostic(`${most} at a time: ${seen.length} turns, ${timed.length} timed reads, the longest wait ${longest.toFixed(1)} ms`);
    assert.deepEqual([n.calls.n, n.faults()], [0, []]);
    await part(n, h);
  }
});

// (`!s.resting` where #pump asks for a new stretch.)
test('between two takes no more blocks are asked for than may wait: the next stretch is asked for when the last block of this one is taken', async () => {
  const clock = newClock();
  const h = await peerNode(clock);
  for (let i = 0; i < 36; i++) h.mine();
  const n = await peerNode(clock, { limits: { syncAheadBytes: 1 }, node: { proofsAhead: async (items) => items.length } });
  // At each take: the first place taken, the first place never asked for, and how many peers
  // are asked for blocks.
  const takes = [];
  const syncChain = n.node.syncChain.bind(n.node);
  n.node.syncChain = (run, fetch, opts) => {
    takes.push([opts.skip, n.peers.sync.top, n.peers.sync.asks.size]);
    return syncChain(run, fetch, opts);
  };
  await join(n, h);
  await settled(() => same(n, h), 'the chain');
  assert.deepEqual(takes, [
    [0, 16, 0], [4, 16, 0], [8, 16, 0], [12, 16, 0],
    [16, 32, 0], [20, 32, 0], [24, 32, 0], [28, 32, 0],
    [32, 36, 0],
  ]);
  assert.deepEqual([n.calls.n, n.faults()], [0, []]);
});

// (`|| s.resting` at the top of #take; and `!s.resting` where #pump falls
// back to another run or ends the sync.)
test('what happens between two takes takes no blocks before their turn and does not end the sync: another peer goes, or the one that gave the blocks', async () => {
  const clock = newClock();
  const h = await peerNode(clock);
  for (let i = 0; i < 12; i++) h.mine();
  for (const [i, goes] of ['other', 'giver'].entries()) {
    const n = await peerNode(clock, { node: { proofsAhead: async (items) => items.length } });
    const at = { giver: `127.0.47.${i + 1}`, other: `127.0.48.${i + 1}` };
    const giver = await rogue(n, { from: at.giver });
    const other = await rogue(n, { from: at.other });
    const takes = [];
    const between = [];
    const syncChain = n.node.syncChain.bind(n.node);
    n.node.syncChain = (run, fetch, opts) => {
      takes.push([opts.skip, opts.take]);
      // As soon as the first blocks are taken, and before the next turn of the loop, the peer
      // goes: the sync looks at what it can take.
      if (takes.length === 1) {
        queueMicrotask(() => {
          const before = n.node.height;
          n.peers.disconnect(n.peers.list().find((p) => p.key.startsWith(`${at[goes]}:`)).key);
          between.push([before, n.node.height, takes.length, Boolean(n.peers.sync?.resting)]);
        });
      }
      return syncChain(run, fetch, opts);
    };
    giver.send(tipOf(h));
    await settled(() => asks(giver) === 1, 'asked for headers');
    giver.send(headersOf(h, 1));
    await settled(() => blockAsks(giver).length === 1, 'asked for blocks');
    give(giver, h);
    await settled(() => same(n, h) && n.peers.sync === null, 'the chain');
    assert.deepEqual(between, [[4, 4, 1, true]], `${goes}: nothing taken as it went, and the next take still to come`);
    assert.deepEqual(takes, [[0, 4], [4, 4], [8, 4]], goes);
    await settled(() => (goes === 'other' ? other : giver).closed !== null, 'gone');
    assert.deepEqual([asks(giver), blockAsks(giver).length, n.faults()], [1, 1, []], goes);
  }
});

// (`s.resting` in checkingAhead.)
test('between two takes the node says that blocks for its tip wait to be taken, with no check of proofs under way', async () => {
  const clock = newClock();
  const h = await peerNode(clock);
  for (let i = 0; i < 12; i++) h.mine();
  const n = await peerNode(clock, { node: { proofsAhead: async (items) => items.length } });
  const giver = await rogue(n, { from: '127.0.51.1' });
  const between = [];
  let takes = 0;
  const syncChain = n.node.syncChain.bind(n.node);
  n.node.syncChain = (run, fetch, opts) => {
    takes += 1;
    // As soon as the first blocks are taken, and before the next turn of the loop.
    if (takes === 1) queueMicrotask(() => between.push([n.node.height, n.peers.sync?.checking, Boolean(n.peers.sync?.resting), n.peers.checkingAhead()]));
    return syncChain(run, fetch, opts);
  };
  giver.send(tipOf(h));
  await settled(() => asks(giver) === 1, 'asked for headers');
  giver.send(headersOf(h, 1));
  await settled(() => blockAsks(giver).length === 1, 'asked for blocks');
  give(giver, h);
  await settled(() => same(n, h) && n.peers.sync === null, 'the chain');
  assert.deepEqual(between, [[4, null, true, true]]);
  assert.deepEqual([takes, n.peers.checkingAhead(), n.faults()], [3, false, []]);
});

// (The loop over `gone` in #take.)
test('when the first blocks of a checked stretch are refused, the rest of it goes with them: all of it is asked of another peer, and checked ahead once more', async () => {
  const clock = newClock();
  const { h, n, gate, coins, base } = await level(clock);
  spends(h, coins);
  // The proofs are in the second, the fourth and the sixth block of seven: the last is past
  // the first take.
  const items = Array.from({ length: h.node.height - base }, (_, i) => h.node.serve(base + 1 + i).body.items.length);
  assert.deepEqual(items, [0, 1, 0, 1, 0, 1, 0]);
  const bad = await rogue(n, { from: '127.0.49.1' });
  const good = await rogue(n, { from: '127.0.50.1' });
  bad.send(tipOf(h));
  await settled(() => asks(bad) === 1, 'the first asked for headers');
  good.send(tipOf(h));
  await settled(() => asks(good) === 1, 'both asked for headers');
  bad.send(headersOf(h, base + 1));
  good.send(headersOf(h, base + 1));
  await settled(() => blockAsks(bad).length === 1 && blockAsks(good).length === 1, 'both asked for blocks');
  // The third block of the stretch commits a share more than it may, so only the proof before it
  // is checked ahead; the other peer brings nothing yet.
  give(bad, h, (served, at) => (at !== base + 3 ? served : attackServed(served, 'shares', (shares) => [...shares, { header: h.node.headers(at, at)[0], coinbase: served.coinbase, template: served.template }])));
  await settled(() => gate.lists.length === 1, 'the proofs handed over');
  gate.free();
  await settled(() => bad.closed !== null, 'hung up on');
  assert.deepEqual([n.faults(), n.node.height], [['sync:dag_root'], base]);
  const { next, have, bytes } = n.peers.sync;
  assert.deepEqual([next, have.size, bytes], [0, 0, 0], 'no block of the refused stretch waits');
  const { from, count } = blockAsks(good).at(-1);
  assert.deepEqual([from, count], [base + 1, items.length]);
  give(good, h);
  await settled(() => {
    gate.free();
    return same(n, h);
  }, 'the chain');
  // (The first proof was judged with the blocks that were refused: the node keeps that verdict.)
  assert.deepEqual(kinds(gate), [['spend'], ['spend', 'spend']]);
  assert.deepEqual([n.calls.n, n.faults(), good.closed], [0, ['sync:dag_root'], null]);
});

// The stand-in hash with a way to make hashes off the caller's thread. later: the lists it made
// that way, of the headers it did not hold. own: the headers the node's own thread had to hash,
// for none was held when a check asked.
// `drops`: the hash lets go of what was made ahead and no check asked for when the node says so
// (`dropped`: what it let go of).
function laterHash({ drops = false } = {}) {
  const log = { later: [], own: [], dropped: [] };
  const kept = new Set();
  const waits = new Set();
  const key = (header) => header.toString('hex');
  const shareHash = (header) => {
    if (!kept.has(key(header))) log.own.push(header);
    kept.add(key(header));
    waits.delete(key(header));
    return devShareHash(header);
  };
  for (const name of Object.getOwnPropertySymbols(devShareHash)) Object.defineProperty(shareHash, name, { value: devShareHash[name] });
  Object.defineProperty(shareHash, HASH_AHEAD_LATER, {
    value: (all) => {
      const headers = all.filter((header) => !kept.has(key(header)));
      if (headers.length > 0) log.later.push(headers);
      for (const header of headers) {
        kept.add(key(header));
        waits.add(key(header));
      }
      return Object.assign(Promise.resolve(headers.length), { stop: () => {} });
    },
  });
  if (drops) {
    Object.defineProperty(shareHash, HASH_AHEAD_DROP, {
      value: (list) => {
        const gone = list.map(key).filter((k) => waits.delete(k));
        for (const k of gone) kept.delete(k);
        log.dropped.push(...gone);
        return gone.length;
      },
    });
  }
  return { shareHash, log };
}

// (Every seat of a stretch is hashed off the node's own thread, also those past the bound of one
// block that seats more by itself.)
test('a stretch of blocks whose seats come to more than the bound is handed over in parts, and every seat is hashed ahead: those of one block that has more by itself too', async () => {
  assert.equal(SEATS_AHEAD_MOST, 256);
  const clock = newClock();
  const h = await peerNode(clock);
  // Honest blocks that seat honest shares, each at the lowest tier. The first four seat the
  // bound exactly; the fifth is one more; the sixth has more than the bound by itself.
  const counts = [0, 100, 100, 56, 1, 260, 0, 30, 0];
  for (const count of counts) {
    const timeMs = h.node.tip.timeMs + 90_000n;
    const made = h.node.candidate({ timeMs, seats: [] });
    assert.equal(made.ok, true, made.reason);
    const seats = Array.from({ length: count }, () => honestDagShare({ dag: h.node.dag, keys: h.keys, tier: shareFloorTier(made.bits), template: made.template, timeMs }));
    assert.equal(h.mine({ pool: false, seats }).block.seats.length, count);
  }
  assert.ok(counts.length <= PEER.maxBlocksAsk, 'one stretch, but for its seats');
  const hash = laterHash();
  const n = await peerNode(clock, { node: { proofsAhead: async (items) => items.length, shareHash: hash.shareHash } });
  // The parts handed over: [the first place, how many seats each block has].
  const parts = [];
  const workAhead = n.node.workAhead.bind(n.node);
  n.node.workAhead = (run, skip, served, ...more) => {
    parts.push([skip, served.map(({ seats }) => seats.length)]);
    return workAhead(run, skip, served, ...more);
  };
  const r = await rogue(n, { from: '127.0.51.1' });
  r.send(tipOf(h));
  await settled(() => asks(r) === 1, 'asked for headers');
  r.send(headersOf(h, 1));
  await settled(() => blockAsks(r).length === 1, 'asked for blocks');
  assert.deepEqual([blockAsks(r)[0].from, blockAsks(r)[0].count], [1, counts.length], 'all of them at once');
  give(r, h);
  await settled(() => same(n, h) && n.peers.sync === null, 'the chain');
  assert.deepEqual(parts, [[0, [0, 100, 100, 56]], [4, [1]], [5, [260]], [6, [0, 30, 0]]]);
  for (const [, seats] of parts) assert.ok(seats.length === 1 || seats.reduce((a, b) => a + b, 0) <= SEATS_AHEAD_MOST);
  // The seats of each part in one list, and none on the node's own thread: the block that
  // seats 260 has them all made ahead.
  const seatsOf = (height) => h.node.serve(height).seats.map((seat) => seat.header);
  const all = new Set(counts.flatMap((_, i) => seatsOf(i + 1)).map((header) => header.toString('hex')));
  assert.equal(all.size, counts.reduce((a, b) => a + b, 0));
  assert.deepEqual(hash.log.later.filter((list) => all.has(list[0].toString('hex'))).map((list) => list.length), [256, 1, 260, 30]);
  assert.deepEqual(hash.log.own, []);
  assert.deepEqual([n.faults(), r.closed, blockAsks(r).length], [[], null, 1]);
});

// ---- A block is held to its header before it is judged -----------------------------------
//
// (Every part of a block is held to its header before it is judged, on the tip and in a sync. What is not the header's is refused for that alone, with the same
// answer from every node.)
//
// A node level with an honest miner, whose clock steps on by `step.ms` with each spend its verifier
// runs and each hash its thread makes; the honest next block, which holds a send and seats a share;
// a send and a share of others, not in it; and how the node came to know those two (`knows`): 'stem':
// each was handed to it as a stem and is held there; 'verdict': the send was in its mempool, and went
// out for a richer one of the same coin; 'nothing': it never saw them.
async function knowing(knows) {
  const time = peerTime();
  const step = { ms: 0 };
  const did = { runs: 0, hashed: [] };
  const verifySpend = (pub, proof) => {
    did.runs += 1;
    time.ms += step.ms;
    return referenceVerifySpend(pub, proof);
  };
  const shareHash = (header) => {
    did.hashed.push(header.toString('hex'));
    time.ms += step.ms;
    return devShareHash(header);
  };
  for (const mark of Object.getOwnPropertySymbols(devShareHash)) Object.defineProperty(shareHash, mark, { value: devShareHash[mark] });
  // (It does not ask a new peer for what it holds in the open.)
  const { h, n, gate, coins } = await level(newClock(), { time, random: () => 0.5, limits: { askHeld: 0 }, node: { verifiers: { verifySpend }, shareHash } });
  // The block that names the send of the next one: the node has it, and not the send.
  assert.deepEqual(h.node.submitTx(h.spend(coins[0])), { ok: true });
  const naming = h.mine({ limit: h.node.ledger.blockBytesLimit() }).block;
  assert.equal(naming.next.length, 1);
  assert.equal(n.node.acceptBlock(naming).ok, true);
  const { node } = h;
  const timeMs = node.tip.timeMs + 60_000n;
  h.clock.ms = timeMs;
  const shareOf = () => honestDagShare({ dag: node.dag, keys: h.keys, timeMs, tier: shareFloorTier(node.dag.bitsRule(node.tip, timeMs)), template: { ...node.candidate({ timeMs, seats: [] }).template } });
  const send = h.spend(coins[1]);
  const share = shareOf().wire;
  if (knows === 'stem') {
    await rogue(n, { listen: true });
    const giver = await paidUp(n, '127.0.111.1', time);
    giver.send(peerSay.relay('tx', blockBody([send], referenceProofWire).items[0], true));
    await settled(() => n.peers.stem.size === 1, 'the send held on the stem');
    giver.send(peerSay.relay('share', share, true));
    await settled(() => n.peers.stem.size === 2, 'the share held on the stem');
  } else if (knows === 'verdict') {
    assert.deepEqual(n.node.submitTx(send), { ok: true });
    assert.deepEqual(n.node.submitTx(h.spend(coins[1], 100n + REPLACE_MIN_RAISE_RHO)), { ok: true });
    assert.equal(n.node.mempool.entries.some((e) => e.tx === send), false, 'gone from the mempool');
  }
  assert.equal(did.runs, { stem: 1, verdict: 2, nothing: 0 }[knows], 'its own check of it');
  const { block } = h.mine({ pool: false, seats: [shareOf()], limit: node.ledger.blockBytesLimit() });
  assert.deepEqual([block.txs.length, block.seats.length, block.shares.length], [1, 1, 0]);
  const base = n.node.height;
  assert.equal(node.height, base + 1);
  assert.deepEqual([n.faults(), n.peers.checkTime.cost.cur], [[], 0]);
  gate.lists.length = 0;
  did.runs = 0;
  did.hashed.length = 0;
  step.ms = 40;
  return { h, n, gate, time, step, did, send, share, block, base };
}
// What the node answers to this under the block's header, and what it cost the node.
async function answered(x, give, told) {
  const r = await (give === freshFrom ? freshFrom(x.n, told, '127.0.112.1', x.time) : syncFrom(x.n, told, '127.0.112.1', x.time));
  await hungUp(r);
  // (The block's own header is hashed at every node alike.)
  const own = told.header.toString('hex');
  return { runs: x.did.runs, ahead: kinds(x.gate), hashes: x.did.hashed.filter((b) => b !== own).length, faults: x.n.faults(), charged: x.n.peers.checkTime.cost.cur, height: x.n.node.height - x.base };
}
// The honest block then comes from another peer, and is taken.
async function thenTaken(x, give) {
  x.step.ms = 0;
  const faults = x.n.faults().length;
  // (Its proof is checked ahead in a sync: let go as it comes.)
  const free = setInterval(() => x.gate.free(), 2);
  try {
    assert.equal((await give(x.n, x.block, '127.0.113.1', x.time)).closed, null);
  } finally {
    clearInterval(free);
  }
  assert.ok(same(x.n, x.h), 'the honest block taken');
  assert.equal(x.n.faults().length, faults);
}

test('a body that is not the one its header names is refused for that alone, fresh and in a sync: no verifier run, and the same fault and the same time charged at every node', async () => {
  for (const give of [freshFrom, syncFrom]) {
    const seen = {};
    for (const knows of ['nothing', 'stem', 'verdict']) {
      const x = await knowing(knows);
      seen[knows] = await answered(x, give, attackDagWire(x.block, 'txs', () => [x.send]));
      if (knows === 'stem') assert.equal(x.n.peers.stem.size, 2, 'and it holds them still');
      await thenTaken(x, give);
    }
    const what = give === freshFrom ? 'fresh' : 'in a sync';
    assert.deepEqual(seen.stem, seen.nothing, `${what}: held on the stem`);
    assert.deepEqual(seen.verdict, seen.nothing, `${what}: only its verdict kept`);
    assert.deepEqual([seen.nothing.runs, seen.nothing.ahead, seen.nothing.hashes, seen.nothing.height], [0, [], 0, 0], what);
    assert.deepEqual(seen.nothing.faults, [give === freshFrom ? 'block:block_template' : 'sync:block_template'], what);
  }
});

test('shares or seats that are not the ones the header names are refused for that alone, fresh and in a sync: no hash of them, and the same fault and the same time charged at every node', async () => {
  const inOrder = (list) => [...list].sort((a, b) => Buffer.compare(headerId(a.header), headerId(b.header)));
  const lies = [
    ['a seat swapped', 'seat_root', (x) => attackDagWire(x.block, 'seats', () => [x.share])],
    ['a seat more', 'seat_root', (x) => attackDagWire(x.block, 'seats', (seats) => inOrder([...seats, x.share]))],
    ['a share more', 'dag_root', (x) => attackDagWire(x.block, 'shares', (shares) => inOrder([...shares, x.share]))],
  ];
  for (const give of [freshFrom, syncFrom]) {
    for (const [what, reason, lie] of lies) {
      const seen = {};
      for (const knows of ['nothing', 'stem']) {
        const x = await knowing(knows);
        seen[knows] = await answered(x, give, lie(x));
        await thenTaken(x, give);
      }
      assert.deepEqual(seen.stem, seen.nothing, `${give.name}, ${what}`);
      assert.deepEqual([seen.nothing.runs, seen.nothing.hashes, seen.nothing.faults], [0, 0, [`${give === freshFrom ? 'block' : 'sync'}:${reason}`]], `${give.name}, ${what}`);
    }
  }
});
