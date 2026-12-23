// The time a header names, by the node's clock, is judged once the header has shown its work
// (crypto/qr/node.js checkHeader, showWork; share_dag.js `alone`): of a new block, of stated headers and
// of a share that comes by itself. One that shows its work and is early is no fault.
import test from 'node:test';
import assert from 'node:assert/strict';

import { PEER_MSG as T, peerSay, shortBlock } from './qr/peer.js';
import { HEADER_AHEAD_MS, blockWork, meetsWork, shareFloorTier, shareTopTier } from './qr/share_dag.js';
import { walletKeys, attackHeader, attackDagShare, honestDagShare, devShareHash } from './qr/dev_kit.js';
import { settled, newClock, closePeers, peerNode, rogue, readAll } from './qr_dev/peer_kit.js';

test.after(closePeers);

const EARLY = [-1_000n, 0n, 1n, 1_000n, 3_600_000n];

// A header like this one that names this time, with the bits the rule gives there, and shows its
// work or does not.
function headerAt(node, header, timeMs, works) {
  const bits = node.dag.bitsRule(node.tip, timeMs);
  const at = attackHeader(attackHeader(header, 'timeMs', () => timeMs), 'bits', () => bits);
  for (let nonce = 0n; ; nonce += 1n) {
    const h = attackHeader(at, 'nonce', () => nonce);
    if (meetsWork(devShareHash(h), blockWork(bits)) === works) return h;
  }
}
async function world() {
  const m = await peerNode(newClock());
  m.fund(1);
  return m;
}
// A node on that chain that counts its hashes.
async function nodeOf(m, opts = {}) {
  const did = { hashes: 0 };
  const shareHash = Object.assign((h) => {
    did.hashes += 1;
    return devShareHash(h);
  }, devShareHash);
  for (const k of Object.getOwnPropertySymbols(devShareHash)) if (!(k in shareHash)) Object.defineProperty(shareHash, k, Object.getOwnPropertyDescriptor(devShareHash, k));
  const n = await peerNode({ ms: m.clock.ms }, { limits: { askHeld: 0, idleMs: 1e9 }, node: { shareHash }, ...opts });
  assert.equal(n.node.syncChain(m.node.headers(1, m.node.height), (height) => m.node.serve(height)).ok, true);
  return Object.assign(n, { did });
}
// What comes of it, to the one that sends it and by the node's own count of its hashes.
async function outcome(n, r, send) {
  n.did.hashes = 0;
  const from = n.events.length;
  await send();
  await readAll([r]);
  const said = n.events.slice(from).filter((e) => e.type === 'sync' || e.type === 'open').map((e) => e.reason);
  return { faults: n.faults(), closed: r.closed !== null, hashes: n.did.hashes, said };
}

test('a new block: its work comes before its time: without it a header is a fault, and one that shows it and is early is none', async () => {
  const m = await world();
  const { block } = m.mine({ limit: m.node.ledger.blockBytesLimit() });
  const run = async (works, early) => {
    const n = await nodeOf(m);
    const linked = attackHeader(block.header, 'prev', () => n.node.tip.id);
    const header = headerAt(n.node, linked, n.clock.ms + HEADER_AHEAD_MS + early, works);
    const r = await rogue(n, { from: '127.0.200.1' });
    return outcome(n, r, () => r.send(shortBlock({ ...block, header }, n.node.proofWire, n.node.height + 1, n.node.work + 1n)));
  };
  for (const early of EARLY) {
    assert.deepEqual(await run(false, early), { faults: ['block:block_work'], closed: true, hashes: 1, said: [] }, `${early} ms past the limit`);
  }
  for (const early of [1n, 3_600_000n]) {
    const { faults, closed, hashes } = await run(true, early);
    assert.deepEqual({ faults, closed, hashes }, { faults: [], closed: false, hashes: 1 }, `${early} ms past it, with its work`);
  }
});

