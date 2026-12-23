// What a node hashes of the headers a peer answers with (crypto/qr/peer.js #headersRead,
// #headersShow; crypto/qr/node.js stateHeaders, showWork). The work a run of headers states is
// summed first. The work of one that states enough is looked at
// from its heaviest header down, and the run is followed only when every header has shown its
// work. Which chain a node takes does not depend on the order.
import test from 'node:test';
import assert from 'node:assert/strict';

import { PEER, PEER_MSG as T, peerFrame, peerSay } from './qr/peer.js';
import { HASH_AHEAD_LATER, HASH_AHEAD_DROP } from './qr/ledger.js';
import { decodeHeader, headerId, pruneProofs } from './qr/block.js';
import { blockWork, meetsWork } from './qr/share_dag.js';
import { attackHeader, devNode, devShareHash } from './qr/dev_kit.js';
import { settled, same, newClock, closePeers, peerNode, join, rogue, mark, thrownOut, peerTime, readAll, timeUntil } from './qr_dev/peer_kit.js';

test.after(closePeers);

const hex = (b) => b.toString('hex');
const bitsOf = (header) => decodeHeader(header).bits;
const asks = (r) => r.asked(T.getHeaders).length;
const blockAsks = (r) => r.asked(T.getBlocks);
const syncs = (n) => n.events.filter((e) => e.type === 'sync').map((e) => [e.key, e.ok, e.reason]);
// A chain's block at this height, named as a tip; `more`: what the peer says otherwise.
const tipAt = (x, height = x.node.height, more = {}) => {
  const head = x.node.store.head(height);
  return { t: T.tip, tip: head.id, height, work: head.work, ...more };
};

// The stand-in hash, with a way to make hashes off the caller's thread, and a list of every
// header it hashed (`made`), in order. It keeps what it made, as the hash itself does, and lets
// go of what was made ahead and never asked for when it is told to. hold: what is made ahead
// waits until the test lets it go (`free`).
function countingHash(hold) {
  const log = { made: [], held: [] };
  const kept = new Set();
  const waiting = new Set();
  const make = (key) => {
    if (kept.has(key)) return;
    kept.add(key);
    log.made.push(key);
  };
  const shareHash = (header) => {
    if (Buffer.isBuffer(header)) {
      waiting.delete(hex(header));
      make(hex(header));
    }
    return devShareHash(header);
  };
  for (const name of Object.getOwnPropertySymbols(devShareHash)) Object.defineProperty(shareHash, name, { value: devShareHash[name] });
  Object.defineProperty(shareHash, HASH_AHEAD_LATER, {
    value: (headers) => {
      const finish = () => {
        for (const key of headers.map(hex)) {
          if (!kept.has(key)) waiting.add(key);
          make(key);
        }
        return headers.length;
      };
      const p = hold ? new Promise((done) => { log.held.push(() => done(finish())); }) : Promise.resolve().then(finish);
      p.stop = () => {};
      return p;
    },
  });
  Object.defineProperty(shareHash, HASH_AHEAD_DROP, {
    value: (headers) => {
      for (const key of headers.map(hex)) if (waiting.delete(key)) kept.delete(key);
    },
  });
  log.free = () => {
    for (const release of log.held.splice(0)) release();
  };
  return { shareHash, log };
}
// A node that counts its hashes, and does its work ahead or not.
async function taker(clock, { ahead = true, hold = false, limits = {}, checkpoint } = {}) {
  const { shareHash, log } = countingHash(hold);
  const n = await peerNode(clock, { limits: { requestMs: 60_000, ...limits }, node: { shareHash, ...(ahead ? { proofsAhead: async (items) => items.length } : {}), ...(checkpoint ? { checkpoint } : {}) } });
  return Object.assign(n, { log });
}
// How often this node hashed each of these headers.
const times = (n, headers) => headers.map((header) => n.log.made.filter((key) => key === hex(header)).length);

// A node on a chain of its own: these blocks, and then one for each of these gaps (ms).
async function chainOf(clock, first, gaps, limits = {}) {
  const x = await peerNode(clock, { limits });
  x.blocks = [];
  take(x, first);
  x.blocks.push(...first);
  for (const gapMs of gaps) x.blocks.push(x.mine({ gapMs }).block);
  return x;
}
function take(x, blocks) {
  for (const block of blocks) {
    const r = x.peers.acceptBlock(block);
    assert.equal(r.ok, true, r.reason);
  }
}
const steps = (count, gapMs = 90_000n) => new Array(count).fill(gapMs);
// Another branch of `count` blocks after the first five of these.
const branchOf = (clock, blocks, count, gapMs = 91_000n) => chainOf(clock, blocks.slice(0, 5), steps(count, gapMs));

