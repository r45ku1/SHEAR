// A pool's own node above it, on this machine, is not held off.
import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import { randomBytes } from 'node:crypto';
import { QR_REGTEST_BOOK, QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { linkOver } from '../../crypto/qr/link.js';
import { PEER, PEER_MSG as T, QPeers, peerFrame } from '../../crypto/qr/peer.js';
import { devNode } from '../../crypto/qr/dev_kit.js';
import { peerNode, closePeers, rogue, settled, newClock } from '../../crypto/qr_dev/peer_kit.js';

test.afterEach(closePeers);

// (A pool names its own node above as unheld: crypto/qr/peer.js unheld.)
test('a node holds a peer that sent false data off for a time, but never one it names as unheld', async () => {
  assert.equal(PEER.falseHoldMs > 0, true);
  const clock = newClock();
  const b = await peerNode(clock);
  const c = await peerNode(clock);
  class Unheld extends QPeers {
    constructor(opts) {
      super({ ...opts, unheld: [b.key] });
    }
  }
  const a = await peerNode(clock, { Peers: Unheld });
  // b's port, then c's, each with another chain's genesis.
  for (const named of [b, c]) {
    const r = await rogue(a, { greet: false });
    r.hello({ genesis: randomBytes(a.node.genesis.id.length), port: named.port });
    await settled(() => r.closed !== null, 'the false peer hung up on');
  }
  assert.deepEqual(a.faults(), ['genesis', 'genesis']);
  // b, named as never held off, is taken at once; c is held off, as any peer is.
  assert.equal(await a.peers.connect('127.0.0.1', b.port), b.key);
  await settled(() => b.peers.list().some((p) => p.key === a.key), 'b greeted a');
  assert.equal(await a.peers.connect('127.0.0.1', c.port), null);
  assert.equal(a.peers.list().some((p) => p.key === c.key), false);
});

test('a pool links to its own node above at once after a fault on that node\'s port', async () => {
  const clock = newClock();
  const genesisLen = devNode({ clock }).node.genesis.id.length;
  // First on that port: something that greets the pool with another chain's genesis.
  const sockets = new Set();
  // The port it listens on, taken once: a pool dials again at once, so a greeting may be due
  // after this stand-in has closed.
  let liarPort = 0;
  let lied = 0;
  let hungUp = 0;
  const liar = net.createServer((socket) => {
    sockets.add(socket);
    socket.on('error', () => {});
    const link = linkOver(socket, {
      role: 'responder',
      book: QR_REGTEST_BOOK,
      onClose: () => { hungUp += 1; },
    });
    const greet = setInterval(() => {
      if (link.open !== true) return;
      clearInterval(greet);
      const other = randomBytes(genesisLen);
      link.send(peerFrame({ t: T.hello, v: PEER.version, genesis: other, tip: other, height: 0, work: 0n, port: liarPort, nonce: randomBytes(8) }));
      lied += 1;
    }, 2);
    socket.on('close', () => clearInterval(greet));
  });
  await new Promise((done) => { liar.listen(0, '127.0.0.1', done); });
  const port = liar.address().port;
  liarPort = port;
  const { startShearPool } = await import('../src/shear_boot.js');
  const live = await startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port }, clock, redialMs: 50 });
  let sentinel = null;
  try {
    await settled(() => lied >= 1 && hungUp >= 1, 'the pool hung up on the false greeting');
    assert.equal(live.peers.list().length, 0);
    for (const s of sockets) s.destroy();
    await new Promise((done) => { liar.close(() => done()); });
    // The real node comes up on that port.
    const made = devNode({ clock });
    sentinel = new QPeers({ node: made.node, port, limits: { fluffMeanMs: 0, embargoMeanMs: 600_000 } });
    await sentinel.listen();
    await settled(() => live.peers.list().some((p) => p.key === `127.0.0.1:${port}`), 'the pool behind its Sentinel node', 5_000);
    await settled(() => live.ready(), 'the pool ready to give work', 5_000);
  } finally {
    await live.close();
    if (sentinel !== null) await sentinel.close();
  }
});

