// A new block between peers, in short form (crypto/qr/peer.js): its header, coinbase and
// template, and its shares and transactions by id. A node puts the block together from what it
// already holds in the open and asks for the rest, then judges the whole block by its own
// rules, as if it had come whole.
import test from 'node:test';
import assert from 'node:assert/strict';

import { linkSealedBytes } from './qr/link.js';
import { PEER_MSG as T, peerFrame, peerSay, peerId, shortBlock, peerChunks, peerPartsMost } from './qr/peer.js';
import { wireDecode } from './qr/wire.js';
import { blockBytes } from './qr/ledger.js';
import { blockBody, headerId, itemDigest } from './qr/block.js';
import { shareTopTier, shareFloorTier } from './qr/share_dag.js';
import { walletKeys, honestDagShare, honestNodeBlock, attackNodeBlock, attackDagWire, referenceProofWire } from './qr/dev_kit.js';
import { pause, settled, same, newClock, closePeers, peerNode, join, part, rogue, mark, thrownOut, fromBare } from './qr_dev/peer_kit.js';

test.after(closePeers);

const relays = () => 0.5;
const item = (x, tx) => blockBody([tx], x.node.proofWire).items[0];
const holds = (x, n) => x.node.mempool.entries.length === n;
// The bytes a transaction carries, as it stands in a block's body.
const carries = (it) => it.core.length + it.cts.reduce((n, c) => n + c.length, 0) + it.proof.length;
const blocks = (x) => x.events.filter((e) => e.type === 'block').map((e) => [e.ok, e.asked]);
// A block mined on `x`'s chain and not given to it: what a peer of its own would tell.
function minedFor(x, more = {}) {
  const timeMs = x.node.tip.timeMs + 90_000n;
  if (timeMs > x.clock.ms) x.clock.ms = timeMs;
  return honestNodeBlock({ node: x.node, keys: x.keys, timeMs, pool: true, tier: shareTopTier(x.node.dag.bitsRule(x.node.tip, timeMs)), ...more }).block;
}
const short = (x, block) => shortBlock(block, x.node.proofWire, x.node.height + 1, x.node.work + 1n);

