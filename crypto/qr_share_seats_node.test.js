// R163 on QUILL, share seats (Owner ruling SY-15 A, C-950, with SY-12 A, C-947): each block also
// names the next share seats, the shares the next block must commit, in ascending order of id.
// The block carries the seat shares themselves and its template commits the root of their ids,
// so every node that holds the block holds its seats. A seat is checked with the block that
// names it, against the share DAG as it will stand after that block, and must build on a block
// that is still recent for the next one, so the next block can always commit it. The next block
// commits exactly the longest run of the seats, in their order, that its own window holds: a
// block maker can no longer leave out a share it was given a seat for. Checked through the node,
// across a restart and a sync, and between peers.
import test from 'node:test';
import assert from 'node:assert/strict';
import { seatRoot, NO_SEAT_ROOT, bodyRoot, headerId, decodeHeader } from './qr/block.js';
import { MemoryStore } from './qr/store.js';
import { MAX_BLOCK_SHARES, WINDOW_BLOCKS, SHARE_VALID_BLOCKS, blockWork, tierWork, shareTopTier, shareFloorTier } from './qr/share_dag.js';
import { walletKeys, devNode, honestNodeMiner, honestNodeBlock, attackNodeBlock, honestDagShare, attackDagShare, attackServed } from './qr/dev_kit.js';
import { settled, same, newClock, closePeers, peerNode, join } from './qr_dev/peer_kit.js';
import { PEER, peerFrame, peerSay, peerBlockMost } from './qr/peer.js';
import { MAX_NEXT_ITEMS } from './qr/block.js';

test.after(closePeers);

const byId = (a, b) => Buffer.compare(headerId(a.header), headerId(b.header));

// A node of `blocks` blocks, a miner on it (alice), and shares on its tip as another miner (bob)
// makes them, at the floor tier unless told otherwise.
function scene({ blocks = 2, store } = {}) {
  const s = devNode(store ? { store } : {});
  const alice = walletKeys();
  const bob = walletKeys();
  const miner = honestNodeMiner({ node: s.node, keys: alice, clock: s.clock });
  for (let i = 0; i < blocks; i++) miner.mine();
  const share = (more = {}) => {
    const timeMs = s.node.tip.timeMs + 60_000n;
    const made = s.node.candidate({ timeMs, seats: [] });
    assert.equal(made.ok, true, made.reason);
    return honestDagShare({ dag: s.node.dag, keys: bob, tier: shareFloorTier(made.bits), template: made.template, timeMs, ...more });
  };
  s.clock.ms = s.node.tip.timeMs + 60_000n;
  return { ...s, alice, bob, miner, share };
}
const mineOn = (s, opts = {}, broken) => {
  const timeMs = s.node.tip.timeMs + 90_000n;
  s.clock.ms = timeMs;
  const o = { node: s.node, keys: s.alice, timeMs, tier: shareTopTier(s.node.dag.bitsRule(s.node.tip, timeMs)), ...opts };
  return broken ? attackNodeBlock(o, ...broken) : honestNodeBlock(o);
};
const take = (s, made) => {
  const r = s.node.acceptBlock(made.block);
  assert.equal(r.ok, true, r.reason);
  return made;
};
const submit = (s, ...shares) => {
  for (const x of shares) assert.deepEqual(s.node.submitShare(x.wire), { ok: true, id: x.id });
};

test('a share sent now is seated by the next block and committed by the one after; the seats are under the template', () => {
  const s = scene();
  const pair = [s.share(), s.share()];
  submit(s, ...pair);
  const wires = pair.map((x) => x.wire).sort(byId);
  const seating = take(s, mineOn(s, { pool: true }));
  assert.deepEqual(seating.block.shares, [], 'the tip seated nothing, so this block commits nothing');
  assert.deepEqual(seating.block.seats, wires);
  assert.ok(seating.block.template.seatRoot.equals(seatRoot(wires.map((w) => headerId(w.header)))));
  assert.deepEqual(s.node.seatList(), wires);
  assert.equal(s.node.shares.size, 2, 'a seated share waits in the pool until a block commits it');
  const committing = take(s, mineOn(s, { pool: true }));
  assert.deepEqual(committing.block.shares, wires);
  assert.deepEqual(committing.block.seats, []);
  assert.ok(committing.block.template.seatRoot.equals(NO_SEAT_ROOT));
  assert.equal(s.node.shares.size, 0);
  // A body is held to its header with the seat root its block named, never a default.
  const h = s.node.height - 1;
  const state = s.node.stateOf(h);
  assert.ok(state.seatRoot.equals(seating.block.template.seatRoot));
  const { seatRoot: _, ...none } = state;
  assert.throws(() => bodyRoot(s.node.block(h).body, none), /qr_bytes48:seat_root/);
});

