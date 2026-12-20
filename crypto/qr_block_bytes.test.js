// The 48 MiB fresh block size (owner ruling C-819 of 11 Dec 2026) at the entry a peer's block reaches:
// QLedger.applyBlock counts every byte a block carries and refuses a block over the size.
import test from 'node:test';
import assert from 'node:assert/strict';
import { QLedger, blockBytes } from './qr/ledger.js';
import { RESERVE_REGTEST } from './qr/reserve.js';
import { attackQTx } from './qr/dev_kit.js';
import { txBytes, QTX_CORE_LEN } from './qr/tx.js';
import { MAX_FRESH_BLOCK_BYTES, SIZE_FLOOR_BYTES, QR_REGTEST_BOOK, DELIVERY_CT_BYTES, freshBlockBytesOk } from './qr/params.js';
import { walletKeys, honestFunding, honestShare, honestQTx, referenceVerifySpend, referenceVerifyClaim, referenceProofBytes, REFERENCE_SPEND_PROOF_BYTES, REFERENCE_VERIFIER_ID } from './qr/dev_kit.js';

const alice = walletKeys();
// Every plain spend is the same size: its core, two fixed-length ciphertexts and its proof.
const TX = QTX_CORE_LEN + 2 * DELIVERY_CT_BYTES + REFERENCE_SPEND_PROOF_BYTES;

function funded(count = 1) {
  const ledger = new QLedger({ verifySpend: referenceVerifySpend, verifyClaim: referenceVerifyClaim, proofBytes: referenceProofBytes, book: QR_REGTEST_BOOK, reserve: RESERVE_REGTEST });
  const coins = honestFunding({ ledger, keys: alice, values: new Array(count).fill(1_000n) });
  return { ledger, coins, coin: coins[0] };
}

const spend = (ledger, coin) => honestQTx({
  ledger, inputs: [coin], fee: 100n,
  outputs: [{ addr: alice.address(1).addr, value: 400n }, { addr: alice.address(2).addr, value: 500n }],
}).tx;

test('a transaction is counted as its core, its two ciphertexts and its proof', () => {
  const { ledger, coin } = funded();
  const tx = spend(ledger, coin);
  assert.equal(txBytes(tx, referenceProofBytes), TX);
  assert.equal(TX, QTX_CORE_LEN + tx.cts[0].length + tx.cts[1].length + referenceProofBytes(tx.proof));
  assert.equal(blockBytes([tx], referenceProofBytes), TX);
  // A byte-string proof is counted by its length.
  const wire = attackQTx(tx, 'proof', () => Buffer.alloc(1_000));
  assert.equal(txBytes(wire), TX - referenceProofBytes() + 1_000);
});

test('attack: a transaction whose proof or ciphertext has no length is refused', () => {
  const { ledger, coin } = funded();
  const tx = spend(ledger, coin);
  const strict = new QLedger({ verifySpend: referenceVerifySpend, book: QR_REGTEST_BOOK, reserve: RESERVE_REGTEST });
  assert.deepEqual(strict.applyBlock([tx]), { ok: false, reason: 'malformed:bytes', index: -1 });
  const bad = attackQTx(tx, 'cts', (c) => [c[0], 'not bytes']);
  assert.deepEqual(ledger.applyBlock([bad]), { ok: false, reason: 'malformed:bytes', index: -1 });
  assert.equal(ledger.applyBlock([tx]).ok, true);
});

test('the size is 48 MiB to the byte', () => {
  assert.equal(MAX_FRESH_BLOCK_BYTES, 48 * 1024 * 1024);
  assert.equal(freshBlockBytesOk(MAX_FRESH_BLOCK_BYTES), true);
  assert.equal(freshBlockBytesOk(MAX_FRESH_BLOCK_BYTES + 1), false);
});

