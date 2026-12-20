// The node's store on disk and its restart (owner ruling C-845, item 5a): headers, bodies,
// pruned bodies and the whole state of ledger, share DAG and payout are written to a folder,
// and a node opened on that folder is exactly the node that wrote it. Every check is against a
// second node that keeps everything in memory and takes the same blocks.
import test from 'node:test';
import assert from 'node:assert/strict';
import { rmSync, readdirSync, readFileSync, writeFileSync, existsSync, statSync, renameSync, mkdirSync } from 'node:fs';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { spawn } from 'node:child_process';
import { dirname, join } from 'node:path';
import { RHO_PER_SHE } from './qr/params.js';
import { PROOF_PRUNE_DEPTH, pruneProofs, blockBody, blockTxs } from './qr/block.js';
import { POOL_FEE_RATES_BPS, shareFloorTier } from './qr/share_dag.js';
import * as stores from './qr/store.js';
import { encodeState, decodeState, seal, sealed } from './qr/state_codec.js';
import {
  referenceVerifyClaim, devShareHash,
  walletKeys, devNode, honestNodeMiner, settleNode, honestDagShare, honestQClaim, honestQTx, honestQLockTx, honestLockStates, honestQReserve, referenceProofWire, referenceProofFromWire,
} from './qr/dev_kit.js';

const SHE = RHO_PER_SHE;
const here = dirname(fileURLToPath(import.meta.url));
// This file's own folder, never a system temp folder; removed at the end.
const WORK = join(process.env.QUILL_WORK_DIR ?? here, `.qr-store-unit-${process.pid}`);
test.after(() => rmSync(WORK, { recursive: true, force: true }));
const files = (dir) => (existsSync(dir) ? readdirSync(dir).sort() : []);
// The same, with the one lock file a held or closed folder has under the name 'lock'.
const LOCK = /^lock\.\d{12}$/;
const named = (dir) => files(dir).map((f) => (LOCK.test(f) ? 'lock' : f));
const lockOf = (dir) => join(dir, files(dir).filter((f) => LOCK.test(f)).at(-1));

// Two nodes that take the same blocks: one keeps its chain in a folder, one in memory. The
// miner builds on the disk node; restart() opens a new node on the same folder.
function pair(name, storeOpts = {}) {
  const dir = join(WORK, name);
  // A node that is opened anew starts with its clock where the chain has come to.
  const open = (opts, clock) => devNode({ store: new stores.DiskStore({ dir, ...opts }), ...(clock ? { clock } : {}) });
  const mem = devNode();
  let disk = open(storeOpts);
  const alice = walletKeys();
  const miner = honestNodeMiner({ node: disk.node, keys: alice, clock: disk.clock });
  const s = { dir, mem, alice, bob: walletKeys(), pool: walletKeys(), miner };
  Object.defineProperty(s, 'node', { get: () => disk.node });
  s.mine = (o) => {
    const made = miner.mine(o);
    mem.clock.ms = disk.clock.ms;
    const r = mem.node.acceptBlock(made.block);
    assert.equal(r.ok, true, r.reason);
    return made;
  };
  // R163: a block names the transactions its child holds, so what is sent now is named by the
  // next block and held by the one after it (both taken by the memory node too).
  s.send = (...txs) => {
    for (const tx of txs) assert.deepEqual(disk.node.submitTx(tx), { ok: true });
    const named = s.mine({ limit: disk.node.ledger.blockBytesLimit() });
    assert.equal(named.next.length, txs.length);
    const mined = s.mine();
    assert.equal(mined.txs.length, txs.length);
    s.settle();
    return { r: mined.r, at: txs.map((tx) => miner.placed(mined, tx)) };
  };
  // Mine until the newest anchor holds what the trees hold now.
  s.settle = () => settleNode(disk.node, () => s.mine());
  s.restart = (opts = storeOpts) => {
    disk = open(opts, { ms: mem.clock.ms });
    miner.node = disk.node;
    miner.clock = disk.clock;
    return disk.node;
  };
  // The disk node is the memory node: the same state byte for byte, the same blocks.
  s.same = (from = 1) => {
    const a = disk.node;
    const b = mem.node;
    assert.equal(a.height, b.height);
    assert.deepEqual(a.tip, b.tip);
    assert.deepEqual(a.ledger.state(), b.ledger.state());
    assert.ok(encodeState(a.dumpState()).equals(encodeState(b.dumpState())), 'the whole state is the same');
    // Not only what a dump names: every value the three hold, and what the ledger's own
    // record of rates, epoch starts and ballot results answers.
    const held = (o) => Object.fromEntries(Object.entries(o).filter(([k, v]) => typeof v !== 'function' && !['ledger', 'dag', 'reserve'].includes(k)));
    for (const part of ['ledger', 'dag', 'payout']) assert.deepEqual(held(a[part]), held(b[part]), part);
    for (let epoch = 0; epoch <= a.ledger.nextEpoch(); epoch++) {
      assert.deepEqual([a.ledger.rateOf(epoch), a.ledger.ballotResult(epoch)], [b.ledger.rateOf(epoch), b.ledger.ballotResult(epoch)], `epoch ${epoch}`);
    }
    assert.deepEqual(a.ledger.reserveEpoch(), b.ledger.reserveEpoch());
    for (let h = from; h <= a.height; h++) assert.deepEqual(a.block(h), b.block(h), `block ${h}`);
  };
  // Mine with bob's shares riding, some through a pool, until alice holds n final shares. (R163,
  // SY-15 A: each share is seated by the block mined after it and committed by the next.)
  s.earn = (n) => {
    for (let i = 0; miner.credits.length < n; i++) {
      const template = disk.node.height > 0 ? { ...disk.node.block(disk.node.height).template } : null;
      const seats = template && i % 2 === 0 ? [honestDagShare({ dag: disk.node.dag, keys: s.bob, tier: i % 5, template, ...(i % 6 === 0 ? { feeBps: POOL_FEE_RATES_BPS[i % 4], poolKeys: s.pool } : {}) })] : [];
      s.mine({ seats });
    }
    s.settle();
    return miner.credits.splice(0, n);
  };
  return s;
}

