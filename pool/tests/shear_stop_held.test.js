// A pool that is stopped loses no share it answered ok to (T-1), and one that starts again
// has the shares it held in the open again.
// At its stop the pool opens the shares it still holds and waits until its node is sent them
// (crypto/qr/peer.js close, openHeld); it keeps the shares in the open, and those no node was
// sent, in its own folder, and takes them up again when it starts.
import test from 'node:test';
import assert from 'node:assert/strict';
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { peerNode, closePeers, settled, newClock } from '../../crypto/qr_dev/peer_kit.js';
import { rig } from './support/stratum_rig.js';
import { KEPT_SHARES_FILE, KEPT_SHARES_MAX, keepShares, readKeptShares } from '../src/shear_kept.js';

const pools = [];
const dirs = [];
const socks = [];
test.afterEach(async () => {
  for (const s of socks.splice(0)) s.destroy();
  for (const live of pools.splice(0)) await live.close();
  await closePeers();
  for (const d of dirs.splice(0)) rmSync(d, { recursive: true, force: true });
});

const folder = () => {
  const d = mkdtempSync(join(tmpdir(), 'shear-stop-held-'));
  dirs.push(d);
  return d;
};

// log: where the pool's log lines go, for a test that reads them. wait: false for a pool whose
// node above is not there.
// more: further settings of the pool. (The kept file goes a moment after the take-up here, not
// the half minute of a pool at work.)
async function poolBehind(up, clock, keptDir, { log = null, wait = true, more = {} } = {}) {
  const { startShearPool } = await import('../src/shear_boot.js');
  const live = await startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port: up.port }, clock, keptDir, log: log === null ? null : (line) => log.push(line), redialMs: 300, keptDropMs: 50, ...more });
  pools.push(live);
  if (wait) await settled(() => live.ready(), 'pool behind its node');
  return live;
}

const stop = async (live) => {
  pools.splice(pools.indexOf(live), 1);
  await live.close();
};

// A node above that reads two stems and no more: what the pool hands it past that stays held
// at the pool alone.
async function nodeAbove(clock) {
  const up = await peerNode(clock, { limits: { stemBurst: 2, stemsPerSec: 0.000001 } });
  for (let i = 0; i < 3; i++) up.mine();
  return up;
}

const headers = (node) => node.shares.all().map((s) => Buffer.from(s.header).toString('hex')).sort();

async function taken(live, count) {
  const r = await rig(live, { socks, dirs });
  const made = [];
  for (let i = 0; i < count; i++) {
    const found = r.share();
    const answer = await r.send(found);
    assert.equal(answer.ok, true, answer.reason);
    made.push(found.header.toString('hex'));
  }
  return made.sort();
}

test('a pool stopped with shares it still holds leaves every one of them with its node', async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const log = [];
  const live = await poolBehind(up, clock, folder(), { log });
  const made = await taken(live, 9);
  await settled(() => up.node.shares.held.size === 2, 'the two stems the node above read');
  assert.equal(live.peers.stem.size, 7, 'seven held by the pool alone');

  pools.splice(pools.indexOf(live), 1);
  await live.close();
  // (The line whole: four counts and nothing else.)
  assert.deepEqual(log.filter((l) => l.event === 'held_at_stop'), [{ event: 'held_at_stop', held: 7, sent: 7, refused: 0, unsent: 0 }]);
  await settled(() => up.node.shares.held.size === 9, 'all nine in the open at the node above');
  assert.deepEqual(headers(up.node), made);
  assert.deepEqual(up.faults(), []);
});

test('a pool started again has the shares it held at its stop in the open again, and keeps no file of them', async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  const live = await poolBehind(up, clock, dir);
  const made = await taken(live, 6);
  pools.splice(pools.indexOf(live), 1);
  await live.close();
  assert.equal(existsSync(join(dir, KEPT_SHARES_FILE)), true, 'kept at the stop');
  if (process.platform !== 'win32') assert.equal(statSync(join(dir, KEPT_SHARES_FILE)).mode & 0o077, 0, 'the pool\'s owner\'s alone');

  // (This book's node keeps no chain on disk: it has the shares again once it has its chain,
  // which is when the pool is level with the node above.)
  const again = await poolBehind(up, clock, dir);
  await settled(() => again.node.shares.held.size === made.length, 'the kept shares in its share pool again');
  assert.deepEqual(headers(again.node), made);
  await settled(() => !existsSync(join(dir, KEPT_SHARES_FILE)), 'taken up, and not kept twice');
});

test('a pool stopped while its node is away keeps the shares no node was sent, and has them when it starts again', async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  const live = await poolBehind(up, clock, dir);
  const made = await taken(live, 5);
  await settled(() => up.node.shares.held.size === 2, 'the two stems the node above read');
  // The node above goes: three shares are held by the pool alone, and no node can be sent them.
  await up.peers.close();
  await settled(() => live.peers.list().length === 0, 'the link gone');
  pools.splice(pools.indexOf(live), 1);
  const began = Date.now();
  await live.close();
  assert.ok(Date.now() - began < 5_000, 'a stop does not wait for a node that is not there');

  const next = await peerNode(clock);
  const r = next.node.syncChain(up.node.headers(1, up.node.height), (h) => up.node.serve(h));
  assert.equal(r.ok, true, r.reason);
  const again = await poolBehind(next, clock, dir);
  await settled(() => again.node.shares.held.size === made.length, 'all five, the three never sent among them');
  assert.deepEqual(headers(again.node), made);
  // And the node above is told of them: a share only the pool has is paid only by a block the
  // pool itself finds.
  await settled(() => next.node.shares.held.size === made.length, 'all five in the open at the node above');
  assert.deepEqual(headers(next.node), made);
  assert.deepEqual(next.faults(), []);
});

test('the kept file stays until its shares are taken up: a pool stopped before that keeps them again, and the next start has them', async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  const live = await poolBehind(up, clock, dir);
  const made = await taken(live, 4);
  const port = up.port;
  await up.peers.close();
  await settled(() => live.peers.list().length === 0, 'the link gone');
  await stop(live);
  const kept = readFileSync(join(dir, KEPT_SHARES_FILE));

  // A start with no node above: nothing can be taken up, and the file is there, whole, for a
  // pool that is killed now.
  const log = [];
  const waiting = await poolBehind({ port }, clock, dir, { log, wait: false });
  await new Promise((r) => setTimeout(r, 700));
  assert.equal(waiting.ready(), false);
  assert.deepEqual(readFileSync(join(dir, KEPT_SHARES_FILE)), kept, 'not removed before its shares are taken up');
  assert.equal(log.filter((l) => l.event === 'kept_shares_taken').length, 0);
  await stop(waiting);
  assert.equal(log.filter((l) => l.event === 'shares_kept' && l.count === made.length).length, 1, JSON.stringify(log));
  assert.equal(existsSync(join(dir, KEPT_SHARES_FILE)), true, 'kept again');

  const next = await peerNode(clock);
  const r = next.node.syncChain(up.node.headers(1, up.node.height), (h) => up.node.serve(h));
  assert.equal(r.ok, true, r.reason);
  const log2 = [];
  const again = await poolBehind(next, clock, dir, { log: log2 });
  await settled(() => next.node.shares.held.size === made.length, 'all four in the open at the node above');
  assert.deepEqual(headers(next.node), made);
  await settled(() => !existsSync(join(dir, KEPT_SHARES_FILE)), 'the file gone once all are taken up');
  assert.deepEqual(log2.filter((l) => l.event === 'kept_shares_taken'), [{ event: 'kept_shares_taken', kept: made.length, taken: made.length }]);
  assert.equal(again.node.shares.held.size, made.length);
});

