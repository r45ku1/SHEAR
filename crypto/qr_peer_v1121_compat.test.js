// The peer layer of release v11.2.1 and the peer layer of this tree, on one link. The older
// side here runs crypto/qr/peer.js exactly as that release has it (the fixture
// crypto/qr_dev/v11_2_1/peer.js, checked below by the hash of the release's file). Under it is
// this tree's node, ledger and mempool code, on both sides: this test is about what the two
// say to each other, not about which blocks each takes. That the node code of the release and
// of this tree take and refuse the same blocks is crypto/qr_node_v1121_same_blocks.test.js.
//
// What is proved:
//   1. the fixture is the release's peer layer, and it knows no message 21 or 22;
//   2. what a v11.2.1 node does if it is ever sent one: it does not pass over it. It hangs up
//      (fault `shape`) and holds that peer off for ten minutes, as for any message it does not
//      know. So the rule that matters is the next one;
//   3. a node of this tree never sends 21 or 22 to a v11.2.1 node, whichever of them dialled,
//      however long the link lasts, while it does exchange them with a node of its own kind
//      at the same time;
//   4. the two kinds stay peers: blocks and transactions cross from each to the other and
//      through the older node, and each syncs a chain from the other, with no fault and no
//      closed link on any node.
import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { dirname, join as pathJoin } from 'node:path';
import { fileURLToPath } from 'node:url';

import * as now from './qr/peer.js';
import * as old from './qr_dev/v11_2_1/peer.js';
import { referenceProofWire } from './qr/dev_kit.js';
import { pause, settled, same, newClock, closePeers, peerNode, join, rogue } from './qr_dev/peer_kit.js';

test.after(closePeers);

const HERE = dirname(fileURLToPath(import.meta.url));
// The SHA-256 of crypto/qr/peer.js at the tag v11.2.1 (git show v11.2.1:crypto/qr/peer.js).
const V1121_PEER_SHA256 = '4786ea8c34c2e7f9298d8d9addce6dcad29e3c240d62735f2340cb90d76aa405';
const T = now.PEER_MSG;
const relays = () => 0.5;
const holds = (x, tx) => x.node.mempool.entries.some((e) => e.tx === tx || referenceProofWire(e.tx.proof).equals(referenceProofWire(tx.proof)));
// A book as the peer layer of this tree uses it, that remembers what it was asked and told.
function bookOf(port) {
  const b = { heardOf: [], asked: [], port: () => port, give: (asker) => { b.asked.push(asker); return []; }, heard: (list, from) => { b.heardOf.push({ list, from }); } };
  return b;
}
// The clock of a test's nodes of this tree. It runs as the machine's does, but the wait between
// two askings for addresses is the test's: `again` moves the clock on by the shipped wait and
// lets every node ask whose turn it is, and says how many did. So two askings are as far apart
// as in use, however busy the machine is. (One ms over the shipped wait, to know that timer by.)
const ASK_MS = now.PEER.addrsAskMs + 1;
function askingClock() {
  let on = 0;
  const asks = new Set();
  return {
    now: () => performance.now() + on,
    timers: {
      set: (fn, ms) => {
        if (ms !== ASK_MS) return setTimeout(fn, ms);
        const ask = { fn };
        asks.add(ask);
        return ask;
      },
      clear: (h) => { if (!asks.delete(h)) clearTimeout(h); },
    },
    again: () => {
      on += ASK_MS;
      const due = [...asks];
      asks.clear();
      for (const ask of due) ask.fn();
      return due.length;
    },
  };
}
// A node of this tree that speaks of addresses, with the shipped limits for them; and a v11.2.1 node.
// It serves blocks as shipped: a connection starts with none to its name (serveStartBlocks).
// (The clock moves by minutes at a time: no link is asked whether it is there for that.)
const AS_SHIPPED = { addrsAskMs: ASK_MS, serveStartBlocks: 0, idleMs: 1e9 };
const newNode = (clock, name, log, time) => {
  const book = bookOf(1000);
  return peerNode(clock, { name, log, random: relays, addrs: book, time, limits: AS_SHIPPED }).then((x) => Object.assign(x, { book }));
};
const oldNode = (clock, name, log) => peerNode(clock, { name, log, random: relays, Peers: old.QPeers });

