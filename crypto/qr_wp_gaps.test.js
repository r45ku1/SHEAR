// Rules the whitepaper (Version 3.3) and specs/law.md state and the first coin-rule slice lacked
// (docs/qr/STOP-POINT-1.md, section 5): the levy floor and cap, the network bound into every
// transaction, and dummy inputs derived from the wallet key. Driven through QLedger.applyBlock.
import test from 'node:test';
import assert from 'node:assert/strict';
import { QLedger } from './qr/ledger.js';
import { RESERVE_REGTEST } from './qr/reserve.js';
import { LEVY_FLOOR_RHO, LEVY_CAP_RHO, RHO_PER_SHE, bookId, QR_REGTEST_BOOK } from './qr/params.js';
import { H } from './qr/suite.js';
import { walletKeys, honestFunding, honestQTx, publicInputs, referenceVerifySpend, referenceVerifyClaim, referenceProofBytes } from './qr/dev_kit.js';

const ledgerOn = (book) => new QLedger({ verifySpend: referenceVerifySpend, verifyClaim: referenceVerifyClaim, proofBytes: referenceProofBytes, book, reserve: RESERVE_REGTEST });

function funded(book, values = [5_000_000_000n]) {
  const ledger = ledgerOn(book);
  const alice = walletKeys();
  return { ledger, alice, coins: honestFunding({ ledger, keys: alice, values, book }) };
}

function send(ledger, coins, alice, fee, book, amount = 1_000n) {
  const total = coins.reduce((s, c) => s + c.note.value, 0n);
  return honestQTx({
    ledger, book, inputs: coins, fee,
    outputs: [{ addr: walletKeys().address(0).addr, value: amount }, { addr: alice.address(1).addr, value: total - amount - fee }],
  });
}

test('levy: the floor is 1 rho and the cap is 0.001 SHE', () => {
  assert.equal(RHO_PER_SHE, 100_000_000_000n);
  assert.equal(LEVY_FLOOR_RHO, 1n);
  assert.equal(LEVY_CAP_RHO, RHO_PER_SHE / 1000n);
  for (const fee of [LEVY_FLOOR_RHO, LEVY_CAP_RHO]) {
    const { ledger, alice, coins } = funded(QR_REGTEST_BOOK);
    assert.equal(ledger.applyBlock([send(ledger, coins, alice, fee, QR_REGTEST_BOOK).tx]).ok, true, `fee ${fee}`);
  }
});

test('attack: a transaction with no levy, or a levy over the cap, is refused', () => {
  const a = funded(QR_REGTEST_BOOK);
  assert.equal(a.ledger.applyBlock([send(a.ledger, a.coins, a.alice, 0n, QR_REGTEST_BOOK).tx]).reason, 'levy_floor');
  const b = funded(QR_REGTEST_BOOK);
  assert.equal(b.ledger.applyBlock([send(b.ledger, b.coins, b.alice, LEVY_CAP_RHO + 1n, QR_REGTEST_BOOK).tx]).reason, 'levy_cap');
});

test('a book id names the network and its genesis', () => {
  const genesisA = H('emptyLeaf');
  const one = bookId('shear-testnet-q1', genesisA);
  assert.equal(one.length, 48);
  assert.ok(!one.equals(bookId('shear-v1', genesisA)));
  assert.ok(!one.equals(bookId('shear-testnet-q1', H('node', genesisA, genesisA))));
  assert.throws(() => bookId('', genesisA), /qr_book_name/);
});

test('attack: a transaction built for one network is refused on another', () => {
  const other = bookId('shear-testnet-q1', H('emptyLeaf'));
  const { ledger, alice, coins } = funded(QR_REGTEST_BOOK);
  const foreign = send(ledger, coins, alice, 100n, other).tx;
  assert.equal(ledger.applyBlock([foreign]).reason, 'spend_proof:binding');
  assert.equal(ledger.applyBlock([send(ledger, coins, alice, 100n, QR_REGTEST_BOOK).tx]).ok, true);
});

test('a dummy input is derived from the wallet key and the real input: a rebuilt spend shows the same nullifiers', () => {
  const { ledger, alice, coins } = funded(QR_REGTEST_BOOK, [5_000_000_000n, 7_000_000_000n]);
  const first = send(ledger, [coins[0]], alice, 100n, QR_REGTEST_BOOK, 1_000n);
  const again = send(ledger, [coins[0]], alice, 200n, QR_REGTEST_BOOK, 2_000n);
  assert.equal(first.witness.inputs[1].dummy, true);
  assert.deepEqual(publicInputs(again.tx, QR_REGTEST_BOOK).nfs, publicInputs(first.tx, QR_REGTEST_BOOK).nfs);
  const otherCoin = send(ledger, [coins[1]], alice, 100n, QR_REGTEST_BOOK);
  assert.ok(!publicInputs(otherCoin.tx, QR_REGTEST_BOOK).nfs[1].equals(publicInputs(first.tx, QR_REGTEST_BOOK).nfs[1]));
  // The replacement spends the same note, so only one of the two can be mined.
  assert.equal(ledger.applyBlock([first.tx]).ok, true);
  assert.equal(ledger.applyBlock([again.tx]).reason, 'double_spend');
});

test('a transaction with no real input cannot be built: it could not pay the levy', () => {
  const { ledger, alice } = funded(QR_REGTEST_BOOK);
  assert.throws(() => send(ledger, [], alice, 1n, QR_REGTEST_BOOK, 0n), /qr_build_inputs/);
});
