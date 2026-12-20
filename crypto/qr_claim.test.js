// DINS claims in place of coinbase notes (whitepaper section 5, Claiming privately). A block pays
// its total as credit to share commitments; no reward note sits on the chain. A miner collects
// with a claim: a proof that it opens some credited shares under an anchor of the claim tree,
// hidden which, with one nullifier per share, always 26 slots, minting one hidden note of the
// summed credit less the levy. Driven through QLedger.applyBlock. Honest shares and claims come
// from the shared builder kit; each attack starts from an honest claim and breaks one named field.
import test from 'node:test';
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
import { QLedger } from './qr/ledger.js';
import { RESERVE_REGTEST } from './qr/reserve.js';
import { QR_REGTEST_BOOK as BOOK, SHE_ASSET, assetTag, bookId, LEVY_CAP_RHO, DELIVERY_CT_BYTES } from './qr/params.js';
import { H, DIGEST_LEN } from './qr/suite.js';
import { CLAIM_SLOTS, QCLAIM_CORE_LEN, encodeClaimCore, decodeClaimCore, claimTxDigest, claimTxBytes } from './qr/dins.js';
import {
  walletKeys, honestShare, honestQClaim, honestQTx, attackQTx, attackClaimWitness,
  referenceVerifySpend, referenceVerifyClaim, referenceClaimProof, referenceProofBytes,
} from './qr/dev_kit.js';

const flip = (b) => { const c = Buffer.from(b); c[0] ^= 1; return c; };
const newLedger = (book = BOOK) => new QLedger({ verifySpend: referenceVerifySpend, verifyClaim: referenceVerifyClaim, proofBytes: referenceProofBytes, book, reserve: RESERVE_REGTEST });
const settle = (ledger) => {
  const behind = () => { const a = ledger.newestAnchor() ?? { size: -1, claimSize: -1 }; return a.size < ledger.tree.size || a.claimSize < ledger.claimTree.size; };
  while (behind()) assert.equal(ledger.applyBlock([]).ok, true);
};

// A block credits `amounts` to fresh shares of one miner; then blocks pass until they are anchored.
function credited(amounts, book) {
  const ledger = newLedger(book);
  const miner = walletKeys();
  const made = amounts.map((amount) => honestShare({ keys: miner, amount }));
  const r = ledger.applyBlock([], made.map((m) => m.credit));
  assert.equal(r.ok, true, r.reason);
  const shares = made.map((m, i) => ({ share: m.share, index: r.credits[i] }));
  return { ledger, miner, shares, made };
}

const claim = (s, shares = s.shares, fee = 100n, book) =>
  honestQClaim({ ledger: s.ledger, book, shares, addr: s.miner.address(0).addr, fee });

test('a claim has 26 share slots and a 1,356-byte core', () => {
  assert.equal(CLAIM_SLOTS, 26);
  assert.equal(QCLAIM_CORE_LEN, 1_356);
});

test('a block pays credit to share commitments, not notes; the credit is public and adds up', () => {
  const s = credited([700n, 800n, 900n]);
  assert.equal(s.ledger.tree.size, 0, 'no note is created by a block reward');
  assert.equal(s.ledger.claimTree.size, 3);
  assert.equal(s.ledger.credited, 2_400n);
  // The old form, a list of note commitments, is refused, and so is a credit of nothing.
  const other = newLedger();
  assert.equal(other.applyBlock([], [randomBytes(DIGEST_LEN)]).reason, 'malformed:credit');
  assert.equal(other.applyBlock([], [{ ...s.made[0].credit, amount: 0n }]).reason, 'malformed:credit');
  assert.equal(other.applyBlock([], [{ ...s.made[0].credit, amount: 1n << 64n }]).reason, 'malformed:credit');
  // A share commitment is credited once: seen before, or twice in one block, is refused.
  assert.equal(s.ledger.applyBlock([], [s.made[0].credit]).reason, 'credit_repeat');
  assert.equal(other.applyBlock([], [s.made[1].credit, s.made[1].credit]).reason, 'credit_repeat');
});

