// The proof of a payment is checked beside the node's thread (crypto/qr/peer.js #inTurn, #checkBeside;
// QNode.proofLater): handed in on a link, given by a peer along the stem or in the open, and at the end
// of a stem, all in one way. Nothing is taken before the verdict; then the payment is looked at by the
// chain and the pools as they stand. A few checks run at once, and the turns go round, so that
// nobody's wait for all of another's.
import test from 'node:test';
import assert from 'node:assert/strict';

import { PEER_MSG as T, peerSay } from './qr/peer.js';
import { blockBody, itemDigest } from './qr/block.js';
import { shareFloorTier } from './qr/share_dag.js';
import { REPLACE_MIN_RAISE_RHO } from './qr/params.js';
import { walletKeys, devNode, honestQTx, honestQReplace, honestDagShare, attackQTx, referenceVerifySpend } from './qr/dev_kit.js';
import { settled, newClock, closePeers, peerNode, peerTime, rogue, readAll } from './qr_dev/peer_kit.js';

test.after(closePeers);

const REFUSED = { ok: false, reason: 'refused' };
const hex = (b) => b.toString('hex');
const nameOf = (n, tx) => hex(itemDigest(tx, n.node.ledger.book));
// What a check is of, by its public inputs.
const said = (pub) => JSON.stringify(pub, (_, v) => (typeof v === 'bigint' ? `${v}` : v));
const ofTx = (n, tx) => said(n.node.ledger.proofCheck(tx).pub);
const waiting = (n) => n.node.mempool.entries.map((e) => e.id);
const stems = (n) => [...n.peers.stem.values()].map((s) => nameOf(n, s.value));
const isTx = (m) => m.t === T.tx;

async function world(count) {
  const m = await peerNode(newClock());
  return { m, coins: m.fund(count) };
}
function sendOf({ m }, coin, fee = 100n) {
  const outputs = [{ addr: walletKeys().address(1).addr, value: 1_000n }, { addr: m.keys.address(2).addr, value: coin.note.value - 1_000n - fee }];
  return { inputs: [coin], outputs, fee, ...honestQTx({ ledger: m.node.ledger, inputs: [coin], outputs, fee }) };
}
// A node on that chain with two edges. `gate`: one function for each check that runs beside its thread,
// in the order they began: it lets the check end, with the verdict given or the true one. did.runs:
// the checks made on the thread. room: is there memory for a second check?
async function nodeOf(w, limits = {}, room = () => true, more = {}) {
  const clock = { ms: w.m.clock.ms };
  const gate = [];
  const did = { runs: 0 };
  const proofLater = Object.assign(({ pub, proof }) => new Promise((done) => {
    gate.push(Object.assign((v = referenceVerifySpend(pub, proof)) => done(v), { pub: said(pub) }));
  }), { room: () => room() });
  const verifySpend = (pub, proof) => {
    did.runs += 1;
    return referenceVerifySpend(pub, proof);
  };
  const n = await peerNode(clock, { random: () => 0.5, ...more, limits: { askHeld: 0, fluffMeanMs: 0, embargoMeanMs: 1e9, embargoMaxMs: 1e9, idleMs: 1e9, epochMs: 1e9, ...limits }, node: { verifiers: { verifySpend }, proofLater } });
  const r = n.node.syncChain(w.m.node.headers(1, w.m.node.height), (height) => w.m.node.serve(height));
  assert.equal(r.ok, true, r.reason);
  did.runs = 0;
  Object.assign(n, { gate, did });
  n.edges = [await rogue(n, { listen: true }), await rogue(n, { listen: true })];
  return n;
}
const relayed = (n, tx, stem) => peerSay.relay('tx', blockBody([tx], n.node.proofWire).items[0], stem);
const begun = (n, count) => settled(() => n.gate.length === count, `${count} checks begun`);
const passedOn = (n) => n.edges.flatMap((e) => e.got.filter(isTx).map((m) => m.stem));
const link = (group, more = {}) => ({ group, refused: 0, over: () => false, ...more });
const handIn = (n, tx, by = link('here')) => n.peers.submitTxLater(tx, null, n.peers.askers.of('here'), by);

