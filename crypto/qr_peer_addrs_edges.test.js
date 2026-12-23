// The edges of the exchange of addresses (crypto/qr/peer.js): a clock that steps back, a dial
// or a look that was never made and is not a failed one, a look at this node itself, what is
// left behind when a link or the node closes, a look that does not take a peer's place, and a
// proxy that answers wrongly or not at all.
import test, { after } from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';

import { PEER, PEER_MSG as T, peerNonce } from './qr/peer.js';
import { newClock, closePeers, peerNode as node, rogue, settled, pause, join } from './qr_dev/peer_kit.js';

const servers = [];
after(async () => {
  await closePeers();
  for (const s of servers) await new Promise((done) => { s.close(() => done()); s.closeAllConnections?.(); });
});
const bookOf = () => ({ port: () => 0, give: () => [], heard: () => {} });
const listening = (onSocket) => new Promise((done) => {
  const s = net.createServer(onSocket);
  servers.push(s);
  s.listen(0, '127.0.0.1', () => done(s));
});

test('a clock that steps back does not make an honest asker one that asks too soon', async () => {
  const time = { ms: 100_000_000 };
  const n = await node(newClock(), { addrs: bookOf(), time: { now: () => time.ms, timers: { set: (fn, ms) => setTimeout(fn, ms), clear: (h) => clearTimeout(h) } } });
  const r = await rogue(n, { hello: { nonce: peerNonce(true) } });
  r.send({ t: T.getAddrs, port: 0 });
  await settled(() => r.asked(T.addrs).length === 1, 'answered');
  // The node's clock is set back an hour (the node sees that at the next frame that comes,
  // from any peer). The peer asks when its own time has come.
  const pinged = async (k) => {
    r.send({ t: T.ping });
    await settled(() => r.asked(T.pong).length === k, 'the node saw its clock');
  };
  time.ms -= 60 * 60_000;
  await pinged(1);
  time.ms += PEER.addrsAskMs;
  r.send({ t: T.getAddrs, port: 0 });
  await settled(() => r.asked(T.addrs).length === 2, 'answered again');
  assert.equal(r.closed, null);
  assert.deepEqual(n.faults(), []);
  // A smaller step back, of less than the asking interval, is no fault either.
  time.ms -= 12 * 60_000;
  await pinged(2);
  time.ms += PEER.addrsAskMs;
  r.send({ t: T.getAddrs, port: 0 });
  await settled(() => r.asked(T.addrs).length === 3, 'answered a third time');
  assert.deepEqual(n.faults(), []);
  // From there the rule holds as before.
  time.ms += PEER.addrsEveryMs - 1;
  r.send({ t: T.getAddrs, port: 0 });
  await settled(() => r.closed !== null, 'hung up on');
  assert.deepEqual(n.faults(), ['addrs_often']);
});

test('a dial or a look that is not made says so: it is not a failed one', async () => {
  const clock = newClock();
  const a = await node(clock, { addrs: bookOf() });
  const b = await node(clock, { addrs: bookOf() });
  assert.equal(a.peers.mayDial('127.0.0.1', b.port), true);
  // Two looks at one address at once: the second is not made.
  const first = a.peers.probe('127.0.0.1', b.port);
  assert.equal(await a.peers.probe('127.0.0.1', b.port), null);
  assert.equal(await first, true);
  await join(a, b);
  assert.equal(a.peers.mayDial('127.0.0.1', b.port), false, 'a peer already');
  // A peer that came is known, on one machine, by the port it says it listens on: it is not
  // dialled a second time, but a look at that address, to see that it does listen there, is made.
  assert.equal(b.peers.mayDial('127.0.0.1', a.port), false);
  assert.equal(b.peers.mayDial('127.0.0.1', a.port, true), true);
  assert.equal(await b.peers.probe('127.0.0.1', a.port), true);
  // A node with every place taken.
  const full = await node(clock, { addrs: bookOf(), limits: { maxPeers: 10, outboundReserve: 8 } });
  for (let i = 0; i < 12 && full.peers.mayDial('127.0.0.1', b.port); i++) await rogue(full, { listen: true });
  assert.ok(full.peers.list().length >= 8, 'every place it may dial into is taken');
  assert.equal(full.peers.mayDial('127.0.0.1', b.port), false);
  // A look is never a peer and lasts a moment: one at a time is made all the same, so that
  // a node with every place taken still sees the nodes it is told of.
  assert.equal(full.peers.mayDial('127.0.0.1', b.port, true), true);
  const look = full.peers.probe('127.0.0.1', b.port);
  assert.equal(full.peers.mayDial('127.0.0.1', b.port, true), false, 'one at a time');
  assert.equal(await look, true);
  // A closed node.
  await a.peers.close();
  assert.equal(a.peers.mayDial('127.0.0.1', 1), false);
  assert.equal(await a.peers.probe('127.0.0.1', 1), null);
});