test('attack: a block that leaves a seat out, commits none of them, or commits a share it was not given is refused (share_seats)', () => {
  const s = scene();
  const [one, two, three] = [s.share(), s.share(), s.share()];
  submit(s, one, two);
  take(s, mineOn(s, { pool: true }));
  submit(s, three);
  const seated = s.node.seatList();
  assert.equal(seated.length, 2);
  const refused = (breakIt) => s.node.acceptBlock(mineOn(s, {}, ['shares', breakIt]).block).reason;
  assert.equal(refused((shares) => shares.slice(1)), 'share_seats');
  // No empty block for shares: every seat can be met, since the parent carries it.
  assert.equal(refused(() => []), 'share_seats');
  assert.equal(refused((shares) => [...shares, three.wire].sort(byId)), 'share_seats');
  assert.equal(refused(() => [three.wire]), 'share_seats');
  // The honest block commits exactly the seats, and seats the share it was given since.
  const child = take(s, mineOn(s, { pool: true }));
  assert.deepEqual(child.block.shares, seated);
  assert.deepEqual(child.block.seats, [three.wire]);
});

test('attack: a block whose seats are not the ones its template names, out of order, repeated or more than a block commits is refused', () => {
  const s = scene();
  submit(s, s.share(), s.share());
  const h = s.node.height;
  const cut = mineOn(s, { pool: true });
  assert.equal(cut.block.seats.length, 2);
  assert.equal(s.node.acceptBlock({ ...cut.block, seats: cut.block.seats.slice(1) }).reason, 'seat_root');
  assert.equal(s.node.acceptBlock(mineOn(s, { pool: true }, ['template', (t) => ({ ...t, seatRoot: NO_SEAT_ROOT })]).block).reason, 'seat_root');
  // In the next lines the template's root is made for the broken list, so the list's own fault shows.
  assert.equal(s.node.acceptBlock(mineOn(s, { pool: true }, ['seats', (seats) => [seats[1], seats[0]]]).block).reason, 'seat_order');
  assert.equal(s.node.acceptBlock(mineOn(s, { pool: true }, ['seats', (seats) => [seats[0], seats[0]]]).block).reason, 'seat:share_repeat');
  assert.equal(s.node.acceptBlock(mineOn(s, { pool: true }, ['seats', (seats) => new Array(MAX_BLOCK_SHARES + 1).fill(seats[0])]).block).reason, 'seat_count');
  assert.equal(s.node.acceptBlock({ ...cut.block, seats: null }).reason, 'malformed:seats');
  assert.equal(s.node.height, h);
  take(s, cut);
});

test('attack: a seat the next block could not commit is refused with the block that names it', () => {
  const s = scene({ blocks: SHARE_VALID_BLOCKS + 1 });
  const one = s.share();
  submit(s, one);
  take(s, mineOn(s, { pool: true }));
  // The block that commits `one` may not seat it again, nor seat a share committed before.
  assert.equal(s.node.acceptBlock(mineOn(s, {}, ['seats', () => [one.wire]]).block).reason, 'seat:share_repeat');
  // A share with the commitment of one the block commits.
  const twin = attackDagShare({ dag: s.node.dag, keys: s.bob, tier: shareFloorTier(s.node.tip.bits), template: one.wire.template, timeMs: s.node.tip.timeMs + 60_000n }, 'commitment', one.wire.coinbase.commitment);
  assert.equal(s.node.acceptBlock(mineOn(s, {}, ['seats', () => [twin.wire]]).block).reason, 'seat:share_commitment_seen');
  // A share on the oldest block a share may build on now: this block could commit it, the next
  // could not, so it is no seat.
  const oldest = s.node.dag.blocks[0];
  assert.equal(s.node.dag.blocks.length, SHARE_VALID_BLOCKS);
  const old = s.share({ parent: oldest, timeMs: s.node.tip.timeMs + 60_000n });
  assert.equal(s.node.submitShare(old.wire).ok, true, 'a share a block could still commit');
  assert.equal(s.node.acceptBlock(mineOn(s, {}, ['seats', () => [old.wire]]).block).reason, 'seat_stale');
  // The honest maker does not seat it.
  const honest = take(s, mineOn(s, { pool: true }));
  assert.deepEqual(honest.block.shares, [one.wire]);
  assert.deepEqual(honest.block.seats, []);
});

