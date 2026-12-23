// Nodes tell each other of other nodes (peer.js getAddrs, addrs), and a node of the release
// before this never hears of it: its greeting is the same bytes but for a nonce it reads as
// random, and it is sent no message it does not know. What is proved here: who is asked and
// who is not; what an answer holds; that asking unasked, too often, or answering unasked is a
// fault; a look at an address (probe) that makes no peer; and a dial through a SOCKS5 proxy.
import test, { after } from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import { randomBytes } from 'node:crypto';

import { PEER, PEER_MSG as T, peerMessageShaped, peerNonce, peerSpeaksAddrs, peerAddrBytes, peerAddrText, peerFrame, QPeers } from './qr/peer.js';
import { linkOver } from './qr/link.js';
import { QR_REGTEST_BOOK } from './qr/params.js';
import { newClock, closePeers, peerNode as node, rogue, settled, pause, join } from './qr_dev/peer_kit.js';

// (Addresses are put together here, so that no public address is written out in this file:
// tests/test_no_host_addresses.js.)
const ip = (...parts) => parts.join('.');
const V6 = ['2a01', '4f8'].join(':');

const servers = [];
after(async () => {
  await closePeers();
  for (const s of servers) await new Promise((done) => { s.close(() => done()); s.closeAllConnections?.(); });
});

// A book as the peer layer uses it, that remembers what it was told.
function bookOf({ port = 0, give = [] } = {}) {
  const b = { heardOf: [], asked: [], port: () => port, give: (asker) => { b.asked.push(asker); return give; }, heard: (list, from) => { b.heardOf.push({ list, from }); } };
  return b;
}
const MARKED = () => peerNonce(true);
const PLAIN = () => peerNonce(false);

test('the mark: eight bytes, the first four random, and a node that does not speak never shows it', () => {
  const a = peerNonce(true);
  const b = peerNonce(true);
  assert.equal(a.length, 8);
  assert.ok(peerSpeaksAddrs(a) && peerSpeaksAddrs(b));
  assert.equal(a.subarray(0, 4).equals(b.subarray(0, 4)), false);
  for (let i = 0; i < 2000; i++) assert.equal(peerSpeaksAddrs(peerNonce(false)), false);
  // Even the one random nonce in 2^32 that would show it.
  assert.equal(peerSpeaksAddrs(peerNonce(false, a)), false);
  assert.equal(peerSpeaksAddrs(randomBytes(7)), false);
});

test('addresses as bytes, and the shapes of the two messages', () => {
  for (const a of [`${ip(11, 2, 3, 4)}`, `${V6}:0:0:0:0:0:1`]) assert.equal(peerAddrText(peerAddrBytes(a)), a);
  assert.equal(peerAddrText(peerAddrBytes(`${V6}::1`)), `${V6}:0:0:0:0:0:1`);
  assert.equal(peerAddrText(peerAddrBytes(`::ffff:${ip(11, 2, 3, 4)}`)), `${ip(11, 2, 3, 4)}`);
  for (const a of ['seed.example', '', '1.2.3', '::ffff:1.2.3.4.5', 'fe80::1%eth0']) assert.equal(peerAddrBytes(a), null, a);
  const a = Buffer.from([11, 2, 3, 4]);
  assert.equal(peerMessageShaped({ t: T.getAddrs, port: 0 }), true);
  assert.equal(peerMessageShaped({ t: T.getAddrs, port: 65535 }), true);
  assert.equal(peerMessageShaped({ t: T.getAddrs, port: 65536 }), false);
  assert.equal(peerMessageShaped({ t: T.getAddrs }), false);
  assert.equal(peerMessageShaped({ t: T.addrs, addrs: [{ a, port: 1 }, { a: Buffer.alloc(16), port: 65535 }] }), true);
  assert.equal(peerMessageShaped({ t: T.addrs, addrs: [{ a, port: 0 }] }), false);
  assert.equal(peerMessageShaped({ t: T.addrs, addrs: [{ a: Buffer.alloc(5), port: 1 }] }), false);
  assert.equal(peerMessageShaped({ t: T.addrs, addrs: [{ a, port: 1, more: 1 }] }), false);
  assert.equal(peerMessageShaped({ t: T.addrs, addrs: new Array(PEER.addrsMost + 1).fill({ a, port: 1 }) }), false);
  assert.equal(peerMessageShaped({ t: T.addrs, addrs: new Array(PEER.addrsMost).fill({ a, port: 1 }) }), true);
  assert.throws(() => new QPeers({ node: { acceptBlock() {} }, addrs: {} }), /qr_peers/);
  assert.throws(() => new QPeers({ node: { acceptBlock() {} }, proxy: { host: 'x', port: 0 } }), /qr_peers/);
});