test('the state codec reads back what it wrote, and refuses a file that was cut or changed', () => {
  const value = { a: 1n << 80n, b: Buffer.from('00ff', 'hex'), c: new Map([['k', new Set([1, 2n])]]), d: [null, true, 'x', { e: [] }], f: -0.5 };
  const back = decodeState(encodeState(value));
  assert.deepEqual(back, value);
  assert.notEqual(back.b, value.b);
  assert.throws(() => encodeState({ f: () => 1 }), /qr_state_type/);
  assert.throws(() => encodeState({ n: NaN }), /qr_state_number/);
  assert.throws(() => encodeState({ list: [1, , 3] }), /qr_state_gap/);
  const bytes = seal('state', value);
  assert.deepEqual(sealed('state', bytes), value);
  assert.throws(() => sealed('block', bytes), /qr_state_seal/);
  assert.throws(() => sealed('state', bytes.subarray(0, bytes.length - 1)), /qr_state_seal/);
  const changed = Buffer.from(bytes);
  changed[changed.length - 3] ^= 1;
  assert.throws(() => sealed('state', changed), /qr_state_seal/);
  assert.throws(() => sealed('state', Buffer.from('no line end')), /qr_state_seal/);
});

test('a node opened on its folder is exactly the node that wrote it, and goes on as that node', () => {
  // A snapshot with every block here, so each restart is from the very state it stopped in.
  const s = pair('whole', { snapshotEvery: 1 });
  // Shares, three claims, a spend, a Reserve lock, a stake claim, a vote and a withdrawal:
  // every kind of state a ledger holds.
  const credits = s.earn(24);
  const coinOf = (note, addressIndex, index) => ({ keys: s.alice, note: { ...note, d: s.alice.address(addressIndex).d }, index });
  const claims = [0, 1, 2].map((i) => honestQClaim({ ledger: s.node.ledger, shares: credits.slice(8 * i, 8 * i + 8), addr: s.alice.address(0).addr, fee: 10n }));
  const claimed = s.send(...claims.map((c) => c.tx));
  const coins = claims.map((c, i) => coinOf(c.note, 0, claimed.at[i].positions[0]));
  const pay = honestQTx({ ledger: s.node.ledger, inputs: [coins[0]], fee: 100n, outputs: [{ addr: s.bob.address(1).addr, value: 2n * SHE }, { addr: s.alice.address(2).addr, value: coins[0].note.value - 2n * SHE - 100n }] });
  const paid = s.send(pay.tx);
  const change = coinOf(pay.notes[1], 2, paid.at[0].positions[1]);
  const owner = s.alice.address(5);
  const lockTx = honestQLockTx({ ledger: s.node.ledger, inputs: [coins[1]], locks: 1, unit: 0, owner: owner.addr, changeAddr: s.alice.address(6).addr, fee: 100n });
  const locked = s.send(lockTx.tx);
  const [first] = honestLockStates({ built: lockTx, positions: locked.at[0].lockPositions, terms: locked.r.lockTerms, keys: s.alice, d: owner.d });
  s.same();
  assert.deepEqual(s.node.ledger.liveByUnit, [1n, 0n]);
  const height = s.node.height;

  // Stop and open again: nothing is replayed, nothing differs.
  const again = s.restart();
  assert.equal(again.height, height);
  assert.equal(again.replayed, 0);
  s.same();
  for (let h = 1; h <= height; h++) {
    const { body } = again.block(h);
    assert.deepEqual(again.checkBody(h, body), { ok: true, proofs: true, delivery: true });
    // A stored body gives its transactions back, and they give the same body.
    assert.deepEqual(blockBody(blockTxs(body, referenceProofFromWire), referenceProofWire), body);
  }
  assert.throws(() => blockTxs(pruneProofs(again.block(height).body)), /qr_body_pruned/);
  assert.equal(again.mempool.size, 0);

  // It goes on as the same node, opened anew before every step. The stake claim spends the
  // lock's leaf and mints its locked return; the memory node takes every block.
  while ((s.node.ledger.lastEndedPeriod(0) ?? -1n) < first.lock.next) s.mine();
  s.restart();
  const stake = honestQReserve({ ledger: s.node.ledger, mode: 'claim', lock: first, addr: s.alice.address(7).addr, fee: 100n });
  const staked = s.send(stake.tx);
  assert.equal(s.node.ledger.reserveMinted, stake.mint);
  assert.equal(s.node.ledger.lockSpent.size, 1);
  s.same();
  // Epoch 0 ends and waits; the node is opened anew while it waits; a deposit starts epoch 1.
  while (!s.node.ledger.reserveEpoch().waiting) s.mine();
  assert.equal(s.restart().ledger.reserveEpoch().waiting, true);
  const opener = honestQLockTx({ ledger: s.node.ledger, inputs: [coins[2]], locks: 1, unit: 1, owner: owner.addr, changeAddr: s.alice.address(6).addr, fee: 100n });
  const opened = s.send(opener.tx);
  const [second] = honestLockStates({ built: opener, positions: opened.at[0].lockPositions, terms: opened.r.lockTerms, keys: s.alice, d: owner.d });
  assert.deepEqual(s.restart().ledger.reserveEpoch(), s.mem.node.ledger.reserveEpoch());
  assert.equal(s.node.ledger.reserveEpoch().epoch, 1);
  // A vote stands in the open ballot across a restart: the lock that opened the epoch casts it.
  // The first lock, which has not voted, is withdrawn after it (a lock that has voted stays
  // until its ballot has closed; C-1223 P2).
  const vote = honestQReserve({ ledger: s.node.ledger, mode: 'vote', lock: second, choice: 'up', input: change, addr: s.alice.address(8).addr, fee: 100n });
  const voted = s.send(vote.tx);
  // The lock live when epoch 0's cutoff began, and the one that opened epoch 1 (1 + 1).
  // Three votes can be cast: one of the lock of pi SHE, two of the lock of 5.17 SHE (C-1125).
  assert.deepEqual(s.restart().ledger.ballotCount(), { epoch: 1, live: 3n, up: 1, hold: 0, down: 0 });
  s.same();
  const out = honestQReserve({ ledger: s.node.ledger, mode: 'withdraw', lock: { ...stake.next, index: staked.at[0].lockPositions[0] }, addr: s.alice.address(9).addr, fee: 100n });
  const withdrawn = s.send(out.tx);
  assert.deepEqual(s.restart().ledger.liveByUnit, [0n, 1n]);
  const back = coinOf(out.note, 9, withdrawn.at[0].positions[0]);
  const pay2 = honestQTx({ ledger: s.node.ledger, inputs: [back], fee: 100n, outputs: [{ addr: s.bob.address(2).addr, value: SHE }, { addr: s.alice.address(3).addr, value: back.note.value - SHE - 100n }] });
  const paid2 = s.send(pay2.tx);
  s.earn(4);
  s.same();
  // What was paid is what was credited and what still waits, on the node that came back.
  assert.equal(s.node.ledger.credited + [...s.node.payout.pending.values()].reduce((a, b) => a + b, 0n), s.node.payout.paid);
  // And once more, twice in a row.
  s.restart();
  s.restart();
  s.same();
  // A vote cast in epoch 1's cutoff stands in epoch 2's ballot across a restart, and that ballot
  // is the open one once epoch 1 ends (whitepaper 3.3.3 section 10; C-1014, C-1017).
  const { start } = s.node.ledger.reserveEpoch();
  while (s.node.height - start <= s.node.ledger.reserve.voteBlocks) s.mine();
  const late = honestQReserve({ ledger: s.node.ledger, mode: 'vote', lock: { ...vote.next, index: voted.at[0].lockPositions[0] }, choice: 'down', input: coinOf(pay2.notes[1], 3, paid2.at[0].positions[1]), addr: s.alice.address(8).addr, fee: 100n });
  assert.equal(late.tx.num, 3n, 'cast in epoch 1\'s cutoff: counts for epoch 2, takes effect in 3');
  s.send(late.tx);
  // Epoch 2's ballot: the one lock live when the cutoff began (the deposit that opened epoch 1),
  // of 5.17 SHE, so two votes.
  assert.deepEqual(s.restart().ledger.nextBallotCount(), { epoch: 2, live: 2n, up: 0, hold: 0, down: 1 });
  assert.deepEqual(s.node.ledger.ballotCount(), { epoch: 1, live: 3n, up: 1, hold: 0, down: 0 }, 'not in epoch 1\'s');
  s.same();
  while (!s.node.ledger.reserveEpoch().waiting) s.mine();
  assert.equal(s.restart().ledger.ballotResult(1), 'up');
  assert.deepEqual(s.node.ledger.ballotCount(), { epoch: 2, live: 2n, up: 0, hold: 0, down: 1 });
  assert.equal(s.node.ledger.nextBallotCount(), null);
  s.same();
  // The folder holds a head and a body for every block, and no half-written file.
  const blocks = files(join(s.dir, 'blocks'));
  assert.equal(blocks.filter((f) => f.endsWith('.head')).length, s.node.height);
  assert.equal(blocks.filter((f) => f.endsWith('.body')).length, s.node.height);
  for (const part of ['blocks', 'state']) assert.deepEqual(files(join(s.dir, part)).filter((f) => !/^\d{9}\.(head|body|state)$/.test(f)), []);
});

