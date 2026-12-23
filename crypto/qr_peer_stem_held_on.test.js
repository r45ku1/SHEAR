// What a node said ok to stays held where no verdict could be had on it (crypto/qr/peer.js #ends,
// #holdOn): a share as well as a payment; where a hash or a verifier fails, where the clock was set
// back and where the node is halted; at the end of its wait and at an open copy. It keeps its coins
// and its marks and has one wait at a time, and it ends when it is opened, when a block spends its
// coin, or, a share, when its parent is too old.
import test from 'node:test';
import assert from 'node:assert/strict';

import { PEER_MSG as T, peerSay } from './qr/peer.js';
import { blockBody, itemDigest } from './qr/block.js';
import { shareFloorTier, SHARE_VALID_BLOCKS } from './qr/share_dag.js';
import { walletKeys, devShareHash, honestQTx, honestDagShare, referenceVerifySpend } from './qr/dev_kit.js';
import { settled, newClock, closePeers, peerNode, peerTime, rogue, readAll } from './qr_dev/peer_kit.js';

test.after(closePeers);

// A node whose hash or verifier can be made to fail (`bad`), all of it on the thread.
async function mk(limits = {}) {
  const time = peerTime(); const bad = { hash: false, proof: false }; const did = { hashes: 0 };
  const shareHash = (h) => { did.hashes += 1; if (bad.hash) throw new Error('no'); return devShareHash(h); };
  const verifySpend = (p, q) => (bad.proof ? { ok: false, reason: 'verifier_error' } : referenceVerifySpend(p, q));
  const n = await peerNode(newClock(), { time, random: () => 0.5, limits: { embargoMeanMs: 1e15, embargoMaxMs: 1000, idleMs: 1e9, epochMs: 1e9, fluffMeanMs: 0, ...limits }, node: { verifiers: { verifySpend }, shareHash } });
  return Object.assign(n, { time, bad, did });
}

async function twin(n) {
  const m = await peerNode(n.clock);
  if (n.node.height === 0) return m;
  const r = m.node.syncChain(n.node.headers(1, n.node.height), (h) => n.node.serve(h));
  assert.equal(r.ok, true, r.reason);
  return m;
}

function shareOn(x) {
  const timeMs = x.node.tip.timeMs + 60_000n;
  if (timeMs > x.clock.ms) x.clock.ms = timeMs;
  const made = x.node.candidate({ timeMs, seats: [] });
  return x.node.unkept(() => honestDagShare({ dag: x.node.dag, keys: walletKeys(), tier: shareFloorTier(made.bits), template: made.template, timeMs })).wire;
}

const tick = (n) => n.time.to(n.time.ms + 1000);
const st = (n) => [n.peers.stem.size, n.node.shares.held.size, [...n.peers.seen.values()].join()];

test('a share no hash could be made of stays held, at the end of its wait and at an open copy, and is opened once it can be', async () => {
  const n = await mk(); const wire = shareOn(n);
  assert.deepEqual(n.peers.submitShare(wire), { ok: true });
  const w0 = n.peers.waits.size;
  n.bad.hash = true;
  tick(n); assert.deepEqual(st(n), [1, 0, 'stem']); tick(n); tick(n);
  assert.deepEqual(st(n), [1, 0, 'stem']); assert.equal(n.peers.waits.size, w0);
  const r = await rogue(n, { from: '127.0.171.1' });
  r.send(peerSay.relay('share', wire, false)); await readAll([r]);
  assert.deepEqual([st(n), n.faults(), r.closed], [[1, 0, 'stem'], [], null]);
  n.bad.hash = false; tick(n);
  assert.deepEqual(st(n), [0, 1, 'open']);
});