test('the fixture is the peer layer of v11.2.1, byte for byte but for where its imports point', () => {
  const text = readFileSync(pathJoin(HERE, 'qr_dev', 'v11_2_1', 'peer.js'), 'utf8');
  const lines = text.split('\n');
  assert.ok(lines.slice(0, 5).every((l) => l.startsWith('//')), 'five lines of note first');
  const body = lines.slice(5).join('\n');
  assert.equal((body.match(/from '\.\.\/\.\.\/qr\//g) ?? []).length, 9);
  assert.equal(createHash('sha256').update(body.replaceAll("from '../../qr/", "from './")).digest('hex'), V1121_PEER_SHA256);
  // It is another module than this tree's, of the same version, with twenty messages.
  assert.notEqual(old.QPeers, now.QPeers);
  assert.equal(old.PEER.version, now.PEER.version);
  assert.equal(old.PEER.version, 3);
  assert.deepEqual(Object.values(old.PEER_MSG).sort((a, b) => a - b), Array.from({ length: 20 }, (_, i) => i + 1));
  assert.deepEqual([now.PEER_MSG.getAddrs, now.PEER_MSG.addrs], [21, 22]);
  // The twenty it has are the twenty this tree has, by name and number.
  for (const [name, t] of Object.entries(old.PEER_MSG)) assert.equal(now.PEER_MSG[name], t, name);
  assert.equal(old.peerNonce, undefined);
  // By shape alone a v11.2.1 node takes neither new message for a message.
  assert.equal(old.peerMessageShaped({ t: 21, port: 0 }), false);
  assert.equal(old.peerMessageShaped({ t: 22, addrs: [] }), false);
  // A greeting of this tree, marked nonce and all, has the shape a v11.2.1 node takes.
  const hello = { t: T.hello, v: 3, genesis: Buffer.alloc(48), tip: Buffer.alloc(48), height: 0, work: 0n, port: 0, nonce: now.peerNonce(true) };
  assert.equal(old.peerMessageShaped(hello), true);
});

test('a v11.2.1 node that is sent message 21 or 22 does not pass over it: it hangs up and holds the sender off', async () => {
  for (const msg of [{ t: 21, port: 0 }, { t: 22, addrs: [] }, { t: 22, addrs: [{ a: Buffer.from([10, 0, 0, 1]), port: 1 }] }]) {
    const o = await oldNode(newClock(), 'o');
    // A peer that came, greeted as a node of this tree greets.
    const r = await rogue(o, { hello: { nonce: now.peerNonce(true) } });
    assert.equal(r.closed, null, 'greeted and taken as a peer');
    assert.equal(o.peers.list().length, 1);
    r.send(msg);
    await settled(() => r.closed !== null, 'hung up on');
    assert.deepEqual(o.faults(), ['shape'], `message ${msg.t}`);
    assert.deepEqual(o.peers.list(), []);
    // And the same peer, coming again at once, is not taken (the ten-minute hold of a fault).
    const again = await rogue(o, { greet: false });
    again.hello({ port: r.port, nonce: now.peerNonce(true) });
    await settled(() => again.closed !== null, 'held off');
    assert.deepEqual(o.peers.list(), []);
    assert.ok(o.events.some((e) => e.type === 'closed' && e.reason === 'false_data'), 'held off as for false data');
    // A peer it dialled is treated the same.
    const far = await rogue(o, { listen: true, hello: { nonce: now.peerNonce(true) } });
    far.send(msg);
    await settled(() => far.closed !== null, 'hung up on');
    assert.deepEqual(o.faults(), ['shape', 'shape']);
    await closePeers();
  }
});

test('nodes of v11.2.1 and of this tree stay peers: nothing new is sent to the older ones, and blocks, transactions and whole chains cross between them', async () => {
  const clock = newClock();
  const log = [];
  const time = askingClock();
  // a (this tree) dials o (v11.2.1), which dials b (this tree): whatever goes from a to b goes
  // through the older node. c (this tree) dials a: two nodes of this tree, side by side.
  const a = await newNode(clock, 'a', log, time);
  const o = await oldNode(clock, 'o', log);
  const b = await newNode(clock, 'b', log, time);
  const c = await newNode(clock, 'c', log, time);
  await join(a, o);
  await join(o, b);
  await join(c, a);
  const all = [a, o, b, c];
  const oneChain = (nodes = all) => settled(() => nodes.every((x) => same(x, nodes[0])), 'one chain');

  // Several times the asking interval go by. One link has an asker, c's to a; each asking is
  // answered before the next.
  const askings = async (times) => {
    for (let n = 0; n < times; n++) {
      const had = c.book.heardOf.length;
      assert.equal(time.again(), 1, 'c asks a, and no one else asks');
      await settled(() => c.book.heardOf.length === had + 1, 'asked and answered again');
    }
  };
  await settled(() => c.book.heardOf.length === 1, 'two nodes of this tree exchanged');
  await askings(6);
  // The nodes of this tree asked each other (c dialled a), and told where they listen.
  assert.equal(a.book.asked.length, 7);
  assert.deepEqual(a.book.heardOf[0], { list: [{ host: '127.0.0.1', port: 1000 }], from: '127.0.0.1' });
  // No one asked the older node anything it does not know, and it asked no one: a, which
  // dialled it, was told nothing by it; b, which it dialled, was asked nothing by it.
  assert.deepEqual(a.book.heardOf.filter((h) => h.list.length !== 1 || h.list[0].port !== 1000), []);
  assert.deepEqual([b.book.asked, b.book.heardOf], [[], []]);
  assert.deepEqual(o.faults(), [], 'the v11.2.1 node was sent nothing it does not know');
  assert.equal(o.peers.list().length, 2);

  // Blocks: mined on a node of this tree, on the older node, and on the far side of it.
  a.mine();
  a.mine();
  await oneChain();
  assert.equal(b.node.height, 2, 'through the v11.2.1 node');
  o.mine();
  await oneChain();
  b.mine();
  await oneChain();
  assert.equal(c.node.height, 4);

  // Transactions: one made at a node of this tree (down the stem a to o to b, then in the open
  // to all), one made at the older node (down its stem to b, then in the open to all).
  const [coinA] = a.fund(1);
  await oneChain();
  const [coinO] = o.fund(1);
  await oneChain();
  const txA = a.spend(coinA);
  assert.deepEqual(a.peers.submitTx(txA), { ok: true });
  await settled(() => all.every((x) => holds(x, txA)), 'the first transaction in every mempool');
  const txO = o.spend(coinO);
  assert.deepEqual(o.peers.submitTx(txO), { ok: true });
  await settled(() => all.every((x) => holds(x, txO)), 'the second transaction in every mempool');
  // The older node passed the first one on as a stem, and was given it as one.
  assert.ok(log.some((e) => e.type === 'stem' && e.at === 'a' && e.to === o.key));
  assert.ok(log.some((e) => e.type === 'stem' && e.at === 'o' && e.own === false && e.to === b.key));
  assert.ok(log.some((e) => e.type === 'stem' && e.at === 'o' && e.own === true && e.to === b.key), 'and its own went to a node of this tree');
  // The older node mines them, and every node takes its block.
  const mined = o.mineHeld();
  assert.ok(mined.txs.length >= 2);
  await oneChain();
  assert.ok(all.every((x) => x.node.mempool.entries.length === 0));

  // Whole chains: a new v11.2.1 node syncs from a node of this tree, and a new node of this
  // tree syncs from the v11.2.1 node.
  const o2 = await oldNode(clock, 'p', log);
  await join(o2, a);
  const d = await newNode(clock, 'd', log, time);
  await join(d, o);
  await oneChain([a, o, b, c, o2, d]);
  assert.equal(o2.node.height, a.node.height);
  assert.ok(a.node.height >= 7);
  // And what is mined after reaches them all.
  d.mine();
  await oneChain([a, o, b, c, o2, d]);
  o2.mine();
  await oneChain([a, o, b, c, o2, d]);

  // More asking intervals later: every link is still up, no node laid a fault, none closed.
  // (And a while for a word of any other link to come: a fault would show in it.)
  await askings(4);
  await pause(600);
  const nodes = [a, o, b, c, o2, d];
  assert.deepEqual(nodes.map((x) => x.faults()), [[], [], [], [], [], []]);
  assert.deepEqual(log.filter((e) => e.type === 'closed' || e.type === 'fault' || e.type === 'error'), []);
  assert.deepEqual(nodes.map((x) => x.peers.list().length), [3, 3, 1, 1, 1, 1]);
  // d dialled the older node and was told nothing by it, in all that time.
  assert.deepEqual(d.book.heardOf, []);
  assert.deepEqual(b.book.asked, []);
});