// What an honest node with x's chain answers to this ask for headers.
function answerOf(x, { locator }, most) {
  const at = locator.filter(({ height, id }) => height === 0 || (height <= x.node.height && x.node.store.head(height).id.equals(id)));
  const fork = Math.max(...at.map(({ height }) => height));
  const to = Math.min(x.node.height, fork + most);
  return { t: T.headers, from: fork + 1, headers: fork < to ? x.node.headers(fork + 1, to) : [] };
}
// This rogue answers as an honest peer with x's chain, each time it is called, whatever it was
// asked for and has not answered. told: how many asks for headers the test answered itself.
function serving(x, r, { told = 0, most = 2000 } = {}) {
  const at = { headers: told, blocks: 0 };
  return () => {
    if (r.closed !== null) return;
    for (; at.headers < asks(r); at.headers++) r.send(answerOf(x, r.asked(T.getHeaders)[at.headers], most));
    for (; at.blocks < blockAsks(r).length; at.blocks++) {
      const { from, count } = blockAsks(r)[at.blocks];
      for (let height = from; height < from + count; height++) r.raw(peerFrame(peerSay.block(height, x.node.serve(height))));
    }
  };
}

test('an answer that states less work than its peer named is refused by what it states', async () => {
  const clock = newClock();
  const h = await chainOf(clock, [], steps(30));
  const low = await branchOf(clock, h.blocks, 20);
  assert.ok(low.node.work < h.node.work);
  for (const ahead of [true, false]) {
    const n = await taker(clock, { ahead });
    take(n, h.blocks);
    const before = mark(n);
    const hashed = n.log.made.length;
    const r = await rogue(n, { from: '127.0.101.1' });
    r.send(tipAt(low, low.node.height, { work: h.node.work + 1n }));
    await settled(() => asks(r) === 1, 'asked for headers');
    r.send({ t: T.headers, from: 6, headers: low.node.headers(6, 25) });
    await thrownOut(n, r, 'work_not_delivered', before);
    assert.deepEqual([n.log.made.length - hashed, blockAsks(r).length, n.peers.sync], [0, 0, null], ahead ? 'ahead' : 'by itself');
  }
});

test('the same over several full answers: the headers are counted as held, and no run is followed by them', async () => {
  const clock = newClock();
  const h = await chainOf(clock, [], steps(30));
  const low = await branchOf(clock, h.blocks, 20);
  for (const ahead of [true, false]) {
    const n = await taker(clock, { ahead, limits: { maxHeaders: 7 } });
    take(n, h.blocks);
    const before = mark(n);
    const hashed = n.log.made.length;
    const r = await rogue(n, { from: '127.0.102.1' });
    r.send(tipAt(low, low.node.height, { work: h.node.work + 1n }));
    await settled(() => asks(r) === 1, 'asked for headers');
    for (const [i, from] of [6, 13].entries()) {
      r.send({ t: T.headers, from, headers: low.node.headers(from, from + 6) });
      await settled(() => asks(r) === i + 2, 'asked for more');
      const [head] = [...n.peers.sync.heads.values()];
      assert.deepEqual([n.peers.syncHeld, head.run, head.done, n.peers.sync.phase], [(i + 1) * 7 * 128, null, false, 'headers']);
    }
    r.send({ t: T.headers, from: 20, headers: low.node.headers(20, 25) });
    await thrownOut(n, r, 'work_not_delivered', before);
    assert.deepEqual([n.log.made.length - hashed, blockAsks(r).length, n.peers.syncHeld], [0, 0, 0], ahead ? 'ahead' : 'by itself');
  }
});

test('of a run that states enough the work of the heaviest header is looked at first', async () => {
  const clock = newClock();
  // Sixteen blocks of uneven gaps: the eleventh is the heaviest.
  const x = await chainOf(clock, [], [...steps(10, 1_000n), 1_800_000n, ...steps(5)]);
  const real = x.node.headers(1, 16);
  assert.ok(real.every((header, i) => i === 10 || bitsOf(header) < bitsOf(real[10])));
  let bad = real[10];
  for (let nonce = 1n; meetsWork(devShareHash(bad), blockWork(bitsOf(bad))); nonce += 1n) bad = attackHeader(real[10], 'nonce', () => nonce);
  const headers = [...real.slice(0, 10), bad];
  for (const header of real.slice(11)) {
    const below = headerId(headers.at(-1));
    headers.push(attackHeader(header, 'prev', () => below));
  }
  for (const ahead of [true, false]) {
    const n = await taker(clock, { ahead });
    const before = mark(n);
    const r = await rogue(n, { from: '127.0.103.1' });
    r.send(tipAt(x));
    await settled(() => asks(r) === 1, 'asked for headers');
    r.send({ t: T.headers, from: 1, headers });
    await thrownOut(n, r, 'block_work', before);
    assert.deepEqual([n.log.made, blockAsks(r).length], [[hex(bad)], 0], ahead ? 'ahead' : 'by itself');
  }
});

test('honest chains are taken as ever, each header hashed once and the heaviest first: a heavier branch after a long split, a node far behind, and a first sync', async () => {
  const clock = newClock();
  const limits = { maxHeaders: 7 };
  const h = await chainOf(clock, [], steps(30));
  // (Blocks 80 seconds apart: each is a little heavier than the one before.)
  const y = await chainOf(clock, h.blocks.slice(0, 5), steps(40, 80_000n), limits);
  assert.ok(y.node.work > h.node.work);
  const all = y.node.headers(1, 45);
  assert.ok(all.slice(6).every((header, i) => bitsOf(header) > bitsOf(all[i + 5])));
  for (const ahead of [true, false]) {
    for (const [what, blocks] of [['after a split', h.blocks], ['far behind', h.blocks.slice(0, 5)], ['from nothing', []]]) {
      const n = await taker(clock, { ahead, limits });
      take(n, blocks);
      const before = n.log.made.length;
      await join(n, y);
      await settled(() => same(n, y), what);
      assert.deepEqual([n.faults(), y.faults(), syncs(n).map(([key, ok]) => [key, ok])], [[], [], [[y.key, true]]], what);
      assert.deepEqual(times(n, all), new Array(45).fill(1), what);
      assert.equal(n.log.made[before], hex(all.at(-1)), what);
      await n.peers.close();
    }
  }
});

