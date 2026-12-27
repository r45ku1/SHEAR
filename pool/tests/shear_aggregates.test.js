// The read-only aggregate answers of the pool's stats service (Owner GO C-1185; Technical
// Paper section 6): the public supply figures, the count of waiting transactions, and the
// count of node peers at the tip. Each is read from the pool's node as it is now: a figure is
// never typed in, and no answer holds a worker name, an address, a transaction or a peer.
import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { potRho } from '../../crypto/qr/payout.js';
import { SUPPLY_FIELDS } from '../../crypto/qr/supply.js';
import { honestQClaim } from '../../crypto/qr/dev_kit.js';
import { peerNode, closePeers, settled, newClock } from '../../crypto/qr_dev/peer_kit.js';

const pools = [];
test.afterEach(async () => {
  for (const live of pools.splice(0)) await live.close();
  await closePeers();
});

async function poolOn(up, clock, more = {}) {
  const { startShearPool } = await import('../src/shear_boot.js');
  const live = await startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port: up.port }, clock, stats: { host: '127.0.0.1', port: 0 }, ...more });
  pools.push(live);
  return live;
}
async function get(live, path, method = 'GET') {
  const res = await fetch(`http://127.0.0.1:${live.statsPort}${path}`, { method });
  const text = await res.text();
  return { status: res.status, text, json: JSON.parse(text) };
}
// As `settled`, for a check that reads the service.
async function reached(check, what) {
  const from = Date.now();
  while (!(await check())) {
    if (Date.now() - from > 20_000) throw new Error(`not ${what}`);
    await new Promise((r) => setTimeout(r, 20));
  }
}
const FIGURE = /^(0|[1-9][0-9]*)$/;
const CIRCULATION_KEYS = [
  'book', 'burned', 'circulating', 'difference', 'genesis', 'hashBonusEmitted', 'height', 'lockedReturnAccrued', 'lockedReturnMinted', 'lockedShe',
  'network', 'ok', 'potEmitted', 'proofsChecked', 'proofsUnchecked', 'status', 'tip', 'tipHeight',
];

test('GET /api/mempool counts the waiting transactions and the node peers at the tip, and /api/stats gives the same peer count', async () => {
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 3; i++) up.mine();
  // The pool-wide counts are as they stood when the minute began: the test's clock steps.
  let t = 1_797_811_200_000;
  const live = await poolOn(up, clock, { statsNow: () => t });
  await settled(() => live.node.height === up.node.height, 'pool at its node\'s height');
  let m = await get(live, '/api/mempool');
  assert.equal(m.status, 200);
  assert.deepEqual(m.json, { ok: true, pending: 0, tip: 3, nodesOnline: 1 });
  assert.equal((await get(live, '/api/stats')).json.nodesOnline, 1);
  // A transaction the node holds is counted, and nothing of it is told.
  while (up.miner.credits.length < 8) up.miner.mine({ pool: true });
  up.miner.settle();
  await settled(() => live.node.height === up.node.height, 'pool at the new height');
  const claim = honestQClaim({ ledger: up.node.ledger, shares: up.miner.credits.splice(0, 8), addr: up.keys.address(0).addr, fee: 10n });
  assert.deepEqual(live.node.submitTx(claim.tx), { ok: true });
  m = await get(live, '/api/mempool');
  assert.deepEqual(m.json, { ok: true, pending: 1, tip: live.node.height, nodesOnline: 1 });
  assert.deepEqual(Object.keys(m.json), ['ok', 'pending', 'tip', 'nodesOnline']);
  // The pool's miner connections are not node peers: a worker that logs in changes nothing.
  const sock = net.connect({ host: '127.0.0.1', port: live.port });
  await new Promise((resolve, reject) => {
    sock.once('error', reject);
    sock.once('data', resolve);
    sock.once('connect', () => sock.write(`${JSON.stringify({ worker: 'Rig_Seven-07' })}\n`));
  });
  t += 60_000;
  const stats = (await get(live, '/api/stats')).json;
  assert.equal(stats.connections, 1);
  assert.equal(stats.nodesOnline, 1);
  assert.ok(!(await get(live, '/api/mempool')).text.includes('Rig_Seven'));
  sock.destroy();
  // With the link to its node gone there is no peer.
  await live.peers.close();
  await settled(() => live.peers.list().length === 0, 'the link is down');
  assert.equal((await get(live, '/api/mempool')).json.nodesOnline, 0);
  assert.equal((await get(live, '/api/stats')).json.nodesOnline, 0);
  // Read only.
  for (const method of ['POST', 'PUT', 'DELETE']) assert.equal((await get(live, '/api/mempool', method)).status, 405);
});

