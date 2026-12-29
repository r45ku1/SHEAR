// A pool gives work on the chain its own Sentinel node holds. A seed is counted and is told
// the pool's blocks; while the Sentinel node is linked the pool's node does not take a
// chain from a seed. This file holds that through the pool's own start, with a real seed
// that holds a block the Sentinel node has not: the pool stays on its Sentinel node's tip,
// a login's job is on that tip, and the pool goes on with its Sentinel node's next block.
// The developer book is used so that a block costs nothing to mine.
import test from 'node:test';
import assert from 'node:assert/strict';
import { rmSync } from 'node:fs';
import { setTimeout as pause } from 'node:timers/promises';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { peerNode, closePeers, settled, newClock, join, part, same } from '../../crypto/qr_dev/peer_kit.js';
import { rig } from './support/stratum_rig.js';

const pools = [];
const dirs = [];
const socks = [];
test.afterEach(async () => {
  for (const s of socks.splice(0)) s.destroy();
  for (const live of pools.splice(0)) await live.close();
  await closePeers();
  for (const d of dirs.splice(0)) rmSync(d, { recursive: true, force: true });
});
const hex = (b) => Buffer.from(b).toString('hex');

test('a seed that holds a block its Sentinel node has not: the pool stays on its Sentinel node\'s tip, a login\'s job is on it, and the node\'s next block is followed', async () => {
  const { startShearPool } = await import('../src/shear_boot.js');
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 3; i++) up.mine();
  // The seed has the Sentinel node's chain and two blocks of its own on it.
  const seed = await peerNode(clock);
  await join(seed, up);
  await settled(() => same(seed, up), 'one chain');
  await part(seed, up);
  seed.mine();
  seed.mine();
  const live = await startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port: up.port }, seeds: [{ host: '127.0.0.1', port: seed.port }], clock });
  pools.push(live);
  await settled(() => live.peers.list().length === 2 && live.node.height >= up.node.height && live.ready(), 'the pool with both, level with its node');
  // (Time for a chain to be taken from the seed, were it asked for one.)
  await pause(3000);
  assert.deepEqual([live.node.height, hex(live.node.tip.id)], [up.node.height, hex(up.node.tip.id)]);
  assert.equal(live.peers.checkingAhead(), false);
  const r = await rig(live, { name: 'Rig_Seed-01', socks, dirs });
  assert.equal(r.login.job.prev, hex(up.node.tip.id));
  // The Sentinel node's next block: the pool is on it, though the seed's chain has more work.
  up.mine();
  await settled(() => hex(live.node.tip.id) === hex(up.node.tip.id) && live.ready(), 'the node\'s next block at the pool');
  assert.ok(seed.node.work > live.node.work);
  // The seed is a peer still, at no fault.
  assert.equal(live.peers.list().length, 2);
});

test('a seed that mines a block and gives it fresh: the pool stays on its Sentinel node\'s tip, a login\'s job is on it, and the seed is counted still', async () => {
  const { startShearPool } = await import('../src/shear_boot.js');
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 3; i++) up.mine();
  const seed = await peerNode(clock);
  await join(seed, up);
  await settled(() => same(seed, up), 'one chain');
  await part(seed, up);
  const live = await startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port: up.port }, seeds: [{ host: '127.0.0.1', port: seed.port }], clock });
  pools.push(live);
  await settled(() => live.peers.list().length === 2 && live.node.height === 3 && live.ready(), 'the pool with both, level');
  seed.mine();
  await settled(() => live.peers.list().some((p) => p.height === 4), 'the seed\'s word of its block at the pool');
  // (Time for the block to be read and taken, were it read: that took up to 2 s here.)
  await pause(3000);
  assert.deepEqual([live.node.height, hex(live.node.tip.id), live.ready()], [3, hex(up.node.tip.id), true]);
  const r = await rig(live, { name: 'Rig_Seed-02', socks, dirs });
  assert.equal(r.login.job.prev, hex(up.node.tip.id));
  up.mine();
  await settled(() => hex(live.node.tip.id) === hex(up.node.tip.id) && live.ready(), 'the node\'s next block at the pool');
  assert.equal(live.peers.list().length, 2);
});

