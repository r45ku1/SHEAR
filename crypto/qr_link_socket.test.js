// The peer link over real sockets on this machine (roadmap R164): linkOver() runs one end of a
// link on a socket. Loopback only, ports chosen by the system.
import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import { randomBytes } from 'node:crypto';

import { linkOver, linkSealedBytes, LinkEnd, LINK, LINK_REPLY_BYTES } from './qr/link.js';
import { QR_REGTEST_BOOK } from './qr/params.js';

const BOOK = QR_REGTEST_BOOK;
const until = (what) => new Promise((done) => { what(done); });
const pause = (ms) => new Promise((done) => { setTimeout(done, ms); });

// A listener whose every connection is the responder end of a link; `events` records what
// each saw.
async function listener(opts = {}) {
  const ends = [];
  const server = net.createServer((socket) => {
    const seen = { socket, frames: [], open: 0, closed: [] };
    seen.link = linkOver(socket, {
      role: 'responder', book: BOOK, ...opts,
      onOpen: () => { seen.open += 1; },
      onFrame: (f) => { seen.frames.push(f); },
      onClose: (reason) => { seen.closed.push(reason); },
    });
    ends.push(seen);
  });
  await until((done) => server.listen(0, '127.0.0.1', done));
  return { server, ends, port: server.address().port, stop: () => until((done) => { for (const e of ends) e.socket.destroy(); server.close(done); }) };
}
async function dial(port, opts = {}) {
  const socket = net.connect(port, '127.0.0.1');
  const seen = { socket, frames: [], open: 0, closed: [] };
  seen.link = linkOver(socket, {
    role: 'initiator', book: BOOK, ...opts,
    onOpen: () => { seen.open += 1; },
    onFrame: (f) => { seen.frames.push(f); },
    onClose: (reason) => { seen.closed.push(reason); },
  });
  return seen;
}
// An end of a link the test has in hand: it says that bytes came to it only when told
// (`say(count)`), and what it says is the test's to choose. `got`: the bytes it has had.
async function rawDial(port) {
  const socket = net.connect(port, '127.0.0.1');
  const end = new LinkEnd({ role: 'initiator', book: BOOK });
  const raw = { socket, end, got: 0, frames: [], closed: false };
  socket.on('data', (bytes) => {
    raw.got += bytes.length;
    const out = end.feed(bytes);
    for (const b of out.send) socket.write(b);
    raw.frames.push(...out.frames);
  });
  socket.on('error', () => {});
  socket.on('close', () => { raw.closed = true; });
  socket.write(end.start());
  await settled(() => end.open);
  raw.say = (count) => socket.write(end.sealAck(count));
  return raw;
}
async function settled(check, ms = 5000) {
  const end = Date.now() + ms;
  while (!check()) {
    if (Date.now() > end) throw new Error('not settled in time');
    await pause(5);
  }
}

test('two nodes open a link over a socket and carry frames both ways; a close is seen at the other end', async () => {
  const l = await listener();
  try {
    const a = await dial(l.port);
    assert.equal(a.link.send(Buffer.from('too early')), false);
    await settled(() => a.open === 1 && l.ends[0]?.open === 1);
    const b = l.ends[0];
    assert.deepEqual([a.link.open, b.link.open], [true, true]);
    assert.ok(a.link.sessionId.equals(b.link.sessionId));
    const big = randomBytes(300_000);
    assert.equal(a.link.send(Buffer.from('hello')), true);
    assert.equal(a.link.send(big), true);
    assert.equal(b.link.send(Buffer.from('and you')), true);
    await settled(() => b.frames.length === 2 && a.frames.length === 1);
    assert.deepEqual(b.frames, [Buffer.from('hello'), big]);
    assert.deepEqual(a.frames, [Buffer.from('and you')]);
    a.link.close('done');
    await settled(() => b.closed.length === 1);
    assert.deepEqual([a.closed, b.closed], [['done'], ['peer_closed']]);
    assert.deepEqual([a.link.open, b.link.open, a.socket.destroyed, b.socket.destroyed], [false, false, true, true]);
    assert.equal(a.link.send(Buffer.from('late')), false);
    // A close is told once.
    a.link.close('again');
    b.link.close('again');
    assert.deepEqual([a.closed, b.closed], [['done'], ['peer_closed']]);
  } finally {
    await l.stop();
  }
});

test('a connection that does not finish the handshake in time is dropped, also when it trickles bytes', async () => {
  const l = await listener({ handshakeMs: 200 });
  try {
    // Silent.
    const silent = net.connect(l.port, '127.0.0.1');
    await settled(() => l.ends.length === 1);
    const t0 = Date.now();
    await settled(() => l.ends[0].closed.length === 1);
    assert.deepEqual(l.ends[0].closed, ['handshake_timeout']);
    assert.ok(Date.now() - t0 < 2000);
    await settled(() => silent.destroyed || silent.readableEnded || l.ends[0].socket.destroyed);
    silent.destroy();
    // A real hello, a byte at a time, too slowly: the time allowed is for the whole
    // handshake, not between bytes.
    const slow = net.connect(l.port, '127.0.0.1');
    const hello = new LinkEnd({ role: 'initiator', book: BOOK }).start();
    let at = 0;
    const drip = setInterval(() => { if (!slow.destroyed && at < hello.length) slow.write(hello.subarray(at, ++at)); }, 20);
    await settled(() => l.ends.length === 2 && l.ends[1].closed.length === 1);
    clearInterval(drip);
    slow.destroy();
    assert.deepEqual(l.ends[1].closed, ['handshake_timeout']);
    assert.equal(l.ends[1].open, 0);
    // The default allows ten seconds.
    assert.equal(LINK.handshakeMs, 10_000);
  } finally {
    await l.stop();
  }
});

