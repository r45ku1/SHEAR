// R99 between peers (crypto/qr/peer.js), on the QUILL rules (C-927): a replacement of a waiting
// send is a stem like any other, held beside whatever else of its coin a node holds
// (qr_peer_stem_apart.test.js), and every mempool ends with the last copy
// only. Honest sends and replacements come from the builder kit; each attack breaks one named
// field.
import test from 'node:test';
import assert from 'node:assert/strict';

import { PEER_MSG as T, peerSay } from './qr/peer.js';
import { blockBody } from './qr/block.js';
import { REPLACE_MIN_RAISE_RHO } from './qr/params.js';
import { walletKeys, honestQTx, honestQReplace, attackQTx } from './qr/dev_kit.js';
import { pause, settled, same, newClock, closePeers, peerNode, join, rogue } from './qr_dev/peer_kit.js';

test.after(closePeers);

const relays = () => 0.5;
const digestOf = (x, tx) => {
  const r = x.node.ledger.checkBlock([tx]);
  return r.ok ? r.items[0].pubs[0].digest.toString('hex') : null;
};
const item = (x, tx) => blockBody([tx], x.node.proofWire).items[0];

// A line of nodes, each dialling the next, on one chain, the first with coins to spend.
async function line(count, { coins = 1, random = relays, limits = {}, ownMachineGroups } = {}) {
  const clock = newClock();
  const log = [];
  const nodes = [];
  for (let i = 0; i < count; i++) nodes.push(await peerNode(clock, { name: 'abcdefgh'[i], log, random, limits, ...(ownMachineGroups === undefined ? {} : { ownMachineGroups }) }));
  for (let i = 0; i + 1 < count; i++) await join(nodes[i], nodes[i + 1]);
  const held = nodes[0].fund(coins);
  await settled(() => nodes.every((x) => same(x, nodes[0])), 'one chain');
  log.length = 0;
  for (const x of nodes) x.events.length = 0;
  return { clock, log, nodes, coins: held };
}

// A send of one coin of x's wallet, and its replacements, as the wallet builds them.
function sendOf(x, coin, fee = 100n) {
  const outputs = [{ addr: walletKeys().address(1).addr, value: 1_000n }, { addr: x.keys.address(2).addr, value: coin.note.value - 1_000n - fee }];
  return { inputs: [coin], outputs, fee, replaced: 0, ...honestQTx({ ledger: x.node.ledger, inputs: [coin], outputs, fee }) };
}
const bump = (x, sent, raise = REPLACE_MIN_RAISE_RHO) => ({ inputs: sent.inputs, ...honestQReplace({ ledger: x.node.ledger, inputs: sent.inputs, outputs: sent.outputs, fee: sent.fee, replaced: sent.replaced, raise }) });
// Which mempool entry holds the send whose tags `tx` shows, by digest.
const heldDigest = (x) => x.node.mempool.entries.map((e) => e.id);

test('a replacement goes the way the original went, and every mempool ends with the last copy only', async () => {
  const { log, nodes, coins } = await line(4);
  const [a, b, c, d] = nodes;
  let sent = sendOf(a, coins[0]);
  assert.deepEqual(a.peers.submitTx(sent.tx), { ok: true });
  const first = digestOf(a, sent.tx);
  await settled(() => nodes.every((x) => heldDigest(x).includes(first)), 'the original in every mempool');
  const route = (id) => log.filter((x) => x.type === 'stem' && x.id === id).map((x) => [x.at, x.own, x.to]);
  const originalRoute = route(log.find((x) => x.type === 'stem' && x.at === 'a').id);
  assert.deepEqual(originalRoute, [['a', true, b.key], ['b', false, c.key], ['c', false, d.key], ['d', false, null]]);
  for (let k = 1; k <= 3; k++) {
    const next = bump(a, sent);
    const before = log.length;
    assert.deepEqual(a.peers.submitTx(next.tx), { ok: true }, `replacement ${k}`);
    await settled(() => nodes.every((x) => x.node.mempool.entries.length === 1 && x.node.mempool.entries[0].fee === next.fee), `replacement ${k} in every mempool, alone`);
    const stems = log.slice(before).filter((x) => x.type === 'stem');
    assert.deepEqual(stems.map((x) => [x.at, x.own, x.to]), originalRoute, `replacement ${k} took the original's stem route`);
    assert.ok(nodes.every((x) => !heldDigest(x).includes(first)), 'the original is gone everywhere');
    sent = next;
  }
  // A fourth is refused at the wallet's own node, and nothing goes out.
  const fourth = honestQReplace({ ledger: a.node.ledger, inputs: sent.inputs, outputs: sent.outputs, fee: sent.fee, replaced: 0 });
  const before = log.length;
  assert.deepEqual(a.peers.submitTx(fourth.tx), { ok: false, reason: 'replace_limit' });
  await pause(50);
  assert.equal(log.slice(before).filter((x) => x.type === 'stem').length, 0);
  assert.deepEqual(nodes.map((x) => x.faults()), [[], [], [], []]);
  // Any node mines the last copy, once. (R163: its next block names the copy, the block after
  // it holds it.)
  c.mineHeld();
  await settled(() => nodes.every((x) => same(x, c)), 'one chain again');
  assert.equal(c.node.block(c.node.height).body.items.length, 1);
  assert.ok(nodes.every((x) => x.node.mempool.entries.length === 0));
});