test('the pool says once that its seeds are more than 3 blocks above its linked Sentinel node, and once that they are so no more', async () => {
  const { startShearPool, HOLD_BLOCKS } = await import('../src/shear_boot.js');
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 3; i++) up.mine();
  const seed = await peerNode(clock);
  await join(seed, up);
  await settled(() => same(seed, up), 'one chain');
  await part(seed, up);
  const lines = [];
  const live = await startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port: up.port }, seeds: [{ host: '127.0.0.1', port: seed.port }], clock, redialMs: 40, log: (line) => lines.push(line) });
  pools.push(live);
  await settled(() => live.peers.list().length === 2 && live.node.height === 3 && live.ready(), 'the pool with both, level');
  const said = () => lines.filter((l) => l.event === 'seeds_ahead');
  assert.equal(HOLD_BLOCKS, 3);
  // Three blocks above: not yet.
  for (let i = 0; i < 3; i++) seed.mine();
  await settled(() => live.peers.list().some((p) => p.height === 6), 'the seed three above');
  await pause(150);
  assert.deepEqual(said(), []);
  // A fourth: said once, however long it lasts.
  seed.mine();
  await settled(() => said().length === 1, 'said');
  await pause(150);
  assert.deepEqual(said(), [{ event: 'seeds_ahead', blocks: 4 }]);
  assert.deepEqual([live.node.height, live.ready()], [3, true]);
  // The Sentinel node goes on: within three again, said once.
  up.mine();
  await settled(() => said().length === 2, 'said that it is over');
  await pause(150);
  assert.deepEqual(said(), [{ event: 'seeds_ahead', blocks: 4 }, { event: 'seeds_ahead', blocks: 0 }]);
});

test('the line on seeds counts from where the Sentinel node is, though its own word is of a lower block; and the link going is no end of it', async () => {
  const { startShearPool } = await import('../src/shear_boot.js');
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 6; i++) up.mine();
  const lines = [];
  const live = await startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port: up.port }, seeds: [{ host: '127.0.0.1', port: 9 }], clock, redialMs: 40, log: (line) => lines.push(line) });
  pools.push(live);
  await settled(() => live.peers.list().length === 1 && live.node.height === 6 && live.ready(), 'the pool level with its node');
  const said = () => lines.filter((l) => l.event === 'seeds_ahead');
  const list = live.peers.list.bind(live.peers);
  const rows = (ownBelow, seedAbove) => () => [...list().map((p) => ({ ...p, height: live.node.height - ownBelow })), { ...list()[0], key: '127.0.0.9:30303', height: live.node.height + seedAbove }];
  // The Sentinel node's word is four blocks old (the pool found them, and a block that is
  // given is not answered); a seed is at the pool's height. Nothing is ahead.
  live.peers.list = rows(4, 0);
  await pause(200);
  assert.deepEqual(said(), []);
  // The pool four blocks below its Sentinel node (catching up), a seed where that node is: nothing
  // is ahead of the node.
  live.peers.list = rows(-4, 4);
  await pause(200);
  assert.deepEqual(said(), []);
  // A seed four above the pool, and the node with it: said.
  live.peers.list = rows(4, 4);
  await settled(() => said().length === 1, 'said');
  assert.deepEqual(said(), [{ event: 'seeds_ahead', blocks: 4 }]);
  // The link to the Sentinel node goes: that is no end of it, and nothing is said.
  live.peers.list = () => rows(0, 4)().slice(1);
  await pause(200);
  assert.equal(said().length, 1);
  // Once said, only the Sentinel node's own word ends it. Not a block the pool finds meanwhile
  // (the pool a block higher: the node's word five below it, the seed three above it).
  live.peers.list = rows(5, 3);
  await pause(200);
  assert.equal(said().length, 1);
  // Nor the seeds' links going, with the node's word where it was.
  live.peers.list = () => rows(5, 3)().slice(0, 1);
  await pause(200);
  assert.equal(said().length, 1);
  // Linked, and the seed within three: over.
  live.peers.list = rows(0, 3);
  await settled(() => said().length === 2, 'said that it is over');
  assert.deepEqual(said()[1], { event: 'seeds_ahead', blocks: 0 });
  live.peers.list = list;
});

test('while its seeds stay ahead the pool says so again after a set time, with the count as it is then; once it is over it says no more', async () => {
  const { startShearPool } = await import('../src/shear_boot.js');
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 6; i++) up.mine();
  const lines = [];
  // (When each line on the seeds was written.)
  const at = [];
  const live = await startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port: up.port }, seeds: [{ host: '127.0.0.1', port: 9 }], clock, redialMs: 40, seedsAgainMs: 1000, log: (line) => { lines.push(line); if (line.event === 'seeds_ahead') at.push(performance.now()); } });
  pools.push(live);
  await settled(() => live.peers.list().length === 1 && live.node.height === 6 && live.ready(), 'the pool level with its node');
  const said = () => lines.filter((l) => l.event === 'seeds_ahead');
  const list = live.peers.list.bind(live.peers);
  const rows = (seedAbove) => () => [...list(), { ...list()[0], key: '127.0.0.9:30303', height: live.node.height + seedAbove }];
  live.peers.list = rows(4);
  await settled(() => said().length === 1, 'said');
  // It lasts: said again, and not at every look (a look comes every 40 ms here).
  live.peers.list = rows(6);
  await settled(() => said().length === 2, 'said again');
  assert.deepEqual(said(), [{ event: 'seeds_ahead', blocks: 4 }, { event: 'seeds_ahead', blocks: 6 }]);
  // Not before the set time was over, counted from the line before; and after it not at the
  // next looks either: the time is counted anew from each line.
  assert.ok(at[1] - at[0] >= 990, `said again after ${Math.round(at[1] - at[0])} ms`);
  await pause(200);
  assert.equal(said().length, 2);
  // The seed names no more than the node now (its height was its own word): that alone is no
  // end of it, and nothing is said. The node's next block is: said once, and then no more.
  live.peers.list = rows(0);
  await pause(600);
  assert.equal(said().length, 2);
  up.mine();
  await settled(() => said().length === 3, 'said that it is over');
  assert.deepEqual(said()[2], { event: 'seeds_ahead', blocks: 0 });
  await pause(900);
  assert.equal(said().length, 3);
  live.peers.list = list;
});

