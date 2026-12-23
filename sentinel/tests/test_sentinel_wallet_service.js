// The Sentinel node's wallet service: how a wallet reads the chain from a node (R158, R161).
// A wallet dials the node over the same encrypted link nodes use with each other (X25519 and
// HQC-1, crypto/qr/link.js) and asks for headers and scan-only bodies in fixed-size ranges that
// start at a multiple of the range from height 1: never a note's own block, never a path. It
// reads every range from where its scan starts to the tip and checks each body against its
// header itself (crypto/qr/scan.js). A connection that sends junk, an unaligned range or too many
// requests at once is hung up on, and nothing is held against it: it can dial again at once.
import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import { NoteTree } from '../../crypto/qr/tree.js';
import { scanBlock } from '../../crypto/qr/scan.js';
import { linkOver } from '../../crypto/qr/link.js';
import { wireEncode, wireDecode } from '../../crypto/qr/wire.js';
import { QR_REGTEST_BOOK } from '../../crypto/qr/params.js';
import { blockBody } from '../../crypto/qr/block.js';
import { QPeers } from '../../crypto/qr/peer.js';
import { walletKeys, devNode, honestNodeMiner, honestQClaim, honestQTx, attackQTx, referenceVerifySpend } from '../../crypto/qr/dev_kit.js';
import { walletService, walletAnswer, WALLET_MSG as W, WALLET_RANGE, WALLET_SUBMIT, WALLET_SUBMIT_MAX } from '../src/wallet_service.js';
import * as walletServiceModule from '../src/wallet_service.js';

let made = null;
function chain() {
  if (made) return made;
  // How many spend proofs the node's verifier was run on.
  const checks = { n: 0 };
  const verifySpend = (pub, proof) => {
    checks.n += 1;
    return referenceVerifySpend(pub, proof);
  };
  const a = devNode({ verifiers: { verifySpend } });
  const alice = walletKeys();
  const bob = walletKeys();
  const miner = honestNodeMiner({ node: a.node, keys: alice, clock: a.clock });
  const { node } = a;
  const send = (...txs) => {
    for (const tx of txs) assert.deepEqual(node.submitTx(tx), { ok: true });
    const mined = miner.mineHeld({ limit: node.ledger.blockBytesLimit() });
    assert.equal(mined.txs.length, txs.length);
    miner.settle();
    return mined;
  };
  while (miner.credits.length < 9 || node.height < 2 * WALLET_RANGE + 3) miner.mine();
  miner.settle();
  const { d, addr } = alice.address(0);
  const claim = honestQClaim({ ledger: node.ledger, shares: miner.credits.splice(0, 8), addr, fee: 1n });
  const claimed = send(claim.tx);
  const coin = { keys: alice, note: { ...claim.note, d }, index: miner.placed(claimed, claim.tx).positions[0] };
  const pay = honestQTx({ ledger: node.ledger, inputs: [coin], fee: 100n, outputs: [{ addr: bob.address(1).addr, value: 1_000n }, { addr: alice.address(2).addr, value: coin.note.value - 1_100n }] });
  const sent = send(pay.tx);
  // Alice's change of that payment: a coin an anchor holds, for the sends handed in below.
  const spare = { keys: alice, note: { ...pay.notes[1], d: alice.address(2).d }, index: miner.placed(sent, pay.tx).positions.flat()[1] };
  const handed = honestQTx({ ledger: node.ledger, inputs: [spare], fee: 100n, outputs: [{ addr: bob.address(3).addr, value: 500n }, { addr: alice.address(4).addr, value: spare.note.value - 600n }] }).tx;
  // Bob's coin of the same payment: a send that pays more levy, to fill a small mempool with.
  const bobs = { keys: bob, note: { ...pay.notes[0], d: bob.address(1).d }, index: miner.placed(sent, pay.tx).positions.flat()[0] };
  const richer = honestQTx({ ledger: node.ledger, inputs: [bobs], fee: 500n, outputs: [{ addr: alice.address(5).addr, value: 300n }, { addr: bob.address(6).addr, value: 200n }] }).tx;
  made = { ...a, miner, handed, richer, checks };
  return made;
}

// A wallet's end: dial, open the link, and ask; answers come in order.
function dial(port, { book = QR_REGTEST_BOOK } = {}) {
  return new Promise((resolve, reject) => {
    const socket = net.connect(port, '127.0.0.1');
    const waiting = [];
    const frames = [];
    let closedWith = null;
    const onClosed = [];
    const link = linkOver(socket, {
      role: 'initiator',
      book,
      onOpen: () => resolve(api),
      onFrame: (f) => {
        const msg = wireDecode(f);
        if (waiting.length) waiting.shift()(msg);
        else frames.push(msg);
      },
      onClose: (reason) => {
        closedWith = reason;
        for (const w of waiting.splice(0)) w(null);
        for (const f of onClosed.splice(0)) f(reason);
        reject(new Error(`closed before open: ${reason}`));
      },
    });
    socket.on('error', () => {});
    const api = {
      say: (msg) => link.send(wireEncode(msg)),
      sayRaw: (bytes) => link.send(bytes),
      next: () => (frames.length ? Promise.resolve(frames.shift()) : closedWith !== null ? Promise.resolve(null) : new Promise((r) => waiting.push(r))),
      closed: () => (closedWith !== null ? Promise.resolve(closedWith) : new Promise((r) => onClosed.push(r))),
      close: () => link.close?.() ?? socket.destroy(),
      get isClosed() {
        return closedWith !== null;
      },
    };
  });
}