test('the hash of a header that shows no work is kept for nobody: one given at one address is hashed again at another; a mined one is hashed once', async () => {
  const m = await world();
  const { block } = m.mine({ limit: m.node.ledger.blockBytesLimit() });
  const n = await nodeOf(m);
  const junk = headerAt(n.node, attackHeader(block.header, 'prev', () => n.node.tip.id), n.clock.ms + HEADER_AHEAD_MS, false);
  const hashes = (fn) => {
    n.did.hashes = 0;
    const r = fn();
    return [n.did.hashes, r.ok, r.reason];
  };
  for (const from of ['203.0.113.5', '198.51.100.7', '127.0.0.1']) {
    assert.deepEqual(hashes(() => n.node.checkHeader(junk)), [1, false, 'block_work'], from);
    assert.deepEqual(hashes(() => n.node.checkHeaders([junk], n.node.height)), [1, false, 'block_work'], from);
  }
  // Stated, as every sync takes them, and as a block beside the tip.
  let beside;
  for (let nonce = 0n; !beside; nonce += 1n) {
    const header = attackHeader(block.header, 'nonce', () => nonce);
    if (!meetsWork(devShareHash(header), blockWork(n.node.tip.bits))) beside = { ...block, header };
  }
  for (const again of [1, 2]) {
    const { ok, run } = n.node.stateHeaders([junk], n.node.height);
    assert.equal(ok, true);
    assert.deepEqual(hashes(() => n.node.showWork(run, 1)), [1, false, 'block_work'], `stated, ${again}`);
    assert.deepEqual(hashes(() => n.node.acceptBlock(beside)), [1, false, 'block_work'], `beside the tip, ${again}`);
  }
  // By the links: hung up on after a hash, each time.
  for (const from of ['127.0.200.1', '127.0.201.1']) {
    const r = await rogue(n, { from });
    const said = await outcome(n, r, () => r.send(shortBlock({ ...block, header: junk }, n.node.proofWire, n.node.height + 1, n.node.work + 1n)));
    assert.deepEqual([said.closed, said.hashes], [true, 1], from);
  }
  const mined = headerAt(n.node, attackHeader(block.header, 'prev', () => n.node.tip.id), n.clock.ms + HEADER_AHEAD_MS, true);
  assert.deepEqual(hashes(() => n.node.checkHeader(mined)), [1, true, undefined]);
  assert.deepEqual(hashes(() => n.node.checkHeader(mined)), [0, true, undefined], 'kept');
});

