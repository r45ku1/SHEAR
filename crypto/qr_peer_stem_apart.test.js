// Payments on the stem do not compete (crypto/qr/peer.js). Each
// payment handed in, or given by a peer, is a stem of its own: its own slot, edge and embargo,
// and the answer a node gives is the one it gives when it holds nothing else of that coin.
// Which payment of a coin stands is decided in the open alone, by the mempool's rules: the first
// keeps the coin, a replacement pays more (R99), and three replacements at most, counted as the
// open takes them. Honest payments come from the builder kit; an attack breaks one named field.
import test from 'node:test';
import assert from 'node:assert/strict';

import { PEER_MSG as T, peerSay } from './qr/peer.js';
import { blockBody, itemDigest } from './qr/block.js';
import { REPLACE_MIN_RAISE_RHO } from './qr/params.js';
import { walletKeys, honestQTx, honestQReplace, honestQBatch, honestQBatchReplace, attackQTx, referenceVerifySpend, referenceVerifyBatch } from './qr/dev_kit.js';
import { settled, newClock, closePeers, peerNode, rogue, peerTime, readAll, thrownOut } from './qr_dev/peer_kit.js';

test.after(closePeers);

const KNOWN = { ok: false, reason: 'known' };
const RAISE = REPLACE_MIN_RAISE_RHO;
const MEAN = 600_000;
// How long a stem waits whose wait is drawn with this draw.
const waitOf = (draw) => -Math.log(1 - draw) * MEAN;

// A wallet's node `m`, the chain and the coins every node of a test is given.
async function world(count) {
  const m = await peerNode(newClock());
  return { m, coins: m.fund(count) };
}
// A node on that chain, on a clock of its own that steps on by `step.ms` with each run of its verifier
// (`did.runs`). `draw`: what its random draws give; it passes stems on.
async function nodeOf(w, limits = {}) {
  const time = peerTime();
  const step = { ms: 0 };
  const did = { runs: 0 };
  const counted = (verify) => (pub, proof) => {
    did.runs += 1;
    time.ms += step.ms;
    return verify(pub, proof);
  };
  const n = await peerNode(w.m.clock, { time, limits: { askHeld: 0, embargoMeanMs: MEAN, embargoMaxMs: 1e9, idleMs: 1e9, epochMs: 1e9, ...limits }, node: { verifiers: { verifySpend: counted(referenceVerifySpend), verifyBatch: counted(referenceVerifyBatch) } } });
  Object.assign(n, { time, step, did, draw: 0.5 });
  n.peers.random = () => n.draw;
  const r = n.node.syncChain(w.m.node.headers(1, w.m.node.height), (height) => w.m.node.serve(height));
  assert.equal(r.ok, true, r.reason);
  return n;
}
// The same with two edges, whose epoch has begun with a payment of its own (`warm`): its own go by one
// slot, and what a peer gives goes by the slot of the draw as that peer first gives one.
async function relaying(w, warm, limits) {
  const n = await nodeOf(w, limits);
  n.edges = [await rogue(n, { listen: true, via: '127.0.7.1' }), await rogue(n, { listen: true, via: '127.0.8.1' })];
  n.first = await rogue(n, { from: '127.0.2.1' });
  n.second = await rogue(n, { from: '127.0.3.1' });
  n.time.to(n.time.ms + 3000);
  assert.deepEqual(n.peers.submitTx(warm), { ok: true });
  await readAll(n.edges);
  return n;
}

const asStem = (n, tx) => peerSay.relay('tx', blockBody([tx], n.node.proofWire).items[0], true);
const inTheOpen = (n, tx) => peerSay.relay('tx', blockBody([tx], n.node.proofWire).items[0], false);
const nameOf = (n, tx) => itemDigest(tx, n.node.ledger.book).toString('hex');
const heldOf = (n, tx) => [...n.peers.stem.values()].filter((s) => nameOf(n, s.value) === nameOf(n, tx));
const waiting = (n) => n.node.mempool.entries.map((e) => e.id);
const opensOf = (n) => n.events.filter((e) => e.type === 'open').map((e) => [e.ok, e.reason ?? null]);

