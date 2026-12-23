// The node's share pool (crypto/qr/share_pool.js): the shares a node has seen, which its next
// block seats and the block after that commits (R163, Owner ruling SY-15 A). A share is held
// only while the share DAG would take it, and a seated share until a block commits it, so what
// a node hands a miner, or relays to a peer, is always a share the rules pass.
import test from 'node:test';
import assert from 'node:assert/strict';

import { MAX_BLOCK_SHARES, WINDOW_BLOCKS, SHARE_VALID_BLOCKS, blockWork, shareTopTier, shareFloorTier, dagRootAfter } from './qr/share_dag.js';
import { SHARE_POOL_MAX } from './qr/share_pool.js';
import { walletKeys, devNode, honestNodeMiner, honestNodeBlock, honestDagShare, attackDagShare, attackDagWire, devShareHash } from './qr/dev_kit.js';

// A node with a few blocks, a miner on it, and a way to make shares on its tip as another
// miner would: on the node's own candidate.
function scene(opts) {
  const s = devNode(opts);
  const alice = walletKeys();
  const bob = walletKeys();
  const miner = honestNodeMiner({ node: s.node, keys: alice, clock: s.clock });
  miner.mine();
  miner.mine();
  const share = (more = {}) => {
    const timeMs = s.node.tip.timeMs + 60_000n;
    const made = s.node.candidate({ timeMs, seats: [] });
    assert.equal(made.ok, true);
    return honestDagShare({ dag: s.node.dag, keys: bob, tier: shareFloorTier(made.bits), template: made.template, timeMs, ...more });
  };
  s.clock.ms = s.node.tip.timeMs + 90_000n;
  return { ...s, alice, bob, miner, share };
}

test('a share a node takes is seated by its next candidate, committed by the one after, and leaves the pool then', () => {
  const s = scene();
  assert.equal(SHARE_POOL_MAX, 4 * MAX_BLOCK_SHARES);
  const one = s.share();
  const two = s.share();
  assert.deepEqual(s.node.submitShare(one.wire), { ok: true, id: one.id });
  assert.deepEqual(s.node.submitShare(two.wire), { ok: true, id: two.id });
  assert.equal(s.node.shares.size, 2);
  assert.equal(s.node.shares.has(one.id), true);
  // The same share again is known, and is not a second share.
  assert.deepEqual(s.node.submitShare(one.wire), { ok: false, reason: 'share_known' });
  // The candidate a miner gets seats both, in order of id, and says which. It commits none: the
  // tip seated none.
  const timeMs = s.node.tip.timeMs + 90_000n;
  const made = s.node.candidate({ timeMs });
  assert.equal(made.ok, true);
  const ordered = [one, two].sort((a, b) => Buffer.compare(a.id, b.id)).map((x) => x.wire);
  assert.deepEqual(made.seats, ordered);
  assert.deepEqual(made.shares, []);
  assert.notDeepEqual(made.template.seatRoot, s.node.candidate({ timeMs, seats: [] }).template.seatRoot);
  // A block mined on that candidate is taken; the pool keeps both until a block commits them.
  const block = honestNodeBlock({ node: s.node, keys: s.alice, timeMs, pool: true, tier: shareTopTier(made.bits) });
  assert.deepEqual(block.block.seats, ordered);
  s.clock.ms = timeMs;
  assert.equal(s.node.acceptBlock(block.block).ok, true);
  assert.equal(s.node.shares.size, 2);
  assert.deepEqual(s.node.submitShare(one.wire), { ok: false, reason: 'share_known' });
  // The next candidate commits both, in order of id, and seats neither again.
  const at = s.node.tip.timeMs + 90_000n;
  const after = s.node.candidate({ timeMs: at });
  assert.equal(after.ok, true);
  assert.deepEqual(after.shares, ordered);
  assert.deepEqual(after.seats, []);
  // Its DAG root commits them with the tip's own header share.
  assert.deepEqual(after.template.dagRoot, dagRootAfter(s.node.dag.root, [one.id, two.id, s.node.dag.tipShare.id].sort(Buffer.compare)));
  // A block mined on that candidate is taken, and the pool is empty again.
  const commits = honestNodeBlock({ node: s.node, keys: s.alice, timeMs: at, pool: true, tier: shareTopTier(after.bits) });
  assert.deepEqual(commits.block.shares, ordered);
  s.clock.ms = at;
  assert.equal(s.node.acceptBlock(commits.block).ok, true);
  assert.equal(s.node.shares.size, 0);
  assert.deepEqual(s.node.submitShare(one.wire), { ok: false, reason: 'share_repeat' });
  // A stopped node takes no share.
  const late = s.share();
  s.node.halted = 'test';
  assert.deepEqual(s.node.submitShare(late.wire), { ok: false, reason: 'node_halted' });
});