// The host stands still: nothing else runs for `ms` (a busy wait, on purpose, never a wait for
// something to happen).
const standStill = (ms) => {
  const until = Date.now() + ms;
  while (Date.now() < until);
};

test('a handshake whose last message came in time is not dropped when the host was too loaded to run its timer at its time: the timer that fires late judges only after the socket is read (PROT round 7, the stall finding)', async () => {
  // 200 ms for the handshake here. The dialling end sends its last message of it, and the host
  // stands still 300 ms before the other end has read it: when the loop runs again the other
  // end's time is out, and its timer runs before its socket is read.
  const l = await listener({ handshakeMs: 200 });
  const socket = net.connect(l.port, '127.0.0.1');
  try {
    const end = new LinkEnd({ role: 'initiator', book: BOOK });
    let before = null;
    socket.on('data', (bytes) => {
      const out = end.feed(bytes);
      for (const b of out.send) socket.write(b);
      if (end.open && before === null) {
        // (The other end has not read it yet, and has not been dropped yet.)
        before = [l.ends[0].open, [...l.ends[0].closed]];
        standStill(300);
      }
    });
    socket.on('error', () => {});
    socket.write(end.start());
    await settled(() => l.ends[0]?.open === 1 || l.ends[0]?.closed.length > 0);
    await pause(20);
    assert.deepEqual([before, l.ends[0].open, l.ends[0].closed, l.ends[0].link.open], [[0, []], 1, [], true]);
  } finally {
    socket.destroy();
    await l.stop();
  }
});

test('bytes that are no link end the connection with the reason, and no frame comes of them', async () => {
  const l = await listener();
  try {
    const raw = net.connect(l.port, '127.0.0.1');
    raw.write(Buffer.alloc(64, 0x41));
    raw.write(Buffer.alloc(5000, 0x41));
    await settled(() => l.ends[0]?.closed.length === 1);
    assert.deepEqual(l.ends[0].closed, ['qr_link_hello']);
    assert.deepEqual([l.ends[0].open, l.ends[0].frames.length, l.ends[0].socket.destroyed], [0, 0, true]);
    raw.destroy();
    // A hello of another book.
    const other = await dial(l.port, { book: Buffer.alloc(48, 3) });
    await settled(() => l.ends[1]?.closed.length === 1 && other.closed.length === 1);
    assert.deepEqual(l.ends[1].closed, ['qr_link_book']);
    assert.deepEqual(other.closed, ['peer_closed']);
    // An open link, then bytes on its socket that the link did not seal.
    const a = await dial(l.port);
    await settled(() => a.open === 1 && l.ends[2]?.open === 1);
    a.socket.write(Buffer.alloc(40, 7));
    await settled(() => l.ends[2].closed.length === 1);
    assert.deepEqual(l.ends[2].closed, ['qr_link_auth']);
    assert.equal(l.ends[2].frames.length, 0);
    await settled(() => a.closed.length === 1);
  } finally {
    await l.stop();
  }
});

test('a peer that does not read is dropped once too much is waiting for it', async () => {
  const l = await listener({ maxQueued: 256 * 1024 });
  try {
    // The dialer never reads after the handshake.
    const a = await dial(l.port);
    await settled(() => a.open === 1 && l.ends[0]?.open === 1);
    a.socket.pause();
    const b = l.ends[0];
    let sent = 0;
    const chunk = Buffer.alloc(64 * 1024, 1);
    while (b.link.send(chunk) && sent < 10_000) sent += 1;
    assert.ok(sent < 10_000, 'the sender stopped');
    assert.deepEqual(b.closed, ['send_queue_full']);
    assert.equal(b.socket.destroyed, true);
    assert.ok(b.link.queued <= 256 * 1024 + chunk.length + 64);
  } finally {
    await l.stop();
  }
});

