// What is in the open at a node and is not shown to an asker yet (qr/shown.js, qr/peer.js)
// shows in no answer to it. The same payment or share, or another of its
// coin or commitment, that the asker hands in or gives is read, checked once, charged and
// answered as by a node that does not hold the entry, and from the moment the entry is shown to
// the asker by what the node holds. The mempool itself goes by all it holds and takes nothing twice.
// Here too: a replaced copy stays in the answers to an asker until its replacement is shown to it,
// and an entry is told by the wait of its present taking, and told also over a link that had no
// room at that moment.
import test from 'node:test';
import assert from 'node:assert/strict';

import { PEER, PEER_MSG as T, peerSay } from './qr/peer.js';
import { blockBody, blockTxs, headerId, itemDigest } from './qr/block.js';
import { shareFloorTier } from './qr/share_dag.js';
import { shownWait } from './qr/shown.js';
import { MEMPOOL_ASIDE_MAX_BYTES } from './qr/mempool.js';
import { MAX_FRESH_BLOCK_BYTES, REPLACE_MIN_RAISE_RHO } from './qr/params.js';
import { walletKeys, honestQTx, honestQReplace, honestDagShare, attackDagShare, devShareHash, referenceVerifySpend } from './qr/dev_kit.js';
import { settled, newClock, closePeers, peerNode, rogue, peerTime, readAll } from './qr_dev/peer_kit.js';

test.after(closePeers);

const MOST = PEER.fluffMaxMs;
const KNOWN = { ok: false, reason: 'known' };
const refused = (reason) => ({ ok: false, reason });
const hex = (b) => b.toString('hex');
const nameOf = (n, tx) => hex(itemDigest(tx, n.node.ledger.book));
const waiting = (n) => n.node.mempool.entries.map((e) => e.id);
const byLength = (a, b) => a.length - b.length;

// A node `m` whose wallet has `count` coins on its chain.
async function world(count) {
  const m = await peerNode(newClock());
  return { m, coins: m.fund(count) };
}
function sendOf({ m }, coin, fee = 100n) {
  const outputs = [{ addr: walletKeys().address(1).addr, value: 1_000n }, { addr: m.keys.address(2).addr, value: coin.note.value - 1_000n - fee }];
  return { inputs: [coin], outputs, fee, ...honestQTx({ ledger: m.node.ledger, inputs: [coin], outputs, fee }) };
}
const bump = ({ m }, sent) => ({ inputs: sent.inputs, ...honestQReplace({ ledger: m.node.ledger, inputs: sent.inputs, outputs: sent.outputs, fee: sent.fee, replaced: 0, raise: REPLACE_MIN_RAISE_RHO }) });

