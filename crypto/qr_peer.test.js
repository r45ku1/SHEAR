// Node to node over the real link on this machine (crypto/qr/peer.js): greeting, sync of
// headers and blocks (whole and without proofs), fork choice across peers, and what happens to
// a peer that sends what no honest node sends. Every node here is a real QNode with its own
// QPeers, talking over loopback sockets through the encrypted link.
import test from 'node:test';
import assert from 'node:assert/strict';
import { networkInterfaces } from 'node:os';

import { PEER, PEER_MSG as T, peerFrame, peerSay } from './qr/peer.js';
import { PROOF_PRUNE_DEPTH, decodeHeader } from './qr/block.js';
import { meetsWork, blockWork } from './qr/share_dag.js';
import { attackServed, attackHeader, devShareHash } from './qr/dev_kit.js';
import { pause, settled, stateOf, same, newClock, closePeers, peerNode as node, join, part, rogue, mark, thrownOut } from './qr_dev/peer_kit.js';

test.after(closePeers);

test('nodes greet, a mined block reaches every node along a line of peers, and all are the same node', async () => {
  const clock = newClock();
  const [a, b, c] = [await node(clock), await node(clock), await node(clock)];
  await join(a, b);
  await join(b, c);
  assert.deepEqual(a.peers.list(), [{ key: b.key, outbound: true, height: 0, work: 0n }]);
  assert.deepEqual(b.peers.list().map((p) => [p.key, p.outbound]).sort(), [[a.key, false], [c.key, true]].sort());
  for (let i = 0; i < 6; i++) a.mine();
  await settled(() => same(a, c), 'the far node at the tip');
  assert.ok(same(a, b));
  assert.equal(c.node.height, 6);
  // And the other way: any node may mine.
  c.mine();
  await settled(() => same(a, c), 'all at 7');
  b.mine();
  await settled(() => same(a, b) && same(b, c) && a.node.height === 8, 'all at 8');
  // A node tells its peers where it is: each knows the others' tip.
  await settled(() => a.peers.list()[0].height === 8 && a.peers.list()[0].work === a.node.work, 'tips known');
  assert.deepEqual([a.faults(), b.faults(), c.faults()], [[], [], []]);
  // The same peer is not connected twice, and a node does not connect to itself.
  assert.equal(await a.peers.connect('127.0.0.1', b.port), null);
  assert.equal(await a.peers.connect('127.0.0.1', a.port), null);
  await pause(50);
  assert.deepEqual(a.faults(), []);
  assert.equal(a.peers.list().length, 1);
  assert.deepEqual(a.events.filter((e) => e.type === 'closed').map((e) => e.reason).sort(), ['self', 'self']);
});

test('a new node syncs a chain from a peer in parts, and a node that fell behind catches up', async () => {
  const clock = newClock();
  // What it asks for is not counted against what a peer may send: the bound is far below the
  // chain's length here.
  const small = { maxHeaders: 16, maxBlocksAsk: 4, msgBurst: 20, msgsPerSec: 1 };
  const a = await node(clock, { limits: small });
  for (let i = 0; i < 45; i++) a.mine();
  const b = await node(clock, { limits: small });
  await join(b, a);
  await settled(() => same(a, b), 'synced');
  const syncs = b.events.filter((e) => e.type === 'sync');
  assert.deepEqual(syncs, [{ type: 'sync', key: a.key, ok: true, reason: undefined, mode: 'extend', height: 45 }]);
  for (let h = 1; h <= 45; h++) assert.deepEqual(b.node.block(h), a.node.block(h));
  // It fell behind while it was away, and catches up when it is back.
  await part(a, b);
  for (let i = 0; i < 9; i++) a.mine();
  await join(b, a);
  await settled(() => same(a, b), 'caught up');
  assert.equal(b.node.height, 54);
  assert.deepEqual([a.faults(), b.faults()], [[], []]);
});