test('a long answer is sent as the socket takes it: a slow reader holds up its own answer, and little of it waits', async () => {
  const l = await listener({ maxQueued: 1024 * 1024, sendAhead: 128 * 1024 });
  try {
    const a = await dial(l.port);
    await settled(() => a.open === 1 && l.ends[0]?.open === 1);
    a.socket.pause();
    const b = l.ends[0];
    // 64 MiB in frames of 256 KiB, each made only when the link takes it.
    const count = 256;
    const size = 256 * 1024;
    let made = 0;
    const frames = (function* answer() {
      for (let i = 0; i < count; i++) {
        made += 1;
        yield Buffer.alloc(size, i);
      }
    })();
    let ended = 0;
    assert.equal(b.link.stream(frames, () => { ended += 1; }), true);
    // One long answer at a time.
    assert.equal(b.link.stream([Buffer.alloc(1)].values()), false);
    await pause(300);
    // The reader does not read: only what the system's own buffers took was made, and no
    // more than the bound waits here.
    assert.ok(made > 1 && made < count / 2, `made ${made}`);
    assert.ok(b.link.queued <= 128 * 1024 + size + 64, `queued ${b.link.queued}`);
    assert.deepEqual([b.closed, b.link.streaming, ended], [[], true, 0]);
    // A frame sent meanwhile is not held up by the answer.
    assert.equal(b.link.send(Buffer.from('between')), true);
    a.socket.resume();
    await settled(() => a.frames.length === count + 1, 30_000);
    assert.deepEqual([made, ended, b.link.streaming, b.closed, a.closed], [count, 1, false, [], []]);
    const answer = a.frames.filter((f) => f.length === size);
    assert.equal(answer.length, count);
    answer.forEach((f, i) => assert.ok(f[0] === (i & 255) && f[size - 1] === (i & 255), `frame ${i}`));
    // The next answer can go, and ends at once when it has nothing.
    assert.equal(b.link.stream([Buffer.from('after')].values(), () => { ended += 1; }), true);
    assert.equal(b.link.stream([].values(), () => { ended += 1; }), true);
    await settled(() => a.frames.length === count + 2 && ended === 3);
    assert.equal(a.frames.at(-1).toString(), 'after');
    // An answer that cannot be made ends the link, as a fault of this end.
    assert.equal(b.link.stream((function* broken() { throw new Error('no'); })()), true);
    await settled(() => b.closed.length === 1);
    assert.deepEqual(b.closed, ['send_fault']);
    assert.equal(b.link.stream([Buffer.alloc(1)].values()), false);
  } finally {
    await l.stop();
  }
});

// A long answer of `count` frames of `size` bytes, each made when the link takes it.
const answer = (count, size, seen) => (function* frames() {
  for (let i = 0; i < count; i++) {
    seen.made += 1;
    yield Buffer.alloc(size, i);
  }
})();
const timers = () => process.getActiveResourcesInfo().filter((kind) => kind === 'Timeout').length;
// A paused socket reads at most `bytes` each time this is called.
const sip = (socket, bytes) => socket.read(bytes) ?? socket.read();