test('the next block commits the longest run of the seats its window holds; the rest may be seated again', () => {
  const s = scene();
  const timeMs = s.node.tip.timeMs + 60_000n;
  const top = shareTopTier(s.node.dag.bitsRule(s.node.tip, timeMs));
  // Shares of the top tier: each holds more than a quarter of a block's work, so 33 of them hold
  // more than a window (8 blocks' work).
  const big = Array.from({ length: 33 }, () => s.share({ tier: top }));
  const seating = take(s, mineOn(s, { seats: big }));
  const seats = seating.block.seats;
  assert.equal(seats.length, 33);
  const window = WINDOW_BLOCKS * blockWork(s.node.dag.bitsRule(s.node.tip, s.node.tip.timeMs + 90_000n));
  let n = 0;
  for (let work = 0n; n < seats.length && work + tierWork(top) < window; n++) work += tierWork(top);
  assert.ok(n > 0 && n < 33, `${n}`);
  assert.equal(s.node.acceptBlock(mineOn(s, {}, ['shares', (shares) => shares.slice(0, n - 1)]).block).reason, 'share_seats');
  const child = take(s, mineOn(s, { seats: seats.slice(n).map((wire) => ({ wire, id: headerId(wire.header) })) }));
  assert.deepEqual(child.block.shares, seats.slice(0, n));
  assert.deepEqual(child.block.seats, seats.slice(n));
  // The rest hold more than a window again: the block after commits the longest run of them.
  assert.ok(33 - n > n);
  const after = take(s, mineOn(s, {}));
  assert.deepEqual(after.block.shares, seats.slice(n, 2 * n));
});

test('the seats are kept with the block: a node opened again on its store and a node that syncs the chain build the child that commits them', () => {
  const store = new MemoryStore();
  const s = scene({ store });
  submit(s, s.share(), s.share());
  take(s, mineOn(s, { pool: true }));
  const seated = s.node.seatList();
  assert.equal(seated.length, 2);
  const again = devNode({ store, clock: s.clock }).node;
  assert.deepEqual(again.seatList(), seated);
  const m2 = honestNodeMiner({ node: again, keys: s.alice, clock: s.clock });
  assert.deepEqual(m2.mine().block.shares, seated);
  const fresh = devNode({ clock: s.clock }).node;
  const synced = fresh.syncChain(again.headers(1, again.height), (h) => again.serve(h));
  assert.equal(synced.ok, true, synced.reason);
  assert.deepEqual(fresh.seatList(), again.seatList());
  // A served block whose seats were changed is refused, and the sync with it.
  const other = devNode({ clock: s.clock }).node;
  const at = again.height - 1;
  const bad = other.syncChain(again.headers(1, again.height), (h) => (h === at ? attackServed(again.serve(h), 'seats', (x) => x.slice(1)) : again.serve(h)));
  assert.deepEqual([bad.ok, bad.reason, bad.height], [false, 'seat_root', at]);
});

test('a peer that took the block whole or in short form builds the child that commits its seats', async () => {
  const clock = newClock();
  const [a, b] = [await peerNode(clock), await peerNode(clock)];
  await join(a, b);
  a.mine();
  await settled(() => same(a, b), 'one chain');
  const timeMs = a.node.tip.timeMs + 60_000n;
  const made = a.node.candidate({ timeMs, seats: [] });
  const share = honestDagShare({ dag: a.node.dag, keys: walletKeys(), tier: shareFloorTier(made.bits), template: made.template, timeMs });
  if (timeMs > clock.ms) clock.ms = timeMs;
  assert.deepEqual(a.node.submitShare(share.wire), { ok: true, id: share.id });
  const seating = a.mine();
  assert.deepEqual(seating.block.seats, [share.wire]);
  await settled(() => same(a, b), 'the seating block at b');
  assert.deepEqual(b.node.seatList(), [share.wire]);
  const child = b.mine();
  assert.deepEqual(child.block.shares, [share.wire]);
  await settled(() => same(a, b), 'the child at a');
  assert.deepEqual([a.faults(), b.faults()], [[], []]);
});

test('a block with seats is served within the bound a peer gives it from its head; the longest message counts a full set of seats', () => {
  const s = scene();
  submit(s, s.share(), s.share(), s.share());
  take(s, mineOn(s, { pool: true }));
  const h = s.node.height;
  const sizes = s.node.sizes(h);
  assert.equal(sizes.seats, 3);
  const wire = peerFrame(peerSay.block(h, s.node.serve(h)));
  const most = peerBlockMost(sizes.shares, sizes.txs, sizes.bytes, sizes.next, sizes.seats);
  assert.ok(wire.length <= most && most <= wire.length + 1024, `${wire.length} of ${most}`);
  assert.equal(PEER.maxMessage, peerBlockMost(MAX_BLOCK_SHARES, MAX_NEXT_ITEMS, 48 * 1024 * 1024, MAX_NEXT_ITEMS, MAX_BLOCK_SHARES));
});

