// The wallet claim vector holds together under the coin rules: each claim's core is its fields,
// its digest is the one a proof is bound to, every real slot's path leads to its anchor of the
// claim tree, and its shares pay its note and its levy. The vector fixes every random value of a
// build, so wallet/test/qr_claim_build_test.dart can ask the wallet's own builder for the same
// bytes. After a rule change write the file again: node crypto/vectors/qr_wallet_claim.mjs
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { VECTOR_FILE } from './vectors/qr_wallet_claim.mjs';
import { decodeClaimCore, encodeClaimCore, claimTxDigest, claimPublicInputs, claimStatementHolds, CLAIM_SLOTS } from './qr/dins.js';
import { wireDecode } from './qr/wire.js';

const v = JSON.parse(fs.readFileSync(VECTOR_FILE, 'utf8'));
const bytes = (s) => Buffer.from(s, 'hex');
const arr = (a) => Buffer.from(a);

test('the vector has a one-share claim and a nine-share claim over a chain a wallet can read', () => {
  assert.deepEqual(v.claims.map((c) => c.positions.length), [1, 9]);
  assert.ok(v.blocks.length > 16 && v.after.length > 0);
  assert.ok(v.sharesText.split('\n').filter(Boolean).length >= 12);
  assert.ok(BigInt(v.claimable) > 0n);
});

for (const c of v.claims) {
  test(`${c.name}: the core, the digest and the wire item are those of its fields`, () => {
    const tx = { ...decodeClaimCore(bytes(c.core)), ct: bytes(c.ct) };
    assert.equal(tx.anchor.toString('hex'), c.anchor);
    assert.equal(tx.nfs.length, CLAIM_SLOTS);
    assert.deepEqual(tx.nfs.map((b) => b.toString('hex')), c.nfs);
    assert.equal(tx.cm.toString('hex'), c.cm);
    assert.equal(tx.fee, BigInt(c.fee));
    assert.equal(encodeClaimCore(tx).toString('hex'), c.core);
    assert.equal(claimTxDigest(tx, bytes(v.book)).toString('hex'), c.digest);
    const item = wireDecode(bytes(c.item));
    assert.equal(item.kind, 3);
    assert.equal(item.core.toString('hex'), c.core);
    assert.deepEqual(item.cts.map((x) => x.toString('hex')), [c.ct]);
    assert.equal(item.proof.toString('hex'), c.fakeProof);
  });

  test(`${c.name}: the prover's input file states a claim that holds`, () => {
    const f = c.circuit;
    assert.equal(f.shape, 'claim');
    const tx = { ...decodeClaimCore(bytes(c.core)), ct: bytes(c.ct) };
    const pub = claimPublicInputs(tx, bytes(v.book));
    assert.equal(arr(f.digest).toString('hex'), c.digest);
    assert.equal(arr(f.rho).toString('hex'), pub.rho.toString('hex'));
    const witness = {
      slots: f.slots.map((w) => ({
        cks: arr(w.cks), s: arr(w.s), amount: BigInt(w.amount), dummy: w.dummy,
        index: w.index_bits.reduce((n, bit, l) => n + (bit ? 2 ** l : 0), 0),
        siblings: w.siblings.map(arr),
      })),
      output: { addr: arr(f.output.addr), value: BigInt(f.output.value), asset: arr(f.output.asset), r: arr(f.output.r) },
    };
    assert.deepEqual(claimStatementHolds(pub, witness), { ok: true });
    assert.equal(witness.slots.filter((w) => !w.dummy).length, c.positions.length);
    assert.equal(witness.output.value, BigInt(c.value));
  });
}