test('a kept share that is stale by the next start is left out, and the others are taken up', async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  const live = await poolBehind(up, clock, dir);
  await taken(live, 3);
  const old = [...live.peers.stem.values(), ...live.node.shares.all().map((wire) => ({ wire }))].map((s) => s.wire);
  assert.equal(old.length, 3);
  // The chain goes on past the reach of those three, then two more shares are taken.
  for (let i = 0; i < 12; i++) up.mine();
  await settled(() => live.node.height === up.node.height && live.ready(), 'the pool on the new tip');
  const live2 = live;
  const r2 = await rig(live2, { name: 'rig-b', socks, dirs });
  const fresh = [];
  for (let i = 0; i < 2; i++) {
    const found = r2.share();
    assert.equal((await r2.send(found)).ok, true);
    fresh.push(found.header.toString('hex'));
  }
  const now = [...live.peers.stem.values()].filter((s) => s.own && fresh.includes(Buffer.from(s.wire.header).toString('hex'))).map((s) => s.wire);
  const open = live.node.shares.all().filter((w) => fresh.includes(Buffer.from(w.header).toString('hex')));
  await up.peers.close();
  await settled(() => live.peers.list().length === 0, 'the link gone');
  await stop(live);
  // The file as a stop would have left it had the three still been held: the three stale ones first.
  assert.equal(keepShares(dir, [...old, ...now, ...open]), 5);

  const next = await peerNode(clock);
  const r = next.node.syncChain(up.node.headers(1, up.node.height), (h) => up.node.serve(h));
  assert.equal(r.ok, true, r.reason);
  const log = [];
  await poolBehind(next, clock, dir, { log });
  await settled(() => log.some((l) => l.event === 'kept_shares_taken'), 'the kept shares gone through');
  assert.deepEqual(log.filter((l) => l.event === 'kept_shares_taken'), [{ event: 'kept_shares_taken', kept: 5, taken: 2 }]);
  await settled(() => next.node.shares.held.size === 2, 'the two that are not stale at the node above');
  assert.deepEqual(headers(next.node), fresh.sort());
  assert.deepEqual(next.faults(), []);
});

test('a kept file cut short in the middle of a share is read as none, said once, and gone', async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  const live = await poolBehind(up, clock, dir);
  await taken(live, 3);
  await stop(live);
  const whole = readFileSync(join(dir, KEPT_SHARES_FILE));
  writeFileSync(join(dir, KEPT_SHARES_FILE), whole.subarray(0, whole.length - 7));
  writeFileSync(join(dir, `${KEPT_SHARES_FILE}.part`), Buffer.from('half'));
  const log = [];
  const again = await poolBehind(up, clock, dir, { log });
  assert.deepEqual(log.filter((l) => String(l.event).startsWith('kept_shares')), [{ event: 'kept_shares_unread', reason: 'form' }]);
  assert.equal(existsSync(join(dir, KEPT_SHARES_FILE)), false);
  assert.equal(existsSync(join(dir, `${KEPT_SHARES_FILE}.part`)), false);
  assert.equal(again.ready(), true);
});

test('a stop writes the kept file before it tells its node: a stop cut short there has every share', async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  const live = await poolBehind(up, clock, dir);
  const made = await taken(live, 6);
  await settled(() => up.node.shares.held.size === 2, 'the two stems the node above read');
  // When the pool's node is asked to tell (crypto/qr/peer.js close), the file is there, with all six.
  let seen = null;
  const close = live.peers.close.bind(live.peers);
  live.peers.close = (how) => {
    seen = existsSync(join(dir, KEPT_SHARES_FILE)) ? readKeptShares(dir).shares.map((x) => Buffer.from(x.header).toString('hex')).sort() : null;
    return close(how);
  };
  await stop(live);
  assert.deepEqual(seen, made, 'the file held all six before the first was told');
  await settled(() => up.node.shares.held.size === 6, 'all six at the node above');
  const again = await poolBehind(up, clock, dir);
  await settled(() => again.node.shares.held.size === made.length, 'and a start reads six');
});

test('a kept file that is no list of shares stops no start, and is not read twice', async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  writeFileSync(join(dir, KEPT_SHARES_FILE), Buffer.from('not shares'));
  const live = await poolBehind(up, clock, dir);
  assert.equal(live.node.shares.held.size, 0);
  assert.equal(existsSync(join(dir, KEPT_SHARES_FILE)), false);
});

const hexOf = (share) => Buffer.from(share.header).toString('hex');

// `count` shares taken by a pool whose node above is gone, then the pool stopped: the kept file
// holds them all, and no node has one. Gives the headers in the order they were taken.
async function keptAlone(clock, up, dir, count) {
  const live = await poolBehind(up, clock, dir);
  const r = await rig(live, { socks, dirs });
  await up.peers.close();
  await settled(() => live.peers.list().length === 0, 'the link gone');
  const made = [];
  for (let i = 0; i < count; i++) {
    const found = r.share();
    assert.equal((await r.send(found)).ok, true);
    made.push(found.header.toString('hex'));
  }
  await stop(live);
  return made;
}

async function nodeLevelWith(clock, up) {
  const next = await peerNode(clock);
  const r = next.node.syncChain(up.node.headers(1, up.node.height), (h) => up.node.serve(h));
  assert.equal(r.ok, true, r.reason);
  return next;
}

test('the kept file holds the shares in an order drawn anew, not the order they were taken in', async () => {
  // (Twelve shares: the order taken is one of 479,001,600.)
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  const made = await keptAlone(clock, up, dir, 12);
  const was = readKeptShares(dir);
  assert.equal(was.fault, null);
  const kept = was.shares.map(hexOf);
  assert.deepEqual([...kept].sort(), [...made].sort());
  assert.notDeepEqual(kept, made);
});

test('kept shares are told at the next start no faster than a node reads, and a miner is served meanwhile', { timeout: 180_000 }, async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  const made = await keptAlone(clock, up, dir, 36);
  const next = await nodeLevelWith(clock, up);
  const at = {};
  const log = { push: (l) => { at[l.event] ??= Date.now(); } };
  const again = await poolBehind(next, clock, dir, { log, wait: false });
  const pace = again.peers.heldPace();
  assert.ok(made.length > pace.first + 2, 'more kept than go at once');
  await settled(() => again.ready(), 'pool behind its node');
  const from = Date.now();
  // A miner logs in and has a share taken while the kept ones are still being gone through.
  const r = await rig(again, { name: 'rig-meanwhile', socks, dirs });
  const found = r.share();
  assert.equal((await r.send(found)).ok, true);
  assert.equal(at.kept_shares_taken, undefined, 'served before the take-up was over');
  await settled(() => at.kept_shares_taken !== undefined, 'the kept shares gone through', 120_000);
  const least = (made.length - pace.first - 1) * pace.everyMs;
  assert.ok(at.kept_shares_taken - from >= least - 200, `over in ${at.kept_shares_taken - from} ms, a node reads them in ${least} ms at the least`);
  await settled(() => next.node.shares.held.size === made.length + 1, 'every one in the open at the node above', 60_000);
  assert.deepEqual(next.faults(), []);
});

test('a kept share the node gave no verdict on is tried again, and is in the file of a pool stopped before that', async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  const made = await keptAlone(clock, up, dir, 5);
  const next = await nodeLevelWith(clock, up);
  const log = [];
  const again = await poolBehind(next, clock, dir, { log, wait: false });
  // The pool's own hash fails for one share, for as long as `failing` holds.
  const open = again.peers.openShare.bind(again.peers);
  let failing = true;
  let asked = 0;
  const one = made[2];
  again.peers.openShare = (share) => {
    if (failing && hexOf(share) === one) {
      asked += 1;
      return { ok: false, reason: 'pow_error' };
    }
    return open(share);
  };
  await settled(() => again.node.shares.held.size === 4 && asked >= 1, 'the four others taken up');
  await stop(again);
  const was = readKeptShares(dir);
  assert.equal(was.fault, null);
  assert.ok(was.shares.map(hexOf).includes(one), 'the one with no verdict is kept');
  assert.equal(was.shares.length, 5);

  const log2 = [];
  const third = await poolBehind(next, clock, dir, { log: log2, wait: false });
  const open3 = third.peers.openShare.bind(third.peers);
  let fails = 2;
  third.peers.openShare = (share) => {
    if (hexOf(share) === one && fails > 0) {
      fails -= 1;
      return { ok: false, reason: 'node_halted' };
    }
    return open3(share);
  };
  await settled(() => log2.some((l) => l.event === 'kept_shares_taken'), 'the kept shares gone through', 60_000);
  assert.equal(fails, 0);
  assert.equal(third.node.shares.held.size, 5);
  await settled(() => next.node.shares.held.size === 5, 'all five in the open at the node above');
  assert.deepEqual(headers(next.node), [...made].sort());
  await settled(() => !existsSync(join(dir, KEPT_SHARES_FILE)), 'the file gone once all are taken up');
});