test('a block with seats that comes off the tip is held to its seat root; a node that goes over to its branch commits the seats, and the seats of the block it left go back to its pool', () => {
  const s = scene();
  // Two more nodes of the same chain: `other`, which will go over, and `maker`, which mines the
  // block `other` leaves.
  const copy = () => {
    const n = devNode({ clock: s.clock }).node;
    const r = n.syncChain(s.node.headers(1, s.node.height), (h) => s.node.serve(h));
    assert.equal(r.ok, true, r.reason);
    return n;
  };
  const other = copy();
  const maker = copy();
  // A share only `maker` holds; maker's block seats it, and `other` takes that block.
  const x = s.share();
  assert.deepEqual(maker.submitShare(x.wire), { ok: true, id: x.id });
  const left = honestNodeBlock({ node: maker, keys: walletKeys(), pool: true, timeMs: s.node.tip.timeMs + 90_000n, tier: shareTopTier(maker.dag.bitsRule(maker.tip, s.node.tip.timeMs + 90_000n)) });
  assert.deepEqual(left.block.seats, [x.wire]);
  s.clock.ms = s.node.tip.timeMs + 90_000n;
  assert.equal(other.acceptBlock(left.block).ok, true);
  assert.equal(other.shares.has(x.id), false);
  // `s` seats two shares and then commits them: a branch of two blocks.
  const pair = [s.share(), s.share()];
  submit(s, ...pair);
  const a1 = take(s, mineOn(s, { pool: true }));
  assert.equal(a1.block.seats.length, 2);
  // Off other's tip, a block is held to its seat root before it is kept.
  assert.equal(other.acceptBlock({ ...a1.block, seats: a1.block.seats.slice(1) }).reason, 'seat_root');
  assert.equal(other.acceptBlock(a1.block).side, true);
  const a2 = take(s, mineOn(s, {}));
  assert.deepEqual(a2.block.shares, a1.block.seats);
  const r = other.acceptBlock(a2.block);
  assert.equal(r.ok, true, r.reason);
  assert.ok(other.tip.id.equals(s.node.tip.id), 'other went over to the heavier branch');
  assert.deepEqual(other.seatList(), []);
  // The share the left block seated is in other's pool now, and its next block seats it.
  assert.equal(other.shares.has(x.id), true);
  const next = honestNodeBlock({ node: other, keys: walletKeys(), pool: true, timeMs: other.tip.timeMs + 90_000n, tier: shareTopTier(other.dag.bitsRule(other.tip, other.tip.timeMs + 90_000n)) });
  assert.deepEqual(next.block.seats, [x.wire]);
});

test('a share is hashed once in the share DAG itself: the block that seats it hashes it, and the block that commits it uses that hash', async () => {
  const { H } = await import('./qr/suite.js');
  const { QLedger } = await import('./qr/ledger.js');
  const { blockBody, bodyTemplate } = await import('./qr/block.js');
  const { RESERVE_REGTEST } = await import('./qr/reserve.js');
  const { QR_REGTEST_BOOK: BOOK } = await import('./qr/params.js');
  const { ShareDag } = await import('./qr/share_dag.js');
  const { honestDagBlock, devShareHash, referenceVerifySpend, referenceVerifyClaim, referenceProofBytes } = await import('./qr/dev_kit.js');
  // A share DAG with no memo of its own around it, as the supply audit's replay has one: every
  // hash it makes is counted.
  const ledger = new QLedger({ verifySpend: referenceVerifySpend, verifyClaim: referenceVerifyClaim, proofBytes: referenceProofBytes, book: BOOK, reserve: RESERVE_REGTEST });
  const bits = 6 * 65536;
  const genesis = { id: H('emptyLeaf'), bits, timeMs: 1_800_000_000_000n };
  const hashed = { n: 0 };
  const shareHash = (header) => {
    hashed.n += 1;
    return devShareHash(header);
  };
  const dag = new ShareDag({ book: BOOK, genesis, shareHash, bitsRule: (parent, timeMs) => (timeMs > parent.timeMs ? bits : null), now: () => 1n << 60n });
  const body = bodyTemplate(blockBody([]), ledger.state());
  const tier = shareFloorTier(bits);
  const keys = walletKeys();
  const apply = (made) => {
    const r = dag.checkBlock(made.block);
    assert.equal(r.ok, true, r.reason);
    dag.commitBlock(r);
  };
  apply(honestDagBlock({ dag, keys, tier, body }));
  const shares = [0, 1, 2].map(() => honestDagShare({ dag, keys: walletKeys(), tier, template: { ...body, dagRoot: dag.root } }));
  // Seating three: the block's own header and the three seats, four hashes.
  const seating = honestDagBlock({ dag, keys, tier, seats: shares, body });
  hashed.n = 0;
  apply(seating);
  assert.equal(hashed.n, 4);
  // Committing them: the block's own header alone.
  const committing = honestDagBlock({ dag, keys, tier, shares, body });
  hashed.n = 0;
  apply(committing);
  assert.equal(hashed.n, 1);
});

