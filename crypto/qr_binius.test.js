// The real verifier's wiring (C-843 item 4c), as far as it can be checked without the binary:
// the public half a verifier writes comes from the ledger's public inputs alone and is the same
// file the prover's side names, the code rate is pinned, and the verifier fails closed. The
// real-prover run is crypto/native/qr/binius-spend/regtest_e2e.test.mjs.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, writeFileSync, mkdirSync, readdirSync, rmSync, statSync, existsSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';
import { QLedger } from './qr/ledger.js';
import { QR_REGTEST_BOOK as BOOK, RHO_PER_SHE, SPEND_PROOF } from './qr/params.js';
import { RESERVE_REGTEST as NET } from './qr/reserve.js';
import { publicInputs } from './qr/tx.js';
import { lockPublicInputs } from './qr/lock.js';
import { batchPublicInputs } from './qr/batch.js';
import { claimPublicInputs } from './qr/dins.js';
import { reservePublicInputs } from './qr/reserve_tx.js';
import {
  spendCircuitInputs, lockCircuitInputs, batchCircuitInputs, claimCircuitInputs, reserveCircuitInputs,
  spendCircuitPublic, lockCircuitPublic, batchCircuitPublic, claimCircuitPublic, reserveCircuitPublic,
} from './qr/spend_export.js';
import { biniusVerifiers, biniusProver, openProof, BINIUS_LOG_INV_RATE, BINIUS_HASH_SUITE, BINIUS_MAX_PROOF_BYTES } from './qr/binius.js';
import { domainByte } from './qr/suite.js';
import {
  walletKeys, honestFunding, settleLedger, honestShare, honestQTx, honestQClaim, honestQLockTx, honestLockStates, honestQReserve, honestQBatch,
  referenceVerifySpend, referenceVerifyLock, referenceVerifyBatch, referenceVerifyClaim, referenceVerifyReserve, referenceProofBytes,
} from './qr/dev_kit.js';

const SHE = RHO_PER_SHE;
const here = dirname(fileURLToPath(import.meta.url));

// This file's own folder for stub binaries and work files: under QUILL_WORK_DIR when a runner
// names one, beside this file otherwise. Never a system temp folder. Removed at the end.
const WORK = join(process.env.QUILL_WORK_DIR ?? here, `.qr-binius-unit-${process.pid}`);
const RUN = join(WORK, 'run');
test.after(() => rmSync(WORK, { recursive: true, force: true }));
let stubs = 0;
// A stand-in for the prover binary: a shell script. $1 mode, $2 inputs file, $3 proof file,
// $4 rate, $5 hash suite.
function stub(script) {
  mkdirSync(join(WORK, 'stubs'), { recursive: true, mode: 0o700 });
  const path = join(WORK, 'stubs', `stub-${stubs++}.sh`);
  writeFileSync(path, `#!/bin/sh\n${script}\n`, { mode: 0o700 });
  return path;
}
function aSpend() {
  const ledger = new QLedger({ verifySpend: referenceVerifySpend, verifyClaim: referenceVerifyClaim, proofBytes: referenceProofBytes, book: BOOK, reserve: NET });
  const alice = walletKeys();
  const [coin] = honestFunding({ ledger, keys: alice, values: [5n * SHE] });
  const spend = honestQTx({ ledger, inputs: [coin], fee: 100n, outputs: [{ addr: alice.address(1).addr, value: SHE }, { addr: alice.address(2).addr, value: coin.note.value - SHE - 100n }] });
  return { ...spend, pub: publicInputs(spend.tx, BOOK) };
}
const left = () => (existsSync(RUN) ? readdirSync(RUN) : []);