test('a payment is checked beside the thread and taken by the verdict, in one way whether it is handed in, given along the stem, given in the open or at the end of its stem', async () => {
  const w = await world(1);
  const { tx } = sendOf(w, w.coins[0]);
  const ways = {
    'handed in': [(n) => handIn(n, tx), true],
    'given along the stem': [(n, r) => r.send(relayed(n, tx, true)), true],
    'given in the open': [(n, r) => r.send(relayed(n, tx, false)), false],
  };
  for (const [what, [come, onStem]] of Object.entries(ways)) {
    const n = await nodeOf(w);
    const r = await rogue(n, { from: '127.0.171.1' });
    const said = come(n, r);
    await begun(n, 1);
    // Meanwhile the thread is free, and nothing is taken or told.
    await readAll([r, ...n.edges]);
    assert.deepEqual([stems(n), waiting(n), passedOn(n), n.did.runs], [[], [], [], 0], what);
    n.gate[0]();
    await settled(() => stems(n).length + waiting(n).length === 1, `${what}: taken`);
    if (what === 'handed in') assert.deepEqual(await said, { ok: true });
    assert.deepEqual([stems(n).length, waiting(n).length], onStem ? [1, 0] : [0, 1], what);
    assert.deepEqual([n.did.runs, n.gate.length, n.faults(), r.closed], [0, 1, [], null], what);
    // One that is refused: the peer is at fault, and nothing is held.
    const bad = await nodeOf(w);
    const q = await rogue(bad, { from: '127.0.172.1' });
    const answer = come(bad, q);
    await begun(bad, 1);
    bad.gate[0](REFUSED);
    if (what === 'handed in') assert.deepEqual(await answer, { ok: false, reason: 'spend_proof:refused' });
    else await settled(() => bad.faults().length === 1 && q.closed !== null, `${what}: hung up on`);
    assert.deepEqual([stems(bad), waiting(bad), bad.did.runs], [[], [], 0], what);
    // A check that could not be made is nobody's fault.
    const none = await nodeOf(w);
    const p = await rogue(none, { from: '127.0.173.1' });
    const failed = come(none, p);
    await begun(none, 1);
    none.gate[0](null);
    if (what === 'handed in') assert.deepEqual(await failed, { ok: false, reason: 'spend_proof:verifier_error' });
    await readAll([p]);
    assert.deepEqual([stems(none), waiting(none), none.did.runs, none.faults(), p.closed], [[], [], 0, [], null], what);
  }
  // The end of a stem: held until the verdict, and opened by it.
  const n = await nodeOf(w, { embargoMeanMs: 1e15, embargoMaxMs: 60 });
  const said = handIn(n, tx);
  await begun(n, 1);
  n.gate[0]();
  await said;
  await begun(n, 2);
  assert.deepEqual([stems(n).length, waiting(n)], [1, []], 'held while it is checked');
  n.gate[1]();
  await settled(() => waiting(n).length === 1, 'opened');
  assert.deepEqual([stems(n), n.did.runs], [[], 0]);
});

