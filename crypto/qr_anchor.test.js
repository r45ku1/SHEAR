// The anchor rule of the whitepaper (Version 3.3, lines 127-129) and crypto/admit_v3.js: a spend
// included at height H anchors to the note-tree root after a block at height h, where h is a
// multiple of 8 and 9 to 73 blocks back. So a note is spendable 9 to 16 blocks after it is
// mined, and the anchor shows nothing finer than an 8-block step. Driven through applyBlock.
import test from 'node:test';
import assert from 'node:assert/strict';
import { QLedger, ANCHOR_STEP, ANCHOR_MIN_DEPTH, ANCHOR_MAX_DEPTH, anchorHeights, freshHeights } from './qr/ledger.js';
import { RESERVE_REGTEST } from './qr/reserve.js';
import { QR_REGTEST_BOOK } from './qr/params.js';
import { walletKeys, honestShare, honestQClaim, honestQTx, referenceVerifySpend, referenceVerifyClaim, referenceProofBytes } from './qr/dev_kit.js';

const alice = walletKeys();
// A ledger at height BASE whose miner holds 100 credited, anchored shares. Block 1 credits
// them and blocks 2 to BASE are empty. BASE is a multiple of 8, so the tests below read the
// whitepaper's heights with BASE added. The note tree is still empty.
const BASE = 16;
function newLedger() {
  const ledger = new QLedger({ verifySpend: referenceVerifySpend, verifyClaim: referenceVerifyClaim, proofBytes: referenceProofBytes, book: QR_REGTEST_BOOK, reserve: RESERVE_REGTEST });
  const made = Array.from({ length: 100 }, () => honestShare({ keys: alice, amount: 1_001n }));
  const r = ledger.applyBlock([], made.map((m) => m.credit));
  assert.equal(r.ok, true);
  while (ledger.height < BASE) assert.equal(ledger.applyBlock([]).ok, true);
  ledger.unclaimed = made.map((m, i) => ({ share: m.share, index: r.credits[i] }));
  return ledger;
}

// One block that holds one claim of alice: one new note, so every block has its own root.
function mine(ledger) {
  const { tx, note } = honestQClaim({ ledger, shares: [ledger.unclaimed.pop()], addr: alice.address(0).addr, fee: 1n });
  const r = ledger.applyBlock([tx]);
  assert.equal(r.ok, true, r.reason);
  return { keys: alice, note: { ...note, d: alice.address(0).d }, index: r.positions[0][0] };
}

const spend = (ledger, coin, anchorSize) => honestQTx({
  ledger, anchorSize, inputs: [coin], fee: 100n,
  outputs: [{ addr: alice.address(1).addr, value: 400n }, { addr: alice.address(2).addr, value: 500n }],
}).tx;

test('the allowed anchor heights for a block are the multiples of 8 that are 9 to 73 back', () => {
  assert.deepEqual([ANCHOR_STEP, ANCHOR_MIN_DEPTH, ANCHOR_MAX_DEPTH], [8, 9, 73]);
  assert.deepEqual(anchorHeights(8), []);
  assert.deepEqual(anchorHeights(9), [0]);
  assert.deepEqual(anchorHeights(17), [8, 0]);
  assert.deepEqual(anchorHeights(100), [88, 80, 72, 64, 56, 48, 40, 32]);
  assert.throws(() => anchorHeights(0), /qr_height/);
});

test('a note mined at height BASE + 1 is spent at BASE + 17 on the anchor of BASE + 8, chosen by the builder kit', () => {
  const ledger = newLedger();
  const coin = mine(ledger);
  while (ledger.height < BASE + 16) mine(ledger);
  assert.deepEqual(ledger.newestAnchor(), { height: BASE + 8, size: 8, claimSize: 100, lockSize: 0 });
  assert.equal(ledger.applyBlock([spend(ledger, coin)]).ok, true);
  assert.equal(ledger.height, BASE + 17);
});

test('the builder kit refuses to spend a note its anchor does not hold yet', () => {
  const ledger = newLedger();
  const coin = mine(ledger);
  while (ledger.height < BASE + 15) mine(ledger);
  // Next block is BASE + 16: the newest allowed anchor is height BASE, the empty note tree.
  assert.deepEqual(ledger.newestAnchor(), { height: BASE, size: 0, claimSize: 100, lockSize: 0 });
  assert.throws(() => spend(ledger, coin), /qr_build_unanchored/);
});