// A send of one coin with what a replacement of it is built from, and its replacement.
function sendOf(w, coin, fee = 100n) {
  const outputs = [{ addr: walletKeys().address(1).addr, value: 1_000n }, { addr: w.m.keys.address(2).addr, value: coin.note.value - 1_000n - fee }];
  return { inputs: [coin], outputs, fee, ...honestQTx({ ledger: w.m.node.ledger, inputs: [coin], outputs, fee }) };
}
const bump = (w, sent, raise = RAISE) => ({ inputs: sent.inputs, ...honestQReplace({ ledger: w.m.node.ledger, inputs: sent.inputs, outputs: sent.outputs, fee: sent.fee, replaced: 0, raise }) });
// A send and `count` replacements, each of the one before.
function ladder(w, coin, count) {
  const out = [sendOf(w, coin)];
  while (out.length <= count) out.push(bump(w, out.at(-1)));
  return out.map((s) => s.tx);
}

// Give a node a payment, by its wallet or as a stem of its second peer: what is answered, what the
// check costs and whom, what goes to which edge, and how long the payment then waits.
async function answer(n, tx, way) {
  await readAll(n.edges);
  const had = n.edges.map((e) => e.got.length);
  const peer = [...n.peers.peers].find((p) => p.key === `127.0.3.1:${n.second.port}`);
  assert.ok(peer);
  Object.assign(peer.checkTime, { ms: 10, at: n.time.ms });
  const from = n.time.ms;
  const runs = n.did.runs;
  n.step.ms = 4;
  let said = null;
  if (way === 'wallet') said = n.peers.submitTx(tx);
  else {
    n.second.send(asStem(n, tx));
    await readAll([n.second]);
  }
  n.step.ms = 0;
  await readAll(n.edges);
  const [held, ...more] = heldOf(n, tx);
  const { slots, self } = n.peers.epoch;
  return {
    said,
    runs: n.did.runs - runs,
    took: n.time.ms - from,
    charged: Math.round(10 - peer.checkTime.ms),
    // (By the node's own slot, and by the other.)
    sent: [self, 1 - self].map((i) => {
      const at = n.edges.findIndex((e) => e.key === slots[i].key);
      return n.edges[at].got.slice(had[at]).filter((m) => m.t === T.tx).map((m) => [m.stem, m.item.core.toString('hex')]);
    }),
    held: held !== undefined && more.length === 0,
    slotIsOwn: held?.slot === self,
    wait: held ? Math.round(held.timer.at - n.time.ms) : null,
    peer: [n.second.closed, n.faults()],
  };
}

test('a node that holds a payment of a coin on its stem answers another payment of that coin as a node that holds none of it does, handed in or given by a peer: the same answer, one check, the same charge, the same messages on the same edge, a wait of its own', async () => {
  const w = await world(4);
  const warm = sendOf(w, w.coins[0]).tx;
  const [s, r1, r2, r3, r4, r5] = ladder(w, w.coins[1], 5);
  // A batch of two coins, and its replacement.
  const spends = w.coins.slice(2, 4).map((coin) => {
    const { inputs, outputs, fee } = sendOf(w, coin);
    return { inputs, outputs, fee };
  });
  const both = honestQBatch({ ledger: w.m.node.ledger, spends });
  // [what the holder holds, the payment that comes]
  const cases = {
    'a second spend': [[s], sendOf(w, w.coins[1]).tx],
    'a valid replacement': [[s], r1],
    'a replacement that raises the levy by too little': [[s], sendOf(w, w.coins[1], 100n + RAISE - 1n).tx],
    'a fourth copy': [[s, r1, r2], r3],
    'a fifth copy': [[s, r1, r2, r3], r4],
    'a sixth copy': [[s, r1, r2, r3, r4], r5],
    'a batch\'s replacement': [[both.batch], honestQBatchReplace({ ledger: w.m.node.ledger, spends, replaced: 0 }).batch],
  };
  for (const [what, [holds, comes]] of Object.entries(cases)) {
    for (const way of ['wallet', 'peer']) {
      const at = `${what}, ${way}`;
      const holder = await relaying(w, warm);
      // (What it holds came from a peer whose stems go by the other slot, and waits less long.)
      holder.draw = 0.3;
      for (const tx of holds) {
        holder.first.send(asStem(holder, tx));
        await readAll([holder.first]);
      }
      holder.draw = 0.5;
      assert.equal(holder.peers.stem.size, 1 + holds.length, `${at}: held side by side`);
      const kept = holds.map((tx) => {
        const [h] = heldOf(holder, tx);
        return [h, h.timer, h.slot, h.edge];
      });
      const seen = await answer(holder, comes, way);
      const stranger = await answer(await relaying(w, warm), comes, way);
      assert.deepEqual([stranger.held, stranger.said, stranger.runs, stranger.sent.map((x) => x.length)], [true, way === 'wallet' ? { ok: true } : null, 1, [1, 0]], at);
      assert.equal(stranger.wait, Math.round(waitOf(0.5)), at);
      assert.deepEqual(seen, stranger, at);
      // What was held stays as it was.
      for (const [i, [h, timer, slot, edge]] of kept.entries()) {
        assert.deepEqual([heldOf(holder, holds[i])[0] === h, h.timer === timer, h.slot === slot, h.edge === edge], [true, true, true, true], at);
      }
      assert.deepEqual(waiting(holder), [], at);
    }
  }
});