test('a node that stopped between a block and its next snapshot replays the blocks above its newest snapshot', () => {
  const s = pair('replay', { snapshotEvery: 5 });
  s.earn(6);
  while (s.node.height % 5 !== 3) s.mine();
  const height = s.node.height;
  const states = () => files(join(s.dir, 'state')).map((f) => Number(f.slice(0, 9)));
  assert.deepEqual(states().filter((h) => h % 5 !== 0), []);
  assert.equal(Math.max(...states()), height - 3);
  // Three blocks stand above the newest snapshot: they are checked and applied again.
  let again = s.restart();
  assert.equal(again.replayed, 3);
  s.same();

  // The newest snapshot is lost: the one before it serves, with five more blocks to replay.
  rmSync(join(s.dir, 'state', `${String(height - 3).padStart(9, '0')}.state`));
  again = s.restart();
  assert.equal(again.replayed, 8);
  s.same();
  // The replay wrote that snapshot again. One that does not read back is passed over the same
  // way, and written again in its turn.
  const newest = join(s.dir, 'state', `${String(height - 3).padStart(9, '0')}.state`);
  const bytes = readFileSync(newest);
  bytes[bytes.length - 2] ^= 1;
  writeFileSync(newest, bytes);
  again = s.restart();
  assert.equal(again.replayed, 8);
  s.same();
  assert.equal(s.restart().replayed, 3);

  // A block whose file does not read back ends the chain before it: the node comes up one
  // block lower, as it stood there, and takes that block again.
  const before = encodeState(s.mem.node.dumpState());
  const made = s.mine();
  const top = s.node.height;
  const body = join(s.dir, 'blocks', `${String(top).padStart(9, '0')}.body`);
  writeFileSync(body, readFileSync(body).subarray(0, 40));
  again = s.restart();
  assert.equal(again.height, top - 1);
  assert.ok(encodeState(again.dumpState()).equals(before));
  assert.equal(existsSync(body), false);
  assert.equal(again.acceptBlock(made.block).ok, true);
  s.same();

  // A node whose clock is behind its own stored blocks does not open, and gives up no block
  // for it: with the clock right it is the same node again.
  assert.throws(() => devNode({ store: new stores.DiskStore({ dir: s.dir, snapshotEvery: 5 }) }), /qr_node_clock/);
  assert.equal(s.restart().height, top);
  assert.ok(s.node.replayed > 0);
  s.same();
});