async function serving(fn, more = {}) {
  const { node } = chain();
  const svc = walletService({ node, book: QR_REGTEST_BOOK, host: '127.0.0.1', port: 0, ...more });
  const port = await svc.listen();
  try {
    await fn({ node, svc, port });
  } finally {
    await svc.close();
  }
}

test('a wallet restores the whole chain from aligned ranges of headers and scan-only bodies', async () => {
  await serving(async ({ node, port }) => {
    const w = await dial(port);
    w.say({ t: W.hello, v: 1 });
    const status = await w.next();
    assert.equal(status.t, W.status);
    assert.equal(status.height, node.height);
    assert.equal(status.range, WALLET_RANGE);
    // The chain's start time (PL-11 B): every regtest chain has the same genesis id.
    assert.equal(status.start, BigInt(node.network.genesis.timeMs));
    const tree = new NoteTree();
    const claimTree = new NoteTree();
    let notes = 0;
    for (let from = 1; from <= node.height; from += WALLET_RANGE) {
      w.say({ t: W.getHeaders, from });
      const h = await w.next();
      assert.equal(h.t, W.headers);
      assert.equal(h.from, from);
      assert.equal(h.headers.length, Math.min(WALLET_RANGE, node.height - from + 1));
      w.say({ t: W.getScan, from });
      for (let i = 0; i < h.headers.length; i++) {
        const s = await w.next();
        assert.equal(s.t, W.scan);
        assert.equal(s.height, from + i);
        assert.ok(h.headers[i].equals(node.headers(from + i, from + i)[0]));
        const r = scanBlock(h.headers[i], s.served, tree, claimTree);
        assert.equal(r.ok, true, `block ${from + i}: ${r.reason}`);
        notes += r.notes.length;
      }
      const end = await w.next();
      assert.deepEqual(end, { t: W.scanEnd, from, count: h.headers.length });
    }
    assert.ok(notes >= 3);
    assert.equal(tree.size, node.ledger.tree.size);
    assert.ok(tree.rootAt().equals(node.ledger.tree.rootAt()));
    w.close();
  });
});

test('an unaligned range is hung up on, and the wallet can dial again at once', async () => {
  await serving(async ({ port }) => {
    for (const bad of [{ t: W.getScan, from: 2 }, { t: W.getHeaders, from: WALLET_RANGE }, { t: W.getScan, from: 0 }]) {
      const w = await dial(port);
      w.say(bad);
      assert.equal(await w.next(), null);
      assert.ok(w.isClosed);
      const again = await dial(port);
      again.say({ t: W.hello, v: 1 });
      assert.equal((await again.next()).t, W.status, 'no ban: the next dial is served');
      again.close();
    }
  });
});

test('junk, an unknown request or a malformed one is hung up on; nothing is held against the caller', async () => {
  await serving(async ({ port }) => {
    for (const send of [(w) => w.sayRaw(Buffer.from([0xff, 0x00, 0x01])), (w) => w.say({ t: 99 }), (w) => w.say({ t: W.getScan }), (w) => w.say([1, 2, 3])]) {
      const w = await dial(port);
      send(w);
      assert.equal(await w.next(), null);
      const again = await dial(port);
      again.say({ t: W.hello, v: 1 });
      assert.equal((await again.next()).t, W.status);
      again.close();
    }
  });
});

test('another book is refused by the link itself', async () => {
  await serving(async ({ port }) => {
    await assert.rejects(dial(port, { book: Buffer.alloc(48, 7) }));
  });
});

test('a range past the tip is answered with what there is; asking far past it gives an empty range', async () => {
  await serving(async ({ node, port }) => {
    const w = await dial(port);
    const last = Math.floor((node.height - 1) / WALLET_RANGE) * WALLET_RANGE + 1;
    w.say({ t: W.getHeaders, from: last });
    assert.equal((await w.next()).headers.length, node.height - last + 1);
    w.say({ t: W.getScan, from: last + 10 * WALLET_RANGE });
    assert.deepEqual(await w.next(), { t: W.scanEnd, from: last + 10 * WALLET_RANGE, count: 0 });
    w.close();
  });
});