test('a share that seems ahead of a clock set back stays held, and is opened once the clock is right', async () => {
  const n = await mk(); const wire = shareOn(n);
  assert.deepEqual(n.peers.submitShare(wire), { ok: true });
  const at = n.clock.ms; n.clock.ms = at - 3_600_000n;
  tick(n); assert.deepEqual(st(n), [1, 0, 'stem']);
  const r = await rogue(n, { from: '127.0.171.1' });
  r.send(peerSay.relay('share', wire, false)); await readAll([r]);
  assert.deepEqual([st(n), n.faults(), r.closed], [[1, 0, 'stem'], [], null]);
  n.clock.ms = at; tick(n);
  assert.deepEqual(st(n), [0, 1, 'open']);
});

test('a share that never gets a hash is let go of when its parent is too old', async () => {
  const n = await mk(); const wire = shareOn(n);
  assert.deepEqual(n.peers.submitShare(wire), { ok: true });
  n.bad.hash = true; tick(n); assert.equal(n.peers.stem.size, 1); n.bad.hash = false;
  let k = 0;
  while (n.peers.stem.size && k < 20) { const b = await twin(n); assert.equal(n.peers.acceptBlock(b.mine().block).ok, true); k += 1; }
  assert.equal(n.peers.stem.size, 0);
  assert.ok(k <= SHARE_VALID_BLOCKS + 1, `${k} blocks`);
});

test('a halted node keeps what is on its stem, with one wait, and opens it when it goes on', async () => {
  const n = await mk(); const [coin] = n.fund(1); const tx = n.spend(coin);
  assert.deepEqual(n.peers.submitTx(tx), { ok: true });
  const w0 = n.peers.waits.size; n.node.halted = 'x';
  tick(n); tick(n); assert.deepEqual([n.peers.stem.size, n.peers.stemKeys.size > 0, n.peers.waits.size], [1, true, w0]);
  const r = await rogue(n, { from: '127.0.171.1' });
  const w1 = n.peers.waits.size;
  r.send(peerSay.relay('tx', blockBody([tx], n.node.proofWire).items[0], false)); await readAll([r]);
  assert.deepEqual([n.peers.stem.size, n.faults(), [...n.peers.seen.values()].join()], [1, [], 'stem']);
  n.node.halted = null; tick(n); assert.deepEqual([n.peers.stem.size, n.node.mempool.entries.length], [0, 1]);
});

test('a payment held on is let go of when a block spends its coin, and nothing of it is left', async () => {
  const n = await mk(); const [coin] = n.fund(1); const tx = n.spend(coin);
  assert.deepEqual(n.peers.submitTx(tx), { ok: true });
  n.bad.proof = true; tick(n); assert.equal(n.peers.stem.size, 1);
  assert.equal(n.peers.stemKeys.size > 0, true);
  n.bad.proof = false;
  const m = await twin(n); assert.equal(m.node.submitTx(tx).ok, true);
  for (let i = 0; i < 4 && n.peers.stem.size; i++) { const { block } = m.mine(); assert.equal(n.peers.acceptBlock(block).ok, true); }
  assert.deepEqual([n.peers.stem.size, n.peers.stemKeys.size, n.node.mempool.entries.length], [0, 0, 0]);
  await n.peers.close();
  assert.deepEqual([n.peers.waits.size, n.peers.stem.size], [0, 0]);
});

test('a payment held on whose edge has gone goes to another edge', async () => {
  const n = await mk({ epochMs: 1e9 });
  const a = await rogue(n, { listen: true });
  const [coin] = n.fund(1); const tx = n.spend(coin);
  assert.deepEqual(n.peers.submitTx(tx), { ok: true });
  await readAll([a]); assert.equal(a.got.filter((m) => m.t === T.tx).length, 1);
  n.bad.proof = true; tick(n); assert.equal(n.peers.stem.size, 1);
  a.close?.(); a.socket?.destroy?.();
  for (const p of [...n.peers.peers]) n.peers.disconnect(p.key);
  assert.equal([...n.peers.stem.values()][0].edge, null);
  const b = await rogue(n, { listen: true, host: '127.0.9.1', from: '127.0.9.1' });
  n.time.to(n.time.ms + 500); await readAll([b]);
  tick(n);
  await readAll([b]);
  assert.deepEqual([b.got.filter((m) => m.t === T.tx && m.stem).length, n.peers.stem.size], [1, 1]);
  n.bad.proof = false; tick(n); assert.equal(n.peers.stem.size, 0);
});

