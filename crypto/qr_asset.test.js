// The hidden asset tag (whitepaper section 3, Confidential tokens): every note carries an asset
// tag inside its commitment from genesis, with SHE as the first asset, so tokens need no change
// to the note format. The tag is never public. Until tokens exist every transaction moves SHE
// only, and the proof says so. Driven through QLedger.applyBlock; honest transactions come from
// the shared builder kit and each attack breaks one named field.
import test from 'node:test';
import assert from 'node:assert/strict';
import { QLedger } from './qr/ledger.js';
import { RESERVE_REGTEST } from './qr/reserve.js';
import { NoteTree } from './qr/tree.js';
import { SHE_ASSET, assetTag, QR_REGTEST_BOOK as BOOK, RHO_PER_SHE } from './qr/params.js';
import { noteCommit } from './qr/note.js';
import { encodeCore, txDigest } from './qr/tx.js';
import { encodeLockCore, lockTxDigest } from './qr/lock.js';
import {
  walletKeys, honestFunding, honestClaimedNote, honestQTx, honestQLockTx, attackQTx, attackWitness, attackLockWitness,
  referenceProof, referenceLockProof, referenceVerifySpend, referenceVerifyLock, referenceVerifyClaim, referenceProofBytes,
  publicInputs, lockPublicInputs,
} from './qr/dev_kit.js';

const TOKEN = assetTag('TEST-TOKEN');
const newLedger = () =>
  new QLedger({ verifySpend: referenceVerifySpend, verifyLock: referenceVerifyLock, verifyClaim: referenceVerifyClaim, proofBytes: referenceProofBytes, book: BOOK, reserve: RESERVE_REGTEST });

function funded(values) {
  const ledger = newLedger();
  const alice = walletKeys();
  return { ledger, alice, coins: honestFunding({ ledger, keys: alice, values }) };
}

// No honest path puts a note of another asset on a ledger (a claim mints SHE only), so the
// token note sits in a bare note tree and the proof is judged by the verifier directly.
function tokenScene(value) {
  const tree = new NoteTree();
  const alice = walletKeys();
  const { note, cm } = honestClaimedNote({ keys: alice, value, asset: TOKEN });
  return { tree, alice, coins: [{ keys: alice, note, index: tree.append(cm) }] };
}

const pay = (s, outAsset) =>
  honestQTx({
    ledger: s.ledger,
    tree: s.tree,
    inputs: s.coins,
    outputs: [{ addr: walletKeys().address(0).addr, value: 400n, asset: outAsset }, { addr: s.alice.address(1).addr, value: s.coins[0].note.value - 500n }],
    fee: 100n,
  });

test('SHE is the first asset: a 48-byte tag, different from any other asset name', () => {
  assert.equal(SHE_ASSET.length, 48);
  assert.ok(SHE_ASSET.equals(assetTag('SHE')));
  assert.ok(!SHE_ASSET.equals(TOKEN));
  assert.throws(() => assetTag(''), /qr_asset_name/);
});

test('every note carries its asset tag inside the commitment, and the tag is never public', () => {
  const s = funded([1_000n]);
  const { tx, notes, witness } = pay(s);
  for (const n of [s.coins[0].note, ...notes]) assert.ok(n.asset.equals(SHE_ASSET));
  const { value, addr, rho, r } = notes[0];
  assert.ok(noteCommit({ value, asset: SHE_ASSET, addr, rho, r }).equals(tx.cms[0]));
  assert.ok(!noteCommit({ value, asset: TOKEN, addr, rho, r }).equals(tx.cms[0]));
  assert.throws(() => noteCommit({ value, addr, rho, r }), /qr_bytes48:asset/);
  assert.ok(witness.inputs.every((w) => w.asset.equals(SHE_ASSET)) && witness.outputs.every((w) => w.asset.equals(SHE_ASSET)));
  assert.equal(encodeCore(tx).indexOf(SHE_ASSET), -1, 'the core does not show the asset');
  assert.equal(s.ledger.applyBlock([tx]).ok, true);
});

test('attack: a note of another asset cannot be spent as SHE', () => {
  // The token note is really in the tree, so only the asset rule stands in the way.
  const s = tokenScene(1_000n);
  assert.ok(s.coins[0].note.asset.equals(TOKEN));
  const { tx } = pay(s);
  assert.deepEqual(referenceVerifySpend(publicInputs(tx, BOOK), tx.proof), { ok: false, reason: 'asset' });
});

test('attack: a spend cannot pay out a note of another asset', () => {
  // The output commitment is honestly built for the token, so only the asset rule stands in the way.
  const s = funded([1_000n]);
  const { tx } = pay(s, TOKEN);
  assert.equal(s.ledger.applyBlock([tx]).reason, 'spend_proof:asset');
});

test('attack: the asset of one witness field changed, proof rebuilt', () => {
  const s = funded([1_000n]);
  const { tx, witness } = pay(s);
  const w = (side, i) => s.ledger.applyBlock([
    attackQTx(tx, 'proof', () => referenceProof(attackWitness(witness, side, i, 'asset', () => TOKEN), txDigest(tx, BOOK))),
  ]).reason;
  assert.equal(w('inputs', 0), 'spend_proof:asset');
  assert.equal(w('inputs', 1), 'spend_proof:asset', 'a dummy input is SHE too');
  assert.equal(w('outputs', 0), 'spend_proof:asset');
  assert.equal(w('outputs', 1), 'spend_proof:asset');
  assert.equal(s.ledger.applyBlock([tx]).ok, true, 'the honest transaction still passes');
});

test('a Reserve lock transaction moves SHE only: its inputs and its change', () => {
  const lock = (s, changeAsset) =>
    honestQLockTx({ ledger: s.ledger, tree: s.tree, inputs: s.coins, locks: 1, owner: s.alice.address(5).addr, changeAddr: s.alice.address(6).addr, changeAsset, fee: 100n });
  const token = tokenScene(4n * RHO_PER_SHE);
  const locked = lock(token).tx;
  assert.deepEqual(referenceVerifyLock(lockPublicInputs(locked, BOOK), locked.proof), { ok: false, reason: 'asset' }, 'a token cannot be locked as SHE');
  const s = funded([4n * RHO_PER_SHE]);
  assert.equal(s.ledger.applyBlock([lock(s, TOKEN).tx]).reason, 'lock_proof:asset', 'the change is SHE');
  const { tx, witness, change } = lock(s);
  assert.ok(change.asset.equals(SHE_ASSET));
  assert.equal(encodeLockCore(tx).indexOf(SHE_ASSET), -1);
  const bad = attackQTx(tx, 'proof', () => referenceLockProof(attackLockWitness(witness, 'change', 0, 'asset', () => TOKEN), lockTxDigest(tx, BOOK)));
  assert.equal(s.ledger.applyBlock([bad]).reason, 'lock_proof:asset');
  assert.equal(s.ledger.applyBlock([tx]).ok, true);
});