test('what a payment meets when its verdict is there decides: taken by another way, its coin spent by a block, its giver gone, the node closed', async () => {
  const w = await world(1);
  const s = sendOf(w, w.coins[0]);
  // Told in the open by one peer while the copy of another is checked: both checked, taken once.
  const n = await nodeOf(w);
  const [a, b] = [await rogue(n, { from: '127.0.174.1' }), await rogue(n, { from: '127.0.175.1' })];
  a.send(relayed(n, s.tx, false));
  await begun(n, 1);
  b.send(relayed(n, s.tx, true));
  await begun(n, 2);
  n.gate[0]();
  await settled(() => waiting(n).length === 1, 'in the open');
  n.gate[1]();
  await readAll([a, b]);
  assert.deepEqual([waiting(n), stems(n), n.did.runs, n.faults()], [[nameOf(n, s.tx)], [], 0, []]);
  // The end of a stem that is over before its verdict.
  const e = await nodeOf(w, { embargoMeanMs: 1e15, embargoMaxMs: 60 });
  const said = handIn(e, s.tx);
  await begun(e, 1);
  e.gate[0]();
  await said;
  await begun(e, 2);
  const c = await rogue(e, { from: '127.0.176.1' });
  c.send(relayed(e, s.tx, false));
  await begun(e, 3);
  e.gate[2]();
  await settled(() => waiting(e).length === 1, 'opened by the copy');
  e.gate[1](REFUSED);
  await readAll([c]);
  assert.deepEqual([waiting(e).length, stems(e), e.did.runs], [1, [], 0]);
  // A giver that is gone: what is being checked goes on, what waits for its turn goes with it.
  const g = await nodeOf(w, {}, () => false);
  const [d, f] = [await rogue(g, { from: '127.0.177.1' }), await rogue(g, { from: '127.0.181.1' })];
  d.send(relayed(g, s.tx, true));
  await begun(g, 1);
  f.send(relayed(g, attackQTx(s.tx, 'fee', (x) => x + 1n), true));
  await readAll([f]);
  for (const r of [d, f]) g.peers.disconnect([...g.peers.peers].find((p) => p.key.endsWith(`:${r.port}`)).key);
  g.gate[0]();
  await settled(() => stems(g).length === 1 && passedOn(g).length === 1, 'passed on');
  assert.deepEqual([stems(g), waiting(g), passedOn(g), g.gate.length, g.faults()], [[nameOf(g, s.tx)], [], [true], 1, []]);
  // The node closed meanwhile.
  const shut = await nodeOf(w);
  const never = [handIn(shut, s.tx, link('a')), handIn(shut, s.tx, link('b')), handIn(shut, s.tx, link('c'))];
  await begun(shut, 2);
  shut.peers.close();
  shut.gate.forEach((go) => go());
  assert.deepEqual(await Promise.all(never), Array(3).fill({ ok: false, reason: 'node_closed' }));
  assert.equal(shut.gate.length, 2);
  // Its coin spent by a block meanwhile.
  const spent = await nodeOf(w);
  const late = handIn(spent, s.tx);
  await begun(spent, 1);
  assert.deepEqual(w.m.node.submitTx(s.tx), { ok: true });
  for (let i = 0; i < 2; i++) {
    const { block } = w.m.mine({ limit: w.m.node.ledger.blockBytesLimit() });
    if (spent.clock.ms < w.m.clock.ms) spent.clock.ms = w.m.clock.ms;
    assert.equal(spent.node.acceptBlock(block).ok, true);
  }
  spent.gate[0]();
  const answer = await late;
  assert.equal(answer.ok, false);
  assert.ok(!answer.reason.includes('proof'), answer.reason);
  assert.deepEqual([stems(spent), waiting(spent)], [[], []]);
});

test('a verdict serves the very proof and public inputs it was made for, and no other', async () => {
  const w = await world(2);
  const [one, two] = w.coins.map((coin) => sendOf(w, coin).tx);
  const n = await nodeOf(w);
  const pending = n.node.proofLater(one);
  await begun(n, 1);
  n.gate[0]();
  const told = await pending;
  const check = (tx) => {
    n.did.runs = 0;
    const r = n.node.withVerdict(told, () => n.node.verifyAnew(() => n.node.mempool.checkOffered(tx), false));
    return [r.ok, n.did.runs];
  };
  assert.deepEqual([check(one), check(two), check(attackQTx(one, 'fee', (f) => f + 1n))], [[true, 0], [true, 1], [false, 1]]);
  // And it is not kept: the next check is made.
  n.did.runs = 0;
  assert.deepEqual([n.node.mempool.checkOffered(one).ok, n.did.runs], [true, 1]);
});

test('a proof that could not be checked at the end of a stem holds it on for another wait, also when a peer gives a copy in the open: what was answered ok is not lost by it', async () => {
  const w = await world(1);
  const { tx } = sendOf(w, w.coins[0]);
  const time = peerTime();
  const n = await nodeOf(w, { embargoMeanMs: 1_000, embargoMaxMs: 1_000 }, () => true, { time });
  const notes = [];
  const said = n.peers.submitTxLater(tx, (...a) => notes.push(a), n.peers.askers.of('here'), link('here'));
  await begun(n, 1);
  n.gate[0]();
  assert.deepEqual(await said, { ok: true });
  time.to(time.ms + 1_000);
  await begun(n, 2);
  n.gate[1](null);
  await settled(() => n.events.some((e) => e.type === 'error'), 'told to the operator');
  assert.deepEqual([stems(n), waiting(n), notes], [[nameOf(n, tx)], [], []], 'held on');
  // A copy in the open whose check could not be made either.
  const r = await rogue(n, { from: '127.0.171.1' });
  r.send(relayed(n, tx, false));
  await begun(n, 3);
  n.gate[2](null);
  await readAll([r]);
  assert.deepEqual([stems(n), waiting(n), notes, n.faults(), r.closed], [[nameOf(n, tx)], [], [], [], null], 'held on');
  time.to(time.ms + 1_000);
  await begun(n, 4);
  n.gate[3]();
  await settled(() => waiting(n).length === 1, 'opened');
  assert.deepEqual([stems(n), notes], [[], []]);
});