test('two requests may wait; a third while a range waits on the reader is hung up on', async () => {
  await serving(async ({ port }) => {
    const w = await dial(port);
    w.say({ t: W.getHeaders, from: 1 });
    w.say({ t: W.getHeaders, from: 1 + WALLET_RANGE });
    assert.equal((await w.next()).from, 1);
    assert.equal((await w.next()).from, 1 + WALLET_RANGE);
    w.say({ t: W.getScan, from: 1 });
    w.say({ t: W.getScan, from: 1 });
    w.say({ t: W.getScan, from: 1 });
    let n = 0;
    const drained = (async () => {
      while ((await w.next()) !== null) n += 1;
      return 'closed';
    })();
    const late = new Promise((r) => setTimeout(() => r('still open'), 5000).unref());
    assert.equal(await Promise.race([drained, late]), 'closed');
    assert.ok(n < 3 * (WALLET_RANGE + 1), 'the connection ended before three ranges were sent');
  }, { sendAhead: 4096 });
});

test('past the connection limit a new connection is closed at once; the others go on', async () => {
  await serving(async ({ port }) => {
    const a = await dial(port);
    const b = await dial(port);
    await assert.rejects(dial(port));
    a.say({ t: W.hello, v: 1 });
    assert.equal((await a.next()).t, W.status);
    a.close();
    await new Promise((r) => setTimeout(r, 50));
    const c = await dial(port);
    c.say({ t: W.hello, v: 1 });
    assert.equal((await c.next()).t, W.status, 'a place that came free is given to the next');
    b.close();
    c.close();
  }, { maxConnections: 2 });
});

// PROT P2-2 (round 2): the port has two bounds besides its count. A link that has completed no
// request for the idle time is closed by the node (a wallet at the tip asks on each of its links
// every round), and one remote address (IPv4, or an IPv6 /64) holds at most WALLET_PER_ADDRESS
// links; loopback (a pool or a desktop wallet beside its own node) is not capped by address.
const standIn = { height: 7, network: { genesis: { timeMs: 1 } }, mempool: { byRate: () => [] } };
async function standInServing(fn, more = {}) {
  const svc = walletService({ node: standIn, book: QR_REGTEST_BOOK, host: '127.0.0.1', port: 0, ...more });
  const port = await svc.listen();
  try {
    await fn({ svc, port });
  } finally {
    await svc.close();
  }
}
const pause = (ms) => new Promise((r) => setTimeout(r, ms));

test('a link that asks nothing for the idle time is closed by the node; one that keeps asking is not', async () => {
  await standInServing(async ({ port }) => {
    const quiet = await dial(port);
    const busy = await dial(port);
    const started = Date.now();
    let quietAt = null;
    quiet.closed().then(() => (quietAt = Date.now() - started));
    for (let i = 0; i < 12; i++) {
      busy.say({ t: W.hello, v: 1 });
      assert.equal((await busy.next())?.t, W.status, `ask ${i + 1} is served`);
      await pause(100);
    }
    assert.ok(quietAt !== null && quietAt >= 250, `the quiet link was closed after the idle time (${quietAt} ms)`);
    assert.equal(busy.isClosed, false, 'a link that asks is kept');
    busy.close();
  }, { idleMs: 300 });
  assert.equal(walletServiceModule.WALLET_IDLE_MS, 120_000);
});

test('one address holds at most WALLET_PER_ADDRESS links: the next from it is closed at once, another address is served; an IPv6 /64 is one address; loopback is not capped', async () => {
  const PER = 16;
  const from = [];
  await standInServing(async ({ port }) => {
    const open = [];
    const served = async (address, why) => {
      from.push(address);
      const w = await dial(port);
      open.push(w);
      w.say({ t: W.hello, v: 1 });
      assert.equal((await w.next())?.t, W.status, why);
    };
    for (let i = 0; i < PER; i++) await served('192.0.2.7', `link ${i + 1} of 192.0.2.7`);
    from.push('192.0.2.7');
    await assert.rejects(dial(port), 'one link more from 192.0.2.7 is closed at once');
    await served('192.0.2.8', 'another address is served');
    from.push('::ffff:192.0.2.7');
    await assert.rejects(dial(port), 'the same IPv4 address written as IPv6');
    for (let i = 0; i < PER; i++) await served(`2001:db8:1:2::${(i + 1).toString(16)}`, `link ${i + 1} of the /64`);
    from.push('2001:db8:1:2:ffff:ffff:ffff:ffff');
    await assert.rejects(dial(port), 'one link more from the same /64 is closed at once');
    await served('2001:db8:1:3::1', 'another /64 is served');
    for (let i = 0; i < PER + 4; i++) await served(i % 2 ? '::1' : '127.0.0.1', `loopback link ${i + 1}`);
    open[0].close();
    await pause(100);
    await served('192.0.2.7', 'a place of the address that came free is given to the next');
    for (const w of open) w.close();
  }, { remoteOf: (socket) => from.shift() ?? socket.remoteAddress });
  assert.equal(walletServiceModule.WALLET_PER_ADDRESS, PER);
});

