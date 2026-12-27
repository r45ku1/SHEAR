// A node that is closed with shares of its own miner still held on its stem (crypto/qr/peer.js close):
// a pool is such a node. The node it stands behind reads only so many stems, and the rest are held
// here until their wait is over.
// Closed with `openHeld`, the node opens its own held shares, tells its peers of them no faster than
// they read, and waits until they are sent; what it could not send it gives back.
// Only its own: what a peer gave it on the stem is not opened by its stop.
import test from 'node:test';
import assert from 'node:assert/strict';

import { shareFloorTier } from './qr/share_dag.js';
import { walletKeys, devShareHash, honestDagShare } from './qr/dev_kit.js';
import { settled, pause, newClock, closePeers, peerNode, join } from './qr_dev/peer_kit.js';

test.after(closePeers);

// A wait that does not end while a test looks. The node draws its waits at random around a mean
// (when it opens a stem it holds, when it tells a peer of a share in the open): with a mean of
// ten minutes one in some fifty runs still drew a wait of a second or two, and a test that asks
// what a stop does failed on what the node did by its own rule. (Shown on the test host: with
// the mean set to a fraction of a second each of the two tests fails every run, with its own
// message.)
// (The node caps a wait it draws; with this mean every wait is at its cap, well past a test.)
const NEVER_MS = 60_000_000_000;

// A share on the tip of `x`, each with a time of its own.
let nth = 0n;
function shareOn(x) {
  nth += 1n;
  const timeMs = x.node.tip.timeMs + 60_000n + nth;
  if (timeMs > x.clock.ms) x.clock.ms = timeMs;
  const made = x.node.candidate({ timeMs, seats: [] });
  return x.node.unkept(() => honestDagShare({ dag: x.node.dag, keys: walletKeys(), tier: shareFloorTier(made.bits), template: made.template, timeMs })).wire;
}

// The pool's node `pool` behind the node `up`, on one chain. `up` reads `stems` stems and no more.
async function pair({ stems = 2, upLimits = {}, poolLimits = {}, upNode = {} } = {}) {
  const clock = newClock();
  // (Neither node opens a stem it holds by its own wait while a test looks: every test here asks
  // what a stop does. A test that wants that wait sets it.)
  const up = await peerNode(clock, { limits: { stemBurst: stems, stemsPerSec: 0.000001, embargoMeanMs: NEVER_MS, ...upLimits }, node: upNode });
  for (let i = 0; i < 3; i++) up.mine();
  const pool = await peerNode(clock, { limits: { embargoMeanMs: NEVER_MS, ...poolLimits } });
  await join(pool, up);
  await settled(() => pool.node.height === up.node.height, 'the pool on its node\'s tip');
  return { up, pool, clock };
}

const openAt = (x) => x.node.shares.held.size;
const stemsRead = (x) => x.events.filter((e) => e.type === 'stem' && e.kind === 'share').length;

// (The node above has no further peer: the stems it reads it opens at once, and the pool is told
// of them in the open. The rest it does not read, and they stay held at the pool.)
test('a node closed with openHeld opens the shares of its own it still holds, and its peer has them all', async () => {
  const { up, pool } = await pair();
  const wires = Array.from({ length: 12 }, () => shareOn(pool));
  for (const w of wires) assert.deepEqual(pool.peers.submitShare(w), { ok: true });
  await settled(() => stemsRead(up) === 2 && openAt(pool) === 2, 'two stems read and opened by the node above');
  assert.deepEqual([pool.peers.stem.size, openAt(pool), openAt(up)], [10, 2, 2]);

  const told = await pool.peers.close({ openHeld: true });
  assert.deepEqual({ held: told.held, sent: told.sent, unsent: told.unsent.length }, { held: 10, sent: 10, unsent: 0 });
  await settled(() => openAt(up) === 12, 'all twelve in the open at the node above');
  assert.deepEqual(up.faults(), []);
});