test('GET /api/explorer/circulation gives the supply figures the audit replayed, with the height they were checked to', async () => {
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 12; i++) up.mine();
  const live = await poolOn(up, clock);
  await settled(() => live.node.height === 12, 'pool at its node\'s height');
  let c = null;
  await reached(async () => {
    c = await get(live, '/api/explorer/circulation');
    return c.json.height === 12 && c.json.status !== 'pending';
  }, 'the replay at the tip');
  assert.equal(c.status, 200);
  assert.deepEqual(Object.keys(c.json).sort(), CIRCULATION_KEYS);
  assert.equal(c.json.status, 'verified');
  assert.equal(c.json.network, QR_REGTEST_NAME);
  assert.equal(c.json.book, live.node.network.book.toString('hex'));
  assert.equal(c.json.tip, live.node.tip.id.toString('hex'));
  assert.equal(c.json.tipHeight, 12);
  assert.equal(c.json.difference, '0');
  assert.equal(c.json.burned, '0');
  assert.deepEqual(c.json.proofsChecked, [[1, 12]]);
  assert.deepEqual(c.json.proofsUnchecked, []);
  for (const k of SUPPLY_FIELDS) assert.match(c.json[k], FIGURE, k);
  // The figures are the ones the node's own audit works out, and the pot is the schedule's.
  const own = await live.node.supplyAudit();
  assert.equal(own.status, 'verified');
  for (const k of SUPPLY_FIELDS) assert.equal(c.json[k], own[k].toString(), k);
  let pot = 0n;
  for (let h = 1; h <= 12; h++) pot += potRho(Math.floor((h - 1) / live.node.ledger.reserve.epochBlocks));
  assert.equal(c.json.potEmitted, pot.toString());
  assert.ok(BigInt(c.json.circulating) >= pot);
  // The chain grows: the figures follow it.
  up.mine();
  up.mine();
  await reached(async () => (await get(live, '/api/explorer/circulation')).json.height === 14, 'the replay at the new tip');
  const later = (await get(live, '/api/explorer/circulation')).json;
  assert.equal(later.status, 'verified');
  assert.ok(BigInt(later.potEmitted) > pot);
  assert.equal((await get(live, '/api/explorer/circulation', 'POST')).status, 405);
});

