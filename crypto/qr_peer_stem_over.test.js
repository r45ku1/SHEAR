// The stem of a node (crypto/qr/peer.js): when what it holds is over, what a check of the node's own
// counts for, and which refusals it remembers. What a peer can see of any of it is the same at every
// node, whatever is on its stem and whoever made it.
import test from 'node:test';
import assert from 'node:assert/strict';

import { PEER_MSG as T, peerSay, shortBlock } from './qr/peer.js';
import { blockBody, itemDigest } from './qr/block.js';
import { SHARE_VALID_BLOCKS, shareFloorTier } from './qr/share_dag.js';
import { walletKeys, devShareHash, honestDagShare, attackDagWire, referenceVerifySpend } from './qr/dev_kit.js';
import { settled, same, newClock, closePeers, peerNode, join, rogue, peerTime, readAll, thrownOut } from './qr_dev/peer_kit.js';

test.after(closePeers);

const KNOWN = { ok: false, reason: 'known' };
const wireOf = (x, tx) => blockBody([tx], x.node.proofWire).items[0];
const asStem = (x, tx) => peerSay.relay('tx', wireOf(x, tx), true);
const eventsOf = (x, type) => x.events.filter((e) => e.type === type);

// A node that passes stems on and holds a stem for a second (`embargoMaxMs`), on a clock of its own
// that steps on by `step.ms` with each spend proof it checks and each hash it makes.
async function stepping(limits = {}) {
  const time = peerTime();
  const step = { ms: 0 };
  const verifySpend = (pub, proof) => {
    time.ms += step.ms;
    return referenceVerifySpend(pub, proof);
  };
  const shareHash = (header) => {
    time.ms += step.ms;
    return devShareHash(header);
  };
  const n = await peerNode(newClock(), { time, random: () => 0.5, limits: { embargoMeanMs: 1e15, embargoMaxMs: 1000, ...limits }, node: { verifiers: { verifySpend }, shareHash } });
  return Object.assign(n, { time, step });
}
// A share a miner makes on the node's tip.
function shareOn(x) {
  const timeMs = x.node.tip.timeMs + 60_000n;
  if (timeMs > x.clock.ms) x.clock.ms = timeMs;
  const made = x.node.candidate({ timeMs, seats: [] });
  assert.equal(made.ok, true, made.reason);
  return honestDagShare({ dag: x.node.dag, keys: walletKeys(), tier: shareFloorTier(made.bits), template: made.template, timeMs });
}

test('a check the node makes for itself counts in what a new connection owes, as one made for a peer does, and is charged to no peer', async () => {
  const cases = {
    'a payment its wallet hands in': (n, tx) => [() => {}, () => assert.deepEqual(n.peers.submitTx(tx), { ok: true })],
    'a payment its wallet hands in again': (n, tx) => [() => n.peers.submitTx(tx), () => assert.deepEqual(n.peers.submitTx(tx), KNOWN)],
    'a stem it opens when its wait is over': (n, tx) => [() => n.peers.submitTx(tx), () => {
      n.time.to(n.time.ms + 1000);
      assert.equal(n.node.mempool.entries.length, 1);
    }],
    'a share of its own miner': (n) => {
      // (Made with nothing kept of its hash, as a miner beside the node makes it.)
      const { wire } = n.node.unkept(() => shareOn(n));
      return [() => {}, () => assert.deepEqual(n.peers.submitShare(wire), { ok: true })];
    },
  };
  for (const [what, make] of Object.entries(cases)) {
    const n = await stepping();
    const [coin] = n.fund(1);
    await rogue(n, { from: '127.0.2.1' });
    const [before, act] = make(n, n.spend(coin));
    before();
    const { checkTime } = n.peers;
    assert.equal(checkTime.cost.cur, 0, what);
    const charged = () => [checkTime.in.ms, checkTime.out.ms, ...[...n.peers.peers].map((p) => p.checkTime.ms)];
    const was = charged();
    n.step.ms = 400;
    act();
    n.step.ms = 0;
    assert.equal(checkTime.cost.cur, 400, what);
    assert.deepEqual(charged(), was, `${what}: charged to no peer`);
    const r = await rogue(n, { from: '127.0.3.1' });
    assert.equal(n.peers.paidUp(`127.0.3.1:${r.port}`), false, `${what}: a new connection owes it`);
  }
});

