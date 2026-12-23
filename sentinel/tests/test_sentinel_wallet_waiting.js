// What waits for a block, read by a wallet (Owner order C-1275). A wallet asks its node, once a
// sync tick, for the transactions its open mempool holds (getWaiting), and finds a payment to
// itself there before any block holds it, by trial decryption on its own side, as it reads a
// block. The node answers with what waits and is shown to the asker by now (an
// entry is shown to each address group after that group's own random wait, and to all once it has
// been in the open for the longest wait; the last tests here), best rate first, each transaction in the wire form a block body carries it in with its proof dropped (kind, core,
// delivery ciphertexts), within what one fresh block can hold (MAX_FRESH_BLOCK_BYTES of
// transactions, MAX_NEXT_ITEMS of them), in pages that each fit one frame of the link. The request
// names nothing: no key, no tag, no address. A transaction still on the node's stem is not in the
// list, and once a block holds a transaction it is gone from the next answer.
import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import { linkOver, LINK } from '../../crypto/qr/link.js';
import { wireEncode, wireDecode } from '../../crypto/qr/wire.js';
import { QR_REGTEST_BOOK, MAX_FRESH_BLOCK_BYTES } from '../../crypto/qr/params.js';
import { blockBody, prunedTxs, itemDigest, MAX_NEXT_ITEMS } from '../../crypto/qr/block.js';
import { QPeers, PEER } from '../../crypto/qr/peer.js';
import { walletKeys, devNode, honestNodeMiner, honestQClaim, honestQTx, honestQReplace } from '../../crypto/qr/dev_kit.js';
import { peerTime, timeUntil } from '../../crypto/qr_dev/peer_kit.js';
import { walletService, walletAnswer, walletRequest, WALLET_MSG as W, WALLET_WAITING } from '../src/wallet_service.js';

// A chain on which Alice holds three coins under an anchor (B, C and D), none spent.
function chain() {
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
  while (miner.credits.length < 9) miner.mine();
  miner.settle();
  const { d, addr } = alice.address(0);
  const claim = honestQClaim({ ledger: node.ledger, shares: miner.credits.splice(0, 8), addr, fee: 1n });
  const claimed = send(claim.tx);
  const coin = { keys: alice, note: { ...claim.note, d }, index: miner.placed(claimed, claim.tx).positions[0] };
  const split = (input, i) => {
    const half = (input.note.value - 100n) / 2n;
    const pay = honestQTx({ ledger: node.ledger, inputs: [input], fee: 100n, outputs: [{ addr: alice.address(i).addr, value: half }, { addr: alice.address(i + 1).addr, value: input.note.value - 100n - half }] });
    const sent = send(pay.tx);
    const at = miner.placed(sent, pay.tx).positions.flat();
    return [0, 1].map((k) => ({ keys: alice, note: { ...pay.notes[k], d: alice.address(i + k).d }, index: at[k] }));
  };
  const [coinA, coinB] = split(coin, 1);
  const [coinC, coinD] = split(coinA, 3);
  // Payments to Bob from B, C and D, each with Alice's change; the levy sets the rate.
  const payTo = (input, fee, i) => honestQTx({ ledger: node.ledger, inputs: [input], fee, outputs: [{ addr: bob.address(i).addr, value: 700n }, { addr: alice.address(10 + i).addr, value: input.note.value - 700n - fee }] }).tx;
  // spare: another payment from B, for the stand-in mempools only (it and low spend one coin).
  // raised: a replacement of `raisable`, a payment from B with a higher levy.
  const outputs = [{ addr: bob.address(5).addr, value: 700n }, { addr: alice.address(15).addr, value: coinB.note.value - 800n }];
  const raisable = honestQTx({ ledger: node.ledger, inputs: [coinB], fee: 100n, outputs }).tx;
  const raised = honestQReplace({ ledger: node.ledger, inputs: [coinB], outputs, fee: 100n }).tx;
  return { ...a, miner, raisable, raised, low: payTo(coinB, 100n, 1), high: payTo(coinC, 300n, 2), stemmed: payTo(coinD, 200n, 3), spare: payTo(coinB, 150n, 4) };
}

// A transaction as a body carries it once its proof is dropped: what the wallet trial-decrypts.
const waitingForm = (node, tx) => {
  const { proof, ...rest } = blockBody([tx], node.proofWire).items[0];
  return rest;
};