test('a block whose transactions the peers hold crosses each link in short form; a node asks only for what it lacks', async () => {
  const clock = newClock();
  // (c does not ask a new peer for what it holds in the open, C-1264: this is the node that
  // lacks a transaction of the block.)
  const [a, b, c] = [await peerNode(clock, { random: relays }), await peerNode(clock, { random: relays }), await peerNode(clock, { random: relays, limits: { askHeld: 0 } })];
  await join(a, b);
  const coins = a.fund(2);
  await settled(() => same(a, b), 'one chain');
  // The first spend reaches a and b. Then c comes, and the second spend reaches all three.
  const first = a.spend(coins[0]);
  assert.deepEqual(a.peers.submitTx(first), { ok: true });
  await settled(() => holds(a, 1) && holds(b, 1), 'the first spend relayed');
  await join(c, b);
  await settled(() => same(c, a), 'c on the chain');
  const second = a.spend(coins[1]);
  assert.deepEqual(a.peers.submitTx(second), { ok: true });
  await settled(() => holds(a, 2) && holds(b, 2) && holds(c, 1), 'the second spend relayed');
  // (R163: a block names what the next holds. The block that names both spends holds none.)
  // c takes it from a peer that holds neither spend, and is away from b meanwhile: a node
  // fetches what a block names from the peer that gave it (C-1003), so from b it would have
  // fetched the first spend; this way it still lacks it, and asks for it as a part below.
  await part(c, b);
  const naming = a.mine({ limit: a.node.ledger.blockBytesLimit() }).block;
  assert.deepEqual([naming.txs.length, naming.next.length], [0, 2]);
  await settled(() => same(b, a), 'the naming block at b');
  const bare = await fromBare(c, naming, a.node.height, a.node.work);
  assert.deepEqual(bare.asked(T.getNamed)[0].places, [naming.next.findIndex((d) => d.equals(itemDigest(first, a.node.ledger.book)))]);
  assert.ok(holds(c, 1));
  await join(c, b);
  await settled(() => same(b, a) && same(c, a), 'the naming block everywhere');
  // A new link owes the dearest check its node made of late (here the proofs of the spends it
  // took), and a short form that comes on it before that is made up is not read but left to a
  // sync (QR-DESIGN section 34; C-867 item 6, C-861 item 5): the block would come by no `block`
  // event. So the block is mined once c's new link to b has made it up.
  await settled(() => c.peers.paidUp(b.key), 'c has made up what its new link to b owed');
  for (const x of [a, b, c]) x.events.length = 0;
  const was = [a, b, c].map((x) => ({ ...x.peers.stats }));

  const mined = a.mine({ limit: a.node.ledger.blockBytesLimit() }).block;
  assert.equal(mined.txs.length, 2);
  await settled(() => same(b, a) && same(c, a), 'the block everywhere');
  // b held both: the short form came, and it asked for nothing. (The one other frame it took
  // is c's question, below.)
  const told = peerFrame(shortBlock(mined, a.node.proofWire, a.node.height, a.node.work));
  const at = mined.txs.findIndex((tx) => peerId(item(a, tx)).equals(peerId(item(a, first))));
  const ask = peerFrame(peerSay.getParts(a.node.tip.id, [], [at]));
  assert.deepEqual(blocks(b), [[true, 0]]);
  assert.deepEqual([b.peers.stats.framesIn - was[1].framesIn, b.peers.stats.bytesIn - was[1].bytesIn], [2, told.length + ask.length]);
  assert.deepEqual([b.peers.stats.framesOut - was[1].framesOut], [2]);
  // The short form carries no transaction: neither proof is in it, and it is far smaller than
  // the block.
  const whole = peerFrame(peerSay.block(a.node.height, a.node.serve(a.node.height)));
  for (const tx of [first, second]) assert.equal(told.includes(referenceProofWire(tx.proof)), false);
  assert.ok(whole.includes(referenceProofWire(first.proof)));
  assert.ok(told.length * 2 < whole.length, `${told.length} against ${whole.length}`);
  // c lacked the first spend: it asked b for that one transaction, and no more.
  assert.deepEqual(blocks(c), [[true, 1]]);
  const answered = peerFrame(peerSay.parts(a.node.tip.id, [], [item(a, mined.txs[at])]));
  assert.deepEqual([c.peers.stats.framesIn - was[2].framesIn, c.peers.stats.bytesIn - was[2].bytesIn], [2, told.length + answered.length]);
  // The miner heard nothing back but what it is owed: no block, no transaction.
  assert.equal(a.peers.stats.framesIn - was[0].framesIn, 0);
  assert.ok([a, b, c].every((x) => holds(x, 0)));
  assert.deepEqual([a.faults(), b.faults(), c.faults()], [[], [], []]);
});

test('a transaction a node holds only in its stem is not used to put a block together', async () => {
  const clock = newClock();
  // (Neither asks a new peer for what it holds in the open, C-1264: x is to hold the spend in
  // its stem alone when the block comes.)
  const quiet = { random: relays, limits: { askHeld: 0 } };
  const [m, x] = [await peerNode(clock, quiet), await peerNode(clock, quiet)];
  await join(m, x);
  const [coin] = m.fund(1);
  await settled(() => same(m, x), 'one chain');
  // x is handed the spend as a stem, and passes it to a peer that swallows it: x holds it in
  // its stem and nowhere else. The miner has it in its mempool.
  const sink = await rogue(x, { listen: true });
  const tx = m.spend(coin);
  const giver = await rogue(x);
  giver.send(peerSay.relay('tx', item(m, tx), true));
  await settled(() => sink.asked(T.tx).length === 1, 'stemmed on');
  assert.equal(x.peers.stem.size, 1);
  assert.ok(holds(x, 0));
  assert.deepEqual(m.node.submitTx(tx), { ok: true });
  // (R163: the block that names the spend comes first, and holds nothing.) x takes it from a
  // peer that does not hold the spend, and is away from the miner meanwhile: from the miner it
  // would have fetched the spend in the open (C-1003). It asks for the spend it holds in its
  // stem all the same, as a node that never saw it would (the stem counts as not held).
  await part(m, x);
  const naming = m.mine({ limit: m.node.ledger.blockBytesLimit() }).block;
  assert.deepEqual([naming.txs.length, naming.next.length], [0, 1]);
  const bare = await fromBare(x, naming, m.node.height, m.node.work);
  assert.deepEqual(bare.asked(T.getNamed), [peerSay.getNamed(headerId(naming.header), [0])]);
  assert.deepEqual([x.peers.stem.size, holds(x, 0)], [1, true]);
  await join(m, x);
  await settled(() => same(x, m), 'the naming block taken');
  // A new link owes the dearest check its node made of late (here the proofs of the spends it
  // took), and a short form that comes on it before that is made up is not read but left to a
  // sync (QR-DESIGN section 34; C-867 item 6, C-861 item 5): the block would come by no `block`
  // event. So the block is mined once x's new link to m has made it up.
  await settled(() => x.peers.paidUp(m.key), 'x has made up what its new link to m owed');
  x.events.length = 0;
  const mined = m.mine({ limit: m.node.ledger.blockBytesLimit() }).block;
  assert.equal(mined.txs.length, 1);
  await settled(() => same(x, m), 'the block taken');
  // It asked for the transaction, as a node that had never seen it would: what it holds in a
  // stem shows in nothing it sends.
  assert.deepEqual(blocks(x), [[true, 1]]);
  assert.deepEqual([m.faults(), x.faults()], [[], []]);
});