test('a peer whose tip moves on while it is asked, or that names a little less work than it has, has its chain taken; one that names a little more is hung up on', async () => {
  const clock = newClock();
  for (const ahead of [true, false]) {
    const x = await chainOf(clock, [], steps(10));
    // Three more blocks come between the asking and the answer.
    const n = await taker(clock, { ahead });
    const r = await rogue(n, { from: '127.0.104.1' });
    r.send(tipAt(x));
    await settled(() => asks(r) === 1, 'asked for headers');
    for (let i = 0; i < 3; i++) x.mine();
    r.send(tipAt(x));
    const feed = serving(x, r);
    await settled(() => {
      feed();
      return same(n, x);
    }, 'all thirteen blocks');
    assert.deepEqual([n.faults(), r.closed, asks(r)], [[], null, 1]);

    const m = await taker(clock, { ahead });
    const under = await rogue(m, { from: '127.0.104.2' });
    under.send(tipAt(x, 13, { work: x.node.work - 1n }));
    const give = serving(x, under);
    await settled(() => {
      give();
      return same(m, x);
    }, 'the chain of the peer that named less');
    assert.deepEqual([m.faults(), under.closed], [[], null]);

    const o = await taker(clock, { ahead });
    const before = mark(o);
    const over = await rogue(o, { from: '127.0.104.3' });
    over.send(tipAt(x, 13, { work: x.node.work + 1n }));
    await settled(() => asks(over) === 1, 'asked for headers');
    over.send({ t: T.headers, from: 1, headers: x.node.headers(1, 13) });
    await thrownOut(o, over, 'work_not_delivered', before);
    assert.deepEqual([o.log.made, blockAsks(over).length], [[], 0]);
  }
});

test('no block is asked of a peer for headers that have not all shown their work, whatever other run is followed meanwhile', async () => {
  const clock = newClock();
  const x = await chainOf(clock, [], steps(12));
  const n = await taker(clock, { hold: true, limits: { syncGraceMs: 30 } });
  const short = await rogue(n, { from: '127.0.105.1' });
  const long = await rogue(n, { from: '127.0.106.1' });
  short.send(tipAt(x, 4));
  long.send(tipAt(x));
  await settled(() => asks(short) === 1 && asks(long) === 1, 'both asked for headers');
  short.send({ t: T.headers, from: 1, headers: x.node.headers(1, 4) });
  await settled(() => {
    n.log.free();
    return blockAsks(short).length === 1;
  }, 'the short run is followed');
  const { run } = n.peers.sync;
  long.send({ t: T.headers, from: 1, headers: x.node.headers(1, 12) });
  // The four it shares are hashed already; the next slices wait, one after another.
  for (const seen of [1, 2]) {
    await settled(() => n.log.held.length === 1, 'a slice handed over');
    const head = [...n.peers.sync.heads.values()].find((at) => at.claimed === x.node.work);
    assert.deepEqual([head.run, head.done, head.stated.length], [null, false, 12], `slice ${seen}`);
    assert.ok(n.peers.sync.run === run && run.length === 4, 'the short run is the one followed');
    assert.equal(blockAsks(long).length, 0);
    n.log.free();
  }
  await settled(() => {
    n.log.free();
    return blockAsks(long).length === 1;
  }, 'the long run is followed once all of it is shown');
  assert.equal(blockAsks(long)[0].from, 5);
  const feeds = [serving(x, short, { told: 1 }), serving(x, long, { told: 1 })];
  await settled(() => {
    n.log.free();
    for (const feed of feeds) feed();
    return same(n, x);
  }, 'the chain');
  assert.deepEqual([n.faults(), short.closed, long.closed], [[], null, null]);
});