test('while something waits to be sent the socket takes some of it in time, or the link is ended: a peer that reads nothing', async () => {
  // 300 ms.
  const l = await listener({ maxQueued: 1024 * 1024, sendAhead: 128 * 1024, stallMs: 300 });
  try {
    const size = 256 * 1024;
    // A peer that reads. A short answer goes over, and long after it the link is still there.
    const a = await dial(l.port);
    await settled(() => a.open === 1 && l.ends[0]?.open === 1);
    const read = { made: 0 };
    assert.equal(l.ends[0].link.stream(answer(2, size, read)), true);
    await settled(() => a.frames.length === 2);
    await pause(900);
    assert.deepEqual([l.ends[0].closed, a.closed], [[], []]);
    // 16 MiB go over, and the link stays; and one more answer on the same link.
    assert.equal(l.ends[0].link.stream(answer(64, size, read)), true);
    await settled(() => a.frames.length === 66, 30_000);
    await pause(600);
    assert.deepEqual([l.ends[0].closed, a.closed, read.made], [[], [], 66]);
    assert.equal(l.ends[0].link.stream(answer(8, size, read)), true);
    await settled(() => a.frames.length === 74, 30_000);
    await pause(600);
    assert.deepEqual([l.ends[0].closed, a.closed, l.ends[0].link.queued], [[], [], 0]);
    // A peer that stops reading: the system's buffers take some, and then the socket takes
    // no more. 300 ms after the last of it, the link is ended. The answer is not made to its
    // end.
    const b = await dial(l.port);
    await settled(() => b.open === 1 && l.ends[1]?.open === 1);
    b.socket.pause();
    const unread = { made: 0 };
    const started = Date.now();
    assert.equal(l.ends[1].link.stream(answer(256, size, unread)), true);
    await pause(250);
    assert.deepEqual(l.ends[1].closed, []);
    await settled(() => l.ends[1].closed.length === 1, 20_000);
    assert.deepEqual(l.ends[1].closed, ['send_stall']);
    assert.ok(unread.made < 128 && Date.now() - started >= 300, `made ${unread.made} in ${Date.now() - started} ms`);
    assert.equal(l.ends[1].socket.destroyed, true);
    // The same for frames that are no long answer: they wait, the peer reads nothing, the
    // link is ended. An answer cannot begin on it then.
    const c = await dial(l.port);
    await settled(() => c.open === 1 && l.ends[2]?.open === 1);
    c.socket.pause();
    for (let i = 0; i < 64 && l.ends[2].link.queued < 128 * 1024 && l.ends[2].closed.length === 0; i++) {
      l.ends[2].link.send(Buffer.alloc(size, 1));
      await pause(25);
    }
    await settled(() => l.ends[2].closed.length === 1, 20_000);
    const choked = { made: 0 };
    assert.deepEqual([l.ends[2].closed, l.ends[2].link.stream(answer(4, size, choked)), choked.made], [['send_stall'], false, 0]);
    // A link that ends while something waits leaves no timer behind; nor does one on which
    // nothing waits any more.
    const d = await dial(l.port);
    await settled(() => d.open === 1 && l.ends[3]?.open === 1);
    const idle = timers();
    d.socket.pause();
    assert.equal(l.ends[3].link.stream(answer(256, size, { made: 0 })), true);
    await pause(50);
    assert.equal(timers(), idle + 1);
    d.socket.destroy();
    await settled(() => l.ends[3].closed.length === 1);
    assert.deepEqual([l.ends[3].closed, timers()], [['peer_closed'], idle]);
    assert.equal(l.ends[0].link.send(Buffer.alloc(size, 1)), true);
    await settled(() => a.frames.length === 75 && l.ends[0].link.queued === 0);
    assert.equal(timers(), idle);
    // The time runs from when something came to wait, not from before: a link on which
    // nothing waited for long, and whose socket is slow to take the next frame (here each
    // write is told 100 ms late), is not ended for the time that passed with nothing to send.
    await pause(600);
    const direct = l.ends[0].socket.write.bind(l.ends[0].socket);
    l.ends[0].socket.write = (bytes, done) => direct(bytes, () => { setTimeout(done, 100); });
    assert.equal(l.ends[0].link.send(Buffer.alloc(1024, 2)), true);
    await settled(() => a.frames.length === 76 && l.ends[0].link.queued === 0);
    l.ends[0].socket.write = direct;
    assert.deepEqual(l.ends[0].closed, []);
    // A frame that comes to wait when nothing waited, for a peer that reads nothing: the
    // wait begins with it. Small frames, one at a time, until the socket takes no more: the
    // link is ended 300 ms on.
    const f = await dial(l.port);
    await settled(() => f.open === 1 && l.ends.at(-1)?.open === 1);
    f.socket.pause();
    const full = l.ends.at(-1);
    for (let i = 0; i < 20_000 && full.link.queued === 0; i++) {
      assert.equal(full.link.send(Buffer.alloc(8 * 1024, 3)), true);
      await settled(() => full.link.queued === 0, 100).catch(() => {});
    }
    assert.ok(full.link.queued > 0 && full.link.queued <= 16 * 1024, `${full.link.queued} wait`);
    // (300 ms from when it came to wait, and the test has seen 100 ms of those go by.)
    await settled(() => full.closed.length === 1, 450);
    assert.deepEqual(full.closed, ['send_stall']);
    // An answer whose making ends the link is not said to have ended.
    const e = await dial(l.port);
    await settled(() => e.open === 1 && l.ends.at(-1)?.open === 1);
    let ended = 0;
    const last = l.ends.at(-1);
    const own = last.link;
    // eslint-disable-next-line require-yield
    assert.equal(own.stream((function* closing() { own.close('own'); })(), () => { ended += 1; }), true);
    assert.deepEqual([last.closed, ended, own.streaming], [['own'], 0, false]);
    // The link that reads is untouched by all of it.
    assert.deepEqual(l.ends[0].closed, []);
  } finally {
    await l.stop();
  }
});

test('a sender whose reader said in time that bytes came is not hung up on when the host was too loaded to run its wait at its time: the wait that fires late judges only after the socket is read (PROT round 7, the stall finding)', async () => {
  // The sender's wait is 200 ms here. Its reader takes nothing for a while, then takes a
  // little and says so; the host stands still 300 ms before the sender has read that word:
  // when the loop runs again the sender's wait is out, and its timer runs before its socket
  // is read. (A drain cannot be held back so from a plain socket: the reader's word is what
  // renews the wait here, by the same rule.)
  const l = await listener({ maxQueued: 32 * 1024 * 1024, sendAhead: 128 * 1024, stallMs: 200 });
  try {
    const raw = await rawDial(l.port);
    await settled(() => l.ends[0]?.open === 1);
    const b = l.ends[0];
    raw.socket.pause();
    // 64 MiB: far more than the system's buffers hold.
    assert.equal(b.link.stream(answer(4096, 16 * 1024, { made: 0 })), true);
    // The sender's socket takes no more: nothing has left what waits for 30 ms.
    let was = b.link.queued;
    let since = Date.now();
    await settled(() => {
      if (b.link.queued !== was) [was, since] = [b.link.queued, Date.now()];
      return was > 0 && Date.now() - since >= 30;
    });
    // (In the check phase of the loop: the timers run next, then the sockets are read.)
    const before = await new Promise((done) => {
      setImmediate(() => {
        const had = raw.got;
        sip(raw.socket, 16 * 1024);
        assert.ok(raw.got > had, 'the reader took bytes');
        raw.say(raw.got);
        const was2 = [[...b.closed], b.link.queued > 0];
        standStill(300);
        done(was2);
      });
    });
    await pause(20);
    assert.deepEqual([before, b.closed, raw.closed], [[[], true], [], false]);
    // It takes nothing more: the wait from its word runs out, and the link is ended.
    await settled(() => b.closed.length === 1);
    assert.deepEqual(b.closed, ['send_stall']);
  } finally {
    await l.stop();
  }
});

