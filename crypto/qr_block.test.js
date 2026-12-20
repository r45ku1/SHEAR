// The block header and what it commits to (whitepaper section 2; pruning in QR-DESIGN section 8).
// The header is 128 bytes: the previous block's hash, one root for the block's body, a timestamp,
// a difficulty target and a nonce. The body root covers the block's cores, delivery ciphertexts
// and proofs as three separate roots, the coinbase, the share DAG root and the ledger's roots
// after the block, so a body with its proofs dropped (a pruned block, or a wallet's scan-only
// body) still checks against the header, and nothing in it can be rewritten.
import test from 'node:test';
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
import { QLedger, blockBytes } from './qr/ledger.js';
import { RESERVE_REGTEST } from './qr/reserve.js';
import {
  QHEADER_LEN, PROOF_PRUNE_DEPTH, encodeHeader, decodeHeader, headerId, blockBody, blockTxs, prunedTxs, tierRoots, bodyRoot, bodyHolds,
  pruneProofs, pruneDelivery, proofsPrunable,
} from './qr/block.js';
import { QTX_CORE_LEN } from './qr/tx.js';
import { CLAIM_SLOTS } from './qr/dins.js';
import { QR_REGTEST_BOOK as BOOK, RHO_PER_SHE } from './qr/params.js';
import {
  walletKeys, honestFunding, honestShare, honestQTx, honestQLockTx, honestQBatch, honestQClaim, attackQTx, attackServed,
  referenceVerifySpend, referenceVerifyLock, referenceVerifyBatch, referenceVerifyClaim, referenceProofBytes, referenceProofWire, referenceProofFromWire,
} from './qr/dev_kit.js';

const flip = (b) => { const c = Buffer.from(b); c[0] ^= 1; return c; };

// One block with a spend, a lock transaction, a batch of two and a claim, applied to a ledger.
function scene() {
  const ledger = new QLedger({
    verifySpend: referenceVerifySpend, verifyLock: referenceVerifyLock, verifyBatch: referenceVerifyBatch, verifyClaim: referenceVerifyClaim,
    proofBytes: referenceProofBytes, book: BOOK, reserve: RESERVE_REGTEST,
  });
  const alice = walletKeys();
  const { share, credit } = honestShare({ keys: alice, amount: 700n });
  const credited = ledger.applyBlock([], [credit]);
  const coins = honestFunding({ ledger, keys: alice, values: [1_000n, 4n * RHO_PER_SHE, 1_000n, 1_000n] });
  const pay = (coin) => ({ inputs: [coin], fee: 10n, outputs: [{ addr: alice.address(1).addr, value: 40n }, { addr: alice.address(2).addr, value: coin.note.value - 50n }] });
  const spend = honestQTx({ ledger, ...pay(coins[0]) }).tx;
  const lock = honestQLockTx({ ledger, inputs: [coins[1]], locks: 1, owner: alice.address(5).addr, changeAddr: alice.address(6).addr, fee: 10n }).tx;
  const { batch } = honestQBatch({ ledger, spends: [pay(coins[2]), pay(coins[3])] });
  const claim = honestQClaim({ ledger, shares: [{ share, index: credited.credits[0] }], addr: alice.address(0).addr, fee: 1n }).tx;
  const before = ledger.state();
  const list = [spend, lock, batch, claim];
  assert.equal(ledger.applyBlock(list).ok, true);
  const state = { ...ledger.state(), dagRoot: randomBytes(48), coinbase: randomBytes(48), nextRoot: randomBytes(48), seatRoot: randomBytes(48) };
  const body = blockBody(list, referenceProofWire);
  const header = encodeHeader({ version: 1, prev: randomBytes(48), bodyRoot: bodyRoot(body, state), timeMs: 1_800_000_000_000n, bits: 0x00110000, nonce: 0x0807060504030201n });
  return { ledger, alice, list, spend, lock, batch, claim, before, state, body, header };
}