test('a body whose proofs were dropped stays so on disk, and a store belongs to one chain', () => {
  const s = pair('pruned', { snapshotEvery: 200 });
  const [credit] = s.earn(1);
  const claim = honestQClaim({ ledger: s.node.ledger, shares: [credit], addr: s.alice.address(0).addr, fee: 10n });
  s.send(claim.tx);
  const claimHeight = s.node.height;
  let at = 0;
  for (let h = 1; h <= s.node.height; h++) if (s.node.block(h).body.items.length === 1) at = h;
  assert.ok(at > 0 && at <= claimHeight);
  const whole = s.node.block(at).body;
  while (s.node.height < at + PROOF_PRUNE_DEPTH) s.mine();
  // Both nodes pruned it by themselves when it came to lie 1,000 below the tip (C-1194).
  assert.equal(s.node.store.prunedTo(), at);
  assert.equal(s.mem.node.store.prunedTo(), at);
  s.same(at);
  assert.deepEqual(s.node.block(at).body, pruneProofs(whole));

  const again = s.restart();
  assert.equal(again.height, s.mem.node.height);
  s.same(at);
  assert.equal(again.block(at).body.items[0].proof, undefined);
  assert.deepEqual(again.block(at).body.proofRoot, pruneProofs(whole).proofRoot);
  assert.deepEqual(again.checkBody(at, again.block(at).body), { ok: true, proofs: false, delivery: true });
  assert.equal(again.block(again.height).body.proofRoot, undefined);
  assert.equal(again.pruneProofs(), 0);
  // The pruned body on disk is smaller than the whole one was.
  assert.ok(statSync(join(s.dir, 'blocks', `${String(at).padStart(9, '0')}.body`)).size < encodeState(whole).length);

  // The folder is this chain's: a node of another genesis does not open it.
  assert.throws(() => devNode({ genesisTimeMs: 1_800_000_000_001n, store: new stores.DiskStore({ dir: s.dir }) }), /qr_store_chain/);
  // A node without a folder keeps its chain in memory and writes nothing.
  assert.equal(typeof stores.MemoryStore, 'function');
});