test('a proof that could not be checked when a copy along the stem is opened at once holds the stem on; where its place is needed it is let go, and there are never more than the pool holds', async () => {
  const w = await world(2);
  const [one, two] = w.coins.map((coin) => sendOf(w, coin).tx);
  const n = await nodeOf(w, { fluffProb: 1, stemPoolMax: 1 });
  const notes = [];
  const hand = (tx, by) => n.peers.submitTxLater(tx, (...a) => notes.push(a), n.peers.askers.of('here'), link(by));
  const said = hand(one, 'a');
  await begun(n, 1);
  n.gate[0]();
  assert.deepEqual(await said, { ok: true });
  const r = await rogue(n, { from: '127.0.171.1' });
  r.send(relayed(n, one, true));
  await begun(n, 2);
  n.gate[1](null);
  await readAll([r]);
  assert.deepEqual([stems(n), waiting(n), notes, n.faults(), r.closed], [[nameOf(n, one)], [], [], [], null], 'held on');
  // Another needs its place, and no proof can be checked on the thread either.
  const next = hand(two, 'b');
  await begun(n, 3);
  const { submitTx } = n.node;
  n.node.submitTx = () => ({ ok: false, reason: 'spend_proof:verifier_error' });
  n.gate[2]();
  assert.deepEqual(await next, { ok: true });
  n.node.submitTx = submitTx;
  assert.deepEqual([stems(n), notes.length], [[nameOf(n, two)], 1]);
});

test('a hand-in whose check has not begun some time after it came is told to come later, whatever the node holds; one whose check has begun is answered by its verdict', async () => {
  const w = await world(2);
  const [one, two] = w.coins.map((coin) => sendOf(w, coin).tx);
  const time = peerTime();
  const n = await nodeOf(w, { embargoMeanMs: 1e9 }, () => false, { time });
  const most = n.peers.limits.handInWaitMs;
  assert.equal(most, 40_000);
  const from = time.ms;
  // The node holds the one, unseen by who hands it in again; the other it never saw.
  const held = handIn(n, one, link('z'));
  await begun(n, 1);
  n.gate[0]();
  await held;
  const first = handIn(n, attackQTx(two, 'fee', (f) => f + 1n), link('a'));
  await begun(n, 2);
  const said = [];
  const by = { b: link('b'), c: link('c'), d: link('d') };
  for (const [name, tx] of [['b', one], ['c', two]]) handIn(n, tx, by[name]).then((r) => said.push([name, r, time.ms - from]));
  time.to(from + 1_000);
  handIn(n, two, by.d).then((r) => said.push(['d', r, time.ms - from]));
  time.to(from + most - 1);
  await readAll(n.edges);
  assert.deepEqual(said, []);
  time.to(from + most);
  await settled(() => said.length === 2, 'both told');
  const later = { ok: false, reason: 'wallet_submit_rate' };
  assert.deepEqual(said, [['b', later, most], ['c', later, most]]);
  // The next has its turn at last, and its check takes longer than was left to it.
  n.gate[1](REFUSED);
  assert.equal((await first).reason, 'spend_proof:refused');
  await begun(n, 3);
  time.to(from + most + 5_000);
  await readAll(n.edges);
  assert.equal(said.length, 2);
  n.gate[2]();
  await settled(() => said.length === 3, 'answered');
  assert.deepEqual([said[2], n.gate.length, by.b.refused, by.c.refused], [['d', { ok: true }, most + 5_000], 3, 0, 0]);
  // What a peer gave, and the end of a stem, wait as long as it takes.
  handIn(n, attackQTx(two, 'fee', (f) => f + 2n), link('a')).catch(() => {});
  await begun(n, 4);
  const r = await rogue(n, { from: '127.0.171.1' });
  r.send(relayed(n, one, true));
  await readAll([r]);
  time.to(time.ms + 3 * most);
  n.gate[3](REFUSED);
  await begun(n, 5);
  assert.equal(n.gate[4].pub, ofTx(n, one));
});

test('a hand-in whose link is closed leaves the line at once, and its time to wait with it', async () => {
  const w = await world(2);
  const [one, two] = w.coins.map((coin) => sendOf(w, coin).tx);
  const n = await nodeOf(w, {}, () => false);
  handIn(n, one, link('a')).catch(() => {});
  await begun(n, 1);
  const waits = n.peers.waits.size;
  let over = false;
  const said = handIn(n, two, link('b', { over: () => over }));
  assert.equal(n.peers.waits.size, waits + 1);
  over = true;
  n.peers.turnsOver();
  assert.deepEqual(await said, { ok: false, reason: 'node_closed' });
  assert.deepEqual([n.peers.waits.size, n.gate.length], [waits, 1]);
});

