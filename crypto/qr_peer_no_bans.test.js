// A node keeps no ban list of the old kind (owner ruling, C-861): no group strikes, and a
// dropped link is not remembered. A peer that sends what no honest node sends is hung up
// on, and that peer is held off (C-1076). Another peer is not. What protects a node is
// still what each connection may make it do.
import test, { after } from 'node:test';
import assert from 'node:assert/strict';
import { networkInterfaces } from 'node:os';
import * as peerCode from './qr/peer.js';
import { newClock, closePeers, peerNode as node, rogue, knock, pause, settled, back, join, peerTime, timeTo, timeUntil, readAll } from './qr_dev/peer_kit.js';

const { PEER, PEER_MSG: T } = peerCode;
after(closePeers);
const twice = (r) => r.hello();

test('a node has no bans: no limit, no list and no question about one', async () => {
  for (const k of ['banMs', 'banMaxMs', 'banMemoryMs', 'groupFaults', 'strikesMax']) assert.equal(Object.hasOwn(PEER, k), false, k);
  assert.equal(peerCode.PeerBans, undefined);
  const n = await node(newClock());
  assert.deepEqual([n.peers.bans, n.peers.banned], [undefined, undefined]);
});

test('a peer that sends what no honest node sends is hung up on and held off, and another peer is not', async () => {
  const n = await node(newClock(), { limits: { maxFrame: 8192 } });
  const r = await rogue(n);
  const { key } = r;
  twice(r);
  await settled(() => r.closed !== null, 'hung up on');
  assert.deepEqual(n.faults(), ['hello_twice']);
  const again = await rogue(n, { greet: false });
  again.hello({ port: r.port });
  await settled(() => again.closed !== null, 'held off');
  assert.equal(n.peers.list().some((p) => p.key === key), false, 'the same peer stays out');
  const other = await rogue(n);
  assert.equal(other.closed, null, 'another peer is not held off');
  // Bytes no link carries end that link, and that close is not a hold.
  const fat = await rogue(n);
  fat.raw(Buffer.alloc(8193));
  await settled(() => n.events.some((e) => e.type === 'closed' && e.key === fat.key), 'frame ended');
  assert.deepEqual(
    n.events.filter((e) => e.type === 'closed' && e.key === fat.key).map((e) => e.reason),
    ['qr_link_frame_size'],
  );
  const fatAgain = await back(n, fat);
  assert.equal(fatAgain.closed, null, 'a frame that is only too big is not a hold');
  // A peer the node dialled: hung up on for its fault, and not taken again at once.
  const far = await rogue(n, { listen: true });
  twice(far);
  await settled(() => far.closed !== null, 'hung up on');
  far.closed = null;
  const dial = n.peers.connect('127.0.0.1', far.port);
  await settled(() => far.isOpen(), 'linked again');
  far.hello();
  assert.equal(await dial, null, 'a dialled peer that sent false data is not taken again');
  assert.equal(n.peers.list().some((p) => p.key === far.key), false);
});

test('no peer is dropped or refused for the faults of another, of its own address group or not', async () => {
  const address = Object.values(networkInterfaces()).flat().find((i) => i.family === 'IPv4' && !i.internal)?.address;
  assert.equal(typeof address, 'string', 'this test needs an address of this machine that is not loopback');
  const n = await node(newClock(), { host: '0.0.0.0' });
  // Six peers the node dialled at one address, and one on this machine's own.
  const far = [];
  for (let i = 0; i < 6; i++) far.push(await rogue(n, { via: address, listen: true }));
  const near = await rogue(n);
  await settled(() => n.peers.list().length === 7, 'seven peers');
  // Five of them at fault, one after the other. The sixth, which did nothing, stays, and so
  // does the peer on this machine.
  for (const r of far.slice(0, 5)) {
    twice(r);
    await settled(() => r.closed !== null, 'hung up on');
  }
  await pause(200);
  assert.deepEqual(n.faults(), new Array(5).fill('hello_twice'));
  assert.deepEqual([far[5].closed, near.closed, n.peers.list().map((p) => p.key).sort()], [null, null, [far[5].key, near.key].sort()]);
  assert.deepEqual(n.events.filter((e) => e.type === 'closed').map((e) => e.reason), new Array(5).fill('fault:hello_twice'));
  // A new connection from that address is let in. The peer that was at fault is
  // not taken again (C-1076): the hold is that peer, not its address.
  const came = knock(n, address);
  await pause(300);
  assert.equal(came.closed, false);
  came.socket.destroy();
  far[0].closed = null;
  const dial = n.peers.connect(address, far[0].port);
  await settled(() => far[0].isOpen(), 'linked again');
  far[0].hello();
  assert.equal(await dial, null);
  assert.equal(n.peers.list().some((peer) => peer.key === far[0].key), false);
  assert.equal(n.events.some((e) => e.type === 'refused'), false);
});