test('a short-form block no honest node sends: its sender is hung up on and the node is untouched, and the real block is still taken from a peer that sends it right', async () => {
  const clock = newClock();
  const [h, n] = [await peerNode(clock, { random: relays }), await peerNode(clock, { random: relays, limits: { requestMs: 2000 } })];
  await join(n, h);
  const coins = h.fund(2);
  await settled(() => same(n, h), 'one chain');
  const [one, two] = [h.spend(coins[0]), h.spend(coins[1])];
  assert.deepEqual(h.node.submitTx(one), { ok: true });
  // (R163: a block names what the next holds. The block that names `one` reaches n first,
  // from a peer that does not hold `one`, while n is away from h: from h it would have
  // fetched `one` (C-1003). So n lacks `one`, and asks for it as a part below.)
  h.peers.disconnect(n.key);
  await settled(() => n.peers.list().length === 0 && h.peers.list().length === 0, 'parted');
  const naming = h.mine({ limit: h.node.ledger.blockBytesLimit() }).block;
  assert.deepEqual([naming.txs.length, naming.next.length], [0, 1]);
  await fromBare(n, naming, h.node.height, h.node.work);
  assert.ok(same(n, h) && holds(n, 0));
  const before = mark(n);
  const block = minedFor(h, { limit: h.node.ledger.blockBytesLimit() });
  assert.equal(block.txs.length, 1);
  const good = short(h, block);

  // The header misses the block's work; the header is not a header.
  const missed = attackNodeBlock({ node: h.node, keys: h.keys, pool: true, tier: 3, limit: h.node.ledger.blockBytesLimit() }, 'work', 'unmet').block;
  assert.equal(missed.txs.length, 1);
  const cases = {
    'block:block_work': (r) => r.send(short(h, missed)),
    shape: (r) => r.send(attackDagWire(good, 'header', (bytes) => bytes.subarray(1))),
  };
  for (const [reason, act] of Object.entries(cases)) {
    const r = await rogue(n);
    act(r);
    await thrownOut(n, r, reason, before);
    // Refused on its header alone: the node asked for nothing.
    assert.equal(r.asked(T.getParts).length, 0);
  }
  // The template, or the coinbase, is not the one the header names: refused before the node
  // asks for anything by it. (What the parts may be is told by the template.)
  const bent = {
    template: attackDagWire(good, 'template', (t) => ({ ...t, noteRoot: Buffer.alloc(48, 3) })),
    'the bytes it counts': attackDagWire(good, 'template', (t) => ({ ...t, bytes: t.bytes + 1n })),
    coinbase: attackDagWire(good, 'coinbase', (c) => ({ ...c, tier: c.tier + 1 })),
  };
  for (const wire of Object.values(bent)) {
    const r = await rogue(n);
    r.send(wire);
    await thrownOut(n, r, 'block:share_coinbase', before);
    assert.equal(r.asked(T.getParts).length, 0);
  }
  // A template that is none: a part of it is missing.
  const none = await rogue(n);
  none.send(attackDagWire(good, 'template', (template) => Object.fromEntries(Object.entries(template).filter(([k]) => k !== 'noteRoot'))));
  await thrownOut(n, none, 'block:malformed:qr_body_parts', before);
  assert.equal(none.asked(T.getParts).length, 0);
  // It names the real block, and answers for its transaction with another, with none, with two,
  // or not at all.
  const answers = {
    parts: (r, id) => r.send(peerSay.parts(id, [], [item(h, two)])),
    unasked_parts: (r, id) => r.send(peerSay.parts(id, [], [])),
    'unasked_parts ': (r, id) => r.send(peerSay.parts(id, [], [item(h, one), item(h, two)])),
    'unasked_parts  ': (r) => r.send(peerSay.parts(Buffer.alloc(48, 9), [], [item(h, one)])),
    no_parts: () => {},
  };
  for (const [reason, answer] of Object.entries(answers)) {
    const r = await rogue(n);
    r.send(good);
    await settled(() => r.asked(T.getParts).length === 1, 'asked for the transaction');
    assert.deepEqual(r.asked(T.getParts), [peerSay.getParts(headerId(block.header), [], [0])]);
    answer(r, headerId(block.header));
    await thrownOut(n, r, reason.trim(), before);
  }
  // A header of the right length that is no header (its version is another one).
  const odd = await rogue(n);
  odd.send(attackDagWire(good, 'header', (bytes) => Buffer.concat([Buffer.from([bytes[0] ^ 1]), bytes.subarray(1)])));
  await thrownOut(n, odd, 'shape', before);
  // One thing at a time with each peer: a second short form that comes while the node waits
  // for the parts of the first is passed over, and the first is finished and taken.
  const sibling = minedFor(h, { limit: h.node.ledger.blockBytesLimit() });
  assert.equal(headerId(sibling.header).equals(headerId(block.header)), false);
  const twice = await rogue(n);
  twice.send(good);
  await settled(() => twice.asked(T.getParts).length === 1, 'asked for the transaction');
  twice.send(short(h, sibling));
  await pause(50);
  twice.send(peerSay.parts(headerId(block.header), [], [item(h, one)]));
  await settled(() => n.node.height === before.height + 1, 'the first block taken');
  assert.ok(n.node.tip.id.equals(headerId(block.header)));
  assert.deepEqual([twice.asked(T.getParts).length, twice.closed], [1, null]);
  // Asked for parts it has, a node gives them; for a block it does not have, it says so and
  // the asker is not at fault.
  assert.equal(h.peers.acceptBlock(block).ok, true);
  const asker = await rogue(h);
  asker.send(peerSay.getParts(h.node.tip.id, [], [0]));
  asker.send(peerSay.getParts(Buffer.alloc(48, 9), [], [0]));
  await settled(() => asker.got.length === 3, 'answered');
  assert.deepEqual(asker.got.slice(1).map((m) => m.t), [T.parts, T.gone]);
  assert.deepEqual([asker.got[1].shares.length, asker.got[1].txs.length], [0, 1]);
  assert.ok(peerId(asker.got[1].txs[0]).equals(good.txs[0]));
  assert.equal(asker.closed, null);
  // After all of that the node and the honest peer are one node.
  await join(n, h);
  await settled(() => same(n, h), 'one chain');
  await pause(20);
  assert.deepEqual(h.faults(), []);
});