test('a block the node cannot serve is answered with its reason in the range, not a broken one', () => {
  // A node that took block 2 without its proofs in a sync serves no scan-only body of it.
  const node = {
    height: 3,
    serveScan: (h) => (h === 2 ? { ok: false, reason: 'scan_unchecked' } : { ok: true, coinbase: null, template: null, body: Buffer.alloc(1, h), credits: [] }),
  };
  const frames = [...walletAnswer(node, { t: W.getScan, from: 1 })].map((f) => wireDecode(f));
  assert.deepEqual(frames.map((f) => [f.t, f.height ?? f.count]), [[W.scan, 1], [W.scan, 2], [W.scan, 3], [W.scanEnd, 3]]);
  assert.deepEqual(frames[1], { t: W.scan, height: 2, reason: Buffer.from('scan_unchecked') });
});

// Handing in a transaction (order C-1141): a wallet sends the wire item of its send, and the node
// checks it as it checks its own wallet's and starts it on its stem. The answer is ok or the
// refusal's reason. The caller is not hung up on for a refused send, only for a frame that is not
// a request.
const itemOf = (node, tx) => blockBody([tx], node.proofWire).items[0];
const reasonOf = (m) => (m.reason === undefined ? null : m.reason.toString('latin1'));
async function handingIn(fn, more = {}) {
  const { node, handed } = chain();
  const peers = new QPeers({ node });
  try {
    await serving(({ svc, port }) => fn({ node, peers, svc, port, handed }), { peers, ...more });
  } finally {
    peers.close();
  }
}

test('a wallet hands in a send: the node checks it and starts it on its stem; handing it in again is still ok', async () => {
  await handingIn(async ({ node, peers, port, handed }) => {
    const w = await dial(port);
    const item = itemOf(node, handed);
    assert.equal(peers.stem.size, 0);
    w.say({ t: W.submit, item });
    const first = await w.next();
    assert.deepEqual([first.t, first.ok, reasonOf(first)], [W.submitted, true, null]);
    assert.equal(peers.stem.size, 1, 'held on the stem, as a send of the node\'s own wallet is');
    // The same send again says nothing of what the node holds: ok, and still one.
    w.say({ t: W.submit, item });
    const again = await w.next();
    assert.deepEqual([again.t, again.ok, reasonOf(again)], [W.submitted, true, null]);
    assert.equal(peers.stem.size, 1);
    w.say({ t: W.hello, v: 1 });
    assert.equal((await w.next()).t, W.status, 'the connection goes on');
    w.close();
  });
});

test('attack: a send with its levy changed after the proof is refused with the reason, and nothing is held', async () => {
  await handingIn(async ({ node, peers, port, handed }) => {
    const w = await dial(port);
    w.say({ t: W.submit, item: itemOf(node, attackQTx(handed, 'fee', (f) => f + 1n)) });
    const said = await w.next();
    assert.deepEqual([said.t, said.ok, reasonOf(said)], [W.submitted, false, 'spend_proof:binding']);
    assert.equal(peers.stem.size, 0);
    assert.equal(node.mempool.entries.length, 0);
    w.say({ t: W.hello, v: 1 });
    assert.equal((await w.next()).t, W.status, 'a refused send is not a reason to hang up');
    w.close();
  });
});

test('an item that is not a transaction (its core one byte short) is refused as malformed, and nothing is held', async () => {
  await handingIn(async ({ node, peers, port, handed }) => {
    const w = await dial(port);
    const item = itemOf(node, handed);
    w.say({ t: W.submit, item: { ...item, core: item.core.subarray(1) } });
    const said = await w.next();
    assert.deepEqual([said.ok, reasonOf(said)], [false, 'malformed']);
    assert.equal(peers.stem.size, 0);
    w.close();
  });
});

test('a submit that is not one item, or is past the size a send may have, is hung up on', async () => {
  await handingIn(async ({ node, port, handed }) => {
    const item = itemOf(node, handed);
    const bads = [
      { t: W.submit },
      { t: W.submit, item: { ...item, more: 1 } },
      { t: W.submit, item: { kind: 0, core: item.core, cts: 7, proof: item.proof } },
      { t: W.submit, item, from: 1 },
      { t: W.getScan, from: 1, pad: Buffer.alloc(400) },
      { t: W.submit, item: { ...item, proof: Buffer.alloc(WALLET_SUBMIT_MAX) } },
    ];
    for (const bad of bads) {
      const w = await dial(port);
      w.say(bad);
      assert.equal(await w.next(), null);
      assert.ok(w.isClosed);
    }
  });
});

test('a node that takes no sends from wallets says so', async () => {
  await serving(async ({ node, port }) => {
    const w = await dial(port);
    w.say({ t: W.submit, item: itemOf(node, chain().handed) });
    const said = await w.next();
    assert.deepEqual([said.t, said.ok, reasonOf(said)], [W.submitted, false, 'wallet_submit_off']);
    w.close();
  });
});