test('a node closed the plain way opens nothing: its stop tells no peer what it held', async () => {
  const { up, pool } = await pair();
  for (let i = 0; i < 6; i++) assert.deepEqual(pool.peers.submitShare(shareOn(pool)), { ok: true });
  await settled(() => stemsRead(up) === 2 && openAt(pool) === 2, 'two stems read and opened');
  assert.equal(pool.peers.stem.size, 4);
  assert.equal(await pool.peers.close(), undefined);
  await settled(() => up.peers.peers.size === 0, 'the link gone');
  assert.equal(openAt(up), 2);
});

// (The node above reads no stem here, so what a third node gives the pool on the stem stays held
// at the pool, beside the pool's own.)
test('openHeld opens the node\'s own shares only, not a stem a peer gave it', async () => {
  // (A node passes a peer's stem on by the slot of that peer, and a slot may lead to no edge for
  // an epoch: the node then opens the stem itself, as the rule of the stem has it. That is drawn
  // at random, so the scene is made until the third node's stem is one the pool holds.)
  let scene = null;
  for (let tries = 0; tries < 16 && scene === null; tries++) {
    // (No node here opens the third node's stem by its own wait: see pair and NEVER_MS.)
    const made = await pair({ stems: 0, poolLimits: { embargoMeanMs: NEVER_MS } });
    const third = await peerNode(made.pool.clock, { limits: { stemBurst: 0, stemsPerSec: 0.000001, embargoMeanMs: NEVER_MS } });
    await join(third, made.pool);
    await settled(() => third.node.height === made.pool.node.height, 'the third node on the tip');
    assert.deepEqual(third.peers.submitShare(shareOn(third)), { ok: true });
    const held = () => [...made.pool.peers.stem.values()].some((x) => !x.own);
    await settled(() => held() || openAt(made.pool) === 1, 'the third node\'s stem held at the pool, or opened by it');
    if (held()) scene = made;
  }
  assert.notEqual(scene, null, 'no scene in which the pool holds a peer\'s stem');
  const { up, pool } = scene;
  for (let i = 0; i < 3; i++) assert.deepEqual(pool.peers.submitShare(shareOn(pool)), { ok: true });
  assert.equal([...pool.peers.stem.values()].filter((s) => s.own).length, 3);

  const told = await pool.peers.close({ openHeld: true });
  assert.deepEqual({ held: told.held, sent: told.sent, unsent: told.unsent.length }, { held: 3, sent: 3, unsent: 0 });
  await settled(() => openAt(up) >= 3, 'the three own in the open above');
  await pause(300);
  assert.equal(openAt(up), 3, 'and the third node\'s stem is not opened by the stop');
});

test('with no peer linked, openHeld gives the held shares back unsent, at once', async () => {
  const clock = newClock();
  const pool = await peerNode(clock);
  for (let i = 0; i < 3; i++) pool.mine();
  const wires = [shareOn(pool), shareOn(pool), shareOn(pool)];
  for (const w of wires) assert.deepEqual(pool.peers.submitShare(w), { ok: true });
  const began = Date.now();
  const told = await pool.peers.close({ openHeld: true });
  assert.ok(Date.now() - began < 2_000, 'no wait for a peer that is not there');
  assert.deepEqual({ held: told.held, sent: told.sent, unsent: told.unsent.length }, { held: 3, sent: 0, unsent: 3 });
  assert.deepEqual(told.unsent.map((w) => Buffer.from(w.header).toString('hex')).sort(), wires.map((w) => Buffer.from(w.header).toString('hex')).sort());
});