// Owner rulings C-1254 and C-1256: a share is claimed one block after it is credited, on the
// claim tree as any of the last 73 blocks left it. The note the claim makes is spent as any
// note is: the 8-block step, 9 to 73 back, stays a rule of the chain.
test('the claim anchor heights for a block are every height 1 to 73 back', () => {
  assert.deepEqual(freshHeights(1), [0]);
  assert.deepEqual(freshHeights(3), [2, 1, 0]);
  assert.equal(freshHeights(100).length, ANCHOR_MAX_DEPTH);
  assert.deepEqual([freshHeights(100)[0], freshHeights(100).at(-1)], [99, 27]);
  assert.throws(() => freshHeights(0), /qr_height/);
});

test('a share credited in one block is claimed in the next, on the claim tree as that block left it', () => {
  const ledger = newLedger();
  const made = honestShare({ keys: alice, amount: 1_001n });
  const credited = ledger.applyBlock([], [made.credit]);
  assert.equal(credited.ok, true);
  // The 8-step anchor does not hold the new share: only the root the last block left does.
  assert.equal(ledger.newestAnchor().claimSize, 100);
  assert.deepEqual(ledger.freshAnchor(), { height: BASE + 1, claimSize: 101 });
  const { tx } = honestQClaim({ ledger, shares: [{ share: made.share, index: credited.credits[0] }], addr: alice.address(0).addr, fee: 1n });
  const r = ledger.applyBlock([tx]);
  assert.equal(r.ok, true, r.reason);
  assert.equal(ledger.height, BASE + 2);
});

test('a claim may name the claim tree any of the last 73 blocks left, and none older', () => {
  const build = (ledger, made, credited, anchorSize) => honestQClaim({ ledger, anchorSize, shares: [{ share: made.share, index: credited.credits[0] }], addr: alice.address(0).addr, fee: 1n }).tx;
  for (const [more, ok] of [[72, true], [73, false]]) {
    const ledger = newLedger();
    const made = honestShare({ keys: alice, amount: 1_001n });
    const credited = ledger.applyBlock([], [made.credit]);
    const old = build(ledger, made, credited, 101);
    // One more share, so the claim tree of later blocks has another root.
    assert.equal(ledger.applyBlock([], [honestShare({ keys: alice, amount: 1_001n }).credit]).ok, true);
    for (let i = 1; i < more; i++) assert.equal(ledger.applyBlock([]).ok, true);
    // `old` names the root block BASE + 1 left; the next block is BASE + 2 + more.
    const r = ledger.applyBlock([old]);
    assert.equal(r.ok, ok, `${more + 1} blocks back`);
    if (!ok) assert.equal(r.reason, 'anchor_unknown');
  }
});

test('attack: the note a claim made is not spent on a root fewer than 9 blocks back', () => {
  const ledger = newLedger();
  const coin = mine(ledger);
  // The next block: the root its claim block left is 1 back.
  assert.deepEqual(ledger.applyBlock([spend(ledger, coin, 1)]), { ok: false, reason: 'anchor_unknown', index: 0 });
  while (ledger.height < BASE + 23) mine(ledger);
  // Next block is BASE + 24. Height BASE + 16 is 8 back: a multiple of 8, but too fresh.
  assert.deepEqual(ledger.applyBlock([spend(ledger, coin, 16)]), { ok: false, reason: 'anchor_unknown', index: 0 });
  assert.equal(ledger.applyBlock([spend(ledger, coin, 8)]).ok, true);
});

test('attack: an anchor that is not on an 8-block step is refused', () => {
  const ledger = newLedger();
  const coin = mine(ledger);
  while (ledger.height < BASE + 24) mine(ledger);
  // Next block is BASE + 25. Heights BASE + 12 and BASE + 15 are deep enough but off the step; 16 is on it.
  for (const size of [12, 15]) {
    assert.deepEqual(ledger.applyBlock([spend(ledger, coin, size)]), { ok: false, reason: 'anchor_unknown', index: 0 });
  }
  assert.equal(ledger.applyBlock([spend(ledger, coin, 16)]).ok, true);
});

test('attack: an anchor more than 73 blocks back is refused; 73 back is the last one accepted', () => {
  const ledger = newLedger();
  const coin = mine(ledger);
  while (ledger.height < BASE + 80) mine(ledger);
  // Next block is BASE + 81: height BASE + 8 is exactly 73 back.
  const atEdge = spend(ledger, coin, 8);
  mine(ledger);
  // Next block is BASE + 82: height BASE + 8 is now 74 back.
  assert.deepEqual(ledger.applyBlock([atEdge]), { ok: false, reason: 'anchor_unknown', index: 0 });
  const other = newLedger();
  const coin2 = mine(other);
  while (other.height < BASE + 80) mine(other);
  assert.equal(other.applyBlock([spend(other, coin2, 8)]).ok, true);
});