function dial(port, { book = QR_REGTEST_BOOK } = {}) {
  return new Promise((resolve, reject) => {
    const socket = net.connect(port, '127.0.0.1');
    const waiting = [];
    const frames = [];
    let closedWith = null;
    const link = linkOver(socket, {
      role: 'initiator',
      book,
      onOpen: () => resolve(api),
      onFrame: (f) => {
        if (waiting.length) waiting.shift()(f);
        else frames.push(f);
      },
      onClose: (reason) => {
        closedWith = reason;
        for (const w of waiting.splice(0)) w(null);
        reject(new Error(`closed before open: ${reason}`));
      },
    });
    socket.on('error', () => {});
    const api = {
      say: (msg) => link.send(wireEncode(msg)),
      // The next frame as sent, undecoded; null once the link is closed.
      nextRaw: () => (frames.length ? Promise.resolve(frames.shift()) : closedWith !== null ? Promise.resolve(null) : new Promise((r) => waiting.push(r))),
      next: async () => {
        const f = await api.nextRaw();
        return f === null ? null : wireDecode(f);
      },
      close: () => link.close?.() ?? socket.destroy(),
      get isClosed() {
        return closedWith !== null;
      },
    };
  });
}

// Ask once: every page in order, then the end. { pages, end, raw }.
async function askWaiting(w) {
  w.say({ t: W.getWaiting });
  const pages = [];
  const raw = [];
  for (;;) {
    const f = await w.nextRaw();
    assert.ok(f !== null, 'the node answered in full');
    raw.push(f);
    const m = wireDecode(f);
    if (m.t === W.waitingEnd) return { pages, end: m, raw };
    assert.equal(m.t, W.waiting);
    pages.push(m);
  }
}

const itemsOf = (answer) => answer.pages.flatMap((p) => p.items);

// (With no wait before an entry is shown, unless `limits` say otherwise.) from: the address each
// link comes from, in the order they are dialled; time: a peerTime clock for the peer layer.
async function serving(made, fn, { limits = { fluffMeanMs: 0 }, from = [], time } = {}) {
  const peers = new QPeers({ node: made.node, limits, ...(time ? { now: time.now, timers: time.timers, random: () => 0.5 } : {}) });
  const remoteOf = (socket) => from.shift() ?? socket.remoteAddress;
  const svc = walletService({ node: made.node, book: QR_REGTEST_BOOK, peers, remoteOf, host: '127.0.0.1', port: 0 });
  const port = await svc.listen();
  try {
    await fn({ port, peers });
  } finally {
    await svc.close();
    peers.close();
  }
}

test('getWaiting: the open mempool, best rate first, each transaction as a block body carries it with its proof dropped; the same answer to every wallet it is shown to; nothing from the stem; gone once a block holds it', async () => {
  const made = chain();
  const { node, low, high, stemmed } = made;
  await serving(made, async ({ port, peers }) => {
    const w = await dial(port);
    // Nothing waits yet: the end alone, at the node's tip.
    const none = await askWaiting(w);
    assert.deepEqual([none.pages.length, none.end], [0, { t: W.waitingEnd, tip: node.height, count: 0, gone: [] }]);

    // A send handed in by a wallet starts on the node's stem: it is in no answer.
    w.say({ t: W.submit, item: blockBody([stemmed], node.proofWire).items[0] });
    assert.equal((await w.next()).ok, true);
    assert.equal(peers.stem.size, 1, 'control: held on the stem');
    assert.equal(node.mempool.size, 0, 'control: not in the open mempool');
    assert.equal((await askWaiting(w)).end.count, 0, 'nothing still on the stem is listed');

    // Two in the open mempool: listed best rate first, whatever order they came in.
    assert.deepEqual(node.submitTx(low), { ok: true });
    assert.deepEqual(node.submitTx(high), { ok: true });
    const two = await askWaiting(w);
    assert.equal(two.end.tip, node.height);
    assert.equal(two.end.count, 2);
    assert.ok(two.pages.every((p) => p.tip === node.height && p.items.length > 0));
    assert.deepEqual(itemsOf(two), [waitingForm(node, high), waitingForm(node, low)]);
    for (const item of itemsOf(two)) assert.deepEqual(Object.keys(item).sort(), ['core', 'cts', 'kind'], 'no proof, nothing more');
    // Each is named by the digest the node's mempool names it by, and a block will.
    assert.deepEqual(prunedTxs({ items: itemsOf(two), proofRoot: Buffer.alloc(48) }).map((tx) => itemDigest(tx, QR_REGTEST_BOOK).toString('hex')), node.mempool.byRate().map((e) => e.id));

    // The same bytes to every wallet that asks on a link of the same history: a second wallet
    // on a fresh link (the first had been sent nothing before). The first asking again on its
    // link is sent nothing again: the end alone.
    const other = await dial(port);
    const seen = await askWaiting(other);
    const again = await askWaiting(w);
    assert.deepEqual(seen.raw, two.raw);
    assert.deepEqual([again.pages.length, again.end], [0, { t: W.waitingEnd, tip: node.height, count: 0, gone: [] }]);
    other.close();

    // A block holds both: the next answer names them gone, and lists nothing.
    const ids = node.mempool.byRate().map((e) => Buffer.from(e.id, 'hex'));
    const mined = made.miner.mineHeld({ limit: node.ledger.blockBytesLimit() });
    assert.equal(mined.txs.length, 2, 'control: the block holds the two open ones');
    const after = await askWaiting(w);
    assert.deepEqual(after.end, { t: W.waitingEnd, tip: node.height, count: 0, gone: ids });
    w.close();
  });
});