test('a node that dials or looks at its own address knows it for its own afterwards', async () => {
  const a = await node(newClock(), { addrs: bookOf() });
  assert.deepEqual(a.peers.selves(), []);
  assert.equal(await a.peers.probe('127.0.0.1', a.port), false);
  assert.deepEqual(a.peers.selves(), [`127.0.0.1:${a.port}`]);
  // (Handed over once: what is asked again is what was found since.)
  assert.deepEqual(a.peers.selves(), []);
  assert.equal(await a.peers.connect('127.0.0.1', a.port), null);
  assert.deepEqual(a.peers.selves(), [`127.0.0.1:${a.port}`]);
  // Another node that says this node's own nonce back on a second dial is not this node: a
  // dial to oneself comes in as well as goes out.
  const b = await node(newClock(), { addrs: bookOf() });
  const first = await rogue(b, { listen: true });
  const nonce = first.asked(T.hello)[0].nonce;
  // (The link is ended, as a greeting with the node's own nonce always was: the dial comes to nothing.)
  await assert.rejects(rogue(b, { listen: true, hello: { nonce } }));
  assert.deepEqual(b.peers.selves(), [], 'an echo on a dial is not the node itself');
  assert.deepEqual(a.faults(), []);
  assert.deepEqual(a.peers.list(), []);
});

test('a look by a node that is a peer does not take that peer\'s place', async () => {
  const clock = newClock();
  const a = await node(clock, { addrs: bookOf() });
  const b = await node(clock, { addrs: bookOf() });
  await join(b, a);
  a.events.length = 0;
  b.events.length = 0;
  // b looks at the address of a (as when it knows a under another name as well).
  assert.equal(await b.peers.probe('127.0.0.1', a.port), true);
  await pause(200);
  assert.equal(a.events.some((e) => e.type === 'closed' && e.reason === 'replaced'), false, 'no link was replaced');
  assert.equal(a.peers.list().length, 1);
  assert.equal(b.peers.list().length, 1);
});

test('when a link closes the timer that asks it again goes with it', async () => {
  const clock = newClock();
  const count = async (addrs) => {
    const a = await node(clock, addrs ? { addrs: bookOf() } : {});
    const r = await rogue(a, { listen: true, hello: { nonce: peerNonce(true) } });
    if (addrs) await settled(() => r.asked(T.getAddrs).length === 1, 'asked');
    await pause(100);
    r.socket.destroy();
    await settled(() => a.peers.list().length === 0, 'closed');
    await pause(100);
    return a.peers.waits.size;
  };
  assert.equal(await count(true), await count(false));
});

test('a proxy that answers wrongly, refuses, or says nothing: the dial comes to nothing and nothing is left of it; closing the node ends a dial on its way', async () => {
  const replies = {
    'another version': [Buffer.from([4, 0])],
    'a login asked for': [Buffer.from([5, 2])],
    'no way in': [Buffer.from([5, 0xff])],
    refused: [Buffer.from([5, 0]), Buffer.from([5, 5, 0, 1, 0, 0, 0, 0, 0, 0])],
    'a bad reply': [Buffer.from([5, 0]), Buffer.from([4, 0, 0, 1, 0, 0, 0, 0, 0, 0])],
    'an address kind there is none of': [Buffer.from([5, 0]), Buffer.from([5, 0, 0, 9, 0, 0, 0, 0, 0, 0])],
  };
  const clock = newClock();
  for (const [what, steps] of Object.entries(replies)) {
    const proxy = await listening((socket) => {
      let i = 0;
      socket.on('error', () => {});
      socket.on('data', () => { if (i < steps.length) socket.write(steps[i++]); });
    });
    const a = await node(clock, { proxy: { host: '127.0.0.1', port: proxy.address().port } });
    const at = Date.now();
    assert.equal(await a.peers.connect('192.0.2.1', 30303), null, what);
    // (Ended by the reply itself, not by a link that waited on a socket that is no peer's.)
    assert.ok(Date.now() - at < 2000, `${what}: ended at the reply (${Date.now() - at} ms)`);
    assert.equal(a.peers.dialling.size, 0, what);
    assert.deepEqual(a.faults(), [], what);
  }
  // A proxy that says nothing: the dial ends at its time.
  const held = [];
  const silent = await listening((socket) => { held.push(socket); socket.on('error', () => {}); socket.resume(); });
  const slow = await node(clock, { proxy: { host: '127.0.0.1', port: silent.address().port }, limits: { proxyMs: 300 } });
  const began = Date.now();
  assert.equal(await slow.peers.connect('192.0.2.1', 30303), null);
  assert.ok(Date.now() - began >= 250 && Date.now() - began < 5000);
  assert.equal(slow.peers.dialling.size, 0);
  // And a node that closes while a dial is on its way ends it then, not at the dial's time.
  const closing = await node(clock, { proxy: { host: '127.0.0.1', port: silent.address().port } });
  const dial = closing.peers.connect('192.0.2.1', 30303);
  await settled(() => held.length === 2, 'the proxy was reached');
  // While it is on its way a second dial of the address would not be made.
  assert.equal(closing.peers.mayDial('192.0.2.1', 30303), false);
  assert.equal(closing.peers.mayDial('192.0.2.1', 30303, true), false, 'nor a look at it');
  assert.equal(closing.peers.mayDial('192.0.2.2', 30303), true);
  let ended = false;
  held[1].on('close', () => { ended = true; });
  await closing.peers.close();
  assert.equal(await dial, null);
  await settled(() => ended, 'the socket to the proxy is closed');
  assert.equal(closing.peers.dialling.size, 0);
});