test('a hand-in whose link closed while its proof was checked is not sent on: nobody is there for its answer', async () => {
  const w = await world(1);
  const s = sendOf(w, w.coins[0]);
  const n = await nodeOf(w);
  let over = false;
  const said = handIn(n, s.tx, link('a', { over: () => over }));
  await begun(n, 1);
  over = true;
  n.gate[0]();
  assert.deepEqual(await said, { ok: false, reason: 'node_closed' });
  assert.deepEqual([stems(n), waiting(n), passedOn(n), n.faults()], [[], [], [], []]);
  // The same payment handed in anew, on a link that stays, is taken: nothing of the first is held against it.
  const again = handIn(n, s.tx, link('a'));
  await begun(n, 2);
  n.gate[1]();
  assert.deepEqual(await again, { ok: true });
  assert.deepEqual(stems(n), [nameOf(n, s.tx)]);
});

test('a hand-in that has to be looked at again keeps the time it came', async () => {
  const w = await world(2);
  const [one, two] = w.coins.map((coin) => sendOf(w, coin).tx);
  const time = peerTime();
  const n = await nodeOf(w, {}, () => false, { time });
  const most = n.peers.limits.handInWaitMs;
  const from = time.ms;
  handIn(n, one, link('z'));
  await begun(n, 1);
  // As its turn comes the node says it needs no check, and a moment later that it does: another has the turn by then.
  let said = null;
  handIn(n, two, link('b')).then((r) => { said = [r.reason ?? 'ok', time.ms - from]; });
  handIn(n, attackQTx(two, 'fee', (f) => f + 1n), link('c')).catch(() => {});
  time.to(from + 30_000);
  const { submitTx } = n.peers;
  let looks = 0;
  n.peers.submitTx = (tx, ...more) => (tx === two && (looks += 1) === 1 ? { ok: false, reason: 'x' } : submitTx.call(n.peers, tx, ...more));
  n.gate[0](REFUSED);
  await begun(n, 2);
  await settled(() => looks === 2, 'looked at again');
  assert.notEqual(n.gate[1].pub, ofTx(n, two));
  time.to(from + most - 1);
  await readAll(n.edges);
  assert.equal(said, null);
  time.to(from + most);
  await settled(() => said !== null, 'told');
  assert.deepEqual([said, n.gate.length], [['wallet_submit_rate', most], 2]);
});

test('the line whose turn it is is drawn and one passed over ten times running is next; in a line the group with the least time of late is next, in a group the links with the fewest refused proofs; two run at once, one where there is no room', async () => {
  const w = await world(1);
  const { tx } = sendOf(w, w.coins[0]);
  let room = false;
  const time = peerTime();
  const n = await nodeOf(w, {}, () => room, { time });
  let k = 0;
  const names = new Map();
  const bad = (name) => {
    const t = attackQTx(tx, 'fee', (f) => f + BigInt(k += 1));
    names.set(ofTx(n, t), name);
    return t;
  };
  const by = {};
  const said = [];
  const hand = (name, group, more = {}) => said.push(handIn(n, bad(name), by[name] = link(group, more)));
  // The checks of group a take five times as long as the others.
  const end = (i) => {
    time.ms += names.get(n.gate[i].pub).startsWith('a') ? 5_000 : 1_000;
    n.gate[i](REFUSED);
  };
  hand('first', 'z');
  await begun(n, 1);
  hand('a1', 'a', { refused: 1 });
  for (const [name, group] of [['a2', 'a'], ['a3', 'a'], ['b1', 'b'], ['b2', 'b']]) hand(name, group);
  const givers = [];
  for (let i = 1; i <= 11; i++) {
    const r = await rogue(n, { from: `127.0.${182 + i}.1` });
    givers.push(r);
    r.send(relayed(n, bad(`peer${i}`), true));
    await readAll([r]);
  }
  assert.equal(n.gate.length, 1, 'one at a time where there is no room');
  for (let i = 0; i < 17; i++) {
    end(i);
    if (i < 16) await begun(n, i + 2);
  }
  await Promise.all(said);
  // (random() is 0.5 here: of two lines the second, the peers', until the first has been passed over.)
  assert.deepEqual(n.gate.map((g) => names.get(g.pub)), ['first', ...Array.from({ length: 10 }, (_, i) => `peer${i + 1}`), 'a2', 'peer11', 'b1', 'b2', 'a3', 'a1']);
  assert.deepEqual([by.a1.refused, by.a2.refused], [2, 1]);
  // With room two run, and what a closed link waits for is let go at once.
  room = true;
  let closed = false;
  const more = [handIn(n, bad('c'), link('c')), handIn(n, bad('d'), link('d')), handIn(n, bad('e'), link('e', { over: () => closed }))];
  await begun(n, 19);
  closed = true;
  n.peers.turnsOver();
  assert.deepEqual(await more[2], { ok: false, reason: 'node_closed' });
  end(17);
  end(18);
  await Promise.all(more);
  assert.deepEqual([n.gate.length, n.did.runs], [19, 0]);
  // One that runs counts as 2 s already: of a group with one running and one that has used 1 s, the
  // second is next. (It used it just now; half is forgotten each minute.)
  room = false;
  const group = async (name, at) => {
    const s = handIn(n, bad(name), link(name));
    await begun(n, at + 1);
    end(at);
    await s;
  };
  await group('g', 19);
  room = true;
  const both = [handIn(n, bad('h'), link('h')), handIn(n, bad('k'), link('k'))];
  await begun(n, 22);
  both.push(handIn(n, bad('h'), link('h')), handIn(n, bad('g'), link('g')));
  end(21);
  await begun(n, 23);
  assert.deepEqual([20, 21, 22].map((i) => names.get(n.gate[i].pub)), ['h', 'k', 'g']);
  end(20);
  end(22);
  await begun(n, 24);
  end(23);
  await Promise.all(both);
  // h has used 2 s, i 1 s two minutes later: h is next.
  time.ms += 120_000;
  room = false;
  await group('i', 24);
  const last = [handIn(n, bad('z'), link('z'))];
  await begun(n, 26);
  last.push(handIn(n, bad('i'), link('i')), handIn(n, bad('h'), link('h')));
  end(25);
  await begun(n, 27);
  assert.equal(names.get(n.gate[26].pub), 'h');
  end(26);
  await begun(n, 28);
  end(27);
  await Promise.all(last);
});