test('a pool whose Sentinel node goes away dials it again at once, not at its next round', async () => {
  const clock = newClock();
  const first = devNode({ clock });
  let sentinel = new QPeers({ node: first.node, port: 0, limits: { fluffMeanMs: 0, embargoMeanMs: 600_000 } });
  await sentinel.listen();
  const port = sentinel.port;
  const { startShearPool } = await import('../src/shear_boot.js');
  // A round of a minute: only a dial made when the link goes is in time.
  const live = await startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port }, clock, redialMs: 60_000 });
  try {
    const key = `127.0.0.1:${port}`;
    await settled(() => live.peers.list().some((p) => p.key === key), 'the pool behind its Sentinel node', 5_000);
    // The node stops, and is back on its port a moment later.
    await sentinel.close();
    await settled(() => !live.peers.list().some((p) => p.key === key), 'the link gone', 5_000);
    await new Promise((r) => setTimeout(r, 300));
    sentinel = new QPeers({ node: devNode({ clock }).node, port, limits: { fluffMeanMs: 0, embargoMeanMs: 600_000 } });
    await sentinel.listen();
    await settled(() => live.peers.list().some((p) => p.key === key), 'the pool behind its Sentinel node again', 4_000);
  } finally {
    await live.close();
    await sentinel.close();
  }
});

test('a Sentinel node that is not up, or that hangs up at once, is dialled again only at the chase waits', async () => {
  const clock = newClock();
  const { startShearPool, SENTINEL_CHASE_MS } = await import('../src/shear_boot.js');
  assert.equal(SENTINEL_CHASE_MS, 1000);
  // Something on the Sentinel's port that takes each connection and ends it at once.
  let accepted = 0;
  const sockets = new Set();
  const door = net.createServer((socket) => {
    accepted += 1;
    sockets.add(socket);
    socket.on('error', () => {});
    socket.destroy();
  });
  await new Promise((done) => { door.listen(0, '127.0.0.1', done); });
  const port = door.address().port;
  const live = await startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port }, clock, redialMs: 60_000 });
  try {
    await new Promise((r) => setTimeout(r, 4_000));
    // At start, then at 1 s and 3 s: never once a turn of the event loop.
    assert.ok(accepted >= 2 && accepted <= 5, `dialled ${accepted} times in 4 s`);
  } finally {
    await live.close();
    await new Promise((done) => { door.close(() => done()); });
  }
});

// A node above that takes the pool's greeting and then hangs up, each time, is dialled again
// at growing waits.
test('a node above that greets and then hangs up, each time, is dialled at doubling waits, not at once each time', async () => {
  const clock = newClock();
  const made = devNode({ clock });
  let greeted = 0;
  const sentinel = new QPeers({
    node: made.node,
    port: 0,
    limits: { fluffMeanMs: 0, embargoMeanMs: 600_000 },
    onEvent: (e) => {
      if (e.type !== 'peer') return;
      greeted += 1;
      setTimeout(() => { for (const p of sentinel.list()) sentinel.disconnect(p.key); }, 30);
    },
  });
  await sentinel.listen();
  const { startShearPool } = await import('../src/shear_boot.js');
  const live = await startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port: sentinel.port }, clock, redialMs: 60_000 });
  try {
    await settled(() => greeted >= 1, 'the first link');
    const from = greeted;
    await new Promise((r) => setTimeout(r, 4_500));
    // The first loss is dialled at once; the next after 2 s; the one after that after 4 s.
    const dials = greeted - from;
    assert.ok(dials >= 1 && dials <= 3, `${dials} links in 4.5 s after the first`);
  } finally {
    await live.close();
    await sentinel.close();
  }
});