test('attack: a stem of a held payment\'s coin whose proof does not hold is refused after its check, and the held stem stays', async () => {
  const { nodes, coins } = await line(1);
  const [a] = nodes;
  const watch = await rogue(a, { listen: true });
  const sent = sendOf(a, coins[0]);
  assert.deepEqual(a.peers.submitTx(sent.tx), { ok: true });
  await settled(() => watch.asked(T.tx).length === 1, 'the original down the stem');
  const [held] = a.peers.stem.values();
  const next = bump(a, sent);
  const giver = await rogue(a);
  // An output of the held copy again.
  const calls = a.calls.n;
  giver.send(peerSay.relay('tx', item(a, attackQTx(next.tx, 'cms', (cms) => [sent.tx.cms[0], cms[1]])), true));
  await settled(() => giver.closed !== null, 'hung up on');
  assert.equal(a.calls.n, calls + 1, 'its proof was checked, as by a node that holds nothing');
  assert.deepEqual(a.faults(), ['tx:spend_proof:binding']);
  assert.equal(a.peers.stem.size, 1);
  assert.equal([...a.peers.stem.values()][0], held);
  assert.equal(held.value, sent.tx);
  assert.equal(watch.asked(T.tx).length, 1, 'nothing more went down the edge');
});

test('an older copy that comes in the open does not drop the newer replacement held on the stem: that one is opened at its embargo and replaces it', async () => {
  // An embargo of about 700 ms (the draw of 0.5 on a mean of 1 s).
  const { nodes, coins } = await line(1, { limits: { embargoMeanMs: 1_000 } });
  const [a] = nodes;
  await rogue(a, { listen: true });
  const giver = await rogue(a);
  const sent = sendOf(a, coins[0]);
  assert.deepEqual(a.peers.submitTx(sent.tx), { ok: true });
  const next = bump(a, sent);
  assert.deepEqual(a.peers.submitTx(next.tx), { ok: true });
  // The original, held beside the replacement, comes in the open: its own stem is over.
  giver.send(peerSay.relay('tx', item(a, sent.tx), false));
  await settled(() => a.node.mempool.entries.length === 1, 'the older copy in the open');
  assert.equal(a.node.mempool.entries[0].fee, sent.fee);
  // The replacement stays held, on its own embargo.
  assert.equal(a.peers.stem.size, 1, 'the replacement is still held');
  assert.equal([...a.peers.stem.values()][0].value, next.tx);
  await settled(() => a.node.mempool.entries.length === 1 && a.node.mempool.entries[0].fee === next.fee, 'the replacement opened at its embargo, in the older copy\'s place', 5_000);
  assert.equal(a.peers.stem.size, 0);
  assert.deepEqual(a.faults(), []);
});