test('a getWaiting that names anything (a key, a tag, a height) is no request: hung up on, and the next dial is served', async () => {
  for (const bad of [{ t: W.getWaiting, key: Buffer.alloc(48, 1) }, { t: W.getWaiting, tag: 7 }, { t: W.getWaiting, from: 1 }]) {
    assert.equal(walletRequest(wireEncode(bad)), null);
  }
  assert.deepEqual(walletRequest(wireEncode({ t: W.getWaiting })), { t: W.getWaiting });
  const made = chain();
  await serving(made, async ({ port }) => {
    const w = await dial(port);
    w.say({ t: W.getWaiting, key: Buffer.alloc(48, 1) });
    assert.equal(await w.next(), null);
    assert.ok(w.isClosed);
    const again = await dial(port);
    assert.equal((await askWaiting(again)).end.count, 0);
    again.close();
  });
});

// A stand-in node whose mempool holds `n` entries of `bytes` block bytes each, best rate first.
function fullNode(tx, n, bytes) {
  const entries = Array.from({ length: n }, (_, i) => ({ tx, bytes, id: i.toString(16).padStart(96, '0') }));
  return { height: 7, proofWire: (p) => p, mempool: { byRate: () => entries } };
}

function answerOf(node, limits) {
  let count = 0;
  let pages = 0;
  let most = 0;
  let end = null;
  for (const f of walletAnswer(node, { t: W.getWaiting }, limits)) {
    most = Math.max(most, f.length);
    const m = wireDecode(f);
    if (m.t === W.waitingEnd) end = m;
    else {
      pages += 1;
      count += m.items.length;
    }
  }
  return { count, pages, most, end };
}

test('the answer is bounded: what one fresh block can hold (its bytes, MAX_NEXT_ITEMS transactions), in pages that each fit a frame of the link', () => {
  const { low } = chain();
  assert.deepEqual(WALLET_WAITING, { items: MAX_NEXT_ITEMS, bytes: MAX_FRESH_BLOCK_BYTES, pageBytes: 4 * 1024 * 1024 });
  assert.ok(WALLET_WAITING.pageBytes < LINK.maxFrame);
  // By bytes: two of five that each take a third of a fresh block and one byte more.
  const third = Math.floor(MAX_FRESH_BLOCK_BYTES / 3) + 1;
  assert.deepEqual(answerOf(fullNode(low, 5, third)).end, { t: W.waitingEnd, tip: 7, count: 2, gone: [] });
  // By count: no more than a block's list names, the pages each within a frame.
  const many = answerOf(fullNode(low, MAX_NEXT_ITEMS + 3, 1));
  assert.equal(many.count, MAX_NEXT_ITEMS);
  assert.equal(many.end.count, MAX_NEXT_ITEMS);
  assert.ok(many.pages > 1, 'paged');
  assert.ok(many.most <= WALLET_WAITING.pageBytes + 4096 && many.most < LINK.maxFrame, `largest frame ${many.most}`);
  // The same with small limits: the bounds are what the service is given.
  const small = answerOf(fullNode(low, 10, 10), { items: 4, bytes: 25, pageBytes: 12_000 });
  assert.deepEqual([small.count, small.end.count, small.pages], [2, 2, 2], 'two by bytes, one to a page');
  const byCount = answerOf(fullNode(low, 10, 1), { items: 4, bytes: 1000, pageBytes: 30_000 });
  assert.deepEqual([byCount.count, byCount.pages], [4, 2]);
});