test('while a share waits for its check no payment\'s begins beside another, nor for six seconds after one', async () => {
  const w = await world(4);
  const [a, b, c, d] = w.coins.map((coin) => sendOf(w, coin).tx);
  const time = peerTime();
  const n = await nodeOf(w, {}, () => true, { time });
  const r = await rogue(n, { from: '127.0.196.1' });
  const peer = [...n.peers.peers].find((p) => p.key.endsWith(`:${r.port}`));
  const go = (ms) => time.to(time.ms + ms);
  const said = [handIn(n, a, link('a'))];
  await begun(n, 1);
  // (A share that waits: only its kind is looked at.)
  peer.checkTime.owes = false;
  const share = { kind: 'share', id: 'x', stem: false, size: 0 };
  peer.later.push(share);
  said.push(handIn(n, b, link('b')));
  assert.equal(n.gate.length, 1, 'none beside the one that runs');
  n.gate[0]();
  await said[0];
  go(5_900);
  assert.equal(n.gate.length, 1, 'nor soon after it');
  go(200);
  assert.equal(n.gate.length, 2, 'then one is');
  n.gate[1]();
  await said[1];
  said.push(handIn(n, c, link('c')), handIn(n, d, link('d')));
  assert.equal(n.gate.length, 2);
  // The share is read: the payments go on, two at once.
  peer.later.length = 0;
  go(300);
  assert.equal(n.gate.length, 4);
  n.gate[2]();
  n.gate[3]();
  await Promise.all(said);
  // (A connection that owes what it started with holds nothing up.)
  peer.checkTime.owes = true;
  peer.later.push(share);
  const more = [handIn(n, attackQTx(a, 'fee', (f) => f + 1n), link('a')), handIn(n, attackQTx(b, 'fee', (f) => f + 1n), link('b'))];
  assert.equal(n.gate.length, 6);
  n.gate[4](REFUSED);
  n.gate[5](REFUSED);
  await Promise.all(more);
  peer.later.length = 0;
});

test('a fault of the node at the end of a stem holds it on for another wait, and one as a turn comes is told to who waits', async () => {
  const w = await world(2);
  const [one, two] = w.coins.map((coin) => sendOf(w, coin).tx);
  const time = peerTime();
  const n = await nodeOf(w, { embargoMeanMs: 1_000, embargoMaxMs: 1_000 }, () => false, { time });
  const said = handIn(n, one);
  await begun(n, 1);
  n.gate[0]();
  await said;
  const { unproven } = n.node;
  n.node.unproven = () => { throw new Error('store'); };
  time.to(time.ms + 1_000);
  assert.deepEqual([stems(n).length, n.gate.length], [1, 1], 'held on');
  n.node.unproven = unproven;
  time.to(time.ms + 1_000);
  await begun(n, 2);
  const waits = handIn(n, two, link('b'));
  n.node.unproven = () => { throw new Error('store'); };
  n.gate[1]();
  await assert.rejects(async () => waits, /store/);
  n.node.unproven = unproven;
  assert.deepEqual([waiting(n).length, stems(n), n.faults()], [1, [], []]);
});