test('the public half a verifier writes comes from the public inputs alone, for every shape', () => {
  const ledger = new QLedger({
    verifySpend: referenceVerifySpend, verifyLock: referenceVerifyLock, verifyBatch: referenceVerifyBatch, verifyClaim: referenceVerifyClaim,
    verifyReserve: referenceVerifyReserve, proofBytes: referenceProofBytes, book: BOOK, reserve: NET,
  });
  const alice = walletKeys();
  const coins = honestFunding({ ledger, keys: alice, values: [30n * SHE, 30n * SHE, 5n * SHE, 5n * SHE] });
  const out = (coin) => [{ addr: alice.address(1).addr, value: SHE }, { addr: alice.address(2).addr, value: coin.note.value - SHE - 100n }];

  const spend = honestQTx({ ledger, inputs: [coins[2]], fee: 100n, outputs: out(coins[2]) });
  assert.deepEqual(spendCircuitPublic(publicInputs(spend.tx, BOOK)), spendCircuitInputs(spend.tx, null, BOOK));
  // Nothing of a witness is in it.
  const withWitness = spendCircuitInputs(spend.tx, spend.witness, BOOK);
  assert.deepEqual(Object.keys(withWitness).filter((k) => !Object.hasOwn(spendCircuitPublic(publicInputs(spend.tx, BOOK)), k)), ['inputs', 'outputs']);

  const batch = honestQBatch({ ledger, spends: [{ inputs: [coins[2]], fee: 100n, outputs: out(coins[2]) }, { inputs: [coins[3]], fee: 100n, outputs: out(coins[3]) }] });
  assert.deepEqual(batchCircuitPublic(batchPublicInputs(batch.batch, BOOK)), batchCircuitInputs(batch.batch, null, BOOK));

  const owner = alice.address(5);
  const lock = honestQLockTx({ ledger, inputs: coins.slice(0, 2), locks: 2, unit: 0, owner: owner.addr, changeAddr: alice.address(6).addr, fee: 100n });
  assert.deepEqual(lockCircuitPublic(lockPublicInputs(lock.tx, BOOK)), lockCircuitInputs(lock.tx, null, BOOK));

  const made = honestShare({ keys: alice, amount: 9n * SHE });
  const mined = ledger.applyBlock([lock.tx], [made.credit]);
  assert.equal(mined.ok, true, mined.reason);
  settleLedger(ledger);
  const claim = honestQClaim({ ledger, shares: [{ share: made.share, index: mined.credits[0] }], addr: alice.address(1).addr, fee: 5n });
  assert.deepEqual(claimCircuitPublic(claimPublicInputs(claim.tx, BOOK)), claimCircuitInputs(claim.tx, null, BOOK));

  const held = honestLockStates({ built: lock, positions: mined.lockPositions[0], terms: mined.lockTerms, keys: alice, d: owner.d });
  while (ledger.height < NET.epochBlocks) assert.equal(ledger.applyBlock([]).ok, true);
  const modes = [
    honestQReserve({ ledger, mode: 'claim', lock: held[0], addr: alice.address(7).addr, fee: 100n }),
    honestQReserve({ ledger, mode: 'withdraw', lock: held[1], addr: alice.address(7).addr, fee: 100n }),
  ];
  for (const r of modes) {
    assert.deepEqual(reserveCircuitPublic(reservePublicInputs(r.tx, BOOK, r.mint)), reserveCircuitInputs(r.tx, null, BOOK, r.mint));
  }
});

test('the code rate is pinned at 1/8 and is no parameter of the verifier or the prover', () => {
  assert.equal(BINIUS_LOG_INV_RATE, 3);
  assert.equal(SPEND_PROOF.logInvRate, 3);
  assert.equal(SPEND_PROOF.securityBits, 128);
  // The proof's own trees and transcript are SHA-384, as every hash of the chain (C-888).
  assert.equal(BINIUS_HASH_SUITE, 'sha384');
  assert.equal(domainByte('proofNode'), 0x29);
  const main = readFileSync(new URL('./native/qr/binius-spend/src/main.rs', import.meta.url), 'utf8');
  assert.ok(main.includes('const PROOF_NODE_DOMAIN: u8 = 0x29;'));
  assert.throws(() => biniusVerifiers({ bin: 'x', workDir: 'y', logInvRate: 2 }), /qr_binius_setup/);
  assert.throws(() => biniusProver({ bin: 'x', workDir: 'y', rate: 2 }), /qr_binius_setup/);
  // No default binary and no default folder: both are named, never a system temp folder.
  assert.throws(() => biniusVerifiers({ bin: 'x' }), /qr_binius_setup/);
  assert.throws(() => biniusVerifiers({ workDir: 'y' }), /qr_binius_setup/);
  assert.throws(() => biniusVerifiers(), /qr_binius_setup/);
  const source = readFileSync(join(here, 'qr', 'binius.js'), 'utf8');
  assert.equal(/tmpdir|\/tmp\b/.test(source), false);
  assert.equal(/reference|dev_kit/i.test(source), false, 'the real verifier knows nothing of clear-witness proofs');
  assert.equal(/reference|dev_kit|clear.witness/i.test(readFileSync(join(here, 'qr', 'node.js'), 'utf8').replace(/CLEAR_WITNESS/g, '')), false);
  assert.equal(openProof(), null);
});