const hex = (b) => b.toString('hex');
const nameOf = (n, tx) => hex(itemDigest(tx, n.node.ledger.book));
// What a check is of, by its public inputs.
const said = (pub) => JSON.stringify(pub, (_, v) => (typeof v === 'bigint' ? `${v}` : v));
const waiting = (n) => n.node.mempool.entries.map((e) => e.id);
const stems = (n) => [...n.peers.stem.values()].map((s) => nameOf(n, s.value));

// The same with the checks beside the thread.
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
const link = (group, more = {}) => ({ group, refused: 0, over: () => false, ...more });

const seenOf = (n) => [...n.peers.seen.values()].join();

test('a payment checked beside the thread stays held while the node is halted, with no word to its wallet', async () => {
  const w = await world(1); const { tx } = sendOf(w, w.coins[0]); const time = peerTime();
  const n = await nodeOf(w, { embargoMeanMs: 1_000, embargoMaxMs: 1_000 }, () => true, { time });
  const notes = [];
  const said = n.peers.submitTxLater(tx, (...a) => notes.push(a), n.peers.askers.of('here'), link('here'));
  await begun(n, 1); n.gate[0](); await said;
  const w0 = n.peers.waits.size;
  n.node.halted = 'x';
  time.to(time.ms + 1_000); time.to(time.ms + 1_000);
  assert.deepEqual([stems(n).length, notes, seenOf(n), n.peers.waits.size], [1, [], 'stem', w0]);
  const r = await rogue(n, { from: '127.0.171.1' });
  r.send(relayed(n, tx, false)); r.send(relayed(n, tx, true)); await readAll([r]);
  assert.deepEqual([stems(n).length, notes, seenOf(n), n.faults(), r.closed], [1, [], 'stem', [], null]);
  n.node.halted = null;
  time.to(time.ms + 1_000); await begun(n, 2); n.gate[1]();
  await settled(() => waiting(n).length === 1, 'opened');
  assert.deepEqual([stems(n), notes, seenOf(n)], [[], [], 'open']);
});

test('a stem whose own check and whose copy\'s check run at once ends once, whichever has a verdict', async () => {
  for (const end of ['none then none', 'none then good', 'good then none']) {
    const w = await world(1); const { tx } = sendOf(w, w.coins[0]); const time = peerTime();
    const n = await nodeOf(w, { embargoMeanMs: 1_000, embargoMaxMs: 1_000 }, () => true, { time });
    const notes = [];
    const said = n.peers.submitTxLater(tx, (...a) => notes.push(a), n.peers.askers.of('here'), link('here'));
    await begun(n, 1); n.gate[0](); await said;
    const r = await rogue(n, { from: '127.0.171.1' });
    const w0 = n.peers.waits.size;
    time.to(time.ms + 1_000); await begun(n, 2);
    r.send(relayed(n, tx, false)); await begun(n, 3);
    if (end.startsWith('none')) n.gate[2](null); else n.gate[2]();
    await readAll([r]);
    assert.equal(stems(n).length, end.startsWith('none') ? 1 : 0, end);
    if (end.endsWith('none')) n.gate[1](null); else n.gate[1]();
    await readAll([r]);
    const opened = end.includes('good');
    assert.deepEqual([stems(n).length, waiting(n).length, notes, seenOf(n), n.did.runs, n.faults()], [opened ? 0 : 1, opened ? 1 : 0, [], opened ? 'open' : 'stem', 0, []], end);
    if (!opened) {
      assert.equal(n.peers.waits.size, w0, 'one timer');
      time.to(time.ms + 1_000); await begun(n, 4); await readAll([r]); assert.equal(n.gate.length, 4);
      n.gate[3](); await settled(() => waiting(n).length === 1, 'opened');
    }
    assert.deepEqual(notes, []);
  }
});
