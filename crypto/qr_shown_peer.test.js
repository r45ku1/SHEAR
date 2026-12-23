// When a node shows a peer what it holds in the open. A node
// tells each peer of a payment after a random wait. What it says when it is asked keeps to the
// same rule: an entry is in an answer (`held`, `named`), and is counted as held in what the node
// itself asks (`getHeld`, `getNamed`), only once the wait of that peer's address group for it is
// over; from the longest wait on it is shown to all (qr/shown.js). A peer that was answered
// before then is told of the entry when its wait is over, so it never goes without it.
// One place, one wait: the peers of an address group are told of an entry at the very moment the
// group's links, on the peer port and the wallet port, are shown it.
import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';

import { PEER, PEER_MSG as T, peerSay } from './qr/peer.js';
import { blockBody, blockTxs, headerId, itemDigest, prunedTxs } from './qr/block.js';
import { linkOver } from './qr/link.js';
import { QR_REGTEST_BOOK } from './qr/params.js';
import { wireDecode, wireEncode } from './qr/wire.js';
import { walletService, WALLET_MSG as W } from '../sentinel/src/wallet_service.js';
import { settled, newClock, closePeers, peerNode, rogue, peerTime } from './qr_dev/peer_kit.js';

test.after(closePeers);

const rule = await import('./qr/shown.js').catch(() => null);
const hex = (b) => b.toString('hex');
const digestOf = (x, tx) => hex(itemDigest(tx, x.node.ledger.book));
const digests = (x, msg) => msg.txs.map((w) => digestOf(x, blockTxs({ items: [w] }, x.node.proofFromWire)[0]));
const NEAR = '198.51.100.0/24';
const FAR = '203.0.113.0/24';
const HERE = 'here';

// Give the address group a secret with which its wait for the payment of this digest is from `lo`
// to `hi` ms, in place of a random one: the first whole ms at which it is shown.
function waitFor(x, group, id, lo, hi) {
  if (rule === null) return hi;
  for (let i = 0; i < 1_000_000; i++) {
    const salt = Buffer.alloc(32);
    salt.writeUInt32BE(i);
    const wait = rule.shownWait(salt, id, PEER);
    if (wait < lo || wait > hi) continue;
    const { askers } = x.peers;
    const { random } = askers;
    askers.random = () => salt;
    askers.of(group);
    askers.random = random;
    return Math.ceil(wait);
  }
  throw new Error('no such secret');
}
// A node with a coin to spend, with the waits a node in use has. Its two clocks (the node's and
// its peer layer's) are moved together: at(ms) is so long after start().
async function scene(coins = 1) {
  const clock = newClock();
  const time = peerTime();
  const x = await peerNode(clock, { time, limits: { fluffMeanMs: PEER.fluffMeanMs } });
  const spends = x.fund(coins).map((c) => x.spend(c));
  let from = null;
  const start = () => { from = { clock: clock.ms, time: time.ms }; };
  const at = (ms) => {
    clock.ms = from.clock + BigInt(ms);
    time.to(from.time + ms);
  };
  return { x, spends, start, at };
}
// A peer that came from `address` (every peer of these tests is on this machine: the address is
// put in the place of its own before anything is asked).
// how: { listen: true } for a peer the node dialled.
async function comes(x, address, how) {
  const r = await rogue(x, how);
  [...x.peers.peers].find((p) => p.key === r.key).host = address;
  return r;
}
async function held(x, r) {
  const n = r.asked(T.held).length;
  r.send(peerSay.getHeld([]));
  await settled(() => r.asked(T.held).length === n + 1, 'answered');
  return digests(x, r.asked(T.held)[n]);
}
async function caughtUp(r) {
  const n = r.asked(T.pong).length;
  r.send({ t: T.ping });
  await settled(() => r.asked(T.pong).length === n + 1, 'the ping answered');
}
// The payment comes into the open at the node, from a peer that is not among those looked at.
async function intoOpen(x, source, tx) {
  source.send(peerSay.relay('tx', blockBody([tx], x.node.proofWire).items[0], false));
  await settled(() => x.node.mempool.entries.some((e) => e.id === digestOf(x, tx)), 'in the open');
}
// The node's wallet port, every link to it from `address`: ask() is a new link's getWaiting, the
// digests it is answered with.
async function walletPort(x, address) {
  const svc = walletService({ node: x.node, peers: x.peers, book: QR_REGTEST_BOOK, remoteOf: () => address, port: 0 });
  const port = await svc.listen();
  const ask = () => new Promise((resolve, reject) => {
    const socket = net.connect(port, '127.0.0.1');
    socket.on('error', reject);
    const items = [];
    const link = linkOver(socket, {
      role: 'initiator',
      book: QR_REGTEST_BOOK,
      onOpen: () => link.send(wireEncode({ t: W.getWaiting })),
      onFrame: (f) => {
        const m = wireDecode(f);
        if (m.t === W.waiting) items.push(...m.items);
        else {
          resolve(prunedTxs({ items, proofRoot: Buffer.alloc(48) }).map((tx) => digestOf(x, tx)));
          socket.destroy();
        }
      },
      onClose: (reason) => reject(new Error(`closed: ${reason}`)),
    });
  });
  return { ask, close: () => svc.close() };
}
const told = (x, r) => r.asked(T.tx).map((m) => [m.stem, digestOf(x, blockTxs({ items: [m.item] }, x.node.proofFromWire)[0])]);