test('a candidate is asked for by what a block holds now: timeMs, seats and limit; an option it does not know is a fault of its caller, never passed over', () => {
  const s = scene();
  const timeMs = s.node.tip.timeMs + 90_000n;
  assert.equal(s.node.candidate({ timeMs, seats: [], limit: 1000 }).ok, true);
  // Before SY-15 A a caller chose the shares a block commits; that option is gone, and a caller
  // that still passes it is told so, not given a block that commits other shares.
  assert.throws(() => s.node.candidate({ timeMs, shares: [] }), /qr_candidate_option:shares/);
  assert.throws(() => s.node.candidate({ timeMs, seat: [] }), /qr_candidate_option:seat/);
});

test('the seats the next block cuts go back to the share pool, and a later block seats them (C-1005, SY-28 A item 4)', () => {
  const s = scene();
  const timeMs = s.node.tip.timeMs + 60_000n;
  const top = shareTopTier(s.node.dag.bitsRule(s.node.tip, timeMs));
  // 33 shares of the top tier hold more than a window: the next block commits only a run of them.
  const big = Array.from({ length: 33 }, () => s.share({ tier: top }));
  const seats = take(s, mineOn(s, { seats: big })).block.seats;
  const child = take(s, mineOn(s, { pool: true }));
  const n = child.block.shares.length;
  assert.ok(n > 0 && n < 33, `${n}`);
  // The ones it cut are held again; none it committed is.
  const rest = seats.slice(n).map((w) => headerId(w.header));
  assert.deepEqual(rest.map((id) => s.node.shares.has(id)), rest.map(() => true));
  assert.equal(s.node.shares.has(headerId(seats[0].header)), false);
  // The block after seats them from the pool, and the one after that commits them.
  const again = take(s, mineOn(s, { pool: true }));
  const named = again.block.seats.map((w) => headerId(w.header).toString('hex'));
  assert.ok(named.length > 0, 'seated again');
  assert.ok(named.every((h) => rest.some((id) => id.toString('hex') === h)));
  const after = take(s, mineOn(s, { pool: true }));
  assert.deepEqual(after.block.shares.map((w) => headerId(w.header).toString('hex')), named);
});

test('the share pool seats the shares nearest the end of their life first (C-1005, SY-28 A item 4)', () => {
  const s = scene();
  const timeMs = s.node.tip.timeMs + 60_000n;
  const top = shareTopTier(s.node.dag.bitsRule(s.node.tip, timeMs));
  // How many shares of the top tier a block's window holds.
  const window = WINDOW_BLOCKS * blockWork(s.node.dag.bitsRule(s.node.tip, s.node.tip.timeMs + 90_000n));
  let fit = 0;
  for (let work = 0n; work + tierWork(top) < window; fit++) work += tierWork(top);
  // Shares on this tip, held back; the tip moves; as many again on the new tip. Together they
  // hold more than a window, and the younger reach the pool first.
  const n = fit - 2;
  assert.ok(n > 0 && 2 * n > fit, );
  const old = Array.from({ length: n }, () => s.share({ tier: top }));
  take(s, mineOn(s, {}));
  const young = Array.from({ length: n }, () => s.share({ tier: top }));
  s.clock.ms = s.node.tip.timeMs + 60_000n;
  submit(s, ...young);
  submit(s, ...old);
  const seated = take(s, mineOn(s, { pool: true })).block.seats.map((w) => headerId(w.header).toString('hex'));
  assert.equal(seated.length, fit);
  assert.deepEqual(old.filter((x) => !seated.includes(x.id.toString('hex'))).length, 0, 'every older share is seated');
});