test('a share the rules refuse is not held, and the refusal is named', () => {
  const s = scene();
  const refused = (wire, reason) => {
    assert.deepEqual(s.node.submitShare(wire), { ok: false, reason });
    assert.equal(s.node.shares.size, 0);
  };
  const good = s.share();
  refused(null, 'malformed:share');
  refused({ ...good.wire, more: 1 }, 'malformed:share');
  refused(attackDagWire(good.wire, 'header', (h) => h.subarray(1)), 'malformed:qr_header_len');
  refused(attackDagWire(good.wire, 'coinbase', (c) => ({ ...c, tier: c.tier + 1 })), 'share_coinbase');
  const timeMs = s.node.tip.timeMs + 60_000n;
  const template = s.node.candidate({ timeMs, seats: [] }).template;
  const opts = { dag: s.node.dag, keys: s.bob, tier: shareFloorTier(s.node.tip.bits), template, timeMs };
  refused(attackDagShare({ ...opts, tier: shareTopTier(s.node.tip.bits) }, 'work', 'unmet').wire, 'share_work');
  refused(attackDagShare(opts, 'tier', shareTopTier(s.node.tip.bits) + 1).wire, 'share_tier_high');
  // A share on a block the node does not have, or one too old to build on.
  refused(attackDagShare(opts, 'prev', Buffer.alloc(48, 5)).wire, 'share_stale');
  // A share from the future is not taken yet; in time, it is.
  const early = s.share({ timeMs: s.clock.ms + 20_000n });
  refused(early.wire, 'share_time_ahead');
  // Asked of the DAG by one that has no peer to answer (a pool, of a rig's frame), its time is
  // said before any hash; asked as a node asks of what a peer gave, only its hash is left.
  assert.deepEqual(s.node.dag.shareBefore(early.wire), { ok: false, reason: 'share_time_ahead' });
  assert.deepEqual(s.node.shareBefore(early.wire), { ok: true });
  s.clock.ms += 10_000n;
  assert.equal(s.node.dag.shareBefore(early.wire).ok, true);
  assert.equal(s.node.submitShare(early.wire).ok, true);
  // Two shares with one and the same commitment. The first is held, the second is not.
  const again = attackDagShare({ ...opts, timeMs: timeMs + 1n }, 'commitment', early.wire.coinbase.commitment);
  assert.deepEqual(s.node.submitShare(again.wire), { ok: false, reason: 'share_commitment_seen' });
  assert.equal(s.node.shares.size, 1);
});

test('a held share is dropped when the chain leaves it behind, and the pool has a size it keeps', () => {
  const s = scene();
  const old = s.share();
  assert.equal(s.node.submitShare(old.wire).ok, true);
  // Blocks that do not seat it. While its parent is one of the seven newest blocks, the next
  // candidate seats it (and the block after could commit it).
  const seats = () => s.node.candidate({ timeMs: s.node.tip.timeMs + 90_000n }).seats;
  for (let i = 1; i < SHARE_VALID_BLOCKS - 1; i++) {
    s.miner.mine({ seats: [] });
    assert.equal(s.node.shares.has(old.id), true, `after ${i} blocks`);
    assert.deepEqual(seats(), [old.wire], `after ${i} blocks`);
  }
  // Its parent is then the oldest of the eight: no block may seat it any more. It stays while
  // the DAG would still take it, and then goes.
  s.miner.mine({ seats: [] });
  assert.equal(s.node.shares.has(old.id), true, `after ${SHARE_VALID_BLOCKS - 1} blocks`);
  assert.deepEqual(seats(), []);
  s.miner.mine({ seats: [] });
  assert.equal(s.node.shares.has(old.id), false);
  assert.deepEqual(s.node.submitShare(old.wire), { ok: false, reason: 'share_stale' });

  // At most `max` shares: the one held longest makes room.
  const t = scene();
  t.node.shares.max = 3;
  const made = Array.from({ length: 4 }, () => t.share());
  for (const m of made) assert.equal(t.node.submitShare(m.wire).ok, true);
  assert.deepEqual(made.map((m) => t.node.shares.has(m.id)), [false, true, true, true]);
  // The room a dropped share took is free again: its commitment may be shown by another.
  assert.equal(t.node.submitShare(made[0].wire).ok, true);
});