// The 48 MiB ceiling is reached only by a chain whose blocks have grown: a block may be at most
// twice the median of the last 100 (C-829). This ledger counts a spend proof as 4 MiB (a test
// ledger's proof sizes are stand-ins), so a few spends make a big block, and the chain is grown
// honestly: every block is filled to the limit of its height until the limit is the ceiling.
const BIG_PROOF = 4 * 1024 * 1024;
const BIG_TX = QTX_CORE_LEN + 2 * DELIVERY_CT_BYTES + BIG_PROOF;
const BIG_FIT = Math.floor(MAX_FRESH_BLOCK_BYTES / BIG_TX);
const bigProofBytes = (proof, spends) => (proof && proof[REFERENCE_VERIFIER_ID] ? BIG_PROOF : referenceProofBytes(proof, spends));
function grown() {
  const ledger = new QLedger({ verifySpend: referenceVerifySpend, verifyClaim: referenceVerifyClaim, proofBytes: bigProofBytes, book: QR_REGTEST_BOOK, reserve: RESERVE_REGTEST });
  const coins = honestFunding({ ledger, keys: alice, values: new Array(900).fill(1_000n) });
  assert.equal(ledger.blockBytesLimit(), 2 * SIZE_FLOOR_BYTES, 'a young chain: twice the 6 MiB floor');
  let blocks = 0;
  while (ledger.blockBytesLimit() < MAX_FRESH_BLOCK_BYTES) {
    const n = Math.floor(ledger.blockBytesLimit() / BIG_TX);
    const txs = coins.splice(0, n).map((coin) => spend(ledger, coin));
    assert.equal(txs.length, n, 'coins left to grow with');
    // One spend more than the limit lets in is refused at every step of the way.
    if (blocks % 50 === 0) {
      const over = [...txs, spend(ledger, coins[0])];
      assert.deepEqual(ledger.applyBlock(over), { ok: false, reason: blockBytes(over, bigProofBytes) > MAX_FRESH_BLOCK_BYTES ? 'block_bytes' : 'block_size_limit', index: -1 });
    }
    assert.equal(ledger.applyBlock(txs).ok, true);
    blocks += 1;
  }
  return { ledger, coins, blocks };
}

test('a block of as many spends as fit in 48 MiB is accepted once the median allows it, and one spend more is refused', () => {
  const { ledger, coins, blocks } = grown();
  assert.ok(blocks >= 100, `the limit doubles at most once in 50 blocks (${blocks} blocks)`);
  assert.equal(ledger.blockBytesLimit(), MAX_FRESH_BLOCK_BYTES, 'the ceiling, not twice the median, now binds');
  const txs = coins.splice(0, BIG_FIT + 1).map((coin) => spend(ledger, coin));
  const bytes = blockBytes(txs.slice(1), bigProofBytes);
  assert.equal(bytes, BIG_FIT * BIG_TX);
  assert.ok(bytes <= MAX_FRESH_BLOCK_BYTES && bytes + BIG_TX > MAX_FRESH_BLOCK_BYTES);
  // One spend more than fits in 48 MiB.
  const size = ledger.tree.size;
  assert.deepEqual(ledger.applyBlock(txs), { ok: false, reason: 'block_bytes', index: -1 });
  assert.equal(ledger.tree.size, size, 'a refused block changes nothing');
  // Credit takes no space in a block: a full block still carries its credit.
  assert.equal(ledger.applyBlock(txs.slice(1), [honestShare({ keys: alice, amount: 5n }).credit]).ok, true);
});

test('attack: on a young chain a block over twice the 6 MiB floor is refused long before the ceiling', () => {
  const young = Math.floor((2 * SIZE_FLOOR_BYTES) / TX);
  const { ledger, coins } = funded(young + 1);
  const txs = coins.map((coin) => spend(ledger, coin));
  assert.ok(blockBytes(txs, referenceProofBytes) > 2 * SIZE_FLOOR_BYTES && blockBytes(txs, referenceProofBytes) < MAX_FRESH_BLOCK_BYTES);
  const size = ledger.tree.size;
  assert.deepEqual(ledger.applyBlock(txs), { ok: false, reason: 'block_size_limit', index: -1 });
  assert.equal(ledger.tree.size, size, 'a refused block changes nothing');
  assert.equal(ledger.applyBlock(txs.slice(1)).ok, true);
});