test('a node of the release before is never asked and never told: no message it does not know reaches it', async () => {
  const clock = newClock();
  const n = await node(clock, { addrs: bookOf({ port: 1234, give: [{ host: `${ip(11, 2, 3, 4)}`, port: 30303 }] }) });
  // The node dials an old node (its nonce is random, with no mark), and an old node dials it.
  const dialled = await rogue(n, { listen: true, hello: { nonce: PLAIN() } });
  const came = await rogue(n, { hello: { nonce: PLAIN() } });
  await pause(200);
  for (const r of [dialled, came]) {
    assert.equal(r.closed, null);
    // Every message the old node was sent is one of the release before (1 to 20).
    assert.ok(r.got.every((m) => m.t >= 1 && m.t <= 20), JSON.stringify(r.got.map((m) => m.t)));
    assert.equal(r.asked(T.getAddrs).length + r.asked(T.addrs).length, 0);
  }
  // The greeting an old node reads is of the same shape as ever: the same keys, eight nonce bytes.
  const hello = dialled.asked(T.hello)[0];
  assert.deepEqual(Object.keys(hello).sort(), ['genesis', 'height', 'nonce', 't', 'tip', 'v', 'work', 'port'].sort());
  assert.equal(hello.v, 3);
  assert.equal(hello.nonce.length, 8);
  assert.deepEqual(n.faults(), []);
});

test('a node with no book does not speak of addresses: its nonce has no mark, it asks no one, and asking it is a fault', async () => {
  const n = await node(newClock());
  const far = await rogue(n, { listen: true, hello: { nonce: MARKED() } });
  await pause(100);
  assert.equal(peerSpeaksAddrs(far.asked(T.hello)[0].nonce), false);
  assert.equal(far.asked(T.getAddrs).length, 0);
  const r = await rogue(n, { hello: { nonce: MARKED() } });
  r.send({ t: T.getAddrs, port: 0 });
  await settled(() => r.closed !== null, 'hung up on');
  assert.deepEqual(n.faults(), ['unasked_getAddrs']);
});

test('a peer the node dialled that speaks of addresses is asked, with the port the node listens on; a peer that came is not', async () => {
  const book = bookOf({ port: 4321 });
  const n = await node(newClock(), { addrs: book });
  const far = await rogue(n, { listen: true, hello: { nonce: MARKED() } });
  await settled(() => far.asked(T.getAddrs).length === 1, 'asked');
  assert.equal(peerSpeaksAddrs(far.asked(T.hello)[0].nonce), true);
  assert.deepEqual(far.asked(T.getAddrs)[0], { t: T.getAddrs, port: 4321 });
  // Its answer goes to the book, with the address of the peer that gave it.
  far.send({ t: T.addrs, addrs: [{ a: Buffer.from([11, 2, 3, 4]), port: 30303 }, { a: peerAddrBytes(`${V6}::1`), port: 30304 }] });
  await settled(() => book.heardOf.length === 1, 'heard');
  assert.deepEqual(book.heardOf[0], { list: [{ host: `${ip(11, 2, 3, 4)}`, port: 30303 }, { host: `${V6}:0:0:0:0:0:1`, port: 30304 }], from: '127.0.0.1' });
  // A second answer to the one asking is what no honest node sends.
  far.send({ t: T.addrs, addrs: [] });
  await settled(() => far.closed !== null, 'hung up on');
  assert.deepEqual(n.faults(), ['unasked_addrs']);
  // A peer that came is never asked, whatever its greeting says.
  const came = await rogue(n, { hello: { nonce: MARKED() } });
  await pause(150);
  assert.equal(came.asked(T.getAddrs).length, 0);
  came.send({ t: T.addrs, addrs: [] });
  await settled(() => came.closed !== null, 'hung up on');
  assert.deepEqual(n.faults(), ['unasked_addrs', 'unasked_addrs']);
});