test('payments in the open are counted for each connection, and one that comes while another of its peer is checked is not looked at before', async () => {
  const w = await world(1);
  const { tx } = sendOf(w, w.coins[0]);
  const n = await nodeOf(w, { stemBurst: 3, stemsPerSec: 0 });
  const r = await rogue(n, { from: '127.0.195.1' });
  let looks = 0;
  const { unproven } = n.node;
  n.node.unproven = (fn) => {
    looks += 1;
    return unproven.call(n.node, fn);
  };
  for (let i = 0; i < 6; i++) r.send(relayed(n, attackQTx(tx, 'fee', (f) => f + BigInt(i)), false));
  await begun(n, 1);
  await readAll([r]);
  const peer = [...n.peers.peers].find((p) => p.key.endsWith(`:${r.port}`));
  // (The first is looked at as it comes and again as its turn does.)
  assert.deepEqual([looks, peer.later.length, n.peers.stats.unread, r.closed], [2, 2, 3, null]);
});

test('what a rule but the proof refuses, or its giver is shown by the time its turn comes, has no check, and what waits behind it is read', async () => {
  const w = await world(2);
  const [one, two] = w.coins.map((coin) => sendOf(w, coin).tx);
  // Told by three peers, one at a time: checked once.
  const n = await nodeOf(w, {}, () => false);
  const givers = [];
  for (const k of [190, 191, 192]) givers.push(await rogue(n, { from: `127.0.${k}.1` }));
  for (const r of givers) {
    r.send(relayed(n, one, false));
    await readAll([r]);
  }
  givers[2].send(relayed(n, two, false));
  await readAll(givers);
  assert.equal(n.gate.length, 1);
  n.gate[0]();
  await begun(n, 2);
  assert.deepEqual([waiting(n), n.gate.map((g) => g.pub)], [[nameOf(n, one)], [one, two].map((tx) => ofTx(n, tx))]);
  n.gate[1]();
  await settled(() => waiting(n).length === 2, 'both in the open');
  // Its coin is spent by a block: refused at once, whatever way it comes.
  assert.deepEqual(w.m.node.submitTx(one), { ok: true });
  const spent = await nodeOf(w);
  for (let i = 0; i < 2; i++) {
    const { block } = w.m.mine({ limit: w.m.node.ledger.blockBytesLimit() });
    if (spent.clock.ms < w.m.clock.ms) spent.clock.ms = w.m.clock.ms;
    assert.equal(spent.node.acceptBlock(block).ok, true);
  }
  spent.did.runs = 0;
  const r = await rogue(spent, { from: '127.0.193.1' });
  for (const stem of [true, false]) r.send(relayed(spent, one, stem));
  await readAll([r]);
  const answer = handIn(spent, one);
  assert.equal(answer.ok, false);
  assert.ok(!answer.reason.includes('proof'), answer.reason);
  assert.deepEqual([spent.gate.length, spent.did.runs, waiting(spent), stems(spent), spent.faults(), r.closed], [0, 0, [], [], [], null]);
  // And leaving the proof out takes nothing: the next check makes it.
  assert.deepEqual([spent.node.unproven(() => spent.node.mempool.checkOffered(two)).ok, spent.did.runs], [true, 0]);
  assert.deepEqual([spent.node.mempool.checkOffered(two).ok, spent.did.runs], [true, 1]);
});