test('a peer that reads slowly is not hung up on, however long its answer takes (C-864 item 5); one that then reads nothing is', async () => {
  // Two seconds without the socket taking anything end a link here.
  const l = await listener({ maxQueued: 16 * 1024 * 1024, sendAhead: 128 * 1024, stallMs: 2000 });
  let trickle = null;
  try {
    // A peer that reads 200 KiB ten times a second, about 2 MiB a second: 40 MiB in frames
    // of 16 KiB take it some twenty seconds, ten times the wait. Every frame comes, and the
    // link stays. (At that pace the socket takes something every half second or so: a
    // reader's system says there is room again only in steps.)
    const a = await dial(l.port);
    await settled(() => a.open === 1 && l.ends[0]?.open === 1);
    a.socket.pause();
    trickle = setInterval(() => { sip(a.socket, 200 * 1024); }, 100);
    const slow = { made: 0 };
    const started = Date.now();
    assert.equal(l.ends[0].link.stream(answer(2560, 16 * 1024, slow)), true);
    // What waits is given to the socket a part at a time (16 KiB), so that the socket is
    // seen to take some of it though the whole of a frame takes long: in the middle of the
    // answer one frame of 12 MiB is sent, which at this pace takes six seconds.
    assert.equal(LINK.sliceBytes, 16 * 1024);
    await pause(3000);
    assert.deepEqual([l.ends[0].closed, slow.made < 2560], [[], true]);
    assert.equal(l.ends[0].link.send(Buffer.alloc(12 * 1024 * 1024, 7)), true);
    await settled(() => a.frames.length === 2561 || l.ends[0].closed.length > 0, 180_000);
    const ms = Date.now() - started;
    assert.deepEqual([l.ends[0].closed, a.closed, slow.made, a.frames.length], [[], [], 2560, 2561]);
    assert.ok(ms > 20_000 && a.frames.filter((f) => f.length === 12 * 1024 * 1024).length === 1, `${ms} ms`);
    // It reads nothing more. An answer begins: the system's buffers take some of it, and
    // two seconds after the socket last took a part the link is ended.
    clearInterval(trickle);
    trickle = null;
    const last = { made: 0 };
    const from = Date.now();
    assert.equal(l.ends[0].link.stream(answer(4096, 16 * 1024, last)), true);
    await settled(() => l.ends[0].closed.length === 1, 20_000);
    assert.deepEqual(l.ends[0].closed, ['send_stall']);
    assert.ok(last.made < 4096 && Date.now() - from >= 2000, `${Date.now() - from} ms`);
    // In use a link waits ten minutes: a peer that reads 8 KiB a second is seen to move in
    // steps of up to 2 MiB, four minutes and more apart.
    assert.equal(LINK.stallMs, 600_000);
  } finally {
    clearInterval(trickle);
    await l.stop();
  }
});

test('what came whole before the bytes that end a link is given first, in its order, however the bytes were cut: the link is opened, its frames are read, and then it is ended for the fault', async () => {
  const l = await listener({ maxFrame: 4096 });
  // An end by hand, so that its bytes go out as the test cuts them.
  const end = new LinkEnd({ role: 'initiator', book: BOOK });
  const socket = net.connect(l.port, '127.0.0.1');
  try {
    await until((done) => socket.once('connect', done));
    socket.write(end.start());
    let confirm = null;
    socket.on('data', (bytes) => {
      if (confirm === null) {
        const out = end.feed(bytes);
        if (end.open) confirm = Buffer.concat(out.send);
      }
    });
    await settled(() => confirm !== null);
    // In one piece: the end of the handshake, a frame, and the start of a frame above
    // what the other end takes (its length is known from its first 20 bytes).
    socket.write(Buffer.concat([confirm, end.seal(Buffer.from('one')), end.seal(Buffer.alloc(4097)).subarray(0, 20)]));
    await settled(() => l.ends[0]?.closed.length === 1);
    const b = l.ends[0];
    assert.deepEqual([b.open, b.frames.map(String), b.closed], [1, ['one'], ['qr_link_frame_size']]);
  } finally {
    socket.destroy();
    await l.stop();
  }
});

test('a frame is sent when it is made: one that follows another is not held back by the system until the first is confirmed (C-873)', async () => {
  const l = await listener();
  try {
    const a = await dial(l.port);
    await settled(() => a.open === 1 && l.ends[0]?.open === 1);
    const b = l.ends[0];
    await pause(100);
    // The two ends talk in turn; then one sends two short frames, one behind the other,
    // and the other end says nothing meanwhile: the way of a word that bytes came, and a
    // message behind it. Left to the system, the second waits for the first to be
    // confirmed, which a system that has nothing to send back puts off (40 ms and more).
    // Ten times: never once is it held.
    const took = [];
    for (let i = 0; i < 10; i++) {
      for (let turn = 0; turn < 3; turn++) {
        const [had, has] = [a.frames.length, b.frames.length];
        assert.equal(b.link.send(Buffer.from('ask')), true);
        await settled(() => a.frames.length === had + 1);
        assert.equal(a.link.send(Buffer.from('answer')), true);
        await settled(() => b.frames.length === has + 1);
      }
      const from = performance.now();
      const n = b.frames.length;
      assert.equal(a.link.send(Buffer.from('one')), true);
      await new Promise((done) => { setImmediate(done); });
      assert.equal(a.link.send(Buffer.from('two')), true);
      await settled(() => b.frames.length === n + 2);
      took.push(performance.now() - from);
      await pause(60);
    }
    assert.ok(Math.max(...took) < 20, `${took.map((ms) => ms.toFixed(1)).join(' ')} ms`);
  } finally {
    await l.stop();
  }
});

