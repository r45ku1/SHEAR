// The clear-witness reference proofs are a developer-network test tool (review finding P2-2).
// They live in the test kit (qr/dev_kit.js), not in the builder kit a wallet or a node loads
// (qr/tx_build.js), and a ledger refuses a clear-witness verifier on any book but regtest's.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readdirSync, readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';
import { QLedger, CLEAR_WITNESS } from './qr/ledger.js';
import { RESERVE_REGTEST } from './qr/reserve.js';
import { H } from './qr/suite.js';
import { QR_REGTEST_BOOK, QR_NETWORKS, bookId } from './qr/params.js';
import { publicInputs } from './qr/tx.js';
import { batchPublicInputs } from './qr/batch.js';
import * as build from './qr/tx_build.js';
import * as dev from './qr/dev_kit.js';

const here = dirname(fileURLToPath(import.meta.url));
const SHE = 100_000_000_000n;

test('the builder kit a wallet loads holds no clear-witness proof or verifier, and builds nothing without a prover', () => {
  assert.deepEqual(Object.keys(build).filter((name) => /reference/i.test(name)), []);
  const source = readFileSync(join(here, 'qr', 'tx_build.js'), 'utf8');
  assert.equal(/reference/i.test(source), false, 'not by any name');
  // No prover is assumed: a wallet names the real one.
  const ledger = new QLedger({ verifySpend: dev.referenceVerifySpend, verifyClaim: dev.referenceVerifyClaim, proofBytes: dev.referenceProofBytes, book: QR_REGTEST_BOOK, reserve: RESERVE_REGTEST });
  const alice = build.walletKeys();
  assert.throws(() => build.honestFunding({ ledger, keys: alice, values: [SHE] }), /qr_build_prove/);
  const [coin] = dev.honestFunding({ ledger, keys: alice, values: [5n * SHE] });
  const out = [{ addr: alice.address(1).addr, value: 3n * SHE }, { addr: alice.address(2).addr, value: 2n * SHE - 100n }];
  assert.throws(() => build.honestQTx({ ledger, inputs: [coin], outputs: out, fee: 100n }), /qr_build_prove/);
  assert.throws(() => build.honestQLockTx({ ledger, inputs: [coin], locks: 1, owner: alice.address(5).addr, changeAddr: alice.address(6).addr, fee: 100n }), /qr_build_prove/);
  assert.throws(() => build.honestQBatch({ ledger, spends: [{ inputs: [coin], outputs: out, fee: 100n }, { inputs: [], outputs: [], fee: 100n }] }), /qr_build_prove/);
  // With the test kit the same call builds a transaction the regtest ledger takes.
  const { tx } = dev.honestQTx({ ledger, inputs: [coin], outputs: out, fee: 100n });
  assert.equal(ledger.applyBlock([tx]).ok, true);
});

test('no rule, wallet or node module loads the test kit', () => {
  const dir = join(here, 'qr');
  const files = readdirSync(dir).filter((f) => f.endsWith('.js') && f !== 'dev_kit.js');
  assert.ok(files.includes('ledger.js') && files.includes('tx_build.js'));
  for (const f of files) assert.equal(/dev_kit/.test(readFileSync(join(dir, f), 'utf8')), false, f);
  // Nor anything from the folder of developer-network tools, which load it (crypto/qr_dev).
  for (const f of files.concat('dev_kit.js')) assert.equal(/qr_dev\//.test(readFileSync(join(dir, f), 'utf8')), false, f);
  assert.ok(readdirSync(join(here, 'qr_dev')).includes('regtest_node_proc.js'));
});

test('a ledger refuses a clear-witness verifier on any book but the developer network\'s', () => {
  const verifiers = {
    verifySpend: dev.referenceVerifySpend, verifyLock: dev.referenceVerifyLock, verifyBatch: dev.referenceVerifyBatch,
    verifyClaim: dev.referenceVerifyClaim, verifyReserve: dev.referenceVerifyReserve, proofBytes: dev.referenceProofBytes,
  };
  for (const f of Object.values(verifiers)) assert.equal(f[CLEAR_WITNESS], true);
  const real = () => ({ ok: false, reason: 'refused' });
  const network = bookId(QR_NETWORKS.testnet.name, H('emptyLeaf'));
  assert.equal(new QLedger({ ...verifiers, book: QR_REGTEST_BOOK, reserve: RESERVE_REGTEST }).height, 0);
  assert.throws(() => new QLedger({ ...verifiers, book: network, reserve: RESERVE_REGTEST }), /qr_ledger_clear_witness/);
  // Each one alone is enough to refuse.
  for (const name of Object.keys(verifiers)) {
    assert.throws(() => new QLedger({ verifySpend: real, [name]: verifiers[name], book: network, reserve: RESERVE_REGTEST }), /qr_ledger_clear_witness/, name);
  }
  // A verifier that is not a clear-witness one is not taken either: a network takes the
  // Binius64 verifiers and nothing else (crypto/qr_pow.test.js).
  assert.throws(() => new QLedger({ verifySpend: real, verifyLock: real, book: network, reserve: RESERVE_REGTEST }), /qr_ledger_real_verifier/);
});

test('a builder that is given a ledger builds for that ledger\'s own book, never for regtest by default', () => {
  const ledger = new QLedger({ verifySpend: dev.referenceVerifySpend, verifyClaim: dev.referenceVerifyClaim, proofBytes: dev.referenceProofBytes, book: QR_REGTEST_BOOK, reserve: RESERVE_REGTEST });
  const alice = build.walletKeys();
  const [coin, second] = dev.honestFunding({ ledger, keys: alice, values: [5n * SHE, 5n * SHE] });
  const out = [{ addr: alice.address(1).addr, value: 3n * SHE }, { addr: alice.address(2).addr, value: 2n * SHE - 100n }];
  // The same notes seen through a ledger of another network.
  const network = bookId(QR_NETWORKS.testnet.name, H('emptyLeaf'));
  const elsewhere = { book: network, tree: ledger.tree, newestAnchor: () => ledger.newestAnchor() };
  const { tx } = dev.honestQTx({ ledger: elsewhere, inputs: [coin], outputs: out, fee: 100n });
  assert.equal(dev.referenceVerifySpend(publicInputs(tx, network), tx.proof).ok, true, 'bound to the ledger\'s book');
  assert.equal(dev.referenceVerifySpend(publicInputs(tx, QR_REGTEST_BOOK), tx.proof).ok, false, 'not to regtest');
  const { batch } = dev.honestQBatch({ ledger: elsewhere, spends: [{ inputs: [coin], outputs: out, fee: 100n }, { inputs: [second], outputs: out, fee: 100n }] });
  assert.equal(dev.referenceVerifyBatch(batchPublicInputs(batch, network), batch.proof).ok, true);
  assert.equal(dev.referenceVerifyBatch(batchPublicInputs(batch, QR_REGTEST_BOOK), batch.proof).ok, false);
  // A book named in the call still wins, and a bare tree (a circuit test) is regtest's.
  const named = dev.honestQTx({ ledger: elsewhere, book: QR_REGTEST_BOOK, inputs: [coin], outputs: out, fee: 100n }).tx;
  assert.equal(dev.referenceVerifySpend(publicInputs(named, QR_REGTEST_BOOK), named.proof).ok, true);
  const bare = dev.honestQTx({ tree: ledger.tree, inputs: [coin], outputs: out, fee: 100n }).tx;
  assert.equal(dev.referenceVerifySpend(publicInputs(bare, QR_REGTEST_BOOK), bare.proof).ok, true);
});
