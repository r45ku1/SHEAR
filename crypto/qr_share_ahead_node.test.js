// The shares a block seats are hashed on several cores (C-1117 item 9; docs/qr/QR-DESIGN.md
// section 29). Every share has its own RandomX key, so a share's hash costs a key set-up and
// the shares of one block are independent. Before a share is checked the DAG offers its
// header, and the next few, to the hash's own several-core way (HASH_AHEAD). That way keeps
// what it made; the check itself is the one it always was and reads the hash from the same
// function, so a verdict is the same with it and without it. What is offered ahead is bounded:
// a share that fails before its hash is never offered, and a share that misses its work stops
// the list within one round.
import test from 'node:test';
import assert from 'node:assert/strict';
import { walletKeys, devNode, honestNodeMiner, honestDagShare, attackDagShare, devShareHash } from './qr/dev_kit.js';
import { CLEAR_WITNESS, HASH_AHEAD, HASH_AHEAD_DROP } from './qr/ledger.js';
import { SHARE_AHEAD, shareFloorTier, shareTopTier } from './qr/share_dag.js';

const hex = (b) => b.toString('hex');

// The developer network's hash with a several-core way that counts what it is offered and
// keeps nothing, and a log of both in the order they were asked. The log is kept only while
// `during` runs (a share is mined through the same hash, a hash for each nonce it tries).
function counted({ ahead = () => 0 } = {}) {
  const log = [];
  let on = false;
  const hash = (header) => {
    if (on) log.push({ one: hex(header) });
    return devShareHash(header);
  };
  Object.defineProperty(hash, CLEAR_WITNESS, { value: true });
  Object.defineProperty(hash, HASH_AHEAD, {
    value: (headers) => {
      if (on) log.push({ ahead: headers.map(hex) });
      return ahead(headers);
    },
  });
  Object.defineProperty(hash, HASH_AHEAD_DROP, {
    value: (headers) => {
      if (on) log.push({ drop: headers.map(hex) });
      return 0;
    },
  });
  const during = (run) => {
    log.length = 0;
    on = true;
    try {
      return run();
    } finally {
      on = false;
    }
  };
  return { hash, log, during, rounds: () => log.filter((e) => e.ahead).map((e) => e.ahead), ones: () => log.filter((e) => e.one).map((e) => e.one), drops: () => log.filter((e) => e.drop).map((e) => e.drop) };
}

// A node three blocks up, and seats for its next block from `n` wallets, in the order of
// their ids. `shareHash`: the node's hash, where it is not the developer network's own.
function scene({ shareHash, n = 10 } = {}) {
  const { node, clock } = devNode(shareHash ? { shareHash } : {});
  const keys = walletKeys();
  const miner = honestNodeMiner({ node, keys, clock });
  for (let i = 0; i < 3; i++) miner.mine();
  const s = { node, clock, miner };
  s.template = () => node.candidate({ timeMs: node.tip.timeMs + 90_000n });
  s.seat = (more = {}, attack = null) => {
    const made = s.template();
    // A share is timed a block after the tip: the node's clock has reached it.
    if (clock.ms < node.tip.timeMs + 90_000n) clock.ms = node.tip.timeMs + 90_000n;
    // Mined on the bare hash, as another machine mines it: the node has not seen its header.
    const dag = { shareHash: devShareHash, bitsRule: (...a) => node.dag.bitsRule(...a), tip: node.dag.tip };
    const o = { dag, keys: walletKeys(), tier: shareFloorTier(made.bits), template: made.template, ...more };
    return attack ? attackDagShare(o, ...attack) : honestDagShare(o);
  };
  // A seat whose hash misses its work, at the highest tier (at the floor every hash meets it).
  s.missed = () => {
    const top = shareTopTier(s.template().bits);
    assert.ok(top > shareFloorTier(s.template().bits));
    return s.seat({ tier: top }, ['work', 'unmet']);
  };
  s.sorted = (seats) => [...seats].sort((a, b) => Buffer.compare(a.id, b.id));
  s.seats = s.sorted(Array.from({ length: n }, () => s.seat()));
  return s;
}

test('the round is a few shares: more than one, and few enough that a bad list costs little', () => {
  assert.ok(Number.isSafeInteger(SHARE_AHEAD) && SHARE_AHEAD >= 2 && SHARE_AHEAD <= 16);
});

test('the shares a block seats are offered to the several-core hash before they are checked, a round at a time, and the verdict is the same', () => {
  const c = counted();
  const s = scene({ shareHash: c.hash });
  const wires = s.seats.map((x) => x.wire);
  const r = c.during(() => s.node.dag.checkSeats(wires));
  assert.equal(r.ok, true);
  // Every seat was offered, in its order, in rounds of SHARE_AHEAD.
  const rounds = c.rounds();
  assert.deepEqual(rounds.flat(), wires.map((w) => hex(w.header)));
  const lengths = [];
  for (let left = wires.length; left > 0; left -= SHARE_AHEAD) lengths.push(Math.min(left, SHARE_AHEAD));
  assert.deepEqual(rounds.map((x) => x.length), lengths);
  // Each was offered before it was asked for by itself.
  const order = c.log.flatMap((e) => (e.ahead ? e.ahead.map((h) => `a:${h}`) : [`o:${e.one}`]));
  for (const w of wires) assert.ok(order.indexOf(`a:${hex(w.header)}`) < order.indexOf(`o:${hex(w.header)}`), 'offered first');
  // The check read every hash from the hash itself: the same verdict as the check made anew,
  // which offers nothing.
  assert.deepEqual(c.during(() => s.node.verifyAnew(() => s.node.dag.checkSeats(wires))), r);
  assert.deepEqual(c.rounds(), []);
});