test('headers that only state their work are no run a node takes: not to sync by, to work ahead for or to check on from', async () => {
  const clock = newClock();
  const x = await chainOf(clock, [], steps(6));
  const n = await taker(clock);
  const other = await taker(clock);
  const fetch = (height) => x.node.serve(height);
  const { ok, run: stated } = n.node.stateHeaders(x.node.headers(1, 6), 0);
  assert.deepEqual([ok, stated.length, stated.work, n.log.made], [true, 6, x.node.work, []]);
  const refused = () => {
    assert.equal(n.node.syncChain(stated, fetch).reason, 'malformed:sync');
    assert.equal(n.node.syncChain(stated, fetch, { take: 1 }).reason, 'malformed:sync');
    assert.equal(n.node.checkHeaders([], stated).ok, false);
  };
  refused();
  const ahead = n.node.workAhead(stated, 0, [x.node.serve(1)]);
  await ahead.ready;
  assert.deepEqual([ahead.made, n.log.made], [0, []]);
  // Another node's are none of this node's.
  assert.equal(other.node.showWork(stated, 1).ok, false);
  // Some of it shown is no more than none; and nothing is added to it from then on.
  assert.deepEqual(n.node.showWork(stated, 5), { ok: true, run: null });
  refused();
  assert.deepEqual(n.node.stateHeaders([], stated), { ok: false, reason: 'malformed:qr_node_stated', height: 0 });
  assert.deepEqual([n.node.height, n.node.bestWork], [0, 0n]);
  // All of it shown is a run as checkHeaders gives it, once.
  const { run } = n.node.showWork(stated, 5);
  const plain = other.node.checkHeaders(x.node.headers(1, 6), 0).run;
  assert.deepEqual([run.length, run.work, run.cum, run.tip], [plain.length, plain.work, plain.cum, plain.tip]);
  assert.equal(n.node.showWork(stated, 1).ok, false);
  assert.equal(n.node.syncChain(run, fetch).ok, true);
  assert.ok(same(n, x));
});

test('a node takes a chain that shows its work while another run is stated', async () => {
  const clock = newClock();
  const y = await chainOf(clock, [], steps(20));
  for (const ahead of [true, false]) {
    const n = await taker(clock, { ahead });
    // Forty headers a millisecond apart, each with the difficulty the rule gives after the one
    // before, and no work done.
    const [model] = y.node.headers(1, 1);
    const claims = [];
    let parent = n.node.genesis;
    let work = 0n;
    const broken = (header, field, value) => attackHeader(header, field, () => value);
    for (let i = 0; i < 40; i++) {
      const timeMs = parent.timeMs + 1n;
      const bits = n.node.dag.bitsRule(parent, timeMs);
      let header = broken(broken(broken(model, 'prev', parent.id), 'timeMs', timeMs), 'bits', bits);
      for (let nonce = 1n; meetsWork(devShareHash(header), blockWork(bits)); nonce += 1n) header = broken(header, 'nonce', nonce);
      claims.push(header);
      work += blockWork(bits);
      parent = { id: headerId(header), height: i + 1, bits, timeMs };
    }
    assert.ok(work > y.node.work);
    const liar = await rogue(n, { from: '127.0.107.1' });
    liar.send({ t: T.tip, tip: parent.id, height: 40, work });
    await settled(() => asks(liar) === 1, 'asked for headers');
    await join(n, y);
    liar.send({ t: T.headers, from: 1, headers: claims });
    await settled(() => same(n, y) && liar.closed !== null, 'the heavier chain');
    assert.deepEqual([n.faults(), blockAsks(liar).length], [['block_work'], 0]);
    assert.equal(times(n, claims).reduce((a, b) => a + b, 0), 1, 'refused at the first');
  }
});

test('what a sync holds stays within its bound: runs whose work is not shown make room for others', async () => {
  const clock = newClock();
  const h = await chainOf(clock, [], steps(30));
  const y = await chainOf(clock, h.blocks.slice(0, 5), steps(35), { maxHeaders: 10 });
  const low = await branchOf(clock, h.blocks, 60);
  const bound = 100 * 128;
  for (const ahead of [true, false]) {
    const n = await taker(clock, { ahead, limits: { maxHeaders: 10, syncBufferBytes: bound } });
    take(n, h.blocks);
    const hashed = n.log.made.length;
    // Two peers give forty headers each, are asked for more, and say nothing.
    const mute = [];
    for (let i = 0; i < 2; i++) {
      const r = await rogue(n, { from: `127.0.${108 + i}.1` });
      r.send(tipAt(low, low.node.height, { work: 2n * y.node.work }));
      for (let k = 0; k < 4; k++) {
        await settled(() => asks(r) === k + 1, 'asked for headers');
        r.send({ t: T.headers, from: 6 + 10 * k, headers: low.node.headers(6 + 10 * k, 15 + 10 * k) });
      }
      await settled(() => asks(r) === 5, 'asked for more');
      mute.push(r);
    }
    assert.deepEqual([n.peers.syncHeld, n.log.made.length - hashed], [80 * 128, 0]);
    // The honest chain's headers do not fit beside them.
    let most = 0;
    await join(n, y);
    await settled(() => {
      most = Math.max(most, n.peers.syncHeld);
      return same(n, y);
    }, 'the heavier chain');
    assert.ok(most <= bound, `${most} bytes held`);
    assert.deepEqual(syncs(n), [[mute[1].key.replace('127.0.0.1', '127.0.109.1'), false, 'sync_too_large'], [y.key, true, undefined]]);
    assert.deepEqual([n.faults(), mute.map((r) => r.closed)], [[], [null, null]]);
    assert.ok(times(n, low.node.headers(6, 65)).every((count) => count === 0));
    await n.peers.close();
  }
});

