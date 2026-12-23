// A node that catches up does not stand still while the headers of a sync are hashed
// (crypto/qr/peer.js #headersShow): their proof-of-work hashes are made off the node's one
// thread, a slice of the run at a time (QNode.hashesAhead), and the work of each slice is looked
// at (QNode.showWork) before the next is hashed. So the node keeps serving its wallets and peers
// while it checks. (The headers of the chains here state the same work each, so they are hashed
// from the first to the last; crypto/qr_peer_headers_stated.test.js has the others.)
import test from 'node:test';
import assert from 'node:assert/strict';

import { PEER, PEER_MSG as T, peerFrame, peerSay } from './qr/peer.js';
import { HASH_AHEAD_LATER, HASH_AHEAD_DROP } from './qr/ledger.js';
import { decodeHeader } from './qr/block.js';
import { HEADER_AHEAD_MS, blockWork, meetsWork, shareFloorTier } from './qr/share_dag.js';
import { attackHeader, devShareHash, honestDagShare } from './qr/dev_kit.js';
import { pause, settled, same, newClock, closePeers, peerNode, join, part, rogue, peerTime, readAll, mark, thrownOut } from './qr_dev/peer_kit.js';

test.after(closePeers);

const HEIGHT = 100;
const THREADS = 3;
const clock = newClock();
// A chain of a hundred blocks, one for all the tests here.
let made = null;
async function chain() {
  if (made === null) {
    made = await peerNode(clock);
    while (made.node.height < HEIGHT) made.mine();
  }
  return made;
}
const tipOf = (x) => ({ t: T.tip, tip: x.node.tip.id, height: x.node.height, work: x.node.work });
const headersOf = (x, from = 1, to = x.node.height) => ({ t: T.headers, from, headers: x.node.headers(from, to) });
// The slices an answer of a hundred headers is hashed in: one header, then twice as many each
// time, up to `headersSlice`, and what is left.
const RAMP = [1, 2, 4, 8, 16, 32, 32, 5];
const asks = (r) => r.asked(T.getHeaders).length;
const blockAsks = (r) => r.asked(T.getBlocks);

