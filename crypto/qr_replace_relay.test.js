// R99 between peers (crypto/qr/peer.js), on the QUILL rules (C-927): a replacement of a waiting
// send travels the original's stem route; a node that holds the original on its stem puts the
// replacement in its place, with the same edge, slot and embargo, and sends it down that edge;
// a node that takes the replacement in the open drops the copy it held on its stem; every
// mempool ends with the last copy only, and no node is told apart by it. Honest sends and
// replacements come from the builder kit; each attack breaks one named field.
import test from 'node:test';
import assert from 'node:assert/strict';

import { PEER_MSG as T, peerSay, peerFrame } from './qr/peer.js';
import { blockBody, itemDigest } from './qr/block.js';
import { REPLACE_MIN_RAISE_RHO } from './qr/params.js';
import { walletKeys, honestQTx, honestQReplace, honestQBatch, honestQBatchReplace, attackQTx } from './qr/dev_kit.js';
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

test('a node that holds the original on its stem puts the replacement in its place: same edge, slot and embargo', async () => {
  const { nodes, coins } = await line(1);
  const [a] = nodes;
  // The wallet's node dials one watcher only: its stems go there and wait out their embargo.
  const watch = await rogue(a, { listen: true });
  const sent = sendOf(a, coins[0]);
  assert.deepEqual(a.peers.submitTx(sent.tx), { ok: true });
  await settled(() => watch.asked(T.tx).length === 1, 'the original down the stem');
  assert.equal(a.peers.stem.size, 1);
  const [heldBefore] = a.peers.stem.values();
  const { slot, edge, timer } = heldBefore;
  const next = bump(a, sent);
  assert.deepEqual(a.peers.submitTx(next.tx), { ok: true });
  await settled(() => watch.asked(T.tx).length === 2, 'the replacement down the same edge');
  assert.deepEqual(watch.asked(T.tx).map((m) => m.stem), [true, true]);
  const txFrames = watch.frames.filter((f, i) => watch.got[i].t === T.tx);
  assert.ok(txFrames[1].equals(peerFrame(peerSay.relay('tx', item(a, next.tx), true))), 'the replacement, as any stem is sent');
  assert.equal(a.peers.stem.size, 1, 'one held stem: the replacement');
  const [heldAfter] = a.peers.stem.values();
  assert.equal(heldAfter.value, next.tx);
  assert.deepEqual([heldAfter.slot, heldAfter.edge, heldAfter.timer], [slot, edge, timer], 'the original\'s route and phase');
  assert.equal(heldAfter.replaced, 1);
  assert.equal(a.node.mempool.entries.length, 0, 'still in its stem phase: in no mempool');
  // The spend tags are held once, by the replacement.
  for (const k of a.node.ledger.shows(next.tx)) assert.ok(a.peers.stemKeys.has(k));
  assert.deepEqual(a.faults(), []);
});

test('attack: a stem that is no valid replacement of a held one is refused after its check, and the held stem stays', async () => {
  const { nodes, coins } = await line(1);
  const [a] = nodes;
  const watch = await rogue(a, { listen: true });
  const sent = sendOf(a, coins[0]);
  assert.deepEqual(a.peers.submitTx(sent.tx), { ok: true });
  await settled(() => watch.asked(T.tx).length === 1, 'the original down the stem');
  const [held] = a.peers.stem.values();
  const next = bump(a, sent);
  const giver = await rogue(a);
  const tries = [
    // The same levy, every output rebuilt.
    [honestQTx({ ledger: a.node.ledger, inputs: sent.inputs, outputs: sent.outputs, fee: sent.fee }).tx, 'replace_levy'],
    // An output of the held copy again.
    [attackQTx(next.tx, 'cms', (cms) => [sent.tx.cms[0], cms[1]]), 'spend_proof:binding'],
  ];
  for (const [tx, reason] of tries) {
    const calls = a.calls.n;
    giver.send(peerSay.relay('tx', item(a, tx), true));
    await settled(() => a.calls.n > calls, 'checked');
    await pause(50);
    assert.equal(a.calls.n, calls + 1, 'its proof was checked, as by a node that holds nothing');
    assert.equal(a.faults().some((f) => f.endsWith(reason)), reason.includes('_proof:'), reason);
    assert.equal(a.peers.stem.size, 1);
    assert.equal([...a.peers.stem.values()][0], held);
    assert.equal(held.value, sent.tx);
  }
  assert.equal(watch.asked(T.tx).length, 1, 'nothing more went down the edge');
});