test('runs that state less than their peers named are refused, and the heavier chain is taken', async () => {
  const clock = newClock();
  const h = await chainOf(clock, [], steps(30));
  const lows = [];
  for (let i = 0; i < 10; i++) lows.push(await branchOf(clock, h.blocks, 12, 91_000n + BigInt(i) * 1_000n));
  assert.equal(new Set(lows.map((x) => hex(x.node.tip.id))).size, 10);
  for (const ahead of [true, false]) {
    const n = await taker(clock, { ahead });
    take(n, h.blocks);
    const before = mark(n);
    const hashed = n.log.made.length;
    const rs = [];
    for (let i = 0; i < lows.length; i++) rs.push(await rogue(n, { from: `127.0.${120 + i}.1` }));
    for (const [i, r] of rs.entries()) r.send(tipAt(lows[i], 17, { work: h.node.work + 1n }));
    const told = new Set();
    let heads = 0;
    let held = 0;
    await settled(() => {
      heads = Math.max(heads, n.peers.sync?.heads.size ?? 0);
      held = Math.max(held, n.peers.syncHeld);
      for (const [i, r] of rs.entries()) {
        if (told.has(r) || asks(r) === 0) continue;
        told.add(r);
        r.send({ t: T.headers, from: 6, headers: lows[i].node.headers(6, 17) });
      }
      return rs.every((r) => r.closed !== null);
    }, 'all hung up on');
    assert.deepEqual([n.faults(), n.log.made.length - hashed], [new Array(10).fill('work_not_delivered'), 0]);
    assert.ok(heads <= n.peers.limits.syncPeers && held <= n.peers.limits.syncPeers * 12 * 128, `${heads} asked at once, ${held} bytes`);
    assert.deepEqual(mark(n), before);
    const y = await chainOf(clock, h.blocks, steps(3));
    await join(n, y);
    await settled(() => same(n, y), 'the heavier chain');
    await n.peers.close();
  }
});

test('a run begins where it leaves the node\'s chain: an answer from further down is an extension, or a branch from its last common block', async () => {
  const clock = newClock();
  const x = await chainOf(clock, [], steps(9));
  const y = await chainOf(clock, x.blocks.slice(0, 4), steps(5, 10_000n));
  for (const ahead of [true, false]) {
    // In one answer, and in answers of two headers each.
    for (const maxHeaders of [2000, 2]) {
      for (const [to, from, fork] of [[x, 7, 6], [y, 5, 4]]) {
        const n = await taker(clock, { ahead, limits: { maxHeaders } });
        take(n, x.blocks.slice(0, 6));
        assert.ok(to.node.work > n.node.work);
        const r = await rogue(n, { from: '127.0.142.1' });
        r.send(tipAt(to));
        const upTo = (at) => Math.min(to.node.height, at + maxHeaders - 1);
        for (let at = 1, i = 1; at <= to.node.height; at += maxHeaders, i += 1) {
          await settled(() => asks(r) === i, 'asked for headers');
          r.send({ t: T.headers, from: at, headers: to.node.headers(at, upTo(at)) });
        }
        // (An answer that is full is followed by an ask for more.)
        let told = Math.ceil(to.node.height / maxHeaders);
        await settled(() => {
          if (asks(r) > told) {
            told = asks(r);
            r.send({ t: T.headers, from: to.node.height + 1, headers: [] });
          }
          return blockAsks(r).length === 1;
        }, 'asked for blocks');
        assert.deepEqual([blockAsks(r)[0].from, n.peers.sync.fork, n.peers.sync.mode], [from, fork, fork === 6 ? 'extend' : 'branch']);
        const feed = serving(to, r, { told, most: maxHeaders });
        await settled(() => {
          feed();
          return same(n, to);
        }, 'the chain');
        assert.deepEqual([n.faults(), r.closed], [[], null]);
        await n.peers.close();
      }
    }
  }
});

test('a node that goes over to another chain while headers that build on its old one are stated finds no fault with them and asks afresh', async () => {
  const clock = newClock();
  const x = await chainOf(clock, [], steps(9));
  const y = await chainOf(clock, [], steps(4, 89_000n));
  for (const ahead of [true, false]) {
    const n = await taker(clock, { ahead, limits: { maxHeaders: 2 } });
    take(n, x.blocks.slice(0, 3));
    const r = await rogue(n, { from: '127.0.140.1' });
    r.send(tipAt(x));
    await settled(() => asks(r) === 1, 'asked for headers');
    r.send({ t: T.headers, from: 4, headers: x.node.headers(4, 5) });
    await settled(() => asks(r) === 2, 'asked for more');
    take(n, y.blocks);
    assert.ok(n.node.tip.id.equals(y.node.tip.id), 'the node is on the other chain');
    r.send({ t: T.headers, from: 6, headers: x.node.headers(6, 7) });
    await settled(() => asks(r) === 3, 'asked again');
    const { locator } = r.asked(T.getHeaders)[2];
    assert.deepEqual([locator[0].height, locator.at(-1).height, n.peers.syncHeld], [4, 0, 0], 'from where the node is now');
    assert.deepEqual([times(n, x.node.headers(4, 7)), n.faults(), r.closed], [[0, 0, 0, 0], [], null]);
    // The chain has more work than the node's, and is taken.
    const feed = serving(x, r, { told: 2, most: 2 });
    await settled(() => {
      feed();
      return same(n, x);
    }, 'the chain');
    assert.equal(blockAsks(r)[0].from, 1);
    assert.deepEqual([n.faults(), r.closed], [[], null]);
  }
});