test('the supply figures are pending until the replay has reached the tip, and a ledger that disagrees is a mismatch', async () => {
  const { openShearSupply } = await import('../src/shear_supply.js');
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 6; i++) up.mine();
  const { node } = up;
  // Not yet caught up with the node it follows: no block is replayed.
  let ready = false;
  const supply = openShearSupply({ node, ready: () => ready, start: false, sliceMs: 0 });
  await supply.tick();
  let r = supply.read();
  assert.deepEqual([r.status, r.reason, r.height, r.tipHeight, r.difference], ['pending', 'pool_behind', 0, 6, null]);
  assert.equal(r.potEmitted, '0');
  // A slice takes one block at the least; short of the tip by more than one block it is pending.
  ready = true;
  await supply.tick();
  r = supply.read();
  assert.deepEqual([r.status, r.height, r.difference], ['pending', 1, null]);
  assert.equal(r.potEmitted, potRho(0).toString());
  for (let i = 0; i < 4; i++) await supply.tick();
  r = supply.read();
  assert.deepEqual([r.status, r.height, r.tipHeight, r.difference], ['verified', 5, 6, '0']);
  await supply.tick();
  r = supply.read();
  assert.deepEqual([r.status, r.height, r.tip, r.difference], ['verified', 6, node.tip.id.toString('hex'), '0']);
  assert.ok(!('reason' in r) && !('at' in r));
  // The node's own ledger is asked at the same tip: another figure there is a mismatch.
  const wrong = openShearSupply({
    node: { network: node.network, block: (h) => node.block(h), at: (h) => node.at(h), get height() { return node.height; }, get tip() { return node.tip; }, ledger: { lockedRho: () => node.ledger.lockedRho() + 1n, reserveMinted: node.ledger.reserveMinted } },
    start: false,
    sliceMs: 60_000,
  });
  await wrong.tick();
  r = wrong.read();
  assert.deepEqual([r.status, r.height, r.at, r.difference], ['mismatch', 6, 6, null]);
  // A block that cannot be read leaves it pending where it was, with the fixed reason.
  let broken = false;
  const flaky = openShearSupply({
    node: { network: node.network, block: (h) => { if (broken && h > 2) throw new Error('EIO'); return node.block(h); }, at: (h) => node.at(h), get height() { return node.height; }, get tip() { return node.tip; }, ledger: node.ledger },
    start: false,
    sliceMs: 0,
  });
  await flaky.tick();
  await flaky.tick();
  broken = true;
  await flaky.tick();
  r = flaky.read();
  assert.deepEqual([r.status, r.reason, r.height, r.difference], ['pending', 'fetch_failed', 2, null]);
  broken = false;
  for (let i = 0; i < 4; i++) await flaky.tick();
  assert.deepEqual([flaky.read().status, flaky.read().height], ['verified', 6]);
  for (const s of [supply, wrong, flaky]) s.close();
});

test('a pool given seed nodes counts every node peer at its tip, and still gives work only with its own Sentinel node', async () => {
  const { join } = await import('../../crypto/qr_dev/peer_kit.js');
  const clock = newClock();
  const up = await peerNode(clock);
  const b = await peerNode(clock);
  const c = await peerNode(clock);
  await join(up, b);
  await join(up, c);
  for (let i = 0; i < 3; i++) up.mine();
  await settled(() => b.node.height === 3 && c.node.height === 3, 'the seeds at the tip');
  const seeds = [{ host: '127.0.0.1', port: b.port }, { host: '127.0.0.1', port: c.port }];
  const live = await poolOn(up, clock, { seeds, redialMs: 100 });
  await settled(() => live.node.height === 3 && live.peers.list().length === 3, 'pool linked to its node and both seeds');
  assert.equal((await get(live, '/api/mempool')).json.nodesOnline, 3);
  assert.equal((await get(live, '/api/stats')).json.nodesOnline, 3);
  assert.equal(live.ready(), true);
  // A seed that goes away is no longer counted, and the pool goes on giving work.
  await c.peers.close();
  await settled(() => live.peers.list().length === 2, 'one seed gone');
  assert.equal((await get(live, '/api/mempool')).json.nodesOnline, 2);
  assert.equal(live.ready(), true);
  // The seeds are peers to count and to hear blocks from. Work is given only while the pool
  // has its own Sentinel node: with that link down a seed does not stand in for it.
  const upKey = `127.0.0.1:${up.port}`;
  live.peers.disconnect(upKey);
  assert.equal(live.ready(), false);
  assert.equal(live.peers.list().some((p) => p.key === `127.0.0.1:${b.port}`), true);
  // The link to the Sentinel node is dialled again, and so is no seed that is still up twice.
  await settled(() => live.ready() && live.peers.list().length === 2, 'the Sentinel link is back');
  assert.equal(new Set(live.peers.list().map((p) => p.key)).size, 2);
  // The Sentinel node named again as a seed is one peer, not two.
  const twice = await poolOn(up, clock, { seeds: [{ host: '127.0.0.1', port: up.port }], redialMs: 100 });
  await settled(() => twice.node.height === 3, 'the second pool at the tip');
  await new Promise((r) => setTimeout(r, 300));
  assert.equal(twice.peers.list().length, 1);
  // Seeds that are no addresses are refused, and so are more than sixteen.
  const { startShearPool } = await import('../src/shear_boot.js');
  const base = { book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port: up.port }, clock };
  for (const bad of [[{ host: '', port: 1 }], [{ host: 'a', port: 0 }], ['a:1'], 'a:1', Array.from({ length: 17 }, (_, i) => ({ host: 'a', port: i + 1 }))]) {
    await assert.rejects(startShearPool({ ...base, seeds: bad }), (e) => e.code === 'seeds_refused');
  }
  // A developer pool with no Sentinel node has no peer layer: seeds without one are refused.
  await assert.rejects(startShearPool({ book: QR_REGTEST_NAME, seeds }), (e) => e.code === 'seeds_refused');
});