test('a look takes no place: the pool is taken while one is on its way, and no second look is made meanwhile, at any address', async () => {
  const clock = newClock();
  const full = await node(clock, { addrs: bookOf(), ownPeers: ['127.0.0.9'], limits: { maxPeers: 10, outboundReserve: 8 } });
  for (let i = 0; i < 12 && full.peers.mayDial('127.0.0.1', 1); i++) await rogue(full, { listen: true });
  assert.equal(full.peers.mayDial('127.0.0.1', 1), false, 'every place but the pool\'s is taken');
  // A look at an address where something takes the socket and says nothing.
  const held = [];
  const silent = await listening((socket) => { held.push(socket); socket.on('error', () => {}); socket.resume(); });
  const look = full.peers.probe('127.0.0.1', silent.address().port);
  await settled(() => held.length === 1, 'the look is on its way');
  assert.equal(full.peers.mayDial('127.0.0.1', silent.address().port, true), false);
  assert.equal(full.peers.mayDial('127.0.0.1', 2, true), false, 'one look at a time, wherever');
  // The pool comes meanwhile: its place is its own.
  const pool = await rogue(full, { from: '127.0.0.9' });
  await pause(100);
  assert.equal(pool.closed, null, 'the pool is taken');
  held[0].destroy();
  assert.equal(await look, false);
  assert.equal(full.peers.mayDial('127.0.0.1', 2, true), true);
});

test('a proxy that answers with a name for the address it bound joins the dial all the same', async () => {
  const clock = newClock();
  const b = await node(clock, {});
  const proxy = await listening((socket) => {
    let step = 0;
    socket.on('error', () => {});
    socket.on('data', function first() {
      step += 1;
      if (step === 1) return void socket.write(Buffer.from([5, 0]));
      if (step !== 2) return undefined;
      socket.removeListener('data', first);
      const far = net.connect({ port: b.port, host: '127.0.0.1' });
      far.on('error', () => socket.destroy());
      far.on('connect', () => {
        socket.write(Buffer.concat([Buffer.from([5, 0, 0, 3, 4]), Buffer.from('name'), Buffer.from([0, 0])]));
        socket.pipe(far);
        far.pipe(socket);
      });
      return undefined;
    });
  });
  const a = await node(clock, { proxy: { host: '127.0.0.1', port: proxy.address().port } });
  assert.equal(await a.peers.connect('192.0.2.1', 30303), '192.0.2.1:30303');
  assert.deepEqual(a.faults(), []);
});

test('a look on its way takes none of the places a dial may have', async () => {
  const clock = newClock();
  const n = await node(clock, { addrs: bookOf(), limits: { maxPeers: 3, outboundReserve: 2 } });
  await rogue(n, { listen: true });
  await rogue(n, { listen: true });
  // One place is free. A look at an address where something takes the socket and says nothing.
  const held = [];
  const silent = await listening((socket) => { held.push(socket); socket.on('error', () => {}); socket.resume(); });
  const look = n.peers.probe('127.0.0.1', silent.address().port);
  await settled(() => held.length === 1, 'the look is on its way');
  assert.equal(n.peers.mayDial('127.0.0.1', 2), true, 'the free place is still free');
  held[0].destroy();
  assert.equal(await look, false);
});

test('a proxy whose answers come a byte at a time, and that names where it is bound, is read whole: the dial reaches the peer and nothing of the peer\'s is lost', async () => {
  const clock = newClock();
  const b = await node(clock);
  const slow = await listening((client) => {
    client.setNoDelay(true);
    client.on('error', () => {});
    let buf = Buffer.alloc(0);
    let step = 0;
    const drip = async (bytes) => {
      for (const x of bytes) {
        client.write(Buffer.from([x]));
        await pause(3);
      }
    };
    const onData = async (d) => {
      buf = Buffer.concat([buf, d]);
      if (step === 0 && buf.length >= 3) {
        step = 1;
        buf = buf.subarray(3);
        await drip([5, 0]);
      }
      if (step === 1 && buf.length >= 10) {
        step = 2;
        client.off('data', onData);
        // (Held until it is joined to the peer: what the node says after the answer is the peer's.)
        client.pause();
        const up = net.connect(b.port, '127.0.0.1', async () => {
          // (Bound to a name of four letters, port 0: an answer of another length than an address's.)
          await drip([5, 0, 0, 3, 4, 110, 97, 109, 101, 0, 0]);
          client.pipe(up);
          up.pipe(client);
        });
        up.on('error', () => client.destroy());
      }
    };
    client.on('data', onData);
  });
  const a = await node(clock, { proxy: { host: '127.0.0.1', port: slow.address().port } });
  assert.equal(await a.peers.connect('127.0.0.1', b.port), `127.0.0.1:${b.port}`);
  b.mine();
  await settled(() => a.node.height === 1, 'a block crosses the proxy');
  assert.deepEqual([a.faults(), b.faults()], [[], []]);
});