test('two sides of a split each mine; when they meet, every node goes over to the chain with the most work', async () => {
  const clock = newClock();
  const [a, b, c] = [await node(clock), await node(clock), await node(clock)];
  await join(a, b);
  await join(b, c);
  for (let i = 0; i < 5; i++) a.mine();
  await settled(() => same(a, c), 'common chain');
  const common = a.node.tip.id;
  // The split: a alone, b and c together.
  await part(a, b);
  for (let i = 0; i < 3; i++) a.mine();
  for (let i = 0; i < 6; i++) b.mine();
  await settled(() => same(b, c), 'the heavier side agrees');
  assert.equal(a.node.height, 8);
  assert.equal(c.node.height, 11);
  assert.equal(a.node.block(5).id.equals(common) && c.node.block(5).id.equals(common), true);
  assert.equal(a.node.block(6).id.equals(c.node.block(6).id), false);
  // They meet again. No block is mined after: the node with less work moves by itself.
  await join(a, b);
  await settled(() => same(a, b), 'the lighter side went over');
  assert.ok(same(a, c));
  assert.equal(a.node.height, 11);
  assert.deepEqual(a.events.filter((e) => e.type === 'sync').map((e) => [e.ok, e.mode]), [[true, 'branch']]);
  assert.equal(a.node.halted, null);
  // The heavier side did not move, and no one is at fault.
  assert.deepEqual(b.events.filter((e) => e.type === 'sync'), []);
  assert.deepEqual([a.faults(), b.faults(), c.faults()], [[], [], []]);
  // Equal work: each side stays where it is until one block more decides it.
  await part(a, b);
  a.mine();
  b.mine();
  await settled(() => same(b, c), 'b and c');
  await join(a, b);
  await pause(100);
  assert.equal(same(a, b), false);
  assert.equal(a.node.work, b.node.work);
  a.mine();
  await settled(() => same(a, b) && same(a, c), 'decided');
  assert.equal(c.node.height, 13);
  assert.deepEqual([a.faults(), b.faults(), c.faults()], [[], [], []]);
});