// Give this machine's address group, of which every asker here is, a secret with which its wait for
// each of these entries is from `lo` to `hi` ms.
function waitsFor(n, ids, lo, hi) {
  for (let i = 0; i < 4_000_000; i++) {
    const salt = Buffer.alloc(32);
    salt.writeUInt32BE(i);
    if (!ids.every((id) => {
      const wait = shownWait(salt, id, PEER);
      return wait >= lo && wait <= hi;
    })) continue;
    const { askers } = n.peers;
    const { random } = askers;
    askers.random = () => salt;
    askers.of('here');
    askers.random = random;
    return ids.map((id) => Math.ceil(shownWait(salt, id, PEER)));
  }
  throw new Error('no such secret');
}
// A node on that chain with the waits of a node in use, two edges, a peer that gives (`giver`) and
// one from which what is in the open comes (`source`). Its two clocks stand still until go(ms), and
// its own steps on by `step.ms` with each check (`did.runs`). ids: the entries whose waits are from
// 5 to 13 s here.
async function nodeOf(w, ids, limits = {}) {
  const time = peerTime();
  const clock = { ms: w.m.clock.ms };
  const step = { ms: 0 };
  const did = { runs: 0 };
  const counted = (fn) => (...args) => {
    did.runs += 1;
    time.ms += step.ms;
    return fn(...args);
  };
  const n = await peerNode(clock, {
    time, random: () => 0.5,
    limits: { askHeld: 0, fluffMeanMs: PEER.fluffMeanMs, embargoMaxMs: 1e9, idleMs: 1e9, epochMs: 1e9, ...limits },
    node: { verifiers: { verifySpend: counted(referenceVerifySpend) }, shareHash: counted(devShareHash), proofLater: counted(async ({ pub, proof }) => referenceVerifySpend(pub, proof)) },
  });
  const r = n.node.syncChain(w.m.node.headers(1, w.m.node.height), (height) => w.m.node.serve(height));
  assert.equal(r.ok, true, r.reason);
  Object.assign(n, { time, step, did });
  n.waits = waitsFor(n, ids, 5_000, 13_000);
  n.edges = [await rogue(n, { listen: true }), await rogue(n, { listen: true })];
  n.source = await rogue(n, { from: '127.0.2.1' });
  n.giver = await rogue(n, { from: '127.0.3.1' });
  time.to(time.ms + 3_000);
  n.go = (ms) => {
    clock.ms += BigInt(ms);
    time.to(time.ms + ms);
  };
  return n;
}
const wireOf = (n, kind, value) => (kind === 'tx' ? blockBody([value], n.node.proofWire).items[0] : value);
const relayed = (n, kind, value, stem) => peerSay.relay(kind, wireOf(n, kind, value), stem);
async function intoOpen(n, value, kind = 'tx') {
  n.source.send(relayed(n, kind, value, false));
  await readAll([n.source]);
  const { mempool, shares } = n.node;
  assert.ok(kind === 'tx' ? mempool.held(nameOf(n, value)) !== null : shares.has(headerId(value.header)), 'in the open');
}
const kindOf = (m) => (m.t === T.tx ? 'tx' : m.t === T.share ? 'share' : null);
// What comes of a payment or share handed in on this machine ('link': its proof checked off the
// node's thread), or given by a peer along the stem or
// in the open: the answer, the checks, their time and what of it the peer is charged (a payment's
// check is beside the thread: nothing), what goes to the edges at once.
async function answer(n, value, way, kind = 'tx') {
  await readAll(n.edges);
  const had = n.edges.map((e) => e.got.length);
  const peer = [...n.peers.peers].find((p) => p.key === `127.0.3.1:${n.giver.port}`);
  Object.assign(peer.checkTime, { ms: 100, at: n.time.ms });
  const [from, runs] = [n.time.ms, n.did.runs];
  n.step.ms = 4;
  let said = null;
  if (way === 'wallet') said = n.peers.submitTx(value, null, n.peers.askers.of('here'));
  else if (way === 'link') said = await n.peers.submitTxLater(value, null, n.peers.askers.of('here'));
  else {
    n.giver.send(relayed(n, kind, value, way === 'stem'));
    await readAll([n.giver]);
  }
  n.step.ms = 0;
  await readAll(n.edges);
  return {
    said,
    runs: n.did.runs - runs,
    took: n.time.ms - from,
    // (The time that goes by adds to what the peer has.)
    charged: Math.max(0, Math.round(100 - peer.checkTime.ms)),
    sent: n.edges.map((e, i) => e.got.slice(had[i]).filter((m) => kindOf(m) !== null).map((m) => [kindOf(m), m.stem])).sort(byLength),
    closed: n.giver.closed,
    faults: n.faults(),
  };
}

test('a payment in the open that is not shown to an asker yet shows in no answer to it: the same payment, another spend of its coin and a replacement of it are checked and answered, handed in or given, as at a node that does not hold it; once it is shown, by what is held', async () => {
  const w = await world(1);
  const s = sendOf(w, w.coins[0]);
  const flat = sendOf(w, w.coins[0]).tx;
  const more = bump(w, s).tx;
  const ids = [s.tx, flat, more].map((tx) => nameOf(w.m, tx));
  // [what comes, what is said of it from the longest wait on]
  const cases = { 'the same': [s.tx, KNOWN], 'another spend': [flat, refused('replace_levy')], 'a replacement': [more, null] };
  for (const [what, [comes, later]] of Object.entries(cases)) {
    for (const way of ['wallet', 'link', 'stem', 'open']) {
      const handed = way === 'wallet' || way === 'link';
      const at = `${what}, ${way}`;
      const [holder, stranger] = [await nodeOf(w, ids), await nodeOf(w, ids)];
      await intoOpen(holder, s.tx);
      const [seen, base] = [await answer(holder, comes, way), await answer(stranger, comes, way)];
      assert.deepEqual([base.said, base.runs, base.took, base.charged], [handed ? { ok: true } : null, 1, 4, 0], at);
      assert.deepEqual(base.sent, way === 'open' ? [[], []] : [[], [['tx', true]]], at);
      assert.deepEqual(seen, base, at);
      if (comes === s.tx && handed) {
        const again = [await answer(holder, comes, way), await answer(stranger, comes, way)];
        assert.deepEqual(again[0], again[1], `${at}, again`);
        assert.deepEqual([again[1].said, again[1].runs, again[1].took], [KNOWN, 1, 4], `${at}, again`);
      }
      const taken = comes === more && way === 'open';
      assert.deepEqual(waiting(holder), [taken ? ids[2] : ids[0]], `${at}: the mempool holds one spend of the coin`);
      if (later === null) continue;
      // Shown to all: what the node holds answers, at no check. Its stem of the same bytes is over.
      holder.go(MOST);
      await readAll([holder.giver, ...holder.edges]);
      assert.deepEqual([waiting(holder), holder.peers.stem.size], [[ids[0]], comes === s.tx || way === 'open' ? 0 : 1], at);
      const after = await answer(holder, comes, way);
      assert.deepEqual([after.said, after.runs, after.took, after.sent, after.closed], [handed ? later : null, 0, 0, [[], []], null], at);
      assert.deepEqual([waiting(holder), holder.faults()], [[ids[0]], []], at);
    }
  }
});