test('the verifier fails closed before any process starts: no proof, an oversized proof, public inputs of another shape', () => {
  const v = biniusVerifiers({ bin: join(here, 'no-such-binary'), workDir: RUN });
  const ledger = new QLedger({
    verifySpend: referenceVerifySpend, verifyClaim: referenceVerifyClaim, proofBytes: referenceProofBytes, book: BOOK, reserve: NET,
  });
  const alice = walletKeys();
  const [coin] = honestFunding({ ledger, keys: alice, values: [5n * SHE] });
  const spend = honestQTx({ ledger, inputs: [coin], fee: 100n, outputs: [{ addr: alice.address(1).addr, value: SHE }, { addr: alice.address(2).addr, value: coin.note.value - SHE - 100n }] });
  const pub = publicInputs(spend.tx, BOOK);
  // A clear-witness proof is an object, not bytes: refused before any process is started.
  assert.deepEqual(v.verifiers.verifySpend(pub, spend.tx.proof), { ok: false, reason: 'no_proof' });
  assert.deepEqual(v.verifiers.verifySpend(pub, undefined), { ok: false, reason: 'no_proof' });
  assert.deepEqual(v.verifiers.verifySpend(pub, Buffer.alloc(0)), { ok: false, reason: 'no_proof' });
  assert.deepEqual(v.verifiers.verifySpend(pub, Buffer.alloc(BINIUS_MAX_PROOF_BYTES + 1)), { ok: false, reason: 'proof_size' });
  assert.equal(v.runs, 0);
  assert.equal(v.proofBytes(spend.tx.proof), null);
  assert.equal(v.proofBytes(Buffer.alloc(7)), 7);
  // Public inputs of another shape cannot be written as this shape's public half.
  assert.deepEqual(v.verifiers.verifyLock(pub, Buffer.alloc(64, 1)), { ok: false, reason: 'public_inputs' });
  assert.deepEqual(v.verifiers.verifyBatch(pub, Buffer.alloc(64, 1)), { ok: false, reason: 'public_inputs' });
});

test('the work folder is private: made for its owner alone, and one that others can open is refused', () => {
  const fresh = join(WORK, 'fresh', 'folder');
  biniusVerifiers({ bin: 'x', workDir: fresh });
  assert.equal(statSync(fresh).mode & 0o777, 0o700);
  for (const mode of [0o755, 0o750, 0o770, 0o701, 0o777]) {
    const open = join(WORK, `open-${mode.toString(8)}`);
    mkdirSync(open, { recursive: true, mode });
    assert.equal(statSync(open).mode & 0o777, mode & ~process.umask());
    if ((statSync(open).mode & 0o077) === 0) continue;
    assert.throws(() => biniusVerifiers({ bin: 'x', workDir: open }), /qr_binius_workdir/, mode.toString(8));
    assert.throws(() => biniusProver({ bin: 'x', workDir: open }), /qr_binius_workdir/, mode.toString(8));
  }
  const file = join(WORK, 'a-file');
  writeFileSync(file, 'x');
  assert.throws(() => biniusVerifiers({ bin: 'x', workDir: file }), /qr_binius_workdir/);
  // A refused setup makes nothing: the argument check comes first.
  assert.throws(() => biniusVerifiers({ bin: 'x', workDir: join(WORK, 'never'), logInvRate: 2 }), /qr_binius_setup/);
  assert.equal(existsSync(join(WORK, 'never')), false);
  for (const timeoutMs of [0, -1, 1.5, '5', 10_000_000]) assert.throws(() => biniusVerifiers({ bin: 'x', workDir: RUN, timeoutMs }), /qr_binius_setup/);

  // Work files a killed process left behind go when the folder is next set up (C-847 item 6):
  // those named for a process that is gone. A live process's files and other files stay.
  const sweep = join(WORK, 'sweep');
  mkdirSync(sweep, { recursive: true, mode: 0o700 });
  let gone = 4_000_000;
  const alive = (pid) => {
    try {
      process.kill(pid, 0);
      return true;
    } catch (e) {
      return e.code === 'EPERM';
    }
  };
  while (alive(gone)) gone -= 1;
  const tag = 'ab'.repeat(8);
  // (A file of this process that no check is using is a left-over too: a program that is
  // always process 1, in a container, has the same number every start.)
  const left = [`verify-${gone}-${tag}.json`, `verify-${gone}-${tag}.proof`, `prove-${gone}-${tag}.json`, `prove-${gone}-${tag}.proof`, `prove-${process.pid}-${tag}.proof`];
  const kept = [`verify-${process.ppid}-${tag}.json`, `verify-${gone}-short.json`, `notes-${gone}-${tag}.json`, 'other.txt'];
  for (const f of [...left, ...kept]) writeFileSync(join(sweep, f), 'x');
  biniusVerifiers({ bin: 'x', workDir: sweep });
  assert.deepEqual(readdirSync(sweep).sort(), [...kept].sort());
});

