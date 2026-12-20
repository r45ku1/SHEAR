// The full cycle on the developer network (shear-regtest-q1) through a node whose proof verifier
// is the repo-built 128-bit Binius64 binary, at code rate 1/8 (C-843 item 4c): mine shares,
// claim the DINS credit, spend, lock in the Reserve, claim the locked return, vote, withdraw,
// and spend what came back. Every proof is made by the real prover and checked by a fresh
// verifier process; no clear-witness proof is taken. Transactions come from the shared builder
// kit and go in by the mempool; blocks go in by QNode.acceptBlock.
//
// The proof of work is real too (C-845): ShearHash-v3 over the 128-byte header, for every block
// and every share. Nothing in this run is a stand-in.
//
// Needs the ShearHash addon (crypto/native/shearhash.node), the built binary and a work folder
// (never a system temp folder):
//   QUILL_BINIUS_BIN=<shear-qr-binius-spend> QUILL_WORK_DIR=<folder> node --test regtest_e2e.test.mjs
// Both are required: a run without them fails, it does not skip.
import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdirSync, writeFileSync, readFileSync, readdirSync } from 'node:fs';
import { join } from 'node:path';
import { QNode } from '../../../qr/node.js';
import { biniusVerifiers, biniusProver, openProof, BINIUS_LOG_INV_RATE } from '../../../qr/binius.js';
import { QR_REGTEST, QR_REGTEST_NAME, QR_REGTEST_BOOK as BOOK, RHO_PER_SHE, RESERVE_LOCK_UNITS, SPEND_PROOF } from '../../../qr/params.js';
import { RESERVE_REGTEST as NET, periodReturnRho, reserveSettings } from '../../../qr/reserve.js';
import { POOL_FEE_RATES_BPS } from '../../../qr/share_dag.js';
import { spendCircuitInputs } from '../../../qr/spend_export.js';
import { publicInputs } from '../../../qr/tx.js';
import {
  walletKeys, honestNodeMiner, honestDagShare, honestQClaim, honestQTx, honestQLockTx, honestLockStates, honestQReserve, honestQBatch, attackQTx,
} from '../../../qr/tx_build.js';
import { shearHashPow } from '../../../qr/pow.js';
import { shearHash, setHashBackend, hashBackendKind } from '../../../shear_hash.js';
import { ASERT_HALFLIFE_MS, MIN_BITS } from '../../../qr/difficulty.js';
import { decodeHeader } from '../../../qr/block.js';
import { blockWork, tierWork, meetsWork } from '../../../qr/share_dag.js';
import { referenceProof, REFERENCE_SPEND_PROOF_BYTES, REFERENCE_LOCK_PROOF_BYTES, REFERENCE_CLAIM_PROOF_BYTES, REFERENCE_RESERVE_PROOF_BYTES, REFERENCE_BATCH_PROOF_BYTES } from '../../../qr/dev_kit.js';

const BIN = process.env.QUILL_BINIUS_BIN;
const WORK = process.env.QUILL_WORK_DIR;
const SHE = RHO_PER_SHE;