test('a share in the open that is not shown to a peer yet shows in no answer to its stem: the same share and another that shows its commitment are checked and passed on as at a node that does not hold it; a share told in the open is checked once', async () => {
  const w = await world(1);
  const { node, clock } = w.m;
  const timeMs = node.tip.timeMs + 60_000n;
  if (timeMs > clock.ms) clock.ms = timeMs;
  const made = node.candidate({ timeMs, seats: [] });
  assert.equal(made.ok, true, made.reason);
  const opts = { dag: node.dag, keys: walletKeys(), tier: shareFloorTier(made.bits), template: made.template, timeMs };
  const share = honestDagShare(opts).wire;
  const other = attackDagShare(opts, 'commitment', share.coinbase.commitment).wire;
  const ids = [share, other].map((s) => hex(headerId(s.header)));
  for (const [what, comes] of Object.entries({ 'the same': share, 'one with its commitment': other })) {
    const [holder, stranger] = [await nodeOf(w, ids), await nodeOf(w, ids)];
    await intoOpen(holder, share, 'share');
    const [seen, base] = [await answer(holder, comes, 'stem', 'share'), await answer(stranger, comes, 'stem', 'share')];
    assert.ok(base.runs > 0 && base.charged > 0, what);
    assert.deepEqual([base.sent, base.closed], [[[], [['share', true]]], null], what);
    assert.deepEqual(seen, base, what);
    assert.deepEqual([...holder.node.shares.held.keys()], [ids[0]], what);
    holder.go(MOST);
    const after = await answer(holder, comes, 'stem', 'share');
    assert.deepEqual([after.runs, after.sent, [...holder.node.shares.held.keys()]], [0, [[], []], [ids[0]]], what);
  }
  const holder = await nodeOf(w, ids);
  await intoOpen(holder, share, 'share');
  const seen = await answer(holder, share, 'open', 'share');
  assert.deepEqual([seen.runs, seen.closed, holder.node.shares.size, holder.faults()], [0, null, 1, []]);
});

test('a copy past the third replacement is refused after its check by the copies that were in the open, whether the last of them waits still or not, held on the stem or not; an asker not shown them yet is answered as where there were none', async () => {
  const w = await world(2);
  const copies = [sendOf(w, w.coins[0])];
  while (copies.length < 5) copies.push(bump(w, copies.at(-1)));
  const txs = copies.map((c) => c.tx);
  const last = txs.pop();
  const rich = sendOf(w, w.coins[1], 5_000n).tx;
  const ids = [...txs, last].map((tx) => nameOf(w.m, tx));
  // Four copies in the open, the last of them put out for room by a richer payment.
  const four = async (n) => {
    for (const tx of txs) await intoOpen(n, tx);
    n.node.mempool.maxBytes = n.node.mempool.entries[0].bytes + 10;
    await intoOpen(n, rich);
    assert.deepEqual(waiting(n), [nameOf(n, rich)]);
  };
  for (const way of ['wallet', 'stem']) {
    const shown = { fluffMeanMs: 0 };
    const [holder, stranger] = [await nodeOf(w, ids, shown), await nodeOf(w, ids, shown)];
    assert.deepEqual(holder.peers.submitTx(last), { ok: true });
    for (const n of [holder, stranger]) await four(n);
    const [seen, base] = [await answer(holder, last, way), await answer(stranger, last, way)];
    assert.deepEqual([base.said, base.runs, base.sent, base.closed], [way === 'wallet' ? refused('replace_limit') : null, 1, [[], []], null], way);
    assert.deepEqual(seen, base, way);
    assert.deepEqual([holder.peers.stem.size, stranger.peers.stem.size], [1, 0], way);

    const [hidden, none] = [await nodeOf(w, ids), await nodeOf(w, ids)];
    await four(hidden);
    const [unshown, free] = [await answer(hidden, last, way), await answer(none, last, way)];
    assert.deepEqual([free.runs, free.sent], [1, [[], [['tx', true]]]], way);
    assert.deepEqual(unshown, free, way);
  }
});