test('the pinned block is asked for as ever: headers that leave it are refused for that, and the chain that holds it is taken', async () => {
  const clock = newClock();
  const a = await chainOf(clock, [], steps(5));
  const b = await chainOf(clock, a.blocks.slice(0, 2), steps(8, 10_000n));
  assert.ok(b.node.work > a.node.work);
  const checkpoint = { height: 3, id: a.node.at(3).id, work: a.node.store.head(3).work };
  for (const ahead of [true, false]) {
    // A node with nothing, one just below the pinned block, and one that holds it.
    for (const has of [0, 2, 4]) {
      const n = await taker(clock, { ahead, checkpoint });
      take(n, a.blocks.slice(0, has));
      const before = mark(n);
      const hashed = n.log.made.length;
      const from = Math.min(has, 2) + 1;
      const r = await rogue(n, { from: '127.0.141.1' });
      r.send(tipAt(b));
      await settled(() => asks(r) === 1, 'asked for headers');
      r.send({ t: T.headers, from, headers: b.node.headers(from, b.node.height) });
      await thrownOut(n, r, 'header_checkpoint', before);
      assert.deepEqual([n.log.made.length - hashed, blockAsks(r).length], [0, 0], `${has} blocks`);
      await join(n, a);
      await settled(() => same(n, a), 'the chain that holds the pinned block');
      await n.peers.close();
    }
    // A node with no pin takes the heavier chain.
    const free = await taker(clock, { ahead });
    take(free, a.blocks);
    await join(free, b);
    await settled(() => same(free, b), 'the heavier chain');
  }
});

// A served block with its proofs dropped.
const bareOf = (served) => ({ ...served, body: pruneProofs(served.body) });
// This rogue gives the blocks it was asked for, the first of them without its proofs.
function giveBare(x, r) {
  const { from, count } = blockAsks(r)[0];
  for (let height = from; height < from + count; height++) {
    const served = x.node.serve(height);
    r.raw(peerFrame(peerSay.block(height, height === from ? bareOf(served) : served)));
  }
}

test('a branch near the tip is taken block by block: a block given without its proofs there is refused, and asked of another peer', async () => {
  const clock = newClock();
  const h = await chainOf(clock, [], steps(8));
  const y = await chainOf(clock, h.blocks.slice(0, 6), steps(3, 60_000n));
  assert.ok(y.node.work > h.node.work);
  for (const ahead of [true, false]) {
    // From the peer whose headers are followed: the sync ends, and the node keeps its chain.
    const n = await taker(clock, { ahead });
    take(n, h.blocks);
    const kept = mark(n);
    const r = await rogue(n, { from: '127.0.150.1' });
    r.send(tipAt(y));
    await settled(() => asks(r) === 1, 'asked for headers');
    r.send(answerOf(y, r.asked(T.getHeaders)[0], 2000));
    await settled(() => blockAsks(r).length === 1, 'asked for blocks');
    giveBare(y, r);
    await settled(() => syncs(n).length === 1, 'the end of the sync');
    assert.deepEqual([syncs(n), n.faults(), r.closed, asks(r)], [[[r.key.replace('127.0.0.1', '127.0.150.1'), false, 'proofs_pruned_early']], [], null, 1]);
    assert.deepEqual(mark(n), kept);
    // The same chain is taken from a peer that has the blocks.
    await join(n, y);
    await settled(() => same(n, y), 'the branch');

    // From another peer: the sync goes on with the peer whose headers are followed.
    const m = await taker(clock, { ahead });
    take(m, h.blocks);
    const lead = await rogue(m, { from: '127.0.151.1' });
    const other = await rogue(m, { from: '127.0.152.1' });
    lead.send(tipAt(y));
    await settled(() => asks(lead) === 1, 'asked for headers');
    lead.send(answerOf(y, lead.asked(T.getHeaders)[0], 2000));
    await settled(() => blockAsks(lead).length === 1, 'asked for blocks');
    other.send(tipAt(y));
    await settled(() => blockAsks(other).length === 1, 'the other asked for blocks');
    giveBare(y, other);
    await settled(() => syncs(m).length === 1, 'the block refused');
    const feed = serving(y, lead, { told: 1 });
    await settled(() => {
      feed();
      return same(m, y);
    }, 'the branch in the same sync');
    assert.deepEqual([m.faults(), lead.closed, other.closed, asks(lead), blockAsks(other).length], [[], null, null, 1, 1]);
    assert.deepEqual(syncs(m).map(([, ok]) => ok), [false, true]);
  }
});

