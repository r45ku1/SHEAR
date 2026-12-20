// A regtest network of node processes on this machine (crypto/qr_dev/regtest_net.js; QR-DESIGN
// section 35). Every node is its own process with its own store folder, and they reach each
// other only over the real encrypted link. What is proved: blocks, a stemmed transaction and a
// stemmed share reach every node, and all end as one node (tip, height, work, state, and what
// each wallet can spend); a split heals onto the chain with the most work; a node that is
// killed (after a reorg, and in the middle of a sync) starts again from its own store as the
// same node; a new node catches up from a peer that dropped old proofs; and no process is left.
import test from 'node:test';
import assert from 'node:assert/strict';
import { rmSync, readdirSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';

import { RegtestNet } from './qr_dev/regtest_net.js';
import { decodeState } from './qr/state_codec.js';
import { PROOF_PRUNE_DEPTH } from './qr/block.js';

const here = dirname(fileURLToPath(import.meta.url));
const WORK = join(process.env.QUILL_WORK_DIR ?? here, `.qr-regtest-net-${process.pid}`);
// Every node passes stems on (0.5 is above the chance to open them), and tells what is in the
// open at once.
const net = new RegtestNet({ work: WORK, limits: { fluffMeanMs: 0 } });
const start = (name) => net.start(name, { random: 0.5 });
test.after(async () => {
  await net.teardown();
  rmSync(WORK, { recursive: true, force: true });
});

const valueOf = (note) => decodeState(Buffer.from(note, 'hex')).value;
const sum = (notes) => notes.reduce((total, n) => total + valueOf(n), 0n).toString();
const seedOf = (name) => net.nodes.get(name).seed;
// What the wallet of `owner` can spend, as each of `names` counts it from its own chain.
const spendable = (names, owner, notes) => Promise.all(names.map((n) => net.call(n, 'spendable', { notes, seed: seedOf(owner) })));
const events = (name, type) => net.call(name, 'events', { type });
// What the tests carry from one to the next.
const world = { notes: [], paid: null };

test('three node processes: blocks, a stemmed transaction and a stemmed share reach all, and all are one node', async () => {
  const [a, b, c] = [await start('a'), await start('b'), await start('c')];
  assert.equal(new Set([a.pid, b.pid, c.pid, process.pid]).size, 4);
  assert.equal(new Set([a.port, b.port, c.port]).size, 3);
  await net.connect('a', 'b');
  await net.connect('b', 'c');
  // a mines until its wallet holds two notes it can spend.
  const notes = await net.call('a', 'fund', { count: 2 });
  const first = await net.converged(['a', 'b', 'c'], 'funded chain everywhere');
  assert.ok(first.height > 16);
  assert.deepEqual(await spendable(['a', 'b', 'c'], 'a', notes), [sum(notes), sum(notes), sum(notes)]);

  // A send from a's wallet to c's: down the stem a, b, c; c, which dialled no one, opens it.
  const to = await net.call('c', 'address');
  const sent = await net.call('a', 'spend', { note: notes[0], to });
  assert.equal(sent.ok, true, sent.reason);
  await net.until(async () => (await Promise.all(['a', 'b', 'c'].map((n) => net.status(n)))).every((s) => s.mempool === 1), 'the send in every mempool');
  const stems = await Promise.all(['a', 'b', 'c'].map((n) => events(n, 'stem')));
  assert.deepEqual(stems.map((list) => list.map((e) => [e.kind, e.own, e.to])), [[['tx', true, net.nodes.get('b').key]], [['tx', false, net.nodes.get('c').key]], [['tx', false, null]]]);
  const opened = await Promise.all(['c', 'b', 'a'].map(async (n) => (await events(n, 'open'))[0]));
  assert.ok(opened.every((e) => e.ok && e.kind === 'tx'));
  assert.ok(opened[0].at <= opened[1].at && opened[1].at <= opened[2].at);
  // b mines it. The others take the block in short form and ask for nothing; then the chain
  // grows until the new notes are under an anchor.
  const before = await net.status('b');
  await net.call('b', 'mine', { count: 1 });
  await net.converged(['a', 'b', 'c'], 'the block everywhere');
  for (const n of ['a', 'c']) {
    const taken = (await events(n, 'block')).slice(-1)[0];
    assert.deepEqual([taken.ok, taken.asked], [true, 0]);
  }
  assert.equal((await net.status('a')).height, before.height + 1);
  // The new notes are on the chain and under no anchor yet: no send can use them, so they
  // count for nothing, on every node.
  assert.deepEqual(await spendable(['a', 'b', 'c'], 'a', [sent.change]), ['0', '0', '0']);
  assert.deepEqual(await spendable(['a', 'b', 'c'], 'c', [sent.paid]), ['0', '0', '0']);
  await net.call('c', 'mine', { count: 20 });
  await net.converged(['a', 'b', 'c'], 'anchored everywhere');
  // What each wallet can spend is the same on every node: a's second note and its change, and
  // the 1,000 c was paid.
  world.notes = [notes[1], sent.change];
  world.paid = sent.paid;
  assert.equal(valueOf(sent.paid), 1_000n);
  assert.equal(BigInt(sum(world.notes)), BigInt(sum(notes)) - 1_000n - 100n);
  assert.deepEqual(await spendable(['a', 'b', 'c'], 'a', world.notes), [sum(world.notes), sum(world.notes), sum(world.notes)]);
  assert.deepEqual(await spendable(['a', 'b', 'c'], 'c', [sent.paid]), ['1000', '1000', '1000']);
  // The note that was spent counts for nothing, anywhere.
  assert.deepEqual(await spendable(['a', 'b', 'c'], 'a', [notes[0]]), ['0', '0', '0']);

  // A share of a's own miner: down the stem, into every share pool; c's next block seats it,
  // and the block after commits it (SY-15 A).
  const share = await net.call('a', 'share');
  assert.equal(share.ok, true, share.reason);
  await net.until(async () => (await Promise.all(['a', 'b', 'c'].map((n) => net.status(n)))).every((s) => s.shares === 1), 'the share in every pool');
  assert.deepEqual((await events('a', 'stem')).slice(-1).map((e) => [e.kind, e.own, e.to]), [['share', true, net.nodes.get('b').key]]);
  // Seated, it is kept in every share pool until a block commits it.
  await net.call('c', 'mine', { count: 1 });
  await net.converged(['a', 'b', 'c'], 'the share seated everywhere');
  const seated = await Promise.all(['a', 'b', 'c'].map((n) => net.status(n)));
  assert.deepEqual(seated.map((s) => [s.shares, s.mempool, s.halted]), [[1, 0, null], [1, 0, null], [1, 0, null]]);
  await net.call('c', 'mine', { count: 1 });
  const end = await net.converged(['a', 'b', 'c'], 'the share committed everywhere');
  assert.deepEqual([end.shares, end.mempool, end.halted], [0, 0, null]);
  for (const n of ['a', 'b', 'c']) assert.deepEqual(await events(n, 'fault'), []);
});

test('a split: each side mines its own fork; when the split heals every node goes over to the most work; a node killed after the reorg is the same node again', async () => {
  const base = await net.converged(['a', 'b', 'c']);
  await net.cut('a', 'b');
  await net.call('a', 'mine', { count: 3 });
  await net.call('b', 'mine', { count: 5 });
  const heavy = await net.converged(['b', 'c'], 'the heavier side agrees');
  const light = await net.status('a');
  assert.deepEqual([light.height, heavy.height], [base.height + 3, base.height + 5]);
  assert.notEqual(light.tip, heavy.tip);
  assert.ok(BigInt(heavy.work) > BigInt(light.work));
  // Healed. No block is mined after: a moves by itself, to the heavier chain as it stands.
  const syncsOfB = (await events('b', 'sync')).length;
  await net.connect('a', 'b');
  const healed = await net.converged(['a', 'b', 'c'], 'healed onto one chain');
  assert.deepEqual([healed.tip, healed.height, healed.work, healed.state], [heavy.tip, heavy.height, heavy.work, heavy.state]);
  assert.deepEqual((await events('a', 'sync')).slice(-1).map((e) => [e.ok, e.mode]), [[true, 'branch']]);
  assert.equal((await events('b', 'sync')).length, syncsOfB);
  assert.equal(healed.halted, null);
  const can = await spendable(['a', 'b', 'c'], 'a', world.notes);
  assert.deepEqual(can, [sum(world.notes), sum(world.notes), sum(world.notes)]);

  // a is killed, as a crash kills: nothing is closed, its store's lock is left held by a dead
  // process. Started again on its own folder it is the node it was, before it has any peer.
  const was = net.nodes.get('a').pid;
  await net.kill('a');
  assert.deepEqual(net.nodes.get('a').exit, { code: null, signal: 'SIGKILL' });
  const again = await start('a');
  assert.notEqual(again.pid, was);
  const alone = await net.status('a');
  assert.deepEqual([alone.tip, alone.height, alone.work, alone.state, alone.storeHeight, alone.peers], [healed.tip, healed.height, healed.work, healed.state, healed.height, []]);
  assert.deepEqual(await spendable(['a'], 'a', world.notes), [sum(world.notes)]);
  // And it goes on with the others.
  await net.connect('a', 'b');
  await net.call('c', 'mine', { count: 2 });
  const on = await net.converged(['a', 'b', 'c'], 'going on together');
  assert.equal(on.height, healed.height + 2);
  for (const n of ['a', 'b', 'c']) assert.deepEqual(await events(n, 'fault'), []);
});

test('a new node killed in the middle of its sync starts again from its own store and finishes; another catches up from a peer without old proofs', async () => {
  // A chain longer than the pruning window.
  const from = await net.status('a');
  await net.call('a', 'mine', { count: PROOF_PRUNE_DEPTH + 80 - from.height });
  const long = await net.converged(['a', 'b', 'c'], 'the long chain everywhere', 300_000);
  assert.equal(long.height, PROOF_PRUNE_DEPTH + 80);

  // d starts and syncs from b. It is killed with part of the chain in its store.
  await start('d');
  await net.connect('d', 'b');
  const mid = await net.until(async () => {
    const s = await net.status('d');
    return s.storeHeight >= 64 ? s : null;
  }, 'd part of the way');
  await net.kill('d');
  assert.ok(mid.storeHeight < long.height, `killed at ${mid.storeHeight} of ${long.height}`);
  await start('d');
  const back = await net.status('d');
  assert.ok(back.height >= mid.storeHeight && back.height < long.height, `back at ${back.height}`);
  assert.deepEqual([back.storeHeight, back.halted, back.peers], [back.height, null, []]);
  await net.connect('d', 'b');
  const done = await net.converged(['a', 'b', 'c', 'd'], 'd caught up', 300_000);
  assert.deepEqual([done.tip, done.state], [long.tip, long.state]);

  // b has dropped the proofs of its old blocks by itself, as every node does (C-1194): asked
  // to, it finds none left. e, new, has only b to ask.
  assert.equal((await net.status('b')).prunedTo, 80);
  const dropped = await net.call('b', 'prune');
  assert.equal(dropped, 0);
  await start('e');
  await net.connect('e', 'b');
  const joined = await net.converged(['a', 'b', 'e'], 'e caught up from the pruned peer', 300_000);
  assert.deepEqual([joined.tip, joined.height, joined.state], [long.tip, long.height, long.state]);
  assert.deepEqual([(await net.status('e')).prunedTo, (await net.status('b')).prunedTo, (await net.status('a')).prunedTo], [80, 80, 80]);
  assert.deepEqual((await events('e', 'sync')).map((e) => [e.ok, e.mode, e.height]), [[true, 'extend', long.height]]);
  // What the wallets can spend is the same on the node that never saw the old proofs.
  const names = ['a', 'b', 'c', 'd', 'e'];
  assert.deepEqual(await spendable(names, 'a', world.notes), names.map(() => sum(world.notes)));
  assert.deepEqual(await spendable(names, 'c', [world.paid]), names.map(() => '1000'));
  // And it is a node like the others: a block it mines is taken by all.
  await net.call('e', 'mine', { count: 1 });
  const end = await net.converged(names, 'the new node mined', 120_000);
  assert.equal(end.height, long.height + 1);
  for (const n of names) assert.deepEqual(await events(n, 'fault'), []);
});

test('every node process is ended by its recorded PID, and none is left', async () => {
  const pids = [...net.started];
  // a, b and c at the start, a again, d twice, e: seven processes in all.
  assert.equal(new Set(pids).size, 7);
  assert.equal(readdirSync(join(WORK, 'pids')).length, 7);
  assert.deepEqual(await net.teardown(), []);
  assert.deepEqual(net.strays(), []);
  assert.deepEqual(readdirSync(join(WORK, 'pids')), []);
  for (const pid of pids) assert.throws(() => process.kill(pid, 0), { code: 'ESRCH' });
  // Each node kept its own store folder inside the work folder, and nowhere else.
  assert.deepEqual(readdirSync(WORK).sort(), ['node-a', 'node-b', 'node-c', 'node-d', 'node-e', 'pids']);
});