test('the header is 128 bytes: version, previous hash, body root, timestamp, target, nonce, 8 reserved bytes', () => {
  assert.equal(QHEADER_LEN, 128);
  const s = scene();
  assert.equal(s.header.length, 128);
  const h = decodeHeader(s.header);
  assert.deepEqual(Object.keys(h), ['version', 'prev', 'bodyRoot', 'timeMs', 'bits', 'nonce']);
  assert.equal(s.header.readUInt32LE(0), 1);
  assert.ok(s.header.subarray(4, 52).equals(h.prev));
  assert.ok(s.header.subarray(52, 100).equals(bodyRoot(s.body, s.state)));
  assert.equal(s.header.readBigUInt64LE(100), 1_800_000_000_000n);
  assert.equal(s.header.readUInt32LE(108), 0x00110000);
  assert.equal(s.header.readBigUInt64LE(112), 0x0807060504030201n);
  assert.equal(s.header[119], 0x08, 'the high byte of the nonce: the committed share tier');
  assert.ok(s.header.subarray(120).equals(Buffer.alloc(8)));
  assert.ok(encodeHeader(h).equals(s.header));
  assert.equal(headerId(s.header).length, 48);
  assert.notDeepEqual(headerId(s.header), headerId(encodeHeader({ ...h, nonce: h.nonce + 1n })));
});

test('attack: a header of another length, another version or with a reserved byte set is refused', () => {
  const s = scene();
  assert.throws(() => decodeHeader(s.header.subarray(0, 127)), /qr_header_len/);
  assert.throws(() => decodeHeader(Buffer.concat([s.header, Buffer.alloc(192)])), /qr_header_len/, 'no 320-byte header');
  const v2 = Buffer.from(s.header); v2.writeUInt32LE(2, 0);
  assert.throws(() => decodeHeader(v2), /qr_header_version/);
  const set = Buffer.from(s.header); set[127] = 1;
  assert.throws(() => decodeHeader(set), /qr_header_reserved/);
  assert.deepEqual(bodyHolds(set, s.body, s.state), { ok: false, reason: 'malformed:qr_header_reserved' });
});

test('a full body checks against its header, and the header binds every tier and every root', () => {
  const s = scene();
  // A body is made only of transactions whose ciphertexts are whole: the number its kind has,
  // each of the one length. The delivery leaf hashes them in a row, so nothing else may pass
  // for the same leaf (C-848 item 1).
  {
    const [spend, lock, batch, claim] = s.list;
    const recut = ([first, second]) => [Buffer.concat([first, second.subarray(0, 10)]), second.subarray(10)];
    const made = (list) => blockBody(list, referenceProofWire);
    assert.throws(() => made([attackQTx(spend, 'cts', recut), lock, batch, claim]), /qr_body_cts/);
    assert.throws(() => made([spend, attackQTx(lock, 'cts', recut), batch, claim]), /qr_body_cts/);
    assert.throws(() => made([spend, attackQTx(lock, 'cts', ([first]) => [first])]), /qr_body_cts/);
    assert.throws(() => made([spend, lock, batch, attackQTx(claim, 'ct', (ct) => ct.subarray(1))]), /qr_body_cts/);
    assert.throws(() => made([attackQTx(spend, 'cts', () => 'no')]), /qr_body_cts/);
    // And a body read back gives no transaction with other ciphertexts than those.
    const cut = (body, at) => attackServed({ body }, 'cts', recut, at).body;
    for (const at of [0, 1, 2]) assert.throws(() => blockTxs(cut(s.body, at), referenceProofFromWire), /qr_body_cts/, `item ${at}`);
    assert.throws(() => prunedTxs(pruneProofs(cut(s.body, 1))), /qr_body_cts/);
  }
  assert.deepEqual(bodyHolds(s.header, s.body, s.state), { ok: true, proofs: true, delivery: true });
  const refused = (list, state = s.state) => bodyHolds(s.header, blockBody(list, referenceProofWire), state);
  const no = { ok: false, reason: 'body_root' };
  const [spend, lock, batch, claim] = s.list;
  // One named field of one transaction broken: a core field, a ciphertext, the proof.
  assert.deepEqual(refused([attackQTx(spend, 'fee', (f) => f + 1n), lock, batch, claim]), no);
  assert.deepEqual(refused([attackQTx(spend, 'cts', (c) => [c[0], flip(c[1])]), lock, batch, claim]), no);
  assert.deepEqual(refused([attackQTx(spend, 'proof', () => lock.proof), lock, batch, claim]), no);
  assert.deepEqual(refused([spend, lock, batch, attackQTx(claim, 'ct', flip)]), no);
  assert.deepEqual(refused([spend, lock, batch, attackQTx(claim, 'cm', flip)]), no);
  // The list itself: reordered, one dropped, one repeated.
  assert.deepEqual(refused([lock, spend, batch, claim]), no);
  assert.deepEqual(refused([spend, lock, batch]), no);
  assert.deepEqual(refused([spend, lock, batch, claim, claim]), no);
  // The ledger's roots after the block, the counts, the coinbase and the share DAG root.
  for (const field of ['noteRoot', 'claimRoot', 'lockRoot', 'dagRoot', 'coinbase']) {
    assert.deepEqual(refused(s.list, { ...s.state, [field]: flip(s.state[field]) }), no, field);
  }
  // The counts, and the bytes the block counted (owner ruling C-846): the size the size rules
  // took it for is under the header, so it stands when the proofs are gone.
  assert.equal(s.state.bytes, BigInt(blockBytes(s.list, referenceProofBytes)));
  assert.ok(s.state.bytes > 1_000_000n);
  for (const field of ['nullifiers', 'claimNullifiers', 'bytes']) {
    assert.deepEqual(refused(s.list, { ...s.state, [field]: s.state[field] + 1n }), no, field);
    assert.deepEqual(refused(s.list, { ...s.state, [field]: s.state[field] - 1n }), no, field);
  }
  assert.deepEqual(refused(s.list, { ...s.state, ...s.before }), no, 'the roots before the block');
  assert.notDeepEqual(s.before.noteRoot, s.state.noteRoot);
  assert.equal(s.state.nullifiers - s.before.nullifiers, 8n, 'two each for the spend, the lock and both batch spends');
  assert.equal(CLAIM_SLOTS, 26);
  assert.equal(s.state.claimNullifiers - s.before.claimNullifiers, 26n, 'the one claim shows a nullifier for each of its 26 slots');
});

