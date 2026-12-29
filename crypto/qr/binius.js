// Quantum-resistant node: the real proof verifier and prover (docs/qr/QR-DESIGN.md section 28).
// The repo-built Binius64 binary (crypto/native/qr/binius-spend, 128-bit build) is run as a
// fresh process for every proof, at code rate 1/8. The verifier is handed the public inputs the
// ledger worked out and the proof bytes, and nothing of a witness. It fails closed: a proof it
// cannot check is refused. A verdict is one exact line on the standard output of a process that
// ended by itself with the matching exit code; a verifier that was killed, timed out, could not
// start or said anything else gives `verifier_error`, which is no verdict on the proof.
import { spawn, spawnSync } from 'node:child_process';
import { availableParallelism, freemem, getPriority, setPriority, constants as osConstants } from 'node:os';
import { mkdirSync, writeFileSync, readFileSync, rmSync, statSync, readdirSync } from 'node:fs';
import { writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { randomBytes } from 'node:crypto';
import { SPEND_PROOF } from './params.js';
import { REAL_VERIFIER, BESIDE } from './ledger.js';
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
// Proofs checked ahead (biniusVerifiers `ahead`): the threads one verifier process checks them
// on when none are named (one fewer than the machine has, so the node's own thread and whatever
// else the machine runs, a wallet above all, keep one; never more than this), the most a caller
// may name, and the most proof bytes one process is handed (it holds them all while it runs).
export const BINIUS_AHEAD_THREADS = 8;
export const aheadThreads = (cores = availableParallelism()) => Math.max(1, Math.min(BINIUS_AHEAD_THREADS, cores - 1));
// The work files this process holds now, in any folder: the sweep of a folder leaves them.
const inUse = new Set();
export const BINIUS_AHEAD_THREADS_MAX = 64;
export const BINIUS_AHEAD_BYTES = 64 * 1024 * 1024;
// The cores and the free memory with which a second proof is checked beside one that runs (`later.room`).
export const BINIUS_LATER_CORES = 4;
export const BINIUS_LATER_ROOM_BYTES = 2.5 * 1024 * 1024 * 1024;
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

// What a process that was killed in the middle of a call left behind in a work folder: its file
// pairs carry its process id. Those of a process that is gone are removed, and those with this
// process's own id that it does not hold now (a process before it had the same id: a node in a
// container is always process 1); nothing else is touched. A node calls this before anything
// else it does at a start (sentinel.js), and every setup of a folder does.
export function sweepWork(workDir) {
  try {
    for (const f of readdirSync(workDir)) {
      const m = /^(?:prove|verify)-(\d+)-[0-9a-f]{16}\.(?:json|proof)$/.exec(f);
      if (!m) continue;
      const path = join(workDir, f);
      if (Number(m[1]) === process.pid ? inUse.has(path) : processAlive(Number(m[1]))) continue;
      rmSync(path, { force: true });
    }
  } catch {
    // The sweep is housekeeping: a file that cannot be listed or removed stops nothing.
  }
}

function setup({ bin, workDir, timeoutMs, threads, listBytes, ...other } = {}, defaultTimeoutMs) {
  // Both are named by the caller: no default binary, no system temp folder.
  if (typeof bin !== 'string' || bin.length === 0 || typeof workDir !== 'string' || workDir.length === 0 || Object.keys(other).length > 0) throw new Error('qr_binius_setup');
  if (threads !== undefined && (!Number.isSafeInteger(threads) || threads < 1 || threads > BINIUS_AHEAD_THREADS_MAX)) throw new Error('qr_binius_setup');
  if (listBytes !== undefined && (!Number.isSafeInteger(listBytes) || listBytes < 1 || listBytes > BINIUS_AHEAD_BYTES)) throw new Error('qr_binius_setup');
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
  sweepWork(workDir);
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
    const pair = [`${base}.json`, `${base}.proof`];
    pair.forEach((f) => inUse.add(f));
    return {
      inputs: pair[0],
      proof: pair[1],
      write: (path, data) => writeFileSync(path, data, { mode: 0o600, flag: 'wx' }),
      // (Not on the caller's thread: for the many files of a list.)
      writeLater: (path, data) => writeFile(path, data, { mode: 0o600, flag: 'wx' }),
      drop: () => pair.forEach((f) => {
        try {
          rmSync(f, { force: true });
        } catch {
          // A file that cannot be removed now goes with the next sweep of the folder.
        }
        inUse.delete(f);
      }),
    };
  };
  // The same program, not waited for: one process that checks a list of proofs (`verify-block`)
  // on `workers` threads, with a time limit and an output limit. Gives { done, stop }: `done`
  // resolves, always, to { exited, code, lines } as `run` gives them, and stop() ends the
  // process at once (that is no verdict). The process runs below the priority of the program
  // that started it, where the system lets that be set: the node's own thread, and a wallet
  // on the same machine, come first. It does not outlive the program that started it where
  // that program ends by itself.
  const workers = threads ?? aheadThreads();
  const runBeside = (args, limitMs, env = process.env) => {
    let stop = () => {};
    const done = new Promise((resolve) => {
      let child = null;
      let out = '';
      let over = false;
      let ended = false;
      let timer = null;
      let beside = null;
      const kill = () => {
        over = true;
        try {
          child?.kill('SIGKILL');
        } catch {
          // It is gone already.
        }
      };
      const end = (code, signal) => {
        if (ended) return;
        ended = true;
        clearTimeout(timer);
        process.removeListener('exit', kill);
        if (beside !== null) BESIDE.delete(beside);
        const exited = !over && signal === null && Number.isInteger(code);
        resolve({ exited, code, lines: exited ? out.split('\n').slice(0, -1) : [] });
      };
      stop = () => {
        kill();
        // (A process that never started has no end of its own to wait for.)
        if (child === null || !Number.isInteger(child.pid)) end(null, null);
      };
      try {
        child = spawn(bin, [...args, String(BINIUS_LOG_INV_RATE), BINIUS_HASH_SUITE], {
          shell: false, windowsHide: true, stdio: ['ignore', 'pipe', 'ignore'], env,
        });
      } catch {
        over = true;
        end(null, null);
        return;
      }
      // (A process that could not start says so here, and may have no output to read.)
      child.on('error', () => {
        over = true;
        end(null, null);
      });
      child.on('close', end);
      child.stdout?.setEncoding('utf8');
      child.stdout?.on('data', (text) => {
        out += text;
        if (out.length > OUTPUT_MAX_BYTES) kill();
      });
      timer = setTimeout(kill, limitMs);
      process.once('exit', kill);
      // While it runs it is work beside the node's thread (ledger.js BESIDE): a hash that is
      // timed is made another way meanwhile (pow.js hashAnew).
      beside = {};
      BESIDE.add(beside);
      try {
        // (Never above this program's own: one that runs lower still keeps its verifier there.)
        if (Number.isInteger(child.pid)) setPriority(child.pid, Math.max(getPriority(), osConstants.priority.PRIORITY_BELOW_NORMAL));
      } catch {
        // Not allowed here, or the process has ended: it runs as it is.
      }
    });
    return { done, stop: () => stop() };
  };
  const runBlock = (list, limitMs) => runBeside(['verify-block', list, '-'], limitMs, { ...process.env, QUILL_BLOCK_THREADS: String(workers) });
  // The same program and mode as `run`, not waited for: { done, stop } as above.
  const runLater = (mode, inputs, proof) => runBeside([mode, inputs, proof], timeout);
  return { run, files, runBlock, runLater, timeout, workers, listBytes: listBytes ?? BINIUS_AHEAD_BYTES };
}