test('a stop that runs out of time keeps first the shares no node was sent, and says how many could not be kept where there is no folder', { timeout: 180_000 }, async () => {
  const clock = newClock();
  // (The node above reads two stems: the others are held by the pool alone until its stop, which
  // tells so many at once and has no time for the rest.)
  const up = await nodeAbove(clock);
  const dir = folder();
  const log = [];
  const live = await poolBehind(up, clock, dir, { log, more: { stopHeldMs: 150 } });
  const pace = live.peers.heldPace();
  const made = await taken(live, pace.first + 8);
  await stop(live);
  const held = log.find((l) => l.event === 'held_at_stop');
  assert.ok(held !== undefined && held.unsent >= 1, JSON.stringify(held));
  const kept = readKeptShares(dir).shares.map(hexOf);
  assert.deepEqual([...kept].sort(), made);
  await new Promise((r) => setTimeout(r, 1_500));
  const lacks = made.filter((h) => !headers(up.node).includes(h));
  assert.ok(lacks.length >= 1, 'the node above was not sent every one');
  for (const h of lacks) assert.ok(kept.indexOf(h) < held.unsent, 'what no node has is first in the file');

  // The same stop with no folder: every share the pool held is counted as not kept.
  const clock2 = newClock();
  const up2 = await peerNode(clock2);
  for (let i = 0; i < 3; i++) up2.mine();
  const log2 = [];
  const bare = await poolBehind(up2, clock2, null, { log: log2 });
  await taken(bare, 4);
  await stop(bare);
  assert.deepEqual(log2.filter((l) => l.event === 'shares_unkept'), [{ event: 'shares_unkept', count: 4 }]);
});

// (A skeptic's find, A2-1: the take-up read a throw of the node's own as a verdict on the share:
// the share left the list and the file went, as if it had been one that is stale.)
test('a kept share whose opening throws at the take-up is tried again: a fault of the node is no verdict on the share', { timeout: 120_000 }, async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  const made = await keptAlone(clock, up, dir, 5);
  const next = await nodeLevelWith(clock, up);
  const log = [];
  const again = await poolBehind(next, clock, dir, { log, wait: false });
  const open = again.peers.openShare.bind(again.peers);
  const one = made[2];
  let throws = 2;
  again.peers.openShare = (share) => {
    if (hexOf(share) === one && throws > 0) {
      throws -= 1;
      throw new Error('the disk');
    }
    return open(share);
  };
  await settled(() => log.some((l) => l.event === 'kept_shares_taken'), 'the kept shares gone through', 60_000);
  assert.equal(throws, 0, 'the share that threw was asked again until the node took it');
  assert.deepEqual(log.filter((l) => l.event === 'kept_shares_taken'), [{ event: 'kept_shares_taken', kept: 5, taken: 5 }]);
  assert.equal(again.node.shares.held.size, 5);
  await settled(() => next.node.shares.held.size === 5, 'all five in the open at the node above');
  assert.deepEqual(headers(next.node), [...made].sort());
  await settled(() => !existsSync(join(dir, KEPT_SHARES_FILE)), 'the file gone once all are taken up');
});

test('a kept share whose opening throws is in the file of a pool stopped before the node takes it', async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  const made = await keptAlone(clock, up, dir, 5);
  const next = await nodeLevelWith(clock, up);
  const again = await poolBehind(next, clock, dir, { wait: false });
  const open = again.peers.openShare.bind(again.peers);
  const one = made[2];
  let asked = 0;
  again.peers.openShare = (share) => {
    if (hexOf(share) === one) {
      asked += 1;
      throw new Error('the disk');
    }
    return open(share);
  };
  await settled(() => again.node.shares.held.size === 4 && asked >= 1, 'the four others taken up');
  await stop(again);
  const was = readKeptShares(dir);
  assert.equal(was.fault, null);
  assert.ok(was.shares.map(hexOf).includes(one), 'the one whose opening threw is kept');
  assert.equal(was.shares.length, 5);
});

test('a kept share whose opening throws at every try is left once its time is over, and the others are taken up', { timeout: 120_000 }, async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  const made = await keptAlone(clock, up, dir, 5);
  const next = await nodeLevelWith(clock, up);
  const log = [];
  const again = await poolBehind(next, clock, dir, { log, wait: false, more: { keptFaultMs: 5_000 } });
  const open = again.peers.openShare.bind(again.peers);
  const one = made[2];
  const threw = [];
  again.peers.openShare = (share) => {
    if (hexOf(share) === one) {
      threw.push(performance.now());
      throw new Error('the disk');
    }
    return open(share);
  };
  await settled(() => log.some((l) => l.event === 'kept_shares_taken'), 'the kept shares gone through', 60_000);
  // (Tried again after 2 s, then after 4 s more: the first try past the five seconds is the last.)
  assert.ok(threw.length >= 2, 'asked again');
  const last = threw.length - 1;
  assert.ok(threw[last] - threw[0] >= 5_000, `the last try is past the time (${Math.round(threw[last] - threw[0])} ms)`);
  assert.ok(threw[last - 1] - threw[0] < 5_000, 'and the one before it was within it: the share is left at the first try past its time');
  assert.deepEqual(log.filter((l) => l.event === 'kept_shares_taken'), [{ event: 'kept_shares_taken', kept: 5, taken: 4 }]);
  assert.equal(again.node.shares.held.size, 4);
  await settled(() => !existsSync(join(dir, KEPT_SHARES_FILE)), 'the file gone once the list is through');
});

test('a link that goes again and again does not cut short the time a throwing share is tried', { timeout: 120_000 }, async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  const made = await keptAlone(clock, up, dir, 5);
  const next = await nodeLevelWith(clock, up);
  const log = [];
  const again = await poolBehind(next, clock, dir, { log, wait: false, more: { keptFaultMs: 5_000, keptDropMs: 4_000 } });
  const open = again.peers.openShare.bind(again.peers);
  const one = made[2];
  const threw = [];
  again.peers.openShare = (share) => {
    if (hexOf(share) === one) {
      threw.push(performance.now());
      throw new Error('the disk');
    }
    return open(share);
  };
  await settled(() => again.node.shares.held.size === 4 && threw.length >= 1, 'the four others taken up');
  // Each loss of the link sends the pool through its list at once, and the throwing share
  // with it: a try before its wait is over.
  // (A skeptic's find, C4-1: a cut in the middle of a pass brings no early try, and with no
  // early try this case could pass on a pool that counts tries. So each cut waits until the
  // pass of the last try is over, the others follow that try at once, and the tries are read
  // below: each cut brought one before the share's wait was over.)
  // (A skeptic's find, C5-1: three cuts were too few. A pool that counts, at each try, the
  // whole time since the first throw and not the time since the try before had not yet
  // reached the share's time after three early tries, and the case passed. After six it has:
  // it leaves the share within about three seconds, and the time read below says so.)
  const { KEPT_LATER_MS } = await import('../src/shear_boot.js');
  for (let i = 0; i < 6; i++) {
    const before = threw.length;
    await new Promise((over) => setTimeout(over, 250));
    for (const p of next.peers.list()) next.peers.disconnect(p.key);
    // (Or left already, by a pool that counted these tries: the time below then says so.)
    await settled(() => next.peers.list().length > 0 && (threw.length > before || log.some((l) => l.event === 'kept_shares_taken')), 'the link back and the share tried again', 30_000);
  }
  await settled(() => log.some((l) => l.event === 'kept_shares_taken'), 'the kept shares gone through', 60_000);
  const tried = threw[threw.length - 1] - threw[0];
  assert.ok(tried >= 5_000, `tried for ${Math.round(tried)} ms of 5000 (${threw.length} tries)`);
  const gaps = threw.slice(1).map((at, i) => Math.round(at - threw[i]));
  const early = gaps.filter((gap) => gap < KEPT_LATER_MS).length;
  // (Four of the six: a cut may fall where a machine that stood still for a moment brings its try late.)
  assert.ok(early >= 4, `the cuts brought tries before the wait was over (${early} of 6; the tries came ${gaps.join(', ')} ms apart)`);
  assert.deepEqual(log.filter((l) => l.event === 'kept_shares_taken'), [{ event: 'kept_shares_taken', kept: 5, taken: 4 }]);
  assert.equal(again.node.shares.held.size, 4);
});