test('a body with its proofs dropped still checks against the header: a pruned block and a scan-only body', () => {
  const s = scene();
  const pruned = pruneProofs(s.body);
  assert.ok(pruned.items.every((item) => item.proof === undefined));
  assert.ok(pruned.proofRoot.equals(tierRoots(s.body).proof));
  assert.deepEqual(bodyHolds(s.header, pruned, s.state), { ok: true, proofs: false, delivery: true });
  // A node that serves no wallets also drops the ciphertexts: 252 bytes are left of a spend.
  const lean = pruneDelivery(pruned);
  assert.deepEqual(bodyHolds(s.header, lean, s.state), { ok: true, proofs: false, delivery: false });
  assert.equal(lean.items[0].core.length, QTX_CORE_LEN);
  assert.deepEqual(Object.keys(lean.items[0]), ['kind', 'core']);
  // Attacks on a pruned body: the kept root swapped, a core changed, proofs put back wrong.
  const no = { ok: false, reason: 'body_root' };
  assert.deepEqual(bodyHolds(s.header, { ...pruned, proofRoot: flip(pruned.proofRoot) }, s.state), no);
  assert.deepEqual(bodyHolds(s.header, { ...lean, deliveryRoot: flip(lean.deliveryRoot) }, s.state), no);
  const other = pruneProofs(blockBody([attackQTx(s.spend, 'fee', (f) => f + 1n), s.lock, s.batch, s.claim], referenceProofWire));
  assert.deepEqual(bodyHolds(s.header, { ...other, proofRoot: pruned.proofRoot }, s.state), no);
  // A tier is whole or dropped: a body that keeps some proofs and a root for the rest is refused.
  const mixed = { ...pruned, items: [s.body.items[0], ...pruned.items.slice(1)] };
  assert.deepEqual(bodyHolds(s.header, mixed, s.state), { ok: false, reason: 'malformed:qr_body_tier' });
});

test('the reserved block-proof slot is zero, and proofs may be dropped only 1,000 blocks down', () => {
  const s = scene();
  assert.deepEqual(bodyHolds(s.header, s.body, { ...s.state, blockProof: Buffer.alloc(48) }), { ok: true, proofs: true, delivery: true });
  assert.deepEqual(bodyHolds(s.header, s.body, { ...s.state, blockProof: flip(Buffer.alloc(48)) }), { ok: false, reason: 'malformed:qr_body_reserved' });
  assert.equal(PROOF_PRUNE_DEPTH, 1000);
  assert.equal(proofsPrunable(5, 1_004), false);
  assert.equal(proofsPrunable(5, 1_005), true);
  assert.equal(proofsPrunable(5, 5), false);
});