test('an answer to getHeld holds a payment only once the wait of the asker\'s address group is over, and an asker answered before then is told of it at that moment: every link of one group together, another group at its own', async () => {
  const { x, spends: [spend], start, at } = await scene();
  const d = digestOf(x, spend);
  const near = waitFor(x, NEAR, d, 2_000, 6_000);
  const far = waitFor(x, FAR, d, 8_000, 12_000);
  const [one, two, other] = [await comes(x, '198.51.100.7'), await comes(x, '198.51.100.8'), await comes(x, '203.0.113.9')];
  start();
  // (The node-level call tells no peer: what the peers get is by their asking alone.)
  assert.deepEqual(x.node.submitTx(spend), { ok: true });
  for (const r of [one, two, other]) assert.deepEqual(await held(x, r), []);
  at(near - 1);
  assert.deepEqual(await held(x, await comes(x, '198.51.100.9')), [], 'a new link of the group is shown it no sooner');
  for (const r of [one, two, other]) {
    await caughtUp(r);
    assert.deepEqual(told(x, r), []);
  }
  at(near);
  for (const r of [one, two, other]) await caughtUp(r);
  assert.deepEqual([one, two, other].map((r) => told(x, r)), [[[false, d]], [[false, d]], []]);
  assert.deepEqual(await held(x, await comes(x, '198.51.100.10')), [d]);
  assert.deepEqual(await held(x, await comes(x, '203.0.113.10')), []);
  at(far);
  await caughtUp(other);
  assert.deepEqual(told(x, other), [[false, d]]);
  // From the longest wait on it is in every asker's answer.
  at(PEER.fluffMaxMs);
  for (const address of ['192.0.2.5', '2001:db8:1::1', '127.0.0.1']) assert.deepEqual(await held(x, await comes(x, address)), [d], address);
  for (const r of [one, two, other]) {
    await caughtUp(r);
    assert.deepEqual([told(x, r).length <= 1, r.closed], [true, null], 'told once');
  }
  assert.deepEqual(x.faults(), []);
});

test('a peer that is given a payment in an answer, or names it as held, is not told of it again', async () => {
  const { x, spends: [first, second], start, at } = await scene(2);
  const [d1, d2] = [digestOf(x, first), digestOf(x, second)];
  const near = waitFor(x, NEAR, d2, 3_000, 9_000);
  const r = await comes(x, '198.51.100.7');
  start();
  assert.deepEqual(x.node.submitTx(first), { ok: true });
  at(PEER.fluffMaxMs);
  start();
  assert.deepEqual(x.node.submitTx(second), { ok: true });
  assert.deepEqual(await held(x, r), [d1], 'what is shown, and nothing of what is not');
  r.send(peerSay.getHeld([Buffer.from(d1, 'hex'), Buffer.from(d2, 'hex')]));
  await settled(() => r.asked(T.held).length === 2, 'answered');
  assert.deepEqual(digests(x, r.asked(T.held)[1]), []);
  at(near);
  at(PEER.fluffMaxMs);
  await caughtUp(r);
  assert.deepEqual([told(x, r), r.closed, x.faults()], [[], null, []]);
});