test('a stem refused for the node\'s own state (no room for it where it is opened at once) is not remembered as refused: each copy is checked again; one refused for its sender\'s fault is remembered, and not checked again', async () => {
  const n = await peerNode(newClock(), { random: () => 0.5 });
  const [coin, one, two] = n.fund(3);
  // (It dialled no one, so it opens a stem it is given at once.)
  n.node.mempool.maxBytes = 10;
  const tx = n.spend(coin);
  for (const from of ['127.0.2.1', '127.0.3.1']) {
    const calls = n.calls.n;
    const r = await rogue(n, { from });
    r.send(asStem(n, tx));
    await settled(() => n.calls.n > calls, `checked, from ${from}`);
    await readAll([r]);
    assert.deepEqual([n.calls.n - calls, n.peers.rejects.size, n.peers.stem.size, r.closed], [1, 0, 0, null], from);
  }
  const bad = peerSay.relay('tx', attackDagWire(wireOf(n, n.spend(one)), 'proof', () => wireOf(n, n.spend(two)).proof), true);
  for (const checks of [1, 0]) {
    const calls = n.calls.n;
    const r = await rogue(n);
    r.send(bad);
    await thrownOut(n, r, 'tx:spend_proof:binding');
    assert.deepEqual([n.calls.n - calls, n.peers.rejects.size], [checks, 1]);
  }
});

// `n` and a miner's node `b` on one chain, not linked.
async function withMiner(x) {
  const b = await peerNode(x.clock);
  if (x.node.height > 0) assert.equal(b.node.syncChain(x.node.headers(1, x.node.height), (height) => x.node.serve(height)).ok, true);
  return b;
}

test('a held payment that a block the node takes has mined is over, fresh and in a sync: held no more, sent to no edge that comes after, never opened; one that is still good goes on', async () => {
  for (const way of ['fresh', 'in a sync']) {
    const n = await stepping();
    const [mined, waits] = n.fund(2).map((coin) => n.spend(coin));
    const b = await withMiner(n);
    // (No edge yet: both wait for one.)
    for (const tx of [mined, waits]) assert.deepEqual(n.peers.submitTx(tx), { ok: true });
    assert.deepEqual(b.node.submitTx(mined), { ok: true });
    // The first block names it, the second holds it.
    const blocks = [b.mine(), b.mine()];
    assert.deepEqual(blocks.map((x) => x.txs.length), [0, 1]);
    if (way === 'fresh') {
      assert.equal(n.peers.acceptBlock(blocks[0].block).ok, true);
      assert.equal(n.peers.stem.size, 2, 'named, and not mined yet');
      assert.equal(n.peers.acceptBlock(blocks[1].block).ok, true);
    } else {
      await join(b, n);
      await settled(() => same(n, b), 'synced');
    }
    assert.deepEqual([...n.peers.stem.values()].map((s) => s.value), [waits], way);
    assert.equal(n.peers.stemKeys.size, n.node.ledger.shows(waits).length, way);
    assert.deepEqual([...n.peers.seen.values()].filter((state) => state === 'stem').length, 1, way);
    // An edge comes: it is sent the good one alone.
    const edge = await rogue(n, { listen: true });
    const stems = () => edge.asked(T.tx).filter((m) => m.stem);
    n.time.to(n.time.ms + 10);
    await settled(() => stems().length > 0, 'the edge sent what waited');
    await readAll([edge]);
    assert.equal(stems().length, 1, way);
    // The wait of both is over: the good one is opened, and nothing else.
    n.time.to(n.time.ms + 1000);
    assert.deepEqual(eventsOf(n, 'open').map((e) => e.ok), [true], way);
    assert.deepEqual([n.peers.stem.size, n.node.mempool.entries.length, n.faults()], [0, 1, []], way);
  }
});