// (A skeptic's find, A4-1: the time ran from the first throw the share ever had. A node that
// threw once, then answered with no verdict for longer than the time, then threw once more had
// its share left at that throw: one throw, not a time of throws.)
test('the time a throwing share is tried runs from the first of the throws that follow one another, not from a throw before an answer', { timeout: 120_000 }, async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  const made = await keptAlone(clock, up, dir, 5);
  const next = await nodeLevelWith(clock, up);
  const again = await poolBehind(next, clock, dir, { wait: false, more: { keptFaultMs: 1_000 } });
  const open = again.peers.openShare.bind(again.peers);
  const one = made[2];
  const asked = [];
  again.peers.openShare = (share) => {
    if (hexOf(share) !== one) return open(share);
    asked.push(performance.now());
    // A throw, then an answer that is no verdict, then a throw: the second try comes two
    // seconds after the first, so the third is past the one second from the first throw.
    if (asked.length === 2) return { ok: false, reason: 'node_halted' };
    throw new Error('the disk');
  };
  await settled(() => again.node.shares.held.size === 4 && asked.length >= 3, 'the four others taken up and the one asked three times', 60_000);
  assert.ok(asked[2] - asked[0] >= 1_000, `the third try is past the time from the first throw (${Math.round(asked[2] - asked[0])} ms)`);
  await stop(again);
  const was = readKeptShares(dir);
  assert.equal(was.fault, null);
  assert.ok(was.shares.map(hexOf).includes(one), 'the share is still kept: its second throw is the first of a new run of throws');
  assert.equal(was.shares.length, 5);
});

// (The lanes' find, round 21: the time also ran while nothing was tried. A throw on each side
// of a link that was away for longer than the time left the share at its second try.)
// (An outside look's find, G15-2, and the lanes' of round 28: one time setting holds one side
// only. With a time of 20 000 ms two gaps of ten seconds each end it: a count of less than ten
// for a gap is red. With 20 400 ms they do not, and two gaps of 10.2 s or more would: a count
// of more than ten is red.)
for (const [time, says] of [[20_000, 'no less'], [20_400, 'no more']]) test(`the time a throwing share is tried does not run while the link is away and nothing is tried: of such a gap ten seconds count, ${says}`, { timeout: 180_000 }, async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  const made = await keptAlone(clock, up, dir, 5);
  const next = await nodeLevelWith(clock, up);
  const log = [];
  const again = await poolBehind(next, clock, dir, { log, wait: false, more: { keptFaultMs: time } });
  const open = again.peers.openShare.bind(again.peers);
  const one = made[2];
  const asked = [];
  again.peers.openShare = (share) => {
    if (hexOf(share) !== one) return open(share);
    asked.push(performance.now());
    throw new Error('the disk');
  };
  await settled(() => again.node.shares.held.size === 4 && asked.length >= 1, 'the four others taken up and the one tried');
  // The link goes and stays away for longer than the share's whole time: the pool is not
  // level, and tries nothing. Twice.
  const dial = again.peers.connect;
  const away = async () => {
    again.peers.connect = () => Promise.resolve(null);
    for (const p of next.peers.list()) next.peers.disconnect(p.key);
    await settled(() => again.peers.list().length === 0, 'the link gone');
    const before = asked.length;
    await new Promise((over) => setTimeout(over, 21_000));
    assert.equal(asked.length, before, 'nothing was tried while the link was away');
    again.peers.connect = dial;
    await settled(() => asked.length > before, 'the link back and the share tried again', 30_000);
    assert.ok(asked[before] - asked[before - 1] >= time, `the two tries are further apart than the share's time (${Math.round(asked[before] - asked[before - 1])} ms)`);
  };
  await away();
  // (A share that is left is said so in the pool's next turn: wait for that.)
  await new Promise((over) => setTimeout(over, 500));
  // (Ten seconds of its time are counted: it is in the list still.)
  assert.deepEqual(log.filter((l) => l.event === 'kept_shares_taken'), [], 'the share is not left at the try after the first gap');
  await away();
  if (time === 20_000) {
    // Ten more: its time is over, and the try after the second gap leaves it.
    // (At that very try: a pool that counted less than ten seconds of a gap would try it again.)
    await settled(() => log.some((l) => l.event === 'kept_shares_taken'), 'the list through at the try after the second gap', 3_000);
  } else {
    await new Promise((over) => setTimeout(over, 500));
    // Ten more, and no more than ten: twenty seconds of its 20.4 are counted, and it is in the list still.
    assert.deepEqual(log.filter((l) => l.event === 'kept_shares_taken'), [], 'the share is not left at the try after the second gap: ten seconds of a gap count, no more');
    // Its next try, some seconds later with the link there, ends its time.
    await settled(() => log.some((l) => l.event === 'kept_shares_taken'), 'the list through at the next try after the second gap', 15_000);
  }
  assert.deepEqual(log.filter((l) => l.event === 'kept_shares_taken'), [{ event: 'kept_shares_taken', kept: 5, taken: 4 }]);
});

test('a thing that is no plain file in the kept file\'s place stops no start', async () => {
  const { mkdirSync } = await import('node:fs');
  const dir = folder();
  mkdirSync(join(dir, KEPT_SHARES_FILE));
  const was = readKeptShares(dir);
  assert.deepEqual(was, { shares: [], fault: 'form' });
});

test('a stop whose telling fails has kept every share all the same, and says so', async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  const log = [];
  const live = await poolBehind(up, clock, dir, { log });
  const made = await taken(live, 6);
  const close = live.peers.close.bind(live.peers);
  live.peers.close = async () => {
    await close();
    throw new Error('the link layer');
  };
  await stop(live);
  assert.deepEqual(log.filter((l) => l.event === 'shares_kept'), [{ event: 'shares_kept', count: made.length }]);
  assert.deepEqual(readKeptShares(dir).shares.map(hexOf).sort(), made);
});

// (A skeptic's find, A2-2: such a stop said `shares_unkept` and then ended as a clean one.)
test('a stop that cannot write the kept file to its folder says so and ends as a stop where a part failed', async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  const log = [];
  const live = await poolBehind(up, clock, dir, { log });
  const made = await taken(live, 6);
  // (The file is written beside its place first: a folder there cannot be written, whoever asks.)
  mkdirSync(join(dir, `${KEPT_SHARES_FILE}.part`));
  pools.splice(pools.indexOf(live), 1);
  await assert.rejects(live.close(), /shares_unkept/);
  const said = log.filter((l) => l.event === 'shares_unkept');
  assert.equal(said.length, 1, 'said once');
  assert.ok(said[0].count >= 1 && said[0].count <= made.length, `how many: ${said[0].count}`);
  assert.equal(log.filter((l) => l.event === 'shares_kept').length, 0);
  assert.equal(log.filter((l) => l.event === 'held_at_stop').length, 1, 'its node was told what it held');
  assert.equal(existsSync(join(dir, KEPT_SHARES_FILE)), false);
});

test('a pool with no folder for a kept file ends its stop as a clean one: it was to keep none', async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const log = [];
  const live = await poolBehind(up, clock, null, { log });
  await taken(live, 6);
  await stop(live);
  assert.equal(log.filter((l) => l.event === 'shares_unkept').length, 1, 'it says what it could not keep');
  assert.equal(log.filter((l) => l.event === 'shares_kept').length, 0);
});

test('a stop whose telling fails and whose folder cannot be written says so and ends as a stop where a part failed', async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  const log = [];
  const live = await poolBehind(up, clock, dir, { log });
  const made = await taken(live, 6);
  mkdirSync(join(dir, `${KEPT_SHARES_FILE}.part`));
  const close = live.peers.close.bind(live.peers);
  live.peers.close = async () => {
    await close();
    throw new Error('the link layer');
  };
  pools.splice(pools.indexOf(live), 1);
  await assert.rejects(live.close(), /shares_unkept/);
  assert.deepEqual(log.filter((l) => l.event === 'shares_unkept'), [{ event: 'shares_unkept', count: made.length }]);
  assert.equal(log.filter((l) => l.event === 'shares_kept').length, 0);
});