// What handing in costs (lanes C-1161 item 3). Only a proof check is counted. A send that is not
// a transaction, or that breaks a rule the chain's public half shows, is refused before the count
// is touched, so junk takes nothing from anyone. A connection's first sends come from a count
// all connections share; past that it has a share of its own that fills with time and that no
// other connection can take.
// A send that passes every rule but its proof: the levy changed after the proof, by `n`.
const proofRefused = (node, handed, n) => itemOf(node, attackQTx(handed, 'fee', (f) => f + BigInt(n)));

test('a send that is not a transaction, or breaks a rule its public half shows, costs the connection nothing', async () => {
  await handingIn(async ({ node, peers, port, handed }) => {
    const w = await dial(port);
    const item = itemOf(node, handed);
    const ask = async (it) => {
      w.say({ t: W.submit, item: it });
      return reasonOf(await w.next());
    };
    for (let i = 0; i < 3 * WALLET_SUBMIT.burst; i++) assert.equal(await ask({ ...item, core: item.core.subarray(1) }), 'malformed');
    // Attack: one named field broken, the anchor, to one no block made. The reason is the
    // rule's own, the same the full check gives.
    const noAnchor = attackQTx(handed, 'anchor', (a) => Buffer.alloc(a.length, 7));
    const reason = node.ledger.checkOffered(noAnchor).reason;
    assert.ok(reason && !reason.includes('proof'), reason);
    for (let i = 0; i < 3 * WALLET_SUBMIT.burst; i++) assert.equal(await ask(itemOf(node, noAnchor)), reason);
    assert.equal(peers.stem.size, 0);
    // The whole count is still there.
    for (let i = 1; i <= WALLET_SUBMIT.burst; i++) assert.equal(await ask(proofRefused(node, handed, i)), 'spend_proof:binding');
    assert.equal(await ask(proofRefused(node, handed, 99)), 'wallet_submit_rate');
    w.close();
  }, { now: () => 1_000_000 });
});

test('connections that come and go with sends that are not transactions take nothing from another wallet', async () => {
  await handingIn(async ({ node, peers, port, handed }) => {
    const item = itemOf(node, handed);
    const junk = { ...item, core: item.core.subarray(1) };
    // More junk than the shared count ever held, a few frames a connection.
    for (let c = 0; c * WALLET_SUBMIT.burst <= WALLET_SUBMIT.allBurst + WALLET_SUBMIT.burst; c++) {
      const bad = await dial(port);
      for (let i = 0; i < WALLET_SUBMIT.burst; i++) {
        bad.say({ t: W.submit, item: junk });
        assert.equal(reasonOf(await bad.next()), 'malformed');
      }
      bad.close();
    }
    const w = await dial(port);
    w.say({ t: W.submit, item });
    assert.deepEqual([(await w.next()).ok, peers.stem.size], [true, 1]);
    w.close();
  }, { now: () => 1_000_000 });
});