// A stand-in node whose mempool holds `entries` ({ tx, bytes }), best rate first, each named by
// its own digest as the mempool names it.
function standIn(entries, height = 7) {
  const list = entries.map((e) => ({ ...e, id: itemDigest(e.tx, QR_REGTEST_BOOK).toString('hex') }));
  return { height, proofWire: (p) => p, mempool: { byRate: () => list } };
}

// Every frame of one answer, decoded: { items, end }. `sent`: the link's record of what it was
// sent (a fresh link when not given).
function decoded(node, limits, sent) {
  const frames = [...walletAnswer(node, { t: W.getWaiting }, limits, sent)].map((f) => wireDecode(f));
  const end = frames.pop();
  return { items: frames.flatMap((p) => p.items), end, frames: frames.length + 1 };
}

test('an entry past the bytes is passed over, as a block\'s builder passes it over: a smaller one after it is listed', () => {
  const made = chain();
  const { node, low, high, stemmed } = made;
  // Best rate first: 40 bytes, then 30, then 10, in a block of 60. The 30 does not fit after
  // the 40 and is passed over; the 10 after it fits and is listed.
  const stand = standIn([{ tx: high, bytes: 40 }, { tx: low, bytes: 30 }, { tx: stemmed, bytes: 10 }]);
  const got = decoded(stand, { items: 10, bytes: 60, pageBytes: 1 << 20 });
  assert.equal(got.end.count, 2);
  assert.deepEqual(got.items, [waitingForm(node, high), waitingForm(node, stemmed)], 'the first and the third');
  // The same at the real bounds: two of a third of a block and one byte more, then two small.
  const third = Math.floor(MAX_FRESH_BLOCK_BYTES / 3) + 1;
  const big = decoded(standIn([{ tx: high, bytes: third }, { tx: low, bytes: third }, { tx: stemmed, bytes: third }, { tx: made.spare, bytes: 1 }]));
  assert.equal(big.end.count, 3, 'the third big one is passed over, the small one after it is listed');
  assert.deepEqual(big.items, [waitingForm(node, high), waitingForm(node, low), waitingForm(node, made.spare)]);
});

test('on one link the node sends each transaction once: then only what is new, and the digests of what it sent that is gone; nothing changed is one short frame; a fresh link gets everything', () => {
  const { node, low, high, stemmed } = chain();
  const id = (tx) => itemDigest(tx, QR_REGTEST_BOOK);
  const limits = { items: 10, bytes: 1 << 30, pageBytes: 1 << 20 };
  const a = new Set();
  const b = new Set();
  let pool = [{ tx: high, bytes: 10 }, { tx: low, bytes: 10 }];
  const ask = (sent) => [...walletAnswer(standIn(pool), { t: W.getWaiting }, limits, sent)];
  const first = ask(a);
  assert.deepEqual(ask(b), first, 'two fresh links: the same bytes');
  assert.deepEqual(decoded(standIn(pool), limits).end, { t: W.waitingEnd, tip: 7, count: 2, gone: [] });
  // Nothing changed: the end alone, short, naming nothing.
  const same = ask(a);
  assert.equal(same.length, 1);
  assert.deepEqual(wireDecode(same[0]), { t: W.waitingEnd, tip: 7, count: 0, gone: [] });
  assert.ok(same[0].length < 64, `${same[0].length} bytes`);
  // A new one comes alone.
  pool = [{ tx: high, bytes: 10 }, { tx: stemmed, bytes: 10 }, { tx: low, bytes: 10 }];
  const more = ask(a);
  assert.deepEqual(more.slice(0, -1).flatMap((f) => wireDecode(f).items), [waitingForm(node, stemmed)]);
  assert.deepEqual(wireDecode(more.at(-1)), { t: W.waitingEnd, tip: 7, count: 1, gone: [] });
  assert.deepEqual(ask(b), more, 'the other link, with the same history: the same bytes');
  // Mined or dropped: named gone, in the order it was sent, and sent no more.
  pool = [{ tx: stemmed, bytes: 10 }];
  const after = ask(a);
  assert.deepEqual(after.map((f) => wireDecode(f)), [{ t: W.waitingEnd, tip: 7, count: 0, gone: [id(high), id(low)] }]);
  assert.deepEqual([...a], [id(stemmed).toString('hex')], 'the link keeps only what is still listed');
  assert.equal(ask(a).length, 1);
  // A fresh link: everything listed, nothing gone.
  assert.deepEqual(decoded(standIn(pool), limits, new Set()).items, [waitingForm(node, stemmed)]);
  // What a link keeps is bounded as the answer is.
  const many = new Set();
  decoded(fullNodeOf([high, low, stemmed], 30), { items: 4, bytes: 1 << 30, pageBytes: 1 << 20 }, many);
  assert.equal(many.size, 4);
});