test('a new node takes a long chain from a peer that keeps old blocks without proofs, and checks only the proofs that are there', async () => {
  const clock = newClock();
  const a = await node(clock);
  // Three claims and a spend near the start of the chain, one more spend near its tip.
  const { miner } = a;
  const coins = a.fund(3);
  const claimed = { height: a.node.height };
  while (a.node.block(claimed.height).body.items.length !== 3) claimed.height -= 1;
  const send = (tx) => {
    assert.deepEqual(a.node.submitTx(tx), { ok: true });
    assert.equal(miner.mineIn([tx], { pool: true }).txs.length, 1);
    const height = a.node.height;
    miner.settle();
    return { height };
  };
  const spend = (coin) => a.spend(coin);
  const early = send(spend(coins[0]));
  // What the early blocks weigh on the wire, while the peer still holds their four proofs.
  const weigh = (heights) => heights.reduce((sum, h) => sum + peerFrame(peerSay.block(h, a.node.serve(h))).length, 0);
  const earlyWhole = weigh([claimed.height, early.height]);
  while (a.node.height < early.height + PROOF_PRUNE_DEPTH + 20) miner.mine({ pool: true });
  const late = send(spend(coins[1]));
  const top = a.node.height;
  const deep = top - PROOF_PRUNE_DEPTH;
  assert.ok(early.height <= deep && late.height > deep);
  // The node pruned them by itself as its tip moved (C-1194).
  assert.equal(a.node.store.prunedTo(), deep);

  const b = await node(clock);
  await join(b, a);
  await settled(() => same(a, b), 'synced', 120_000);
  assert.deepEqual(b.events.filter((e) => e.type === 'sync').map((e) => [e.ok, e.mode, e.height]), [[true, 'extend', top]]);
  assert.equal(b.node.store.prunedTo(), deep);
  for (const h of [1, claimed.height, early.height, deep, deep + 1, late.height, top]) assert.deepEqual(b.node.block(h), a.node.block(h));
  assert.equal(b.node.block(deep).body.proofRoot.length, 48);
  assert.equal(b.node.block(deep + 1).body.proofRoot, undefined);
  // Only what is needed came over the link: a greeting, the headers, and each block once, as
  // the peer holds it. The early blocks came without their proofs, and the one proof that came
  // (the late spend's) is the one proof the new node checked.
  assert.equal(b.node.block(early.height).body.items[0].proof, undefined);
  assert.ok(weigh([claimed.height, early.height]) < earlyWhole);
  const all = Array.from({ length: top }, (_, i) => i + 1);
  const greeting = { t: T.hello, v: PEER.version, genesis: a.node.genesis.id, tip: a.node.tip.id, height: top, work: a.node.work, port: a.port, nonce: Buffer.alloc(8) };
  assert.deepEqual(b.peers.stats.framesIn, top + 2);
  assert.equal(b.peers.stats.bytesIn, peerFrame(greeting).length + peerFrame({ t: T.headers, from: 1, headers: a.node.headers(1, top) }).length + weigh(all));
  assert.equal(b.calls.n, 1);
  // The coin the late spend left is the new node's to check a spend of: a spend of the third
  // coin, built on the peer, is taken by the new node as by the peer.
  const next = spend(coins[2]);
  assert.deepEqual(b.node.submitTx(next), { ok: true });
  // A node with a short chain of its own that forks at genesis: the peer cannot show it those
  // old blocks whole, so the long chain is taken in place of its own, whole or not at all.
  const c = await node(clock);
  for (let i = 0; i < 3; i++) c.mine();
  const own = c.node.tip.id;
  await join(c, a);
  await settled(() => same(a, c), 'the long chain taken', 120_000);
  assert.equal(c.node.tip.id.equals(own), false);
  assert.deepEqual(c.events.filter((e) => e.type === 'sync').map((e) => [e.ok, e.mode]).slice(-1), [[true, 'replace']]);
  // The same at a node that has the first blocks of the long chain and then its own.
  const e = await node(clock);
  assert.equal(e.node.syncChain(a.node.headers(1, a.node.height), (height) => a.node.serve(height), { take: 3 }).ok, true);
  for (let i = 0; i < 3; i++) e.mine();
  await join(e, a);
  await settled(() => same(a, e), 'the long chain taken', 120_000);
  assert.deepEqual(e.events.filter((x) => x.type === 'sync').map((x) => [x.ok, x.mode]), [[true, 'replace']]);
  // The blocks of a chain taken so are held until all have come, and count with its headers
  // against what a sync may hold: with room for the headers and a little more, the sync
  // ends when the blocks pass it. No peer is at fault, and the node keeps its own chain.
  const d = await node(clock, { limits: { syncBufferBytes: 128 * top + 2000 } });
  for (let i = 0; i < 3; i++) d.mine();
  const kept = d.node.tip.id;
  await join(d, a);
  const ended = () => d.events.filter((e) => e.type === 'sync').slice(-1);
  await settled(() => ended()[0]?.mode === 'replace', 'the sync that would take the chain whole ended', 120_000);
  assert.deepEqual([ended().map((e) => [e.ok, e.reason]), d.node.tip.id.equals(kept), d.faults()], [[[false, 'sync_too_large']], true, []]);
  assert.deepEqual([a.faults(), b.faults(), c.faults()], [[], [], []]);
});