test('a share with a commitment of the block being built is not seated by it, and is refused as its seat or a share it commits (seat_conflict; C-1005, SY-28 A item 5)', () => {
  const s = scene();
  const x = s.share();
  submit(s, x);
  const hexOf = (w) => headerId(w.header).toString('hex');
  // The coinbase a maker will put under its header: here one with the commitment x carries.
  const coinbase = x.wire.coinbase;
  const timeMs = s.node.tip.timeMs + 90_000n;
  s.clock.ms = timeMs;
  // Without the coinbase the pool seats x; told the coinbase, the honest builder leaves x out.
  assert.deepEqual(s.node.candidate({ timeMs }).seats.map(hexOf), [x.id.toString('hex')]);
  const told = s.node.candidate({ timeMs, coinbase });
  assert.equal(told.ok, true, told.reason);
  assert.deepEqual(told.seats, []);
  // Asked to seat it anyway, the template is refused.
  assert.deepEqual(s.node.candidate({ timeMs, coinbase, seats: [x.wire] }), { ok: false, reason: 'seat_conflict', index: 0 });
  // Once seated, the next block must commit x: a maker with that commitment is told before it mines.
  take(s, mineOn(s, { seats: [x] }));
  const next = s.node.tip.timeMs + 90_000n;
  s.clock.ms = next;
  assert.deepEqual(s.node.candidate({ timeMs: next, coinbase }), { ok: false, reason: 'seat_conflict', index: 0 });
  assert.equal(s.node.candidate({ timeMs: next }).ok, true);
  // A pool commitment clashes as a share commitment does: an honest pool share's coinbase with
  // one field broken, its pool commitment the seated share's commitment.
  const template = s.node.candidate({ timeMs: next }).template;
  const pooled = attackDagShare({ dag: s.node.dag, keys: s.bob, tier: coinbase.tier, feeBps: 100, poolKeys: walletKeys(), template, timeMs: next }, 'poolCommitment', coinbase.commitment).wire.coinbase;
  assert.equal(pooled.feeBps, 100);
  assert.equal(s.node.candidate({ timeMs: next, coinbase: pooled }).reason, 'seat_conflict');
});

// A chain whose tip seats more top-tier shares than the next block's window holds, and that next
// block, taken on the tip, which commits a run of them and cuts the rest. `rest`: the ids of the
// seats it cut, each held again by the node.
function cutScene() {
  const s = scene();
  const timeMs = s.node.tip.timeMs + 60_000n;
  const top = shareTopTier(s.node.dag.bitsRule(s.node.tip, timeMs));
  const big = Array.from({ length: 33 }, () => s.share({ tier: top }));
  const seating = mineOn(s, { seats: big });
  return { s, big, seating, cut: () => {
    take(s, seating);
    const child = take(s, mineOn(s, { pool: true }));
    const n = child.block.shares.length;
    assert.ok(n > 0 && n < 33, `${n}`);
    const rest = seating.block.seats.slice(n).map((w) => headerId(w.header));
    const kept = child.block.shares.map((w) => headerId(w.header));
    assert.deepEqual([rest.map((id) => s.node.shares.has(id)), kept.some((id) => s.node.shares.has(id))], [rest.map(() => true), false]);
    return { child, rest, kept };
  } };
}

test('the seats a synced block cuts go back to the share pool: a node that syncs the chain holds them as the node that took the block on its tip does (PSA round 7 P3-2)', () => {
  const { s, cut } = cutScene();
  const { rest, kept } = cut();
  // A new node takes the whole chain by a sync; another has the chain up to the seating block
  // and takes the cutting block by a sync that extends it.
  const fresh = devNode({ clock: s.clock }).node;
  const whole = fresh.syncChain(s.node.headers(1, s.node.height), (h) => s.node.serve(h));
  assert.equal(whole.ok, true, whole.reason);
  const behind = devNode({ clock: s.clock }).node;
  const first = behind.syncChain(s.node.headers(1, s.node.height - 1), (h) => s.node.serve(h));
  assert.equal(first.ok, true, first.reason);
  const last = behind.syncChain(s.node.headers(s.node.height, s.node.height), (h) => s.node.serve(h));
  assert.equal(last.ok, true, last.reason);
  for (const x of [fresh, behind]) {
    assert.ok(x.tip.id.equals(s.node.tip.id));
    assert.deepEqual([rest.map((id) => x.shares.has(id)), kept.some((id) => x.shares.has(id))], [rest.map(() => true), false]);
  }
});

test('the seats a block cuts go back to the share pool when a reorg takes it: a node that goes over to the branch holds them as the node that took the block on its tip does (PSA round 7 P3-2)', () => {
  const { s, big, seating, cut } = cutScene();
  // A node of the same chain that mines a block of its own at the seating block's height.
  const other = devNode({ clock: s.clock }).node;
  const r0 = other.syncChain(s.node.headers(1, s.node.height), (h) => s.node.serve(h));
  assert.equal(r0.ok, true, r0.reason);
  const timeMs = s.node.tip.timeMs + 90_000n;
  const own = honestNodeBlock({ node: other, keys: walletKeys(), timeMs, tier: shareTopTier(other.dag.bitsRule(other.tip, timeMs)) });
  assert.equal(other.acceptBlock(own.block).ok, true);
  const { child, rest, kept } = cut();
  assert.equal(big.length, seating.block.seats.length);
  // The seating block is held on a side branch; the cutting block makes it the heavier one.
  assert.equal(other.acceptBlock(seating.block).side, true);
  const r = other.acceptBlock(child.block);
  assert.equal(r.ok, true, r.reason);
  assert.deepEqual([r.reorg.left, r.reorg.taken], [1, 2]);
  assert.ok(other.tip.id.equals(s.node.tip.id));
  assert.deepEqual([rest.map((id) => other.shares.has(id)), kept.some((id) => other.shares.has(id))], [rest.map(() => true), false]);
});