test('a connection hands in a few at once and then by a share of its own that fills with time: what others hand in, and how many are connected, changes nothing of either', async () => {
  let ms = 1_000_000;
  await handingIn(async ({ node, peers, svc, port, handed }) => {
    let n = 0;
    const ask = async (w, it = proofRefused(node, handed, ++n)) => {
      w.say({ t: W.submit, item: it });
      const said = await w.next();
      return said.ok ? 'ok' : reasonOf(said);
    };
    // A connection that asked for something: what it is given at once is settled then.
    const come = async () => {
      const w = await dial(port);
      w.say({ t: W.hello, v: 1 });
      assert.equal((await w.next()).t, W.status);
      return w;
    };
    // Sends that cost a proof check each, until the connection is told to wait.
    const drain = async (w) => {
      let taken = 0;
      // (The first of one that was given nothing at once is held: below.)
      const first = await Promise.race([ask(w), pause(600)]);
      if (first === undefined) return 'held';
      if (first !== 'spend_proof:binding') {
        assert.equal(first, 'wallet_submit_rate');
        return 0;
      }
      for (taken = 1; (await ask(w)) === 'spend_proof:binding';) taken += 1;
      return taken;
    };
    // What each of these connections is given, one after another, with `busy` of them handing in
    // all they may as they come, and what the first is given over the time after that.
    const run = async (busy) => {
      ms += 1e9;
      const all = [];
      const given = [];
      for (let c = 0; c < 40; c++) {
        all.push(await come());
        if (busy && c > 0) await drain(all[c]);
      }
      given.push(await drain(all[0]));
      for (const wait of [WALLET_SUBMIT.everyMs - 1, 1, WALLET_SUBMIT.everyMs, 100 * WALLET_SUBMIT.everyMs]) {
        ms += wait;
        if (busy) for (const w of all.slice(1)) await drain(w);
        given.push(await drain(all[0]));
      }
      const late = await come();
      given.push(await drain(late));
      for (const w of [...all, late]) w.close();
      for (const end = Date.now() + 10_000; svc.connections > 0;) {
        assert.ok(Date.now() < end, 'closed');
        await pause(5);
      }
      return given;
    };
    const quiet = await run(false);
    assert.deepEqual(quiet, [WALLET_SUBMIT.burst, 0, 1, 1, WALLET_SUBMIT.burst, WALLET_SUBMIT.burst]);
    assert.deepEqual(await run(true), quiet);

    // A link whose first request is what was not taken after all is given none at once, and takes none from the others.
    ms += 1e9;
    for (let c = 0; c < 40; c++) {
      const w = await dial(port);
      w.say({ t: W.getRefused });
      assert.equal((await w.next()).t, W.refused);
      if (c === 0) assert.equal(await drain(w), 0);
      w.close();
    }
    const after = await come();
    assert.equal(await drain(after), WALLET_SUBMIT.burst);
    after.close();

    // Told to wait, nothing is read: a good send is not taken either.
    ms += 1e9;
    const w = await come();
    assert.equal(await drain(w), WALLET_SUBMIT.burst);
    assert.equal(await ask(w, itemOf(node, handed)), 'wallet_submit_rate');
    assert.equal(peers.stem.size, 0);
    // One that comes after many is given less at once, and its own share as any other.
    const many = [];
    let last = WALLET_SUBMIT.burst;
    for (let c = 0; c < 200 && last > 0; c++) {
      if (many.length === 30) many.splice(0).forEach((x) => x.close());
      const x = await come();
      const said = await drain(x);
      assert.notEqual(said, 0, 'none that begins as a wallet does is refused its first');
      const got = said === 'held' ? 0 : said;
      assert.ok(got <= last);
      last = got;
      many.push(x);
    }
    assert.equal(last, 0);
    // The first hand-in of one that was given nothing at once is not refused: it is held until its own
    // share has one, for a wallet may come with that alone and go with the answer.
    const wallet = await come();
    const slow = await come();
    let said = null;
    const { submitTxLater } = peers;
    let until = null;
    peers.submitTxLater = (...a) => {
      until = a[4];
      return submitTxLater.apply(peers, a);
    };
    ask(wallet, itemOf(node, handed)).then((r) => { said = r; });
    ms += WALLET_SUBMIT.everyMs - 1;
    await pause(600);
    assert.deepEqual([said, peers.stem.size], [null, 0], 'held');
    const heldAt = Date.now();
    ms += 1;
    for (let i = 0; said === null && i < 100; i++) await pause(20);
    assert.deepEqual([said, peers.stem.size], ['ok', 1]);
    // The wait for its check counts from when it came, not from when it was let go.
    assert.ok(until <= heldAt - 500 + peers.limits.handInWaitMs, 'from when it came');
    peers.submitTxLater = submitTxLater;
    // One that waited itself before its first has had it: its next is refused, not held.
    assert.equal(await ask(slow), 'spend_proof:binding');
    assert.equal(await Promise.race([ask(slow), pause(600)]), 'wallet_submit_rate');
    // One that goes meanwhile hands nothing in, and holds nothing up.
    const gone = await come();
    gone.say({ t: W.submit, item: itemOf(node, handed) });
    await pause(50);
    gone.close();
    assert.equal(await ask(wallet), 'wallet_submit_rate', 'one, not more');
    for (const x of [w, wallet, slow, ...many]) x.close();
  }, { now: () => ms });
});

// A node on the test chain whose wallets' proofs are checked off its thread by `later`: it waits for
// the test to let each go (`gate`: one function for each check that runs, in order).
async function checkingLater(fn) {
  const { node: from, handed, richer } = chain();
  const gate = [];
  const runs = { n: 0 };
  const verifySpend = (pub, proof) => {
    runs.n += 1;
    return referenceVerifySpend(pub, proof);
  };
  const proofLater = ({ pub, proof }) => new Promise((done) => { gate.push((v = referenceVerifySpend(pub, proof)) => done(v)); });
  const { node } = devNode({ verifiers: { verifySpend }, proofLater, clock: { ms: from.tip.timeMs + 90_000n } });
  const r = node.syncChain(from.headers(1, from.height), (h) => from.serve(h));
  assert.equal(r.ok, true, r.reason);
  runs.n = 0;
  const peers = new QPeers({ node });
  const svc = walletService({ node, book: QR_REGTEST_BOOK, host: '127.0.0.1', port: 0, peers, now: () => 1_000_000 });
  const port = await svc.listen();
  const hand = (w, tx) => w.say({ t: W.submit, item: itemOf(node, tx) });
  const until = async (check, why) => {
    for (const end = Date.now() + 10_000; !check();) {
      assert.ok(Date.now() < end, why);
      await pause(5);
    }
  };
  try {
    await fn({ node, peers, svc, port, handed, richer, gate, runs, hand, until });
  } finally {
    peers.close();
    await svc.close();
  }
}
const saidOf = async (w) => {
  const m = await w.next();
  return [m.t, m.ok, reasonOf(m)];
};