test('a node that takes the replacement in the open drops the copy it held on its stem', async () => {
  const { nodes, coins } = await line(1);
  const [a] = nodes;
  const watch = await rogue(a, { listen: true });
  const sent = sendOf(a, coins[0]);
  assert.deepEqual(a.peers.submitTx(sent.tx), { ok: true });
  await settled(() => watch.asked(T.tx).length === 1, 'the original down the stem');
  const next = bump(a, sent);
  const giver = await rogue(a);
  giver.send(peerSay.relay('tx', item(a, next.tx), false));
  await settled(() => a.node.mempool.entries.length === 1, 'the replacement in the open');
  assert.equal(a.node.mempool.entries[0].tx.fee, next.fee);
  assert.equal(a.peers.stem.size, 0, 'the original is held no more');
  assert.equal(a.peers.stemKeys.size, 0);
  await pause(30);
  assert.deepEqual(a.faults(), []);
});

test('an older copy that comes in the open does not drop the newer replacement held on the stem: that one is opened at its embargo and replaces it (C-933 item 2)', async () => {
  // An embargo of about 700 ms (the draw of 0.5 on a mean of 1 s).
  const { nodes, coins } = await line(1, { limits: { embargoMeanMs: 1_000 } });
  const [a] = nodes;
  await rogue(a, { listen: true });
  const giver = await rogue(a);
  const sent = sendOf(a, coins[0]);
  assert.deepEqual(a.peers.submitTx(sent.tx), { ok: true });
  const next = bump(a, sent);
  assert.deepEqual(a.peers.submitTx(next.tx), { ok: true });
  // The original, which the replacement replaced on the stem here, comes in the open.
  giver.send(peerSay.relay('tx', item(a, sent.tx), false));
  await settled(() => a.node.mempool.entries.length === 1, 'the older copy in the open');
  assert.equal(a.node.mempool.entries[0].fee, sent.fee);
  // It is no replacement of the held copy (it pays less): the held copy stays, on its embargo.
  assert.equal(a.peers.stem.size, 1, 'the replacement is still held');
  assert.equal([...a.peers.stem.values()][0].value, next.tx);
  await settled(() => a.node.mempool.entries.length === 1 && a.node.mempool.entries[0].fee === next.fee, 'the replacement opened at its embargo, in the older copy\'s place', 5_000);
  assert.equal(a.peers.stem.size, 0);
  assert.deepEqual(a.faults(), []);
});

test('a replacement of a held stem is not sent back to the peer that gave it, and a copy from that peer\'s group is not answered again (C-933 item 3)', async () => {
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
  await settled(() => a.peers.stem.size === 1 && [...a.peers.stem.values()][0].value.fee === next.fee, 'the replacement held in the original\'s place');
  await pause(80);
  assert.equal(edge.asked(T.tx).length, 1, 'nothing went back to the peer that gave the replacement');
  const otherEdge = edges.find((e) => e !== edge);
  await settled(() => otherEdge.asked(T.tx).length === 1, 'the replacement down the other edge, as a stem from that peer goes');
  // That group has had its answer: a copy from it is not read.
  const copier = await rogue(a, { from: group });
  const before = a.calls.n;
  copier.send(peerSay.relay('tx', item(a, next.tx), true));
  await pause(80);
  assert.equal(a.calls.n - before, 0, 'the giver\'s group had its answer');
  assert.deepEqual([copier.closed, a.faults()], [null, []]);
});

test('the count follows a held copy into the mempool at its embargo: a fourth copy is refused there too (C-933 item 4)', async () => {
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
  assert.equal([...a.peers.stem.values()][0].replaced, 3);
  await settled(() => a.node.mempool.entries.length === 1 && a.node.mempool.entries[0].fee === sent.fee, 'the third opened at its embargo', 5_000);
  assert.equal(a.node.mempool.entries[0].replaced, 3, 'the copy is counted as what it is');
  // A fourth copy, from a wallet that has lost count: refused, on the stem and in the open.
  const fourth = honestQReplace({ ledger: a.node.ledger, inputs: sent.inputs, outputs: sent.outputs, fee: sent.fee, replaced: 0 });
  assert.deepEqual(a.peers.submitTx(fourth.tx), { ok: false, reason: 'replace_limit' });
  assert.deepEqual(a.node.submitTx(fourth.tx), { ok: false, reason: 'replace_limit' });
  assert.deepEqual(a.faults(), []);
});