test('two payments of one coin on the stem: whichever opens first, the mempool holds one spend of the coin by its own rule, the other is refused as it is opened, and a block holds one', async () => {
  const w = await world(1);
  const s = sendOf(w, w.coins[0]);
  const flat = sendOf(w, w.coins[0]).tx;
  const more = bump(w, s).tx;
  // [the one that opens first, the other, what the openings say, the one that stands]
  const cases = {
    'a second spend opens second': [s.tx, flat, [[true, null], [false, 'replace_levy']], s.tx],
    'a second spend opens first': [flat, s.tx, [[true, null], [false, 'replace_levy']], flat],
    'a speed-up opens second': [s.tx, more, [[true, null], [true, null]], more],
    'a speed-up opens first': [more, s.tx, [[true, null], [false, 'replace_levy']], more],
  };
  for (const [what, [early, late, opens, stands]] of Object.entries(cases)) {
    // (Handed in with the later one first, and with the earlier one first.)
    for (const order of [[late, early], [early, late]]) {
      const n = await nodeOf(w);
      for (const tx of order) {
        n.draw = tx === early ? 0.1 : 0.5;
        assert.deepEqual(n.peers.submitTx(tx), { ok: true }, what);
      }
      assert.deepEqual([n.peers.stem.size, waiting(n)], [2, []], what);
      const from = n.time.ms;
      n.time.to(from + waitOf(0.1) + 10);
      assert.deepEqual([waiting(n), n.peers.stem.size], [[nameOf(n, early)], 1], `${what}: the first is taken`);
      n.time.to(from + waitOf(0.5) + 10);
      assert.deepEqual([opensOf(n), waiting(n), n.peers.stem.size, n.peers.stemKeys.size], [opens, [nameOf(n, stands)], 0, 0], what);
      const { txs } = n.mineHeld();
      assert.deepEqual(txs.map((tx) => nameOf(n, tx)), [nameOf(n, stands)], `${what}: one spend in the block`);
      assert.equal(waiting(n).length, 0, what);
    }
  }
});

test('a held payment is not shut out by another of its coin that comes later from another peer: it opens at its own time, and is taken when it opens first', async () => {
  const w = await world(2);
  const warm = sendOf(w, w.coins[0]).tx;
  const s = sendOf(w, w.coins[1]);
  for (const [what, later] of [['a second spend', sendOf(w, w.coins[1]).tx], ['one that pays more', bump(w, s).tx]]) {
    const n = await relaying(w, warm);
    n.draw = 0.3;
    n.first.send(asStem(n, s.tx));
    await readAll([n.first]);
    const [held] = heldOf(n, s.tx);
    const { at } = held.timer;
    n.draw = 0.5;
    n.second.send(asStem(n, later));
    await readAll([n.second]);
    assert.deepEqual([heldOf(n, s.tx)[0] === held, held.timer.at === at, heldOf(n, later).length], [true, true, 1], what);
    n.time.to(at);
    assert.deepEqual([waiting(n), opensOf(n)], [[nameOf(n, s.tx)], [[true, null]]], what);
    assert.deepEqual([n.first.closed, n.second.closed, n.faults()], [null, null, []], what);
  }
});