test('a staged chain takes the store whole or not at all, whenever the node stops', () => {
  // Two chains of one genesis, each in its own folder: five blocks, and eight with a snapshot.
  const chainOf = (name, blocks) => {
    const s = pair(name, { snapshotEvery: 4 });
    while (s.node.height < blocks) s.mine();
    return s;
  };
  const old = chainOf('swap-old', 5);
  const other = chainOf('swap-new', 8);
  const fresh = () => new stores.DiskStore({ dir: old.dir, snapshotEvery: 4 });
  const opened = () => {
    const store = fresh();
    store.open(old.node.store.chain);
    return store;
  };
  const stageOther = (store) => {
    const next = store.stage();
    for (let h = 1; h <= 8; h++) next.putBlock(h, other.node.store.head(h), other.node.store.body(h));
    for (const h of other.node.store.states()) next.putState(h, other.node.store.state(h));
    next.setPrunedTo(2);
    return next;
  };
  const isOld = (store) => {
    assert.equal(store.height(), 5);
    assert.deepEqual(store.head(5), old.mem.node.store.head(5));
    assert.equal(existsSync(join(old.dir, 'next')), false);
  };
  const isOther = (store) => {
    assert.equal(store.height(), 8);
    for (let h = 1; h <= 8; h++) assert.deepEqual([store.head(h), store.body(h)], [other.mem.node.store.head(h), other.mem.node.store.body(h)]);
    assert.deepEqual(store.states(), other.node.store.states());
    assert.equal(store.prunedTo(), 2);
    assert.deepEqual(named(old.dir), ['blocks', 'chain', 'lock', 'pruned', 'state']);
  };

  // Staged and not put in place: the store is untouched, and what was staged is gone when
  // the folder is opened again, or when the stage is given up.
  let store = opened();
  stageOther(store);
  isOld(opened());
  store = opened();
  stageOther(store);
  assert.equal(store.height(), 5);
  store.unstage();
  isOld(store);

  // Stopped right after the move began, or half way through it: whoever opens the folder
  // next finishes it.
  const mark = () => writeFileSync(join(old.dir, 'adopt'), seal('adopt', { top: 8 }));
  stageOther(opened());
  mark();
  isOther(opened());
  // (Back to the old chain's blocks for the next case: the other chain's are in place now.)
  const again = opened();
  const back = again.stage();
  for (let h = 1; h <= 5; h++) back.putBlock(h, old.mem.node.store.head(h), old.mem.node.store.body(h));
  again.adopt(back);
  assert.equal(again.height(), 5);
  assert.deepEqual(again.head(5), old.mem.node.store.head(5));
  assert.deepEqual(named(old.dir), ['blocks', 'chain', 'lock', 'pruned', 'state']);

  stageOther(opened());
  mark();
  rmSync(join(old.dir, 'blocks'), { recursive: true });
  renameSync(join(old.dir, 'next', 'blocks'), join(old.dir, 'blocks'));
  isOther(opened());

  // The store in memory does the same.
  const mem = new stores.MemoryStore();
  mem.open(old.node.store.chain);
  mem.putBlock(1, old.mem.node.store.head(1), old.mem.node.store.body(1));
  const memNext = mem.stage();
  for (let h = 1; h <= 8; h++) memNext.putBlock(h, other.mem.node.store.head(h), other.mem.node.store.body(h));
  assert.equal(mem.height(), 1);
  mem.adopt(memNext);
  assert.equal(mem.height(), 8);
  assert.deepEqual(mem.head(8), other.mem.node.store.head(8));
});

test('a node that cannot check its stored chain when it opens gives up none of it', () => {
  const s = pair('retry', { snapshotEvery: 500 });
  const [credit] = s.earn(1);
  s.send(honestQClaim({ ledger: s.node.ledger, shares: [credit], addr: s.alice.address(0).addr, fee: 10n }).tx);
  const top = s.node.height;
  const blocks = files(join(s.dir, 'blocks'));
  // The claim verifier gives no verdict (its process could not run): the node does not open,
  // and every stored block is still there.
  const down = () => ({ ok: false, reason: 'verifier_error' });
  const open = (verifyClaim) => devNode({ store: new stores.DiskStore({ dir: s.dir, snapshotEvery: 500 }), clock: { ms: s.mem.clock.ms }, verifiers: { verifyClaim } }).node;
  assert.throws(() => open(down), /^Error: qr_node_retry:claim_proof:verifier_error$/);
  assert.deepEqual(files(join(s.dir, 'blocks')), blocks);
  // With the verifier back it is the same node.
  const again = open(referenceVerifyClaim);
  assert.equal(again.height, top);
  assert.ok(encodeState(again.dumpState()).equals(encodeState(s.mem.node.dumpState())));
  // A verifier that refuses the stored proof is a verdict: the chain ends before that block.
  const cut = open(() => ({ ok: false, reason: 'refused' }));
  assert.ok(cut.height < top);
  assert.equal(files(join(s.dir, 'blocks')).length, 2 * cut.height);
});