test('the proof of what a wallet hands in is checked off the node\'s thread: others are served meanwhile, the node runs no verifier for it, and answers by the verdict', async () => {
  await checkingLater(async ({ node, peers, port, handed, gate, runs, hand, until }) => {
    const [w, other] = [await dial(port), await dial(port)];
    hand(w, handed);
    await until(() => gate.length === 1, 'the check begun');
    for (let i = 0; i < 3; i++) {
      other.say({ t: W.hello, v: 1 });
      assert.equal((await other.next()).t, W.status);
    }
    assert.equal(peers.stem.size, 0, 'nothing is taken before the verdict');
    gate[0]();
    assert.deepEqual([await saidOf(w), peers.stem.size], [[W.submitted, true, null], 1]);
    // Again, held on the stem: a check again, and ok.
    hand(w, handed);
    await until(() => gate.length === 2, 'checked again');
    gate[1]();
    assert.deepEqual([await saidOf(w), peers.stem.size], [[W.submitted, true, null], 1]);
    // A proof that does not hold, and a check that could not be made.
    hand(w, attackQTx(handed, 'fee', (f) => f + 1n));
    await until(() => gate.length === 3, 'the altered one checked');
    gate[2]();
    assert.deepEqual(await saidOf(w), [W.submitted, false, 'spend_proof:binding']);
    hand(w, attackQTx(handed, 'fee', (f) => f + 2n));
    await until(() => gate.length === 4, 'one more checked');
    gate[3](null);
    assert.deepEqual(await saidOf(w), [W.submitted, false, 'spend_proof:verifier_error']);
    assert.deepEqual([runs.n, peers.stem.size], [0, 1]);
    w.close();
    other.close();
  });
});

test('what is handed in is looked at again when its proof is checked: by what the node holds then', async () => {
  await checkingLater(async ({ node, peers, port, handed, richer, gate, hand, until }) => {
    const w = await dial(port);
    // Taken into the open and shown to all meanwhile.
    hand(w, handed);
    await until(() => gate.length === 1, 'the check begun');
    assert.deepEqual(node.mempool.add(handed, { since: 0 }), { ok: true });
    gate[0]();
    assert.deepEqual([await saidOf(w), peers.stem.size], [[W.submitted, true, null], 0]);
    // Halted meanwhile.
    hand(w, richer);
    await until(() => gate.length === 2, 'the next begun');
    node.halted = 'test';
    gate[1]();
    assert.deepEqual([await saidOf(w), peers.stem.size], [[W.submitted, false, 'node_halted'], 0]);
    node.halted = null;
    w.close();
  });
});

test('the proofs of hand-ins are checked two at a time and in turn, and that of a link closed before its turn is not', async () => {
  await checkingLater(async ({ svc, port, handed, gate, hand, until }) => {
    const most = 2;
    const links = [];
    for (let i = 0; i < most + 3; i++) {
      links.push(await dial(port));
      hand(links[i], attackQTx(handed, 'fee', (f) => f + BigInt(i + 1)));
      if (i < most) await until(() => gate.length === i + 1, 'begun');
      else await pause(30);
    }
    assert.equal(gate.length, most);
    links[most].close();
    await until(() => svc.connections === links.length - 1, 'the link gone');
    const order = [];
    links.forEach((w, i) => { if (i !== most) saidOf(w).then(([, , reason]) => order.push([i, reason])); });
    // The first is let go: the next that is still there has its turn.
    gate[0]({ ok: false, reason: 'refused' });
    await until(() => order.length === 1 && gate.length === most + 1, 'one more');
    gate[most]({ ok: false, reason: 'refused' });
    await until(() => order.length === 2 && gate.length === most + 2, 'the last');
    await pause(30);
    assert.deepEqual([order, gate.length], [[[0, 'spend_proof:refused'], [most + 1, 'spend_proof:refused']], most + 2]);
    gate.slice(1).forEach((go) => go({ ok: false, reason: 'refused' }));
    await until(() => order.length === links.length - 1, 'all answered');
    links.forEach((w) => w.close());
  });
});