test('a peer that comes again while its old connection is still there is taken at once, and the old connection goes (C-864 item 6)', async () => {
  const n = await node(newClock());
  const closes = () => n.events.filter((e) => e.type === 'closed').map((e) => [e.key, e.reason]);
  const keys = () => n.peers.list().map((p) => p.key).sort();
  // A peer comes: it is known by its address and the port it names.
  const old = await rogue(n);
  const key = `127.0.0.1:${old.port}`;
  await settled(() => keys().includes(key), 'a peer');
  // It comes again, the old connection not yet closed (a link that lingers: the peer's end
  // is gone and the node has not seen it). The new connection is the peer now, at once; the
  // old one is closed. No fault.
  const again = await rogue(n, { hello: { port: old.port } });
  await settled(() => old.closed !== null, 'the old connection closed');
  await pause(80);
  assert.deepEqual([again.closed, keys(), closes(), n.faults()], [null, [key], [[key, 'replaced']], []]);
  // It is a peer in full: it asks, and is answered.
  again.send({ t: T.getHeaders, locator: [] });
  await settled(() => again.asked(T.headers).length === 1, 'answered');
  // And again, and again: each time the newest is the peer.
  let last = again;
  for (let i = 0; i < 3; i++) {
    const next = await rogue(n, { hello: { port: old.port } });
    const before = last;
    await settled(() => before.closed !== null, 'the one before closed');
    last = next;
  }
  await pause(80);
  assert.deepEqual([last.closed, keys(), closes().length, closes().every(([k, reason]) => k === key && reason === 'replaced'), n.faults()], [null, [key], 4, true, []]);
  // A connection from the same address that names another port is another peer: both stay.
  const other = await rogue(n);
  await settled(() => keys().length === 2, 'two peers');
  assert.deepEqual([last.closed, other.closed, keys()], [null, null, [key, `127.0.0.1:${other.port}`].sort()]);
  // A peer that names no port (as every peer does that is not on this machine: a node
  // names its port to no one else) is known by its address and the port its connection
  // came from. It comes again while its old connection is there: both are peers, each by
  // its own connection, and neither is closed for the other. Nor is a third.
  const unnamed = [];
  for (let i = 0; i < 3; i++) {
    const r = await rogue(n, { hello: { port: 0 } });
    unnamed.push(r);
    await settled(() => keys().includes(`127.0.0.1/${r.socket.localPort}`), 'a peer by its connection');
  }
  await pause(80);
  assert.deepEqual([unnamed.map((r) => r.closed), keys().length, closes().length, n.faults()], [[null, null, null], 5, 4, []]);
  // A peer the node dialled is not put out by a connection that names its port: the node
  // knows where its own dial went. The connection that came is closed.
  const dialled = await rogue(n, { listen: true });
  const claims = await rogue(n, { hello: { port: dialled.port } });
  await settled(() => claims.closed !== null, 'the claimant closed');
  await pause(80);
  assert.deepEqual([dialled.closed, keys().includes(dialled.key), closes().at(-1), n.faults()], [null, true, [dialled.key, 'duplicate'], []]);
});