test('the runs of one chain begin at one place, also where an answer comes after the node has gone over to it', async () => {
  const clock = newClock();
  const h = await chainOf(clock, [], steps(6));
  const y = await chainOf(clock, h.blocks.slice(0, 4), steps(20, 80_000n));
  const n = await taker(clock, { limits: { maxBlocksAsk: 2, syncGraceMs: 20 } });
  take(n, h.blocks);
  const p = await rogue(n, { from: '127.0.153.1' });
  const q = await rogue(n, { from: '127.0.154.1' });
  p.send(tipAt(y, 16));
  await settled(() => asks(p) === 1, 'the first asked for headers');
  q.send(tipAt(y));
  await settled(() => asks(q) === 1, 'the second asked for headers');
  p.send({ t: T.headers, from: 5, headers: y.node.headers(5, 16) });
  let given = 0;
  const give = (upTo) => {
    for (; given < blockAsks(p).length; given++) {
      const { from, count } = blockAsks(p)[given];
      if (from > upTo) return;
      for (let height = from; height < from + count; height++) p.raw(peerFrame(peerSay.block(height, y.node.serve(height))));
    }
  };
  await settled(() => {
    give(8);
    return n.node.height >= 8 && n.node.tip.id.equals(y.node.at(n.node.height).id);
  }, 'the node on the branch');
  const { fork } = n.peers.sync;
  const { from, headers } = answerOf(y, q.asked(T.getHeaders)[0], 2000);
  q.send({ t: T.headers, from, headers });
  await settled(() => n.peers.sync.run.length === 20, 'the longer run followed');
  assert.deepEqual([fork, n.peers.sync.fork], [4, 4]);
  const feed = serving(y, q, { told: 1 });
  await settled(() => {
    give(24);
    feed();
    return same(n, y);
  }, 'the chain');
  assert.deepEqual(n.faults(), []);
});

test('a run that takes over goes on from the last block the node has of it', async () => {
  const clock = newClock();
  const y = await chainOf(clock, [], steps(20));
  // The same chain but for its end, which is further.
  const z = await chainOf(clock, y.blocks.slice(0, 18), steps(5, 80_000n));
  for (const ahead of [true, false]) {
    const n = await taker(clock, { ahead, limits: { maxBlocksAsk: 2, syncGraceMs: 20 } });
    const p = await rogue(n, { from: '127.0.158.1' });
    const q = await rogue(n, { from: '127.0.159.1' });
    p.send(tipAt(y));
    q.send(tipAt(z));
    await settled(() => asks(p) === 1 && asks(q) === 1, 'both asked for headers');
    p.send(answerOf(y, p.asked(T.getHeaders)[0], 2000));
    let given = 0;
    await settled(() => {
      for (; given < blockAsks(p).length && blockAsks(p)[given].from <= 9; given++) {
        const { from, count } = blockAsks(p)[given];
        for (let height = from; height < from + count; height++) p.raw(peerFrame(peerSay.block(height, y.node.serve(height))));
      }
      return n.node.height === 10;
    }, 'ten blocks taken');
    q.send({ t: T.headers, from: 1, headers: z.node.headers(1, 23) });
    await settled(() => blockAsks(q).length === 1, 'its blocks asked for');
    assert.deepEqual([n.peers.sync.mode, n.peers.sync.fork, blockAsks(q)[0].from], ['extend', 0, 11]);
    const feed = serving(z, q, { told: 1 });
    await settled(() => {
      feed();
      return same(n, z);
    }, 'the chain');
    assert.deepEqual(n.faults(), []);
  }
});

test('a peer whose run is followed when the one before it has gone is asked for its blocks, whatever it gave before', async () => {
  const clock = newClock();
  const h = await chainOf(clock, [], steps(8));
  const y = await chainOf(clock, h.blocks.slice(0, 6), steps(3, 60_000n));
  const n = await taker(clock, { limits: { syncGraceMs: 200 } });
  take(n, h.blocks);
  const other = await rogue(n, { from: '127.0.160.1' });
  const lead = await rogue(n, { listen: true });
  for (const r of [other, lead]) r.send(tipAt(y));
  await settled(() => asks(other) === 1 && asks(lead) === 1, 'both asked for headers');
  for (const r of [other, lead]) r.send(answerOf(y, r.asked(T.getHeaders)[0], 2000));
  await settled(() => blockAsks(other).length === 1 && blockAsks(lead).length === 1, 'both asked for blocks');
  assert.equal(n.peers.sync.leadKey, lead.key);
  giveBare(y, other);
  await settled(() => syncs(n).length === 1, 'the block refused');
  n.peers.disconnect(lead.key);
  await settled(() => blockAsks(other).length === 2, 'asked again');
  for (let height = 7; height <= 9; height++) other.raw(peerFrame(peerSay.block(height, y.node.serve(height))));
  await settled(() => same(n, y), 'the branch');
  assert.deepEqual([n.faults(), other.closed], [[], null]);
});

test('of the runs whose work is not shown those of peers that connected make room first, whatever their length', async () => {
  const clock = newClock();
  const h = await chainOf(clock, [], steps(30));
  const y = await chainOf(clock, h.blocks.slice(0, 5), steps(45), { maxHeaders: 10 });
  const low = await branchOf(clock, h.blocks, 60);
  const n = await taker(clock, { limits: { maxHeaders: 10, syncBufferBytes: 60 * 128 } });
  take(n, h.blocks);
  const r = await rogue(n, { from: '127.0.155.1' });
  r.send(tipAt(low, low.node.height, { work: 2n * y.node.work }));
  for (let k = 0; k < 2; k++) {
    await settled(() => asks(r) === k + 1, 'asked for headers');
    r.send({ t: T.headers, from: 6 + 10 * k, headers: low.node.headers(6 + 10 * k, 15 + 10 * k) });
  }
  await settled(() => asks(r) === 3, 'asked for more');
  // The run of the peer it dials is 45 headers, the longer one when the bound is passed.
  await join(n, y);
  await settled(() => same(n, y), 'the chain of the peer it dialled');
  assert.deepEqual(syncs(n).map(([, ok, reason]) => [ok, reason]), [[false, 'sync_too_large'], [true, undefined]]);
  assert.deepEqual([n.faults(), r.closed], [[], null]);
});