// The node above checks a share in so many ms and keeps only so many unread for a connection
// (limits.unreadKeep); what comes past that is not read, and is lost to it. So the shares are told
// at the pace such a node reads them, by this node's own limits, and the link stays until then.
test('more held shares than the node above keeps unread are told at its pace, and none is lost', { timeout: 120_000 }, async () => {
  const slow = (h) => { const end = Date.now() + 5; while (Date.now() < end); return devShareHash(h); };
  const limits = { shareCheckMs: 10, checkMsPerSec: 90, checkOutboundMsPerSec: 45, checkBurstMs: 40, unreadKeep: 6 };
  const { up, pool } = await pair({ upLimits: limits, poolLimits: limits, upNode: { shareHash: slow } });
  const count = 40;
  for (let i = 0; i < count; i++) assert.deepEqual(pool.peers.submitShare(shareOn(pool)), { ok: true });
  assert.equal(pool.peers.stem.size, count);
  const told = await pool.peers.close({ openHeld: true });
  assert.deepEqual({ held: told.held, sent: told.sent, unsent: told.unsent.length }, { held: count, sent: count, unsent: 0 });
  await settled(() => openAt(up) === count, 'every share in the open at the node above', 60_000);
  assert.equal(up.events.filter((e) => e.type === 'unread').length, 0, 'none came unread');
  assert.deepEqual(up.faults(), []);
});

// A peer this node dialled to hear blocks from alone (connect with stem: false; a pool's seed) is
// no peer a stem goes to. Told of the node's own held shares at once and in order at a stop, it
// would learn which shares are this node's own; and a stop waits for no such peer.
test('openHeld tells only the peers a stem may go to at once: a peer dialled for blocks alone is told at its own wait', async () => {
  const { up, pool } = await pair({ poolLimits: { fluffMeanMs: NEVER_MS } });
  const seed = await peerNode(pool.clock);
  const r = seed.node.syncChain(up.node.headers(1, up.node.height), (h) => up.node.serve(h));
  assert.equal(r.ok, true, r.reason);
  await pool.peers.connect('127.0.0.1', seed.port, { stem: false });
  await settled(() => pool.peers.list().length === 2, 'the pool linked to its node and to the seed');
  for (let i = 0; i < 6; i++) assert.deepEqual(pool.peers.submitShare(shareOn(pool)), { ok: true });
  await settled(() => stemsRead(up) === 2, 'two stems read by the node above');
  // (The two the node above read are in the open already and go their own way; the four the
  // pool holds alone are what its stop tells.)
  // (The pool lets go of a stem once it hears the share in the open from the node above.)
  const held = () => [...pool.peers.stem.values()].filter((s) => s.own && s.kind === 'share').map((s) => Buffer.from(s.wire.header).toString('hex'));
  await settled(() => held().length === 4, 'four held by the pool alone');
  const alone = held();
  const told = await pool.peers.close({ openHeld: true });
  assert.equal(told.unsent.length, 0);
  await settled(() => openAt(up) === 6, 'all six in the open at the node above');
  await pause(300);
  const atSeed = seed.node.shares.all().map((s) => Buffer.from(s.header).toString('hex'));
  assert.deepEqual(atSeed.filter((h) => alone.includes(h)), [], 'the seed was told none of them by the stop');
  assert.equal(seed.events.filter((e) => e.type === 'stem').length, 0, 'and no stem');
});

// The count of what was sent is of what the peer has surely read. Where the time runs out, the
// last told may still be unread at the peer when the link goes: they are given back as not sent.
test('when the time runs out, no share counts as sent that the peer may not have read, and the rest comes back', { timeout: 120_000 }, async () => {
  const slow = (h) => { const end = Date.now() + 5; while (Date.now() < end); return devShareHash(h); };
  const limits = { shareCheckMs: 10, checkMsPerSec: 90, checkOutboundMsPerSec: 45, checkBurstMs: 40, unreadKeep: 6 };
  const { up, pool } = await pair({ stems: 0, upLimits: limits, poolLimits: limits, upNode: { shareHash: slow } });
  const count = 40;
  const wires = Array.from({ length: count }, () => shareOn(pool));
  for (const w of wires) assert.deepEqual(pool.peers.submitShare(w), { ok: true });
  const told = await pool.peers.close({ openHeld: true, mostMs: 400 });
  assert.equal(told.held, count);
  assert.ok(told.sent < count, `the time ran out: ${told.sent} of ${count} sent`);
  // (None is stale here: what is not sent is given back, every one.)
  assert.equal(told.refused, 0, 'a share that is neither sent nor given back');
  assert.equal(told.sent + told.unsent.length, count);
  await pause(1_500);
  const above = new Set(up.node.shares.all().map((s) => Buffer.from(s.header).toString('hex')));
  const back = new Set(told.unsent.map((w) => Buffer.from(w.header).toString('hex')));
  for (const w of wires) {
    const h = Buffer.from(w.header).toString('hex');
    assert.ok(above.has(h) || back.has(h), 'a share is at the node above or given back to keep');
  }
});

