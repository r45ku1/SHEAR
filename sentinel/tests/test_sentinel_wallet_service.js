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
import { walletKeys, devNode, honestNodeMiner, honestQClaim, honestQTx, attackQTx } from '../../crypto/qr/dev_kit.js';
import { walletService, walletAnswer, WALLET_MSG as W, WALLET_RANGE, WALLET_SUBMIT, WALLET_SUBMIT_MAX } from '../src/wallet_service.js';
import * as walletServiceModule from '../src/wallet_service.js';

let made = null;
function chain() {
  if (made) return made;
  const a = devNode();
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
  made = { ...a, miner, handed };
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
    await serving(({ port }) => fn({ node, peers, port, handed }), { peers, ...more });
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

test('a connection has a share of its own that fills with time, and no other connection can take it', async () => {
  let ms = 1_000_000;
  await handingIn(async ({ node, peers, port, handed }) => {
    let n = 0;
    const ask = async (w, it = proofRefused(node, handed, ++n)) => {
      w.say({ t: W.submit, item: it });
      const said = await w.next();
      return said.ok ? 'ok' : reasonOf(said);
    };
    // Sends that cost a proof check each, until the connection is told to wait.
    const drain = async (w) => {
      let taken = 0;
      while ((await ask(w)) === 'spend_proof:binding') taken += 1;
      return taken;
    };
    // A new connection: its first sends at once, then it waits.
    const open = [await dial(port)];
    assert.equal(await drain(open[0]), WALLET_SUBMIT.burst);
    // Told to wait, nothing is read: a good send is not taken either.
    assert.equal(await ask(open[0], itemOf(node, handed)), 'wallet_submit_rate');
    assert.equal(peers.stem.size, 0);
    // Others take the rest of what all share.
    let shared = WALLET_SUBMIT.allBurst - WALLET_SUBMIT.burst;
    while (shared > 0) {
      open.push(await dial(port));
      shared -= await drain(open.at(-1));
    }
    assert.equal(shared, 0);
    // A wallet that connects now finds nothing to take at once.
    const wallet = await dial(port);
    open.push(wallet);
    assert.equal(await ask(wallet), 'wallet_submit_rate');
    // Its own share: one send in the time the node gives every open connection one.
    ms += WALLET_SUBMIT.allEveryMs * open.length;
    // The shared count filled in that time too; new connections take all of it first.
    let took = 0;
    for (let c = 0; c < open.length; c++) {
      const other = await dial(port);
      took += await drain(other);
      other.close();
      if (took >= open.length) break;
    }
    assert.equal(took, open.length, 'the shared count is empty again');
    assert.equal(await ask(wallet, itemOf(node, handed)), 'ok', 'the wallet\'s own share is still its own');
    assert.equal(peers.stem.size, 1);
    assert.equal(await ask(wallet), 'wallet_submit_rate', 'one, not more');
    for (const w of open) w.close();
  }, { now: () => ms });
});