test('attack: a payment of a held coin whose proof does not hold is never held: its sender is hung up on, and what is held stays', async () => {
  const w = await world(2);
  const n = await relaying(w, sendOf(w, w.coins[0]).tx);
  const s = sendOf(w, w.coins[1]);
  n.first.send(asStem(n, s.tx));
  await readAll([n.first]);
  const held = [...n.peers.stem.keys()];
  const forged = attackQTx(bump(w, s).tx, 'fee', (fee) => fee + 1n);
  n.second.send(asStem(n, forged));
  await thrownOut(n, n.second, 'tx:spend_proof:binding');
  assert.deepEqual([[...n.peers.stem.keys()], waiting(n)], [held, []]);
});

test('many payments of one coin cost their giver what as many payments of different coins cost it, a check of its own time each, and are bounded by the stem pool alone: there is no count for a coin', async () => {
  const COUNT = 6;
  const w = await world(COUNT + 1);
  const warm = sendOf(w, w.coins[0]).tx;
  const one = Array.from({ length: COUNT }, () => sendOf(w, w.coins[1]).tx);
  const apart = w.coins.slice(1).map((coin) => sendOf(w, coin).tx);
  const seen = {};
  for (const [what, txs] of Object.entries({ one, apart })) {
    const n = await relaying(w, warm);
    const peer = [...n.peers.peers].find((p) => p.key === `127.0.3.1:${n.second.port}`);
    Object.assign(peer.checkTime, { ms: 10, at: n.time.ms });
    const runs = n.did.runs;
    n.step.ms = 1;
    for (const tx of txs) n.second.send(asStem(n, tx));
    await readAll([n.second]);
    n.step.ms = 0;
    await readAll(n.edges);
    seen[what] = {
      runs: n.did.runs - runs, charged: Math.round(10 - peer.checkTime.ms), held: n.peers.stem.size,
      sent: n.edges.map((e) => e.asked(T.tx).length).sort(), opened: opensOf(n), closed: n.second.closed, faults: n.faults(),
    };
  }
  assert.deepEqual([seen.apart.runs, seen.apart.charged, seen.apart.held, seen.apart.opened], [COUNT, COUNT, COUNT + 1, []]);
  assert.deepEqual(seen.one, seen.apart);
  // The pool's bound holds for them as for any: with one more, room is made by opening the oldest given.
  const n = await relaying(w, warm, { stemPoolMax: 3 });
  for (const tx of one.slice(0, 2)) n.second.send(asStem(n, tx));
  await readAll([n.second]);
  assert.deepEqual([n.peers.stem.size, opensOf(n)], [3, []]);
  n.second.send(asStem(n, one[2]));
  await readAll([n.second]);
  assert.deepEqual([n.peers.stem.size, opensOf(n), waiting(n)], [3, [[true, null]], [nameOf(n, one[0])]]);
});

test('a payment handed in again while another of its coin is held too is known, at one check, and keeps its place and its wait', async () => {
  const w = await world(2);
  const n = await relaying(w, sendOf(w, w.coins[0]).tx);
  const s = sendOf(w, w.coins[1]);
  assert.deepEqual(n.peers.submitTx(s.tx), { ok: true });
  assert.deepEqual(n.peers.submitTx(bump(w, s).tx), { ok: true });
  const [held] = heldOf(n, s.tx);
  const { timer, edge } = held;
  await readAll(n.edges);
  const had = n.edges.map((e) => e.asked(T.tx).length);
  const { runs } = n.did;
  assert.deepEqual(n.peers.submitTx(s.tx), KNOWN);
  await readAll(n.edges);
  assert.equal(n.did.runs - runs, 1);
  assert.deepEqual([heldOf(n, s.tx)[0] === held, held.timer === timer, held.edge === edge, n.peers.stem.size], [true, true, true, 3]);
  assert.deepEqual(n.edges.map((e) => e.asked(T.tx).length), had, 'an edge is sent a stem once');
});