test('a node above that hangs up each time is dialled at the round\'s pace once the waits have grown to it: the round coming round starts no fast pair', { timeout: 60_000 }, async () => {
  const clock = newClock();
  const made = devNode({ clock });
  let greeted = 0;
  const at = [];
  const sentinel = new QPeers({
    node: made.node,
    port: 0,
    limits: { fluffMeanMs: 0, embargoMeanMs: 600_000 },
    onEvent: (e) => {
      if (e.type !== 'peer') return;
      greeted += 1;
      at.push(Date.now());
      setTimeout(() => { for (const p of sentinel.list()) sentinel.disconnect(p.key); }, 30);
    },
  });
  await sentinel.listen();
  const { startShearPool } = await import('../src/shear_boot.js');
  // A round of 2 s: the wait after the second loss is a round already.
  const live = await startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port: sentinel.port }, clock, redialMs: 2_000 });
  try {
    await settled(() => greeted >= 2, 'the first link and the one dialled at once after it');
    await new Promise((r) => setTimeout(r, 9_000));
    // From the second link on, one link a round. A wait that began anew with each round gave
    // two links one after the other, a round apart.
    const gaps = at.slice(1).map((t, i) => t - at[i]).slice(1);
    assert.ok(gaps.length >= 3, `${gaps.length + 2} links in 9 s`);
    assert.ok(Math.min(...gaps) >= 1_000, `gaps between links: ${gaps.join(', ')} ms`);
  } finally {
    await live.close();
    await sentinel.close();
  }
});

test('a failed dial starts no new chase: against a port that will not take it the pool dials at its round', async () => {
  const clock = newClock();
  const { startShearPool } = await import('../src/shear_boot.js');
  let accepted = 0;
  const door = net.createServer((socket) => {
    accepted += 1;
    socket.on('error', () => {});
    socket.destroy();
  });
  await new Promise((done) => { door.listen(0, '127.0.0.1', done); });
  const port = door.address().port;
  // A round of 2 s: the chase at start dials at 1 s and 3 s, and then the rounds alone.
  const live = await startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port }, clock, redialMs: 2_000 });
  try {
    await new Promise((r) => setTimeout(r, 5_000));
    const early = accepted;
    await new Promise((r) => setTimeout(r, 4_000));
    // From 5 s to 9 s: the rounds at 6 s and 8 s, and no chase begun again by a failed dial.
    assert.ok(accepted - early <= 2, `dialled ${accepted - early} times from 5 s to 9 s`);
  } finally {
    await live.close();
    await new Promise((done) => { door.close(() => done()); });
  }
});

// ---- the pool's own node above is never held off, and nothing else is (crypto/qr/peer.js unheld) ----

// Something on a port of this machine that greets with another chain's genesis: { port, lied(),
// close() }. (A node hangs up on it: the fault `genesis`.)
async function liarOn(genesisLen) {
  const sockets = new Set();
  let port = 0;
  let lied = 0;
  const server = net.createServer((socket) => {
    sockets.add(socket);
    socket.on('error', () => {});
    const link = linkOver(socket, { role: 'responder', book: QR_REGTEST_BOOK, onClose: () => {} });
    const greet = setInterval(() => {
      if (link.open !== true) return;
      clearInterval(greet);
      const other = randomBytes(genesisLen);
      link.send(peerFrame({ t: T.hello, v: PEER.version, genesis: other, tip: other, height: 0, work: 0n, port, nonce: randomBytes(8) }));
      lied += 1;
    }, 2);
    socket.on('close', () => clearInterval(greet));
  });
  await new Promise((done) => { server.listen(0, '127.0.0.1', done); });
  port = server.address().port;
  return {
    port,
    lied: () => lied,
    close: async () => {
      for (const s of sockets) s.destroy();
      await new Promise((done) => { server.close(() => done()); });
    },
  };
}
const wait = (ms) => new Promise((done) => { setTimeout(done, ms); });

test('the peer layer names no address as never held off that is not this machine\'s', () => {
  const { node } = devNode({ clock: newClock() });
  assert.throws(() => new QPeers({ node, unheld: ['198.51.100.7:44044'] }), /qr_peers/);
  assert.throws(() => new QPeers({ node, unheld: ['node.example:44044'] }), /qr_peers/);
  assert.throws(() => new QPeers({ node, unheld: ['127.0.0.1'] }), /qr_peers/);
  assert.deepEqual([...new QPeers({ node, unheld: ['127.0.0.1:44044'] }).unheld], ['127.0.0.1:44044']);
  assert.deepEqual([...new QPeers({ node }).unheld], []);
});

test('with no address named every peer is held alike', async () => {
  const clock = newClock();
  const a = await peerNode(clock);
  const b = await peerNode(clock);
  const r = await rogue(a, { greet: false });
  r.hello({ genesis: randomBytes(a.node.genesis.id.length), port: b.port });
  await settled(() => r.closed !== null, 'the false peer hung up on');
  assert.equal(await a.peers.connect('127.0.0.1', b.port), null);
  assert.equal(a.peers.list().length, 0);
});