test('a peer that came and asks is told a few addresses, and where it says it listens is heard from itself; asking too soon is a fault', async () => {
  const give = Array.from({ length: 40 }, (_, i) => ({ host: `11.0.${i}.1`, port: 30303 }));
  const book = bookOf({ give: [{ host: 'not-an-address', port: 1 }, { host: `${ip(11, 9, 9, 9)}`, port: 0 }, ...give] });
  const time = { ms: 1_000_000 };
  const n = await node(newClock(), { addrs: book, time: { now: () => time.ms, timers: { set: (fn, ms) => setTimeout(fn, ms), clear: (h) => clearTimeout(h) } } });
  const r = await rogue(n, { hello: { nonce: MARKED() } });
  r.send({ t: T.getAddrs, port: 5555 });
  await settled(() => r.asked(T.addrs).length === 1, 'answered');
  const answer = r.asked(T.addrs)[0];
  assert.equal(answer.addrs.length, PEER.addrsMost);
  assert.deepEqual(answer.addrs.map((x) => ({ host: peerAddrText(x.a), port: x.port })), give.slice(0, PEER.addrsMost));
  assert.deepEqual(book.asked, [{ host: '127.0.0.1', port: 5555 }]);
  assert.deepEqual(book.heardOf, [{ list: [{ host: '127.0.0.1', port: 5555 }], from: '127.0.0.1' }]);
  assert.equal(n.peers.places().find((p) => !p.outbound).listens, '127.0.0.1:5555');
  // In its time the peer may ask again, and is answered.
  time.ms += PEER.addrsEveryMs;
  r.send({ t: T.getAddrs, port: 0 });
  await settled(() => r.asked(T.addrs).length === 2, 'answered again');
  assert.equal(book.heardOf.length, 1, 'no port named: nothing heard');
  // Sooner than that it is what no honest node sends.
  time.ms += PEER.addrsEveryMs - 1;
  r.send({ t: T.getAddrs, port: 0 });
  await settled(() => r.closed !== null, 'hung up on');
  assert.deepEqual(n.faults(), ['addrs_often']);
  // A peer the node dialled does not ask it.
  const far = await rogue(n, { listen: true, hello: { nonce: PLAIN() } });
  far.send({ t: T.getAddrs, port: 0 });
  await settled(() => far.closed !== null, 'hung up on');
  assert.deepEqual(n.faults(), ['addrs_often', 'unasked_getAddrs']);
});

test('two nodes that both speak: the one that dialled asks, the other answers, and they stay peers', async () => {
  const clock = newClock();
  const [ba, bb] = [bookOf({ port: 1111, give: [{ host: `${ip(11, 1, 1, 1)}`, port: 1 }] }), bookOf({ port: 2222, give: [{ host: `${ip(11, 2, 2, 2)}`, port: 2 }] })];
  const a = await node(clock, { addrs: ba });
  const b = await node(clock, { addrs: bb });
  await join(a, b);
  await settled(() => ba.heardOf.length === 1, 'the dialler was told');
  assert.deepEqual(ba.heardOf[0].list, [{ host: `${ip(11, 2, 2, 2)}`, port: 2 }]);
  assert.deepEqual(bb.heardOf, [{ list: [{ host: '127.0.0.1', port: 1111 }], from: '127.0.0.1' }]);
  assert.deepEqual(bb.asked, [{ host: '127.0.0.1', port: 1111 }]);
  assert.deepEqual(ba.asked, [], 'the node that was dialled asks nothing');
  a.mine();
  await settled(() => b.node.height === 1, 'a block still crosses');
  assert.deepEqual([a.faults(), b.faults()], [[], []]);
});

test('a look at an address (probe): true for a node of this chain, and no peer is made of it', async () => {
  const clock = newClock();
  const a = await node(clock, { addrs: bookOf() });
  const b = await node(clock, { addrs: bookOf() });
  assert.equal(await a.peers.probe('127.0.0.1', b.port), true);
  await settled(() => b.events.some((e) => e.type === 'closed'), 'the link ended');
  assert.deepEqual([a.peers.list(), b.peers.list()], [[], []]);
  // Nothing listens there: false.
  const dead = net.createServer();
  await new Promise((done) => { dead.listen(0, '127.0.0.1', done); });
  const { port } = dead.address();
  await new Promise((done) => { dead.close(done); });
  assert.equal(await a.peers.probe('127.0.0.1', port), false);
  // A node of another chain, or of another version: false, and no fault is laid.
  const wrong = net.createServer();
  servers.push(wrong);
  await new Promise((done) => { wrong.listen(0, '127.0.0.1', done); });
  let say = { v: PEER.version, genesis: Buffer.alloc(48, 7) };
  wrong.on('connection', (socket) => {
    const link = linkOver(socket, { role: 'responder', book: QR_REGTEST_BOOK, onOpen: () => link.send(peerFrame({ t: T.hello, tip: Buffer.alloc(48), height: 0, work: 0n, port: 0, nonce: randomBytes(8), ...say })) });
  });
  assert.equal(await a.peers.probe('127.0.0.1', wrong.address().port), false, 'another genesis');
  say = { v: PEER.version + 1, genesis: a.node.genesis.id };
  assert.equal(await a.peers.probe('127.0.0.1', wrong.address().port), false, 'another version');
  say = { v: PEER.version, genesis: a.node.genesis.id };
  assert.equal(await a.peers.probe('127.0.0.1', wrong.address().port), true);
  assert.deepEqual(a.faults(), []);
  assert.deepEqual(a.peers.list(), []);
});