test('bytes and messages no honest node sends: the peer is hung up on, and the node is untouched', async () => {
  const clock = newClock();
  const n = await node(clock, { limits: { msgBurst: 40, msgsPerSec: 1, requestMs: 2000, maxFrame: 8192 } });
  for (let i = 0; i < 3; i++) n.mine();
  const before = mark(n);
  const tip = { tip: n.node.tip.id, height: 3, work: n.node.work };

  // Not an encoded value at all; an encoded value that is no message; a message with one key
  // too many, one too few, or a value of the wrong kind.
  const cases = {
    wire: (r) => r.raw(Buffer.from('not a message')),
    shape: (r) => r.send({ t: 99 }),
    'shape ': (r) => r.send({ t: T.tip, ...tip, more: 1 }),
    'shape  ': (r) => r.send({ t: T.tip, tip: tip.tip, height: 3 }),
    'shape   ': (r) => r.send({ t: T.tip, ...tip, work: 5 }),
    'shape    ': (r) => r.send([1, 2, 3]),
    'shape     ': (r) => r.send({ t: T.getBlocks, from: 1, count: PEER.maxBlocksAsk + 1, bytes: 1 }),
    'shape      ': (r) => r.send({ t: T.getBlocks, from: 1, count: 0, bytes: 1 }),
    hello_twice: (r) => r.hello(),
    unasked_headers: (r) => r.send({ t: T.headers, from: 1, headers: [] }),
    unasked_block: (r) => r.send(peerSay.block(1, n.node.serve(1))),
    unasked_parts: (r) => r.send(peerSay.parts(n.node.tip.id, [], [])),
    unasked_gone: (r) => r.send({ t: T.gone, what: T.getBlocks }),
  };
  for (const [reason, act] of Object.entries(cases)) {
    const r = await rogue(n);
    act(r);
    await thrownOut(n, r, reason.trim(), before);
  }
  // Before its hello a peer may say nothing else; a peer of another chain is hung up on.
  const early = await rogue(n, { greet: false });
  early.send({ t: T.tip, ...tip });
  await thrownOut(n, early, 'before_hello', before);
  const other = await rogue(n, { greet: false });
  other.hello({ genesis: Buffer.alloc(48, 1) });
  await thrownOut(n, other, 'genesis', before);
  // A frame above the bound never arrives as a message: the link ends, and the peer is hung up on.
  const big = await rogue(n);
  big.raw(Buffer.alloc(8193));
  await settled(() => big.closed !== null, 'dropped');
  assert.deepEqual(n.events.filter((e) => e.type === 'closed').slice(-1), [{ type: 'closed', key: big.key, reason: 'qr_link_frame_size' }]);
  assert.ok(stateOf(n.node).equals(before.state));
  const tooMany = await rogue(n);
  // More messages than a peer may send in a stretch of time.
  for (let i = 0; i < 60; i++) tooMany.send({ t: T.tip, ...tip });
  await thrownOut(n, tooMany, 'rate', before);
  // What a peer asks for honestly, it gets: headers and blocks as the node holds them.
  const fair = await rogue(n);
  fair.send({ t: T.getHeaders, locator: [{ height: 0, id: n.node.genesis.id }] });
  fair.send({ t: T.getBlocks, from: 2, count: 2, bytes: PEER.askBytes });
  fair.send({ t: T.getBlocks, from: 3, count: 2, bytes: PEER.askBytes });
  await settled(() => fair.asked(T.block).length === 3 && fair.asked(T.gone).length === 1, 'served');
  assert.deepEqual(fair.asked(T.headers), [{ t: T.headers, from: 1, headers: n.node.headers(1, 3) }]);
  assert.deepEqual(fair.asked(T.block).map((m) => m.height), [2, 3, 3]);
  assert.equal(fair.closed, null);
  assert.ok(stateOf(n.node).equals(before.state));
});