test('with nothing held and nothing to tell, a close with openHeld is over at once', async () => {
  const { up, pool } = await pair();
  const began = Date.now();
  const told = await pool.peers.close({ openHeld: true });
  assert.ok(Date.now() - began < 1_000, `${Date.now() - began} ms`);
  assert.deepEqual({ held: told.held, sent: told.sent, unsent: told.unsent.length }, { held: 0, sent: 0, unsent: 0 });
  await settled(() => up.peers.peers.size === 0, 'the link gone');
});

// A share a pool kept over its stop (pool/src/shear_kept.js): it was told at the stop, or its
// stem ended there. Taken up with openShare it is in the open at this node and every peer is
// told of it, as of any share in the open.
test('openShare takes a share into the open here and tells the peers of it; a second time it is known', async () => {
  const { up, pool } = await pair({ stems: 0 });
  const wire = shareOn(pool);
  const r = pool.peers.openShare(wire);
  assert.equal(r.ok, true, r.reason);
  assert.equal(openAt(pool), 1);
  assert.equal(pool.peers.stem.size, 0, 'on no stem');
  await settled(() => openAt(up) === 1, 'in the open at the peer');
  assert.equal(pool.peers.openShare(wire).ok, false, 'known');
  assert.deepEqual(pool.peers.openShare({}), { ok: false, reason: 'malformed:share' });
  assert.deepEqual(up.faults(), []);
});

test('openShare opens a share this node still holds on its stem', async () => {
  const { up, pool } = await pair({ stems: 0 });
  const wire = shareOn(pool);
  assert.deepEqual(pool.peers.submitShare(wire), { ok: true });
  assert.deepEqual([pool.peers.stem.size, openAt(pool)], [1, 0]);
  assert.equal(pool.peers.openShare(wire).ok, true);
  assert.deepEqual([pool.peers.stem.size, openAt(pool)], [0, 1]);
  await settled(() => openAt(up) === 1, 'in the open at the peer');
});

// A block told a moment before the stop: the peer may ask for a seat of it. The link stays that
// little while, and the peer has the block.
test('a block this node told just before a close with openHeld reaches its peer', async () => {
  // (The share is seated at the node alone and no peer is told of it: nothing but the block is
  // on its way when the close begins, and the stay after a block told is what keeps the link.)
  const { up, pool } = await pair({ stems: 0, poolLimits: { fluffMeanMs: NEVER_MS } });
  assert.equal(pool.node.submitShare(shareOn(pool)).ok, true);
  pool.mine();
  const height = pool.node.height;
  const told = await pool.peers.close({ openHeld: true });
  assert.equal(told.held, 0, 'nothing held: the block alone');
  await settled(() => up.node.height === height, 'the block at the peer');
  assert.deepEqual(up.faults(), []);
});

test('held shares are told in an order drawn anew, not the order they were taken in', async () => {
  // (Twelve shares: the order taken is one of 479,001,600.)
  const { up, pool } = await pair({ stems: 0, poolLimits: { fluffMeanMs: NEVER_MS } });
  const order = [];
  for (let i = 0; i < 12; i++) {
    const wire = shareOn(pool);
    assert.deepEqual(pool.peers.submitShare(wire), { ok: true });
    order.push(Buffer.from(wire.header).toString('hex'));
  }
  const told = await pool.peers.close({ openHeld: true });
  assert.equal(told.sent, 12);
  await settled(() => openAt(up) === 12, 'all twelve in the open at the node above');
  const came = up.node.shares.all().map((s) => Buffer.from(s.header).toString('hex'));
  assert.deepEqual([...came].sort(), [...order].sort());
  assert.notDeepEqual(came, order);
});