test('the line on seeds is not ended by the link of the seed ahead going while another seed stays; it is ended when the Sentinel node itself goes on', async () => {
  const { startShearPool } = await import('../src/shear_boot.js');
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 6; i++) up.mine();
  const lines = [];
  const live = await startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port: up.port }, seeds: [{ host: '127.0.0.1', port: 9 }], clock, redialMs: 40, seedsAgainMs: 300, log: (line) => lines.push(line) });
  pools.push(live);
  await settled(() => live.peers.list().length === 1 && live.node.height === 6 && live.ready(), 'the pool level with its node');
  const said = () => lines.filter((l) => l.event === 'seeds_ahead');
  const list = live.peers.list.bind(live.peers);
  // The Sentinel node's own row, and two seeds: `ahead` blocks above it (or gone), and one level
  // with it.
  const rows = (ahead) => () => [...list(), ...(ahead === null ? [] : [{ ...list()[0], key: '127.0.0.9:30303', height: live.node.height + ahead }]), { ...list()[0], key: '127.0.0.8:30303', height: live.node.height }];
  live.peers.list = rows(4);
  await settled(() => said().length === 1, 'said');
  // The seed that was ahead goes; the other stays, level with the node. The node has not moved:
  // nothing ends, and nothing is said again either (no linked seed is ahead to be counted).
  live.peers.list = rows(null);
  await pause(700);
  assert.deepEqual(said(), [{ event: 'seeds_ahead', blocks: 4 }]);
  // The Sentinel node goes on by a block: its own word, and no linked seed above it. Over.
  up.mine();
  await settled(() => said().length === 2, 'said that it is over');
  assert.deepEqual(said()[1], { event: 'seeds_ahead', blocks: 0 });
  await pause(500);
  assert.equal(said().length, 2);
  live.peers.list = list;
});

test('the line on seeds is ended by the Sentinel node going on, with no seed linked at all', async () => {
  const { startShearPool } = await import('../src/shear_boot.js');
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 6; i++) up.mine();
  const lines = [];
  const live = await startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port: up.port }, seeds: [{ host: '127.0.0.1', port: 9 }], clock, redialMs: 40, log: (line) => lines.push(line) });
  pools.push(live);
  await settled(() => live.peers.list().length === 1 && live.node.height === 6 && live.ready(), 'the pool level with its node');
  const said = () => lines.filter((l) => l.event === 'seeds_ahead');
  const list = live.peers.list.bind(live.peers);
  live.peers.list = () => [...list(), { ...list()[0], key: '127.0.0.9:30303', height: live.node.height + 4 }];
  await settled(() => said().length === 1, 'said');
  // Its only seed goes, the node where it was: no end. Then the node's next block: over.
  live.peers.list = list;
  await pause(300);
  assert.equal(said().length, 1);
  up.mine();
  await settled(() => said().length === 2, 'said that it is over');
  assert.deepEqual(said()[1], { event: 'seeds_ahead', blocks: 0 });
});

test('with the link to its Sentinel node gone the pool\'s node takes the seed\'s chain, as any node would', async () => {
  const { startShearPool } = await import('../src/shear_boot.js');
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 3; i++) up.mine();
  const seed = await peerNode(clock);
  await join(seed, up);
  await settled(() => same(seed, up), 'one chain');
  await part(seed, up);
  const live = await startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port: up.port }, seeds: [{ host: '127.0.0.1', port: seed.port }], clock });
  pools.push(live);
  await settled(() => live.peers.list().length === 2 && live.node.height === 3 && live.ready(), 'the pool with both, level');
  await up.peers.close();
  await settled(() => live.peers.list().length === 1, 'the link to the Sentinel node gone');
  seed.mine();
  seed.mine();
  await settled(() => hex(live.node.tip.id) === hex(seed.node.tip.id), 'the seed\'s chain at the pool');
});