test('stated headers: their work comes before their times, also where they state too little; a list that shows it and ends early is no fault, and how many there may be goes by their own times', async () => {
  const m = await world();
  const { block } = m.mine({ limit: m.node.ledger.blockBytesLimit() });
  const run = async (works, early, claims) => {
    const n = await nodeOf(m);
    const linked = attackHeader(block.header, 'prev', () => n.node.tip.id);
    const header = headerAt(n.node, linked, n.clock.ms + HEADER_AHEAD_MS + early, works);
    const r = await rogue(n, { listen: true, hello: { work: claims, height: n.node.height + 1 } });
    await settled(() => r.asked(T.getHeaders).length === 1, 'asked for headers');
    return outcome(n, r, async () => {
      r.send({ t: T.headers, from: n.node.height + 1, headers: [header] });
      await settled(() => r.closed !== null || n.events.some((e) => e.type === 'sync' && e.ok === false) || n.peers.sync === null, 'judged');
    });
  };
  const more = m.node.work + 1n;
  for (const claims of [more, 1n << 200n]) {
    const [first, ...rest] = await Promise.all(EARLY.map((early) => run(false, early, claims)));
    assert.equal(first.closed, true);
    assert.ok(first.hashes <= 1);
    for (const o of rest) assert.deepEqual(o, first);
  }
  // (How many: two for each interval up to the last one's own time. And so many at once from a peer that came.)
  for (const back of [0n, 10_000_000n]) {
    const n = await peerNode({ ms: m.clock.ms - back }, { limits: { askHeld: 0, headerSlack: 2, idleMs: 1e9 } });
    const r = await rogue(n, { listen: true, hello: { work: 1n << 200n, height: m.node.height } });
    await settled(() => r.asked(T.getHeaders).length === 1, 'asked for headers');
    r.send({ t: T.headers, from: 1, headers: m.node.headers(1, m.node.height) });
    await settled(() => r.closed !== null || n.events.some((e) => e.type === 'sync' && e.ok === false) || r.asked(T.getHeaders).length > 1, 'read');
    assert.ok(!n.faults().includes('headers_too_many'), `${back} ms back`);
  }
  for (const listen of [true, false]) {
    const n = await peerNode({ ms: m.clock.ms }, { limits: { askHeld: 0, headersCame: 10, idleMs: 1e9 } });
    const r = await rogue(n, { listen, hello: { work: 1n << 200n, height: m.node.height } });
    await settled(() => r.asked(T.getHeaders).length === 1, 'asked for headers');
    r.send({ t: T.headers, from: 1, headers: m.node.headers(1, 11) });
    // (A peer that came and names more than that is followed no further, and is at no fault for it:
    // an honest one answers a node that far behind with as many.)
    await settled(() => r.closed !== null || r.asked(T.getHeaders).length > 1 || (!listen && n.peers.sync === null), 'read');
    assert.ok(!n.faults().includes('headers_too_many'), listen ? 'dialled' : 'came');
    if (!listen) assert.deepEqual([n.faults(), r.closed, r.asked(T.getHeaders).length, r.asked(T.getBlocks).length, n.node.height], [[], null, 1, 0, 0]);
  }
  const { faults, closed, said } = await run(true, 1n, more);
  assert.deepEqual({ faults, closed, said }, { faults: [], closed: false, said: ['block_time_ahead'] });
});

test('a run of headers that all show their work, some dated ahead of the node\'s clock: once the first has shown its work the run is followed no further, at no fault, and the rest is not hashed', async () => {
  const m = await world();
  const n = await nodeOf(m);
  for (let i = 0; i < 10; i++) m.mine();
  const mid = m.clock.ms;
  for (let i = 0; i < 30; i++) m.mine();
  // The node's clock stands at the tenth of them: the thirty after it are dated ahead.
  n.clock.ms = mid;
  const from = n.node.height + 1;
  const r = await rogue(n, { listen: true, hello: { work: m.node.work, height: m.node.height } });
  await settled(() => r.asked(T.getHeaders).length === 1, 'asked for headers');
  const said = await outcome(n, r, async () => {
    r.send({ t: T.headers, from, headers: m.node.headers(from, m.node.height) });
    await settled(() => r.closed !== null || n.events.some((e) => e.type === 'sync' && e.ok === false) || n.peers.sync === null, 'judged');
  });
  assert.deepEqual([said.faults, said.closed, said.said, n.node.height], [[], false, ['block_time_ahead'], from - 1]);
  assert.equal(said.hashes, 1, 'one header shows its work, and no other is hashed');
  // When their time has come and the peer's tip moves, the same run is followed: its blocks are asked for.
  n.clock.ms = m.clock.ms;
  const before = n.events.length;
  r.send({ t: T.tip, tip: m.node.tip.id, height: m.node.height, work: m.node.work });
  await settled(() => r.asked(T.getHeaders).length === 2, 'asked again');
  r.send({ t: T.headers, from, headers: m.node.headers(from, m.node.height) });
  await settled(() => r.asked(T.getBlocks).length > 0, 'its blocks asked for');
  assert.deepEqual([n.faults(), n.events.slice(before).filter((e) => e.type === 'sync' && e.ok === false).map((e) => e.reason)], [[], []]);
});