test('heldPace is the pace a close with openHeld tells at', async () => {
  const { pool } = await pair();
  const pace = pool.peers.heldPace();
  assert.equal(pace.first, Math.floor(pool.peers.limits.unreadKeep / 2));
  assert.ok(pace.everyMs >= pool.peers.limits.shareCheckMs, JSON.stringify(pace));
});

test('openShare of a share already in the open here tells a peer that was linked since', async () => {
  const { up, pool } = await pair({ stems: 0, poolLimits: { fluffMeanMs: 0 } });
  const wire = shareOn(pool);
  assert.equal(pool.peers.openShare(wire).ok, true);
  await settled(() => openAt(up) === 1, 'in the open at the node above');
  const late = await peerNode(pool.clock);
  const r = late.node.syncChain(up.node.headers(1, up.node.height), (h) => up.node.serve(h));
  assert.equal(r.ok, true, r.reason);
  await join(late, pool);
  await pause(300);
  assert.equal(openAt(late), 0, 'a new link is told nothing of what was open before it');
  assert.deepEqual(pool.peers.openShare(wire), { ok: false, reason: 'share_known' });
  await settled(() => openAt(late) === 1, 'told to the peer that lacked it');
  assert.equal(openAt(up), 1);
  assert.deepEqual(late.faults(), []);
});

test('a held share whose opening has no verdict at the stop is given back unsent, not counted as refused', async () => {
  const { up, pool } = await pair();
  const wires = Array.from({ length: 5 }, () => shareOn(pool));
  for (const w of wires) assert.deepEqual(pool.peers.submitShare(w), { ok: true });
  await settled(() => stemsRead(up) === 2 && openAt(pool) === 2, 'two stems read and opened by the node above');
  const submit = pool.node.submitShare.bind(pool.node);
  let halted = 0;
  pool.node.submitShare = (...a) => {
    if (halted === 0) {
      halted = 1;
      return { ok: false, reason: 'node_halted' };
    }
    return submit(...a);
  };
  const told = await pool.peers.close({ openHeld: true });
  assert.equal(halted, 1, 'one opening had no verdict');
  assert.deepEqual({ held: told.held, sent: told.sent, refused: told.refused, unsent: told.unsent.length }, { held: 3, sent: 2, refused: 0, unsent: 1 });
  const hex = (w) => Buffer.from(w.header).toString('hex');
  assert.ok(wires.map(hex).includes(hex(told.unsent[0])), 'the share given back is one of its own');
});

// (A skeptic's find, A-1: the node's own fault as a held share is opened at the stop. The share
// is held no more and no peer was told of it; counted as refused, the caller would keep no copy.)
test('a held share whose opening throws at the stop is given back unsent, not counted as refused', async () => {
  const { up, pool } = await pair();
  const wires = Array.from({ length: 5 }, () => shareOn(pool));
  for (const w of wires) assert.deepEqual(pool.peers.submitShare(w), { ok: true });
  await settled(() => stemsRead(up) === 2 && openAt(pool) === 2, 'two stems read and opened by the node above');
  const submit = pool.node.submitShare.bind(pool.node);
  let thrown = 0;
  pool.node.submitShare = (...a) => {
    if (thrown === 0) {
      thrown = 1;
      throw new Error('the disk');
    }
    return submit(...a);
  };
  const told = await pool.peers.close({ openHeld: true });
  assert.equal(thrown, 1, 'one opening threw');
  assert.deepEqual({ held: told.held, sent: told.sent, refused: told.refused, unsent: told.unsent.length }, { held: 3, sent: 2, refused: 0, unsent: 1 });
  const hex = (w) => Buffer.from(w.header).toString('hex');
  assert.ok(wires.map(hex).includes(hex(told.unsent[0])), 'the share given back is one of its own');
});