test('the work of headers is looked at a turn of the thread at a time, whatever else waits running in between', async () => {
  const clock = newClock();
  const x = await chainOf(clock, [], steps(12));
  // Every hash takes 30 ms by the clock of the peer layer; none is made off the thread.
  for (const ahead of [true, false]) {
    const time = peerTime();
    const shareHash = (header) => {
      time.ms += 30;
      return devShareHash(header);
    };
    const n = await peerNode(clock, { time, limits: { requestMs: 60_000 }, node: { shareHash, ...(ahead ? { proofsAhead: async (items) => items.length } : {}) } });
    const turns = [];
    const showWork = n.node.showWork.bind(n.node);
    n.node.showWork = (stated, ...more) => {
      const had = stated.shown;
      const r = showWork(stated, ...more);
      turns.push(stated.shown - had);
      return r;
    };
    const r = await rogue(n, { from: '127.0.156.1' });
    r.send(tipAt(x));
    await settled(() => asks(r) === 1, 'asked for headers');
    r.send(answerOf(x, r.asked(T.getHeaders)[0], 2000));
    await settled(() => blockAsks(r).length === 1, 'asked for blocks');
    assert.equal(turns.reduce((a, b) => a + b, 0), 12);
    assert.ok(turns.every((count) => count >= 1 && count <= 2), String(turns));
    assert.deepEqual(n.faults(), []);
  }
});

test('a peer that connected is asked for more headers when it has time for checks, one the node dialled at once', async () => {
  const clock = newClock();
  const x = await chainOf(clock, [], steps(9));
  for (const listen of [false, true]) {
    const time = peerTime();
    const n = await peerNode(clock, { time, limits: { maxHeaders: 4 } });
    const r = await rogue(n, listen ? { listen } : { from: '127.0.157.1' });
    const stateHeaders = n.node.stateHeaders.bind(n.node);
    // The answers take the node this long to read.
    n.node.stateHeaders = (...of) => {
      time.ms += 10_000;
      // (Nor is there time to lend on the other side.)
      Object.assign(n.peers.checkTime.out, { ms: -PEER.checkBurstMs, at: time.ms });
      return stateHeaders(...of);
    };
    r.send(tipAt(x));
    await settled(() => asks(r) === 1, 'asked for headers');
    r.send(answerOf(x, r.asked(T.getHeaders)[0], 4));
    await settled(() => n.peers.sync?.heads.values().next().value.stated?.length === 4, 'the first answer read');
    await readAll([r]);
    if (!listen) {
      assert.equal(asks(r), 1, 'it waits');
      await timeUntil(time, () => asks(r) === 2, 60_000, () => readAll([r]), 'asked for more');
    }
    await settled(() => asks(r) === 2, 'asked for more');
    assert.deepEqual([r.asked(T.getHeaders)[1].locator.map(({ height }) => height), n.faults(), r.closed], [[4], [], null]);
  }
});

test('a stated list of any length becomes the run checkHeaders gives', async () => {
  const { node, clock } = devNode();
  const [model] = (await chainOf(newClock(), [], steps(1))).node.headers(1, 1);
  const headers = [];
  let parent = node.genesis;
  for (let i = 0; i < 600; i++) {
    // (Gaps that go up and down, so that the headers weigh more and less.)
    const timeMs = parent.timeMs + BigInt([90_000, 30_000, 200_000][i % 3]);
    const bits = node.dag.bitsRule(parent, timeMs);
    let header = model;
    for (const [field, value] of [['prev', parent.id], ['timeMs', timeMs], ['bits', bits]]) header = attackHeader(header, field, () => value);
    for (let nonce = 1n; !meetsWork(devShareHash(header), blockWork(bits)); nonce += 1n) header = attackHeader(header, 'nonce', () => nonce);
    headers.push(header);
    parent = { id: headerId(header), height: i + 1, bits, timeMs };
  }
  clock.ms = parent.timeMs;
  const { run: stated } = node.stateHeaders(headers.slice(0, 255), 0);
  assert.equal(node.stateHeaders(headers.slice(255), stated).run, stated);
  const order = node.unshown(stated, 600);
  assert.equal(order.length, 600);
  const place = new Map(headers.map((header, i) => [hex(header), i]));
  for (let i = 1; i < 600; i++) {
    const [a, b] = [order[i - 1], order[i]];
    assert.ok(bitsOf(a) > bitsOf(b) || (bitsOf(a) === bitsOf(b) && place.get(hex(a)) < place.get(hex(b))), `place ${i}`);
  }
  const { run } = node.showWork(stated, 600);
  const plain = node.checkHeaders(headers, 0).run;
  assert.deepEqual([run.headers, run.chain, run.cum, run.tip, run.work], [plain.headers, plain.chain, plain.cum, plain.tip, plain.work]);
});