test('SHEAR_SEEDS names the seed nodes as host:port, comma separated', async () => {
  const { seedAddresses } = await import('../src/main.js');
  assert.deepEqual(seedAddresses(''), []);
  assert.deepEqual(seedAddresses('192.0.2.7:30303'), [{ host: '192.0.2.7', port: 30303 }]);
  assert.deepEqual(seedAddresses('192.0.2.7:30303,[2001:db8::1]:30303,node.example:1'), [{ host: '192.0.2.7', port: 30303 }, { host: '2001:db8::1', port: 30303 }, { host: 'node.example', port: 1 }]);
  for (const bad of ['192.0.2.7', '192.0.2.7:0', '192.0.2.7:30303,', ',192.0.2.7:30303', '192.0.2.7:30303 192.0.2.8:30303', '2001:db8::1:30303', Array.from({ length: 17 }, (_, i) => `a:${i + 1}`).join(',')]) {
    assert.throws(() => seedAddresses(bad), (e) => e.code === 'seeds_refused', bad);
  }
});

test('a replay one block short of a tip that is no longer on its own branch is pending, not verified', async () => {
  const { openShearSupply } = await import('../src/shear_supply.js');
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 6; i++) up.mine();
  const { node } = up;
  // The chain as the node serves it; after `reorg`, block 5 is another block than the one
  // replayed, and so the tip is another too (`branch` names the tip's branch).
  let top = 5;
  let reorg = false;
  let branch = 0;
  const view = { network: node.network, block: (h) => node.block(reorg && h === 5 ? 4 : h), at: (h) => node.at(reorg && h === 5 ? 4 : h), get height() { return top; }, get tip() { return branch === 0 ? node.tip : { ...node.tip, id: Buffer.alloc(48, branch) }; }, ledger: node.ledger };
  const supply = openShearSupply({ node: view, start: false, sliceMs: 60_000 });
  await supply.tick();
  top = 6;
  let r = supply.read();
  assert.deepEqual([r.status, r.height, r.tipHeight, r.difference], ['verified', 5, 6, '0']);
  reorg = true;
  branch = 1;
  r = supply.read();
  assert.deepEqual([r.status, r.reason, r.height, r.tipHeight, r.difference], ['pending', 'branch_left', 5, 6, null]);
  // A block that cannot be read tells nothing of the chain: pending too.
  view.at = () => { throw new Error('EIO'); };
  branch = 2;
  r = supply.read();
  assert.deepEqual([r.status, r.reason], ['pending', 'chain_unread']);
  // For the one who runs the pool: the slices that ran, the blocks they took, the longest.
  assert.equal(supply.timing.ticks, 1);
  assert.ok(supply.timing.maxTickMs >= 0 && supply.timing.blocks === 5);
  supply.close();
});