test('a reorg on a node opened again on its store puts back the seats its branch\'s first block cuts from the fork block (PSA round 8 P3-1)', () => {
  const { s, seating, cut } = cutScene();
  // A node on a store of its own takes the seating block and the cutting block on its tip.
  const store = new MemoryStore();
  const first = devNode({ store, clock: s.clock }).node;
  const r0 = first.syncChain(s.node.headers(1, s.node.height), (h) => s.node.serve(h));
  assert.equal(r0.ok, true, r0.reason);
  const { child, rest, kept } = cut();
  for (const block of [seating.block, child.block]) assert.equal(first.acceptBlock(block).ok, true);
  assert.deepEqual([child.block.seats, rest.map((id) => first.shares.has(id))], [[], rest.map(() => true)]);
  // It is opened again on its store: its share pool is empty, and the cutting block seated
  // nothing, so the cut seats are named only by the seating block, the fork block below.
  const other = devNode({ store, clock: s.clock }).node;
  assert.ok(other.tip.id.equals(s.node.tip.id));
  assert.equal(rest.some((id) => other.shares.has(id)), false);
  // A node of the same chain up to the seating block mines a branch of two blocks on it. Its
  // first block has the cutting block's time and target, so it commits the same run and cuts
  // the same seats.
  const third = devNode({ clock: s.clock }).node;
  const r1 = third.syncChain(s.node.headers(1, s.node.height - 1), (h) => s.node.serve(h));
  assert.equal(r1.ok, true, r1.reason);
  const branch = [];
  for (let i = 0; i < 2; i++) {
    const timeMs = third.tip.timeMs + 90_000n;
    s.clock.ms = timeMs;
    const made = honestNodeBlock({ node: third, keys: walletKeys(), timeMs, tier: shareTopTier(third.dag.bitsRule(third.tip, timeMs)) });
    assert.equal(third.acceptBlock(made.block).ok, true);
    branch.push(made.block);
  }
  assert.deepEqual(branch[0].shares.map((w) => headerId(w.header)), kept);
  assert.equal(other.acceptBlock(branch[0]).side, true);
  const r = other.acceptBlock(branch[1]);
  assert.equal(r.ok, true, r.reason);
  assert.deepEqual([r.reorg.left, r.reorg.taken], [1, 2]);
  assert.ok(other.tip.id.equals(third.tip.id));
  assert.deepEqual([rest.map((id) => other.shares.has(id)), kept.some((id) => other.shares.has(id))], [rest.map(() => true), false]);
});

test('a sync that goes on past the block that cut seats still puts them back while a block may still commit them (PSA round 8 P3-2)', () => {
  const { s, cut } = cutScene();
  const { rest, kept } = cut();
  // Five blocks more that seat nothing: the cut seats build on the scene's tip, still one of
  // the blocks a share may build on.
  for (let i = 0; i < 5; i++) take(s, mineOn(s, {}));
  assert.deepEqual([s.node.height, rest.length, rest.map((id) => s.node.shares.has(id))], [9, 26, rest.map(() => true)]);
  // A new node takes the whole chain by a sync, and holds them as the node that took each
  // block on its tip does.
  const fresh = devNode({ clock: s.clock }).node;
  const whole = fresh.syncChain(s.node.headers(1, s.node.height), (h) => s.node.serve(h));
  assert.equal(whole.ok, true, whole.reason);
  assert.ok(fresh.tip.id.equals(s.node.tip.id));
  assert.deepEqual([rest.map((id) => fresh.shares.has(id)), kept.some((id) => fresh.shares.has(id))], [rest.map(() => true), false]);
});