// (The lanes' find on that fix: a start that is refused closes what it had opened by the same
// stop. Its fault took the place of the refusal's own word, and the pool process, which exits 2
// on a refused setting and is then left stopped, would exit 1 and be started again for ever.)
// Each place a start can be refused at, once its kept shares are read: the fee, the folder of
// the counts, the miner port, the port of the stats.
const held = async () => {
  const { createServer } = await import('node:net');
  const srv = createServer();
  await new Promise((done) => srv.listen(0, '127.0.0.1', done));
  socks.push({ destroy: () => srv.close() });
  return srv.address().port;
};
const refusals = [
  ['a fee that cannot be opened', async () => ({ dir: folder(), fee: { tag: Buffer.alloc(7), feeBps: 100 } }), 'fee_refused', false],
  ['a folder for the counts that others can read', async () => {
    const open = folder();
    chmodSync(open, 0o755);
    return { statsDir: open };
  }, 'stats_folder', process.platform === 'win32'],
  ['a miner port that is held', async () => ({ port: await held() }), 'EADDRINUSE', false],
  ['a port for the stats that is held', async () => ({ stats: { host: '127.0.0.1', port: await held() } }), 'EADDRINUSE', false],
];
for (const [what, settings, code, skip] of refusals) {
  test(`a start refused for ${what} says its own reason, also where the shares it read cannot be written back`, { skip }, async () => {
    const clock = newClock();
    const up = await nodeAbove(clock);
    const dir = folder();
    const made = await keptAlone(clock, up, dir, 5);
    mkdirSync(join(dir, `${KEPT_SHARES_FILE}.part`));
    const { startShearPool } = await import('../src/shear_boot.js');
    const log = [];
    const more = await settings();
    await assert.rejects(
      startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port: up.port }, clock, keptDir: dir, log: (line) => log.push(line), redialMs: 300, ...more }),
      (e) => e.code === code || assert.fail(`ended with ${e.code ?? e.message}, not ${code}`),
    );
    assert.deepEqual(log.filter((l) => l.event === 'shares_unkept'), [{ event: 'shares_unkept', count: 5 }], 'and the log says what could not be written');
    // (The file it read is as it was: the next start has the shares.)
    assert.deepEqual(readKeptShares(dir).shares.map(hexOf).sort(), [...made].sort());
  });
}

test('a kept share whose opening throws is tried for as long as a share can count', async () => {
  const { KEPT_FAULT_MS } = await import('../src/shear_boot.js');
  // Eight blocks of ninety seconds: twelve minutes, as the README says.
  assert.equal(KEPT_FAULT_MS, 720_000);
});

// (A skeptic's find, A-2: the fee desk and the supply thread were closed before the first
// write of the kept file; a fault of either ended the stop with nothing kept and no node told.)
for (const part of ['desk', 'supply']) {
  test(`a stop whose ${part} fails to close has kept every share and told its node all the same, and ends with that fault`, async () => {
    const clock = newClock();
    const up = await nodeAbove(clock);
    const dir = folder();
    const log = [];
    // (The supply thread runs only in a pool that serves its stats.)
    const live = await poolBehind(up, clock, dir, { log, more: { stats: { host: '127.0.0.1', port: 0 } } });
    const made = await taken(live, 6);
    assert.ok(live[part] !== null && typeof live[part].close === 'function', `the pool has a ${part}`);
    // It closes as it does, and then says it failed.
    const close = live[part].close.bind(live[part]);
    live[part].close =
      part === 'supply'
        ? async () => {
            await close();
            throw new Error(`the ${part}`);
          }
        : () => {
            close();
            throw new Error(`the ${part}`);
          };
    pools.splice(pools.indexOf(live), 1);
    await assert.rejects(live.close(), new RegExp(`the ${part}`));
    assert.equal(log.filter((l) => l.event === 'held_at_stop').length, 1, 'its node was told what it held');
    const kept = existsSync(join(dir, KEPT_SHARES_FILE)) ? readKeptShares(dir).shares.map(hexOf) : [];
    const above = headers(up.node);
    for (const h of made) assert.ok(kept.includes(h) || above.includes(h), 'every share is in the kept file or with the node above');
  });
}

test('a kept share with no verdict is tried until it has one, however long: a clock that is behind is no verdict', { timeout: 120_000 }, async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  const made = await keptAlone(clock, up, dir, 3);
  const next = await nodeLevelWith(clock, up);
  const log = [];
  const again = await poolBehind(next, clock, dir, { log, wait: false });
  const open = again.peers.openShare.bind(again.peers);
  const heals = Date.now() + 13_000;
  const one = made[1];
  again.peers.openShare = (share) => (hexOf(share) === one && Date.now() < heals ? { ok: false, reason: 'share_time_ahead' } : open(share));
  await settled(() => again.node.shares.held.size === 2, 'the two others taken up');
  await new Promise((r) => setTimeout(r, 11_000));
  assert.deepEqual(log.filter((l) => l.event === 'kept_shares_taken'), [], 'not over while one has no verdict');
  assert.equal(readKeptShares(dir).shares.length, 3, 'and the file is there');
  await settled(() => log.some((l) => l.event === 'kept_shares_taken'), 'the kept shares gone through', 60_000);
  assert.deepEqual(log.filter((l) => l.event === 'kept_shares_taken'), [{ event: 'kept_shares_taken', kept: 3, taken: 3 }]);
  await settled(() => next.node.shares.held.size === 3, 'all three in the open at the node above');
});

test('a link that goes during the take-up: the node above is told again of the shares opened before, and the file stays until then', { timeout: 120_000 }, async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  const made = await keptAlone(clock, up, dir, 6);
  const next = await nodeLevelWith(clock, up);
  const again = await poolBehind(next, clock, dir, { wait: false, more: { keptDropMs: 4_000 } });
  // All six are in the pool's own share pool at once; the node above is told of each only after
  // a wait of its own, and the link is cut before that.
  await settled(() => again.node.shares.held.size === 6, 'all six taken up by the pool');
  const had = next.node.shares.held.size;
  for (const p of next.peers.list()) next.peers.disconnect(p.key);
  assert.ok(had < 6, 'the node above had not read them all');
  await settled(() => next.node.shares.held.size === 6, 'all six in the open at the node above after the link is back', 60_000);
  assert.deepEqual(headers(next.node), [...made].sort());
  await settled(() => !existsSync(join(dir, KEPT_SHARES_FILE)), 'the file gone once they are told');
  assert.deepEqual(next.faults(), []);
});

test('a kept file that cannot be opened is set aside whole, not removed', async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  await keptAlone(clock, up, dir, 3);
  const file = join(dir, KEPT_SHARES_FILE);
  const bytes = readFileSync(file);
  const was = readKeptShares(dir, { read: () => { throw Object.assign(new Error('EACCES'), { code: 'EACCES' }); } });
  assert.deepEqual(was, { shares: [], fault: 'unread' });
  assert.equal(existsSync(file), false);
  assert.deepEqual(readFileSync(`${file}.unread`), bytes);
  // (An outside look's find, G16-2: a pool stopped with nothing held removes its kept file.
  // The file set aside is the only copy of these shares, and stays.)
  const { dropKeptShares } = await import('../src/shear_kept.js');
  dropKeptShares(dir);
  assert.deepEqual(readFileSync(`${file}.unread`), bytes, 'the file set aside is left when the kept file is removed');
  // (A later start that can open it reads it: the test of the file set aside, below.)
});

test('more shares than a kept file holds: the first of the list are kept, where a stop puts what no node was sent', async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  await keptAlone(clock, up, dir, 2);
  const [a, b] = readKeptShares(dir).shares;
  const list = [a, ...Array.from({ length: KEPT_SHARES_MAX }, () => b)];
  assert.equal(keepShares(dir, list), KEPT_SHARES_MAX);
  const kept = readKeptShares(dir).shares;
  assert.equal(kept.length, KEPT_SHARES_MAX);
  assert.equal(hexOf(kept[0]), hexOf(a));
});

test('a kept file set aside is read at a later start, with what that start finds kept, and no file is moved by hand', async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  await keptAlone(clock, up, dir, 5);
  const file = join(dir, KEPT_SHARES_FILE);
  const five = readKeptShares(dir).shares;
  // Three of them in a file that could not be opened at a start, and so set aside; two kept by the stop after.
  keepShares(dir, five.slice(0, 3));
  assert.equal(readKeptShares(dir, { read: () => { throw Object.assign(new Error('EACCES'), { code: 'EACCES' }); } }).fault, 'unread');
  keepShares(dir, five.slice(3));
  // Still not to be opened: left, and the two are read.
  const still = readKeptShares(dir, { read: (f) => { if (f.endsWith('.unread')) throw Object.assign(new Error('EACCES'), { code: 'EACCES' }); return readFileSync(f); } });
  assert.equal(still.shares.length, 2);
  assert.equal(still.aside, 'left');
  assert.equal(existsSync(`${file}.unread`), true);
  // Its rights put right: all five, in the kept file, and the file set aside is gone.
  const was = readKeptShares(dir);
  assert.equal(was.fault, null);
  assert.equal(was.aside, 'taken');
  assert.deepEqual(was.shares.map(hexOf).sort(), five.map(hexOf).sort());
  assert.equal(existsSync(`${file}.unread`), false);
  assert.deepEqual(readKeptShares(dir).shares.map(hexOf).sort(), five.map(hexOf).sort());
});