test('a replacement of a held stem is not sent back to the peer that gave it, and a copy from that peer\'s group is read and checked once', async () => {
  const { nodes, coins } = await line(1);
  const [a] = nodes;
  // Two edges, each listening on an address group of its own.
  const edges = [await rogue(a, { listen: true, via: '127.0.7.1' }), await rogue(a, { listen: true, via: '127.0.8.1' })];
  const giver = await rogue(a);
  const sent = sendOf(a, coins[0]);
  giver.send(peerSay.relay('tx', item(a, sent.tx), true));
  await settled(() => edges.some((e) => e.asked(T.tx).length === 1), 'the original down an edge');
  const edge = edges.find((e) => e.asked(T.tx).length === 1);
  const group = edge === edges[0] ? '127.0.7.2' : '127.0.8.2';
  // The replacement comes from that edge itself, which has another edge to go to.
  const next = bump(a, sent);
  edge.send(peerSay.relay('tx', item(a, next.tx), true));
  await settled(() => a.peers.stem.size === 2 && [...a.peers.stem.values()][1].value.fee === next.fee, 'the replacement held beside the original');
  await pause(80);
  assert.equal(edge.asked(T.tx).length, 1, 'nothing went back to the peer that gave the replacement');
  const otherEdge = edges.find((e) => e !== edge);
  await settled(() => otherEdge.asked(T.tx).length === 1, 'the replacement down the other edge, as a stem from that peer goes');
  // A copy from another peer of that group is read as any is.
  const copier = await rogue(a, { from: group });
  const before = a.calls.n;
  copier.send(peerSay.relay('tx', item(a, next.tx), true));
  await settled(() => a.calls.n > before, 'read');
  await pause(80);
  assert.equal(a.calls.n - before, 1, 'one check');
  assert.deepEqual([copier.closed, a.faults()], [null, []]);
});

test('replacements opened one after another at their embargoes are counted as the open takes them: a fourth is refused, on the stem and in the open', async () => {
  const { nodes, coins } = await line(1, { limits: { embargoMeanMs: 200 } });
  const [a] = nodes;
  await rogue(a, { listen: true });
  // The original waits in the mempool; three replacements go on the stem, one after another.
  let sent = sendOf(a, coins[0]);
  assert.deepEqual(a.node.submitTx(sent.tx), { ok: true });
  for (let k = 1; k <= 3; k++) {
    sent = bump(a, sent);
    assert.deepEqual(a.peers.submitTx(sent.tx), { ok: true }, `replacement ${k}`);
  }
  await settled(() => a.node.mempool.entries.length === 1 && a.node.mempool.entries[0].fee === sent.fee, 'the third opened at its embargo', 5_000);
  assert.equal(a.node.mempool.entries[0].replaced, 3, 'the copy is counted as what it is');
  // A fourth copy, from a wallet that has lost count: refused, on the stem and in the open.
  const fourth = honestQReplace({ ledger: a.node.ledger, inputs: sent.inputs, outputs: sent.outputs, fee: sent.fee, replaced: 0 });
  assert.deepEqual(a.peers.submitTx(fourth.tx), { ok: false, reason: 'replace_limit' });
  assert.deepEqual(a.node.submitTx(fourth.tx), { ok: false, reason: 'replace_limit' });
  assert.deepEqual(a.faults(), []);
});

test('a copy of a replacement held beside the original is read and checked once each time, from the original\'s giver and from the replacement\'s own', async () => {
  const { nodes, coins } = await line(1);
  const [a] = nodes;
  await rogue(a, { listen: true });
  const g1 = await rogue(a, { from: '127.0.5.1' });
  const g3 = await rogue(a, { from: '127.0.6.1' });
  const sent = sendOf(a, coins[0]);
  g1.send(peerSay.relay('tx', item(a, sent.tx), true));
  await settled(() => a.peers.stem.size === 1, 'the original held');
  const next = bump(a, sent);
  g3.send(peerSay.relay('tx', item(a, next.tx), true));
  await settled(() => a.peers.stem.size === 2, 'the replacement held beside it');
  // The original's giver sends the replacement.
  const before = a.calls.n;
  g1.send(peerSay.relay('tx', item(a, next.tx), true));
  await settled(() => a.calls.n > before, 'read and checked', 2_000);
  await pause(80);
  assert.equal(a.calls.n - before, 1);
  // And its own giver sends it again.
  const again = a.calls.n;
  g3.send(peerSay.relay('tx', item(a, next.tx), true));
  await settled(() => a.calls.n > again, 'read and checked again', 2_000);
  await pause(80);
  assert.equal(a.calls.n - again, 1);
  assert.deepEqual([g1.closed, g3.closed, a.faults()], [null, null, []]);
});