const digests = (n, msg) => msg.txs.map((item) => nameOf(n, blockTxs({ items: [item] }, n.node.proofFromWire)[0]));
async function heldBy(n, r) {
  const had = r.asked(T.held).length;
  r.send(peerSay.getHeld([]));
  await settled(() => r.asked(T.held).length === had + 1, 'answered');
  return digests(n, r.asked(T.held)[had]);
}
// What the node says it holds: to a peer that comes now and asks, and to one it dials now and asks
// itself. Both go again.
async function saysTo(n) {
  const came = await rogue(n);
  const answered = await heldBy(n, came);
  const r = await rogue(n, { listen: true, answerHeld: false, hello: { tip: n.node.tip.id, height: n.node.height, work: n.node.work } });
  await settled(() => r.asked(T.getHeld).length === 1, 'asked');
  r.send(peerSay.held([]));
  await readAll([r]);
  const had = n.peers.list().length;
  for (const p of [came, r]) p.socket.destroy();
  await settled(() => n.peers.list().length === had - 2, 'gone');
  return [answered, r.asked(T.getHeld)[0].have.map(hex)];
}
const toldOf = (n, r) => r.asked(T.tx).map((m) => nameOf(n, blockTxs({ items: [m.item] }, n.node.proofFromWire)[0]));

test('a copy that was replaced in the open stays in what the node says it holds until the asker is shown a replacement, through two replacements in a row, and is kept no longer than the longest wait nor past the bytes kept for that', async () => {
  const w = await world(1);
  const first = sendOf(w, w.coins[0]);
  const second = bump(w, first);
  const third = bump(w, second);
  const ids = [first, second, third].map(({ tx }) => nameOf(w.m, tx));
  const n = await nodeOf(w, ids, { askHeld: 1 });
  await intoOpen(n, first.tx);
  n.go(MOST);
  assert.deepEqual(await saysTo(n), [[ids[0]], [ids[0]]]);
  await intoOpen(n, second.tx);
  await intoOpen(n, third.tx);
  const shownAt = Math.min(n.waits[1], n.waits[2]);
  assert.deepEqual(await saysTo(n), [[ids[0]], [ids[0]]]);
  assert.deepEqual([waiting(n), n.node.mempool.aside.map((e) => e.id)], [[ids[2]], ids.slice(0, 2)]);
  n.go(shownAt - 1);
  assert.deepEqual(await saysTo(n), [[ids[0]], [ids[0]]]);
  // One send is one copy in an answer at every moment: a replacement in the place of the first.
  n.go(1);
  const now = [n.waits[1] < n.waits[2] ? ids[1] : ids[2]];
  assert.deepEqual(await saysTo(n), [now, now]);
  n.go(Math.max(n.waits[1], n.waits[2]) - shownAt);
  assert.deepEqual(await saysTo(n), [[ids[2]], [ids[2]]]);
  n.go(MOST);
  assert.deepEqual([await saysTo(n), n.node.mempool.aside], [[[ids[2]], [ids[2]]], []]);
  assert.deepEqual(n.faults(), []);

  // The bytes kept: the oldest goes first.
  const small = await nodeOf(w, ids);
  const { mempool } = small.node;
  assert.deepEqual([MEMPOOL_ASIDE_MAX_BYTES, mempool.asideMaxBytes], [MAX_FRESH_BLOCK_BYTES, MAX_FRESH_BLOCK_BYTES]);
  await intoOpen(small, first.tx);
  mempool.asideMaxBytes = mempool.entries[0].bytes + 10;
  await intoOpen(small, second.tx);
  assert.deepEqual(mempool.aside.map((e) => e.id), [ids[0]]);
  await intoOpen(small, third.tx);
  assert.deepEqual([mempool.aside.map((e) => e.id), waiting(small)], [[ids[1]], [ids[2]]]);
});