test('a peer that answered the asking in time stays when the host was too loaded to look at its link in time: the check that fires late judges only after the node has read what waits (PROT round 7, the stall finding)', async () => {
  // Two minutes with nothing from a peer, then the asking, and a minute for anything at all
  // to come (600 ms and 200 ms here, on a clock the test moves).
  const time = peerTime();
  const n = await node(newClock(), { time, limits: { idleMs: 600, pingMs: 200 } });
  const there = (r) => n.peers.list().some((p) => p.key === r.key);
  const quiet = await rogue(n);
  const silent = await rogue(n);
  // What the node sent these rogues has come to them (their ends have read every byte), and what
  // their ends sent has come to the node: a link says by itself that bytes came, and that word
  // is word of a peer. Read after the asking, it would keep the silent one, and rightly.
  const sockets = [quiet, silent].map((r) => [r, [...n.peers.peers].find((p) => p.key.endsWith(`:${r.port}`)).socket]);
  const heard = () => settled(() => sockets.every(([r, s]) => r.socket.bytesRead === s.bytesWritten && s.bytesRead === r.socket.bytesWritten), 'read by the rogues and the node');
  // The clock moves a due time at a time until both have been asked.
  const asked = () => quiet.asked(T.ping).length === 1 && silent.asked(T.ping).length === 1;
  await timeUntil(time, asked, 2000, heard, 'both asked');
  // The quiet one answers at once; the host stands still past the minute before the node
  // reads the answer, and the check fires late, before anything is read. The silent one
  // answers nothing.
  quiet.send({ t: T.pong });
  time.late(time.ms + 1000);
  await readAll([quiet]);
  time.to(time.ms);
  await settled(() => !there(silent), 'the silent one closed');
  assert.deepEqual([there(quiet), quiet.closed, n.faults()], [true, null, []]);
  assert.deepEqual(n.events.filter((e) => e.type === 'closed').map((e) => [e.key, e.reason]), [[silent.key, 'dead']]);
  // And the late check goes on as the one chain of checks of the peer that stayed (PROT round
  // 8 P3-2): the quiet one now falls silent, sending nothing more, so it is asked again after
  // idleMs, and when nothing comes in pingMs more its link is closed. No fault.
  const [, qs] = sockets[0];
  const read = () => settled(() => quiet.socket.bytesRead === qs.bytesWritten, 'read by the quiet one');
  await timeTo(time, time.ms + 600 + 200 + 50, read);
  assert.equal(quiet.asked(T.ping).length, 2, 'the quiet one asked again');
  await settled(() => !there(quiet) && quiet.closed !== null, 'the quiet one closed');
  assert.deepEqual(n.faults(), []);
  assert.deepEqual(n.events.filter((e) => e.type === 'closed').map((e) => [e.key, e.reason]), [[silent.key, 'dead'], [quiet.key, 'dead']]);
});