test('supply figures are pending while the pool has not caught up with the node it follows', async () => {
  const { openShearSupply, SUPPLY_BEHIND_REASONS } = await import('../src/shear_supply.js');
  // Each reason says what is behind, never a time budget that was not spent.
  assert.deepEqual(SUPPLY_BEHIND_REASONS, ['pool_behind', 'replay_behind', 'branch_left', 'chain_unread']);
  const clock = newClock();
  const up = await peerNode(clock);
  // A pool that has just started: its own chain is at genesis and it is not caught up.
  let ready = false;
  const supply = openShearSupply({ node: up.node, ready: () => ready, start: false, sliceMs: 60_000 });
  let r = supply.read();
  assert.deepEqual([r.status, r.reason, r.height, r.tipHeight, r.difference], ['pending', 'pool_behind', 0, 0, null]);
  for (let i = 0; i < 4; i++) up.mine();
  ready = true;
  await supply.tick();
  assert.deepEqual([supply.read().status, supply.read().height], ['verified', 4]);
  // The link to its node goes, or the node moves ahead: checked figures of an old height are pending again.
  ready = false;
  r = supply.read();
  assert.deepEqual([r.status, r.reason, r.height, r.difference], ['pending', 'pool_behind', 4, null]);
  ready = true;
  assert.equal(supply.read().status, 'verified');
  supply.close();
});

test('a seed that says it is ahead does not stop the pool giving work while its Sentinel node is caught up with', async () => {
  const clock = newClock();
  const up = await peerNode(clock);
  const b = await peerNode(clock);
  for (let i = 0; i < 3; i++) up.mine();
  const live = await poolOn(up, clock, { seeds: [{ host: '127.0.0.1', port: b.port }], redialMs: 100 });
  await settled(() => live.ready() && live.peers.list().length === 2, 'pool with its node and the seed');
  // The seed announces a tip far ahead that it never serves (as a faulty or hostile node can).
  const seedKey = `127.0.0.1:${b.port}`;
  const list = live.peers.list.bind(live.peers);
  live.peers.list = () => list().map((p) => (p.key === seedKey ? { ...p, height: p.height + 1000, work: p.work * 4n + 1n } : p));
  assert.ok(live.peers.list().find((p) => p.key === seedKey).height > live.node.height);
  assert.equal(live.ready(), true);
  // A worker still gets a job, and the seed is not counted as a node at the tip.
  const sock = net.connect({ host: '127.0.0.1', port: live.port });
  const first = await new Promise((resolve, reject) => {
    sock.once('error', reject);
    sock.once('data', (d) => resolve(JSON.parse(d.toString('utf8').split('\n')[0])));
    sock.once('connect', () => sock.write(`${JSON.stringify({ worker: 'rig-a' })}\n`));
  });
  sock.destroy();
  assert.equal(first.ok, true, first.reason);
  assert.equal((await get(live, '/api/mempool')).json.nodesOnline, 1);
  // The Sentinel node ahead still stops it, as before.
  const upKey = `127.0.0.1:${up.port}`;
  live.peers.list = () => list().map((p) => (p.key === upKey ? { ...p, height: p.height + 1 } : p));
  assert.equal(live.ready(), false);
});