test('regtest end to end with the real prover: shares, DINS claim, spend, Reserve lock, stake claim, vote, withdraw', () => {
  assert.ok(BIN && WORK, 'QUILL_BINIUS_BIN and QUILL_WORK_DIR must be set');
  mkdirSync(WORK, { recursive: true, mode: 0o700 });
  assert.equal(BINIUS_LOG_INV_RATE, 3);
  assert.equal(SPEND_PROOF.logInvRate, 3);
  assert.equal(QR_REGTEST_NAME, 'shear-regtest-q1');
  assert.deepEqual(reserveSettings(QR_REGTEST_NAME), NET);

  const verifier = biniusVerifiers({ bin: BIN, workDir: WORK });
  const prover = biniusProver({ bin: BIN, workDir: WORK });
  const clock = { ms: 1_800_000_000_000n };
  const node = new QNode({
    book: BOOK,
    genesis: { id: QR_REGTEST.genesisId, bits: QR_REGTEST.genesisBits, timeMs: clock.ms },
    reserve: NET,
    verifiers: verifier.verifiers,
    proofBytes: verifier.proofBytes,
    proofWire: verifier.proofWire,
    shareHash: shearHashPow,
    now: () => clock.ms,
  });
  assert.equal(hashBackendKind(), 'native', 'the ShearHash addon is built');
  // The light JIT gives the same digest as the interpreter, faster.
  setHashBackend('jit');
  const { ledger } = node;
  const alice = walletKeys();
  const bob = walletKeys();
  const pool = walletKeys();
  const miner = honestNodeMiner({ node, keys: alice, clock });
  // The builder leaves the proof open; the real prover makes it from the built transaction.
  const real = (built) => prover.seal(built, BOOK);
  const coinOf = (note, addressIndex, index) => ({ keys: alice, note: { ...note, d: alice.address(addressIndex).d }, index });
  const send = (...txs) => {
    for (const tx of txs) assert.deepEqual(node.submitTx(tx), { ok: true });
    // A transaction offered now is held two blocks on at the soonest (R163): mine until it is.
    const mined = miner.mineIn(txs, { limit: ledger.blockBytesLimit() });
    assert.equal(mined.txs.length, txs.length);
    miner.settle();
    return { r: mined.r, at: txs.map((tx) => miner.placed(mined, tx)) };
  };
  const audit = () => assert.equal(ledger.credited + [...node.payout.pending.values()].reduce((a, b) => a + b, 0n), node.payout.paid);

  // The first block comes four hours late, so the target falls from 6 bits to the lowest, 4.
  miner.mine({ timeMs: clock.ms + 2n * ASERT_HALFLIFE_MS + 90_000n });
  // 1. Mine shares. Alice finds the blocks; bob's shares, some through a pool, ride in them.
  for (let i = 0; miner.credits.length < 24; i++) {
    const template = node.height > 0 ? { ...node.block(node.height).template } : null;
    const seats = template && i % 2 === 0 ? [honestDagShare({ dag: node.dag, keys: bob, tier: i % 5, template, ...(i % 6 === 0 ? { feeBps: POOL_FEE_RATES_BPS[i % 4], poolKeys: pool } : {}) })] : [];
    miner.mine({ seats });
  }
  audit();
  miner.settle();
  // Every block and every share so far met its target on the ShearHash of its own header.
  let sharesSeen = 0;
  for (let height = 2; height <= node.height; height++) {
    const stored = node.block(height);
    const h = decodeHeader(stored.header);
    assert.equal(h.bits, MIN_BITS);
    assert.ok(meetsWork(shearHash(stored.header), blockWork(h.bits)), `block ${height} meets its target on ShearHash`);
    for (const s of stored.shares) {
      assert.ok(meetsWork(shearHash(s.header), tierWork(s.coinbase.tier)), `a share of block ${height} meets its tier on ShearHash`);
      sharesSeen += 1;
    }
  }
  assert.ok(sharesSeen >= 8, `${sharesSeen} shares rode in blocks`);

  // 2. DINS claim: three claims of eight final shares each.
  const credits = miner.credits.splice(0, 24);
  const claims = [0, 1, 2].map((i) => real(honestQClaim({ ledger, shares: credits.slice(8 * i, 8 * i + 8), addr: alice.address(0).addr, fee: 10n, prove: openProof })));
  for (const c of claims) assert.equal(c.tx.proof.length, REFERENCE_CLAIM_PROOF_BYTES);
  const claimed = send(...claims.map((c) => c.tx));
  const coins = claims.map((c, i) => coinOf(c.note, 0, claimed.at[i].positions[0]));
  assert.equal(coins.reduce((sum, c) => sum + c.note.value, 0n), credits.reduce((sum, c) => sum + c.share.amount, 0n) - 30n);

  // 3. Spend: 2 SHE to bob, the change back.
  const pay = real(honestQTx({ ledger, inputs: [coins[0]], fee: 100n, outputs: [{ addr: bob.address(1).addr, value: 2n * SHE }, { addr: alice.address(2).addr, value: coins[0].note.value - 2n * SHE - 100n }], prove: openProof }));
  assert.equal(pay.tx.proof.length, REFERENCE_SPEND_PROOF_BYTES);

  // The verifier is the real one: no clear-witness proof, no proof of another transaction, no
  // changed proof, and no proof made at another code rate is taken.
  assert.equal(node.submitTx(attackQTx(pay.tx, 'proof', () => referenceProof(pay.witness, Buffer.alloc(48)))).ok, false);
  const other = real(honestQTx({ ledger, inputs: [coins[2]], fee: 100n, outputs: [{ addr: bob.address(1).addr, value: SHE }, { addr: alice.address(2).addr, value: coins[2].note.value - SHE - 100n }], prove: openProof }));
  assert.deepEqual(node.submitTx(attackQTx(pay.tx, 'proof', () => other.tx.proof)), { ok: false, reason: 'spend_proof:refused' });
  assert.equal(node.submitTx(attackQTx(pay.tx, 'proof', (p) => { const c = Buffer.from(p); c[c.length >> 1] ^= 1; return c; })).ok, false);
  assert.match(node.submitTx(attackQTx(pay.tx, 'fee', (f) => f + 1n)).reason, /^spend_proof:refused$/);
  const inputs = join(WORK, 'rate2.json');
  const rate2 = join(WORK, 'rate2.proof');
  writeFileSync(inputs, JSON.stringify(spendCircuitInputs(pay.tx, pay.witness, BOOK)));
  const made = spawnSync(BIN, ['prove', inputs, rate2, '2', 'sha384'], { encoding: 'utf8' });
  assert.match(`${made.stdout}`, /PROVE_OK zk=on suite=sha384 log_inv_rate=2/);
  assert.equal(node.submitTx(attackQTx(pay.tx, 'proof', () => readFileSync(rate2))).ok, false, 'a proof at code rate 1/4');
  // A proof at the right rate whose transcript, trees or both are SHA-256 (the Binius64 pin's
  // own hash; C-899): the node refuses each.
  for (const suite of ['sha256', 'sha384-tree-sha256-transcript', 'sha256-tree-sha384-transcript']) {
    const other = join(WORK, `${suite}.proof`);
    const p = spawnSync(BIN, ['prove', inputs, other, '3', suite], { encoding: 'utf8' });
    assert.ok(`${p.stdout}`.includes(`PROVE_OK zk=on suite=${suite} log_inv_rate=3\n`), `${p.stdout}${p.stderr}`);
    assert.deepEqual(node.submitTx(attackQTx(pay.tx, 'proof', () => readFileSync(other))), { ok: false, reason: 'spend_proof:refused' }, suite);
  }
  // A verifier that cannot run refuses: it never passes a proof it did not check.
  const broken = biniusVerifiers({ bin: join(WORK, 'no-such-binary'), workDir: WORK });
  assert.deepEqual(broken.verifiers.verifySpend(publicInputs(pay.tx, BOOK), pay.tx.proof), { ok: false, reason: 'verifier_error' });
  assert.deepEqual(verifier.verifiers.verifySpend(publicInputs(pay.tx, BOOK), pay.tx.proof), { ok: true });
  assert.equal(node.mempool.size, 0);

  const paid = send(pay.tx);
  const change = coinOf(pay.notes[1], 2, paid.at[0].positions[1]);

  // 4. Reserve lock: one lock of pi SHE, in epoch 0.
  const owner = alice.address(5);
  const lockTx = real(honestQLockTx({ ledger, inputs: [coins[1]], locks: 1, unit: 0, owner: owner.addr, changeAddr: alice.address(6).addr, fee: 100n, prove: openProof }));
  assert.equal(lockTx.tx.proof.length, REFERENCE_LOCK_PROOF_BYTES);
  const locked = send(lockTx.tx);
  const [first] = honestLockStates({ built: lockTx, positions: locked.at[0].lockPositions, terms: locked.r.lockTerms, keys: alice, d: owner.d });
  assert.deepEqual(ledger.liveByUnit, [1n, 0n]);
  const lockChange = coinOf(lockTx.change, 6, locked.at[0].positions[0]);

  // 5. Stake claim: once the lock's first period has ended.
  while ((ledger.lastEndedPeriod(0) ?? -1n) < first.lock.next) miner.mine();
  const stake = real(honestQReserve({ ledger, mode: 'claim', lock: first, addr: alice.address(7).addr, fee: 100n, prove: openProof }));
  assert.equal(stake.tx.proof.length, REFERENCE_RESERVE_PROOF_BYTES);
  assert.equal(stake.mint, periodReturnRho(RESERVE_LOCK_UNITS[0], NET.initialRateBps));
  const staked = send(stake.tx);
  assert.equal(ledger.reserveMinted, stake.mint);
  const afterClaim = { ...stake.next, index: staked.at[0].lockPositions[0] };

  // 6. Epoch 0 ends; the next lock deposit starts epoch 1. Its ballot counts the locks live from
  // epoch 0's cutoff on: the one lock live then, and the deposit that opened epoch 1 (1 + 1).
  while (!ledger.reserveEpoch().waiting) miner.mine();
  const second = real(honestQLockTx({ ledger, inputs: [coins[2]], locks: 1, unit: 1, owner: owner.addr, changeAddr: alice.address(6).addr, fee: 100n, prove: openProof }));
  const opened = send(second.tx);
  const [opener] = honestLockStates({ built: second, positions: opened.at[0].lockPositions, terms: opened.r.lockTerms, keys: alice, d: owner.d });
  assert.equal(ledger.reserveEpoch().epoch, 1);
  assert.deepEqual(ledger.liveByUnit, [1n, 1n]);

  // 7. Vote: the lock that opened the epoch votes up; the change note pays the levy. Three
  // votes can be cast: one of the lock of pi SHE, two of the lock of 5.17 SHE (C-1125).
  const vote = real(honestQReserve({ ledger, mode: 'vote', lock: opener, choice: 'up', input: change, addr: alice.address(8).addr, fee: 100n, prove: openProof }));
  const voted = send(vote.tx);
  assert.deepEqual(ledger.ballotCount(), { epoch: 1, live: 3n, up: 1, hold: 0, down: 0 });
  // A lock that has voted cannot be withdrawn until its ballot has closed (C-1223 P2): the
  // leaf the vote put back unlocks in epoch 2, and the real prover makes no proof for it now.
  const afterVote = { ...vote.next, index: voted.at[0].lockPositions[0] };
  assert.equal(afterVote.lock.unlock, 2n);
  assert.throws(() => real(honestQReserve({ ledger, mode: 'withdraw', lock: afterVote, addr: alice.address(9).addr, fee: 100n, prove: openProof })));

  // 8. Withdraw: the first lock, which has not voted, comes back as a note of pi SHE less the levy.
  const out = real(honestQReserve({ ledger, mode: 'withdraw', lock: afterClaim, addr: alice.address(9).addr, fee: 100n, prove: openProof }));
  const withdrawn = send(out.tx);
  assert.deepEqual(ledger.liveByUnit, [0n, 1n]);
  assert.equal(out.note.value, RESERVE_LOCK_UNITS[0] - 100n);
  const back = coinOf(out.note, 9, withdrawn.at[0].positions[0]);

  // 9. What came back spends: with the lock's change, as a wallet's batch of two under one proof.
  const batch = real(honestQBatch({
    ledger,
    spends: [
      { inputs: [back], fee: 100n, outputs: [{ addr: bob.address(2).addr, value: SHE }, { addr: alice.address(3).addr, value: back.note.value - SHE - 100n }] },
      { inputs: [lockChange], fee: 100n, outputs: [{ addr: bob.address(3).addr, value: SHE }, { addr: alice.address(4).addr, value: lockChange.note.value - SHE - 100n }] },
    ],
    prove: openProof,
  }));
  assert.equal(batch.batch.proof.length, REFERENCE_BATCH_PROOF_BYTES[2]);
  send(batch.batch);

  audit();
  assert.equal(node.mempool.size, 0);
  assert.ok(node.height > NET.epochBlocks);
  // Nothing of a witness is left in the work folder.
  assert.deepEqual(readdirSync(WORK).filter((f) => /^(prove|verify)-/.test(f)), []);
  console.log(`E2E_MEASURE height=${node.height} proofs_made=${prover.made} verifications=${verifier.runs} credited=${ledger.credited} paid=${node.payout.paid}`);
});