test('a share by itself, along the stem or in the open: its work comes before its time: without it a share is a fault, and one that shows it and is early is none and is taken when its time has come', async () => {
  const m = await world();
  for (const stem of [true, false]) {
    const run = async (works, early) => {
      const n = await nodeOf(m);
      const timeMs = n.clock.ms + HEADER_AHEAD_MS + early;
      const made = n.node.candidate({ timeMs, seats: [] });
      assert.equal(made.ok, true, made.reason);
      const opts = { dag: n.node.dag, keys: walletKeys(), tier: shareFloorTier(made.bits), template: made.template, timeMs };
      const share = works ? honestDagShare(opts).wire : attackDagShare({ ...opts, tier: shareTopTier(made.bits) }, 'work', 'unmet').wire;
      const r = await rogue(n, { from: '127.0.201.1' });
      return { n, r, share, said: await outcome(n, r, () => r.send(peerSay.relay('share', share, stem))) };
    };
    const [first, ...rest] = await Promise.all(EARLY.map((early) => run(false, early)));
    assert.deepEqual([first.said.faults, first.said.closed, first.said.hashes], [['share:share_work'], true, 1]);
    for (const o of rest) assert.deepEqual(o.said, first.said);
    const { n, r, share, said } = await run(true, 1n);
    assert.deepEqual([said.faults, said.closed, said.hashes, n.node.shares.size, n.peers.stem.size], [[], false, 1, 0, 0]);
    // (Until then no copy of it is hashed again, whoever sends it, along the stem or in the open.)
    const other = await rogue(n, { from: '127.0.202.1' });
    for (const from of [r, other]) for (const way of [stem, !stem]) from.send(peerSay.relay('share', share, way));
    await readAll([r, other]);
    assert.deepEqual([n.did.hashes, n.faults(), n.node.shares.size, n.peers.stem.size], [1, [], 0, 0], 'no copy is read');
    assert.ok([...n.peers.peers].every((p) => p.later.length === 0), 'nor kept');
    // (And some seconds more, drawn at random: below.)
    n.clock.ms += 15_001n;
    r.send(peerSay.relay('share', share, stem));
    await readAll([r]);
    assert.equal(n.node.shares.size + n.peers.stem.size, 1, 'its time has come');
  }
});

// A peer that came from `address` (every peer of these tests is on this machine: the address is put in the place
// of its own before anything is asked).
async function comes(n, address) {
  const r = await rogue(n);
  [...n.peers.peers].find((p) => p.key === r.key).host = address;
  return r;
}
// An early share, and the node it was made for.
async function early(m, ms, opts) {
  const n = await nodeOf(m, opts);
  const timeMs = n.clock.ms + HEADER_AHEAD_MS + ms;
  const made = n.node.candidate({ timeMs, seats: [] });
  const share = honestDagShare({ dag: n.node.dag, keys: walletKeys(), tier: shareFloorTier(made.bits), template: made.template, timeMs }).wire;
  n.did.hashes = 0;
  return { n, share };
}

test('that a node was given an early share is told to its giver\'s address group alone: one from another place finds it as at a node that never had it', async () => {
  const m = await world();
  for (const stem of [true, false]) {
    const { n, share } = await early(m, 3_600_000n);
    const say = async (r, way = stem) => {
      n.did.hashes = 0;
      r.send(peerSay.relay('share', share, way));
      await readAll([r]);
      return [n.did.hashes, r.closed, n.faults()];
    };
    const hashed = [1, null, []], passed = [0, null, []];
    const first = await comes(n, '198.51.100.7');
    assert.deepEqual([await say(first), await say(first), await say(first, !stem)], [hashed, passed, passed]);
    const near = await comes(n, '198.51.100.9');
    assert.deepEqual(await say(near), passed, 'the same group');
    for (const place of ['203.0.113.5', 'a'.repeat(56) + '.onion', '127.0.0.1']) {
      const far = await comes(n, place);
      assert.deepEqual([await say(far), await say(far)], [hashed, passed], place);
    }
  }
});