test('SHEAR_SEEDS entries may have spaces around them, and a seed named twice or that is the Sentinel node is one peer', async () => {
  const { seedAddresses } = await import('../src/main.js');
  assert.deepEqual(seedAddresses(' 192.0.2.7:30303 ,\t192.0.2.8:30303'), [{ host: '192.0.2.7', port: 30303 }, { host: '192.0.2.8', port: 30303 }]);
  assert.deepEqual(seedAddresses('a.example:1,b.example:2,a.example:1, b.example:2'), [{ host: 'a.example', port: 1 }, { host: 'b.example', port: 2 }]);
  const sentinel = { host: '127.0.0.1', port: 30303 };
  assert.deepEqual(seedAddresses('127.0.0.1:30303,a.example:30303', sentinel), [{ host: 'a.example', port: 30303 }]);
  assert.deepEqual(seedAddresses('127.0.0.1:30303', sentinel), []);
  // An entry that is empty once trimmed is still refused, and so is one with a space inside.
  for (const bad of ['a.example:1, ,b.example:2', 'a.example:1,  ', 'a.example :1', 'a.example: 1']) assert.throws(() => seedAddresses(bad), (e) => e.code === 'seeds_refused', bad);
  // The boot drops the same repeats, whoever calls it.
  const clock = newClock();
  const up = await peerNode(clock);
  const b = await peerNode(clock);
  for (let i = 0; i < 2; i++) up.mine();
  const s = { host: '127.0.0.1', port: b.port };
  const live = await poolOn(up, clock, { seeds: [s, { host: '127.0.0.1', port: up.port }, { ...s }], redialMs: 100 });
  await settled(() => live.ready() && live.peers.list().length === 2, 'pool with its node and one seed');
  await new Promise((r) => setTimeout(r, 300));
  assert.deepEqual(live.peers.list().map((p) => p.key).sort(), [`127.0.0.1:${up.port}`, `127.0.0.1:${b.port}`].sort());
});

test('a pool replays the supply on a thread of its own: the thread that serves miners takes no block', async () => {
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 40; i++) up.mine();
  const live = await poolOn(up, clock);
  assert.equal(live.supply.threaded, true);
  let c = null;
  await reached(async () => {
    c = (await get(live, '/api/explorer/circulation')).json;
    return c.height === 40 && c.status !== 'pending';
  }, 'the replay at the tip');
  // The same figures as the node's own audit works out where it is called.
  assert.equal(c.status, 'verified');
  const own = await live.node.supplyAudit();
  for (const k of SUPPLY_FIELDS) assert.equal(c[k], own[k].toString(), k);
  assert.equal(c.tip, live.node.tip.id.toString('hex'));
  const t = live.supply.timing;
  assert.equal(t.blocks, 40);
  assert.ok(Number.isSafeInteger(t.maxHereMs) && t.maxHereMs >= 0 && Number.isSafeInteger(t.maxTickMs));
  // A reorg is followed there too: the node moves to a longer branch and the figures are its.
  up.mine();
  await reached(async () => (await get(live, '/api/explorer/circulation')).json.height === 41, 'the replay at the new tip');
  // Closing the pool ends the thread: nothing is left to keep the process.
  await live.close();
  pools.splice(pools.indexOf(live), 1);
  assert.equal(live.supply.read().height, 41);
});

test('the replay where it is called is for tests and tools: it says so, and gives the same answers', async () => {
  const { openShearSupply } = await import('../src/shear_supply.js');
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 5; i++) up.mine();
  const here = openShearSupply({ node: up.node, start: false, sliceMs: 60_000 });
  const there = openShearSupply({ node: up.node, start: false, sliceMs: 60_000, spec: { kind: 'regtest', genesisTimeMs: up.node.network.genesis.timeMs } });
  assert.deepEqual([here.threaded, there.threaded], [false, true]);
  assert.equal(await here.tick(), 5);
  assert.equal(await there.tick(), 5);
  assert.deepEqual(there.read(), here.read());
  assert.equal(here.read().status, 'verified');
  // Two ticks at once are one: the second takes nothing while the first is on its way.
  up.mine();
  const [a, b] = await Promise.all([there.tick(), there.tick()]);
  assert.deepEqual([a, b].sort(), [0, 1]);
  // A thread that cannot build its network leaves the figures pending, with the fixed reason.
  const bad = openShearSupply({ node: up.node, start: false, spec: { kind: 'none' } });
  assert.equal(await bad.tick(), 0);
  assert.deepEqual([bad.read().status, bad.read().reason, bad.read().height], ['pending', 'fetch_failed', 0]);
  await Promise.all([here.close(), there.close(), bad.close()]);
});