test('the getHeld a node sends names a payment it holds only once the wait of the peer it asks is over', async () => {
  const { x, spends: [spend], start, at } = await scene();
  const d = digestOf(x, spend);
  const near = waitFor(x, HERE, d, 2_000, 9_000);
  start();
  assert.deepEqual(x.node.submitTx(spend), { ok: true });
  const named = async () => {
    const r = await rogue(x, { listen: true, answerHeld: false, hello: { tip: x.node.tip.id, height: x.node.height, work: x.node.work } });
    await settled(() => r.asked(T.getHeld).length === 1, 'asked');
    const { have } = r.asked(T.getHeld)[0];
    r.send(peerSay.held([]));
    await caughtUp(r);
    return have.map(hex);
  };
  assert.deepEqual(await named(), []);
  at(near - 1);
  assert.deepEqual(await named(), []);
  at(near);
  assert.deepEqual(await named(), [d]);
  assert.deepEqual(x.faults(), []);
});

test('a place with a peer link, a getHeld asking and a wallet link sees a payment at one moment by all three, and is told of it once', async () => {
  const { x, spends: [spend], start, at } = await scene();
  // (Any draw but that of the group's own secret would end before that wait does.)
  x.peers.random = () => 0.5;
  const d = digestOf(x, spend);
  const near = waitFor(x, NEAR, d, 4_000, 9_000);
  const source = await comes(x, '203.0.113.9');
  const [link, asked] = [await comes(x, '198.51.100.7'), await comes(x, '198.51.100.8')];
  const wallet = await walletPort(x, '198.51.100.9');
  try {
    start();
    await intoOpen(x, source, spend);
    assert.deepEqual([await held(x, asked), await wallet.ask()], [[], []]);
    at(near - 1);
    for (const r of [link, asked]) await caughtUp(r);
    assert.deepEqual([told(x, link), told(x, asked)], [[], []]);
    assert.deepEqual([await held(x, await comes(x, '198.51.100.10')), await wallet.ask()], [[], []]);
    at(near);
    for (const r of [link, asked]) await caughtUp(r);
    assert.deepEqual([told(x, link), told(x, asked)], [[[false, d]], [[false, d]]]);
    assert.deepEqual([await held(x, await comes(x, '198.51.100.11')), await wallet.ask()], [[d], [d]]);
    at(PEER.fluffMaxMs);
    for (const r of [link, asked, source]) await caughtUp(r);
    assert.deepEqual([link, asked, source].map((r) => [told(x, r).length, r.closed]), [[1, null], [1, null], [0, null]], 'told once, and its giver not at all');
    assert.deepEqual(x.faults(), []);
  } finally {
    await wallet.close();
  }
});

test('the peers of one address group, those the node dialled and those that came, are told of a payment together, and two groups each at its own moment, each peer once', async () => {
  const { x, spends: [spend], start, at } = await scene();
  x.peers.random = () => 0.5;
  const d = digestOf(x, spend);
  const near = waitFor(x, NEAR, d, 3_000, 6_000);
  const far = waitFor(x, FAR, d, 8_000, 12_000);
  const dialled = { listen: true };
  const source = await comes(x, '192.0.2.5');
  const nears = [await comes(x, '198.51.100.7', dialled), await comes(x, '198.51.100.8', dialled), await comes(x, '198.51.100.9')];
  const fars = [await comes(x, '203.0.113.7', dialled), await comes(x, '203.0.113.8')];
  const all = [...nears, ...fars];
  const seen = async () => {
    for (const r of all) await caughtUp(r);
    return [nears, fars].map((rs) => rs.map((r) => told(x, r).length));
  };
  start();
  await intoOpen(x, source, spend);
  const moments = [[near - 1, [0, 0, 0], [0, 0]], [near, [1, 1, 1], [0, 0]], [far - 1, [1, 1, 1], [0, 0]], [far, [1, 1, 1], [1, 1]], [PEER.fluffMaxMs, [1, 1, 1], [1, 1]]];
  for (const [ms, ...want] of moments) {
    at(ms);
    assert.deepEqual(await seen(), want, `at ${ms} ms`);
  }
  assert.deepEqual(all.map((r) => told(x, r)), all.map(() => [[false, d]]));
  assert.deepEqual(x.faults(), []);
});