test('a share kept for want of time is read when there is some, while a payment of the same peer is checked', async () => {
  const w = await world(1);
  const { node, clock } = w.m;
  const timeMs = node.tip.timeMs + 60_000n;
  if (timeMs > clock.ms) clock.ms = timeMs;
  const made = node.candidate({ timeMs, seats: [] });
  const share = honestDagShare({ dag: node.dag, keys: walletKeys(), tier: shareFloorTier(made.bits), template: made.template, timeMs }).wire;
  const time = peerTime();
  const n = await nodeOf(w, {}, () => true, { time });
  const r = await rogue(n, { from: '127.0.194.1' });
  const peer = [...n.peers.peers].find((p) => p.key.endsWith(`:${r.port}`));
  Object.assign(peer.checkTime, { ms: -1e6, at: time.ms, owes: true });
  const { tx } = sendOf(w, w.coins[0]);
  for (const m of [relayed(n, tx, false), peerSay.relay('share', share, false), relayed(n, attackQTx(tx, 'fee', (f) => f + 1n), true)]) r.send(m);
  await begun(n, 1);
  await readAll([r]);
  assert.deepEqual([peer.later.map((x) => x.kind), n.node.shares.size], [['share', 'tx'], 0]);
  Object.assign(peer.checkTime, { ms: 1_000, at: time.ms, owes: false });
  time.to(time.ms + 1_000);
  assert.deepEqual([peer.later.map((x) => x.kind), n.node.shares.size, n.gate.length], [['tx'], 1, 1]);
  n.gate[0]();
  await settled(() => waiting(n).length === 1, 'taken');
});

test('the answer to getHeld is checked beside the thread as what is told in the open is, and no more is asked for until it is read', async () => {
  const w = await world(2);
  const txs = w.coins.map((coin) => sendOf(w, coin).tx);
  const n = await nodeOf(w, { askHeld: 1 });
  const { tip, height, work } = n.node;
  const r = await rogue(n, { listen: true, answerHeld: false, hello: { tip: tip.id, height, work } });
  const asked = () => r.got.filter((m) => m.t === T.getHeld).length;
  await settled(() => asked() === 1, 'asked');
  r.send(peerSay.held(txs.map((tx) => blockBody([tx], n.node.proofWire).items[0])));
  await begun(n, 1);
  await readAll([r]);
  assert.deepEqual([asked(), waiting(n), n.did.runs], [1, [], 0]);
  n.gate[0]();
  await begun(n, 2);
  n.gate[1]();
  await settled(() => asked() === 2, 'asked for more');
  assert.deepEqual([waiting(n).sort(), n.did.runs, n.faults()], [txs.map((tx) => nameOf(n, tx)).sort(), 0, []]);
});

test('one payment of a peer is checked at a time: the next are kept and read in order, and take none of the time for checks', async () => {
  const w = await world(4);
  const sends = w.coins.map((coin) => sendOf(w, coin).tx);
  const n = await nodeOf(w, { checkMsPerSec: 0, checkBurstMs: 0 });
  const r = await rogue(n, { from: '127.0.179.1' });
  [false, true, false, false].forEach((stem, i) => r.send(relayed(n, sends[i], stem)));
  for (let i = 0; i < 4; i++) {
    await begun(n, i + 1);
    await readAll([r]);
    assert.equal(n.gate.length, i + 1);
    n.gate[i]();
  }
  await settled(() => waiting(n).length === 3 && stems(n).length === 1, 'all taken');
  assert.deepEqual([stems(n), waiting(n), n.did.runs, n.faults()], [[nameOf(n, sends[1])], [0, 2, 3].map((i) => nameOf(n, sends[i])), 0, []]);
});

test('a payment refused by what its giver is shown of the mempool has no check', async () => {
  const w = await world(1);
  const s = sendOf(w, w.coins[0]);
  const flat = sendOf(w, w.coins[0]).tx;
  const n = await nodeOf(w);
  assert.deepEqual(n.node.submitTx(s.tx), { ok: true });
  n.did.runs = 0;
  const r = await rogue(n, { from: '127.0.180.1' });
  for (const stem of [true, false]) r.send(relayed(n, flat, stem));
  await readAll([r]);
  assert.deepEqual(handIn(n, flat), { ok: false, reason: 'replace_levy' });
  assert.deepEqual([n.gate.length, n.did.runs, waiting(n), stems(n), n.faults()], [0, 0, [nameOf(n, s.tx)], [], []]);
  // A valid replacement has one, and takes its place.
  const { tx } = honestQReplace({ ledger: w.m.node.ledger, inputs: s.inputs, outputs: s.outputs, fee: s.fee, replaced: 0, raise: REPLACE_MIN_RAISE_RHO });
  r.send(relayed(n, tx, false));
  await begun(n, 1);
  n.gate[0]();
  await settled(() => waiting(n)[0] === nameOf(n, tx), 'replaced');
  assert.equal(n.did.runs, 0);
});

test('the setup: a way to check a proof later is a function, or none', () => {
  for (const not of [5, 'x', {}, true]) assert.throws(() => devNode({ proofLater: not }), /qr_node/);
  assert.equal(devNode().node.checksLater, false);
});