test('a held replacement whose edge goes never goes on to the group that gave the replacement: every giver\'s group is left out, and with no other edge it waits for its embargo (C-934 item 1)', async () => {
  const { nodes, coins } = await line(1, { limits: { fluffMeanMs: 100, fluffMaxMs: 400 } });
  const [a] = nodes;
  const edges = [await rogue(a, { listen: true, via: '127.0.7.1' }), await rogue(a, { listen: true, via: '127.0.8.1' })];
  const giver = await rogue(a);
  const sent = sendOf(a, coins[0]);
  giver.send(peerSay.relay('tx', item(a, sent.tx), true));
  await settled(() => edges.some((e) => e.asked(T.tx).length === 1), 'the original down an edge');
  const first = edges.find((e) => e.asked(T.tx).length === 1);
  const other = edges.find((e) => e !== first);
  // The replacement comes from the other edge, and goes down the held edge (not its giver's).
  const next = bump(a, sent);
  other.send(peerSay.relay('tx', item(a, next.tx), true));
  await settled(() => first.asked(T.tx).length === 2, 'the replacement down the held edge');
  // The held edge goes. The one edge left is the replacement's giver: it is never sent there.
  first.socket.destroy();
  await settled(() => first.closed !== null || !a.peers.list().some((p) => p.key === first.key), 'the edge gone');
  await pause(600);
  assert.equal(other.asked(T.tx).length, 0, 'nothing went back to the group that gave the replacement');
  assert.equal(a.peers.stem.size, 1, 'it waits for its embargo');
  assert.equal([...a.peers.stem.values()][0].value.fee, next.fee);
  assert.deepEqual(a.faults(), []);
});

test('the groups a held stem has answered are the replacement\'s own: a copy of the replacement from the original\'s giver is read and checked once, as anywhere (C-934 item 2)', async () => {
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
  await settled(() => [...a.peers.stem.values()][0].value.fee === next.fee, 'the replacement held in its place');
  // The original's giver sends the replacement: it has had no answer for this copy.
  const before = a.calls.n;
  g1.send(peerSay.relay('tx', item(a, next.tx), true));
  await settled(() => a.calls.n > before, 'read and checked', 2_000);
  await pause(80);
  assert.equal(a.calls.n - before, 1);
  // The replacement's own giver has had its answer: a copy from it is not read.
  const again = a.calls.n;
  g3.send(peerSay.relay('tx', item(a, next.tx), true));
  await pause(120);
  assert.equal(a.calls.n - again, 0);
  assert.deepEqual([g1.closed, g3.closed, a.faults()], [null, null, []]);
});