test('a pool started beside a kept file set aside takes its shares up, tells its node of them, and says so; one that holds no share is removed', async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  const made = await keptAlone(clock, up, dir, 4);
  const file = join(dir, KEPT_SHARES_FILE);
  // The whole file set aside, as a start that could not open it leaves it.
  assert.equal(readKeptShares(dir, { read: () => { throw Object.assign(new Error('EACCES'), { code: 'EACCES' }); } }).fault, 'unread');
  assert.equal(existsSync(file), false);
  const next = await nodeLevelWith(clock, up);
  const log = [];
  await poolBehind(next, clock, dir, { log });
  await settled(() => next.node.shares.held.size === 4, 'all four in the open at the node above');
  assert.deepEqual(headers(next.node), [...made].sort());
  assert.deepEqual(log.filter((l) => l.event === 'kept_shares_aside'), [{ event: 'kept_shares_aside', state: 'taken' }]);
  assert.deepEqual(log.filter((l) => l.event === 'kept_shares_taken'), [{ event: 'kept_shares_taken', kept: 4, taken: 4 }]);
  assert.equal(existsSync(`${file}.unread`), false);

  // One that is no list of shares: removed, and said.
  const dir2 = folder();
  writeFileSync(`${join(dir2, KEPT_SHARES_FILE)}.unread`, Buffer.from('not shares'));
  assert.deepEqual(readKeptShares(dir2), { shares: [], fault: null, aside: 'removed' });
  assert.equal(existsSync(`${join(dir2, KEPT_SHARES_FILE)}.unread`), false);
  assert.deepEqual(readKeptShares(dir2), { shares: [], fault: null });
});

test('a thing in the set-aside place that cannot be removed is said left, not removed', () => {
  // A folder stands where the file set aside would be (rmSync without `recursive` refuses a
  // folder): it holds no share, it cannot be removed, and the start must not say it is gone.
  const dir = folder();
  const aside = `${join(dir, KEPT_SHARES_FILE)}.unread`;
  mkdirSync(aside);
  writeFileSync(join(aside, 'x'), 'x');
  const got = readKeptShares(dir);
  assert.equal(got.aside, 'left');
  assert.deepEqual(got.shares, []);
  assert.ok(existsSync(aside), 'and it is still there');
});

// The ways of a kept share that had no test of their own (the lanes' walk of round 21).

test('a link that goes in the wait before the file is removed: the wait begins anew, the file stays past the first, and the line is said once', { timeout: 120_000 }, async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  const made = await keptAlone(clock, up, dir, 6);
  const next = await nodeLevelWith(clock, up);
  const log = [];
  const again = await poolBehind(next, clock, dir, { log, wait: false, more: { keptDropMs: 6_000 } });
  await settled(() => log.some((l) => l.event === 'kept_shares_taken'), 'the kept shares gone through');
  const through = performance.now();
  assert.equal(existsSync(join(dir, KEPT_SHARES_FILE)), true, 'the file is there when the line is said: its wait begins then');
  // Half the wait is over when the link goes.
  await new Promise((over) => setTimeout(over, 3_000));
  for (const p of next.peers.list()) next.peers.disconnect(p.key);
  await settled(() => again.peers.list().length > 0, 'the link back');
  // Past the end of the first wait, and before the end of the one begun after the second telling.
  await new Promise((over) => setTimeout(over, Math.max(0, 7_500 - (performance.now() - through))));
  assert.equal(existsSync(join(dir, KEPT_SHARES_FILE)), true, 'the file is still there after the first wait would have ended');
  await settled(() => !existsSync(join(dir, KEPT_SHARES_FILE)), 'the file gone once the second wait is over', 30_000);
  assert.deepEqual(log.filter((l) => l.event === 'kept_shares_taken'), [{ event: 'kept_shares_taken', kept: 6, taken: 6 }], 'said once, also after the second telling');
  await settled(() => next.node.shares.held.size === 6, 'all six in the open at the node above');
  assert.deepEqual(headers(next.node), [...made].sort());
});

// (The lanes' find, round 28: with no share in the open a lost link must do nothing. A pool
// that went through its list all the same said it had taken up none of none.)
test('a pool with nothing kept says nothing of kept shares when its link goes', { timeout: 60_000 }, async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const next = await nodeLevelWith(clock, up);
  const log = [];
  const again = await poolBehind(next, clock, folder(), { log });
  for (const p of next.peers.list()) next.peers.disconnect(p.key);
  await settled(() => again.peers.list().length > 0 && again.ready(), 'the link back');
  // (A pool that went through its list would do so a quarter of a second after the loss.)
  await new Promise((over) => setTimeout(over, 1_500));
  assert.deepEqual(log.filter((l) => String(l.event).startsWith('kept_')), []);
});

// (An outside look's find, G15-3: no case went red when the list of the shares to tell again
// and the telling itself were left in place after the file was gone.)
test('a lost link has each share in the open told again once, at each loss, and none once the file is gone', { timeout: 120_000 }, async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  await keptAlone(clock, up, dir, 5);
  const next = await nodeLevelWith(clock, up);
  const log = [];
  const again = await poolBehind(next, clock, dir, { log, wait: false, more: { keptDropMs: 5_000 } });
  await settled(() => log.some((l) => l.event === 'kept_shares_taken'), 'the kept shares gone through');
  const open = again.peers.openShare.bind(again.peers);
  let asked = 0;
  again.peers.openShare = (share) => {
    asked += 1;
    return open(share);
  };
  const cut = async () => {
    for (const p of next.peers.list()) next.peers.disconnect(p.key);
    await settled(() => again.peers.list().length > 0, 'the link back');
  };
  await cut();
  await settled(() => asked >= 5, 'the five told again after the first loss');
  await new Promise((over) => setTimeout(over, 1_000));
  assert.equal(asked, 5, 'each once');
  assert.equal(existsSync(join(dir, KEPT_SHARES_FILE)), true, 'the file is there still: its wait began anew');
  await cut();
  await settled(() => asked >= 10, 'the five told again after the second loss');
  await new Promise((over) => setTimeout(over, 1_000));
  assert.equal(asked, 10, 'each once more, not twice');
  await settled(() => !existsSync(join(dir, KEPT_SHARES_FILE)), 'the file gone once the wait is over', 30_000);
  await cut();
  await new Promise((over) => setTimeout(over, 1_500));
  assert.equal(asked, 10, 'no share is told again once the file is gone');
  assert.deepEqual(log.filter((l) => l.event === 'kept_shares_taken'), [{ event: 'kept_shares_taken', kept: 5, taken: 5 }]);
});

test('a stop whose second write fails keeps the file it wrote before the telling, and ends clean', async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  const log = [];
  const live = await poolBehind(up, clock, dir, { log });
  const made = await taken(live, 6);
  // The first write is done when the pool's node is asked to tell; from then no write works.
  // (The file is written beside its place first: a folder there cannot be written, whoever asks.)
  const close = live.peers.close.bind(live.peers);
  live.peers.close = (how) => {
    mkdirSync(join(dir, `${KEPT_SHARES_FILE}.part`));
    return close(how);
  };
  await stop(live);
  assert.deepEqual(log.filter((l) => l.event === 'shares_kept'), [{ event: 'shares_kept', count: 6 }]);
  assert.deepEqual(log.filter((l) => l.event === 'shares_unkept'), []);
  assert.deepEqual(readKeptShares(dir).shares.map(hexOf).sort(), made);
});