test('a node asked for parts gives each place once and in order: any other asking is no honest one, and an answer longer than a message may be is not made', async () => {
  const clock = newClock();
  const h = await peerNode(clock, { random: relays });
  const spends = h.fund(3).map((c) => h.spend(c));
  for (const tx of spends) assert.deepEqual(h.node.submitTx(tx), { ok: true });
  const timeMs = h.node.tip.timeMs + 60_000n;
  const made = h.node.candidate({ timeMs, seats: [] });
  clock.ms = timeMs;
  for (let i = 0; i < 2; i++) assert.equal(h.node.submitShare(honestDagShare({ dag: h.node.dag, keys: walletKeys(), tier: shareFloorTier(made.bits), template: made.template, timeMs }).wire).ok, true);
  // (R163: the block that names the spends comes first, and holds nothing. SY-15 A: it seats
  // the two shares, and the next block, which holds the spends, commits them.)
  const naming = h.mine({ limit: h.node.ledger.blockBytesLimit() }).block;
  assert.deepEqual([naming.txs.length, naming.shares.length, naming.seats.length], [0, 0, 2]);
  h.mine({ limit: h.node.ledger.blockBytesLimit() });
  const id = h.node.tip.id;
  const held = h.node.block(h.node.height);
  assert.deepEqual([held.body.items.length, held.shares.length], [3, 2]);
  const before = mark(h);
  // A place twice, places out of order, a place past the end: a node that put the short form
  // together asks for none of these. (Each place twice, a small asking would be a huge answer.)
  const bad = [[[], [0, 0]], [[], [1, 0]], [[], [0, 3]], [[], [3]], [[0, 0], []], [[1, 0], []], [[2], [0]]];
  for (const [shares, places] of bad) {
    const r = await rogue(h);
    r.send(peerSay.getParts(id, shares, places));
    await thrownOut(h, r, 'shape', before);
    assert.equal(r.asked(T.parts).length + r.asked(T.chunk).length, 0);
  }
  // All of it is no longer than a node that asks for all of it allows: what the header says
  // the transactions are, and what is around each share and each transaction.
  const all = peerFrame(peerSay.parts(id, held.shares, held.body.items));
  const carried = held.body.items.reduce((n, it) => n + carries(it), 0);
  const most = peerPartsMost(2, 3, carried);
  assert.ok(all.length <= most && most - all.length < 2 * 1024 + 3 * 400, `${all.length} of ${most}`);
  // (A block counts a proof at its full length; the proofs of this test are shorter.)
  assert.ok(carried <= Number(h.node.serve(h.node.height).template.bytes));
  const asker = await rogue(h);
  asker.send(peerSay.getParts(id, [0, 1], [0, 2]));
  await settled(() => asker.asked(T.parts).length === 1, 'answered');
  assert.deepEqual(asker.asked(T.parts)[0].shares.map((x) => headerId(x.header)), held.shares.map((x) => headerId(x.header)));
  assert.deepEqual(asker.asked(T.parts)[0].txs.map((it) => peerId(it).toString('hex')), [held.body.items[0], held.body.items[2]].map((it) => peerId(it).toString('hex')));
  // An answer is not made longer than a message may be: the node says it has it not.
  const size = (n) => peerFrame(peerSay.parts(id, [], held.body.items.slice(0, n))).length;
  h.peers.limits.maxMessage = size(2);
  asker.send(peerSay.getParts(id, [], [0, 1]));
  asker.send(peerSay.getParts(id, [], [0, 1, 2]));
  await settled(() => asker.got.length === 4, 'answered again');
  assert.deepEqual(asker.got.slice(2).map((m) => [m.t, m.txs?.length]), [[T.parts, 2], [T.gone, undefined]]);
  assert.equal(asker.closed, null);
});

