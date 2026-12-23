// Quantum-resistant node: the real proof verifier and prover (docs/qr/QR-DESIGN.md section 28).
// The repo-built Binius64 binary (crypto/native/qr/binius-spend, 128-bit build) is run as a
// fresh process for every proof, at code rate 1/8. The verifier is handed the public inputs the
// ledger worked out and the proof bytes, and nothing of a witness. It fails closed: a proof it
// cannot check is refused. A verdict is one exact line on the standard output of a process that
// ended by itself with the matching exit code; a verifier that was killed, timed out, could not
// start or said anything else gives `verifier_error`, which is no verdict on the proof.
import { spawnSync } from 'node:child_process';
import { mkdirSync, writeFileSync, readFileSync, rmSync, statSync, readdirSync } from 'node:fs';
import { join } from 'node:path';
import { randomBytes } from 'node:crypto';
import { SPEND_PROOF } from './params.js';
import { REAL_VERIFIER } from './ledger.js';
import { QLOCK_KIND } from './lock.js';
import { QCLAIM_KIND } from './dins.js';
import { QRESERVE_KIND } from './reserve_tx.js';
import {
  spendCircuitPublic, lockCircuitPublic, batchCircuitPublic, claimCircuitPublic, reserveCircuitPublic,
  spendCircuitInputs, lockCircuitInputs, batchCircuitInputs, claimCircuitInputs, reserveCircuitInputs,
} from './spend_export.js';

// The code rate is pinned: 1/8 (log 3), the setting every measured size and the 128-bit
// security figure belong to. It is not a parameter of a node or a wallet.
export const BINIUS_LOG_INV_RATE = 3;
if (SPEND_PROOF.logInvRate !== BINIUS_LOG_INV_RATE) throw new Error('qr_binius_rate');
// The proof's own hashes, the Merkle trees it opens and the transcript its challenges are
// drawn from, are SHA-384 like every hash of the chain (owner ruling C-888; QR-DESIGN
// section 6). The Binius64 pin ships SHA-256 for both; a checker takes SHA-384 alone.
export const BINIUS_HASH_SUITE = 'sha384';
// No proof of any shape is larger than this (the largest measured is 550,720 bytes, a batch
// of 8 spends, with the proof's hashes over SHA-384; 421,024 and a limit of 524,288 before).
export const BINIUS_MAX_PROOF_BYTES = 655_360;

// A verifier that has not ended after this long is killed, and that is no verdict.
export const BINIUS_VERIFY_TIMEOUT_MS = 120_000;
export const BINIUS_PROVE_TIMEOUT_MS = 600_000;
const TIMEOUT_MAX_MS = 3_600_000;
// The binary prints a few short lines. More than this is not its output.
const OUTPUT_MAX_BYTES = 1 << 20;

function processAlive(pid) {
  try {
    process.kill(pid, 0);
    return true;
  } catch (e) {
    // No such process: gone. Not allowed to signal it: it is there.
    return e.code === 'EPERM';
  }
}

function setup({ bin, workDir, timeoutMs, ...other } = {}, defaultTimeoutMs) {
  // Both are named by the caller: no default binary, no system temp folder.
  if (typeof bin !== 'string' || bin.length === 0 || typeof workDir !== 'string' || workDir.length === 0 || Object.keys(other).length > 0) throw new Error('qr_binius_setup');
  if (timeoutMs !== undefined && (!Number.isSafeInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > TIMEOUT_MAX_MS)) throw new Error('qr_binius_setup');
  const timeout = timeoutMs ?? defaultTimeoutMs;
  // The work folder is this user's alone: made that way if it is not there, refused if anyone
  // else can open it. (Windows keeps no such mode bits; there the folder's own access list is
  // the operator's.)
  try {
    mkdirSync(workDir, { recursive: true, mode: 0o700 });
    const st = statSync(workDir);
    if (!st.isDirectory()) throw new Error('not a folder');
    if (process.platform !== 'win32' && ((st.mode & 0o077) !== 0 || st.uid !== process.getuid())) throw new Error('not private');
  } catch {
    throw new Error('qr_binius_workdir');
  }
  // What a process that was killed in the middle of a call left behind: its file pairs carry
  // its process id. Those of a process that is gone are removed; nothing else is touched.
  try {
    for (const f of readdirSync(workDir)) {
      const m = /^(?:prove|verify)-(\d+)-[0-9a-f]{16}\.(?:json|proof)$/.exec(f);
      if (!m || Number(m[1]) === process.pid || processAlive(Number(m[1]))) continue;
      rmSync(join(workDir, f), { force: true });
    }
  } catch {
    // The sweep is housekeeping: a file that cannot be listed or removed stops nothing.
  }
  // One process, no shell, with a time limit and an output limit. `exited` is true only for a
  // process that ended by itself; `lines` are the whole lines of its standard output.
  const run = (mode, inputs, proof) => {
    const r = spawnSync(bin, [mode, inputs, proof, String(BINIUS_LOG_INV_RATE), BINIUS_HASH_SUITE], {
      encoding: 'utf8', shell: false, timeout, killSignal: 'SIGKILL', maxBuffer: OUTPUT_MAX_BYTES, windowsHide: true, stdio: ['ignore', 'pipe', 'pipe'],
    });
    const exited = !r.error && r.signal === null && Number.isInteger(r.status);
    return { exited, code: r.status, lines: exited && typeof r.stdout === 'string' ? r.stdout.split('\n').slice(0, -1) : [] };
  };
  // A file pair of this process alone, removed when the call ends. Each file is new and
  // readable by this user only.
  const files = (what) => {
    const base = join(workDir, `${what}-${process.pid}-${randomBytes(8).toString('hex')}`);
    return {
      inputs: `${base}.json`,
      proof: `${base}.proof`,
      write: (path, data) => writeFileSync(path, data, { mode: 0o600, flag: 'wx' }),
      drop: () => [`${base}.json`, `${base}.proof`].forEach((f) => rmSync(f, { force: true })),
    };
  };
  return { run, files };
}