test('a miner claims three shares into one hidden note and spends it', () => {
  const s = credited([700n, 800n, 900n]);
  // A share is claimed one block after it is credited, on the claim tree as that block left it.
  assert.equal(s.ledger.checkBlock([claim(s).tx]).ok, true, 'a share is claimable in the next block');
  settle(s.ledger);
  const { tx, note } = claim(s);
  assert.equal(tx.nfs.length, 26);
  assert.equal(new Set(tx.nfs.map((n) => n.toString('hex'))).size, 26);
  assert.equal(note.value, 2_400n - 100n);
  assert.ok(note.asset.equals(SHE_ASSET));
  assert.ok(decodeClaimCore(encodeClaimCore(tx)).cm.equals(tx.cm));
  const r = s.ledger.applyBlock([tx]);
  assert.equal(r.ok, true, r.reason);
  assert.equal(s.ledger.tree.size, 1);
  assert.equal(s.ledger.credited, 2_400n, 'a claim moves credit into a note and creates nothing');
  settle(s.ledger);
  const coin = { keys: s.miner, note: { ...note, d: s.miner.address(0).d }, index: r.positions[0][0] };
  const spend = honestQTx({
    ledger: s.ledger,
    inputs: [coin],
    outputs: [{ addr: walletKeys().address(0).addr, value: 1_000n }, { addr: s.miner.address(1).addr, value: note.value - 1_100n }],
    fee: 100n,
  });
  const done = s.ledger.applyBlock([spend.tx]);
  assert.equal(done.ok, true, done.reason);
});

test('one share or twenty-six: the claim is the same size and shows 26 nullifiers', () => {
  const s = credited(Array.from({ length: 27 }, () => 500n));
  settle(s.ledger);
  const one = claim(s, s.shares.slice(26));
  const full = claim(s, s.shares.slice(0, 26));
  assert.equal(one.tx.nfs.length, 26);
  assert.equal(full.tx.nfs.length, 26);
  assert.equal(new Set(full.tx.nfs.map((n) => n.toString('hex'))).size, 26);
  assert.equal(claimTxBytes(one.tx, referenceProofBytes), claimTxBytes(full.tx, referenceProofBytes));
  assert.equal(claimTxBytes(one.tx, referenceProofBytes), QCLAIM_CORE_LEN + DELIVERY_CT_BYTES + referenceProofBytes(one.tx.proof));
  // The measured 26-slot claim: a 1,356-byte core, a 4,873-byte delivery, a 596,960-byte proof.
  assert.equal(claimTxBytes(full.tx, referenceProofBytes), 603_189);
  assert.equal(full.note.value, 13_000n - 100n);
  assert.throws(() => claim(s, s.shares), /qr_build_claim/, 'twenty-seven shares do not fit one claim');
  assert.throws(() => claim(s, []), /qr_build_claim/);
  assert.throws(() => claim(s, [s.shares[0], s.shares[0]]), /qr_build_claim_repeat/);
  const r = s.ledger.applyBlock([one.tx, full.tx]);
  assert.equal(r.ok, true, r.reason);
  assert.equal(s.ledger.tree.size, 2);
});

test('a share is claimed once: a later block, the same block and a second claim are refused', () => {
  const s = credited([700n, 800n]);
  settle(s.ledger);
  const both = claim(s).tx;
  const again = claim(s, s.shares.slice(0, 1)).tx;
  assert.equal(s.ledger.applyBlock([both, again]).reason, 'double_claim');
  assert.equal(s.ledger.applyBlock([both]).ok, true);
  assert.equal(s.ledger.applyBlock([both]).reason, 'double_claim');
  assert.equal(s.ledger.applyBlock([again]).reason, 'double_claim');
});

