// What waits for a block, read by a wallet (Owner order C-1275). A wallet asks its node, once a
// sync tick, for the transactions its open mempool holds (getWaiting), and finds a payment to
// itself there before any block holds it, by trial decryption on its own side, as it reads a
// block. The node answers the same to every wallet: the whole list, best rate first, each
// transaction in the wire form a block body carries it in with its proof dropped (kind, core,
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
import { QPeers } from '../../crypto/qr/peer.js';
import { walletKeys, devNode, honestNodeMiner, honestQClaim, honestQTx } from '../../crypto/qr/dev_kit.js';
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
  return { ...a, miner, low: payTo(coinB, 100n, 1), high: payTo(coinC, 300n, 2), stemmed: payTo(coinD, 200n, 3) };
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

async function serving(made, fn) {
  const peers = new QPeers({ node: made.node });
  const svc = walletService({ node: made.node, book: QR_REGTEST_BOOK, peers, host: '127.0.0.1', port: 0 });
  const port = await svc.listen();
  try {
    await fn({ port, peers });
  } finally {
    await svc.close();
    peers.close();
  }
}

test('getWaiting: the open mempool, best rate first, each transaction as a block body carries it with its proof dropped; the same answer to every wallet; nothing from the stem; gone once a block holds it', async () => {
  const made = chain();
  const { node, low, high, stemmed } = made;
  await serving(made, async ({ port, peers }) => {
    const w = await dial(port);
    // Nothing waits yet: the end alone, at the node's tip.
    const none = await askWaiting(w);
    assert.deepEqual([none.pages.length, none.end], [0, { t: W.waitingEnd, tip: node.height, count: 0 }]);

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

    // The same bytes to every wallet that asks: a second wallet, and the first asking again.
    const other = await dial(port);
    const seen = await askWaiting(other);
    const again = await askWaiting(w);
    assert.deepEqual(seen.raw, two.raw);
    assert.deepEqual(again.raw, two.raw);
    other.close();

    // A block holds both: they are gone from the next answer.
    const mined = made.miner.mineHeld({ limit: node.ledger.blockBytesLimit() });
    assert.equal(mined.txs.length, 2, 'control: the block holds the two open ones');
    const after = await askWaiting(w);
    assert.deepEqual(after.end, { t: W.waitingEnd, tip: node.height, count: 0 });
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
  assert.deepEqual(answerOf(fullNode(low, 5, third)).end, { t: W.waitingEnd, tip: 7, count: 2 });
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
