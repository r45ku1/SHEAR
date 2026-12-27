// The pool's count of the nodes online (`nodesOnline` of GET /api/stats and /api/mempool) is
// of its node's peers that are at its tip. A pool that finds a block gives it to its peers,
// and a block that is given is not answered: the count must still hold the nodes that have
// it, or a pool whose own rigs find the blocks reads its Sentinel node, up and at the tip,
// as not there. A node that is behind, or gone, is not counted.
// The developer book is used so that a block costs nothing to mine.
import test from 'node:test';
import assert from 'node:assert/strict';
import { rmSync } from 'node:fs';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { headerId } from '../../crypto/qr/block.js';
import { peerNode, closePeers, settled, newClock } from '../../crypto/qr_dev/peer_kit.js';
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

const online = async (live, path = '/api/stats') => (await (await fetch(`http://127.0.0.1:${live.statsPort}${path}`)).json()).nodesOnline;

test('a pool that finds the blocks itself counts the nodes it gave them to as online', async () => {
  const { startShearPool } = await import('../src/shear_boot.js');
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 3; i++) up.mine();
  const seed = await peerNode(clock);
  const live = await startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port: up.port }, seeds: [{ host: '127.0.0.1', port: seed.port }], clock, stats: { host: '127.0.0.1', port: 0 } });
  pools.push(live);
  await settled(() => live.ready() && live.peers.list().length === 2 && seed.node.height === 3, 'pool behind its node, with its seed');
  // Both nodes named the tip the pool is on.
  assert.equal(await online(live), 2);

  // The pool's rigs find two blocks, one after the other: every node has each, and none of
  // them says so, since the pool gave it to them.
  for (let n = 1; n <= 2; n++) {
    clock.ms += 90_000n;
    const r = await rig(live, { name: `rig-${n}`, socks, dirs });
    const found = r.block();
    const reply = await r.send(found);
    assert.equal(reply.ok, true, reply.reason);
    await settled(() => live.node.height === 3 + n && up.node.height === 3 + n && seed.node.height === 3 + n, `block ${n} on every node`);
    assert.equal(up.node.tip.id.equals(headerId(found.header)), true);
    assert.equal(seed.node.tip.id.equals(live.node.tip.id), true);
    assert.equal(await online(live), 2, `after block ${n} the pool found`);
    assert.equal(await online(live, '/api/mempool'), 2);
    r.w.sock.destroy();
  }

  // A block from the Sentinel node: it names its tip, the seed is given it by the pool.
  up.mine();
  await settled(() => live.node.height === 6 && seed.node.height === 6, 'the node\'s block on the pool and the seed');
  assert.equal(await online(live), 2);

  // The seed goes away: one node is left at the tip.
  await seed.peers.close();
  await settled(() => live.peers.list().length === 1, 'the seed gone');
  assert.equal(await online(live), 1);
  assert.equal(up.faults().length, 0);
});

test('a node that is behind the pool is not counted, whatever the pool gave it', async () => {
  const { startShearPool } = await import('../src/shear_boot.js');
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 3; i++) up.mine();
  const live = await startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port: up.port }, clock, stats: { host: '127.0.0.1', port: 0 } });
  pools.push(live);
  await settled(() => live.ready(), 'pool behind its node');
  assert.equal(await online(live), 1);
  // A node of another chain's length that the pool is told of as a peer at genesis: a late
  // comer that has not yet taken the chain.
  const late = await peerNode(clock);
  await live.peers.connect('127.0.0.1', late.port, { stem: false });
  await settled(() => live.peers.list().length === 2, 'the late node linked');
  // Read at once, and again when it has caught up.
  const first = await online(live);
  assert.ok(first === 1 || (first === 2 && late.node.height === 3), `counted ${first} with the late node at ${late.node.height}`);
  await settled(() => late.node.height === 3, 'the late node at the tip');
  // Counted once it has named the tip (it says so when its sync is done).
  const end = Date.now() + 20_000;
  let now = await online(live);
  while (now !== 2 && Date.now() < end) {
    await new Promise((done) => setTimeout(done, 25));
    now = await online(live);
  }
  assert.equal(now, 2);
});