test('a pool stopped with nothing left to keep removes the kept file: its shares have their verdict', async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  const live = await poolBehind(up, clock, dir);
  await taken(live, 3);
  const old = [...live.peers.stem.values(), ...live.node.shares.all().map((wire) => ({ wire }))].map((s) => s.wire);
  assert.equal(old.length, 3);
  // The chain goes on past the reach of those three.
  for (let i = 0; i < 12; i++) up.mine();
  await settled(() => live.node.height === up.node.height && live.ready(), 'the pool on the new tip');
  await up.peers.close();
  await settled(() => live.peers.list().length === 0, 'the link gone');
  await stop(live);
  assert.equal(keepShares(dir, old), 3);

  const next = await nodeLevelWith(clock, up);
  const log = [];
  // (The file would stay a minute after the take-up: the stop comes before that.)
  const again = await poolBehind(next, clock, dir, { log, more: { keptDropMs: 60_000 } });
  await settled(() => log.some((l) => l.event === 'kept_shares_taken'), 'the kept shares gone through');
  assert.deepEqual(log.filter((l) => l.event === 'kept_shares_taken'), [{ event: 'kept_shares_taken', kept: 3, taken: 0 }]);
  assert.equal(existsSync(join(dir, KEPT_SHARES_FILE)), true, 'the file is there until its wait is over');
  await stop(again);
  assert.equal(existsSync(join(dir, KEPT_SHARES_FILE)), false, 'the stop removed it');
  assert.deepEqual(log.filter((l) => l.event === 'shares_kept' || l.event === 'shares_unkept'), []);
});

for (const [what, settings, code, skip] of refusals) {
  test(`a start refused for ${what} writes the shares it read back to a folder that can be written, and says how many`, { skip }, async () => {
    const clock = newClock();
    const up = await nodeAbove(clock);
    const dir = folder();
    const made = await keptAlone(clock, up, dir, 5);
    const { startShearPool } = await import('../src/shear_boot.js');
    const log = [];
    const more = await settings();
    await assert.rejects(
      startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port: up.port }, clock, keptDir: dir, log: (line) => log.push(line), redialMs: 300, ...more }),
      (e) => e.code === code || assert.fail(`ended with ${e.code ?? e.message}, not ${code}`),
    );
    assert.deepEqual(log.filter((l) => l.event === 'shares_kept'), [{ event: 'shares_kept', count: 5 }]);
    assert.deepEqual(log.filter((l) => l.event === 'shares_unkept'), []);
    assert.deepEqual(readKeptShares(dir).shares.map(hexOf).sort(), [...made].sort());
  });
}

test('a kept file set aside that is read while the kept file cannot be written: its shares are taken up all the same, and it is left', async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  await keptAlone(clock, up, dir, 5);
  const file = join(dir, KEPT_SHARES_FILE);
  const five = readKeptShares(dir).shares;
  keepShares(dir, five.slice(0, 3));
  assert.equal(readKeptShares(dir, { read: () => { throw Object.assign(new Error('EACCES'), { code: 'EACCES' }); } }).fault, 'unread');
  keepShares(dir, five.slice(3));
  // (The file is written beside its place first: a folder there cannot be written, whoever asks.)
  mkdirSync(`${file}.part`);
  writeFileSync(join(`${file}.part`, 'x'), 'x');
  const was = readKeptShares(dir);
  assert.equal(was.fault, null);
  assert.equal(was.aside, 'left');
  assert.deepEqual(was.shares.map(hexOf).sort(), five.map(hexOf).sort(), 'all five are taken up');
  assert.equal(existsSync(`${file}.unread`), true, 'the file set aside is still there');
});

test('a kept share with no verdict is tried again after two seconds more each time, and after ten at the most', { timeout: 120_000 }, async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  const made = await keptAlone(clock, up, dir, 3);
  const next = await nodeLevelWith(clock, up);
  const again = await poolBehind(next, clock, dir, { wait: false });
  const open = again.peers.openShare.bind(again.peers);
  const one = made[1];
  const asked = [];
  again.peers.openShare = (share) => {
    if (hexOf(share) !== one) return open(share);
    asked.push(performance.now());
    return { ok: false, reason: 'node_halted' };
  };
  // Tries at 0, 2, 6, 12, 20, 30 and 40 seconds: the last two waits are both of ten.
  await settled(() => asked.length >= 7, 'seven tries', 60_000);
  const gaps = asked.slice(1).map((at, i) => Math.round(at - asked[i]));
  // (Without the top the sixth wait would be of twelve seconds.)
  const near = (gap, ms) => gap >= ms - 200 && gap < ms + 1_800;
  for (const [i, ms] of [2_000, 4_000, 6_000, 8_000, 10_000, 10_000].entries()) assert.ok(near(gaps[i], ms), `wait ${i + 1} is of about ${ms} ms (the tries came ${gaps.join(', ')} ms apart)`);
});

test('a kept share the node refuses with a verdict is left at once, whatever the verdict, and the others are taken up', async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  const made = await keptAlone(clock, up, dir, 5);
  const next = await nodeLevelWith(clock, up);
  const log = [];
  const again = await poolBehind(next, clock, dir, { log, wait: false });
  const open = again.peers.openShare.bind(again.peers);
  // (In a block already, and one the node cannot read as a share: each is asked once.)
  const verdicts = new Map([[made[1], 'share_repeat'], [made[3], 'malformed:share']]);
  const asked = [];
  again.peers.openShare = (share) => {
    const reason = verdicts.get(hexOf(share));
    if (reason === undefined) return open(share);
    asked.push(reason);
    return { ok: false, reason };
  };
  await settled(() => log.some((l) => l.event === 'kept_shares_taken'), 'the kept shares gone through');
  assert.deepEqual(log.filter((l) => l.event === 'kept_shares_taken'), [{ event: 'kept_shares_taken', kept: 5, taken: 3 }]);
  assert.deepEqual([...asked].sort(), ['malformed:share', 'share_repeat'], 'each asked once');
  assert.equal(again.node.shares.held.size, 3);
  await settled(() => !existsSync(join(dir, KEPT_SHARES_FILE)), 'the file gone once the list is through');
});

test('a share told again after a lost link whose opening then throws stays among the shares in the open: the next lost link has it told again, and a stop keeps it', { timeout: 120_000 }, async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  const made = await keptAlone(clock, up, dir, 6);
  const next = await nodeLevelWith(clock, up);
  const log = [];
  const again = await poolBehind(next, clock, dir, { log, wait: false, more: { keptDropMs: 60_000, keptFaultMs: 1_000 } });
  await settled(() => log.some((l) => l.event === 'kept_shares_taken'), 'all six taken up');
  const open = again.peers.openShare.bind(again.peers);
  const one = made[2];
  let threw = 0;
  again.peers.openShare = (share) => {
    if (hexOf(share) !== one) return open(share);
    threw += 1;
    throw new Error('the disk');
  };
  for (const p of next.peers.list()) next.peers.disconnect(p.key);
  // Tried at the second telling, and once more past its second: left by the list, and still the pool's.
  await settled(() => threw >= 2, 'the share told again and thrown past its time', 30_000);
  await settled(() => again.peers.list().length > 0, 'the link back');
  await new Promise((over) => setTimeout(over, 300));
  // It is among the shares in the open still: a link lost once more has it told again with them.
  const before = threw;
  for (const p of next.peers.list()) next.peers.disconnect(p.key);
  await settled(() => threw > before, 'the share tried again at the next telling', 30_000);
  await stop(again);
  const was = readKeptShares(dir);
  assert.equal(was.fault, null);
  assert.deepEqual(was.shares.map(hexOf).sort(), [...made].sort(), 'all six, the one that threw among them, each once');
  assert.deepEqual(log.filter((l) => l.event === 'kept_shares_taken'), [{ event: 'kept_shares_taken', kept: 6, taken: 6 }]);
});

test('a pool stopped in the middle of a second telling keeps every share once', { timeout: 120_000 }, async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  const made = await keptAlone(clock, up, dir, 6);
  const next = await nodeLevelWith(clock, up);
  const log = [];
  const again = await poolBehind(next, clock, dir, { log, wait: false, more: { keptDropMs: 60_000 } });
  await settled(() => log.some((l) => l.event === 'kept_shares_taken'), 'all six taken up');
  // The link goes and does not come back: the six wait in the list to be told again, and are
  // in the pool's own open too.
  again.peers.connect = () => Promise.resolve(null);
  for (const p of next.peers.list()) next.peers.disconnect(p.key);
  await settled(() => again.peers.list().length === 0, 'the link gone');
  await stop(again);
  const was = readKeptShares(dir);
  assert.equal(was.fault, null);
  assert.deepEqual(was.shares.map(hexOf).sort(), [...made].sort(), 'six shares, none twice');
  assert.deepEqual(log.filter((l) => l.event === 'shares_kept'), [{ event: 'shares_kept', count: 6 }]);
});