const count = (lines, test) => lines.filter(test).length;

// The verifiers a QLedger or a QNode takes: { verifiers, proofBytes, proofWire }. `runs`
// counts the verifier processes started.
export function biniusVerifiers(opts) {
  const { run, files, runBlock, runLater, timeout, workers, listBytes } = setup(opts, BINIUS_VERIFY_TIMEOUT_MS);
  const made = {
    runs: 0,
    // The verifier processes started for one proof each and not waited for (`later`).
    laterRuns: 0,
    // The verifier processes started to check proofs ahead, and the threads each checks on.
    aheadRuns: 0,
    threads: workers,
    // A proof is a byte string: its wire bytes are itself, its length is its size.
    proofBytes: (proof) => (Buffer.isBuffer(proof) ? proof.length : null),
    proofWire: (proof) => proof,
  };
  // What is wrong with a proof before any process is started for it, or null.
  const unread = (proof) => {
    if (!Buffer.isBuffer(proof) || proof.length === 0) return { ok: false, reason: 'no_proof' };
    if (proof.length > BINIUS_MAX_PROOF_BYTES) return { ok: false, reason: 'proof_size' };
    return null;
  };
  // The verdict of a process that ran `verify`.
  const verdict = (r) => {
    const passed = count(r.lines, (l) => l === 'VERIFY_OK');
    const refused = count(r.lines, (l) => /^VERIFY_REFUSED( .*)?$/.test(l));
    // The binary ends with 0 after VERIFY_OK and with 1 after VERIFY_REFUSED.
    if (r.exited && r.code === 0 && passed === 1 && refused === 0) return { ok: true };
    if (r.exited && r.code === 1 && passed === 0 && refused === 1) return { ok: false, reason: 'refused' };
    return { ok: false, reason: 'verifier_error' };
  };
  const check = (publicFile, proof) => {
    const bad = unread(proof);
    if (bad) return bad;
    const f = files('verify');
    try {
      f.write(f.inputs, JSON.stringify(publicFile));
      f.write(f.proof, proof);
      made.runs += 1;
      return verdict(run('verify', f.inputs, f.proof));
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
  // Many proofs checked ahead, off the caller's thread (QNode `proofsAhead`): items are
  // { kind, pub, proof } (kind: 'spend', 'lock', 'batch', 'claim', 'reserve'), and the promise resolves to
  // how many of the first of them verified. One verifier process checks a list of them on
  // several threads, each circuit and its verifier built once for the list (the binary's
  // `verify-block`), with the same check of a proof as `verify`. It fails closed as the verifiers
  // above do, and says less: a proof counts only when the process ended by itself with the
  // matching code and the one line that says every proof of its list verified, or that names the
  // first that did not (those before it verified). Anything else counts no proof of that list,
  // and no list after it is checked. A proof that is not counted is not refused here: the caller
  // has it judged by `verify`. One process at a time; a list is cut where its proofs come to
  // more than `listBytes` (BINIUS_AHEAD_BYTES); its files are written one after another, off the
  // caller's thread. The promise has stop(): the check is given up, its process ended at once.
  // close() gives up every check, now and from then on.
  const publicOf = { spend: spendCircuitPublic, lock: lockCircuitPublic, batch: batchCircuitPublic, claim: claimCircuitPublic, reserve: reserveCircuitPublic };
  let closed = false;
  const aheadList = async (list, state) => {
    const pairs = [];
    const listFile = files('verify');
    try {
      for (const { file, proof } of list) {
        if (state.stopped) return 0;
        const f = files('verify');
        pairs.push(f);
        await f.writeLater(f.inputs, JSON.stringify(file));
        await f.writeLater(f.proof, proof);
      }
      await listFile.writeLater(listFile.inputs, JSON.stringify({ items: pairs.map((f) => ({ inputs: f.inputs, proof: f.proof })) }));
      if (state.stopped) return 0;
      made.aheadRuns += 1;
      // Each proof has the time one check has, on however many threads.
      const running = runBlock(listFile.inputs, Math.min(TIMEOUT_MAX_MS, timeout * Math.ceil(list.length / workers)));
      state.stop = running.stop;
      const r = await running.done;
      state.stop = null;
      if (state.stopped) return 0;
      const passed = r.lines.map((l) => /^BLOCK_VERIFY_OK items=(\d+) /.exec(l)).filter(Boolean);
      const refused = r.lines.map((l) => /^BLOCK_VERIFY_REFUSED item=(\d+)$/.exec(l)).filter(Boolean);
      if (r.exited && r.code === 0 && passed.length === 1 && refused.length === 0 && Number(passed[0][1]) === list.length) return list.length;
      if (r.exited && r.code === 1 && passed.length === 0 && refused.length === 1 && Number(refused[0][1]) < list.length) return Number(refused[0][1]);
      return 0;
    } catch {
      return 0;
    } finally {
      state.stop = null;
      listFile.drop();
      for (const f of pairs) f.drop();
    }
  };
  let turn = Promise.resolve();
  const live = new Set();
  // The checks beside the caller's thread that have not ended yet (close() waits for them).
  const going = new Set();
  const counted = (pending) => {
    going.add(pending);
    pending.then(() => going.delete(pending));
    return pending;
  };
  made.ahead = (items) => {
    const state = { stopped: closed, stop: null };
    live.add(state);
    const mine = turn.then(async () => {
      if (!Array.isArray(items) || state.stopped) return 0;
      // The lists, in order: each ends before the item that cannot be written (it and what
      // follows it are not checked here).
      const lists = [[]];
      let bytes = 0;
      for (const item of items) {
        let file;
        try {
          if (!Object.hasOwn(publicOf, item?.kind) || !Buffer.isBuffer(item.proof) || item.proof.length === 0 || item.proof.length > BINIUS_MAX_PROOF_BYTES) break;
          file = publicOf[item.kind](item.pub);
        } catch {
          break;
        }
        if (lists.at(-1).length > 0 && bytes + item.proof.length > listBytes) {
          lists.push([]);
          bytes = 0;
        }
        lists.at(-1).push({ file, proof: item.proof });
        bytes += item.proof.length;
      }
      let ok = 0;
      for (const list of lists) {
        if (list.length === 0 || state.stopped) break;
        const n = await aheadList(list, state);
        // (A check that was given up counts nothing at all.)
        if (state.stopped) return 0;
        ok += n;
        if (n !== list.length) break;
      }
      return ok;
    }).catch(() => 0).finally(() => live.delete(state));
    turn = mine;
    mine.stop = () => {
      state.stopped = true;
      state.stop?.();
    };
    return counted(mine);
  };
  // One proof checked off the caller's thread, by the same mode of the same program as the
  // verifiers above and with the same verdicts (QNode `proofLater`): item is { kind, pub, proof }
  // as `ahead` takes them, and the promise resolves, always, to { ok, reason }. It waits for no
  // other check: how many run at once is the caller's to bound (each holds some 330 MB for a
  // payment, more for a batch).
  const laterOne = async (item) => {
    const failed = { ok: false, reason: 'verifier_error' };
    let file;
    try {
      if (!Object.hasOwn(publicOf, item?.kind)) return failed;
      file = publicOf[item.kind](item.pub);
    } catch {
      return { ok: false, reason: 'public_inputs' };
    }
    const bad = unread(item.proof);
    if (bad) return bad;
    if (closed) return failed;
    const state = { stopped: false, stop: null };
    live.add(state);
    const f = files('verify');
    try {
      await f.writeLater(f.inputs, JSON.stringify(file));
      await f.writeLater(f.proof, item.proof);
      if (state.stopped) return failed;
      made.laterRuns += 1;
      const running = runLater('verify', f.inputs, f.proof);
      state.stop = running.stop;
      return verdict(await running.done);
    } catch {
      return failed;
    } finally {
      live.delete(state);
      f.drop();
    }
  };
  made.later = (item) => counted(laterOne(item));
  // Is there memory for one more beside one that runs? (A batch of 8 takes about 1 GB.)
  // (And cores: on a small machine one is left to the rest of it.)
  made.later.room = () => availableParallelism() >= BINIUS_LATER_CORES && (process.availableMemory?.() ?? freemem()) >= BINIUS_LATER_ROOM_BYTES;
  // close(): every check beside the thread is given up, now and from then on. It gives a promise,
  // which never rejects, of the time the last of them has ended and its work files are gone.
  made.close = () => {
    closed = true;
    for (const state of live) {
      state.stopped = true;
      state.stop?.();
    }
    return Promise.all([...going]).then(() => undefined);
  };
  // The mark a ledger asks for on every network but the developer network's (ledger.js).
  for (const f of [...Object.values(made.verifiers), made.proofBytes, made.ahead, made.later]) Object.defineProperty(f, REAL_VERIFIER, { value: true });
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
