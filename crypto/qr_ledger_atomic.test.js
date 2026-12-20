// The ledger takes a block whole or not at all (C-843 item 4b). checkBlock refuses everything
// commitBlock could refuse, so a block that fails changes nothing; and stateAfter gives the
// roots and counts a block's header commits to, before the block is applied.
import test from 'node:test';
import assert from 'node:assert/strict';
import { QLedger } from './qr/ledger.js';
import { NoteTree } from './qr/tree.js';
import { RHO_PER_SHE, QR_REGTEST_BOOK as BOOK } from './qr/params.js';
import { RESERVE_REGTEST as NET } from './qr/reserve.js';
import {
  walletKeys, honestFunding, settleLedger, honestShare, honestQTx, honestQClaim, honestQLockTx, honestLockStates, honestQReserve, attackQTx,
  referenceVerifySpend, referenceVerifyLock, referenceVerifyClaim, referenceVerifyReserve, referenceProofBytes,
} from './qr/dev_kit.js';

const SHE = RHO_PER_SHE;
const newLedger = (extra = {}) => new QLedger({
  verifySpend: referenceVerifySpend, verifyLock: referenceVerifyLock, verifyClaim: referenceVerifyClaim, verifyReserve: referenceVerifyReserve,
  proofBytes: referenceProofBytes, book: BOOK, reserve: NET, ...extra,
});

// Alice holds two locks of the pi SHE unit, mined in epoch 0, and the ledger stands in epoch 1.
function scene(extra) {
  const ledger = newLedger(extra);
  const alice = walletKeys();
  const coins = honestFunding({ ledger, keys: alice, values: [30n * SHE, 30n * SHE, 5n * SHE] });
  const owner = alice.address(5);
  const built = honestQLockTx({ ledger, inputs: coins.slice(0, 2), locks: 2, unit: 0, owner: owner.addr, changeAddr: alice.address(6).addr, fee: 100n });
  const mined = ledger.applyBlock([built.tx]);
  assert.equal(mined.ok, true, mined.reason);
  const held = honestLockStates({ built, positions: mined.lockPositions[0], terms: mined.lockTerms, keys: alice, d: owner.d });
  settleLedger(ledger);
  while (ledger.height < NET.epochBlocks) assert.equal(ledger.applyBlock([]).ok, true);
  return { ledger, alice, held, spare: coins[2] };
}

const picture = (ledger) => ({
  ...ledger.state(), height: ledger.height, live: [...ledger.liveByUnit], spent: ledger.spent.size, lockSpent: ledger.lockSpent.size,
  notes: ledger.tree.size, locks: ledger.lockTree.size,
});

test('a withdrawal of a unit the chain holds no live lock of is refused by the check, and nothing changes', () => {
  // A proof system that fails open must still not move the public lock counts or half-apply
  // a block: this ledger's Reserve verifier passes anything while `open` is set.
  let open = false;
  const s = scene({ verifyReserve: (pub, proof) => (open ? { ok: true } : referenceVerifyReserve(pub, proof)) });
  assert.deepEqual(s.ledger.liveByUnit, [2n, 0n]);
  const honest = honestQReserve({ ledger: s.ledger, mode: 'withdraw', lock: s.held[0], addr: s.alice.address(7).addr, fee: 100n });
  // The same withdrawal naming the other unit, of which no lock is live.
  const wrongUnit = attackQTx(honest.tx, 'unit', () => 1);
  assert.match(s.ledger.applyBlock([wrongUnit]).reason, /^reserve_proof:/);

  open = true;
  const before = picture(s.ledger);
  const checked = s.ledger.checkBlock([wrongUnit]);
  assert.deepEqual([checked.ok, checked.reason, checked.index], [false, 'reserve_live_locks', 0]);
  const applied = s.ledger.applyBlock([wrongUnit]);
  assert.deepEqual([applied.ok, applied.reason, applied.index], [false, 'reserve_live_locks', 0]);
  assert.deepEqual(picture(s.ledger), before);
  // Counted across the block: the honest withdrawal passes, and so does the next block.
  open = false;
  const r = s.ledger.applyBlock([honest.tx]);
  assert.equal(r.ok, true, r.reason);
  assert.deepEqual(s.ledger.liveByUnit, [1n, 0n]);
});

test('stateAfter gives the roots and counts the ledger has after the block, for every kind of transaction', () => {
  const s = scene();
  const { ledger, alice } = s;
  const after = (txs, credits = []) => {
    const checked = ledger.checkBlock(txs);
    assert.equal(checked.ok, true, checked.reason);
    assert.equal(ledger.creditsRefuse(credits), null);
    const before = picture(ledger);
    const want = ledger.stateAfter(checked, credits);
    assert.deepEqual(picture(ledger), before, 'stateAfter changes nothing');
    const r = ledger.applyBlock(txs, credits);
    assert.equal(r.ok, true, r.reason);
    assert.deepEqual(ledger.state(), want);
    return r;
  };
  // An empty block; a block of credit alone.
  after([]);
  const made = honestShare({ keys: alice, amount: 9n * SHE });
  const credited = after([], [made.credit, honestShare({ keys: alice, amount: 7n }).credit]);
  settleLedger(ledger);
  // A withdrawal, a claim and a spend in one block.
  const w = honestQReserve({ ledger, mode: 'withdraw', lock: s.held[0], addr: alice.address(7).addr, fee: 100n });
  const c = honestQClaim({ ledger, shares: [{ share: made.share, index: credited.credits[0] }], addr: alice.address(1).addr, fee: 5n });
  const pay = honestQTx({ ledger, inputs: [s.spare], fee: 100n, outputs: [{ addr: alice.address(2).addr, value: SHE }, { addr: alice.address(3).addr, value: s.spare.note.value - SHE - 100n }] });
  const mixed = after([w.tx, c.tx, pay.tx]);
  settleLedger(ledger);
  // A lock transaction (16 lock leaves and its change) after the epoch ended: it opens epoch 1.
  const coin = { keys: alice, note: { ...c.note, d: alice.address(1).d }, index: mixed.positions[1][0] };
  const lock = honestQLockTx({ ledger, inputs: [coin], locks: 1, unit: 0, owner: alice.address(5).addr, changeAddr: alice.address(6).addr, fee: 100n });
  const opened = after([lock.tx]);
  assert.deepEqual(opened.lockTerms, { unlock: 2n, next: 16n });
  // A stake claim puts the lock back as a new leaf.
  settleLedger(ledger);
  const claim = honestQReserve({ ledger, mode: 'claim', lock: s.held[1], addr: alice.address(7).addr, fee: 100n });
  const back = after([claim.tx]);
  assert.equal(back.lockPositions[0].length, 1);
});

test('the tree gives the root it would have with more leaves, and does not change', () => {
  const tree = new NoteTree();
  const leaf = (i) => Buffer.alloc(48, i + 1);
  for (let n = 0; n < 9; n++) {
    for (const more of [0, 1, 2, 5]) {
      const extra = Array.from({ length: more }, (_, i) => leaf(100 + n * 10 + i));
      const copy = new NoteTree();
      for (let i = 0; i < n; i++) copy.append(leaf(i));
      extra.forEach((x) => copy.append(x));
      assert.deepEqual(tree.rootWith(extra), copy.rootAt(), `${n} leaves and ${more} more`);
      assert.equal(tree.size, n);
    }
    tree.append(leaf(n));
  }
  assert.throws(() => tree.rootWith([Buffer.alloc(47)]), /qr_bytes48/);
});