test('the store on disk: one snapshot in 64 by default, private files, one writer, and a snapshot is held to its block', () => {
  // C-847 item 5. By default a node writes its whole state once in 64 blocks, not every block.
  assert.deepEqual([new stores.MemoryStore().snapshotEvery, new stores.DiskStore({ dir: join(WORK, 'none') }).snapshotEvery], [64, 64]);
  const s = pair('hard', { snapshotEvery: 4 });
  while (s.node.height < 9) s.mine();
  assert.deepEqual(files(join(s.dir, 'state')), ['000000004.state', '000000008.state']);

  // The folder and everything in it is the node's alone, and nothing half written is left.
  if (process.platform !== 'win32') {
    const all = [s.dir, join(s.dir, 'blocks'), join(s.dir, 'state')];
    for (const d of all) assert.equal(statSync(d).mode & 0o777, 0o700, d);
    for (const d of all) for (const f of readdirSync(d)) if (statSync(join(d, f)).isFile()) assert.equal(statSync(join(d, f)).mode & 0o777, 0o600, f);
    // A folder that others can enter is not taken.
    const open = join(WORK, 'open-to-all');
    mkdirSync(open, { recursive: true, mode: 0o755 });
    assert.throws(() => new stores.DiskStore({ dir: open }).open(s.node.store.chain), /qr_store_private/);
  }
  assert.deepEqual(named(s.dir), ['blocks', 'chain', 'lock', 'state']);
  assert.equal(files(join(s.dir, 'blocks')).some((f) => !/^\d{9}\.(head|body)$/.test(f)), false);

  // One writer. A second store opened on the folder by this process takes it over, and the
  // first can write no more; a folder held by another live process is not opened; one left
  // by a process that is gone is.
  const first = s.node.store;
  const second = new stores.DiskStore({ dir: s.dir, snapshotEvery: 4 });
  second.open(first.chain);
  assert.equal(second.height(), 9);
  assert.throws(() => first.setPrunedTo(0), /qr_store_lock/);
  assert.throws(() => first.putState(9, {}), /qr_store_lock/);
  assert.throws(() => first.dropFrom(9), /qr_store_lock/);
  assert.equal(second.height(), 9);
  // The newest store's file is the folder's one lock file, and names this process.
  assert.deepEqual(named(s.dir), ['blocks', 'chain', 'lock', 'state']);
  assert.deepEqual(stores.holder(s.dir), { pid: process.pid });
  const lock = lockOf(s.dir);
  // Held by another live process (this one's parent stands in for it): not opened.
  writeFileSync(lock, stores.lockRecord(process.ppid, 'another'));
  assert.deepEqual(stores.holder(s.dir), { pid: process.ppid });
  assert.throws(() => new stores.DiskStore({ dir: s.dir }).open(first.chain), /qr_store_locked/);
  assert.equal(lockOf(s.dir), lock);
  if (process.platform === 'linux') {
    // The holder is gone and its process id is in use again by a process that started at
    // another time, or the machine has started anew since: no one holds the folder.
    const [pid, start, boot, token] = stores.lockRecord(process.ppid, 'another').split('\n');
    assert.ok(/^\d+$/.test(start) && boot.length > 0);
    writeFileSync(lock, [pid, String(BigInt(start) + 1n), boot, token, ''].join('\n'));
    assert.equal(stores.holder(s.dir), null);
    writeFileSync(lock, [pid, start, `${boot}x`, token, ''].join('\n'));
    assert.equal(stores.holder(s.dir), null);
  }
  let gone = 4_000_000;
  const alive = (pid) => {
    try {
      process.kill(pid, 0);
      return true;
    } catch (e) {
      return e.code === 'EPERM';
    }
  };
  while (alive(gone)) gone -= 1;
  // Left by a process that is gone, or holding a record that does not read: opened.
  for (const left of [`${gone}\n\n\n${'ab'.repeat(8)}\n`, 'not a record', '']) {
    writeFileSync(lockOf(s.dir), left);
    assert.equal(stores.holder(s.dir), null);
    const next = new stores.DiskStore({ dir: s.dir, snapshotEvery: 4 });
    next.open(first.chain);
    assert.equal(next.height(), 9);
    assert.deepEqual(stores.holder(s.dir), { pid: process.pid });
  }
  const third = new stores.DiskStore({ dir: s.dir, snapshotEvery: 4 });
  third.open(first.chain);
  // A store that is closed gives the folder up, and one lock file is all there is.
  third.close();
  assert.equal(stores.holder(s.dir), null);
  assert.deepEqual(named(s.dir), ['blocks', 'chain', 'lock', 'state']);
  assert.throws(() => third.setPrunedTo(0), /qr_store_lock/);

  // A snapshot is held to its block: one whose state is not what the block's header commits
  // to (here one nullifier more) is passed over and removed, and the node comes back from the
  // one before it.
  const store = new stores.DiskStore({ dir: s.dir, snapshotEvery: 4 });
  store.open(first.chain);
  const snap = store.state(8);
  snap.state.ledger.spent.add('ab'.repeat(48));
  store.putState(8, snap);
  store.close();
  const again = s.restart({ snapshotEvery: 4 });
  assert.equal(again.height, 9);
  assert.equal(again.replayed, 5);
  s.same();
  assert.deepEqual(sealed('state', readFileSync(join(s.dir, 'state', '000000008.state'))).state.ledger.spent.has('ab'.repeat(48)), false);
  // The same for a snapshot whose share DAG root is not the block's.
  const other = new stores.DiskStore({ dir: s.dir, snapshotEvery: 4 });
  other.open(first.chain);
  const snap2 = other.state(8);
  snap2.state.dag.root = Buffer.alloc(48, 7);
  other.putState(8, snap2);
  other.close();
  assert.equal(s.restart({ snapshotEvery: 4 }).replayed, 5);
  s.same();
  // And for one that names another amount of work than its block's (C-848 item 2): no block
  // above it is given up for that.
  s.node.close();
  const third2 = new stores.DiskStore({ dir: s.dir, snapshotEvery: 4 });
  third2.open(first.chain);
  const snap3 = third2.state(8);
  snap3.work += 1n;
  third2.putState(8, snap3);
  third2.close();
  const back = s.restart({ snapshotEvery: 4 });
  assert.deepEqual([back.height, back.replayed], [9, 5]);
  s.same();
});