test('a plain copy of a held stem adds its giver\'s group to those the stem leaves out: neither the copy\'s way nor a later retry goes to the group of any peer that gave it (C-935 item 1)', async () => {
  // Every peer has its address group here (the setting a testnet node has), so that two
  // addresses of one /24 are one group for the way a stem goes.
  const { nodes, coins } = await line(1, { limits: { fluffMeanMs: 50, fluffMaxMs: 200 }, ownMachineGroups: false });
  const [a] = nodes;
  const stems = (r) => r.asked(T.tx).filter((m) => m.stem);
  // Two edges: one of G1, the group that gives the stem, and one of another group, where it
  // goes. That edge then goes: the stem is held with no edge (G1's is left out).
  const e1 = await rogue(a, { listen: true, via: '127.0.5.1' });
  const e3 = await rogue(a, { listen: true, via: '127.0.7.1' });
  const g1 = await rogue(a, { from: '127.0.5.2' });
  const sent = sendOf(a, coins[0]);
  g1.send(peerSay.relay('tx', item(a, sent.tx), true));
  await settled(() => stems(e3).length === 1, 'held, to the other group');
  e3.socket.destroy();
  await settled(() => !a.peers.list().some((p) => p.key === e3.key), 'that edge gone');
  await pause(300);
  assert.deepEqual([stems(e1).length, a.peers.stem.size], [0, 1]);
  // A plain copy from G2 is checked, and goes G2's way: not to G1's edge.
  const g2 = await rogue(a, { from: '127.0.6.2' });
  const before = a.calls.n;
  g2.send(peerSay.relay('tx', item(a, sent.tx), true));
  await settled(() => a.calls.n > before, 'the copy checked');
  await pause(150);
  assert.equal(stems(e1).length, 0, 'the copy went to the group that gave the stem');
  // An edge of G2 is dialled: the retry leaves G2 out too.
  const e2 = await rogue(a, { listen: true, via: '127.0.6.1' });
  await pause(400);
  assert.equal(stems(e2).length, 0, 'the retry went to the group that gave a copy');
  // G2's edge goes, and an edge of neither takes its slot: there it goes.
  e2.socket.destroy();
  await settled(() => !a.peers.list().some((p) => p.key === e2.key), 'G2\'s edge gone');
  const e4 = await rogue(a, { listen: true, via: '127.0.8.1' });
  await settled(() => stems(e4).length === 1, 'to the edge of another group');
  assert.deepEqual([stems(e1).length, stems(e2).length, a.peers.stem.size, g1.closed, g2.closed, a.faults()], [0, 0, 1, null, null, []]);
});

test('a second spend of a coin the mempool holds a spend of, and no valid replacement of it, is refused from its public half; its honest sender stays', async () => {
  const { nodes, coins } = await line(1);
  const [h] = nodes;
  const edge = await rogue(h, { listen: true });
  const stems = () => edge.asked(T.tx).filter((m) => m.stem);
  const g = await rogue(h);
  // A spend in the mempool, which every node shows: a rival at the same levy costs no check.
  const inPool = sendOf(h, coins[0]);
  assert.deepEqual(h.node.submitTx(inPool.tx), { ok: true });
  const flatPool = honestQTx({ ledger: h.node.ledger, inputs: inPool.inputs, outputs: inPool.outputs, fee: inPool.fee }).tx;
  const before = h.calls.n;
  g.send(peerSay.relay('tx', item(h, flatPool), true));
  await pause(80);
  assert.deepEqual([h.calls.n - before, h.peers.stem.size, stems().length, g.closed], [0, 0, 0, null]);
  assert.deepEqual(h.peers.submitTx(flatPool), { ok: false, reason: 'replace_levy' });
  // In the open, the same: not taken, and its sender stays.
  const g3 = await rogue(h);
  g3.send(peerSay.relay('tx', item(h, flatPool), false));
  await settled(() => h.events.some((e) => e.type === 'open' && e.reason === 'replace_levy'), 'refused in the open');
  await pause(50);
  assert.equal(g3.closed, null);
  assert.equal(h.node.mempool.entries.length, 1);
  assert.deepEqual(h.faults(), []);
});