test('a reader says so when bytes come to it, and each word of it renews the sender\'s wait: one that takes its bytes far more slowly than the socket shows is not hung up on, however slow, and one that takes nothing is (C-873)', async () => {
  // The sender's wait is 400 ms here (ten minutes in use). The reader says that bytes
  // came at most every 100 ms (every 30 seconds in use).
  assert.deepEqual([LINK.stallMs, LINK.ackMs], [600_000, 30_000]);
  const l = await listener({ maxQueued: 32 * 1024 * 1024, sendAhead: 128 * 1024, stallMs: 400 });
  let trickle = null;
  try {
    // The reader takes 16 KiB ten times a second. The sender's socket is seen to take a
    // part only when the reader's system says there is room again, in steps far apart at
    // this pace: without the reader's word the 400 ms run out between two of them.
    // (That is the reader of 3.5 KiB a second and less against the ten minutes.)
    const a = await dial(l.port, { ackMs: 100 });
    await settled(() => a.open === 1 && l.ends[0]?.open === 1);
    const b = l.ends[0];
    a.socket.pause();
    trickle = setInterval(() => { sip(a.socket, 16 * 1024); }, 100);
    // How long the sender's socket went without taking a part, at most.
    let gap = 0;
    let last = Date.now();
    let was = b.link.queued;
    const watch = setInterval(() => {
      if (b.link.queued < was) last = Date.now();
      was = b.link.queued;
      if (was > 0) gap = Math.max(gap, Date.now() - last);
      else last = Date.now();
    }, 20);
    const started = Date.now();
    const slow = { made: 0 };
    // 2 MiB in frames of 16 KiB, and among them one frame of 4 MiB: while that one comes,
    // no whole frame does for 25 seconds, and the reader says that bytes came all the same.
    assert.equal(b.link.stream(answer(128, 16 * 1024, slow)), true);
    assert.equal(b.link.send(Buffer.alloc(4 * 1024 * 1024, 9)), true);
    try {
      await settled(() => a.frames.length === 129 || b.closed.length > 0, 120_000);
    } finally {
      clearInterval(watch);
    }
    // Every frame came, 6 MiB of them, and the link is there. The socket did go longer
    // than the wait without taking a part: the reader's word is what kept the link.
    assert.deepEqual([b.closed, a.closed, a.frames.length, a.frames.filter((f) => f.length === 16 * 1024).length, a.frames.filter((f) => f.length === 4 * 1024 * 1024).length], [[], [], 129, 128, 1]);
    assert.ok(gap > 600 && Date.now() - started > 20_000, `${gap} ms without a part, ${Date.now() - started} ms in all`);
    // What the reader said is no frame of its peer's: nothing came to the sender as one.
    assert.equal(b.frames.length, 0);
    // It takes nothing more, and says nothing more: 400 ms after the socket last took a
    // part, the link is ended.
    clearInterval(trickle);
    trickle = null;
    const none = { made: 0 };
    const from = Date.now();
    assert.equal(b.link.stream(answer(4096, 16 * 1024, none)), true);
    await settled(() => b.closed.length === 1, 20_000);
    assert.deepEqual(b.closed, ['send_stall']);
    assert.ok(none.made < 4096 && Date.now() - from >= 400, `${Date.now() - from} ms`);
  } finally {
    clearInterval(trickle);
    await l.stop();
  }
});

test('the word that bytes came is said no more often than every so long, and believed no more often than twenty times a second: more of them end the link (C-873)', async () => {
  assert.deepEqual([LINK.ackPerSec, LINK.ackBurst], [20, 100]);
  const l = await listener();
  try {
    // A reader that says so at most every 200 ms (every 30 seconds in use).
    const a = await dial(l.port, { ackMs: 200 });
    await settled(() => a.open === 1 && l.ends[0]?.open === 1);
    const b = l.ends[0];
    await pause(300);
    let came = 0;
    b.socket.on('data', (bytes) => { came += bytes.length; });
    // 30 frames come to it in 600 ms: it says so at once, and then every 200 ms while
    // more come. Three words or four, not thirty; and none of them is a frame to its peer.
    for (let i = 0; i < 30; i++) {
      assert.equal(b.link.send(Buffer.from('more')), true);
      await pause(20);
    }
    await pause(400);
    const words = came / linkSealedBytes(8);
    assert.ok(a.frames.length === 30 && b.frames.length === 0 && words >= 3 && words <= 5, `${words} words`);
    // A hundred of them at once are still believed, and twenty more for each second after.
    assert.deepEqual([b.closed, a.closed], [[], []]);
    // (An empty frame is a frame as any other, and no such word.)
    assert.equal(b.link.send(Buffer.alloc(0)), true);
    await settled(() => a.frames.length === 31);
    assert.equal(a.frames[30].length, 0);
    // An end that says so by hand, each time a byte more (C-883 item 2). A hundred words
    // at once are still believed, and twenty more for each second after.
    const r = await rawDial(l.port);
    await settled(() => l.ends[1]?.open === 1);
    const c = l.ends[1];
    await pause(1000);
    let count = 0;
    for (let i = 0; i < 100; i++) r.say(count += 1);
    await pause(1000);
    for (let i = 0; i < 15; i++) r.say(count += 1);
    await pause(200);
    assert.deepEqual([c.closed, r.closed, c.frames.length], [[], false, 0]);
    // More than that is no reader's word: the link is ended.
    for (let i = 0; i < 100; i++) r.say(count += 1);
    await settled(() => c.closed.length === 1);
    assert.deepEqual(c.closed, ['ack_flood']);
  } finally {
    await l.stop();
  }
});