test('with a coinbase given, a named seat with a malformed coinbase is refused and does not throw (PSA round 7 P3-3)', () => {
  const s = scene();
  const timeMs = s.node.tip.timeMs + 90_000n;
  s.clock.ms = timeMs;
  // An honest pool share with one field of its coinbase broken: no pool commitment, where its fee
  // names one. Under its header all the same, so the DAG reads it, and refuses it.
  const shareAt = s.node.tip.timeMs + 60_000n;
  const made = s.node.candidate({ timeMs: shareAt, seats: [] });
  const seat = attackDagShare({ dag: s.node.dag, keys: s.bob, tier: shareFloorTier(made.bits), feeBps: 100, poolKeys: walletKeys(), template: made.template, timeMs: shareAt }, 'poolCommitment', undefined);
  assert.deepEqual([seat.wire.coinbase.feeBps, Object.hasOwn(seat.wire.coinbase, 'poolCommitment'), seat.wire.coinbase.poolCommitment], [100, true, undefined]);
  // The maker's own coinbase, honest.
  const coinbase = s.share().wire.coinbase;
  let r;
  assert.doesNotThrow(() => { r = s.node.candidate({ timeMs, coinbase, seats: [seat.wire] }); });
  assert.deepEqual(r, { ok: false, reason: 'seat:share_pool_commitment', index: 0 });
  // (Without a coinbase given, the same.)
  assert.deepEqual(s.node.candidate({ timeMs, seats: [seat.wire] }), { ok: false, reason: 'seat:share_pool_commitment', index: 0 });
});

test('an honest block seats no more work than the next block\'s window holds: a block made long after its parent seats what the next block commits, every seat on the oldest parent included (PSA round 7 P3-1)', () => {
  const s = scene();
  const at = s.node.tip.timeMs + 60_000n;
  const top = shareTopTier(s.node.dag.bitsRule(s.node.tip, at));
  // More top-tier shares than a window holds, on this tip, held back while six blocks are mined:
  // then their parent is the oldest a seat may build on, and the next block is the last that
  // may commit them.
  const old = Array.from({ length: 33 }, () => s.share({ tier: top }));
  for (let i = 0; i < 6; i++) take(s, mineOn(s, {}));
  submit(s, ...old);
  // A block made three hours after its parent: the block after it has a lower target, and so a
  // smaller window (its bits follow from this block's time alone).
  const late = s.node.tip.timeMs + 3n * 3_600_000n;
  s.clock.ms = late;
  const bits = s.node.dag.bitsRule(s.node.tip, late);
  const made = take(s, honestNodeBlock({ node: s.node, keys: s.alice, timeMs: late, pool: true, tier: shareTopTier(bits) }));
  const nextBits = s.node.dag.bitsRule(s.node.tip, late + 1n);
  const [own, next] = [WINDOW_BLOCKS * blockWork(bits), WINDOW_BLOCKS * blockWork(nextBits)];
  assert.ok(next < own, `${next} < ${own}`);
  const seats = made.block.seats;
  const work = seats.reduce((w, x) => w + tierWork(x.coinbase.tier), 0n);
  assert.ok(seats.length > 0 && work < next, `${seats.length} seats, ${work} of a window of ${next}`);
  // Every seat is on the oldest parent, and the next block commits every one.
  // (With the late block on the tip, the oldest of the last SHARE_VALID_BLOCKS: the next
  // block is the last that may commit a share on it.)
  const oldest = s.node.dag.blocks.at(-SHARE_VALID_BLOCKS);
  assert.ok(seats.every((w) => decodeHeader(w.header).prev.equals(oldest.id)));
  const child = take(s, mineOn(s, { pool: true }));
  assert.deepEqual(child.block.shares.map((w) => headerId(w.header).toString('hex')), seats.map((w) => headerId(w.header).toString('hex')));
});

test('a late block seats floor shares to one unit under the next block\'s window, and the child commits every one (PSA round 8 P3-3)', () => {
  const s = scene();
  // Floor-tier shares (one unit each), more than any window holds, on this tip, held back
  // while six blocks are mined.
  const floor = Array.from({ length: 200 }, () => s.share());
  for (let i = 0; i < 6; i++) take(s, mineOn(s, {}));
  submit(s, ...floor);
  // A block made three hours after its parent: the next block's target follows from this
  // block's height and time, and its window is the smaller.
  const late = s.node.tip.timeMs + 3n * 3_600_000n;
  s.clock.ms = late;
  const bits = s.node.dag.bitsRule(s.node.tip, late);
  const made = take(s, honestNodeBlock({ node: s.node, keys: s.alice, timeMs: late, pool: true, tier: shareTopTier(bits) }));
  const nextBits = s.node.dag.bitsRule(s.node.tip, late + 1n);
  const next = WINDOW_BLOCKS * blockWork(nextBits);
  assert.ok(next < WINDOW_BLOCKS * blockWork(bits), `${next}`);
  const seats = made.block.seats;
  // Each seat is one unit, so the block seats one less than the next window: 176 - 1.
  assert.equal(seats.every((w) => tierWork(w.coinbase.tier) === 1n), true);
  assert.deepEqual([seats.length, Number(next) - 1], [175, 175]);
  // And the child commits every one of them.
  const child = take(s, mineOn(s, { pool: true }));
  assert.deepEqual(child.block.shares.map((w) => headerId(w.header).toString('hex')), seats.map((w) => headerId(w.header).toString('hex')));
});