test('an answer to getNamed leaves out a payment the asker\'s wait is not over for, as one not held, and holds it from then on', async () => {
  const { x, spends: [spend], start, at } = await scene();
  const d = digestOf(x, spend);
  const near = waitFor(x, NEAR, d, 5_000, 9_000);
  const [r, again] = [await comes(x, '198.51.100.7'), await comes(x, '198.51.100.8')];
  start();
  assert.deepEqual(x.node.submitTx(spend), { ok: true });
  // The node's own block names it at once: what goes into its blocks waits for nothing.
  const made = x.mine({ gapMs: 1_000n });
  assert.deepEqual(made.next.map(hex), [d]);
  const id = headerId(made.block.header);
  const ask = async (p) => {
    const n = p.asked(T.named).length;
    p.send(peerSay.getNamed(id, [0]));
    await settled(() => p.asked(T.named).length === n + 1, 'answered');
    return digests(x, p.asked(T.named)[n]);
  };
  at(near - 1);
  assert.deepEqual([await ask(r), await ask(again)], [[], []]);
  at(near);
  assert.deepEqual([await ask(again), await ask(r)], [[d], [d]]);
  assert.deepEqual(x.faults(), []);
});

test('a wait is the same for one asker and entry each time, of the mean and the most the node is set to, and none where that mean is none', () => {
  assert.notEqual(rule, null);
  const { shownWait, shownTo } = rule;
  const [a, b] = [Buffer.alloc(32, 1), Buffer.alloc(32, 2)];
  const ids = Array.from({ length: 20_000 }, (_, i) => i.toString(16).padStart(96, '0'));
  const waits = ids.map((id) => shownWait(a, id, PEER));
  assert.deepEqual(waits.slice(0, 100), ids.slice(0, 100).map((id) => shownWait(a, id, PEER)));
  assert.ok(ids.slice(0, 100).every((id, i) => shownWait(b, id, PEER) !== waits[i] || waits[i] === PEER.fluffMaxMs));
  // The mean of the draw cut at its most: m (1 - e^(-most / m)).
  const mean = waits.reduce((n, w) => n + w, 0) / waits.length;
  const want = PEER.fluffMeanMs * (1 - Math.exp(-PEER.fluffMaxMs / PEER.fluffMeanMs));
  assert.ok(Math.abs(mean - want) < want * 0.05, `mean ${mean}, ${want}`);
  assert.ok(waits.every((w) => w >= 0 && w <= PEER.fluffMaxMs));
  assert.equal(shownWait(a, ids[0], { fluffMeanMs: 0, fluffMaxMs: PEER.fluffMaxMs }), 0);
  const e = { id: ids[0], since: 1_000 };
  assert.deepEqual([shownTo(a, e, 1_000 + waits[0] - 1, PEER), shownTo(a, e, 1_001 + waits[0], PEER)], [false, true]);
});

test('an address group keeps its secret while it is among those asked for last; past the bound the one asked for longest ago is forgotten', () => {
  assert.notEqual(rule, null);
  let n = 0;
  const askers = new rule.Askers({ max: 3, random: (bytes) => Buffer.alloc(bytes, ++n) });
  const [a, b, c] = ['a', 'b', 'c'].map((g) => askers.of(g));
  assert.equal(new Set([a, b, c].map(hex)).size, 3);
  assert.equal(askers.of('a'), a);
  askers.of('d');
  assert.equal(askers.size, 3);
  assert.deepEqual([askers.of('a') === a, askers.of('c') === c], [true, true]);
  assert.notEqual(hex(askers.of('b')), hex(b));
});

test('what waits after a reorg as before it is in the open since it first was', async () => {
  const { x, spends: [spend] } = await scene();
  assert.deepEqual(x.node.submitTx(spend), { ok: true });
  const [{ since }] = x.node.mempool.entries;
  assert.equal(since, Number(x.clock.ms));
  x.clock.ms += 5_000n;
  x.node.mempool.afterReorg();
  assert.deepEqual(x.node.mempool.entries.map((e) => e.since), [since]);
});