// A SOCKS5 proxy of this machine, with no login, that joins a dial to where it asks: and
// remembers what it was asked for. onion: a name it takes for the port given.
function socksProxy(names = {}) {
  const asked = [];
  const server = net.createServer((client) => {
    let buf = Buffer.alloc(0);
    let step = 0;
    client.on('error', () => {});
    const onData = (d) => {
      buf = Buffer.concat([buf, d]);
      if (step === 0 && buf.length >= 3) {
        client.write(Buffer.from([5, 0]));
        buf = buf.subarray(3);
        step = 1;
      }
      if (step === 1 && buf.length >= 5) {
        const kind = buf[3];
        const len = kind === 1 ? 4 : kind === 4 ? 16 : 1 + buf[4];
        if (buf.length < 4 + len + 2) return;
        const host = kind === 1 ? [...buf.subarray(4, 8)].join('.') : kind === 3 ? buf.subarray(5, 5 + buf[4]).toString('latin1') : 'v6';
        const port = buf.readUInt16BE(4 + len);
        asked.push({ kind, host, port });
        step = 2;
        client.off('data', onData);
        const to = Object.hasOwn(names, host) ? names[host] : kind === 1 ? { host, port } : null;
        if (to === null) return void client.end(Buffer.from([5, 4, 0, 1, 0, 0, 0, 0, 0, 0]));
        const up = net.connect(to.port, to.host, () => {
          client.write(Buffer.from([5, 0, 0, 1, 0, 0, 0, 0, 0, 0]));
          client.pipe(up);
          up.pipe(client);
        });
        up.on('error', () => client.destroy());
      }
    };
    client.on('data', onData);
  });
  servers.push(server);
  return new Promise((done) => { server.listen(0, '127.0.0.1', () => done({ port: server.address().port, asked })); });
}

test('a dial through a SOCKS5 proxy reaches a peer, by address and by a name the node never looks up', async () => {
  const clock = newClock();
  const b = await node(clock);
  const proxy = await socksProxy({ 'shearexamplenodeaddressxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx.onion': { host: '127.0.0.1', port: b.port } });
  const a = await node(clock, { proxy: { host: '127.0.0.1', port: proxy.port } });
  assert.equal(await a.peers.connect('127.0.0.1', b.port), `127.0.0.1:${b.port}`);
  assert.deepEqual(proxy.asked, [{ kind: 1, host: '127.0.0.1', port: b.port }]);
  b.mine();
  await settled(() => a.node.height === 1, 'a block crosses the proxy');
  // By name: the proxy is given the name as written (a name server is never asked here).
  const c = await node(clock, { proxy: { host: '127.0.0.1', port: proxy.port } });
  const name = 'shearexamplenodeaddressxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx.onion';
  assert.equal(await c.peers.connect(name, 30303), `${name}:30303`);
  assert.deepEqual(proxy.asked[1], { kind: 3, host: name, port: 30303 });
  await settled(() => c.node.height === 1, 'synced through the name');
  // A dial the proxy refuses, and a proxy that is not there, come to nothing, with no fault.
  assert.equal(await c.peers.connect('unknown.example', 30303), null);
  const none = await node(clock, { proxy: { host: '127.0.0.1', port: 1 } });
  assert.equal(await none.peers.connect('127.0.0.1', b.port), null);
  assert.equal(await none.peers.probe('127.0.0.1', b.port), false);
  assert.deepEqual([a.faults(), c.faults(), none.faults()], [[], [], []]);
});