test('a candidate seats, and so commits, no more share work than a block may, whatever the pool holds', () => {
  const s = scene();
  const timeMs = s.node.tip.timeMs + 90_000n;
  const bits = s.node.candidate({ timeMs, seats: [] }).bits;
  const top = shareTopTier(bits);
  const tierWork = 1n << BigInt(top);
  // Top-tier shares: more of them than one block's window of new work.
  const many = Array.from({ length: 12 }, () => s.share({ tier: top }));
  for (const m of many) assert.equal(s.node.submitShare(m.wire).ok, true);
  const all = many.reduce((sum) => sum + tierWork, 0n);
  assert.ok(all >= WINDOW_BLOCKS * blockWork(bits));
  const made = s.node.candidate({ timeMs });
  assert.equal(made.ok, true);
  assert.ok(made.seats.length >= 1 && made.seats.length < many.length);
  const work = made.seats.reduce((sum, w) => sum + (1n << BigInt(w.coinbase.tier)), 0n);
  assert.ok(work < WINDOW_BLOCKS * blockWork(bits));
  // The block is taken; the pool still holds every share, the seated ones until a block commits
  // them.
  const block = honestNodeBlock({ node: s.node, keys: s.alice, timeMs, pool: true, tier: top });
  s.clock.ms = timeMs;
  assert.equal(s.node.acceptBlock(block.block).ok, true);
  assert.equal(s.node.shares.size, many.length);
  // The next candidate commits them all, less work than its window, and seats from what was
  // left out, as much as a block may.
  const at = s.node.tip.timeMs + 90_000n;
  const next = s.node.candidate({ timeMs: at });
  assert.equal(next.ok, true);
  assert.deepEqual(next.shares, made.seats);
  assert.ok(next.shares.reduce((sum, w) => sum + (1n << BigInt(w.coinbase.tier)), 0n) < WINDOW_BLOCKS * blockWork(next.bits));
  const seatedIds = new Set(made.seats.map((w) => w.header.toString('hex')));
  assert.equal(next.seats.some((w) => seatedIds.has(w.header.toString('hex'))), false);
  assert.ok(next.seats.length >= 1 && next.seats.length <= many.length - made.seats.length);
  assert.ok(next.seats.reduce((sum, w) => sum + (1n << BigInt(w.coinbase.tier)), 0n) < WINDOW_BLOCKS * blockWork(next.bits));
  // That block is taken; what it committed leaves the pool, the rest is still held.
  const second = honestNodeBlock({ node: s.node, keys: s.alice, timeMs: at, pool: true, tier: top });
  assert.deepEqual(second.block.shares, made.seats);
  s.clock.ms = at;
  assert.equal(s.node.acceptBlock(second.block).ok, true);
  assert.equal(s.node.shares.size, many.length - made.seats.length);
});

// How many members were read out of sets and maps, one by one, while `run` ran: by a copy of one,
// a spread of one, or a walk through one.
function setReads(run) {
  let n = 0;
  const kept = [];
  for (const proto of [Set.prototype, Map.prototype]) {
    for (const name of [Symbol.iterator, 'values', 'keys', 'entries', 'forEach']) {
      const was = proto[name];
      kept.push([proto, name, was]);
      proto[name] = function counted(...args) {
        n += this.size;
        return was.apply(this, args);
      };
    }
  }
  try {
    run();
  } finally {
    for (const [proto, name, was] of kept) proto[name] = was;
  }
  return n;
}

test('taking a share, and judging the pool again, does not copy what the pool holds', () => {
  // A full pool shows some 16,000 marks. A copy of them for each share taken, and for each
  // share held when the chain moves, is the square of the pool's size (C-854 item 5).
  const s = scene();
  const held = 24;
  const shares = [];
  for (let i = 0; i < held; i++) shares.push(s.share());
  for (const x of shares.slice(0, held - 1)) assert.equal(s.node.submitShare(x.wire).ok, true);
  const pool = s.node.shares;
  const before = pool.marks.size;
  const last = shares[held - 1];
  let r = null;
  const one = setReads(() => { r = s.node.submitShare(last.wire); });
  assert.deepEqual(r, { ok: true, id: last.id });
  // What one share shows.
  const each = pool.marks.size - before;
  assert.ok(each >= 1 && pool.marks.size === held * each, `${each} marks a share, ${pool.marks.size} in all`);
  assert.ok(one <= 2 * each, `taking one share read ${one} marks of ${pool.marks.size}`);
  // Judged again, each share is read once.
  const marks = [...pool.marks.keys()].sort();
  let dropped = null;
  const again = setReads(() => { dropped = pool.refresh(); });
  assert.deepEqual([dropped, pool.size, [...pool.marks.keys()].sort()], [0, held, marks]);
  assert.ok(again <= 2 * held * each, `judging ${held} shares again read ${again} marks of ${pool.marks.size}`);
  // A share that is refused leaves no mark behind, and a held share's marks go with it.
  const bent = attackDagShare({ dag: s.node.dag, keys: s.bob, tier: shareFloorTier(s.node.tip.bits) + 1, template: s.node.candidate({ timeMs: s.node.tip.timeMs + 60_000n, seats: [] }).template, timeMs: s.node.tip.timeMs + 60_000n }, 'work', 'unmet');
  assert.equal(s.node.submitShare(bent.wire).ok, false);
  assert.deepEqual([...pool.marks.keys()].sort(), marks);
  assert.deepEqual(s.node.submitShare(last.wire), { ok: false, reason: 'share_known' });
  assert.deepEqual([...pool.marks.keys()].sort(), marks);
});

