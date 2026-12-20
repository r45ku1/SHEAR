// The wallet Reserve vector holds together under the coin rules: each lock transaction's and
// each Reserve action's core is its fields, its digest is the one a proof is bound to, its
// prover input file states a relation that holds, and every lock commitment's blinding is the
// wallet's own rule (lock.js lockBlind), so the wallet finds its locks again from its seed. The
// vector fixes every random value of a build, so wallet/test/qr_lock_test.dart can ask the
// wallet's own builders for the same bytes. After a rule change write the file again:
// node crypto/vectors/qr_wallet_lock.mjs
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { VECTOR_FILE, rowTx } from './vectors/qr_wallet_lock.mjs';
import { encodeLockCore, lockTxDigest, lockPublicInputs, lockStatementHolds, lockBlind, lockCommit, QLOCK_SLOTS } from './qr/lock.js';
import { encodeReserveCore, reserveTxDigest, reservePublicInputs, reserveStatementHolds, lockLeaf } from './qr/reserve_tx.js';
import { wireDecode } from './qr/wire.js';
import { walletKeys } from './qr/dev_kit.js';

const v = JSON.parse(fs.readFileSync(VECTOR_FILE, 'utf8'));
const bytes = (s) => Buffer.from(s, 'hex');
const arr = (a) => Buffer.from(a);
const book = bytes(v.book);
const keys = walletKeys(bytes(v.seed));
const index = (bits) => bits.reduce((n, bit, l) => n + (bit ? 2 ** l : 0), 0);
const input = (w) => ({ sk: arr(w.sk), d: arr(w.d), value: BigInt(w.value), asset: arr(w.asset), rho: arr(w.rho), r: arr(w.r), index: index(w.index_bits), siblings: w.siblings.map(arr), dummy: w.dummy });
const output = (w) => ({ addr: arr(w.addr), value: BigInt(w.value), asset: arr(w.asset), r: arr(w.r) });
const builds = v.stages.flatMap((s) => s.builds);

test('the vector has two lock transactions, votes under a first and a second tag, claims and withdrawals, over a chain past its first epoch', () => {
  assert.deepEqual(v.stages.map((s) => s.builds.map((b) => b.mode ?? b.kind)), [['lock', 'lock'], ['vote', 'vote', 'claim', 'claim'], ['withdraw', 'withdraw', 'claim'], []]);
  // With the lock made in the cutoff of the first epoch: unlocked when the epoch ends, and first
  // held for a period of the next epoch, so it has nothing to claim.
  assert.deepEqual(v.stages.map((s) => s.locks.length), [0, 3, 4, 3]);
  assert.deepEqual(v.stages[2].locks.map((l) => [l.unlock, l.next]).at(-1), ["1", "16"]);
  assert.ok(v.blocks.length > v.reserve.epochBlocks);
  assert.deepEqual(builds.filter((b) => b.mode === 'vote').map((b) => b.second), [false, true]);
});

for (const b of builds.filter((x) => x.kind === 'lock')) {
  test(`${b.name}: the core, the digest and the wire item are those of its fields`, () => {
    const tx = rowTx(b);
    assert.equal(tx.locks, b.locks);
    assert.equal(tx.unit, b.unit);
    assert.equal(tx.fee, BigInt(b.fee));
    assert.equal(encodeLockCore(tx).toString('hex'), b.core);
    assert.equal(lockTxDigest(tx, book).toString('hex'), b.digest);
    assert.equal(b.cts[1], b.filler);
    const item = wireDecode(bytes(b.item));
    assert.equal(item.kind, 1);
    assert.equal(item.core.toString('hex'), b.core);
    assert.deepEqual(item.cts.map((x) => x.toString('hex')), b.cts);
    assert.equal(item.proof.toString('hex'), b.fakeProof);
  });

  test(`${b.name}: the prover's input file states a lock that holds, each slot under the wallet's own blinding`, () => {
    const f = b.circuit;
    assert.equal(f.shape, 'lock');
    const tx = rowTx(b);
    const pub = lockPublicInputs(tx, book);
    const wit = { inputs: f.inputs.map(input), slots: f.slots.map((w) => ({ addr: arr(w.addr), value: BigInt(w.value), r: arr(w.r) })), change: output(f.change) };
    assert.deepEqual(lockStatementHolds(pub, wit), { ok: true });
    assert.equal(wit.slots.length, QLOCK_SLOTS);
    assert.equal(wit.slots.filter((w) => w.value !== 0n).length, b.locks);
    assert.equal(wit.change.value, BigInt(b.change));
    const addr = keys.address(0).addr;
    for (let j = 0; j < QLOCK_SLOTS; j++) {
      assert.equal(wit.slots[j].r.toString('hex'), lockBlind(keys.nk, pub.lockRhos[j]).toString('hex'));
      assert.ok(lockCommit({ value: wit.slots[j].value, addr, rho: pub.lockRhos[j], r: lockBlind(keys.nk, pub.lockRhos[j]) }).equals(pub.lockCms[j]));
    }
  });
}