test('the wait a link has in use, ten minutes, on the test\'s clock: a reader that takes nothing is not hung up on one millisecond short of it, its word that bytes came renews it, and it is hung up on at it (C-867 item 11, C-873)', async (t) => {
  // The link's own wait, as nodes run it: no `stallMs` is given.
  assert.equal(LINK.stallMs, 600_000);
  const l = await listener({ maxQueued: 64 * 1024 * 1024 });
  // (Real time, while the test holds the timers: the system's sockets go on as ever.)
  const really = (ms) => new Promise((done) => {
    const end = performance.now() + ms;
    const go = () => (performance.now() >= end ? done() : setImmediate(go));
    go();
  });
  try {
    const a = await rawDial(l.port);
    await settled(() => l.ends[0]?.open === 1);
    const b = l.ends[0];
    a.socket.pause();
    // From here the link's timers and its clock are the test's.
    t.mock.timers.enable({ apis: ['setTimeout', 'Date'], now: Date.now() });
    // 16 MiB for a peer that reads nothing: the system's buffers take some of it, and the
    // rest waits on the link.
    for (let i = 0; i < 16; i++) assert.equal(b.link.send(Buffer.alloc(1024 * 1024, 1)), true);
    let was;
    do {
      was = b.link.queued;
      await really(300);
    } while (b.link.queued !== was);
    assert.ok(b.link.queued > 0, 'something waits');
    // Ten minutes less a millisecond after the socket last took a part: the link is there.
    t.mock.timers.tick(LINK.stallMs - 1);
    await really(50);
    assert.deepEqual([b.closed, b.link.open], [[], true]);
    // The reader's word that bytes came to it (C-873) renews the wait: the millisecond
    // passes, and ten minutes less a millisecond after that word the link is there.
    const queued = b.link.queued;
    a.say(a.got);
    await really(200);
    t.mock.timers.tick(1);
    await really(50);
    assert.deepEqual([b.closed, b.link.open, b.frames.length, b.link.queued], [[], true, 0, queued]);
    t.mock.timers.tick(LINK.stallMs - 2);
    await really(50);
    assert.deepEqual([b.closed, b.link.open], [[], true]);
    // The millisecond, with nothing taken and nothing said: ended.
    t.mock.timers.tick(1);
    await really(50);
    assert.deepEqual(b.closed, ['send_stall']);
  } finally {
    t.mock.timers.reset();
    await l.stop();
  }
});


test('the word that bytes came says how many, and is believed only when that is more than was said before and no more than the socket was given: an end that takes no bytes cannot keep its link by saying that bytes came (C-883 item 2)', async () => {
  const l = await listener({ maxQueued: 32 * 1024 * 1024, stallMs: 1000 });
  const MIB = 1024 * 1024;
  // An end that takes nothing, with 16 MiB sent to it: the system's buffers take some,
  // and the rest waits on the link. `given`: what the sender's socket has taken by then
  // (it has one part more in hand, 16 KiB at most).
  const stand = async () => {
    const r = await rawDial(l.port);
    const b = l.ends.at(-1);
    await settled(() => b.open === 1);
    r.socket.pause();
    for (let i = 0; i < 16; i++) assert.equal(b.link.send(Buffer.alloc(MIB, 1)), true);
    let was;
    do {
      was = b.link.queued;
      await pause(100);
    } while (b.link.queued !== was);
    assert.ok(b.link.queued > 0, 'something waits');
    const given = LINK_REPLY_BYTES + LINK.confirmBytes + 16 * linkSealedBytes(MIB) - b.link.queued;
    assert.ok(r.got > 0 && r.got < given);
    return { r, b, given };
  };
  try {
    // It says what did come to it, once: that renews the wait. It took nothing more, so
    // there is nothing more it can say: the link is ended a wait after its word.
    const one = await stand();
    await pause(300);
    one.r.say(one.r.got);
    const said = Date.now();
    await pause(850);
    assert.deepEqual(one.b.closed, []);
    await settled(() => one.b.closed.length === 1);
    assert.ok(Date.now() - said >= 950, `${Date.now() - said} ms`);
    assert.deepEqual(one.b.closed, ['send_stall']);
    // The same again, or less, is no word that bytes came: the link is ended at once.
    for (const less of [0, 1]) {
      const two = await stand();
      two.r.say(two.r.got);
      await pause(100);
      assert.deepEqual(two.b.closed, []);
      two.r.say(two.r.got - less);
      await settled(() => two.b.closed.length === 1);
      assert.deepEqual(two.b.closed, ['ack_false']);
    }
    // More than the sender's socket was given cannot have come: ended at once. (All that
    // the socket has taken may be said: the sender cannot tell what the system holds on
    // the way from what its peer has read.)
    const three = await stand();
    three.r.say(three.given);
    await pause(100);
    assert.deepEqual(three.b.closed, []);
    three.r.say(three.given + LINK.sliceBytes + 1);
    await settled(() => three.b.closed.length === 1);
    assert.deepEqual(three.b.closed, ['ack_false']);
  } finally {
    await l.stop();
  }
});