test('a link from which nothing at all comes is asked whether its peer is there, and closed when nothing comes still: its place is free and the peer may come again at once; a peer that answers stays, however quiet (C-867 item 9)', async () => {
  // Two minutes with nothing from a peer, then the asking, and a minute for anything at
  // all to come. (600 ms and 200 ms here.)
  assert.deepEqual([PEER.idleMs, PEER.pingMs, T.ping, T.pong], [120_000, 60_000, 14, 15]);
  const clock = newClock();
  const n = await node(clock, { limits: { idleMs: 600, pingMs: 200 } });
  const closes = () => n.events.filter((e) => e.type === 'closed').map((e) => [e.key, e.reason]);
  const there = (r) => n.peers.list().some((p) => p.key === r.key);
  const pings = (r) => r.asked(T.ping).length;
  // A peer whose end is there no more, though nothing says so: nothing comes from it.
  // (It takes nothing either: an end that reads what it is sent says so on its link, and
  // that is word of it, C-883 item 1.)
  const dead = await rogue(n);
  dead.socket.pause();
  const came = Date.now();
  // A quiet peer: it says nothing of its own, and answers when it is asked.
  const quiet = await rogue(n);
  let answered = 0;
  const answer = () => {
    for (; answered < pings(quiet); answered++) quiet.send({ t: T.pong });
  };
  // A peer that has something to say now and then is not asked at all.
  const talks = await rogue(n);
  const say = setInterval(() => talks.send({ t: T.tip, tip: n.node.genesis.id, height: 0, work: 0n }), 100);
  // A peer that says it is there all the while, unasked, and nothing else: an answer no
  // one asked for is no word of a peer (C-883 item 2), so it is asked as a quiet one is.
  // (What it says next is then its answer.)
  const eager = await rogue(n);
  const insist = setInterval(() => eager.send({ t: T.pong }), 100);
  try {
    assert.equal(there(dead), true);
    await pause(200);
    assert.deepEqual([pings(quiet), there(dead)], [0, true]);
    // 600 ms with nothing from it: it is asked, once. 200 ms more with nothing: closed
    // (not 600 more). No fault, and no one else is closed.
    await settled(() => (answer(), !there(dead)), 'closed');
    assert.ok(Date.now() - came >= 780 && Date.now() - came < 1400, `${Date.now() - came} ms`);
    // (What was sent to it, read now: it was asked once.)
    dead.socket.resume();
    await settled(() => dead.closed !== null, 'seen at its end');
    assert.deepEqual([closes(), pings(dead), there(dead), n.faults()], [[[dead.key, 'dead']], 1, false, []]);
    // Its place is free: it comes again at once, and is a peer.
    const again = await back(n, dead);
    assert.deepEqual([again.closed, there(again)], [null, true]);
    again.socket.pause();
    // A second and more: the quiet peer was asked again and again, answered each time, and
    // stays. The peer that talks was never asked.
    for (let i = 0; i < 20; i++) {
      await pause(100);
      answer();
    }
    assert.ok(pings(quiet) >= 3 && pings(quiet) <= 6, `${pings(quiet)} askings`);
    assert.deepEqual([there(quiet), quiet.closed, pings(talks), there(talks), n.faults()], [true, null, 0, true, []]);
    assert.ok(pings(eager) >= 3 && pings(eager) <= 6, `${pings(eager)} askings`);
    assert.deepEqual([there(eager), eager.closed], [true, null]);
    // (The peer that came again said nothing more, and is closed as before.)
    assert.deepEqual([there(again), closes().map(([, reason]) => reason)], [false, ['dead', 'dead']]);
    // Anything at all that comes is an answer, not only the word for it: a new peer is
    // asked, says where its chain ends, and stays.
    const late = await rogue(n);
    await settled(() => (answer(), pings(late) === 1), 'asked');
    late.send({ t: T.tip, tip: n.node.genesis.id, height: 0, work: 0n });
    await pause(250);
    answer();
    assert.deepEqual([late.closed, there(late), pings(late)], [null, true, 1]);
    // A part of a frame is word of a peer too: one whose frame takes a second to come, 48
    // bytes every 50 ms, is not asked and not closed while it comes.
    const slow = await rogue(n);
    const direct = slow.socket.write.bind(slow.socket);
    let waits = Buffer.alloc(0);
    slow.socket.write = (bytes, done) => {
      waits = Buffer.concat([waits, bytes]);
      if (typeof done === 'function') done();
      return true;
    };
    const drip = setInterval(() => {
      if (waits.length === 0) return;
      direct(waits.subarray(0, 48));
      waits = waits.subarray(48);
    }, 50);
    try {
      slow.send({ t: T.tip, tip: n.node.genesis.id, height: 0, work: 0n });
      await settled(() => waits.length > 900, 'the frame waits');
      await settled(() => (answer(), waits.length === 0), 'sent');
      assert.deepEqual([pings(slow), slow.closed, there(slow)], [0, null, true]);
    } finally {
      clearInterval(drip);
    }
    // A node that is asked answers at once, and an answer no one asked for is no fault.
    quiet.send({ t: T.ping });
    await settled(() => quiet.asked(T.pong).length === 1, 'answered');
    talks.send({ t: T.pong });
    await pause(60);
    assert.deepEqual([n.faults(), talks.closed], [[], null]);
  } finally {
    clearInterval(say);
    clearInterval(insist);
  }
  // Two nodes with nothing to say to each other stay peers: each answers the other.
  const a = await node(clock, { limits: { idleMs: 150, pingMs: 100 } });
  const b = await node(clock, { limits: { idleMs: 150, pingMs: 100 } });
  await join(a, b);
  await pause(900);
  assert.deepEqual([a.peers.list().length, b.peers.list().length, a.faults(), b.faults(), a.events.concat(b.events).filter((e) => e.type === 'closed')], [1, 1, [], [], []]);
});