test('a peer that names more work than it can show does not keep a node from the chain with the most work', async () => {
  const clock = newClock();
  const honest = await node(clock);
  for (let i = 0; i < 12; i++) honest.mine();
  const light = await node(clock);
  for (let i = 0; i < 4; i++) light.mine();
  const huge = 1n << 200n;

  // Says it has the most work, and answers nothing.
  const n1 = await node(clock, { limits: { requestMs: 2000 } });
  const silent = await rogue(n1, { hello: { work: huge, height: 1_000_000 } });
  await settled(() => silent.asked(T.getHeaders).length === 1, 'asked for headers');
  await join(n1, honest);
  await thrownOut(n1, silent, 'no_headers');
  await settled(() => same(n1, honest), 'on the honest chain');

  // Says it has the most work, and shows headers that do not join up, or no headers.
  for (const [reason, headers] of [['header_prev', [...honest.node.headers(1, 3), honest.node.headers(5, 5)[0]]], ['work_not_delivered', []], ['headers_from', null]]) {
    const n = await node(clock);
    const r = await rogue(n, { hello: { work: huge, height: 50 } });
    await settled(() => r.asked(T.getHeaders).length === 1, 'asked');
    r.send({ t: T.headers, from: headers === null ? 9 : 1, headers: headers ?? [] });
    await thrownOut(n, r, reason, { state: stateOf(n.node), height: 0 });
  }

  // Says it has the most work, and shows the headers of a real chain that has less: the
  // run is whole and short of the work named, so the peer is dropped for what it did not
  // show before a block of it is asked for (C-867 item 1), and the node then takes the
  // honest chain.
  const n2 = await node(clock, { limits: { requestMs: 2000 } });
  const liar = await rogue(n2, { hello: { work: huge, height: 4, tip: light.node.tip.id } });
  await settled(() => liar.asked(T.getHeaders).length === 1, 'asked');
  liar.send({ t: T.headers, from: 1, headers: light.node.headers(1, 4) });
  await thrownOut(n2, liar, 'work_not_delivered', { state: stateOf(n2.node), height: 0 });
  assert.equal(liar.asked(T.getBlocks).length, 0);
  await join(n2, honest);
  await settled(() => same(n2, honest), 'on the heavier chain');

  // A node asks every peer it dialled that names more work than it has: while a peer that
  // answers nothing is waited for, a light peer and the honest peer are dialled, and the node
  // is on the honest chain long before the silent one's time is out (it may take the light
  // chain on the way, when that peer's headers come first).
  const n4 = await node(clock, { limits: { requestMs: 2000 } });
  const mute = await rogue(n4, { hello: { work: huge, height: 1_000_000 } });
  await settled(() => mute.asked(T.getHeaders).length === 1, 'asked for headers');
  await join(n4, light);
  await join(n4, honest);
  await settled(() => same(n4, honest), 'on the honest chain', 1500);
  assert.deepEqual([mute.closed, n4.faults()], [null, []]);
  const syncs = n4.events.filter((e) => e.type === 'sync').map((e) => [e.key, e.ok, e.height]);
  assert.deepEqual([syncs.at(-1), syncs.every(([key, ok]) => ok && key !== mute.key)], [[honest.key, true, 12], true]);
  await thrownOut(n4, mute, 'no_headers');

  // A node on the honest chain is not moved by a lighter chain, whatever its peer says.
  const n3 = await node(clock, { limits: { requestMs: 2000 } });
  await join(n3, honest);
  await settled(() => same(n3, honest), 'synced');
  const at = mark(n3);
  const pusher = await rogue(n3, { hello: { work: huge, height: 4, tip: light.node.tip.id } });
  await settled(() => pusher.asked(T.getHeaders).length === 1, 'asked');
  pusher.send({ t: T.headers, from: 1, headers: light.node.headers(1, 4) });
  await thrownOut(n3, pusher, 'work_not_delivered');
  assert.equal(pusher.asked(T.getBlocks).length, 0);
  assert.ok(stateOf(n3.node).equals(at.state));
  assert.ok(same(n3, honest));
});

test('a chain this node cannot judge yet: its peer is not hung up on, and is not asked over and over', async () => {
  const clock = newClock();
  const honest = await node(clock);
  for (let i = 0; i < 200; i++) honest.mine();
  // A node whose clock is hours behind: the chain's blocks are from its future.
  const slow = { behind: true, get ms() { return this.behind ? 1_800_000_000_000n : clock.ms; } };
  const n = await node(slow);
  await join(n, honest);
  await settled(() => n.events.some((e) => e.type === 'sync'), 'tried');
  await pause(150);
  assert.deepEqual(n.events.filter((e) => e.type === 'sync'), [{ type: 'sync', key: honest.key, ok: false, reason: 'block_time_ahead', mode: null, height: 0 }]);
  // It was judged on the headers alone: no block was asked for.
  assert.equal(honest.peers.stats.framesOut < 6, true);
  assert.deepEqual(n.faults(), []);
  assert.deepEqual(n.peers.list().map((p) => p.key), [honest.key]);
  assert.equal(n.node.height, 0);
  // Its clock is right again, and the peer's tip moves: now it takes the chain.
  slow.behind = false;
  honest.mine();
  await settled(() => same(n, honest), 'synced');
  assert.deepEqual([n.faults(), honest.faults()], [[], []]);
});