test('a payment put out of the mempool and taken again is told to each peer once, when the wait from its second taking is over', async () => {
  const w = await world(2);
  const { tx } = sendOf(w, w.coins[0]);
  const rich = sendOf(w, w.coins[1], 5_000n).tx;
  const id = nameOf(w.m, tx);
  const n = await nodeOf(w, [id]);
  const [wait] = n.waits;
  await intoOpen(n, tx);
  n.go(1_000);
  const room = n.node.mempool.maxBytes;
  n.node.mempool.maxBytes = n.node.mempool.entries[0].bytes + 10;
  await intoOpen(n, rich);
  assert.equal(n.node.mempool.held(id), null, 'put out');
  n.node.mempool.maxBytes = room;
  n.go(500);
  await intoOpen(n, tx);
  const told = async () => {
    await readAll([...n.edges, n.giver]);
    return [...n.edges, n.giver].map((r) => toldOf(n, r).filter((d) => d === id).length);
  };
  // Past the moment of the first taking's wait, to the last ms of the second's.
  n.go(wait - 1);
  assert.deepEqual(await told(), [0, 0, 0]);
  n.go(1);
  assert.deepEqual(await told(), [1, 1, 1]);
  n.go(2 * MOST);
  assert.deepEqual([await told(), n.faults()], [[1, 1, 1], []]);
});

test('a peer that asked for what the node holds before its wait for a payment was over is told of it once its link has room, when there was none as the wait ended', async () => {
  const w = await world(1);
  const { tx } = sendOf(w, w.coins[0]);
  const id = nameOf(w.m, tx);
  const n = await nodeOf(w, [id]);
  await intoOpen(n, tx);
  const r = await rogue(n);
  assert.deepEqual(await heldBy(n, r), []);
  const room = n.peers.limits.relayQueueBytes;
  n.peers.limits.relayQueueBytes = 0;
  n.go(MOST);
  await readAll([r]);
  assert.deepEqual(toldOf(n, r), []);
  n.peers.limits.relayQueueBytes = room;
  await readAll([r]);
  await readAll([r]);
  assert.deepEqual([toldOf(n, r), r.closed, n.faults()], [[id], null, []]);
});

test('of two payments of one coin on the stem, the one still held is over when a block spends the coin, after the other has opened; it is not opened then', async () => {
  const w = await world(1);
  const [one, two] = [sendOf(w, w.coins[0]).tx, sendOf(w, w.coins[0]).tx];
  const n = await nodeOf(w, [], { fluffMeanMs: 0 });
  let draw = 0.1;
  n.peers.random = () => draw;
  assert.deepEqual(n.peers.submitTx(one), { ok: true });
  draw = 0.5;
  assert.deepEqual(n.peers.submitTx(two), { ok: true });
  await intoOpen(n, one);
  assert.deepEqual([n.peers.stem.size, waiting(n)], [1, [nameOf(n, one)]]);
  const had = n.events.length;
  assert.deepEqual(n.mineHeld().txs.map((tx) => nameOf(n, tx)), [nameOf(n, one)]);
  assert.deepEqual([n.peers.stem.size, n.peers.stemKeys.size, n.events.slice(had).filter((e) => e.type === 'open')], [0, 0, []]);
});

test('what keeps its place keeps the time it came into the open: a share as the chain moves; and what a left block held is shown to all at once', async () => {
  const w = await world(1);
  const n = await nodeOf(w, []);
  const { node, clock } = n;
  const timeMs = node.tip.timeMs + 60_000n;
  if (timeMs > clock.ms) clock.ms = timeMs;
  const made = node.candidate({ timeMs, seats: [] });
  const share = honestDagShare({ dag: node.dag, keys: walletKeys(), tier: shareFloorTier(made.bits), template: made.template, timeMs }).wire;
  await intoOpen(n, share, 'share');
  const [{ since }] = node.shares.held.values();
  assert.equal(since, Number(clock.ms));
  // A block that seats none of it: the pool is gone through again.
  n.mine({ pool: false });
  assert.ok(Number(clock.ms) > since, 'control: the clock went on');
  assert.deepEqual([...node.shares.held.values()].map((e) => e.since), [since]);
  const { tx } = sendOf(w, w.coins[0]);
  assert.equal(node.mempool.afterReorg([tx]), 1);
  assert.deepEqual(node.mempool.entries.map((e) => [e.id, e.since]), [[nameOf(n, tx), 0]]);
});