test('attacks on the public claim are refused for the exact reason', () => {
  const s = credited([700n, 800n, 300n]);
  settle(s.ledger);
  // A first claim puts a note in the note tree, so its root differs from every claim-tree root.
  assert.equal(s.ledger.applyBlock([claim(s, s.shares.slice(2)).tx]).ok, true);
  settle(s.ledger);
  const { tx } = claim(s, s.shares.slice(0, 2));
  const refused = (bad) => s.ledger.applyBlock([bad]).reason;
  assert.equal(refused(attackQTx(tx, 'fee', (f) => f - 1n)), 'claim_proof:binding');
  assert.equal(refused(attackQTx(tx, 'fee', () => 0n)), 'levy_floor');
  assert.equal(refused(attackQTx(tx, 'fee', () => LEVY_CAP_RHO + 1n)), 'levy_cap');
  assert.equal(refused(attackQTx(tx, 'cm', flip)), 'claim_proof:binding');
  assert.equal(refused(attackQTx(tx, 'ct', flip)), 'claim_proof:binding');
  assert.equal(refused(attackQTx(tx, 'nfs', (n) => [flip(n[0]), ...n.slice(1)])), 'claim_proof:binding');
  assert.equal(refused(attackQTx(tx, 'nfs', (n) => [n[1], ...n.slice(1)])), 'claim_nullifier_repeat');
  assert.equal(refused(attackQTx(tx, 'nfs', (n) => n.slice(1))), 'malformed:qr_tx_shape:nfs');
  assert.equal(refused(attackQTx(tx, 'anchor', () => randomBytes(DIGEST_LEN))), 'anchor_unknown');
  // The note tree's root is not a claim anchor.
  assert.equal(s.ledger.anchorKnown(s.ledger.tree.rootAt()), true);
  assert.equal(refused(attackQTx(tx, 'anchor', () => s.ledger.tree.rootAt())), 'anchor_unknown');
  assert.equal(refused(attackQTx(tx, 'proof', () => Buffer.alloc(0))), 'claim_proof:no_proof');
  assert.equal(s.ledger.applyBlock([tx]).ok, true, 'the honest claim still passes');
});

test('attacks on the claim statement are refused even when the proof is rebuilt for them', () => {
  const s = credited([700n, 800n]);
  const mallory = walletKeys();
  settle(s.ledger);
  const { tx, witness } = claim(s);
  const refused = (bad) => s.ledger.applyBlock([bad]).reason;
  const rebind = (bad) => attackQTx(bad, 'proof', () => referenceClaimProof(witness, claimTxDigest(bad, BOOK)));
  const w = (side, i, field, f) =>
    refused(attackQTx(tx, 'proof', () => referenceClaimProof(attackClaimWitness(witness, side, i, field, f), claimTxDigest(tx, BOOK))));

  // Public side: mint by lowering the levy, swap the note, take a nullifier of one's own choosing.
  assert.equal(refused(rebind(attackQTx(tx, 'fee', (f) => f - 1n))), 'claim_proof:balance');
  assert.equal(refused(rebind(attackQTx(tx, 'cm', flip))), 'claim_proof:output_commit');
  assert.equal(refused(rebind(attackQTx(tx, 'nfs', (n) => [flip(n[0]), ...n.slice(1)]))), 'claim_proof:nullifier');

  // Secret side: one witness field broken, proof rebuilt.
  assert.equal(w('slots', 0, 'amount', (a) => a + 1n), 'claim_proof:membership', 'more than the share was credited');
  assert.equal(w('slots', 0, 'cks', () => mallory.sk), 'claim_proof:membership', 'another miner claims the share');
  assert.equal(w('slots', 1, 's', flip), 'claim_proof:membership');
  assert.equal(w('slots', 1, 'index', (i) => i - 1), 'claim_proof:membership', 'one share named twice');
  assert.equal(w('slots', 2, 'amount', () => 5n), 'claim_proof:dummy_value', 'a dummy slot carries no credit');
  assert.equal(w('slots', 7, 's', flip), 'claim_proof:nullifier');
  assert.equal(w('slots', 25, 's', flip), 'claim_proof:nullifier', 'the last slot is held to its nullifier too');
  assert.equal(w('slots', 25, 'amount', () => 5n), 'claim_proof:dummy_value');
  assert.equal(w('output', 0, 'value', (v) => v + 1n), 'claim_proof:output_commit');
  assert.equal(w('output', 0, 'value', () => 1n << 64n), 'claim_proof:range');
  assert.equal(w('output', 0, 'asset', () => assetTag('TEST-TOKEN')), 'claim_proof:asset');
  assert.equal(s.ledger.applyBlock([tx]).ok, true, 'the honest claim still passes');
});