test('after a lost link the shares are told again at the pace of a new link: the first of them at once', { timeout: 180_000 }, async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  await keptAlone(clock, up, dir, 36);
  const next = await nodeLevelWith(clock, up);
  const log = [];
  const again = await poolBehind(next, clock, dir, { log, wait: false, more: { keptDropMs: 60_000 } });
  const first = again.peers.heldPace().first;
  assert.ok(first >= 8 && first < 36, `a node reads ${first} at once, fewer than the 36 kept`);
  await settled(() => log.some((l) => l.event === 'kept_shares_taken'), 'all taken up', 120_000);
  const open = again.peers.openShare.bind(again.peers);
  const asked = [];
  again.peers.openShare = (share) => {
    asked.push(performance.now());
    return open(share);
  };
  for (const p of next.peers.list()) next.peers.disconnect(p.key);
  await settled(() => asked.length >= first, 'as many told again as a node reads at once', 60_000);
  // (At the pace it had reached, each would come most of a second after the one before.)
  const took = Math.round(asked[first - 1] - asked[0]);
  assert.ok(took < 3_000, `the first ${first} of the second telling came within ${took} ms`);
  // (An outside look's find, G16-1: at a second telling the node answers that it knows the
  // share, and that answer counts for the pace as any other. A pool that counted the shares
  // taken alone would tell all 36 at once, and a node drops what is past the unread it keeps.)
  const { everyMs } = again.peers.heldPace();
  await settled(() => asked.length >= 36, 'all 36 told again', 120_000);
  const whole = Math.round(asked[35] - asked[0]);
  const least = Math.floor((36 - first - 1) * everyMs);
  assert.ok(everyMs >= 100 && whole >= least, `the ${36 - first} past the first ${first} came one at a time: the whole second telling took ${whole} ms, ${least} ms at the least`);
});

// (The lanes' find, round 29: no case held the order of a second telling. Told the other way
// round, the shares no node has yet wait behind those the node above may have already, at
// the node's pace, and with a link that goes often they are never reached and go stale.)
test('a link that goes in the middle of the take-up: the shares not yet taken up come before those told again', { timeout: 180_000 }, async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  await keptAlone(clock, up, dir, 36);
  const next = await nodeLevelWith(clock, up);
  const again = await poolBehind(next, clock, dir, { wait: false, more: { keptDropMs: 60_000 } });
  const open = again.peers.openShare.bind(again.peers);
  const asked = [];
  again.peers.openShare = (share) => {
    asked.push(hexOf(share));
    return open(share);
  };
  const first = again.peers.heldPace().first;
  // Past what a node reads at once the pool goes one share at a time: the link is cut there.
  await settled(() => asked.length > first, 'more taken up than a node reads at once', 60_000);
  const before = new Set(asked);
  const from = asked.length;
  for (const p of next.peers.list()) next.peers.disconnect(p.key);
  assert.ok(before.size < 36, `some of the 36 were not yet taken up when the link went (${before.size} were)`);
  await settled(() => new Set(asked).size === 36 && asked.length >= from + 36 - before.size + 4, 'the rest taken up and a second telling begun', 120_000);
  const after = asked.slice(from);
  const told = after.findIndex((h) => before.has(h));
  assert.ok(told >= 36 - before.size, `the ${36 - before.size} not yet taken up came first (a share told again came as number ${told + 1} after the loss)`);
  assert.equal(after.slice(told).every((h) => before.has(h)), true, 'and none of them after a share told again');
});

test('the kept file holds no worker name, and the shares in the open are written in an order drawn anew too', async () => {
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 3; i++) up.mine();
  const dir = folder();
  const live = await poolBehind(up, clock, dir);
  const r = await rig(live, { name: 'rig-kept-name-7', socks, dirs });
  const made = [];
  for (let i = 0; i < 12; i++) {
    const found = r.share();
    assert.equal((await r.send(found)).ok, true);
    made.push(found.header.toString('hex'));
  }
  // (This node above reads every stem: all twelve are in the open by the stop.)
  await settled(() => live.node.shares.held.size === 12, 'all twelve in the open at the pool');
  await stop(live);
  const bytes = readFileSync(join(dir, KEPT_SHARES_FILE));
  assert.equal(bytes.includes(Buffer.from('rig-kept-name-7')), false, 'the name the rig logged in under is not in the file');
  const kept = readKeptShares(dir).shares.map(hexOf);
  assert.deepEqual([...kept].sort(), [...made].sort());
  assert.notDeepEqual(kept, made, 'not the order they were taken in');
  assert.notDeepEqual(kept, live.node.shares.all().map(hexOf), 'nor the order the pool\'s node holds them in');
});

test('shares kept before and not yet taken up are written back at a stop in an order drawn anew', async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  await keptAlone(clock, up, dir, 12);
  const was = readKeptShares(dir).shares.map(hexOf);
  // (The node above is gone: the pool is never level, and takes none of them up.)
  const again = await poolBehind(up, clock, dir, { wait: false });
  await new Promise((over) => setTimeout(over, 600));
  assert.equal(again.node.shares.held.size, 0);
  // (The file as the first write left it: read when the pool's node is asked to tell.)
  let first = null;
  const close = again.peers.close.bind(again.peers);
  again.peers.close = (how) => {
    first = readKeptShares(dir).shares.map(hexOf);
    return close(how);
  };
  await stop(again);
  const now = readKeptShares(dir).shares.map(hexOf);
  assert.deepEqual([...first].sort(), [...was].sort(), 'all twelve at the first write');
  assert.notDeepEqual(first, was, 'the first write: not the order they were read in');
  assert.deepEqual([...now].sort(), [...was].sort(), 'all twelve');
  assert.notDeepEqual(now, was, 'not the order they were read in');
});

// (An outside look's two finds, G14-2 and G14-4: ways with no test.)
test('a throwing share that a stop keeps has its whole time again at the next start', { timeout: 120_000 }, async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  const made = await keptAlone(clock, up, dir, 3);
  const next = await nodeLevelWith(clock, up);
  const one = made[1];
  // Twice: a pool that tries the share for two of its 3.9 seconds (tries at 0 and 2 s), and is
  // stopped. (A time carried over the stop would be four seconds at the second pool's second try.)
  for (const nth of ['first', 'second']) {
    const again = await poolBehind(next, clock, dir, { wait: false, more: { keptFaultMs: 3_900 } });
    const open = again.peers.openShare.bind(again.peers);
    let threw = 0;
    again.peers.openShare = (share) => {
      if (hexOf(share) !== one) return open(share);
      threw += 1;
      throw new Error('the disk');
    };
    await settled(() => threw >= 2, `tried twice by the ${nth} pool`, 30_000);
    await stop(again);
    assert.equal(threw, 2);
    assert.ok(readKeptShares(dir).shares.map(hexOf).includes(one), `the share is in the file the ${nth} pool's stop wrote`);
  }
});

test('of two shares whose opening throws, the one that had an answer in between has its time anew, and only the other is left', { timeout: 120_000 }, async () => {
  const clock = newClock();
  const up = await nodeAbove(clock);
  const dir = folder();
  const made = await keptAlone(clock, up, dir, 6);
  const next = await nodeLevelWith(clock, up);
  const again = await poolBehind(next, clock, dir, { wait: false, more: { keptFaultMs: 5_000 } });
  const open = again.peers.openShare.bind(again.peers);
  const [a, b] = [made[1], made[4]];
  const asked = { [a]: 0, [b]: 0 };
  again.peers.openShare = (share) => {
    const h = hexOf(share);
    if (h !== a && h !== b) return open(share);
    asked[h] += 1;
    // Tries at 0, 2 and 6 seconds. One throws at each; the other has an answer at its second.
    if (h === b && asked[h] === 2) return { ok: false, reason: 'node_halted' };
    throw new Error('the disk');
  };
  await settled(() => asked[a] >= 3 && asked[b] >= 3, 'each tried three times', 30_000);
  await new Promise((over) => setTimeout(over, 300));
  await stop(again);
  const kept = readKeptShares(dir).shares.map(hexOf);
  assert.equal(kept.includes(a), false, 'the one that threw at every try is left: its time was over at the third');
  assert.equal(kept.includes(b), true, 'the one with an answer in between is kept: its third try is the first of a new run');
  assert.equal(kept.length, 5);
});