test('a seat that misses its work stops the list where it stood: no more than its round was offered', () => {
  const c = counted();
  const s = scene({ shareHash: c.hash, n: 0 });
  const bad = s.missed();
  const seats = s.sorted([...Array.from({ length: 11 }, () => s.seat()), bad]);
  const at = seats.indexOf(bad);
  assert.deepEqual(c.during(() => s.node.dag.checkSeats(seats.map((x) => x.wire))), { ok: false, reason: 'seat:share_work', index: at });
  const offered = c.rounds().flat();
  assert.equal(offered.length, Math.min(seats.length, (Math.floor(at / SHARE_AHEAD) + 1) * SHARE_AHEAD));
  // And no share after it was hashed by itself.
  assert.deepEqual(c.ones(), seats.slice(0, at + 1).map((x) => hex(x.wire.header)));
});

test('a refused list gives back what was made ahead for its round: the hash is told which headers, after the refusal, and a list that is taken gives back nothing', () => {
  const c = counted();
  const s = scene({ shareHash: c.hash, n: 0 });
  const bad = s.missed();
  const seats = s.sorted([...Array.from({ length: 11 }, () => s.seat()), bad]);
  assert.equal(c.during(() => s.node.dag.checkSeats(seats.map((x) => x.wire))).ok, false);
  // The round the list stopped in, whole: the hash knows which of them it was asked for.
  const rounds = c.rounds();
  assert.deepEqual(c.drops(), [rounds[rounds.length - 1]]);
  assert.ok(c.log[c.log.length - 1].drop, 'told last, after the seat that was refused');
  // A seat that fails before its hash stops the list as well, and its round is given back.
  const first = s.seat();
  s.miner.mine({ seats: [first] });
  s.miner.mine();
  const again = s.sorted([...Array.from({ length: 6 }, () => s.seat()), first]);
  assert.equal(c.during(() => s.node.dag.checkSeats(again.map((x) => x.wire))).reason, 'seat:share_repeat');
  assert.deepEqual(c.drops(), [c.rounds()[c.rounds().length - 1]]);
  // A list that is taken gives nothing back: every seat was asked for.
  const good = s.sorted(Array.from({ length: 6 }, () => s.seat()));
  assert.equal(c.during(() => s.node.dag.checkSeats(good.map((x) => x.wire))).ok, true);
  assert.deepEqual(c.drops(), []);
});

test('a seat that fails before its hash is never offered: a share the chain holds costs no hash, ahead or alone', () => {
  const c = counted();
  const s = scene({ shareHash: c.hash, n: 0 });
  // A share is seated and then committed.
  const first = s.seat();
  s.miner.mine({ seats: [first] });
  s.miner.mine();
  // The same share again, among new ones: its id is one the chain holds.
  const repeat = first;
  const seats = s.sorted([...Array.from({ length: 6 }, () => s.seat()), repeat]);
  const at = seats.indexOf(repeat);
  assert.deepEqual(c.during(() => s.node.dag.checkSeats(seats.map((x) => x.wire))), { ok: false, reason: 'seat:share_repeat', index: at });
  assert.equal(c.rounds().flat().includes(hex(repeat.wire.header)), false);
  assert.equal(c.ones().includes(hex(repeat.wire.header)), false);
});

test('a several-core way that fails, or makes nothing, changes no verdict: each share is hashed by itself', () => {
  for (const ahead of [() => 0, () => { throw new Error('no workers'); }]) {
    const c = counted({ ahead });
    const s = scene({ shareHash: c.hash, n: 6 });
    const bad = s.missed();
    assert.equal(c.during(() => s.node.dag.checkSeats(s.seats.map((x) => x.wire))).ok, true);
    assert.deepEqual(c.ones(), s.seats.map((x) => hex(x.wire.header)));
    assert.deepEqual(s.node.dag.checkSeats([bad.wire]), { ok: false, reason: 'seat:share_work', index: 0 });
  }
});

test('one seat alone is not offered: there is nothing to share out', () => {
  const c = counted();
  const s = scene({ shareHash: c.hash, n: 1 });
  assert.equal(c.during(() => s.node.dag.checkSeats(s.seats.map((x) => x.wire))).ok, true);
  assert.deepEqual(c.rounds(), []);
});

test('a node takes a block whose seats were hashed ahead, and hashes none of them again; a check made anew offers nothing', () => {
  const c = counted();
  const s = scene({ shareHash: c.hash, n: 2 * SHARE_AHEAD });
  const made = c.during(() => s.miner.mine({ seats: s.seats }));
  assert.equal(made.block.seats.length, 2 * SHARE_AHEAD);
  const headers = s.seats.map((x) => hex(x.wire.header));
  assert.deepEqual([...new Set(c.rounds().flat())].sort(), [...headers].sort());
  // The node keeps a hash it made: each seat was asked of the hash itself at most once.
  for (const h of headers) assert.ok(c.ones().filter((x) => x === h).length <= 1);
  // The next block commits them, and its own check hashes none of them.
  assert.equal(c.during(() => s.miner.mine()).block.shares.length, 2 * SHARE_AHEAD);
  assert.equal(c.ones().filter((x) => headers.includes(x)).length, 0);
  // Made anew (QNode.verifyAnew), a check costs what it costs a node that never saw the
  // shares: nothing is offered ahead.
  const fresh = s.sorted(Array.from({ length: 5 }, () => s.seat()));
  assert.equal(c.during(() => s.node.verifyAnew(() => s.node.dag.checkSeats(fresh.map((x) => x.wire)))).ok, true);
  assert.deepEqual(c.rounds(), []);
  assert.deepEqual(c.ones(), fresh.map((x) => hex(x.wire.header)));
});