// What a test's peer sends is held back, and given to its socket in the amounts the test says
// (as in crypto/qr_peer_bulk.test.js). done(): what it sends from then on goes as it comes.
function heldBack(r) {
  const direct = r.socket.write.bind(r.socket);
  const own = r.socket.write;
  let waiting = Buffer.alloc(0);
  r.socket.write = (bytes, done) => {
    waiting = Buffer.concat([waiting, bytes]);
    if (typeof done === 'function') done();
    return true;
  };
  return {
    left: () => waiting.length,
    give: (n = waiting.length) => {
      direct(waiting.subarray(0, n));
      waiting = waiting.subarray(n);
    },
    done: () => {
      if (waiting.length > 0) direct(waiting);
      waiting = Buffer.alloc(0);
      r.socket.write = own;
    },
  };
}

test('the parts of a short-form block may be as long as its header says its transactions are, and no longer; what a node holds of answers in pieces is what has come, never more than it may, and the block of a sync comes first', async () => {
  const clock = newClock();
  const PIECE = 256;
  // (The node's time for an answer is the usual one: peers below hold part of an answer while
  // others are dealt with, and how long that takes on a busy machine is not what is asked here.)
  const [h, n] = [await peerNode(clock, { random: relays }), await peerNode(clock, { random: relays, limits: { chunkBytes: PIECE } })];
  await join(n, h);
  const coins = h.fund(3);
  await settled(() => same(n, h), 'one chain');
  // A block of two transactions. The node holds one of them and lacks the other. (R163: a
  // block names what the next holds: the block that names them reaches n before the two part,
  // and the block that holds them names the third spend, for the block after. n takes the
  // naming block from a peer that holds neither spend, while away from h: from h it would have
  // fetched both, C-1003. So it lacks both, and is given `two` below.)
  const [one, two, three] = [h.spend(coins[0]), h.spend(coins[1]), h.spend(coins[2])];
  for (const tx of [one, two]) assert.deepEqual(h.node.submitTx(tx), { ok: true });
  h.peers.disconnect(n.key);
  await settled(() => n.peers.list().length === 0 && h.peers.list().length === 0, 'parted');
  const naming = h.mine({ limit: h.node.ledger.blockBytesLimit() }).block;
  assert.deepEqual([naming.txs.length, naming.next.length], [0, 2]);
  await fromBare(n, naming, h.node.height, h.node.work);
  assert.ok(same(n, h) && holds(n, 0));
  assert.deepEqual(h.node.submitTx(three), { ok: true });
  // Around the bytes of the transactions: 101 bytes for the message (90, and 11 for its list of
  // seats, by place since C-1005, SY-28 A item 7: the 1-byte name length, `seats`, and an empty
  // list's 5 bytes), 968 for a share or a seat (the
  // longest a share is; its template names the next block's list, R163, and the root of the
  // seats, SY-15 A: 906 before it, and 62 for the 48-byte seatRoot and its name), 366 for a
  // transaction (one of 64 ciphertexts, the most there are).
  assert.deepEqual([peerPartsMost(0, 0, 0), peerPartsMost(1, 0, 0), peerPartsMost(0, 1, 0), peerPartsMost(2, 3, 7), peerPartsMost(0, 0, 0, 1), peerPartsMost(2, 3, 7, 4)], [101, 101 + 968, 101 + 366, 101 + 2 * 968 + 3 * 366 + 7, 101 + 968, 101 + 6 * 968 + 3 * 366 + 7]);
  assert.deepEqual(n.node.submitTx(two), { ok: true });
  const before = mark(n);
  const block = minedFor(h, { limit: h.node.ledger.blockBytesLimit() });
  assert.equal(block.txs.length, 2);
  const good = short(h, block);
  const id = headerId(block.header);
  const answer = peerFrame(peerSay.parts(id, [], [item(h, one)]));
  const pieces = [...peerChunks(answer, PIECE)].map((f) => wireDecode(f));
  assert.ok(pieces.length > 2);
  // The header says how many bytes the block's transactions are, and the node knows how many
  // the one it holds is: the answer may be the rest, with what is around one transaction.
  const counted = (tx) => blockBytes([tx], n.node.ledger.proofBytes);
  // (Its template counts the digest of the one it names for the block after too, C-1003: the
  // parts are only what it holds.)
  assert.equal(block.next.length, 1);
  assert.equal(Number(good.template.bytes), counted(one) + counted(two) + 48);
  const most = peerPartsMost(0, 1, counted(one));
  assert.ok(answer.length <= peerPartsMost(0, 1, carries(item(h, one))) && peerPartsMost(0, 1, carries(item(h, one))) <= most, `${answer.length} of ${most}`);
  const gone = async (r) => {
    n.peers.disconnect(r.key);
    await settled(() => r.closed !== null, 'gone');
  };
  const told = async () => {
    const r = await rogue(n);
    r.send(good);
    return r;
  };
  // By how much the node ever held more of answers in pieces than it might, at the limit it
  // had then: never, over the whole test.
  const room = n.peers.joinRoom;
  let past = -Infinity;
  const take = room.take.bind(room);
  // (Of answers in pieces, that is: what a link holds of a frame that has not all come yet is
  // held in its connection's own part beside them, #partHeld, and is not what is counted here.)
  const halves = () => [...n.peers.peers].reduce((sum, p) => sum + (p.part?.own ?? 0), 0);
  room.take = (...x) => {
    take(...x);
    past = Math.max(past, room.used - halves() - n.peers.limits.joinBytes);
  };
  // A peer's pieces, each sent when the one before it is counted: so none is sent in a run that
  // the system might cut where a connection's part here is smaller than a frame.
  const inTurn = async (r, list) => {
    for (const p of list) {
      const had = n.peers.joining;
      r.send(p);
      await settled(() => n.peers.joining === had + p.bytes.length, 'the piece counted');
    }
  };
  const dropped = () => n.events.filter((e) => e.type === 'join_dropped').map((e) => e.kind);
  // One byte more is no honest answer: its sender goes at the first piece. A node that has
  // asked holds nothing for the answer until some of it has come.
  const over = await told();
  await settled(() => over.asked(T.getParts).length === 1, 'asked for the transaction');
  assert.equal(n.peers.joining, 0);
  over.send({ ...pieces[0], total: most + 1 });
  await thrownOut(n, over, 'chunk', before);
  assert.equal(n.peers.joining, 0);
  // As long as it may be: the first piece is no fault, and is what the node holds.
  const edge = await told();
  await settled(() => edge.asked(T.getParts).length === 1, 'asked for the transaction');
  edge.send({ ...pieces[0], total: most });
  await settled(() => n.peers.joining === PIECE, 'one piece held');
  assert.equal(edge.closed, null);
  await gone(edge);
  assert.equal(n.peers.joining, 0);
  // With no room for even a piece, a node does not ask for parts: it asks for the chain.
  n.peers.limits.joinBytes = 2 * PIECE - 2;
  const none = await told();
  await settled(() => none.asked(T.getHeaders).length === 1, 'asked for headers');
  assert.deepEqual([none.asked(T.getParts).length, dropped(), n.peers.joining], [0, [], 0]);
  await gone(none);
  n.peers.limits.joinBytes = 2 * PIECE;
  const some = await told();
  await settled(() => some.asked(T.getParts).length === 1, 'asked for the transaction');
  await gone(some);
  // Room for twice the answer less its last piece, in all. One peer sends all of the answer
  // but that piece, and stops there: the node holds what it sent. A second tells the same
  // block and is asked too (a peer that has sent nothing holds nothing). What it sends has
  // room until its last piece, which would take the node past what it may hold: the answer
  // is let go. No fault: the node asks that peer for the chain instead (a sync).
  const last = pieces.at(-1).bytes.length;
  n.peers.limits.joinBytes = 2 * (answer.length - last);
  const first = await told();
  await settled(() => first.asked(T.getParts).length === 1, 'asked for the transaction');
  await inTurn(first, pieces.slice(0, -1));
  await settled(() => n.peers.joining === answer.length - last, 'held as it came');
  const second = await told();
  await settled(() => second.asked(T.getParts).length === 1, 'asked for the transaction too');
  await inTurn(second, pieces.slice(0, -1));
  await settled(() => n.peers.joining === 2 * (answer.length - last), 'both held');
  assert.deepEqual([dropped(), n.faults()], [[], ['chunk']]);
  second.send(pieces.at(-1));
  await settled(() => second.asked(T.getHeaders).length === 1, 'asked for headers');
  assert.deepEqual([dropped(), second.closed, n.faults(), n.peers.joining, n.node.height], [['parts'], null, ['chunk'], answer.length - last, before.height]);
  await gone(second);
  // The last piece from the first: the block is taken, and nothing is held for it after.
  first.send(pieces.at(-1));
  await settled(() => n.node.height === before.height + 1, 'taken');
  assert.deepEqual([n.peers.joining, first.closed, n.faults()], [0, null, ['chunk']]);
  assert.equal(h.peers.acceptBlock(block).ok, true);
  await gone(first);

  // The block of a sync comes first. The node may hold twice the next block. Peers enough
  // are in the middle of that block's parts (all but the last piece each) to hold more
  // than the block is long, so there is no room for it whole. Another peer names the tip,
  // and the node takes the block from it by a sync: as its pieces come, parts answers are
  // let go, as many as it takes, and the block is taken.
  const next = minedFor(h, { limit: h.node.ledger.blockBytesLimit() });
  assert.equal(next.txs.length, 1);
  const tell = short(h, next);
  const nextParts = [...peerChunks(peerFrame(peerSay.parts(headerId(next.header), [], [item(h, three)])), PIECE)].map((f) => wireDecode(f));
  assert.equal(h.peers.acceptBlock(next).ok, true);
  const wire = peerFrame(peerSay.block(h.node.height, h.node.serve(h.node.height)));
  const sent = [...peerChunks(wire, PIECE)];
  const each = nextParts[0].total - nextParts.at(-1).bytes.length;
  const fillers = Math.floor(wire.length / each) + 1;
  assert.ok(nextParts.length > 2 && sent.length > 2 && fillers >= 2 && fillers <= 20, `${fillers} peers`);
  // (And what a link holds of a frame that has not all come yet is held in that room too, in
  // its connection's own part (#partHeld). Every frame is sealed to a kilobyte at least, and the
  // system may hand one over in two reads: so there is room for such a half of each link at
  // work here, four at most, and a connection's part holds a sealed piece of the block,
  // wherever it is cut.)
  const SEALED = linkSealedBytes(PIECE + 64);
  assert.ok(fillers + 2 <= 4, `${fillers} peers fill the room`);
  n.peers.limits.joinBytes = 2 * wire.length + 4 * SEALED;
  n.peers.limits.maxPeers = Math.floor(n.peers.limits.joinBytes / 2 / SEALED);
  assert.ok(n.peers.limits.maxPeers >= 16 && n.peers.limits.joinBytes < fillers * each + wire.length, 'the room is still too small for the block beside what the peers hold');
  const filling = [];
  for (let i = 0; i < fillers; i++) {
    const r = await rogue(n);
    filling.push(r);
    r.send(tell);
    await settled(() => r.asked(T.getParts).length === 1, 'asked for the parts');
    await inTurn(r, nextParts.slice(0, -1));
    await settled(() => n.peers.joining === (i + 1) * each, 'held');
  }
  assert.ok(n.peers.joining > wire.length && dropped().length === 1);
  const full = await rogue(n);
  full.send({ t: T.tip, tip: headerId(next.header), height: h.node.height, work: h.node.work });
  await settled(() => full.asked(T.getHeaders).length === 1, 'asked for headers');
  full.send({ t: T.headers, from: h.node.height, headers: [next.header] });
  await settled(() => full.asked(T.getBlocks).length === 1, 'asked for the block');
  // The block's pieces reach the node cut as a system may cut what it hands over, and at the
  // worst place first: whole frames while the next piece still has room, then a thousand bytes
  // of the frame whose piece has none (held in the connection's part until the rest of it has
  // come), and from there on a thousand bytes at a time, each frame cut at another place.
  const cut = heldBack(full);
  for (const f of sent) full.raw(f);
  assert.equal(cut.left(), sent.length * SEALED);
  // (Without what a link holds of a frame that has not all come: only a whole piece counts.)
  const inPieces = () => room.used - halves();
  while (room.used + PIECE <= n.peers.limits.joinBytes) {
    const had = inPieces();
    cut.give(SEALED);
    await settled(() => inPieces() > had, 'the piece counted');
  }
  while (cut.left() > 0) {
    cut.give(Math.min(1000, cut.left()));
    await pause(2);
  }
  cut.done();
  await settled(() => same(n, h), 'taken by the sync');
  const let2 = dropped().slice(1);
  // (Not all of them: an answer that is within its connection's own part is in no one's
  // way, and the first of them is.)
  assert.ok(let2.length >= 1 && let2.length < fillers && let2.every((k) => k === 'parts'), `${let2.length} of ${fillers} let go`);
  // They send their last pieces: an answer that was let go ends unread, and one that was
  // not is of a block the node has. No fault either way, and nothing is held.
  for (const r of filling) r.send(nextParts.at(-1));
  await settled(() => n.peers.joining === 0, 'nothing held');
  await pause(80);
  assert.deepEqual([n.faults(), filling.every((r) => r.closed === null), full.closed], [['chunk'], true, null]);
  // The node never held more than it might.
  assert.ok(past <= 0 && past > -Infinity, `${past}`);
  // The peer that gave the block by a sync is a peer like any other: the block after that
  // one is taken from it in short form.
  const final = minedFor(h);
  assert.equal(final.txs.length, 0);
  full.send(short(h, final));
  await settled(() => n.node.height === h.node.height + 1, 'taken in short form');
  assert.deepEqual([n.faults(), full.closed, n.peers.joining], [['chunk'], null, 0]);
});