test('a node that cannot read its folder, or make a hash, when it opens gives up no stored block and leaves the folder free', () => {
  // C-848 item 2. A store whose disk fails for a moment, and a proof of work that cannot be
  // made for a moment.
  const s = pair('io', { snapshotEvery: 500 });
  while (s.node.height < 6) s.mine();
  s.node.close();
  const blocks = files(join(s.dir, 'blocks'));
  const fault = { body: null, state: null, hash: false };
  const failing = (code) => Object.assign(new Error(`${code}: the disk said no`), { code });
  class Faulty extends stores.DiskStore {
    body(height) {
      if (fault.body && height === 4) throw failing(fault.body);
      return super.body(height);
    }

    state(height) {
      if (fault.state) throw failing(fault.state);
      return super.state(height);
    }
  }
  const shareHash = (header) => {
    if (fault.hash) throw new Error('no hash');
    return devShareHash(header);
  };
  const open = (opts = { snapshotEvery: 500 }) => devNode({ store: new Faulty({ dir: s.dir, ...opts }), clock: { ms: s.mem.clock.ms }, shareHash }).node;
  const untouched = () => {
    assert.deepEqual(files(join(s.dir, 'blocks')), blocks);
    // The node that did not open holds nothing: the folder can be opened at once.
    assert.equal(stores.holder(s.dir), null);
  };
  for (const code of ['EIO', 'EMFILE', 'EBUSY', 'EACCES']) {
    fault.body = code;
    assert.throws(() => open(), new RegExp(`^Error: qr_node_retry:${code}$`));
    untouched();
  }
  fault.body = null;
  fault.hash = true;
  assert.throws(() => open(), /^Error: qr_node_retry:pow_error$/);
  untouched();
  fault.hash = false;
  // With the disk and the hash back it is the same node, every block there.
  const again = open();
  assert.equal(again.height, 6);
  assert.ok(encodeState(again.dumpState()).equals(encodeState(s.mem.node.dumpState())));
  again.close();

  // A snapshot that cannot be read for a moment is not removed either.
  const snaps = open({ snapshotEvery: 2 });
  assert.equal(snaps.replayed, 6);
  snaps.close();
  const states = files(join(s.dir, 'state'));
  assert.ok(states.length >= 1);
  fault.state = 'EIO';
  assert.throws(() => open({ snapshotEvery: 2 }), /^Error: qr_node_retry:EIO$/);
  assert.deepEqual(files(join(s.dir, 'state')), states);
  untouched();
  fault.state = null;
  assert.equal(open({ snapshotEvery: 2 }).replayed, 0);
});