const count = (lines, test) => lines.filter(test).length;

// The verifiers a QLedger or a QNode takes: { verifiers, proofBytes, proofWire }. `runs`
// counts the verifier processes started.
export function biniusVerifiers(opts) {
  const { run, files } = setup(opts, BINIUS_VERIFY_TIMEOUT_MS);
  const made = {
    runs: 0,
    // A proof is a byte string: its wire bytes are itself, its length is its size.
    proofBytes: (proof) => (Buffer.isBuffer(proof) ? proof.length : null),
    proofWire: (proof) => proof,
  };
  const check = (publicFile, proof) => {
    if (!Buffer.isBuffer(proof) || proof.length === 0) return { ok: false, reason: 'no_proof' };
    if (proof.length > BINIUS_MAX_PROOF_BYTES) return { ok: false, reason: 'proof_size' };
    const f = files('verify');
    try {
      f.write(f.inputs, JSON.stringify(publicFile));
      f.write(f.proof, proof);
      made.runs += 1;
      const r = run('verify', f.inputs, f.proof);
      const passed = count(r.lines, (l) => l === 'VERIFY_OK');
      const refused = count(r.lines, (l) => /^VERIFY_REFUSED( .*)?$/.test(l));
      // The binary ends with 0 after VERIFY_OK and with 1 after VERIFY_REFUSED.
      if (r.exited && r.code === 0 && passed === 1 && refused === 0) return { ok: true };
      if (r.exited && r.code === 1 && passed === 0 && refused === 1) return { ok: false, reason: 'refused' };
      return { ok: false, reason: 'verifier_error' };
    } catch {
      return { ok: false, reason: 'verifier_error' };
    } finally {
      f.drop();
    }
  };
  // A public half that cannot be written (public inputs of another shape) is refused.
  const by = (publicOf) => (pub, proof) => {
    let file;
    try {
      file = publicOf(pub);
    } catch {
      return { ok: false, reason: 'public_inputs' };
    }
    return check(file, proof);
  };
  made.verifiers = {
    verifySpend: by(spendCircuitPublic),
    verifyLock: by(lockCircuitPublic),
    verifyBatch: by(batchCircuitPublic),
    verifyClaim: by(claimCircuitPublic),
    verifyReserve: by(reserveCircuitPublic),
  };
  // The mark a ledger asks for on every network but the developer network's (ledger.js).
  for (const f of [...Object.values(made.verifiers), made.proofBytes]) Object.defineProperty(f, REAL_VERIFIER, { value: true });
  return made;
}

// For the builder kit: the builder leaves the proof open, and seal() proves the built
// transaction with the binary.
export const openProof = () => null;

// A wallet's prover. The witness is written to a file in `workDir` for the prover process, a
// new file readable by this user only, and removed when the call ends whatever the prover did.
// `workDir` is the wallet's own private folder. `made`
// counts the proofs.
export function biniusProver(opts) {
  const { run, files } = setup(opts, BINIUS_PROVE_TIMEOUT_MS);
  const prover = { made: 0 };
  const prove = (inputsFile) => {
    const f = files('prove');
    try {
      f.write(f.inputs, JSON.stringify(inputsFile));
      const r = run('prove', f.inputs, f.proof);
      if (r.exited && r.code === 2 && count(r.lines, (l) => /^WITNESS_REFUSED( .*)?$/.test(l)) === 1) throw new Error('qr_prove_refused');
      // Zero knowledge on, this hash suite, this rate: the one line the binary ends with.
      const done = `PROVE_OK zk=on suite=${BINIUS_HASH_SUITE} log_inv_rate=${BINIUS_LOG_INV_RATE}`;
      if (!r.exited || r.code !== 0 || count(r.lines, (l) => l === done) !== 1) throw new Error('qr_prove_failed');
      let proof;
      try {
        proof = readFileSync(f.proof);
      } catch {
        throw new Error('qr_prove_failed');
      }
      if (proof.length === 0 || proof.length > BINIUS_MAX_PROOF_BYTES) throw new Error('qr_prove_failed');
      prover.made += 1;
      return proof;
    } finally {
      f.drop();
    }
  };
  prover.spend = (tx, witness, book) => prove(spendCircuitInputs(tx, witness, book));
  prover.lock = (tx, witness, book) => prove(lockCircuitInputs(tx, witness, book));
  prover.batch = (batch, witnesses, book) => prove(batchCircuitInputs(batch, witnesses, book));
  prover.claim = (tx, witness, book) => prove(claimCircuitInputs(tx, witness, book));
  prover.reserve = (tx, witness, book, mint) => prove(reserveCircuitInputs(tx, witness, book, mint));
  // Prove what a builder of the kit built with its proof left open, and put the proof in.
  prover.seal = (built, book) => {
    if (built.batch) {
      built.batch.proof = prover.batch(built.batch, built.witnesses, book);
      return built;
    }
    const { tx, witness } = built;
    if (tx.kind === QLOCK_KIND) tx.proof = prover.lock(tx, witness, book);
    else if (tx.kind === QCLAIM_KIND) tx.proof = prover.claim(tx, witness, book);
    else if (tx.kind === QRESERVE_KIND) tx.proof = prover.reserve(tx, witness, book, built.mint);
    else tx.proof = prover.spend(tx, witness, book);
    return built;
  };
  return prover;
}