test('a block changed on the way is refused before it is held, its sender is hung up on, and the real block is still taken', async () => {
  const clock = newClock();
  const honest = await node(clock);
  for (let i = 0; i < 6; i++) honest.mine();
  const bends = {
    'sync:malformed:qr_body_parts': (served) => attackServed(served, 'template', (t) => ({ ...t, more: Buffer.alloc(8) })),
    'sync:share_coinbase': (served) => attackServed(served, 'template.noteRoot', () => Buffer.alloc(48, 3)),
    'sync:share_coinbase ': (served) => attackServed(served, 'coinbase.commitment', () => Buffer.alloc(48, 3)),
  };
  for (const [reason, bend] of Object.entries(bends)) {
    const n = await node(clock);
    const r = await rogue(n, { hello: { work: honest.node.work, height: 6, tip: honest.node.tip.id } });
    await settled(() => r.asked(T.getHeaders).length === 1, 'asked');
    r.send({ t: T.headers, from: 1, headers: honest.node.headers(1, 6) });
    await settled(() => r.asked(T.getBlocks).length === 1, 'asked for blocks');
    const start = { state: stateOf(n.node) };
    for (let h = 1; h <= 6; h++) r.send(peerSay.block(h, h === 3 ? bend(honest.node.serve(h)) : honest.node.serve(h)));
    await thrownOut(n, r, reason.trim(), { state: start.state, height: 0 });
    // The real chain, from an honest peer, is taken: nothing of the bad copy stands in its way.
    await join(n, honest);
    await settled(() => same(n, honest), `on the chain after ${reason}`);
  }
});