test('one writer among processes: of many that take a folder at the same moment one holds it, also when a dead holder is in the way', async () => {
  // C-848 item 3. Each process waits for the same moment, opens a store on the folder, says
  // whether it holds it, and holds it for a while.
  const dir = join(WORK, 'race');
  const s = pair('race-seed', { snapshotEvery: 4 });
  const chain = encodeState(s.node.store.chain).toString('hex');
  mkdirSync(WORK, { recursive: true });
  const script = join(WORK, 'taker.mjs');
  writeFileSync(script, `
    import { DiskStore } from ${JSON.stringify(pathToFileURL(join(here, 'qr', 'store.js')).href)};
    import { decodeState } from ${JSON.stringify(pathToFileURL(join(here, 'qr', 'state_codec.js')).href)};
    const [dir, chain, at, hold] = process.argv.slice(2);
    while (Date.now() < Number(at)) {}
    const store = new DiskStore({ dir });
    try {
      store.open(decodeState(Buffer.from(chain, 'hex')));
      store.setPrunedTo(0);
      process.stdout.write('HELD\\n');
      setTimeout(() => { if (hold === 'close') store.close(); process.exit(0); }, hold === 'die' ? 60_000 : 1500);
    } catch (e) {
      process.stdout.write(e.message + '\\n');
      process.exit(0);
    }
  `);
  const started = [];
  const take = (at, hold) => new Promise((done) => {
    const child = spawn(process.execPath, [script, dir, chain, String(at), hold], { stdio: ['ignore', 'pipe', 'inherit'] });
    let out = '';
    let said = null;
    const first = new Promise((told) => { said = told; });
    child.stdout.on('data', (d) => {
      out += d;
      if (out.includes('\n')) said(out.trim());
    });
    child.on('exit', () => {
      said(out.trim());
      done(out.trim());
    });
    take.children.push({ child, first });
    started.push(child);
  });
  take.children = [];
  const round = async (hold) => {
    take.children = [];
    const at = Date.now() + 1200;
    const all = Promise.all(Array.from({ length: 8 }, () => take(at, hold)));
    const said = await Promise.all(take.children.map((c) => c.first));
    return { said, all, children: take.children };
  };
  const tally = (said) => [said.filter((x) => x === 'HELD').length, said.filter((x) => x === 'qr_store_locked').length];

  try {
    await rounds();
  } finally {
    // Whatever the outcome, no process of this test is left.
    for (const child of started) if (child.exitCode === null && child.signalCode === null) child.kill('SIGKILL');
  }
  async function rounds() {
    for (let i = 0; i < 4; i++) await threeRounds(i);
  }
  async function threeRounds(i) {
    // An empty folder, or one a holder closed.
    const free = await round('close');
    assert.deepEqual(tally(free.said), [1, 7], `round ${i}: ${free.said}`);
    await free.all;
    // A folder whose holder was killed where it stood: the one that takes it is one.
    const dying = await round('die');
    assert.deepEqual(tally(dying.said), [1, 7], `round ${i}, to die: ${dying.said}`);
    for (const c of dying.children) c.child.kill('SIGKILL');
    await dying.all;
    const after = await round('close');
    assert.deepEqual(tally(after.said), [1, 7], `round ${i}, after a dead holder: ${after.said}`);
    await after.all;
  }
});

test('a node that cannot make the hash of a stored block\'s seat when it opens gives up no stored block (C-1005, SY-28 A item 6)', () => {
  // The DAG names the seat in its reason (`seat:pow_error`); that is still this node's fault and
  // no verdict on the block.
  const s = pair('seat-hash', { snapshotEvery: 500 });
  while (s.node.height < 3) s.mine();
  const timeMs = s.node.tip.timeMs + 60_000n;
  const made = s.node.candidate({ timeMs, seats: [] });
  assert.equal(made.ok, true, made.reason);
  const seat = honestDagShare({ dag: s.node.dag, keys: s.bob, tier: shareFloorTier(made.bits), template: made.template, timeMs });
  s.mine({ seats: [seat] });
  s.mine();
  assert.equal(s.node.height, 5);
  s.node.close();
  const blocks = files(join(s.dir, 'blocks'));
  const fault = { on: true };
  const shareHash = (header) => {
    if (fault.on && Buffer.isBuffer(header) && header.equals(seat.wire.header)) throw new Error('no hash');
    return devShareHash(header);
  };
  const open = () => devNode({ store: new stores.DiskStore({ dir: s.dir, snapshotEvery: 500 }), clock: { ms: s.mem.clock.ms }, shareHash }).node;
  assert.throws(() => open(), /^Error: qr_node_retry:seat:pow_error$/);
  assert.deepEqual(files(join(s.dir, 'blocks')), blocks);
  assert.equal(stores.holder(s.dir), null);
  // With the hash back it is the same node, every block there.
  fault.on = false;
  const again = open();
  assert.equal(again.height, 5);
  assert.ok(encodeState(again.dumpState()).equals(encodeState(s.mem.node.dumpState())));
  again.close();
});