test('the pool names its own node as never held off, only where that node is on this machine, and never a seed', async () => {
  const clock = newClock();
  const up = await peerNode(clock);
  const seed = await peerNode(clock);
  const { startShearPool } = await import('../src/shear_boot.js');
  const here = await startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port: up.port }, seeds: [{ host: '127.0.0.1', port: seed.port }], clock });
  try {
    assert.deepEqual([...here.peers.unheld], [up.key]);
  } finally {
    await here.close();
  }
  // (An address of the documentation range: nothing answers there.)
  const afar = await startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '198.51.100.7', port: 44044 }, clock });
  try {
    assert.deepEqual([...afar.peers.unheld], []);
  } finally {
    await afar.close();
  }
});

test('a seed that sent false data is held off while the pool stays behind its own node', async () => {
  const clock = newClock();
  const up = await peerNode(clock);
  const liar = await liarOn(up.node.genesis.id.length);
  const { startShearPool } = await import('../src/shear_boot.js');
  const live = await startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port: up.port }, seeds: [{ host: '127.0.0.1', port: liar.port }], clock, redialMs: 50 });
  let seed = null;
  try {
    await settled(() => liar.lied() >= 1 && live.ready(), 'the seed lied and the pool is behind its node');
    await liar.close();
    // A true node comes up on the seed's port: the pool's node dials it each round and takes it
    // in none, for the time a peer is held off.
    const made = devNode({ clock });
    seed = new QPeers({ node: made.node, port: liar.port, limits: { fluffMeanMs: 0, embargoMeanMs: 600_000 } });
    await seed.listen();
    await wait(600);
    assert.equal(live.peers.list().some((p) => p.key === `127.0.0.1:${liar.port}`), false, 'the seed is held off');
    assert.equal(live.ready(), true, 'and the pool gives work behind its own node');
  } finally {
    await live.close();
    if (seed !== null) await seed.close();
  }
});

test('a node above that stays at fault is dialled at the round\'s pace, miners are answered meanwhile, and work is given within a round of its being right again', async () => {
  const clock = newClock();
  const genesisLen = devNode({ clock }).node.genesis.id.length;
  const liar = await liarOn(genesisLen);
  const redialMs = 200;
  const { startShearPool } = await import('../src/shear_boot.js');
  const live = await startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port: liar.port }, clock, redialMs });
  const socks = [];
  let sentinel = null;
  try {
    await settled(() => liar.lied() >= 1, 'the first false greeting');
    const from = liar.lied();
    const began = Date.now();
    // While the node above is at fault a miner that logs in is answered at once: not yet.
    const { worker } = await import('./support/stratum_rig.js');
    const asked = Date.now();
    const w = await worker(live.port, socks);
    w.sock.write('{"worker":"rig-a"}\n');
    const answer = await w.line();
    assert.deepEqual({ ok: answer.ok, reason: answer.reason }, { ok: false, reason: 'pool_syncing' });
    assert.ok(Date.now() - asked < 500, 'answered while its node is at fault');
    await wait(1_200 - (Date.now() - began));
    const rounds = (Date.now() - began) / redialMs;
    const dials = liar.lied() - from;
    // No faster than the round, with the dials of the first chase beside (SENTINEL_CHASE_MS).
    assert.ok(dials >= 2 && dials <= Math.ceil(rounds) + 2, `${dials} dials in ${rounds.toFixed(1)} rounds`);
    await liar.close();
    const made = devNode({ clock });
    sentinel = new QPeers({ node: made.node, port: liar.port, limits: { fluffMeanMs: 0, embargoMeanMs: 600_000 } });
    await sentinel.listen();
    const right = Date.now();
    await settled(() => live.ready(), 'the pool ready to give work', 5_000);
    assert.ok(Date.now() - right <= 2 * redialMs + 500, `work again ${Date.now() - right} ms after its node was right`);
  } finally {
    for (const s of socks) s.destroy();
    await live.close();
    if (sentinel !== null) await sentinel.close();
  }
});