test('headers are judged before a block of their chain is asked for: each joins, has the difficulty of the rule and shows its work, and no more are taken than the peer named or the clock allows', async () => {
  const clock = newClock();
  const honest = await node(clock);
  for (let i = 0; i < 12; i++) honest.mine();
  const huge = 1n << 200n;
  const real = honest.node.headers(1, 12);
  // A header with another difficulty than the rule gives, and one whose work is not done.
  let missed = real[1];
  for (let n = 1n; meetsWork(devShareHash(missed), blockWork(decodeHeader(missed).bits)); n += 1n) missed = attackHeader(real[1], 'nonce', () => n);
  const bad = {
    share_bits: [real[0], attackHeader(real[1], 'bits', (bits) => bits + 1), real[2]],
    block_work: [real[0], missed],
    share_time: [real[0], attackHeader(real[1], 'timeMs', () => decodeHeader(real[0]).timeMs)],
    header_prev: [real[0], real[2]],
    'malformed:qr_header_version': [attackHeader(real[0], 'version', (v) => v + 1)],
  };
  for (const [reason, headers] of Object.entries(bad)) {
    const n = await node(clock);
    // (The work of headers is looked at only where they state as much as their peer named.)
    const r = await rogue(n, { hello: { work: reason === 'block_work' ? honest.node.store.head(2).work : huge, height: 12 } });
    await settled(() => r.asked(T.getHeaders).length === 1, 'asked');
    r.send({ t: T.headers, from: 1, headers });
    await thrownOut(n, r, reason, { state: stateOf(n.node), height: 0 });
    // Refused on the headers alone: no block was asked for.
    assert.equal(r.asked(T.getBlocks).length, 0);
  }
  // More headers than the height the peer named.
  const n1 = await node(clock);
  const over = await rogue(n1, { hello: { work: huge, height: 3 } });
  await settled(() => over.asked(T.getHeaders).length === 1, 'asked');
  over.send({ t: T.headers, from: 1, headers: real.slice(0, 4) });
  await thrownOut(n1, over, 'headers_too_many', { state: stateOf(n1.node), height: 0 });
  assert.equal(over.asked(T.getBlocks).length, 0);
  // More headers than their times allow: a chain of blocks one second apart, twelve of them in
  // the time of none, to a node that allows two beyond what the time since genesis gives.
  const fastClock = newClock();
  const fast = await node(fastClock);
  for (let i = 0; i < 12; i++) fast.mine({ gapMs: 1_000n });
  const strict = await node(fastClock, { limits: { headerSlack: 2 } });
  await strict.peers.connect('127.0.0.1', fast.port);
  await settled(() => strict.faults().length === 1, 'the fast chain refused');
  assert.deepEqual([strict.faults(), strict.node.height], [['headers_too_many'], 0]);
  // With the allowance a node has by default the same chain is taken.
  const easy = await node(fastClock);
  await join(easy, fast);
  await settled(() => same(easy, fast), 'the fast chain taken');
  // Headers count against what a peer may send in bytes; the blocks a node asked for do not.
  const tight = await node(clock, { limits: { byteBurst: 1200, bytesPerSec: 1 } });
  await tight.peers.connect('127.0.0.1', honest.port);
  await settled(() => tight.faults().length === 1, 'the headers counted');
  assert.deepEqual([tight.faults(), tight.node.height], [['rate'], 0]);
  const room = await node(clock, { limits: { byteBurst: 2500, bytesPerSec: 1 } });
  await join(room, honest);
  await settled(() => same(room, honest), 'synced within the allowance');
  assert.ok(room.peers.stats.bytesIn > 2500);
  // Headers count against what a node holds for one sync; too many end it, with no fault.
  const little = await node(clock, { limits: { syncBufferBytes: 1000 } });
  await join(little, honest);
  await settled(() => little.events.some((e) => e.type === 'sync'), 'the sync ended');
  assert.deepEqual([little.events.filter((e) => e.type === 'sync').map((e) => e.reason), little.faults(), little.node.height], [['sync_too_large'], [], 0]);
  assert.deepEqual([room.faults(), honest.faults(), easy.faults(), fast.faults().length], [[], [], [], 0]);
});