test('the verifier takes one exact verdict line from a process that ended by itself; anything else is a verifier error', () => {
  const { pub } = aSpend();
  const proof = Buffer.alloc(64, 7);
  const verdict = (script, more = {}) => {
    const v = biniusVerifiers({ bin: stub(script), workDir: RUN, ...more });
    const r = v.verifiers.verifySpend(pub, proof);
    assert.equal(v.runs, 1);
    assert.deepEqual(left(), [], `files left after: ${script}`);
    return r;
  };
  const error = { ok: false, reason: 'verifier_error' };
  assert.deepEqual(verdict('echo VERIFY_OK'), { ok: true });
  assert.deepEqual(verdict('echo verify_ms=3; echo VERIFY_OK'), { ok: true });
  assert.deepEqual(verdict('echo "VERIFY_REFUSED bad proof"; exit 1'), { ok: false, reason: 'refused' });
  // Not the verdict of a process that ended by itself with the matching exit code.
  assert.deepEqual(verdict('echo VERIFY_OK; exit 1'), error, 'ok line, exit 1');
  assert.deepEqual(verdict('echo VERIFY_OK; exit 3'), error, 'ok line, exit 3');
  assert.deepEqual(verdict('echo "VERIFY_REFUSED x"; exit 0'), error, 'refused line, exit 0');
  assert.deepEqual(verdict('echo "VERIFY_REFUSED x"; exit 2'), error, 'refused line, exit 2');
  assert.deepEqual(verdict('exit 0'), error, 'no output');
  assert.deepEqual(verdict('exit 1'), error, 'exit 1 and no verdict');
  assert.deepEqual(verdict('echo VERIFY_OK; kill -9 $$'), error, 'killed');
  assert.deepEqual(verdict('echo VERIFY_OK; kill -TERM $$'), error, 'terminated');
  // Not the exact line, on standard output, whole.
  assert.deepEqual(verdict('printf VERIFY_O'), error, 'cut short');
  assert.deepEqual(verdict('printf VERIFY_OK'), error, 'a line that never ended');
  assert.deepEqual(verdict('echo VERIFY_OK_NOT'), error);
  assert.deepEqual(verdict('echo "x VERIFY_OK"'), error);
  assert.deepEqual(verdict('echo " VERIFY_OK"'), error);
  assert.deepEqual(verdict('echo VERIFY_OK >&2'), error, 'on standard error');
  assert.deepEqual(verdict('echo VERIFY_OK; echo "VERIFY_REFUSED x"'), error, 'both verdicts');
  assert.deepEqual(verdict('echo VERIFY_OK; echo VERIFY_OK'), error, 'two verdicts');
  // More output than a verifier ever prints.
  assert.deepEqual(verdict('head -c 3000000 /dev/zero | tr "\\000" a; echo; echo VERIFY_OK'), error, 'too much output');
  // A verifier that does not end is killed, and that is no verdict.
  const t = Date.now();
  assert.deepEqual(verdict('exec sleep 30', { timeoutMs: 300 }), error, 'timeout');
  assert.ok(Date.now() - t < 10_000, 'the verifier was stopped at its timeout');
  // No binary at all.
  assert.deepEqual(verdict('exit 0', { bin: join(WORK, 'no-such-binary') }), error);
});

test('the verifier process is given the public half and the proof in private files, at the pinned rate', () => {
  const { pub } = aSpend();
  const proof = Buffer.alloc(64, 7);
  const bin = stub('stat -c %a "$2" "$3" > "$0.seen"; echo "$1 $4 $5 $#" >> "$0.seen"; cat "$2" > "$0.inputs"; cmp -s "$3" "$0.proof" && echo VERIFY_OK');
  writeFileSync(`${bin}.proof`, proof);
  const v = biniusVerifiers({ bin, workDir: RUN });
  assert.deepEqual(v.verifiers.verifySpend(pub, proof), { ok: true });
  assert.equal(readFileSync(`${bin}.seen`, 'utf8'), '600\n600\nverify 3 sha384 5\n');
  assert.deepEqual(JSON.parse(readFileSync(`${bin}.inputs`, 'utf8')), spendCircuitPublic(pub));
  assert.deepEqual(left(), []);
});