// A stand-in node of `n` entries with ids of their own (the same few transactions over again).
function fullNodeOf(txs, n) {
  const entries = Array.from({ length: n }, (_, i) => ({ tx: txs[i % txs.length], bytes: 1, id: i.toString(16).padStart(96, '0') }));
  return { height: 7, proofWire: (p) => p, mempool: { byRate: () => entries } };
}

test('getWaiting over the link: the second ask on a link with nothing changed is one short frame; a block names what it holds gone; a fresh link gets all of it', async () => {
  const made = chain();
  const { node, low, high } = made;
  await serving(made, async ({ port }) => {
    assert.deepEqual(node.submitTx(low), { ok: true });
    assert.deepEqual(node.submitTx(high), { ok: true });
    const w = await dial(port);
    const first = await askWaiting(w);
    assert.deepEqual(itemsOf(first), [waitingForm(node, high), waitingForm(node, low)]);
    const again = await askWaiting(w);
    assert.equal(again.raw.length, 1, 'one frame');
    assert.deepEqual(again.end, { t: W.waitingEnd, tip: node.height, count: 0, gone: [] });
    assert.ok(again.raw[0].length < 64, `${again.raw[0].length} bytes`);
    const ids = node.mempool.byRate().map((e) => Buffer.from(e.id, 'hex'));
    const mined = made.miner.mineHeld({ limit: node.ledger.blockBytesLimit() });
    assert.equal(mined.txs.length, 2);
    const after = await askWaiting(w);
    assert.deepEqual(after.end, { t: W.waitingEnd, tip: node.height, count: 0, gone: ids });
    const fresh = await dial(port);
    assert.deepEqual((await askWaiting(fresh)).end, { t: W.waitingEnd, tip: node.height, count: 0, gone: [] });
    fresh.close();
    w.close();
  });
});

// PROT P2-1 (round 2): a wallet at the tip keeps two links to the node it follows, its follow and
// its waiting link, so the port's place for 64 wallets is 128 links.
test('64 wallets, each with its follow and waiting link, are all served; one link more is closed at once', async () => {
  const node = { height: 7, network: { genesis: { timeMs: 1 } }, mempool: { byRate: () => [] } };
  const svc = walletService({ node, book: QR_REGTEST_BOOK, host: '127.0.0.1', port: 0 });
  const port = await svc.listen();
  const links = [];
  try {
    for (let i = 0; i < 64; i++) {
      const follow = await dial(port);
      const waits = await dial(port);
      links.push(follow, waits);
      follow.say({ t: W.hello, v: 1 });
      assert.equal((await follow.next())?.t, W.status, `wallet ${i + 1}: its follow is served`);
      assert.deepEqual((await askWaiting(waits)).end, { t: W.waitingEnd, tip: 7, count: 0, gone: [] }, `wallet ${i + 1}: its waiting link is served`);
    }
    assert.equal(svc.connections, 128);
    await assert.rejects(dial(port), 'the 129th link is closed at once');
  } finally {
    for (const l of links) l.close();
    await svc.close();
  }
});

// ---- when an entry is shown to whom ------------------------------------