// The stand-in hash with a way to make hashes off the caller's thread, and a record of what it
// made that way (`later`) and was told to let go of (`drops`). As the hash itself does
// (crypto/qr/pow.js), it makes no hash again that it holds: `later` has only the headers it had
// to make. `waiting`: the headers hashed ahead that no check has asked for. hold: each list
// waits until the test lets it go (`free`). own: the headers the node's own thread had to
// hash, for none was held when a check asked. busy: how many pieces of work ahead are being made
// now, and the most there were at once.
function laterHash({ hold = false, busy = { now: 0, most: 0 } } = {}) {
  const log = { later: [], drops: [], waiting: new Set(), held: [], own: [], busy };
  const kept = new Set();
  const shareHash = (header) => {
    if (Buffer.isBuffer(header)) {
      log.waiting.delete(header.toString('hex'));
      if (!kept.has(header.toString('hex'))) log.own.push(header);
      kept.add(header.toString('hex'));
    }
    return devShareHash(header);
  };
  for (const name of Object.getOwnPropertySymbols(devShareHash)) Object.defineProperty(shareHash, name, { value: devShareHash[name] });
  Object.defineProperty(shareHash, HASH_AHEAD_LATER, {
    value: (all, threads) => {
      const headers = all.filter((header) => !kept.has(header.toString('hex')));
      if (headers.length === 0) return Object.assign(Promise.resolve(0), { stop: () => {} });
      log.later.push({ headers, threads });
      begun(busy);
      const finish = () => {
        busy.now -= 1;
        for (const header of headers) {
          log.waiting.add(header.toString('hex'));
          kept.add(header.toString('hex'));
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
      log.drops.push(headers);
      let n = 0;
      for (const header of headers) {
        if (!log.waiting.delete(header.toString('hex'))) continue;
        kept.delete(header.toString('hex'));
        n += 1;
      }
      return n;
    },
  });
  log.free = () => {
    for (const release of log.held.splice(0)) release();
  };
  return { shareHash, log };
}
function begun(busy) {
  busy.now += 1;
  busy.most = Math.max(busy.most, busy.now);
}
// A way to check proofs ahead that the test holds: each list waits until it is let go, and
// every proof in it verified then (refuses: but those from the first of this kind on).
function heldProofs(busy, refuses = null) {
  const gate = { lists: [], held: [] };
  gate.proofsAhead = (items) => {
    gate.lists.push(items.map((i) => i.kind));
    begun(busy);
    return new Promise((done) => {
      gate.held.push(() => {
        busy.now -= 1;
        const n = items.findIndex((i) => i.kind === refuses);
        done(n < 0 ? items.length : n);
      });
    });
  };
  gate.free = () => {
    for (const release of gate.held.splice(0)) release();
  };
  return gate;
}
const lengths = (lists) => lists.map((x) => (x.headers ?? x).length);
// A node that does its dear work ahead (or, `ahead: false`, does not), with that hash.
// verifiers: its own verifiers, where a test puts another in place of one.
async function taker({ ahead = true, hold = false, on = clock, busy, proofsAhead = async (items) => items.length, verifiers, ...more } = {}) {
  const { shareHash, log } = laterHash({ hold, busy });
  const n = await peerNode(on, { ...more, node: { shareHash, ...(verifiers ? { verifiers } : {}), ...(ahead ? { proofsAhead, aheadThreads: THREADS } : {}) } });
  return Object.assign(n, { log });
}
const refuse = () => ({ ok: false, reason: 'refused' });
// The headers whose work this node looks at, a list for each time it is asked to.
function checksOf(n) {
  const lists = [];
  const showWork = n.node.showWork.bind(n.node);
  n.node.showWork = (stated, count) => {
    lists.push(n.node.unshown(stated, count));
    return showWork(stated, count);
  };
  return lists;
}
// These rogues answer as honest peers with x's chain (up to `top` of a rogue that has one):
// each time it is called, whatever they were asked for since and have not answered. What they
// were asked of headers before this was made is the test's to answer. bend: what becomes of
// each block.
function serving(x, rs, bend = (served) => served) {
  const done = new Map(rs.map((r) => [r, { headers: asks(r), blocks: 0 }]));
  return () => {
    for (const [r, at] of done) {
      if (r.closed !== null) continue;
      for (; at.headers < asks(r); at.headers++) r.send(headersOf(x, r.asked(T.getHeaders)[at.headers].locator[0].height + 1, r.top));
      for (; at.blocks < blockAsks(r).length; at.blocks++) {
        const { from, count } = blockAsks(r)[at.blocks];
        for (let height = from; height < from + count; height++) r.raw(peerFrame(peerSay.block(height, bend(x.node.serve(height), height))));
      }
    }
  };
}
// The node's own record of the peer that is this rogue: the time it has left for checks.
const timeOf = (n, r) => [...n.peers.peers].find((p) => p.key?.endsWith(`:${r.port}`)).checkTime;
// A peer that names h's chain, asked for its headers and answering with them: the node has
// the first slice of them to hash.
async function answered(n, h, from) {
  const r = await rogue(n, { from });
  r.send(tipOf(h));
  await settled(() => asks(r) === 1, 'asked for headers');
  r.send(headersOf(h));
  await settled(() => n.log.held.length === 1, 'the first slice handed over');
  return r;
}

test('the headers of a sync are hashed ahead a slice at a time, in order, and the chain is taken; a node that does no work ahead never asks for it', async () => {
  assert.deepEqual([PEER.headersSlice, PEER.takeBlocks], [32, 4]);
  const h = await chain();
  const n = await taker();
  const checked = checksOf(n);
  // (How many slices were handed over, looked at once in every turn of the loop.)
  const seen = [];
  let on = true;
  const look = () => {
    seen.push(n.log.later.length);
    if (on) setImmediate(look);
  };
  try {
    setImmediate(look);
    await join(n, h);
    await settled(() => same(n, h), 'the chain');
  } finally {
    on = false;
  }
  // One header first, then twice as many each time.
  assert.deepEqual(lengths(n.log.later), RAMP);
  assert.deepEqual(checked, n.log.later.map((x) => x.headers), 'each slice checked by itself');
  assert.ok(n.log.later.every(({ threads }) => threads === THREADS));
  assert.deepEqual(n.log.later.flatMap(({ headers }) => headers), h.node.headers(1, HEIGHT));
  assert.ok(seen.every((count, i) => i === 0 || count - seen[i - 1] <= 1), 'no two slices in one turn');
  assert.deepEqual(lengths(n.log.drops), RAMP);
  assert.deepEqual([n.log.waiting.size, n.faults(), n.peers.sync], [0, [], null]);

  const plain = await taker({ ahead: false });
  await join(plain, h);
  await settled(() => same(plain, h), 'the chain');
  assert.deepEqual([plain.log.later, plain.log.drops, plain.faults()], [[], [], []]);
});

test('while headers are hashed the node answers its peers, and the peer that gave them is not timed out; the time it took is that peer\'s', async () => {
  const h = await chain();
  const time = peerTime();
  const n = await taker({ hold: true, time });
  const r = await answered(n, h, '127.0.51.1');
  assert.deepEqual([n.peers.sync.phase, n.node.height, n.peers.checkTime.cost.cur], ['headers', 0, 0]);
  // Another peer asks, and is answered.
  const other = await rogue(n, { from: '127.0.52.1' });
  other.send({ t: T.getHeaders, locator: [{ height: 0, id: n.node.genesis.id }] });
  await settled(() => other.asked(T.headers).length === 1, 'answered while the headers are hashed');
  // Bytes come from the peer meanwhile, and more time goes by than an answer has: its answer
  // is here, so it is not late.
  await readAll([r]);
  time.to(time.ms + PEER.requestMs + 1000);
  await readAll([r, other]);
  assert.deepEqual([n.faults(), r.closed, other.closed, asks(r), blockAsks(r).length], [[], null, null, 1, 0]);
  assert.deepEqual([lengths(n.log.later), n.node.height], [[1], 0], 'the next slice waits for this one');
  // The hashes are made: the headers are read to the end, and the blocks taken from the peer.
  let given = 0;
  await settled(() => {
    n.log.free();
    if (blockAsks(r).length > given) {
      given = blockAsks(r).length;
      const { from, count } = blockAsks(r).at(-1);
      for (let at = from; at < from + count; at++) r.raw(peerFrame(peerSay.block(at, h.node.serve(at))));
    }
    return same(n, h);
  }, 'the chain');
  assert.deepEqual([lengths(n.log.later), n.log.waiting.size, n.faults(), r.closed, asks(r)], [RAMP, 0, [], null, 1]);
  assert.equal(n.peers.checkTime.cost.cur, PEER.requestMs + 1000);
});

test('headers that do not join or have not the difficulty of the rule, wherever in an answer, are refused before their work is looked at, and the peer is hung up on for the same reason as by a node that hashes them itself', async () => {
  const h = await chain();
  const honest = h.node.headers(1, HEIGHT);
  const flip = (b) => {
    const c = Buffer.from(b);
    c[0] ^= 1;
    return c;
  };
  for (const [reason, bad] of [['header_prev', attackHeader(honest[39], 'prev', flip)], ['share_bits', attackHeader(honest[39], 'bits', (bits) => bits + 1)]]) {
    const headers = honest.map((header, i) => (i === 39 ? bad : header));
    const reasons = [];
    for (const ahead of [true, false]) {
      const n = await taker({ ahead });
      const before = mark(n);
      const r = await rogue(n, { hello: { work: 1n << 200n, height: HEIGHT } });
      await settled(() => asks(r) === 1, 'asked for headers');
      r.send({ t: T.headers, from: 1, headers });
      await thrownOut(n, r, reason, before);
      reasons.push(...n.faults());
      await pause(50);
      // The bad header is the 40th: it is found before the work of any is looked at.
      assert.deepEqual([n.log.later, n.log.own, n.log.drops], [[], [], []]);
      assert.deepEqual([n.log.waiting.size, blockAsks(r).length, n.peers.sync], [0, 0, null]);
    }
    assert.deepEqual(reasons, [reason, reason]);
  }
});

test('a sync that ends while headers are hashed reads nothing of them when the hashes come: the peer went, or the node was closed', async () => {
  const h = await chain();
  const ends = [
    async (n, r) => {
      r.socket.destroy();
      await settled(() => n.peers.list().length === 0 && n.peers.sync === null, 'the sync is over');
    },
    async (n) => {
      await n.peers.close();
    },
  ];
  for (const [i, end] of ends.entries()) {
    const n = await taker({ hold: true });
    const before = mark(n);
    // (Has the node looked at the work of any header since?)
    let read = 0;
    const showWork = n.node.showWork.bind(n.node);
    n.node.showWork = (...x) => {
      read += 1;
      return showWork(...x);
    };
    const r = await answered(n, h, `127.0.53.${i + 1}`);
    await end(n, r);
    n.log.free();
    await settled(() => n.log.drops.length > 0, 'the hashes let go of');
    await pause(50);
    assert.deepEqual([read, lengths(n.log.later), n.log.waiting.size, n.faults()], [0, [1], 0, []]);
    assert.deepEqual(n.log.drops, [n.log.later[0].headers]);
    assert.deepEqual(mark(n), before);
  }
});

// (The ramp.)
test('the slices grow from one header to `headersSlice` and no further', async () => {
  const h = await chain();
  const n = await taker({ limits: { headersSlice: 5 } });
  await join(n, h);
  await settled(() => same(n, h), 'the chain');
  // 1 + 2 + 4 + 18 times 5 + 3 are the hundred.
  assert.deepEqual(lengths(n.log.later), [1, 2, 4, ...new Array(18).fill(5), 3]);
  assert.deepEqual([n.log.waiting.size, n.faults()], [0, []]);
});

// (The peer can be asked again.)
test('a sync that ends while a peer\'s headers are hashed lets that peer go: it is asked again, and its chain is taken', async () => {
  const h = await chain();
  const n = await taker({ hold: true, limits: { syncGraceMs: 30 } });
  // One peer has the first ten blocks of the chain, the other all of it.
  const short = Object.assign(await rogue(n, { from: '127.0.54.1' }), { top: 10 });
  const long = await rogue(n, { from: '127.0.55.1' });
  const head = h.node.store.head(short.top);
  short.send({ t: T.tip, tip: head.id, height: short.top, work: head.work });
  long.send(tipOf(h));
  await settled(() => asks(short) === 1 && asks(long) === 1, 'both asked for headers');
  // The short run comes first, and is followed.
  short.send(headersOf(h, 1, short.top));
  await settled(() => {
    n.log.free();
    return blockAsks(short).length === 1;
  }, 'the short run is followed');
  // The long one's headers come: those the node knows are hashed no more, and the first slice
  // with others (the 8th to the 15th) is held.
  long.send(headersOf(h));
  await settled(() => n.log.held.length === 1, 'the headers past the tenth handed over');
  assert.deepEqual(lengths(n.log.later), [1, 2, 4, 3, 5]);
  // The short run's blocks are taken, and that sync is over.
  serving(h, [short])();
  await settled(() => n.node.height === short.top && n.peers.sync === null, 'the short run taken');
  await readAll([short, long]);
  assert.deepEqual([asks(long), long.closed, n.log.held.length], [1, null, 1]);
  // The hashes come: they are let go of, and the peer is asked again, from the tenth block.
  const feed = serving(h, [long]);
  n.log.free();
  await settled(() => asks(long) === 2, 'asked again');
  assert.equal(long.asked(T.getHeaders)[1].locator[0].height, short.top);
  assert.equal(n.log.waiting.size, 0);
  await settled(() => {
    n.log.free();
    feed();
    return same(n, h);
  }, 'the chain');
  assert.deepEqual([n.faults(), short.closed, long.closed, asks(short), asks(long)], [[], null, null, 1, 2]);
  assert.deepEqual(lengths(n.log.later), [1, 2, 4, 3, 5, 1, 2, 4, 8, 16, 32, 27]);
});

// (One hash for all the copies.)
test('headers that several peers send at once are hashed once, one slice at a time for the whole node, and the chain is taken', async () => {
  const h = await chain();
  for (const count of [2, 3]) {
    const n = await taker({ hold: true });
    const rs = [];
    for (let i = 0; i < count; i++) rs.push(await rogue(n, { from: `127.0.${56 + i}.${count}` }));
    for (const r of rs) r.send(tipOf(h));
    await settled(() => rs.every((r) => asks(r) === 1), 'all asked for headers');
    const feed = serving(h, rs);
    for (const r of rs) r.send(headersOf(h));
    // All of them have answered, and one header is being hashed.
    await readAll(rs);
    assert.deepEqual([lengths(n.log.later), n.log.held.length], [[1], 1]);
    await settled(() => {
      n.log.free();
      feed();
      return same(n, h);
    }, 'the chain');
    assert.deepEqual(n.log.later.flatMap((x) => x.headers), h.node.headers(1, HEIGHT), 'each header once, in order');
    assert.deepEqual([lengths(n.log.later), n.log.busy.most, n.log.waiting.size, n.log.own], [RAMP, 1, 0, []]);
    assert.deepEqual([n.faults(), rs.map((r) => r.closed), rs.map(asks)], [[], rs.map(() => null), rs.map(() => 1)]);
  }
});

// A node asked for a chain by two peers: `a` has it up to its one proof (a claim) and a few
// blocks on, `b` has forty blocks more. a's headers have been given, b's have not.
async function headersAndProofs(hold, at, time, refused = false) {
  const on = newClock();
  const h = await peerNode(on);
  h.fund(1);
  const near = tipOf(h);
  for (let i = 0; i < 40; i++) h.mine();
  const claims = Array.from({ length: h.node.height }, (_, i) => i + 1).filter((height) => h.node.serve(height).body.items.length > 0);
  assert.ok(claims.length === 1 && claims[0] <= near.height, 'one block holds a proof');
  const busy = { now: 0, most: 0 };
  // (refused: the proof does not verify at this node, ahead or not.)
  const gate = heldProofs(busy, refused ? 'claim' : null);
  const n = await taker({ hold, on, busy, proofsAhead: gate.proofsAhead, limits: { syncGraceMs: 30 }, ...(refused ? { verifiers: { verifyClaim: refuse } } : {}), ...(time ? { time } : {}) });
  const a = Object.assign(await rogue(n, { from: `127.0.60.${at}` }), { top: near.height });
  const b = await rogue(n, { from: `127.0.61.${at}` });
  a.send(near);
  b.send(tipOf(h));
  await settled(() => asks(a) === 1 && asks(b) === 1, 'both asked for headers');
  a.send(headersOf(h, 1, a.top));
  // (Has the node begun with a stretch that holds the proof?)
  const begunWith = { proof: false };
  const workAhead = n.node.workAhead.bind(n.node);
  n.node.workAhead = (run, skip, served, ...more) => {
    if (served.some(({ body }) => body.items.length > 0)) begunWith.proof = true;
    return workAhead(run, skip, served, ...more);
  };
  return { h, n, a, b, gate, busy, begunWith, claim: claims[0] };
}

// (One piece of work ahead at a time.)
test('while proofs of one peer\'s blocks are checked no headers of another are hashed: they wait their turn', async () => {
  const { h, n, a, b, gate, busy, claim } = await headersAndProofs(false, 1);
  const feedA = serving(h, [a]);
  await settled(() => {
    feedA();
    return gate.lists.length === 1;
  }, 'the proof handed over');
  const stand = n.node.height;
  assert.ok(stand < claim);
  const before = n.log.later.length;
  const checked = checksOf(n);
  b.send(headersOf(h));
  await readAll([b]);
  await pause(50);
  // (Headers that are the node's own blocks are not hashed at all, so they wait for no turn:
  // nothing but those is checked meanwhile, and no hash is made.)
  const own = new Set();
  for (let i = 1; i <= stand; i++) own.add(n.node.store.head(i).header.toString('hex'));
  assert.ok(checked.flat().every((header) => own.has(header.toString('hex'))), 'only its own blocks were checked meanwhile');
  assert.deepEqual([n.log.later.length, n.node.height, gate.lists.length], [before, stand, 1]);
  const feedB = serving(h, [b]);
  await settled(() => {
    gate.free();
    feedA();
    feedB();
    return same(n, h);
  }, 'the chain');
  assert.ok(n.log.later.length > before);
  assert.deepEqual([gate.lists, n.calls.n, busy.most, n.log.waiting.size], [[['claim']], 0, 1, 0]);
  assert.deepEqual([n.faults(), a.closed, b.closed], [[], null, null]);
});

// (The other way round.)
test('while headers of one peer are hashed no proofs of another\'s blocks are checked, and the two then go on in turn', async () => {
  const { h, n, a, b, gate, busy, begunWith, claim } = await headersAndProofs(true, 2);
  await settled(() => {
    n.log.free();
    return blockAsks(a).length === 1;
  }, 'the first run is followed');
  b.send(headersOf(h));
  await settled(() => n.log.held.length === 1, 'the headers past the first run handed over');
  // The blocks come, up to the stretch with the proof: its check waits.
  const feedA = serving(h, [a]);
  await settled(() => {
    feedA();
    return begunWith.proof;
  }, 'the stretch with the proof waits');
  const stand = n.node.height;
  assert.ok(stand < claim);
  await pause(50);
  assert.deepEqual([gate.lists.length, n.log.held.length, n.node.height, Boolean(n.peers.sync.checking)], [0, 1, stand, true]);
  // The hashes are made: the proof was asked for before the next slice, and has its turn.
  n.log.free();
  await settled(() => gate.lists.length === 1, 'the proof handed over');
  await pause(50);
  assert.deepEqual([n.log.held.length, n.node.height], [0, stand], 'the next slice waits for it');
  gate.free();
  await settled(() => n.log.held.length === 1, 'the next slice handed over');
  const feedB = serving(h, [b]);
  await settled(() => {
    n.log.free();
    gate.free();
    feedA();
    feedB();
    return same(n, h);
  }, 'the chain');
  assert.deepEqual([gate.lists, n.calls.n, busy.most, n.log.waiting.size], [[['claim']], 0, 1, 0]);
  assert.deepEqual([n.faults(), a.closed, b.closed], [[], null, null]);
});

// (The move is no fault of the peer.)
test('a node that goes over to another chain while the first headers of an answer are hashed finds no fault with them: it asks that peer afresh', async () => {
  const on = newClock();
  const time = peerTime();
  // The node has three blocks of chain X. X goes on to six; Y is four other blocks.
  const x = await peerNode(on);
  for (let i = 0; i < 3; i++) x.mine();
  const n = await taker({ hold: true, on, time });
  await join(n, x);
  await settled(() => {
    n.log.free();
    return same(n, x) && n.peers.sync === null;
  }, 'three blocks of X');
  await part(n, x);
  for (let i = 0; i < 3; i++) x.mine();
  const y = await peerNode(on);
  const blocks = Array.from({ length: 4 }, () => y.mine().block);
  assert.ok(x.node.work > y.node.work && y.node.work > n.node.work);
  const before = n.log.later.length;
  const r = await rogue(n, { from: '127.0.62.1' });
  r.send(tipOf(x));
  await settled(() => asks(r) === 1, 'asked for headers');
  assert.equal(r.asked(T.getHeaders)[0].locator[0].height, 3);
  r.send(headersOf(x, 4));
  await settled(() => n.log.held.length === 1, 'the first slice handed over');
  for (const block of blocks) {
    const taken = n.peers.acceptBlock(block);
    assert.equal(taken.ok, true, taken.reason);
  }
  assert.ok(n.node.tip.id.equals(y.node.tip.id), 'the node is on Y');
  const checked = checksOf(n);
  time.to(time.ms + 1000);
  n.log.free();
  await settled(() => asks(r) === 2 || r.closed !== null, 'asked again');
  // (The peer did nothing wrong and is asked again; the second its slice took is its own.)
  assert.equal(n.peers.checkTime.cost.cur, 1000);
  assert.deepEqual([n.faults(), r.closed, asks(r), checked.length, n.log.waiting.size], [[], null, 2, 0, 0]);
  const { locator } = r.asked(T.getHeaders)[1];
  assert.ok(locator[0].height === 4 && locator[0].id.equals(y.node.tip.id), 'from where the node is now');
  // X builds on genesis for the node now. It has more work, and is gone over to.
  r.send(headersOf(x));
  const feed = serving(x, [r]);
  await settled(() => {
    n.log.free();
    feed();
    return same(n, x);
  }, 'X');
  // (The fourth header was let go of with the first answer, and is hashed with the second.)
  assert.deepEqual(lengths(n.log.later.slice(before)), [1, 3]);
  assert.deepEqual([n.faults(), r.closed], [[], null]);
});

// (The other half of the same rule, where the node has no block at that height.)
test('a node that goes over to a heavier chain that is lower than the block an answer goes onto finds no fault with it either', async () => {
  const on = newClock();
  const time = peerTime();
  // X: its first block comes more than four hours late, so each one after it has a quarter of
  // the work. The node has four blocks of X, which goes on to eight. Y is two blocks on time.
  const x = await peerNode(on);
  x.mine({ gapMs: 15_000_000n });
  for (let i = 0; i < 3; i++) x.mine();
  const n = await taker({ hold: true, on, time });
  await join(n, x);
  await settled(() => {
    n.log.free();
    return same(n, x) && n.peers.sync === null;
  }, 'four blocks of X');
  await part(n, x);
  for (let i = 0; i < 4; i++) x.mine();
  const y = await peerNode(on);
  const blocks = Array.from({ length: 2 }, () => y.mine().block);
  assert.ok(x.node.work > y.node.work && y.node.work > n.node.work && n.node.height === 4);
  const r = await rogue(n, { from: '127.0.72.1' });
  r.send(tipOf(x));
  await settled(() => asks(r) === 1, 'asked for headers');
  assert.equal(r.asked(T.getHeaders)[0].locator[0].height, 4);
  r.send(headersOf(x, 5));
  await settled(() => n.log.held.length === 1, 'the first slice handed over');
  for (const block of blocks) {
    const taken = n.peers.acceptBlock(block);
    assert.equal(taken.ok, true, taken.reason);
  }
  assert.ok(n.node.tip.id.equals(y.node.tip.id) && n.node.height === 2, 'the node is on Y, below the fourth block');
  const checked = checksOf(n);
  time.to(time.ms + 1000);
  n.log.free();
  await settled(() => asks(r) === 2 || r.closed !== null, 'asked again');
  assert.deepEqual([n.faults(), r.closed, asks(r), checked.length, n.log.waiting.size, n.peers.checkTime.cost.cur], [[], null, 2, 0, 0, 1000]);
  const { locator } = r.asked(T.getHeaders)[1];
  assert.ok(locator[0].height === 2 && locator[0].id.equals(y.node.tip.id), 'from where the node is now');
  r.send(headersOf(x));
  const feed = serving(x, [r]);
  await settled(() => {
    n.log.free();
    feed();
    return same(n, x);
  }, 'X');
  assert.deepEqual([n.faults(), r.closed], [[], null]);
});

// (Only headers that join the chain are hashed ahead.)
test('headers that do not join the chain are refused before their work is looked at, one that shows no work when it is, and a run with one ahead of the clock once its first has shown its work: the outcome is that of a node that hashes them itself', async () => {
  const h = await chain();
  const honest = h.node.headers(1, HEIGHT);
  const flip = (b) => {
    const c = Buffer.from(b);
    c[0] ^= 1;
    return c;
  };
  const breaks = {
    header_prev: (header) => attackHeader(header, 'prev', flip),
    share_bits: (header) => attackHeader(header, 'bits', (bits) => bits + 1),
    // (Of a header that shows its work: one that does not is refused for that.)
    block_time_ahead: (header) => {
      const late = attackHeader(header, 'timeMs', () => clock.ms + HEADER_AHEAD_MS + 1n);
      let shown = late;
      for (let nonce = 1n; !meetsWork(devShareHash(shown), blockWork(decodeHeader(shown).bits)); nonce += 1n) shown = attackHeader(late, 'nonce', () => nonce);
      return shown;
    },
    block_work: (header) => {
      let missed = header;
      for (let nonce = 1n; meetsWork(devShareHash(missed), blockWork(decodeHeader(missed).bits)); nonce += 1n) missed = attackHeader(header, 'nonce', () => nonce);
      return missed;
    },
  };
  // [what is broken, the place of the broken header, how many are hashed ahead in each slice]
  // (Where the work is what does not hold, or the time once the work is shown, the answer ends with that header, for the next one
  // would not join it, and the peer names the work it states: no less would be looked at. A run with a header ahead of the clock
  // is followed no further once its first header has shown its work: the first slice, of one, is all that is hashed.)
  const cases = [
    ['header_prev', 0, []], ['share_bits', 0, []], ['block_time_ahead', 0, [1]], ['block_work', 0, [1]],
    ['header_prev', 5, []], ['share_bits', 5, []], ['block_time_ahead', 5, [1]], ['block_work', 5, [1, 2, 3]],
  ];
  for (const [reason, place, slices] of cases) {
    const works = reason === 'block_work' || reason === 'block_time_ahead';
    const headers = (works ? honest.slice(0, place + 1) : honest).map((header, i) => (i === place ? breaks[reason](header) : header));
    // (A header ahead of this node's clock is no fault of its peer's: the run is let go.)
    const fault = reason !== 'block_time_ahead';
    for (const ahead of [true, false]) {
      const what = `${reason} at ${place}, ${ahead ? 'ahead' : 'by itself'}`;
      const n = await taker({ ahead });
      const refused = () => n.events.filter((e) => e.type === 'sync' && e.ok === false).map((e) => e.reason);
      const r = await rogue(n, { hello: { work: works ? h.node.store.head(place + 1).work : 1n << 200n, height: HEIGHT } });
      await settled(() => asks(r) === 1, 'asked for headers');
      r.send({ t: T.headers, from: 1, headers });
      await settled(() => (fault ? r.closed !== null : refused().length > 0), what);
      await pause(50);
      assert.deepEqual([n.faults(), refused(), r.closed === null], fault ? [[reason], [], false] : [[], [reason], true], what);
      assert.deepEqual(lengths(n.log.later), ahead ? slices : [], what);
      const hashed = n.log.later.flatMap((x) => x.headers);
      if (fault) assert.deepEqual(hashed, ahead && works ? headers : [], what);
      else assert.ok(hashed.length === (ahead ? 1 : 0) && hashed.every((x) => headers.some((y) => y.equals(x))), what);
      assert.deepEqual([n.log.waiting.size, n.node.height, n.peers.sync, asks(r), blockAsks(r).length], [0, 0, null, 1, 0], what);
    }
  }
});

// (No slice is begun for a peer that has gone.)
test('no slice is hashed for a peer that has gone, whether it went while one was hashed or between two', async () => {
  const h = await chain();
  // While a slice is hashed: the first, the third, the sixth.
  for (const i of [0, 2, 5]) {
    const n = await taker({ hold: true });
    const checked = checksOf(n);
    const r = await answered(n, h, `127.0.63.${i + 1}`);
    await settled(() => {
      if (n.log.later.length <= i) n.log.free();
      return n.log.later.length === i + 1;
    }, 'the slice handed over');
    r.socket.destroy();
    await settled(() => n.peers.list().length === 0 && n.peers.sync === null, 'the sync is over');
    n.log.free();
    await settled(() => n.log.drops.length === i + 1, 'the hashes let go of');
    await pause(50);
    assert.deepEqual([lengths(n.log.later), checked.length, n.log.waiting.size, n.faults()], [RAMP.slice(0, i + 1), i, 0, []]);
  }
  // Between two slices: it goes as soon as the third has been checked.
  const n = await taker();
  const showWork = n.node.showWork.bind(n.node);
  let checks = 0;
  n.node.showWork = (stated, count) => {
    checks += 1;
    if (checks === 3) queueMicrotask(() => n.peers.disconnect(n.peers.list()[0].key));
    return showWork(stated, count);
  };
  const r = await rogue(n, { from: '127.0.64.1' });
  r.send(tipOf(h));
  await settled(() => asks(r) === 1, 'asked for headers');
  r.send(headersOf(h));
  await settled(() => r.closed !== null, 'gone');
  await pause(50);
  assert.deepEqual([checks, lengths(n.log.later), n.log.waiting.size, n.peers.sync, n.faults()], [3, [1, 2, 4], 0, null, []]);
});

// (`peer.asked.checking` in #onHeaders.)
test('a peer that sends headers again while its last are hashed was not asked for them: it is hung up on, and nothing more is hashed for it', async () => {
  const h = await chain();
  const n = await taker({ hold: true });
  const before = mark(n);
  const checked = checksOf(n);
  const r = await answered(n, h, '127.0.65.1');
  r.send(headersOf(h));
  await thrownOut(n, r, 'unasked_headers', before);
  n.log.free();
  await pause(50);
  assert.deepEqual([lengths(n.log.later), lengths(n.log.drops), checked.length, n.log.waiting.size, n.peers.sync], [[1], [1], 0, 0, null]);
  assert.deepEqual(n.faults(), ['unasked_headers']);
});

// (A hash is kept while any peer waits for it.)
test('a hash that a second peer\'s answer waits for is kept when the first one is let go: the node\'s own thread hashes no header', async () => {
  const h = await chain();
  const n = await taker({ hold: true, limits: { syncGraceMs: 30 } });
  // One peer has ten blocks, another all of them. The sync with the short run ends while the
  // headers of the long one from the 11th to the 15th are hashed.
  const short = Object.assign(await rogue(n, { from: '127.0.66.1' }), { top: 10 });
  const first = await rogue(n, { from: '127.0.67.1' });
  const second = await rogue(n, { from: '127.0.68.1' });
  const head = h.node.store.head(short.top);
  short.send({ t: T.tip, tip: head.id, height: short.top, work: head.work });
  first.send(tipOf(h));
  await settled(() => asks(short) === 1 && asks(first) === 1, 'both asked for headers');
  short.send(headersOf(h, 1, short.top));
  await settled(() => {
    n.log.free();
    return blockAsks(short).length === 1;
  }, 'the short run is followed');
  first.send(headersOf(h));
  await settled(() => n.log.held.length === 1, 'the headers past the tenth handed over');
  serving(h, [short])();
  await settled(() => n.node.height === short.top && n.peers.sync === null, 'the short run taken');
  // The second peer answers a new sync with the same headers, from the 11th: they wait.
  const feed = serving(h, [first, second]);
  second.send(tipOf(h));
  await settled(() => asks(second) === 1, 'the second asked for headers');
  feed();
  await readAll([first, second]);
  const eleventh = h.node.headers(11, 11)[0];
  const made = () => n.log.later.flatMap((x) => x.headers).filter((header) => header.equals(eleventh)).length;
  assert.deepEqual([n.log.held.length, asks(first), made()], [1, 1, 1]);
  await settled(() => {
    n.log.free();
    feed();
    return same(n, h);
  }, 'the chain');
  assert.deepEqual([n.log.own, made()], [[], 1], 'each header made ahead, and the 11th once');
  assert.deepEqual([n.log.waiting.size, n.faults(), first.closed, second.closed], [0, [], null, null]);
});

// (The time is charged when the peer leaves.)
test('a peer that leaves while its headers are hashed is charged for the time they took: the next connection begins with it to make up', async () => {
  const h = await chain();
  const time = peerTime();
  const n = await taker({ hold: true, time });
  const r = await answered(n, h, '127.0.69.1');
  time.to(time.ms + 1000);
  r.socket.destroy();
  await settled(() => n.peers.list().length === 0 && n.peers.sync === null, 'gone');
  // At once, and not when the hashes come: it could be here again before they do.
  assert.deepEqual([n.peers.checkTime.cost.cur, n.log.held.length, n.log.drops.length], [1000, 1, 0]);
  n.log.free();
  await settled(() => n.log.drops.length === 1, 'the hashes let go of');
  await pause(20);
  assert.equal(n.peers.checkTime.cost.cur, 1000);
  const next = await rogue(n, { from: '127.0.69.2' });
  assert.equal(n.peers.paidUp(`127.0.69.2:${next.port}`), false);
  assert.deepEqual([lengths(n.log.later), n.faults()], [[1], []]);
});

// (A wait in the queue is not the peer's own time.)
test('a peer whose headers wait behind another\'s is not charged for the wait', async () => {
  const h = await chain();
  const time = peerTime();
  const n = await taker({ hold: true, time });
  const a = await rogue(n, { from: '127.0.70.1' });
  const b = await rogue(n, { from: '127.0.71.1' });
  for (const r of [a, b]) r.send(tipOf(h));
  await settled(() => asks(a) === 1 && asks(b) === 1, 'both asked for headers');
  const feed = serving(h, [a, b]);
  a.send(headersOf(h));
  await settled(() => n.log.held.length === 1, 'the first slice handed over');
  b.send(headersOf(h));
  await readAll([a, b]);
  // The first header of a takes five seconds. The rest take no time.
  time.to(time.ms + 5000);
  await settled(() => {
    n.log.free();
    feed();
    return same(n, h);
  }, 'the chain');
  assert.deepEqual([n.peers.checkTime.cost.cur, timeOf(n, a).ms], [5000, -PEER.checkBurstMs]);
  assert.ok(timeOf(n, b).ms >= 0, `b was charged: ${timeOf(n, b).ms}`);
  assert.deepEqual([n.faults(), a.closed, b.closed], [[], null, null]);
});

// (Behind a list of proofs.)
test('a peer whose headers wait behind the proofs of another\'s blocks is not charged for the wait', async () => {
  const time = peerTime();
  const { h, n, a, b, gate } = await headersAndProofs(false, 3, time);
  const feedA = serving(h, [a]);
  await settled(() => {
    // (The short wait for b's headers is over as soon as a's have been read.)
    if (n.peers.sync.grace !== null && blockAsks(a).length === 0) time.to(time.ms + 30);
    feedA();
    return gate.lists.length === 1;
  }, 'the proof handed over');
  b.send(headersOf(h));
  await readAll([a, b]);
  assert.equal(n.peers.checkTime.cost.cur, 0);
  time.to(time.ms + 5000);
  const feedB = serving(h, [b]);
  await settled(() => {
    gate.free();
    feedA();
    feedB();
    return same(n, h);
  }, 'the chain');
  assert.equal(n.peers.checkTime.cost.cur, 0);
  assert.ok(timeOf(n, b).ms >= 0, `b was charged: ${timeOf(n, b).ms}`);
  assert.deepEqual([n.faults(), a.closed, b.closed], [[], null, null]);
});

// (A stretch of blocks behind headers.)
test('blocks that are refused cost their giver the time of their own check, not the time it waited behind another peer\'s headers', async () => {
  const time = peerTime();
  const { h, n, a, b, gate, begunWith } = await headersAndProofs(true, 4, time, true);
  await settled(() => {
    n.log.free();
    if (n.peers.sync.grace !== null && blockAsks(a).length === 0) time.to(time.ms + 30);
    return blockAsks(a).length === 1;
  }, 'the first run is followed');
  b.send(headersOf(h));
  await settled(() => n.log.held.length === 1, 'the headers past the first run handed over');
  // (The blocks are as their headers name them; the proof is one this node refuses.)
  const feedA = serving(h, [a]);
  await settled(() => {
    feedA();
    return begunWith.proof;
  }, 'the stretch with the proof waits');
  assert.deepEqual([gate.lists.length, n.peers.checkTime.cost.cur], [0, 0]);
  // It waits five seconds for b's headers, and is then checked in 700 ms.
  time.to(time.ms + 5000);
  n.log.free();
  await settled(() => gate.lists.length === 1, 'the proof handed over');
  time.to(time.ms + 700);
  gate.free();
  await settled(() => a.closed !== null, 'hung up on');
  assert.deepEqual([n.faults(), n.peers.checkTime.cost.cur], [['sync:claim_proof:refused'], 700]);
  // b's own five seconds are charged when its answer ends or is let go of, and not the 700 ms
  // its next slice waited.
  await settled(() => {
    n.log.free();
    return n.peers.checkTime.cost.cur !== 700;
  }, 'b charged');
  assert.deepEqual([n.peers.checkTime.cost.cur, b.closed], [5000, null]);
});

// (The time between the two parts of a stretch's work is not its own.)
test('blocks that are refused cost their giver the hashes of their seats and the check of their proofs, not the time another peer\'s headers took between the two', async () => {
  const on = newClock();
  const time = peerTime();
  const h = await peerNode(on);
  const [coin] = h.fund(1);
  const busy = { now: 0, most: 0 };
  const gate = heldProofs(busy, 'spend');
  const n = await taker({ hold: true, on, busy, time, proofsAhead: gate.proofsAhead, verifiers: { verifySpend: refuse }, limits: { syncGraceMs: 30 } });
  await join(n, h);
  await settled(() => {
    n.log.free();
    gate.free();
    return same(n, h) && n.peers.sync === null;
  }, 'level');
  await part(n, h);
  const base = n.node.height;
  // Another node goes on from the same block, and further.
  const y = await peerNode(on);
  await join(y, h);
  await settled(() => same(y, h), 'the other node level too');
  await part(y, h);
  // The first chain goes on with a block that seats two shares, one that holds a spend, and one
  // more.
  assert.deepEqual(h.node.submitTx(h.spend(coin)), { ok: true });
  const timeMs = h.node.tip.timeMs + 90_000n;
  const made = h.node.candidate({ timeMs, seats: [] });
  assert.equal(made.ok, true, made.reason);
  const seats = Array.from({ length: 2 }, () => honestDagShare({ dag: h.node.dag, keys: h.keys, tier: shareFloorTier(made.bits), template: made.template, timeMs }));
  assert.equal(h.mine({ pool: false, seats }).block.seats.length, 2);
  assert.equal(h.mine().txs.length, 1);
  h.mine();
  for (let i = 0; i < 6; i++) y.mine();
  assert.ok(y.node.work > h.node.work);
  gate.lists.length = 0;
  const lists = n.log.later.length;

  const a = await rogue(n, { from: '127.0.73.1' });
  const b = await rogue(n, { from: '127.0.74.1' });
  a.send(tipOf(h));
  b.send(tipOf(y));
  await settled(() => asks(a) === 1 && asks(b) === 1, 'both asked for headers');
  a.send(headersOf(h, base + 1));
  await settled(() => {
    n.log.free();
    // (The short wait for b's headers is over as soon as a's have been read.)
    if (n.peers.sync.grace !== null && blockAsks(a).length === 0) time.to(time.ms + 30);
    return blockAsks(a).length === 1;
  }, 'the first run is followed');
  // (The blocks are as their headers name them; the spend's proof is one this node refuses.)
  serving(h, [a])();
  await settled(() => n.log.held.length === 1, 'the seats handed over');
  assert.deepEqual(n.log.later.at(-1).headers, h.node.serve(base + 1).seats.map((seat) => seat.header));
  assert.deepEqual([n.log.later.length - lists, n.peers.checkTime.cost.cur], [3, 0], 'two slices of headers, and the seats');
  // b's headers come while the seats are hashed: their first slice waits. The seats take 300 ms.
  b.send(headersOf(y, base + 1));
  await readAll([a, b]);
  assert.deepEqual([n.log.held.length, gate.lists.length], [1, 0]);
  time.to(time.ms + 300);
  n.log.free();
  await settled(() => n.log.held.length === 1, 'the other peer\'s first slice handed over');
  assert.deepEqual(n.log.later.at(-1).headers, y.node.headers(base + 1, base + 1));
  assert.equal(gate.lists.length, 0, 'the proof waits behind it');
  // That slice takes five seconds, and the proof 700 ms.
  time.to(time.ms + 5000);
  n.log.free();
  await settled(() => gate.lists.length === 1, 'the proof handed over');
  assert.deepEqual([gate.lists, n.log.held.length], [[['spend']], 0]);
  time.to(time.ms + 700);
  gate.free();
  await settled(() => a.closed !== null, 'hung up on');
  assert.deepEqual([n.faults(), n.peers.checkTime.cost.cur, busy.most, b.closed], [['sync:spend_proof:refused'], 1000, 1, null]);
});