test('a replay thread that ends is started again, and the figures are worked out again from genesis', async () => {
  const { openShearSupply } = await import('../src/shear_supply.js');
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 6; i++) up.mine();
  const spec = { kind: 'regtest', genesisTimeMs: up.node.network.genesis.timeMs };
  const supply = openShearSupply({ node: up.node, start: false, sliceMs: 60_000, spec, reopenMs: 0 });
  const slow = openShearSupply({ node: up.node, start: false, sliceMs: 60_000, spec, reopenMs: 3_600_000 });
  try {
    assert.equal(await supply.tick(), 6);
    assert.equal(await slow.tick(), 6);
    const before = supply.read();
    assert.equal(before.status, 'verified');
    // The thread ends (as it would on a fault of its own).
    await supply.thread.terminate();
    await slow.thread.terminate();
    up.mine();
    // The slice that finds it gone takes no block, and no figure is given as checked.
    assert.equal(await supply.tick(), 0);
    assert.deepEqual([supply.read().status, supply.read().reason, supply.read().height], ['pending', 'fetch_failed', 6]);
    // The next starts another thread, which has no block yet: every one is replayed again.
    assert.equal(await supply.tick(), 7);
    const after = supply.read();
    assert.deepEqual([after.status, after.height, after.difference], ['verified', 7, '0']);
    const own = await up.node.supplyAudit();
    for (const k of SUPPLY_FIELDS) assert.equal(after[k], own[k].toString(), k);
    // A thread is not started again at once, time after time: within the wait nothing is tried.
    assert.equal(await slow.tick(), 0);
    assert.equal(await slow.tick(), 0);
    assert.equal(slow.thread, null);
    assert.deepEqual([slow.read().status, slow.read().reason], ['pending', 'fetch_failed']);
  } finally {
    await Promise.all([supply.close(), slow.close()]);
  }
});

test('the replay thread has a bound on its memory, and a block that cannot be handed to it, or a thread that cannot start, never wedges the follower', async () => {
  const { openShearSupply, SUPPLY_HEAP_MB } = await import('../src/shear_supply.js');
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 4; i++) up.mine();
  const spec = { kind: 'regtest', genesisTimeMs: up.node.network.genesis.timeMs };
  // The node, with a second block that cannot be posted to a thread while `poison` is set.
  let poison = true;
  const node = new Proxy(up.node, {
    get(t, k) {
      if (k === 'block') return (h) => (poison && h === 2 ? { ...t.block(h), unsendable: () => {} } : t.block(h));
      const v = Reflect.get(t, k, t);
      return typeof v === 'function' ? v.bind(t) : v;
    },
  });
  const supply = openShearSupply({ node, start: false, sliceMs: 60_000, spec, reopenMs: 0 });
  const bad = openShearSupply({ node: up.node, start: false, spec: { kind: 'none' }, reopenMs: 0 });
  try {
    // A replay that ran away could not take the pool's memory with it.
    assert.equal(SUPPLY_HEAP_MB, 1024);
    assert.equal(supply.thread.resourceLimits.maxOldGenerationSizeMb, SUPPLY_HEAP_MB);
    // The slice ends, with what it took; no figure is given as checked.
    assert.equal(await supply.tick(), 1);
    assert.deepEqual([supply.read().status, supply.read().reason], ['pending', 'fetch_failed']);
    assert.equal(await supply.tick(), 1);
    // Once the block can be handed over the replay reaches the tip.
    poison = false;
    await supply.tick();
    assert.deepEqual([supply.read().status, supply.read().height, supply.read().difference], ['verified', 4, '0']);
    // A thread that cannot build its network is ended at once, and another is tried at the next slice.
    assert.equal(await bad.tick(), 0);
    assert.equal(bad.thread, null);
    assert.equal(await bad.tick(), 0);
    assert.equal(bad.thread, null);
    assert.deepEqual([bad.read().status, bad.read().reason], ['pending', 'fetch_failed']);
  } finally {
    await Promise.all([supply.close(), bad.close()]);
  }
});

