// The wallet send vector holds together under the coin rules: each spend's core is its fields,
// its digest is the one a proof is bound to, every real input's path leads to its anchor, and
// its inputs pay its outputs and its levy. The vector fixes every random value of a build, so
// wallet/test/qr_spend_test.dart can ask the wallet's own builder for the same bytes.
// After a rule change write the file again: node crypto/vectors/qr_wallet_spend.mjs
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { VECTOR_FILE, rowTx } from './vectors/qr_wallet_spend.mjs';
import { encodeCore, txDigest, publicInputs, statementHolds } from './qr/tx.js';
import { wireDecode } from './qr/wire.js';
import { DELIVERY_CT_BYTES } from './qr/params.js';

const v = JSON.parse(fs.readFileSync(VECTOR_FILE, 'utf8'));
const bytes = (s) => Buffer.from(s, 'hex');
const arr = (a) => Buffer.from(a);

test('the vector has a one-coin send and a two-coin send over a chain a wallet can read', () => {
  assert.equal(v.spends.length, 2);
  assert.deepEqual(v.spends.map((s) => s.positions.length), [1, 2]);
  assert.ok(v.blocks.length > 16 && v.after.length > 0);
});

for (const s of v.spends) {
  test(`${s.name}: the core, the digest and the wire item are those of its fields`, () => {
    const tx = rowTx(s);
    assert.equal(tx.anchor.toString('hex'), s.anchor);
    assert.deepEqual(tx.nfs.map((b) => b.toString('hex')), s.nfs);
    assert.deepEqual(tx.cms.map((b) => b.toString('hex')), s.cms);
    assert.equal(tx.fee, BigInt(s.fee));
    assert.equal(encodeCore(tx).toString('hex'), s.core);
    assert.ok(tx.cts.every((c) => c.length === DELIVERY_CT_BYTES));
    assert.equal(txDigest(tx, bytes(v.book)).toString('hex'), s.digest);
    const item = wireDecode(bytes(s.item));
    assert.equal(item.kind, 0);
    assert.equal(item.core.toString('hex'), s.core);
    assert.deepEqual(item.cts.map((c) => c.toString('hex')), s.cts);
    assert.equal(item.proof.toString('hex'), s.fakeProof);
  });

  test(`${s.name}: the prover's input file states a spend that holds`, () => {
    const c = s.circuit;
    const tx = rowTx(s);
    const pub = publicInputs(tx, bytes(v.book));
    assert.equal(arr(c.digest).toString('hex'), s.digest);
    assert.deepEqual(c.rhos.map((r) => arr(r).toString('hex')), pub.rhos.map((r) => r.toString('hex')));
    const witness = {
      inputs: c.inputs.map((w) => ({
        sk: arr(w.sk), d: arr(w.d), value: BigInt(w.value), asset: arr(w.asset), rho: arr(w.rho), r: arr(w.r), dummy: w.dummy,
        index: w.index_bits.reduce((n, bit, l) => n + (bit ? 2 ** l : 0), 0),
        siblings: w.siblings.map(arr),
      })),
      outputs: c.outputs.map((w) => ({ addr: arr(w.addr), value: BigInt(w.value), asset: arr(w.asset), r: arr(w.r) })),
    };
    assert.deepEqual(statementHolds(pub, witness), { ok: true });
    assert.equal(witness.inputs.filter((w) => !w.dummy).length, s.positions.length);
    assert.equal(witness.outputs[0].value, BigInt(s.amount));
  });
}