test('a block that spends a coin ends every held payment of that coin, whichever of them it holds, and one it never saw: none is opened, and a payment of another coin stays held', async () => {
  for (const mined of ['one that is held', 'one the node never saw']) {
    const n = await stepping();
    const [coin, other] = n.fund(2);
    const same3 = [n.spend(coin), n.spend(coin), n.spend(coin, 500n)];
    const waits = n.spend(other);
    const b = await withMiner(n);
    for (const tx of [...same3, waits]) assert.deepEqual(n.peers.submitTx(tx), { ok: true });
    assert.equal(n.peers.stem.size, 4, mined);
    assert.deepEqual(b.node.submitTx(mined === 'one that is held' ? same3[1] : n.spend(coin, 300n)), { ok: true });
    const blocks = [b.mine(), b.mine()];
    assert.deepEqual(blocks.map((x) => x.txs.length), [0, 1]);
    for (const { block } of blocks) assert.equal(n.peers.acceptBlock(block).ok, true);
    assert.deepEqual([...n.peers.stem.values()].map((s) => s.value), [waits], mined);
    assert.equal(n.peers.stemKeys.size, n.node.ledger.shows(waits).length, mined);
    assert.deepEqual(eventsOf(n, 'open'), [], `none was opened: ${mined}`);
    n.time.to(n.time.ms + 1000);
    assert.deepEqual([eventsOf(n, 'open').map((e) => e.ok), n.node.mempool.entries.length, n.peers.stem.size], [[true], 1, 0], mined);
  }
});

test('a held share that a block the node takes seats is over, and so is one grown too old for the chain; a share still good for the next block stays held', async () => {
  const n = await stepping({ embargoMaxMs: 600_000 });
  n.mine();
  const b = await withMiner(n);
  const [seated, other] = [shareOn(n), shareOn(n)];
  for (const s of [seated, other]) assert.deepEqual(n.peers.submitShare(s.wire), { ok: true });
  const held = () => [...n.peers.stem.values()].map((s) => s.value.header.toString('hex'));
  const take = (made) => assert.equal(n.peers.acceptBlock(made.block).ok, true);
  take(b.mine({ pool: false, seats: [seated] }));
  assert.deepEqual(held(), [other.wire.header.toString('hex')]);
  for (let i = 0; i < SHARE_VALID_BLOCKS; i++) take(b.mine({ pool: false }));
  assert.deepEqual([held(), eventsOf(n, 'open'), n.peers.seen.size], [[], [], 0]);
});

test('a payment whose opening failed in the node is not seen as on the stem any more: who handed it in is told, and handed in again it is taken and held again, never told known with nothing held', async () => {
  const n = await stepping();
  const [coin] = n.fund(1);
  const tx = n.spend(coin);
  const told = [];
  assert.deepEqual(n.peers.submitTx(tx, (digest, reason) => told.push([digest.toString('hex'), reason])), { ok: true });
  // (The node itself fails once, as its wait ends.)
  n.node.submitTx = () => { throw new Error('the node failed'); };
  assert.throws(() => n.time.to(n.time.ms + 1000), /the node failed/);
  delete n.node.submitTx;
  assert.deepEqual([n.peers.stem.size, n.peers.seen.size], [0, 0]);
  assert.deepEqual(told, [[itemDigest(tx, n.node.ledger.book).toString('hex'), 'node_fault']]);
  assert.deepEqual(n.peers.submitTx(tx), { ok: true });
  assert.equal(n.peers.stem.size, 1);
  n.time.to(n.time.ms + 1000);
  assert.equal(n.node.mempool.entries.length, 1);
});

test('a stem refused for the node\'s own state is checked each time it is given, by the same peer, by its address group and by another, as at a node that holds that stem', async () => {
  // edge: the node dialled a peer, so it holds a stem it is given; else it opens it at once.
  const scene = async (edge) => {
    const n = await stepping({ embargoMaxMs: 3_600_000, idleMs: 1e9 });
    const coins = n.fund(1);
    if (edge) await rogue(n, { listen: true });
    // Two peers of one address group, and one of another.
    const [one, near, far] = [await rogue(n, { from: '127.0.2.1' }), await rogue(n, { from: '127.0.2.2' }), await rogue(n, { from: '127.0.3.1' })];
    // What a stem from this peer costs: each check is one ms here.
    const cost = async (r, tx) => {
      const from = n.time.ms;
      n.step.ms = 1;
      r.send(asStem(n, tx));
      await readAll([r]);
      n.step.ms = 0;
      return n.time.ms - from;
    };
    const round = async (tx) => {
      const out = [];
      for (const r of [one, one, near, far, far, one]) out.push(await cost(r, tx));
      return out;
    };
    const calm = () => assert.deepEqual([[one, near, far].map((r) => r.closed), n.faults(), eventsOf(n, 'stem_unread')], [[null, null, null], [], []]);
    return { n, coins, round, calm };
  };
  // A node that takes the stem and holds it.
  const holder = await scene(true);
  const answers = await holder.round(holder.n.spend(holder.coins[0]));
  assert.deepEqual([answers, holder.n.peers.stem.size], [[1, 1, 1, 1, 1, 1], 1]);
  holder.calm();
  // One that opens it at once and has no room for it.
  const { n, coins, round, calm } = await scene(false);
  const tx = n.spend(coins[0]);
  n.node.mempool.maxBytes = 10;
  assert.deepEqual(await round(tx), answers, 'answered as where it is held');
  assert.deepEqual([n.peers.stem.size, n.node.mempool.entries.length, n.peers.rejects.size], [0, 0, 0]);
  calm();
});