test('the last bytes a reader takes are said to have come too: when they came within the wait between such words, the word is said when that wait ends (C-894 item 5)', async () => {
  // A reader says that bytes came no more often than every so long. What came within
  // that wait of its last word was never said, when nothing more came after: to its
  // peer those bytes were on their way for good, and a reader that had taken all it was
  // sent looked like one that took nothing.
  const l = await listener();
  try {
    const a = await dial(l.port, { ackMs: 400 });
    await settled(() => a.open === 1 && l.ends[0]?.open === 1);
    const b = l.ends[0];
    await pause(500);
    // A frame comes: said at once.
    assert.equal(b.link.send(Buffer.from('one')), true);
    await settled(() => a.frames.length === 1 && b.link.unread === 0);
    // Another, within the wait: not said yet.
    await pause(50);
    assert.equal(b.link.send(Buffer.from('two')), true);
    await settled(() => a.frames.length === 2);
    await pause(100);
    assert.ok(b.link.unread > 0);
    // Nothing more comes. When the wait ends, it is said.
    await pause(400);
    assert.equal(b.link.unread, 0);
    // And once: nothing new came, and nothing more is said.
    let came = 0;
    b.socket.on('data', (bytes) => { came += bytes.length; });
    await pause(1000);
    assert.deepEqual([came, a.closed, b.closed], [0, [], []]);
    // The same the next time, and each time after.
    for (const word of ['three', 'four']) {
      assert.equal(b.link.send(Buffer.from(word)), true);
      await settled(() => b.link.unread === 0);
      await pause(50);
      assert.equal(b.link.send(Buffer.from(`${word} again`)), true);
      await pause(150);
      assert.ok(b.link.unread > 0, word);
      await pause(400);
      assert.equal(b.link.unread, 0, word);
      await pause(500);
    }
    assert.deepEqual([a.frames.length, a.closed, b.closed], [6, [], []]);
  } finally {
    await l.stop();
  }
});

test('a reader does not say twice that the same bytes came: when later bytes were said in their own time, the word that waited for the earlier ones is not said after them (C-894 item 5)', async (t) => {
  // (Found by a run of the whole set: a reader that took bytes every 100 ms said the
  // same count twice, when its word for bytes that came a little later went out before
  // the one that waited, and its peer ended the link for it: `ack_false`.)
  const l = await listener();
  try {
    const a = await dial(l.port, { ackMs: 1000 });
    await settled(() => a.open === 1 && l.ends[0]?.open === 1);
    const b = l.ends[0];
    const turn = () => new Promise((done) => { setImmediate(done); });
    const until = async (ok, what) => {
      for (let i = 0; i < 200_000 && !ok(); i++) await turn();
      assert.ok(ok(), what);
    };
    // The clock and the timers are the test's from here. Bytes come: said at once.
    t.mock.timers.enable({ apis: ['setTimeout', 'Date'], now: Date.now() });
    assert.equal(b.link.send(Buffer.from('one')), true);
    await until(() => a.frames.length === 1 && b.link.unread === 0, 'the first is said');
    // More come 300 ms later, within the wait between such words: said when it ends.
    t.mock.timers.tick(300);
    assert.equal(b.link.send(Buffer.from('two')), true);
    await until(() => a.frames.length === 2, 'the second came');
    assert.ok(b.link.unread > 0);
    // The wait is over, and before the reader has come to say so, more bytes come: they
    // are said in their own time, and the ones before with them.
    t.mock.timers.setTime(Date.now() + 800);
    assert.equal(b.link.send(Buffer.from('three')), true);
    await until(() => a.frames.length === 3 && b.link.unread === 0, 'all is said');
    // The word that waited has nothing left to say, now or a wait later: nothing is
    // said twice, and the link is there.
    for (let i = 0; i < 5; i++) {
      t.mock.timers.tick(500);
      for (let k = 0; k < 200; k++) await turn();
    }
    assert.deepEqual([a.closed, b.closed, b.link.unread], [[], [], 0]);
    // Bytes that come after are said as ever.
    assert.equal(b.link.send(Buffer.from('four')), true);
    await until(() => a.frames.length === 4 && b.link.unread === 0, 'the fourth is said');
    assert.deepEqual([a.closed, b.closed], [[], []]);
  } finally {
    t.mock.timers.reset();
    await l.stop();
  }
});