test('a reorg keeps the figures of the newest block the chain still holds, while the replay goes again', async () => {
  const { openShearSupply } = await import('../src/shear_supply.js');
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 6; i++) up.mine();
  const { node } = up;
  let reorg = false;
  // After `reorg`, block 6 is another block than the one replayed (block 5's bytes stand in).
  const view = (top) => ({ network: node.network, block: (h) => node.block(reorg && h === 6 ? 5 : h), at: (h) => node.at(reorg && h === 6 ? 5 : h), get height() { return top; }, get tip() { return node.tip; }, ledger: node.ledger });
  const five = openShearSupply({ node: view(5), start: false, sliceMs: 60_000 });
  await five.tick();
  const at5 = five.read();
  five.close();
  assert.equal(at5.height, 5);
  // A slice takes one block.
  const supply = openShearSupply({ node: view(6), start: false, sliceMs: 0 });
  for (let i = 0; i < 6; i++) await supply.tick();
  assert.equal(supply.read().height, 6);
  reorg = true;
  // A tick that takes one block of the new replay: the figures given are those checked to
  // block 5, which the chain still holds, and never the replay's own from genesis.
  await supply.tick();
  const r = supply.read();
  assert.equal(r.height, 5);
  assert.equal(r.tip, at5.tip);
  assert.equal(r.circulating, at5.circulating);
  assert.notEqual(r.circulating, '0');
  supply.close();
});

test('every reason a pending supply answer can give is named, and the README tells each', async () => {
  const { readFileSync } = await import('node:fs');
  const { SUPPLY_REASONS, SUPPLY_BEHIND_REASONS } = await import('../src/shear_supply.js');
  assert.deepEqual(SUPPLY_REASONS, [...SUPPLY_BEHIND_REASONS, 'fetch_failed', 'no_block', 'lean_body', 'no_verdict']);
  const readme = readFileSync(new URL('../README.md', import.meta.url), 'utf8');
  for (const word of ['verified', 'unproven', 'mismatch', 'pending', ...SUPPLY_REASONS]) assert.match(readme, new RegExp(`\`${word}\``), word);
});

test('the supply answer reads block heads only, and figures of a branch the chain has left say so at any distance', async () => {
  const { openShearSupply } = await import('../src/shear_supply.js');
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 8; i++) up.mine();
  const { node } = up;
  let top = 5;
  let other = false;
  let bodies = 0;
  // After `other`, the block at 5 is another than the one replayed, and so is each tip above it.
  const view = {
    network: node.network,
    block: (h) => { bodies += 1; return node.block(h); },
    at: (h) => node.at(other && h === 5 ? 4 : h),
    get height() { return top; },
    get tip() { return other ? { ...node.tip, id: Buffer.alloc(48, top) } : node.tip; },
    ledger: node.ledger,
  };
  const supply = openShearSupply({ node: view, start: false, sliceMs: 60_000 });
  await supply.tick();
  const replayed = bodies;
  top = 6;
  assert.equal(supply.read().status, 'verified');
  // A read takes no block body: the head of a block holds its id.
  for (let i = 0; i < 5; i++) supply.read();
  assert.equal(bodies, replayed, 'no block body is read to answer');
  other = true;
  for (const t of [6, 7, 8]) {
    top = t;
    const r = supply.read();
    assert.deepEqual([r.status, r.reason, r.height], ['pending', 'branch_left', 5], `tip ${t}`);
  }
  // A heavier branch that is shorter: the figures are of a chain the node no longer holds.
  top = 3;
  assert.deepEqual([supply.read().status, supply.read().reason], ['pending', 'branch_left']);
  supply.close();
});