const rule = await import('../../crypto/qr/shown.js').catch(() => null);
const hexOf = (tx) => itemDigest(tx, QR_REGTEST_BOOK).toString('hex');
// Give the address group `group` a secret with which its wait for each of `txs` is from `lo` to
// `hi` ms, in place of a random one. Returns the first whole ms, after it came into the open, at
// which each is shown.
function waitsFor(peers, group, txs, lo, hi) {
  if (rule === null) return txs.map(() => hi);
  for (let i = 0; i < 1_000_000; i++) {
    const salt = Buffer.alloc(32);
    salt.writeUInt32BE(i);
    const waits = txs.map((tx) => rule.shownWait(salt, hexOf(tx), PEER));
    if (!waits.every((w) => w >= lo && w <= hi)) continue;
    const { random } = peers.askers;
    peers.askers.random = () => salt;
    peers.askers.of(group);
    peers.askers.random = random;
    return waits.map(Math.ceil);
  }
  throw new Error('no such secret');
}
const NEAR = '198.51.100.0/24';
const FAR = '203.0.113.0/24';
const nothing = (node) => ({ t: W.waitingEnd, tip: node.height, count: 0, gone: [] });

test('a payment that came into the open is listed to an address group only after that group\'s own wait, at the same moment on every link of the group, and asking often shows it no sooner', async () => {
  const made = chain();
  const { node, clock, low } = made;
  await serving(made, async ({ port, peers }) => {
    const [near] = waitsFor(peers, NEAR, [low], 2_000, 6_000);
    const [far] = waitsFor(peers, FAR, [low], 8_000, 12_000);
    const [one, two, other] = [await dial(port), await dial(port), await dial(port)];
    const start = clock.ms;
    const at = (ms) => { clock.ms = start + BigInt(ms); };
    assert.deepEqual(node.submitTx(low), { ok: true });
    const hidden = async (...links) => {
      for (const w of links) assert.deepEqual((await askWaiting(w)).end, nothing(node), 'not listed, and named gone to no one');
    };
    const shown = async (w) => assert.deepEqual(itemsOf(await askWaiting(w)), [waitingForm(node, low)]);
    await hidden(one, two, other);
    // Asked again and again up to its last ms.
    for (let ms = 0; ms < near; ms += 200) {
      at(ms);
      await hidden(one);
    }
    at(near - 1);
    await hidden(one, two, other);
    at(near);
    await shown(one);
    await shown(two);
    await hidden(other);
    // A new link of a group sees what its group is shown, no more and no less.
    const [again, late] = [await dial(port), await dial(port)];
    await shown(again);
    await hidden(late);
    at(far - 1);
    await hidden(other, late);
    at(far);
    await shown(other);
    await shown(late);
    // Listed once on each link.
    await hidden(one, two, other);
    for (const w of [one, two, other, again, late]) w.close();
  }, { limits: {}, from: ['198.51.100.7', '198.51.100.8', '203.0.113.9', '198.51.100.9', '203.0.113.10'] });
});

test('a payment in the open for the longest telling wait is listed to every asker', async () => {
  const made = chain();
  const { node, clock, low } = made;
  await serving(made, async ({ port, peers }) => {
    // The one group's wait is the longest there is; the others' are as they are drawn.
    waitsFor(peers, NEAR, [low], PEER.fluffMaxMs, PEER.fluffMaxMs);
    const links = [];
    for (let i = 0; i < 4; i++) links.push(await dial(port));
    const start = clock.ms;
    assert.deepEqual(node.submitTx(low), { ok: true });
    clock.ms = start + BigInt(PEER.fluffMaxMs) - 1n;
    assert.deepEqual((await askWaiting(links[0])).end, nothing(node));
    clock.ms = start + BigInt(PEER.fluffMaxMs);
    for (const w of links) assert.equal((await askWaiting(w)).end.count, 1);
    for (const w of links) w.close();
  }, { limits: {}, from: ['198.51.100.7', '203.0.113.9', '192.0.2.5', '127.0.0.1'] });
});