test('the prover writes the witness to a private file and removes it whatever the prover does', () => {
  const { tx, witness } = aSpend();
  const prove = (script, more = {}) => {
    const p = biniusProver({ bin: stub(script), workDir: RUN, ...more });
    try {
      return p.spend(tx, witness, BOOK);
    } finally {
      assert.deepEqual(left(), [], `files left after: ${script}`);
    }
  };
  const ok = 'echo "PROVE_OK zk=on suite=sha384 log_inv_rate=3"';
  const bin = stub(`stat -c %a "$2" > "$0.seen"; echo "$1 $4 $5 $#" >> "$0.seen"; grep -c '"inputs"' "$2" >> "$0.seen"; printf proof-bytes > "$3"; ${ok}`);
  const p = biniusProver({ bin, workDir: RUN });
  assert.deepEqual(p.spend(tx, witness, BOOK), Buffer.from('proof-bytes'));
  assert.equal(p.made, 1);
  assert.equal(readFileSync(`${bin}.seen`, 'utf8'), '600\nprove 3 sha384 5\n1\n');
  assert.deepEqual(left(), []);

  assert.throws(() => prove('echo "WITNESS_REFUSED no"; exit 2'), /qr_prove_refused/);
  assert.throws(() => prove(ok), /qr_prove_failed/, 'no proof file');
  assert.throws(() => prove(`: > "$3"; ${ok}`), /qr_prove_failed/, 'an empty proof');
  assert.throws(() => prove(`printf x > "$3"; ${ok}; exit 1`), /qr_prove_failed/, 'exit 1');
  assert.throws(() => prove('printf x > "$3"; echo "PROVE_OK zk=off suite=sha384 log_inv_rate=3"'), /qr_prove_failed/, 'not zero knowledge');
  assert.throws(() => prove('printf x > "$3"; echo "PROVE_OK zk=on suite=sha256 log_inv_rate=3"'), /qr_prove_failed/, 'another hash');
  assert.throws(() => prove('printf x > "$3"; echo "PROVE_OK zk=on suite=sha384 log_inv_rate=2"'), /qr_prove_failed/, 'another rate');
  assert.throws(() => prove(`printf x > "$3"; ${ok}; kill -9 $$`), /qr_prove_failed/, 'killed');
  assert.throws(() => prove('printf x > "$3"; exec sleep 30', { timeoutMs: 300 }), /qr_prove_failed/, 'timeout');
  assert.throws(() => prove('exit 0', { bin: join(WORK, 'no-such-binary') }), /qr_prove_failed/);
});

// Lanes C-1161, nits. The programs a wallet ships carry no symbols, the Android builds use the
// pinned NDK unless another is named, and the prover's own notes say how many shares a claim holds.
// The symbols come off in the scripts that build what a wallet ships, not in the release profile:
// the Sentinel pack builds the same prover as its proof verifier and scans it at the x86-64
// baseline function by function, by name (sentinel/pack/build_linux.sh, scripts/isa_scan.py).
test('the shipped prover and wallet library are built without symbols, with the pinned NDK', () => {
  const at = (p) => readFileSync(new URL(p, import.meta.url), 'utf8');
  for (const crate of ['binius-spend', 'wallet']) {
    const toml = at(`./native/qr/${crate}/Cargo.toml`);
    assert.doesNotMatch(toml.slice(toml.indexOf('[profile.release]')), /^strip\b/m, `${crate}: a plain build keeps its names for the scan`);
    const android = at(`./native/qr/${crate}/build-android-arm64.sh`);
    assert.ok(android.includes('SHEAR_NDK_PIN="${SHEAR_NDK_PIN:-r27d}"'), crate);
    const strip = android.indexOf('export CARGO_PROFILE_RELEASE_STRIP=symbols\n');
    assert.ok(strip > 0 && strip < android.indexOf('cargo build --release --locked'), `${crate}: the Android build strips`);
  }
  const main = at('./native/qr/binius-spend/src/main.rs');
  assert.ok(main.includes('is a DINS claim: 26 share slots'));
  assert.ok(!main.includes('claim: 8 share slots'));
});