test('a send the node held and put out for room, handed in again, is checked and taken again; ok is said only for what the node holds, on its stem or in its mempool', async () => {
  // (A chain of its own: this test changes the mempool the others share.)
  const kept = made;
  made = null;
  try {
    await handingIn(async ({ node, peers, port, handed }) => {
      const { richer } = chain();
      const events = [];
      peers.onEvent = (e) => { if (e.type === 'open') events.push([e.ok, e.reason ?? null]); };
      // The node opens its own stems at once, and shows what is in the open at once.
      peers.limits.embargoMeanMs = 0;
      peers.limits.fluffMeanMs = 0;
      const opened = async (count, why) => {
        for (const end = Date.now() + 10_000; events.length < count;) {
          assert.ok(Date.now() < end, `not opened in time: ${why}`);
          await pause(5);
        }
      };
      const held = () => node.mempool.entries.map((e) => e.fee);
      const ask = async (w, tx) => {
        w.say({ t: W.submit, item: itemOf(node, tx) });
        const said = await w.next();
        return [said.ok, reasonOf(said)];
      };
      const w = await dial(port);
      assert.deepEqual(await ask(w, handed), [true, null]);
      await opened(1, 'the send');
      assert.deepEqual(held(), [100n]);
      assert.deepEqual(await ask(w, handed), [true, null], 'held in the mempool: ok');
      assert.equal(peers.stem.size, 0, 'and not taken a second time');
      // Room for one: the richer send puts it out.
      node.mempool.maxBytes = node.mempool.entries[0].bytes + 10;
      assert.deepEqual(await ask(w, richer), [true, null]);
      await opened(2, 'the richer send');
      assert.deepEqual(held(), [500n]);
      // Handed in again with no room: ok, for it is on the stem again, and the opening finds
      // that there is no room for it.
      assert.deepEqual(await ask(w, handed), [true, null]);
      await opened(3, 'the send again, no room');
      assert.deepEqual([events, held(), peers.stem.size], [[[true, null], [true, null], [false, 'mempool_full']], [500n], 0]);
      w.close();
      // With room it is in the mempool again. (Another connection: the first has had its burst.)
      node.mempool.maxBytes *= 2;
      const again = await dial(port);
      assert.deepEqual(await ask(again, handed), [true, null]);
      await opened(4, 'the send again, with room');
      assert.deepEqual([events[3], held().sort()], [[true, null], [100n, 500n]]);
      assert.deepEqual(await ask(again, handed), [true, null]);
      assert.deepEqual([held().length, peers.stem.size, events.length], [2, 0, 4]);
      again.close();
    });
  } finally {
    made = kept;
  }
});

test('the same send handed in again and again while the node holds it, is answered ok each time: in its mempool at no proof check, on its stem at the one a first hand-in costs', async () => {
  // (A chain of its own: this test changes the mempool the others share.)
  const kept = made;
  made = null;
  try {
    await handingIn(async ({ node, peers, port, handed }) => {
      const { richer, checks } = chain();
      // Each on a connection of its own, so none is told to wait for its turn.
      const ask = async (tx) => {
        const w = await dial(port);
        w.say({ t: W.submit, item: itemOf(node, tx) });
        const said = await w.next();
        w.close();
        return [said.ok, reasonOf(said)];
      };
      // The node opens its own stems at once, and shows what is in the open at once: the first
      // send goes to the mempool.
      peers.limits.embargoMeanMs = 0;
      peers.limits.fluffMeanMs = 0;
      assert.deepEqual(await ask(handed), [true, null]);
      for (const end = Date.now() + 10_000; node.mempool.entries.length === 0;) {
        assert.ok(Date.now() < end, 'not opened in time');
        await pause(5);
      }
      let before = checks.n;
      assert.ok(before > 0);
      for (let n = 1; n <= 5; n++) assert.deepEqual(await ask(handed), [true, null], `in the mempool, time ${n}`);
      assert.deepEqual([checks.n - before, node.mempool.entries.length, peers.stem.size], [0, 1, 0]);
      // The other stays on the stem (a long wait, and a fixed draw for it).
      peers.limits.embargoMeanMs = 600_000;
      peers.random = () => 0.5;
      before = checks.n;
      assert.deepEqual(await ask(richer), [true, null]);
      assert.equal(checks.n - before, 1, 'the first hand-in: the node does not hold it');
      for (let n = 1; n <= 5; n++) {
        before = checks.n;
        assert.deepEqual(await ask(richer), [true, null], `on the stem, time ${n}`);
        assert.equal(checks.n - before, 1, `on the stem, time ${n}`);
      }
      assert.deepEqual([node.mempool.entries.length, peers.stem.size], [1, 1]);
    });
  } finally {
    made = kept;
  }
});

test('a send the node holds on its stem, handed in again when its list of what was seen has let it go, is answered ok and costs one proof check each time', async () => {
  // (A chain of its own: this test changes what the node's mempool counts.)
  const kept = made;
  made = null;
  try {
    await handingIn(async ({ node, peers, port, handed }) => {
      const { richer, checks } = chain();
      const ask = async (tx) => {
        const w = await dial(port);
        w.say({ t: W.submit, item: itemOf(node, tx) });
        const said = await w.next();
        w.close();
        return [said.ok, reasonOf(said)];
      };
      // Both stay on the stem (a long wait, and a fixed draw for it); the list has room for one.
      peers.limits.embargoMeanMs = 600_000;
      peers.random = () => 0.5;
      peers.limits.seenMax = 1;
      assert.deepEqual(await ask(handed), [true, null]);
      const [id] = peers.stem.keys();
      assert.deepEqual(await ask(richer), [true, null]);
      assert.deepEqual([peers.seen.has(id), peers.stem.has(id), peers.stem.size], [false, true, 2]);
      const before = checks.n;
      for (let n = 1; n <= 3; n++) assert.deepEqual(await ask(handed), [true, null], `time ${n}`);
      assert.deepEqual([checks.n - before, node.mempool.entries.length, peers.stem.size], [3, 0, 2]);
    });
  } finally {
    made = kept;
  }
});