test('a payment handed in on a link is listed there by the same rule as to any link of its address group, no sooner', async () => {
  const made = chain();
  const { node, clock, stemmed } = made;
  const time = peerTime();
  await serving(made, async ({ port, peers }) => {
    const [near] = waitsFor(peers, NEAR, [stemmed], 2_000, 12_000);
    const [own, other] = [await dial(port), await dial(port)];
    own.say({ t: W.submit, item: blockBody([stemmed], node.proofWire).items[0] });
    assert.equal((await own.next()).ok, true);
    assert.deepEqual([peers.stem.size, node.mempool.size], [1, 0], 'control: on the stem');
    assert.deepEqual((await askWaiting(own)).end, nothing(node));
    await timeUntil(time, () => node.mempool.size === 1, PEER.embargoMaxMs, async () => {}, 'in the open');
    const start = clock.ms;
    for (const ms of [0, near - 1]) {
      clock.ms = start + BigInt(ms);
      for (const w of [own, other]) assert.deepEqual((await askWaiting(w)).end, nothing(node), `at ${ms} ms`);
    }
    clock.ms = start + BigInt(near);
    for (const w of [own, other]) assert.deepEqual(itemsOf(await askWaiting(w)), [waitingForm(node, stemmed)]);
    own.close();
    other.close();
  }, { limits: {}, from: ['198.51.100.7', '198.51.100.8'], time });
});

test('a hand-in of a payment in the open, or of another of its coin, is answered by what is shown to the asker: ok before its wait is over, as by a node without that payment, and what the mempool says from then on', async () => {
  const made = chain();
  const { node, clock, raisable, spare } = made;
  await serving(made, async ({ port, peers }) => {
    const [near] = waitsFor(peers, NEAR, [raisable], 1_000, 4_000);
    waitsFor(peers, FAR, [raisable], 8_000, 12_000);
    const [one, other] = [await dial(port), await dial(port)];
    const handIn = async (w, tx) => {
      w.say({ t: W.submit, item: blockBody([tx], node.proofWire).items[0] });
      const said = await w.next();
      return said.ok ? 'ok' : said.reason.toString('latin1');
    };
    const start = clock.ms;
    assert.deepEqual(node.submitTx(raisable), { ok: true });
    clock.ms = start + BigInt(near);
    // (`spare` spends the coin `raisable` spends, and pays too little more to take its place. Bytes
    // the node holds are answered ok too.)
    assert.deepEqual([await handIn(one, raisable), await handIn(one, spare)], ['ok', 'replace_levy']);
    assert.deepEqual([await handIn(other, raisable), await handIn(other, spare)], ['ok', 'ok']);
    assert.deepEqual(node.mempool.entries.map((e) => e.id), [hexOf(raisable)], 'nothing of it twice');
    clock.ms = start + BigInt(PEER.fluffMaxMs);
    assert.deepEqual([await handIn(other, raisable), await handIn(other, spare)], ['ok', 'replace_levy']);
    one.close();
    other.close();
  }, { limits: {}, from: ['198.51.100.7', '203.0.113.9'] });
});

test('a copy that was replaced is listed until its replacement is shown to the asker, to a new link too, and named gone then and not before', async () => {
  const made = chain();
  const { node, clock, raisable, raised } = made;
  await serving(made, async ({ port, peers }) => {
    const [, near] = waitsFor(peers, NEAR, [raisable, raised], 2_000, 12_000);
    const w = await dial(port);
    assert.deepEqual(node.submitTx(raisable), { ok: true });
    clock.ms += BigInt(PEER.fluffMaxMs);
    assert.deepEqual(itemsOf(await askWaiting(w)), [waitingForm(node, raisable)]);
    const start = clock.ms;
    assert.deepEqual(node.submitTx(raised), { ok: true });
    assert.deepEqual(node.mempool.entries.map((e) => e.id), [hexOf(raised)], 'control: replaced');
    for (const ms of [0, near - 1]) {
      clock.ms = start + BigInt(ms);
      assert.deepEqual((await askWaiting(w)).end, nothing(node), `at ${ms} ms`);
    }
    const late = await dial(port);
    assert.deepEqual(itemsOf(await askWaiting(late)), [waitingForm(node, raisable)]);
    clock.ms = start + BigInt(near);
    for (const link of [w, late]) {
      const after = await askWaiting(link);
      assert.deepEqual(itemsOf(after), [waitingForm(node, raised)]);
      assert.deepEqual(after.end.gone.map((d) => d.toString('hex')), [hexOf(raisable)]);
      link.close();
    }
  }, { limits: {}, from: ['198.51.100.7', '198.51.100.8'] });
});