test('attack: a claim cannot mint a note of another asset or more than it proves', () => {
  const s = credited([700n, 800n]);
  settle(s.ledger);
  // The note commitment is honestly built for the attack, so only the named rule stands in the way.
  const token = honestQClaim({ ledger: s.ledger, shares: s.shares, addr: s.miner.address(0).addr, fee: 100n, noteAsset: assetTag('TEST-TOKEN') });
  assert.equal(s.ledger.applyBlock([token.tx]).reason, 'claim_proof:asset');
  const more = honestQClaim({ ledger: s.ledger, shares: s.shares, addr: s.miner.address(0).addr, fee: 100n, noteValue: 1_500n });
  assert.equal(s.ledger.applyBlock([more.tx]).reason, 'claim_proof:balance');
});

test('a claim is bound to its book, and a ledger with no claim verifier refuses claims', () => {
  const other = bookId('shear-testnet-q1', H('emptyLeaf'));
  const s = credited([700n]);
  settle(s.ledger);
  const { tx } = claim(s);
  assert.ok(!claimTxDigest(tx, BOOK).equals(claimTxDigest(tx, other)));
  assert.equal(s.ledger.applyBlock([claim(s, s.shares, 100n, other).tx]).reason, 'claim_proof:binding');
  const plain = new QLedger({ verifySpend: referenceVerifySpend, proofBytes: referenceProofBytes, book: BOOK, reserve: RESERVE_REGTEST });
  assert.equal(plain.applyBlock([tx]).reason, 'claim_proof:no_verifier');
});

// A full claim: every one of the 26 slots holds a real share, and each is held to the rules.
test('a claim of 26 shares: a tampered, a repeated and a stale slot are each refused, and the credit adds up', () => {
  const amounts = Array.from({ length: 26 }, (_, i) => 1_000n + BigInt(i));
  const total = amounts.reduce((a, b) => a + b, 0n);
  const s = credited(amounts);
  settle(s.ledger);
  const { tx, witness, note } = claim(s);
  assert.equal(tx.nfs.length, 26);
  assert.equal(witness.slots.filter((x) => !x.dummy).length, 26);
  assert.equal(note.value, total - 100n);
  const refused = (bad) => s.ledger.applyBlock([bad]).reason;
  const w = (i, field, f) =>
    refused(attackQTx(tx, 'proof', () => referenceClaimProof(attackClaimWitness(witness, 'slots', i, field, f), claimTxDigest(tx, BOOK))));
  // Tampered: the last slot's public nullifier, its credit, its share secret.
  assert.equal(refused(attackQTx(tx, 'nfs', (n) => [...n.slice(0, 25), flip(n[25])])), 'claim_proof:binding');
  assert.equal(w(25, 'amount', (a) => a + 1n), 'claim_proof:membership');
  assert.equal(w(25, 's', flip), 'claim_proof:membership');
  // Repeated: one nullifier shown twice, and one share named in two slots.
  assert.equal(refused(attackQTx(tx, 'nfs', (n) => [...n.slice(0, 25), n[0]])), 'claim_nullifier_repeat');
  assert.equal(w(25, 'index', (i) => i - 1), 'claim_proof:membership');
  // Stale: an anchor the chain never had, and a slot whose share was claimed already.
  assert.equal(refused(attackQTx(tx, 'anchor', () => randomBytes(DIGEST_LEN))), 'anchor_unknown');
  assert.equal(s.ledger.tree.size, 0, 'no note before the claim is in a block');
  assert.equal(s.ledger.applyBlock([tx]).ok, true);
  assert.equal(s.ledger.tree.size, 1);
  assert.equal(s.ledger.credited, total, 'a claim moves credit into a note and creates nothing');
  assert.equal(refused(claim(s, s.shares.slice(25)).tx), 'double_claim');
  assert.equal(refused(tx), 'double_claim');
});