// Watch the seat list of the node: `seen.n`, how often it is read outside the taking of a block,
// once one is taken. fail: such a reading throws. onTaken: called as a block is taken.
function seatsRead(n, { fail = false, onTaken = () => {} } = {}) {
  const { node } = n;
  const seen = { n: 0 };
  let inside = 0;
  let taken = false;
  for (const way of ['acceptBlock', 'syncChain']) {
    const take = node[way].bind(node);
    node[way] = (...args) => {
      inside += 1;
      try {
        const r = take(...args);
        if (r.ok) {
          taken = true;
          onTaken();
        }
        return r;
      } finally {
        inside -= 1;
      }
    };
  }
  const seatList = node.seatList.bind(node);
  node.seatList = () => {
    if (taken && inside === 0) {
      seen.n += 1;
      if (fail) throw new Error('the store failed');
    }
    return seatList();
  };
  return seen;
}

test('with nothing held on the stem, or at a node that has halted, the taking of a block reads no seat list for the stem; with something held it does', async () => {
  for (const [what, holds, halts, reads] of [['nothing held', false, false, 0], ['halted', true, true, 0], ['one held', true, false, 1]]) {
    const n = await stepping();
    const [coin] = n.fund(1);
    const b = await withMiner(n);
    if (holds) assert.deepEqual(n.peers.submitTx(n.spend(coin)), { ok: true });
    const seen = seatsRead(n, { onTaken: () => { if (halts) n.node.halted = 'qr_node_store:stopped'; } });
    assert.equal(n.peers.acceptBlock(b.mine().block).ok, true, what);
    assert.deepEqual([seen.n, n.peers.stem.size], [reads, holds ? 1 : 0], what);
  }
});

test('a fault of the node as it looks at its stem after a block does not come out of the block\'s taking: its own, one a peer tells and one of a sync are taken, no peer is hung up on, and what was held stays held', async () => {
  const atTip = (n, b) => n.node.tip.id.equals(b.node.tip.id);
  const ways = {
    'its own': async (n, b, block) => assert.equal(n.peers.acceptBlock(block).ok, true),
    'told by a peer': async (n, b, block) => {
      const r = await rogue(n, { from: '127.0.2.1' });
      r.send(shortBlock(block, b.node.proofWire, b.node.height, b.node.work));
      await settled(() => atTip(n, b), 'taken');
      await readAll([r]);
      assert.equal(r.closed, null);
    },
    'in a sync': async (n, b) => {
      await join(b, n);
      await settled(() => atTip(n, b) && eventsOf(n, 'sync').length > 0 && n.peers.sync === null, 'the sync over', 5000);
    },
  };
  for (const [way, take] of Object.entries(ways)) {
    const n = await stepping();
    const [coin] = n.fund(1);
    const b = await withMiner(n);
    assert.deepEqual(n.peers.submitTx(n.spend(coin)), { ok: true });
    const { block } = b.mine();
    const seen = seatsRead(n, { fail: true });
    await take(n, b, block);
    assert.ok(seen.n > 0, `the stem was looked at: ${way}`);
    assert.deepEqual([atTip(n, b), n.peers.stem.size, eventsOf(n, 'closed'), n.faults()], [true, 1, [], []], way);
  }
});