test('an early share is passed over for some time more than it is early, drawn for each, so it does not tell the node\'s clock', async () => {
  const m = await world();
  for (const [draw, more] of [[0, 0n], [0.5, 7_500n], [0.999999, 14_999n]]) {
    let on = false;
    const { n, share } = await early(m, 1_000n, { random: () => (on ? draw : 0.5) });
    const r = await rogue(n);
    on = true;
    const hashes = async () => {
      n.did.hashes = 0;
      r.send(peerSay.relay('share', share, false));
      await readAll([r]);
      return n.did.hashes;
    };
    assert.equal(await hashes(), 1);
    n.clock.ms += 999n + more;
    assert.equal(await hashes(), 0, `drawn ${draw}`);
    n.clock.ms += 2n;
    assert.equal(await hashes(), 1);
    assert.equal(n.node.shares.size, 1, 'taken');
  }
});

test('no more than so many early shares are remembered: those whose time has come go first, then the one remembered longest', async () => {
  const m = await world();
  const n = await nodeOf(m, { limits: { askHeld: 0, idleMs: 1e9, stemRejectMax: 2 }, random: () => 0 });
  const of = (ms) => {
    const timeMs = n.clock.ms + HEADER_AHEAD_MS + ms;
    const made = n.node.candidate({ timeMs, seats: [] });
    return honestDagShare({ dag: n.node.dag, keys: walletKeys(), tier: shareFloorTier(made.bits), template: made.template, timeMs }).wire;
  };
  const r = await rogue(n);
  const hashes = async (share) => {
    n.did.hashes = 0;
    r.send(peerSay.relay('share', share, false));
    await readAll([r]);
    return n.did.hashes;
  };
  const [a, b, c, soon, d] = [of(3_600_000n), of(3_600_000n), of(3_600_000n), of(1_000n), of(3_600_000n)];
  assert.deepEqual([await hashes(a), await hashes(b), await hashes(c)], [1, 1, 1]);
  assert.equal(n.peers.ahead.size, 2);
  assert.deepEqual([await hashes(b), await hashes(c)], [0, 0], 'the last two');
  assert.deepEqual([await hashes(soon), await hashes(c)], [1, 0], 'b was remembered longest');
  n.clock.ms += 2_000n;
  assert.equal(await hashes(d), 1);
  assert.deepEqual([await hashes(c), await hashes(d)], [0, 0], 'the one whose time had come went, not c');
  assert.equal(n.peers.ahead.size, 2);
});

test('a share whose header does not read is its giver\'s fault, also while an early one is remembered', async () => {
  const m = await world();
  for (const stem of [true, false]) {
    const { n, share } = await early(m, 3_600_000n);
    const bad = { ...share, header: Buffer.from(share.header) };
    // (The last bytes of a header are reserved: zero.)
    bad.header[bad.header.length - 1] = 1;
    const faultOf = async () => {
      const r = await rogue(n);
      const before = n.faults().length;
      r.send(peerSay.relay('share', bad, stem));
      await settled(() => r.closed !== null, 'hung up on');
      return n.faults().slice(before);
    };
    const clean = await faultOf();
    assert.equal(clean.length, 1, 'control');
    const r = await comes(n, '198.51.100.7');
    r.send(peerSay.relay('share', share, stem));
    await readAll([r]);
    assert.equal(n.did.hashes, 1, 'control: an early one is remembered');
    n.peers.falseUntil.clear();
    assert.deepEqual(await faultOf(), clean);
  }
});

test('in a block and in headers given whole the order is as it was: the time comes first, and costs no hash', async () => {
  const m = await world();
  const { block } = m.mine({ limit: m.node.ledger.blockBytesLimit() });
  const n = await nodeOf(m);
  const header = headerAt(n.node, attackHeader(block.header, 'prev', () => n.node.tip.id), n.clock.ms + HEADER_AHEAD_MS + 1n, false);
  n.did.hashes = 0;
  assert.deepEqual(n.node.checkHeaders([header], n.node.height), { ok: false, reason: 'block_time_ahead', height: n.node.height + 1 });
  assert.equal(n.did.hashes, 0);
});