test('a holder of three held replacements and a node that holds none check a fourth copy alike: the stem\'s count is applied only after the proof (C-934 item 3)', async () => {
  // The holder: the original in its mempool, three replacements held on its stem.
  const { nodes, coins } = await line(1);
  const [a] = nodes;
  await rogue(a, { listen: true });
  const g = await rogue(a);
  let sent = sendOf(a, coins[0]);
  assert.deepEqual(a.node.submitTx(sent.tx), { ok: true });
  for (let k = 1; k <= 3; k++) {
    sent = bump(a, sent);
    g.send(peerSay.relay('tx', item(a, sent.tx), true));
    const fee = sent.fee;
    await settled(() => a.peers.stem.size === 1 && [...a.peers.stem.values()][0].value.fee === fee, `replacement ${k} held`);
  }
  // Another node: the original in its mempool, nothing held.
  const other = await line(1);
  const [b] = other.nodes;
  await rogue(b, { listen: true });
  const w1 = sendOf(b, other.coins[0]);
  assert.deepEqual(b.node.submitTx(w1.tx), { ok: true });
  // A fourth copy at each, from a wallet that lost count, from a new peer.
  const fourth = honestQReplace({ ledger: a.node.ledger, inputs: sent.inputs, outputs: sent.outputs, fee: sent.fee, replaced: 0 });
  const w4 = honestQReplace({ ledger: b.node.ledger, inputs: w1.inputs, outputs: w1.outputs, fee: w1.fee, raise: 4n * REPLACE_MIN_RAISE_RHO, replaced: 0 });
  const [ga, gb] = [await rogue(a, { from: '127.0.5.1' }), await rogue(b, { from: '127.0.5.1' })];
  const [ca, cb] = [a.calls.n, b.calls.n];
  ga.send(peerSay.relay('tx', item(a, fourth.tx), true));
  gb.send(peerSay.relay('tx', item(b, w4.tx), true));
  await settled(() => b.calls.n > cb && a.peers.rejects.size === 1, 'both checked it, the holder refused it');
  // The same work at both: one proof. The holder then refuses it by its count.
  assert.deepEqual([a.calls.n - ca, b.calls.n - cb], [1, 1]);
  assert.equal([...a.peers.stem.values()][0].value.fee, sent.fee, 'the third stays held');
  // After the check the holder refuses it by its count; the other node holds it and sends it on.
  assert.deepEqual([...a.peers.rejects.values()].map((r) => r.reason), ['replace_limit']);
  await settled(() => b.peers.stem.size === 1 && [...b.peers.stem.values()][0].value.fee === w4.fee, 'held at the other node');
  assert.deepEqual([...b.peers.rejects.values()], []);
  assert.deepEqual([ga.closed, gb.closed, a.faults(), b.faults()], [null, null, [], []]);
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

test('the count a copy is read by before its proof starts with the first copy in the open: a node that held three copies on its stem before the last opened, and a node that saw only that one, check a further copy alike (C-935 item 2)', async () => {
  // The holder: the original and three replacements, each held on its stem in the place of the
  // one before; the last opens at its embargo.
  const { nodes, coins } = await line(1, { limits: { embargoMeanMs: 600, embargoMaxMs: 1_200 } });
  const [a] = nodes;
  await rogue(a, { listen: true });
  const g = await rogue(a);
  let sent = sendOf(a, coins[0]);
  for (let k = 0; k <= 3; k++) {
    if (k > 0) sent = bump(a, sent);
    g.send(peerSay.relay('tx', item(a, sent.tx), true));
    const fee = sent.fee;
    await settled(() => a.peers.stem.size === 1 && [...a.peers.stem.values()][0].value.fee === fee, `copy ${k} held`);
  }
  await settled(() => a.peers.stem.size === 0 && a.node.mempool.size === 1, 'the last opened', 5_000);
  // The other node: that last copy only, in the open.
  const other = await line(1);
  const [b] = other.nodes;
  await rogue(b, { listen: true });
  let w = sendOf(b, other.coins[0]);
  for (let k = 0; k < 3; k++) w = bump(b, w);
  assert.deepEqual(b.node.submitTx(w.tx), { ok: true });
  // A further copy at each, from a new peer.
  const further = honestQReplace({ ledger: a.node.ledger, inputs: sent.inputs, outputs: sent.outputs, fee: sent.fee, replaced: 0 });
  const wFurther = honestQReplace({ ledger: b.node.ledger, inputs: w.inputs, outputs: w.outputs, fee: w.fee, replaced: 0 });
  const [ga, gb] = [await rogue(a, { from: '127.0.5.1' }), await rogue(b, { from: '127.0.5.1' })];
  const [ca, cb] = [a.calls.n, b.calls.n];
  ga.send(peerSay.relay('tx', item(a, further.tx), true));
  gb.send(peerSay.relay('tx', item(b, wFurther.tx), true));
  await settled(() => b.calls.n > cb, 'the other node checked it');
  await pause(150);
  assert.deepEqual([a.calls.n - ca, b.calls.n - cb], [1, 1]);
  assert.deepEqual([ga.closed, gb.closed, a.faults(), b.faults()], [null, null, [], []]);
});

test('a send held only on the stem keeps its count when the record of copies is full: the stem\'s tags count as waiting (C-935 item 3)', async () => {
  const { nodes, coins } = await line(1, { coins: 2, limits: { embargoMeanMs: 60_000, embargoMaxMs: 120_000 } });
  const [a] = nodes;
  a.node.mempool.copiesMax = 1;
  await rogue(a, { listen: true });
  const g = await rogue(a);
  let sent = sendOf(a, coins[0]);
  for (let k = 0; k <= 3; k++) {
    if (k > 0) sent = bump(a, sent);
    g.send(peerSay.relay('tx', item(a, sent.tx), true));
    const fee = sent.fee;
    await settled(() => a.peers.stem.size === 1 && [...a.peers.stem.values()][0].value.fee === fee, `copy ${k} held`);
  }
  const keys = a.node.ledger.shows(sent.tx);
  assert.equal(a.node.mempool.copyNumber(sent.tx, keys), 3);
  // Another send fills the record. The held send is in no mempool, only on the stem: kept.
  assert.deepEqual(a.node.submitTx(sendOf(a, coins[1]).tx), { ok: true });
  assert.equal(a.node.mempool.copyNumber(sent.tx, keys), 3);
  // A further copy is checked, then refused by its count; the last copy stays held.
  const further = honestQReplace({ ledger: a.node.ledger, inputs: sent.inputs, outputs: sent.outputs, fee: sent.fee, replaced: 0 });
  const before = a.calls.n;
  (await rogue(a, { from: '127.0.5.1' })).send(peerSay.relay('tx', item(a, further.tx), true));
  await settled(() => [...a.peers.rejects.values()].length === 1, 'refused');
  assert.deepEqual([a.calls.n - before, [...a.peers.rejects.values()].map((r) => r.reason)], [1, ['replace_limit']]);
  assert.equal([...a.peers.stem.values()][0].value.fee, sent.fee);
  assert.deepEqual(a.faults(), []);
});

test('the replacement is opened when the original\'s embargo ends', async () => {
  // An embargo of about 140 ms (the draw of 0.5 on a mean of 200 ms).
  const { nodes, coins } = await line(1, { limits: { embargoMeanMs: 200 } });
  const [a] = nodes;
  const watch = await rogue(a, { listen: true });
  const sent = sendOf(a, coins[0]);
  assert.deepEqual(a.peers.submitTx(sent.tx), { ok: true });
  const next = bump(a, sent);
  assert.deepEqual(a.peers.submitTx(next.tx), { ok: true });
  assert.equal(a.node.mempool.entries.length, 0);
  await settled(() => a.node.mempool.entries.length === 1, 'opened at the embargo', 5_000);
  assert.equal(a.node.mempool.entries[0].tx, next.tx);
  assert.equal(a.peers.stem.size, 0);
  await settled(() => watch.asked(T.tx).some((m) => m.stem === false), 'told in the open');
  assert.deepEqual(a.faults(), []);
});

test('a rival spend that is no valid replacement: refused from its public half where the mempool holds the spend, checked and then not held where a stem does; its honest sender stays', async () => {
  const { nodes, coins } = await line(1, { coins: 2 });
  const [h] = nodes;
  const edge = await rogue(h, { listen: true });
  const stems = () => edge.asked(T.tx).filter((m) => m.stem);
  const g = await rogue(h);
  // A spend in the mempool, which every node shows: a rival at the same levy costs no check.
  const inPool = sendOf(h, coins[0]);
  assert.deepEqual(h.node.submitTx(inPool.tx), { ok: true });
  const flatPool = honestQTx({ ledger: h.node.ledger, inputs: inPool.inputs, outputs: inPool.outputs, fee: inPool.fee }).tx;
  let before = h.calls.n;
  g.send(peerSay.relay('tx', item(h, flatPool), true));
  await pause(80);
  assert.deepEqual([h.calls.n - before, h.peers.stem.size, stems().length, g.closed], [0, 0, 0, null]);
  assert.deepEqual(h.peers.submitTx(flatPool), { ok: false, reason: 'replace_levy' });
  // A spend held on the stem: what a node holds there is not to be told. The rival is checked
  // as by a node that holds nothing, and then not held and not passed on.
  const onStem = sendOf(h, coins[1]);
  g.send(peerSay.relay('tx', item(h, onStem.tx), true));
  await settled(() => stems().length === 1, 'passed on');
  const flatStem = honestQTx({ ledger: h.node.ledger, inputs: onStem.inputs, outputs: onStem.outputs, fee: onStem.fee }).tx;
  before = h.calls.n;
  const g2 = await rogue(h);
  g2.send(peerSay.relay('tx', item(h, flatStem), true));
  await pause(80);
  assert.deepEqual([h.calls.n - before, h.peers.stem.size, stems().length, g2.closed], [1, 1, 1, null]);
  assert.equal([...h.peers.stem.values()][0].value.fee, onStem.fee);
  // In the open, the same: not taken, and its sender stays.
  const g3 = await rogue(h);
  g3.send(peerSay.relay('tx', item(h, flatPool), false));
  await settled(() => h.events.some((e) => e.type === 'open' && e.reason === 'replace_levy'), 'refused in the open');
  await pause(50);
  assert.equal(g3.closed, null);
  assert.equal(h.node.mempool.entries.length, 1);
  assert.deepEqual(h.faults(), []);
});

test('the count follows the send from the mempool onto the stem: a fourth replacement is refused while the third is held there', async () => {
  const { nodes, coins } = await line(1);
  const [a] = nodes;
  // The original is in the mempool already; the replacements go on the stem to a watcher and
  // wait out their embargo there.
  await rogue(a, { listen: true });
  let sent = sendOf(a, coins[0]);
  assert.deepEqual(a.node.submitTx(sent.tx), { ok: true });
  for (let k = 1; k <= 3; k++) {
    sent = bump(a, sent);
    assert.deepEqual(a.peers.submitTx(sent.tx), { ok: true }, `replacement ${k}`);
  }
  assert.equal(a.peers.stem.size, 1);
  assert.equal([...a.peers.stem.values()][0].replaced, 3);
  const fourth = honestQReplace({ ledger: a.node.ledger, inputs: sent.inputs, outputs: sent.outputs, fee: sent.fee, replaced: 0 });
  assert.deepEqual(a.peers.submitTx(fourth.tx), { ok: false, reason: 'replace_limit' });
  assert.equal([...a.peers.stem.values()][0].value, sent.tx);
});

// A batch of one spend of each coin of x's wallet, as the wallet builds it, and its
// replacement (C-1005, SY-28 A item 9): the kit's builders.
function batchOf(x, coins, fee = 100n) {
  const spends = coins.map((coin, i) => ({ inputs: [coin], outputs: [{ addr: walletKeys().address(1).addr, value: 1_000n }, { addr: x.keys.address(2 + i).addr, value: coin.note.value - 1_000n - fee }], fee }));
  return { spends, replaced: 0, ...honestQBatch({ ledger: x.node.ledger, spends }) };
}
const bumpBatch = (x, sent) => honestQBatchReplace({ ledger: x.node.ledger, spends: sent.spends, replaced: sent.replaced });
const digestHex = (x, tx) => itemDigest(tx, x.node.ledger.book).toString('hex');

test('a batch\'s replacement held on the stem takes the held copy\'s slot, edge and embargo', async () => {
  const { nodes, coins } = await line(1, { coins: 2 });
  const [a] = nodes;
  // The wallet's node dials two watchers: its stems go down one of them and wait out their
  // embargo there; the replacement could go down either, and goes down the held copy's.
  const watch = [await rogue(a, { listen: true }), await rogue(a, { listen: true })];
  const down = () => watch.map((w) => w.asked(T.tx).filter((msg) => msg.stem).length);
  const sent = batchOf(a, coins);
  assert.deepEqual(a.peers.submitTx(sent.batch), { ok: true });
  await settled(() => down()[0] + down()[1] === 1, 'the batch down the stem');
  const at = down().indexOf(1);
  assert.equal(a.peers.stem.size, 1);
  const [heldBefore] = a.peers.stem.values();
  const { slot, edge, timer } = heldBefore;
  assert.ok(edge !== null && timer !== null);
  assert.equal(heldBefore.value, sent.batch);
  const next = bumpBatch(a, sent);
  assert.notEqual(digestHex(a, next.batch), digestHex(a, sent.batch));
  assert.deepEqual(a.peers.submitTx(next.batch), { ok: true });
  await settled(() => down()[at] === 2, 'the replacement down the same edge');
  assert.deepEqual(down(), at === 0 ? [2, 0] : [0, 2]);
  const frames = watch[at].frames.filter((f, i) => watch[at].got[i].t === T.tx);
  assert.ok(frames[1].equals(peerFrame(peerSay.relay('tx', item(a, next.batch), true))), 'the replacement, as any stem is sent');
  assert.equal(a.peers.stem.size, 1, 'one held stem: the replacement');
  const [heldAfter] = a.peers.stem.values();
  assert.equal(digestHex(a, heldAfter.value), digestHex(a, next.batch));
  assert.deepEqual([heldAfter.slot, heldAfter.edge?.key, heldAfter.edge === edge, heldAfter.timer === timer, heldAfter.replaced], [slot, edge.key, true, true, 1], 'the held copy\'s route and phase');
  assert.equal(a.node.mempool.entries.length, 0, 'still in its stem phase: in no mempool');
  // The spend tags are held once, by the replacement.
  const shown = a.node.ledger.shows(next.batch);
  assert.ok(shown.every((k) => a.peers.stemKeys.get(k) === heldAfter.id));
  assert.equal(a.peers.stemKeys.size, shown.length);
  assert.deepEqual([watch[0].closed, watch[1].closed, a.faults()], [null, null, []]);
});