for (const b of builds.filter((x) => x.kind === 'reserve')) {
  test(`${b.name}: the core, the digest and the wire item are those of its fields`, () => {
    const tx = rowTx(b);
    assert.equal(tx.mode, b.mode);
    assert.equal(tx.fee, BigInt(b.fee));
    assert.equal(tx.num, BigInt(b.num));
    assert.equal(encodeReserveCore(tx).toString('hex'), b.core);
    assert.equal(reserveTxDigest(tx, book).toString('hex'), b.digest);
    const item = wireDecode(bytes(b.item));
    assert.equal(item.kind, 4);
    assert.equal(item.core.toString('hex'), b.core);
    assert.deepEqual(item.cts.map((x) => x.toString('hex')), [b.ct]);
  });

  test(`${b.name}: the prover's input file states an action that holds, the lock put back under the wallet's own blinding`, () => {
    const f = b.circuit;
    assert.equal(f.shape, `reserve-${b.mode}`);
    const tx = rowTx(b);
    const pub = reservePublicInputs(tx, book, BigInt(b.mint));
    const k = f.lock;
    const lock = { sk: arr(k.sk), d: arr(k.d), value: BigInt(k.value), rho: arr(k.rho), r: arr(k.r), id: arr(k.id), unlock: BigInt(k.unlock), next: BigInt(k.next), index: index(k.index_bits), siblings: k.siblings.map(arr) };
    const wit = { lock, note: input(f.note), out: output(f.out), ...(f.leaf ? { leaf: { r: arr(f.leaf.r) } } : {}) };
    assert.deepEqual(reserveStatementHolds(pub, wit), { ok: true });
    assert.equal(lock.index, b.lock);
    assert.equal(wit.out.value, BigInt(b.value));
    assert.equal(wit.note.dummy, b.input === null);
    assert.equal(k.second, b.second);
    // The lock as it is spent is one the wallet holds at this stage, with these terms.
    const held = v.stages.find((s) => s.builds.includes(b)).locks.find((l) => l.position === b.lock);
    assert.deepEqual({ rho: k.rho && arr(k.rho).toString('hex'), r: arr(k.r).toString('hex'), id: arr(k.id).toString('hex'), unlock: k.unlock, next: k.next, value: k.value }, { rho: held.rho, r: held.r, id: held.id, unlock: held.unlock, next: held.next, value: held.value });
    if (b.mode === 'withdraw') {
      assert.equal(f.leaf, undefined);
    } else {
      assert.equal(arr(f.leaf.r).toString('hex'), lockBlind(keys.nk, pub.lockRho).toString('hex'));
      const next = lock.next + (b.mode === 'claim' ? 1n : 0n);
      const cm = lockCommit({ value: lock.value, addr: keys.address(0).addr, rho: pub.lockRho, r: lockBlind(keys.nk, pub.lockRho) });
      // A vote puts the lock back unlocking in the epoch it names (C-1223 P2).
      assert.ok(lockLeaf(cm, lock.id, b.mode === 'vote' ? pub.num : lock.unlock, next).equals(pub.newLeaf));
    }
  });
}