test('what an asker is shown of a held share is looked up by the marks of the share that comes, however many are held', () => {
  const cost = {};
  for (const held of [2, 24]) {
    const s = scene();
    const shares = Array.from({ length: held + 1 }, () => s.share());
    for (const x of shares.slice(0, held)) assert.equal(s.node.submitShare(x.wire).ok, true);
    const pool = s.node.shares;
    // Another share that shows the commitment of the first held: refused for it by one asker, and
    // not by one that is not shown the first yet.
    const timeMs = s.node.tip.timeMs + 60_000n;
    const opts = { dag: s.node.dag, keys: s.bob, tier: shareFloorTier(s.node.tip.bits), template: s.node.candidate({ timeMs, seats: [] }).template, timeMs: timeMs + 1n };
    const twin = attackDagShare(opts, 'commitment', shares[0].wire.coinbase.commitment);
    let asked = 0;
    const ask = (share, shown) => {
      asked = 0;
      let r = null;
      const read = setReads(() => { r = pool.before(share, (e) => {
        asked += 1;
        assert.ok(pool.held.get(e.id).since === e.since);
        return shown;
      }); });
      return [r, asked, read];
    };
    const [yes, no, other] = [ask(twin.wire, true), ask(twin.wire, false), ask(shares[held].wire, false)];
    assert.deepEqual([yes[0], no[0], other[0]], [{ ok: false, reason: 'share_commitment_seen' }, { ok: true }, { ok: true }]);
    cost[held] = [yes, no, other].map(([, ...n]) => n);
  }
  assert.deepEqual(cost[24], cost[2]);
  assert.deepEqual(cost[2].map(([n]) => n), [1, 1, 0]);
});

test('a share that shows an id or a commitment already seen is refused before its hash is made', () => {
  // The hash is the dear part of a share's check. What a share shows without it (its id,
  // its commitments) is looked up first, in the DAG and in the pool: a share that anyone can
  // copy from a block or from the open costs a node no hash (C-861 item 2).
  let made = 0;
  const s = scene({ shareHash: (header) => {
    made += 1;
    return devShareHash(header);
  } });
  // (Anew: whatever hash the node has kept is not used, so every hash made is counted.)
  const cost = (wire) => {
    const before = made;
    const r = s.node.verifyAnew(() => s.node.submitShare(wire));
    return [r.ok ? 'ok' : r.reason, made - before];
  };
  const one = s.share();
  assert.deepEqual(cost(one.wire), ['ok', 1]);
  // In the pool: another share with the same commitment.
  const timeMs = s.node.tip.timeMs + 60_000n;
  const opts = { dag: s.node.dag, keys: s.bob, tier: shareFloorTier(s.node.tip.bits), template: s.node.candidate({ timeMs, seats: [] }).template, timeMs: timeMs + 1n };
  const twin = attackDagShare(opts, 'commitment', one.wire.coinbase.commitment);
  assert.deepEqual(cost(twin.wire), ['share_commitment_seen', 0]);
  // In the DAG, once a block commits it: the share itself, and the other with its commitment.
  // A block seats it (the pool still holds it then) and the next block commits it.
  const mineOne = () => {
    const at = s.node.tip.timeMs + 90_000n;
    const made2 = s.node.candidate({ timeMs: at });
    const block = honestNodeBlock({ node: s.node, keys: s.alice, timeMs: at, pool: true, tier: shareTopTier(made2.bits) });
    s.clock.ms = at;
    assert.equal(s.node.acceptBlock(block.block).ok, true);
    return block.block;
  };
  assert.equal(mineOne().seats.length, 1);
  made = 0;
  assert.deepEqual(cost(one.wire), ['share_known', 0]);
  assert.deepEqual(cost(twin.wire), ['share_commitment_seen', 0]);
  assert.equal(mineOne().shares.length, 1);
  made = 0;
  assert.deepEqual(cost(one.wire), ['share_repeat', 0]);
  assert.deepEqual(cost(twin.wire), ['share_commitment_seen', 0]);
  // A share that shows nothing seen is hashed, and one without the work is refused for that.
  s.clock.ms = s.node.tip.timeMs + 90_000n;
  const late = s.share();
  assert.deepEqual(cost(late.wire), ['ok', 1]);
  const next = { ...opts, template: s.node.candidate({ timeMs: s.node.tip.timeMs + 60_000n, seats: [] }).template, timeMs: s.node.tip.timeMs + 60_000n };
  assert.deepEqual(cost(attackDagShare({ ...next, tier: shareTopTier(s.node.tip.bits) }, 'work', 'unmet').wire), ['share_work', 1]);
});