test('copies that never came into the open do not use up the three replacements: a node that held four on its stem takes and refuses open copies as a node that held none', async () => {
  const w = await world(2);
  const warm = sendOf(w, w.coins[0]).tx;
  const copies = ladder(w, w.coins[1], 8);
  const [held, open] = [copies.slice(0, 4), copies.slice(4)];
  const seen = {};
  for (const holds of [true, false]) {
    const n = await relaying(w, warm);
    if (holds) for (const tx of held) assert.deepEqual(n.peers.submitTx(tx), { ok: true });
    assert.equal(n.peers.stem.size, holds ? 5 : 1);
    // The first in the open, three replacements, and one past them.
    for (const tx of open) {
      n.second.send(inTheOpen(n, tx));
      await readAll([n.second]);
    }
    seen[holds] = [opensOf(n), waiting(n), n.node.mempool.entries[0].replaced, n.second.closed, n.faults()];
    // What was held opens at its own time, is worth less than what stands, and changes nothing.
    n.events.length = 0;
    n.time.to(n.time.ms + waitOf(0.5) + 10_000);
    assert.deepEqual(waiting(n).filter((id) => id !== nameOf(n, warm)), [nameOf(n, open[3])]);
    assert.deepEqual(opensOf(n).filter(([ok]) => !ok).length, holds ? 4 : 0);
  }
  assert.deepEqual(seen.false, [[[true, null], [true, null], [true, null], [true, null], [false, 'replace_limit']], [nameOf(w.m, open[3])], 3, null, []]);
  assert.deepEqual(seen.true, seen.false);
});

test('who handed a payment in is told once if the mempool does not take it when its stem ends, by its wait or by a peer\'s open copy; not where it is taken; and no one else is told', async () => {
  const w = await world(2);
  const s = sendOf(w, w.coins[0]);
  const more = bump(w, s).tx;
  const told = [];
  const teller = (who) => (digest, reason) => told.push([who, digest.toString('hex'), reason]);
  // Its wait ends after a payment of its coin that pays more is in the open.
  const n = await nodeOf(w);
  const [a, b] = [teller('a'), teller('b')];
  n.draw = 0.1;
  assert.deepEqual(n.peers.submitTx(more, teller('c')), { ok: true });
  n.draw = 0.5;
  assert.deepEqual(n.peers.submitTx(s.tx, a), { ok: true });
  // (Handed in again: by the same link, by another, and by one that asks to be told of nothing.)
  assert.deepEqual([n.peers.submitTx(s.tx, a), n.peers.submitTx(s.tx, b), n.peers.submitTx(s.tx)], [KNOWN, KNOWN, KNOWN]);
  n.time.to(n.time.ms + waitOf(0.1) + 10);
  assert.deepEqual([waiting(n), told], [[nameOf(n, more)], []], 'taken: nothing to tell');
  n.time.to(n.time.ms + waitOf(0.5));
  assert.deepEqual(told, [['a', nameOf(n, s.tx), 'replace_levy'], ['b', nameOf(n, s.tx), 'replace_levy']]);
  // Refused as it is handed in: the answer says so, and no more is told.
  assert.deepEqual(n.peers.submitTx(s.tx, a), { ok: false, reason: 'replace_levy' });
  n.time.to(n.time.ms + 2 * MEAN);
  assert.equal(told.length, 2);

  // A peer's open copy ends the stem, and there is no room for it.
  const full = await nodeOf(w);
  full.node.mempool.maxBytes = 10;
  told.length = 0;
  assert.deepEqual(full.peers.submitTx(s.tx, a), { ok: true });
  const peer = await rogue(full, { from: '127.0.2.1' });
  full.time.to(full.time.ms + 3000);
  peer.send(inTheOpen(full, s.tx));
  await settled(() => opensOf(full).length === 1, 'read');
  assert.deepEqual([told, full.peers.stem.size, peer.asked(T.tx).length], [[['a', nameOf(full, s.tx), 'mempool_full']], 0, 0]);

  // A stem given by a peer and never handed in: nobody to tell.
  const given = await relaying(w, sendOf(w, w.coins[1]).tx);
  told.length = 0;
  given.node.mempool.maxBytes = 10;
  given.first.send(asStem(given, s.tx));
  await readAll([given.first]);
  given.time.to(given.time.ms + waitOf(0.5) + 10);
  assert.deepEqual([opensOf(given).length, told, given.first.closed], [2, [], null]);
});