test('a greeting names nothing that lasts: a new mark for every connection, and the listening port only to a peer on this machine', async () => {
  // C-852: a node has no identity that lasts. One mark for the whole process, sent in every
  // greeting, told every peer (and anyone they share with) which connections are one node's.
  const clock = newClock();
  const n = await node(clock);
  const taken = [await rogue(n), await rogue(n)];
  const dialled = [await rogue(n, { listen: true }), await rogue(n, { listen: true })];
  const greeting = (r) => r.asked(T.hello)[0];
  await settled(() => [...taken, ...dialled].every(greeting), 'greeted');
  const marks = [...taken, ...dialled].map((r) => greeting(r).nonce.toString('hex'));
  assert.deepEqual([new Set(marks).size, marks.every((m) => m.length === 16)], [4, true]);
  // Its own connection to itself is still known for one, at both ends (and by no other mark).
  assert.equal(await n.peers.connect('127.0.0.1', n.port), null);
  await settled(() => n.events.filter((e) => e.type === 'closed').length === 2, 'both ends closed');
  assert.deepEqual(n.events.filter((e) => e.type === 'closed').map((e) => e.reason), ['self', 'self']);
  // A peer that sends back the mark it was given is no connection of this node to itself.
  const echo = await rogue(n, { greet: false });
  await settled(() => echo.asked(T.hello).length === 1, 'greeted');
  echo.hello({ nonce: greeting(echo).nonce });
  await settled(() => n.peers.list().some((p) => p.key === echo.key), 'taken as a peer');
  // On this machine a greeting names the port the node listens on: peers here are told apart by it.
  assert.deepEqual([...taken, ...dialled].map((r) => greeting(r).port), [n.port, n.port, n.port, n.port]);
  // To a peer at any other address it names none, whichever end dialled.
  const address = Object.values(networkInterfaces()).flat().find((i) => i.family === 'IPv4' && !i.internal)?.address;
  assert.equal(typeof address, 'string', 'this test needs an address of this machine that is not loopback');
  const wide = await node(clock, { host: '0.0.0.0' });
  const far = [await rogue(wide, { via: address }), await rogue(wide, { via: address, listen: true })];
  await settled(() => far.every(greeting), 'greeted');
  assert.deepEqual(far.map((r) => greeting(r).port), [0, 0]);
  // A peer that came from another address is known by that address and the port its
  // connection came from, whatever port it names (C-867 item 8); the peer the node dialled
  // by where it was dialled.
  const sameKeys = (keys) => assert.ok(wide.peers.list().map((p) => p.key).sort().join() === keys.sort().join(), 'the peers there are');
  sameKeys([`${address}/${far[0].socket.localPort}`, `${address}:${far[1].port}`]);
  // So a peer there that names the port of another takes no one's place: not that of the
  // peer that came (before, that one was closed for it: `replaced`), and it is not shut
  // out by the peer the node dialled either (before: `duplicate`).
  const takers = [await rogue(wide, { via: address, hello: { port: far[0].port } }), await rogue(wide, { via: address, hello: { port: far[1].port } })];
  await settled(() => wide.peers.list().length === 4, 'four peers');
  await pause(80);
  sameKeys([`${address}/${far[0].socket.localPort}`, `${address}:${far[1].port}`, ...takers.map((r) => `${address}/${r.socket.localPort}`)]);
  assert.deepEqual([far.map((r) => r.closed), takers.map((r) => r.closed), wide.events.filter((e) => e.type === 'closed').length], [[null, null], [null, null], 0]);
  for (const r of takers) r.socket.destroy();
  await settled(() => wide.peers.list().length === 2, 'two peers');
  // A node there names no port either, as this node does not to it: it is known by its
  // address and the port its connection came from. Two connections from that address are
  // two peers (two nodes behind one address, or one node come again while its old
  // connection lingers: C-864 item 6), and neither is closed for the other.
  const quiet = [await rogue(wide, { via: address, hello: { port: 0 } }), await rogue(wide, { via: address, hello: { port: 0 } })];
  await settled(() => quiet.every((r) => wide.peers.list().some((p) => p.key === `${address}/${r.socket.localPort}`)), 'two peers');
  await pause(80);
  assert.deepEqual([quiet.map((r) => r.closed), wide.peers.list().length], [[null, null], 4]);
  const near = await rogue(wide);
  await settled(() => greeting(near), 'greeted');
  assert.equal(greeting(near).port, wide.port);
  assert.deepEqual([n.faults(), wide.faults()], [[], []]);
});

test('a peer that greets with another protocol version is dropped at its hello: versions 1 and 2 had other wire forms, and no older form is kept', async () => {
  const clock = newClock();
  const n = await node(clock);
  for (const v of [1, 2, 4]) {
    const r = await rogue(n, { greet: false });
    r.hello({ v });
    await settled(() => r.closed !== null || n.peers.list().some((p) => p.key === r.key), 'dropped or taken');
    assert.deepEqual([r.closed !== null, n.events.filter((e) => e.type === 'closed' && e.key === r.key).map((e) => e.reason)], [true, ['version']], `v ${v}`);
  }
  // This version: 3, since a peer is asked for what it holds in the open (getHeld and held,
  // C-1264). Version 2 came with the named list, seat ids in a short form and seats in getParts.
  assert.equal(PEER.version, 3);
  const ok = await rogue(n);
  assert.deepEqual([ok.closed, n.peers.list().some((p) => p.key === ok.key)], [null, true]);
  assert.deepEqual(n.faults(), []);
});
