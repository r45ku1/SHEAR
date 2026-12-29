// Proofs checked ahead by the real verifier program (crypto/qr/binius.js `ahead`): one process
// checks a list of proofs on several threads (the binary's `verify-block`), off the caller's
// thread, so the node keeps serving its wallets and peers while they are checked.
// Stub programs stand in for the binary here: what is tested is what the wrapper hands the
// program and what it takes from it.
import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdirSync, writeFileSync, readFileSync, rmSync, readdirSync, existsSync } from 'node:fs';
import { spawn, spawnSync } from 'node:child_process';
import { once } from 'node:events';
import { serialize } from 'node:v8';
import { getPriority, setPriority } from 'node:os';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { dirname, join } from 'node:path';

import { biniusVerifiers, biniusProver, aheadThreads, BINIUS_MAX_PROOF_BYTES, BINIUS_AHEAD_THREADS, BINIUS_AHEAD_THREADS_MAX, BINIUS_AHEAD_BYTES } from './qr/binius.js';
import { QLedger, REAL_VERIFIER, BESIDE } from './qr/ledger.js';
import { publicInputs } from './qr/tx.js';
import { spendCircuitPublic, reserveCircuitPublic } from './qr/spend_export.js';
import { RESERVE_REGTEST as NET } from './qr/reserve.js';
import { QR_REGTEST_BOOK as BOOK, RHO_PER_SHE as SHE } from './qr/params.js';
import {
  walletKeys, honestFunding, settleLedger, honestQTx, honestQLockTx, honestLockStates, honestQReserve,
  referenceVerifySpend, referenceVerifyLock, referenceVerifyClaim, referenceVerifyReserve, referenceProofBytes,
} from './qr/dev_kit.js';

const here = dirname(fileURLToPath(import.meta.url));
const WORK = join(process.env.QUILL_WORK_DIR ?? here, `.qr-binius-ahead-unit-${process.pid}`);
const RUN = join(WORK, 'run');
test.after(() => rmSync(WORK, { recursive: true, force: true }));
let stubs = 0;
// A stand-in for the verifier binary: a shell script. $1 mode, $2 list file, $3 "-", $4 rate,
// $5 hash suite.
function stub(script) {
  mkdirSync(join(WORK, 'stubs'), { recursive: true, mode: 0o700 });
  const path = join(WORK, 'stubs', `stub-${stubs++}.sh`);
  writeFileSync(path, `#!/bin/sh\n${script}\n`, { mode: 0o700 });
  return path;
}
// How many items the list names, as a stub counts them, and the line the binary ends a list
// with when every proof verified.
const COUNT = 'n=$(grep -o \'"inputs"\' "$2" | wc -l | tr -d " ")';
const ALL_OK = `${COUNT}; echo "block_group shape=spend statements=1 items=$n setup_ms=1 verify_ms=1"; echo "BLOCK_VERIFY_OK items=$n proof_bytes=1 threads=$QUILL_BLOCK_THREADS read_ms=1 setup_ms=1 verify_ms=1 total_ms=3"`;
function aSpend() {
  const ledger = new QLedger({ verifySpend: referenceVerifySpend, verifyClaim: referenceVerifyClaim, proofBytes: referenceProofBytes, book: BOOK, reserve: NET });
  const alice = walletKeys();
  const [coin] = honestFunding({ ledger, keys: alice, values: [5n * SHE] });
  const spend = honestQTx({ ledger, inputs: [coin], fee: 100n, outputs: [{ addr: alice.address(1).addr, value: SHE }, { addr: alice.address(2).addr, value: coin.note.value - SHE - 100n }] });
  return publicInputs(spend.tx, BOOK);
}
const left = () => (existsSync(RUN) ? readdirSync(RUN) : []);
const PUB = aSpend();
const item = (fill = 7) => ({ kind: 'spend', pub: PUB, proof: Buffer.alloc(64, fill) });
const items = (n) => Array.from({ length: n }, (_, i) => item(i + 1));
// A stub that notes its process id at each start, and on its start number `nth` runs `then`.
// (`exec sleep`, not `sleep`: the shell's own process sleeps, and leaves no other when killed.)
const onStart = (nth, then) => `echo $$ >> "$0.pids"; if [ "$(wc -l < "$0.pids")" -eq ${nth} ]; then ${then}; fi; ${ALL_OK}`;
const linesOf = (path) => (existsSync(path) ? readFileSync(path, 'utf8').split('\n').slice(0, -1) : []);
const pids = (bin) => linesOf(`${bin}.pids`).map(Number);
const gone = (pid) => {
  try {
    process.kill(pid, 0);
    return false;
  } catch (e) {
    return e.code === 'ESRCH';
  }
};
async function until(what, check) {
  const end = Date.now() + 20_000;
  while (!check()) {
    assert.ok(Date.now() < end, `timed out waiting for ${what}`);
    await new Promise((done) => { setTimeout(done, 20); });
  }
}

test('a list of proofs is checked by one process, on the threads named, from private files that are removed', async () => {
  const bin = stub(`echo "$1 $3 $4 $5 $# $QUILL_BLOCK_THREADS" > "$0.seen"; cp "$2" "$0.list"; for f in $(grep -o '"[^"]*\\.\\(json\\|proof\\)"' "$2" | tr -d '"'); do stat -c %a "$f" >> "$0.seen"; done; first=$(grep -o '"[^"]*\\.json"' "$2" | head -1 | tr -d '"'); cp "$first" "$0.inputs"; ${ALL_OK}`);
  const v = biniusVerifiers({ bin, workDir: RUN, threads: 3 });
  assert.equal(v.threads, 3);
  assert.equal(v.ahead[REAL_VERIFIER], true, 'the mark a node of a network asks for');
  assert.equal(await v.ahead([item(1), item(2), item(3)]), 3);
  assert.deepEqual([v.aheadRuns, v.runs], [1, 0], 'one process for the three, and no process for each');
  assert.equal(readFileSync(`${bin}.seen`, 'utf8'), `verify-block - 3 sha384 5 3\n${'600\n'.repeat(6)}`);
  const list = JSON.parse(readFileSync(`${bin}.list`, 'utf8'));
  assert.deepEqual(Object.keys(list), ['items']);
  assert.equal(list.items.length, 3);
  assert.deepEqual(JSON.parse(readFileSync(`${bin}.inputs`, 'utf8')), spendCircuitPublic(PUB));
  assert.deepEqual(left(), []);
  // With no threads named: one fewer than the machine's, and no more than BINIUS_AHEAD_THREADS.
  const plain = biniusVerifiers({ bin, workDir: RUN });
  assert.ok(plain.threads >= 1 && plain.threads <= BINIUS_AHEAD_THREADS);
  for (const threads of [0, -1, 1.5, '2', BINIUS_AHEAD_THREADS_MAX + 1]) assert.throws(() => biniusVerifiers({ bin, workDir: RUN, threads }), /qr_binius_setup/);
  assert.throws(() => biniusProver({ bin, workDir: RUN, threads: 0 }), /qr_binius_setup/);
});

// (A Reserve proof is checked ahead as well.)
test('a Reserve proof is handed over with the public half of its action\'s circuit, what the chain mints in it', async () => {
  const ledger = new QLedger({ verifySpend: referenceVerifySpend, verifyLock: referenceVerifyLock, verifyClaim: referenceVerifyClaim, verifyReserve: referenceVerifyReserve, proofBytes: referenceProofBytes, book: BOOK, reserve: NET });
  const alice = walletKeys();
  const coins = honestFunding({ ledger, keys: alice, values: [5n * SHE, SHE] });
  const owner = alice.address(5);
  const built = honestQLockTx({ ledger, inputs: [coins[0]], locks: 1, owner: owner.addr, changeAddr: alice.address(6).addr, fee: 100n });
  const mined = ledger.applyBlock([built.tx]);
  assert.equal(mined.ok, true, mined.reason);
  const [lock] = honestLockStates({ built, positions: mined.lockPositions[0], terms: mined.lockTerms, keys: alice, d: owner.d });
  settleLedger(ledger);
  const { tx } = honestQReserve({ ledger, mode: 'vote', choice: 'up', lock, input: coins[1], addr: alice.address(7).addr, fee: 100n });
  const check = ledger.proofCheck(tx);
  assert.equal(check.kind, 'reserve');
  const bin = stub(`first=$(grep -o '"[^"]*\\.json"' "$2" | head -1 | tr -d '"'); cp "$first" "$0.inputs"; ${ALL_OK}`);
  const v = biniusVerifiers({ bin, workDir: RUN });
  // (The kit's proof is no byte string: bytes stand in for it.)
  assert.equal(await v.ahead([{ ...check, proof: Buffer.alloc(64, 1) }, item(2)]), 2);
  assert.deepEqual(JSON.parse(readFileSync(`${bin}.inputs`, 'utf8')), reserveCircuitPublic(check.pub));
  assert.deepEqual(left(), []);
});

test('proofs count only by the one exact line of a process that ended by itself with the matching code; anything else counts none', async () => {
  const counted = async (script, more = {}, n = 3) => {
    const v = biniusVerifiers({ bin: stub(script), workDir: RUN, ...more });
    const r = await v.ahead(Array.from({ length: n }, (_, i) => item(i + 1)));
    assert.deepEqual(left(), [], `files left after: ${script}`);
    return r;
  };
  assert.equal(await counted(ALL_OK), 3);
  // The first that did not verify is named: those before it verified.
  assert.equal(await counted('echo "BLOCK_VERIFY_REFUSED item=2"; exit 1'), 2);
  assert.equal(await counted('echo "BLOCK_VERIFY_REFUSED item=0"; exit 1'), 0);
  // Not the line of a process that ended by itself with the matching code.
  assert.equal(await counted(`${ALL_OK}; exit 1`), 0, 'ok line, exit 1');
  assert.equal(await counted(`${ALL_OK}; exit 3`), 0, 'ok line, exit 3');
  assert.equal(await counted('echo "BLOCK_VERIFY_REFUSED item=2"; exit 0'), 0, 'refused line, exit 0');
  assert.equal(await counted('echo "BLOCK_VERIFY_REFUSED item=2"; exit 2'), 0, 'refused line, exit 2');
  assert.equal(await counted('exit 0'), 0, 'no output');
  assert.equal(await counted('exit 1'), 0, 'exit 1 and no line');
  assert.equal(await counted('exit 3'), 0, 'a crash with no line');
  assert.equal(await counted('echo "BLOCK_VERIFY_REFUSED item=2"; kill -9 $$'), 0, 'refused line, killed');
  assert.equal(await counted(`${ALL_OK}; kill -9 $$`), 0, 'killed');
  assert.equal(await counted(`${ALL_OK}; kill -TERM $$`), 0, 'terminated');
  // Not the exact line, whole, on standard output, once, for this list.
  assert.equal(await counted('echo "BLOCK_VERIFY_OK items=2 proof_bytes=1"'), 0, 'fewer items than the list');
  assert.equal(await counted('echo "BLOCK_VERIFY_OK items=4 proof_bytes=1"'), 0, 'more items than the list');
  assert.equal(await counted('printf "BLOCK_VERIFY_OK items=3 proof_bytes=1"'), 0, 'a line that never ended');
  assert.equal(await counted('echo "BLOCK_VERIFY_OK items=3"'), 0, 'not the whole line');
  assert.equal(await counted('echo " BLOCK_VERIFY_OK items=3 proof_bytes=1"'), 0);
  assert.equal(await counted('echo "BLOCK_VERIFY_OK items=3 proof_bytes=1" >&2'), 0, 'on standard error');
  assert.equal(await counted(`${ALL_OK}; ${ALL_OK}`), 0, 'two lines');
  assert.equal(await counted(`${ALL_OK}; echo "BLOCK_VERIFY_REFUSED item=1"`), 0, 'both lines');
  assert.equal(await counted('echo "BLOCK_VERIFY_REFUSED item=1"; echo "BLOCK_VERIFY_REFUSED item=2"; exit 1'), 0, 'two refusals');
  assert.equal(await counted('echo "BLOCK_VERIFY_REFUSED item=3"; exit 1'), 0, 'an item the list does not have');
  assert.equal(await counted('echo "BLOCK_VERIFY_REFUSED item=1 x"; exit 1'), 0);
  assert.equal(await counted(`head -c 3000000 /dev/zero | tr "\\000" a; echo; ${ALL_OK}`), 0, 'too much output');
  // A verifier that does not end is killed, and that counts no proof.
  const t = Date.now();
  assert.equal(await counted('exec sleep 30', { timeoutMs: 300, threads: 4 }), 0, 'timeout');
  assert.ok(Date.now() - t < 10_000, 'the verifier was stopped at its time limit');
  // No binary at all.
  assert.equal(await counted('exit 0', { bin: join(WORK, 'no-such-binary') }), 0);
  // Nor one that cannot be started: a folder, and a file that is no program.
  assert.equal(await counted('exit 0', { bin: join(WORK, 'stubs') }), 0);
  const plain = join(WORK, 'plain-file');
  writeFileSync(plain, 'x', { mode: 0o600 });
  assert.equal(await counted('exit 0', { bin: plain }), 0);
});

test('a list ends before the first item that cannot be handed over, and nothing but a list of items starts a process', async () => {
  const bin = stub(ALL_OK);
  const v = biniusVerifiers({ bin, workDir: RUN });
  const not = [
    { ...item(), kind: 'reserve' }, { ...item(), kind: 'verify' }, { ...item(), kind: 'toString' }, { ...item(), proof: Buffer.alloc(0) }, { ...item(), proof: 'abc' },
    { ...item(), proof: Buffer.alloc(BINIUS_MAX_PROOF_BYTES + 1) }, { ...item(), pub: { other: 1 } }, null,
  ];
  for (const bad of not) {
    assert.equal(await v.ahead([item(1), item(2), bad, item(3)]), 2);
    assert.equal(await v.ahead([bad, item(1)]), 0);
  }
  assert.equal(v.aheadRuns, not.length, 'no process for a list with nothing to check');
  assert.equal(await v.ahead([]), 0);
  assert.equal(await v.ahead('items'), 0);
  assert.equal(await v.ahead(), 0);
  assert.equal(v.aheadRuns, not.length);
  assert.deepEqual(left(), []);
});

test('the caller is not held while proofs are checked, and one process runs at a time', async () => {
  const log = join(WORK, 'turns.log');
  const bin = stub(`echo "start $(date +%s%N)" >> "${log}"; sleep 1; echo "end $(date +%s%N)" >> "${log}"; ${ALL_OK}`);
  const v = biniusVerifiers({ bin, workDir: RUN });
  let ticks = 0;
  const timer = setInterval(() => { ticks += 1; }, 20);
  try {
    const both = [v.ahead([item(1)]), v.ahead([item(2), item(3)])];
    assert.deepEqual(await Promise.all(both), [1, 2]);
  } finally {
    clearInterval(timer);
  }
  // Two seconds of checks: the caller's own timer ran all the while.
  assert.ok(ticks >= 30, `the caller ran ${ticks} times in two seconds of checks`);
  // The second process started after the first had ended.
  const turns = linesOf(log).map((l) => l.split(' '));
  assert.deepEqual(turns.map(([what]) => what), ['start', 'end', 'start', 'end']);
  assert.ok(BigInt(turns[1][1]) <= BigInt(turns[2][1]), 'the two processes did not overlap');
  // A list that fails does not hold up the next.
  const broken = biniusVerifiers({ bin: join(WORK, 'no-such-binary'), workDir: RUN });
  assert.deepEqual(await Promise.all([broken.ahead([item(1)]), broken.ahead([item(2)])]), [0, 0]);
});

test('one proof checked off the caller\'s thread has the verdict the verifier gives it, by the same mode of the program, and the caller is not held', async () => {
  const says = {
    'echo VERIFY_OK': { ok: true },
    'echo VERIFY_REFUSED spend; exit 1': { ok: false, reason: 'refused' },
    'echo VERIFY_OK; exit 1': { ok: false, reason: 'verifier_error' },
    'echo VERIFY_OK; echo VERIFY_OK': { ok: false, reason: 'verifier_error' },
    'echo VERIFY_REFUSED spend': { ok: false, reason: 'verifier_error' },
    'exit 0': { ok: false, reason: 'verifier_error' },
    'echo VERIFY_OK; kill -9 $$': { ok: false, reason: 'verifier_error' },
  };
  for (const [script, said] of Object.entries(says)) {
    const bin = stub(`echo "$1 $4 $5 $#" >> "$0.seen"; ${script}`);
    const v = biniusVerifiers({ bin, workDir: RUN });
    assert.equal(v.later[REAL_VERIFIER], true);
    assert.deepEqual([await v.later(item()), v.verifiers.verifySpend(PUB, item().proof)], [said, said], script);
    assert.deepEqual([v.laterRuns, v.runs, linesOf(`${bin}.seen`)], [1, 1, ['verify 3 sha384 5', 'verify 3 sha384 5']], script);
  }
  const bin = stub('echo $$ >> "$0.pids"; exec sleep 30');
  const v = biniusVerifiers({ bin, workDir: RUN });
  // No process for what cannot be a proof.
  for (const [bad, reason] of [[{ ...item(), proof: Buffer.alloc(0) }, 'no_proof'], [{ ...item(), proof: Buffer.alloc(BINIUS_MAX_PROOF_BYTES + 1) }, 'proof_size'], [{ ...item(), pub: {} }, 'public_inputs'], [{ ...item(), kind: 'x' }, 'verifier_error']]) {
    assert.deepEqual(await v.later(bad), { ok: false, reason });
  }
  assert.equal(v.laterRuns, 0);
  // A verifier that does not end is killed at its time limit: no verdict, and no file is left.
  const slow = stub('exec sleep 30');
  const w = biniusVerifiers({ bin: slow, workDir: RUN, timeoutMs: 300 });
  const from = Date.now();
  assert.deepEqual([await w.later(item()), w.laterRuns, left()], [{ ok: false, reason: 'verifier_error' }, 1, []]);
  assert.ok(Date.now() - from < 10_000, 'the verifier was stopped at its time limit');
  // Two at once, and the caller goes on; close() ends both, and none starts after it.
  const two = [v.later(item(1)), v.later(item(2))];
  await until('two processes', () => pids(bin).length === 2);
  assert.equal(BESIDE.size, 2);
  v.close();
  assert.deepEqual(await Promise.all(two), Array(2).fill({ ok: false, reason: 'verifier_error' }));
  await until('both are gone', () => pids(bin).every(gone));
  assert.deepEqual([await v.later(item()), v.laterRuns, BESIDE.size, left()], [{ ok: false, reason: 'verifier_error' }, 2, 0, []]);
});

test('the setup: threads and listBytes within their bounds; the threads when none are named', () => {
  const made = (more) => biniusVerifiers({ bin: 'x', workDir: RUN, ...more });
  assert.deepEqual([BINIUS_AHEAD_THREADS, BINIUS_AHEAD_THREADS_MAX, BINIUS_AHEAD_BYTES], [8, 64, 64 * 1024 * 1024]);
  for (const threads of [0, -1, 1.5, '2', null, NaN, BINIUS_AHEAD_THREADS_MAX + 1]) assert.throws(() => made({ threads }), { message: 'qr_binius_setup' }, `threads ${threads}`);
  for (const threads of [1, BINIUS_AHEAD_THREADS_MAX]) assert.equal(made({ threads }).threads, threads);
  for (const listBytes of [0, -1, 1.5, '64', null, NaN, BINIUS_AHEAD_BYTES + 1]) assert.throws(() => made({ listBytes }), { message: 'qr_binius_setup' }, `listBytes ${listBytes}`);
  for (const listBytes of [1, BINIUS_AHEAD_BYTES]) assert.doesNotThrow(() => made({ listBytes }));
  // One fewer than the cores, at least 1 and at most 8.
  assert.deepEqual([1, 2, 4, 9, 64].map((cores) => aheadThreads(cores)), [1, 1, 3, 8, 8]);
  assert.equal(made({}).threads, aheadThreads());
});

test('proofs that come to more than listBytes are checked by several processes, one after another, and the counts are added', async () => {
  const bin = stub(`${COUNT}; echo "start $n" >> "$0.log"; sleep 0.2; echo end >> "$0.log"; ${ALL_OK}`);
  // The proofs are 64 bytes each: two to a list.
  const v = biniusVerifiers({ bin, workDir: RUN, listBytes: 128 });
  assert.equal(await v.ahead(items(5)), 5);
  assert.deepEqual(linesOf(`${bin}.log`), ['start 2', 'end', 'start 2', 'end', 'start 1', 'end']);
  assert.equal(v.aheadRuns, 3);
  // A proof larger than listBytes is a list of its own.
  const one = biniusVerifiers({ bin: stub(ALL_OK), workDir: RUN, listBytes: 1 });
  assert.equal(await one.ahead(items(3)), 3);
  assert.equal(one.aheadRuns, 3);
  assert.deepEqual(left(), []);
});

test('no list is checked after one that did not verify whole', async () => {
  const counted = async (nth, then) => {
    const v = biniusVerifiers({ bin: stub(onStart(nth, then)), workDir: RUN, listBytes: 128 });
    const n = await v.ahead(items(6));
    assert.deepEqual(left(), []);
    return [n, v.aheadRuns];
  };
  // Three lists of two. The count is the place of the refused proof among all of them.
  assert.deepEqual(await counted(1, 'echo "BLOCK_VERIFY_REFUSED item=1"; exit 1'), [1, 1]);
  assert.deepEqual(await counted(2, 'echo "BLOCK_VERIFY_REFUSED item=1"; exit 1'), [3, 2]);
  // A list with no verdict counts none of its own proofs. The lists before it stand.
  assert.deepEqual(await counted(1, 'exit 3'), [0, 1]);
  assert.deepEqual(await counted(2, 'exit 3'), [2, 2]);
});

test('stop() gives up a check: it counts nothing, its process is ended at once and its files are removed', async () => {
  const listeners = process.listenerCount('exit');
  const bin = stub(onStart(1, 'exec sleep 30'));
  const v = biniusVerifiers({ bin, workDir: RUN });
  const first = v.ahead([item(1)]);
  const second = v.ahead(items(2));
  await until('the first process', () => pids(bin).length === 1);
  assert.equal(left().length, 3, 'control: the list, and the two files of its one proof');
  assert.equal(gone(pids(bin)[0]), false, 'control: the process runs');
  const t = Date.now();
  first.stop();
  assert.equal(await first, 0);
  assert.ok(Date.now() - t < 10_000, 'the process was not waited for');
  assert.equal(gone(pids(bin)[0]), true, 'no process is left');
  // The check that waited behind it is made.
  assert.equal(await second, 2);
  assert.equal(v.aheadRuns, 2);
  assert.deepEqual(left(), []);
  assert.equal(process.listenerCount('exit'), listeners, 'no exit listener is left');
  // A stop after the end changes nothing.
  second.stop();
  assert.equal(await second, 2);

  // A check stopped before its turn starts no process, and the one that runs goes on.
  const slow = stub(`echo $$ >> "$0.pids"; sleep 1; ${ALL_OK}`);
  const w = biniusVerifiers({ bin: slow, workDir: RUN });
  const runs = w.ahead([item(1)]);
  const waits = w.ahead(items(2));
  await until('the running process', () => pids(slow).length === 1);
  waits.stop();
  assert.deepEqual(await Promise.all([runs, waits]), [1, 0]);
  assert.equal(w.aheadRuns, 1);

  // Stopped in its second list: the first list, which verified, counts nothing either.
  const later = stub(onStart(2, 'exec sleep 30'));
  const x = biniusVerifiers({ bin: later, workDir: RUN, listBytes: 128 });
  const cut = x.ahead(items(6));
  await until('the second list', () => pids(later).length === 2);
  cut.stop();
  assert.equal(await cut, 0);
  assert.equal(x.aheadRuns, 2);
  assert.equal(gone(pids(later)[1]), true);
  assert.deepEqual(left(), []);
});

test('close() says when the checks it gave up have ended: their processes are gone and no work file is left', async () => {
  const bin = stub('echo $$ >> "$0.pids"; exec sleep 30');
  const v = biniusVerifiers({ bin, workDir: RUN });
  const [one, list] = [v.later(item(1)), v.ahead(items(2))];
  await until('both processes', () => pids(bin).length === 2);
  assert.ok(left().length >= 4, 'their work files are there while they run');
  const ended = v.close();
  assert.ok(ended instanceof Promise, 'close() gives a promise');
  assert.equal(await ended, undefined);
  assert.deepEqual([left(), pids(bin).map(gone)], [[], [true, true]]);
  assert.deepEqual([await one, await list], [{ ok: false, reason: 'verifier_error' }, 0]);
  // (Once more, with nothing to wait for.)
  assert.equal(await v.close(), undefined);
});

test('close() gives up the running check and those that wait, and no check starts a process after it', async () => {
  const bin = stub(onStart(1, 'exec sleep 30'));
  const v = biniusVerifiers({ bin, workDir: RUN });
  const checks = [v.ahead([item(1)]), v.ahead(items(2)), v.ahead(items(3))];
  await until('the running process', () => pids(bin).length === 1);
  const t = Date.now();
  v.close();
  assert.deepEqual(await Promise.all(checks), [0, 0, 0]);
  assert.ok(Date.now() - t < 10_000, 'the process was not waited for');
  assert.equal(gone(pids(bin)[0]), true, 'no process is left');
  assert.equal(await v.ahead(items(2)), 0);
  v.close();
  assert.equal(await v.ahead(items(2)), 0);
  assert.equal(v.aheadRuns, 1);
  assert.equal(pids(bin).length, 1);
  assert.deepEqual(left(), []);
});

test('the time limit of a list is one check\'s for each round of its proofs on the threads; a process past it is killed', async () => {
  // timeoutMs times the proofs over the threads, rounded up. The stub needs two seconds.
  const slow = stub(`sleep 2; ${ALL_OK}`);
  const counted = (n, threads) => biniusVerifiers({ bin: slow, workDir: RUN, timeoutMs: 1000, threads }).ahead(items(n));
  assert.equal(await counted(1, 1), 0, 'one proof: one second');
  assert.equal(await counted(5, 1), 5, 'five proofs on one thread: five seconds');
  assert.equal(await counted(5, 5), 0, 'five proofs on five threads: one second');
  assert.equal(await counted(6, 1), 6, 'six proofs on one thread: six seconds');
  // Three proofs on two threads: twice 500 ms, and then the process is gone.
  const bin = stub(onStart(1, 'exec sleep 30'));
  const v = biniusVerifiers({ bin, workDir: RUN, timeoutMs: 500, threads: 2 });
  const t = performance.now();
  assert.equal(await v.ahead(items(3)), 0);
  const took = performance.now() - t;
  assert.ok(took >= 950 && took < 10_000, `killed after ${Math.round(took)} ms`);
  assert.equal(gone(pids(bin)[0]), true, 'no process is left');
  assert.deepEqual(left(), []);
});

test('left-over work files go when the folder is set up: those of a process that is gone, and this process\'s own that no check holds', async () => {
  const sweep = join(WORK, 'sweep');
  mkdirSync(sweep, { recursive: true, mode: 0o700 });
  const dead = spawnSync('true', { timeout: 10_000 }).pid;
  assert.equal(gone(dead), true, 'control');
  const tag = 'ab'.repeat(8);
  const old = [dead, process.pid].flatMap((pid) => ['verify', 'prove'].flatMap((what) => ['json', 'proof'].map((end) => `${what}-${pid}-${tag}.${end}`)));
  // Another live process's files stay, and so does every file that is not named as a work file.
  const kept = [`verify-${process.ppid}-${tag}.json`, `verify-${dead}-short.json`, `verify-${process.pid}-${tag}.txt`, `notes-${dead}-${tag}.json`, 'other.txt'].sort();
  const put = (names) => names.forEach((f) => writeFileSync(join(sweep, f), 'x', { mode: 0o600 }));
  const there = () => readdirSync(sweep).sort();

  put([...old, ...kept]);
  const bin = stub(onStart(1, 'exec sleep 30'));
  const v = biniusVerifiers({ bin, workDir: sweep });
  assert.deepEqual(there(), kept);

  // While a check runs, another setup of the folder removes the left-over files and leaves its.
  const check = v.ahead(items(2));
  await until('the process', () => pids(bin).length === 1);
  const held = there().filter((f) => !kept.includes(f));
  assert.equal(held.length, 5, 'the list, and two files for each of its two proofs');
  for (const setup of [biniusVerifiers, biniusProver]) {
    put(old);
    setup({ bin, workDir: sweep });
    assert.deepEqual(there(), [...kept, ...held].sort());
  }
  check.stop();
  assert.equal(await check, 0);
  assert.deepEqual(there(), kept);
});

// (pow.js hashAnew makes a hash that is timed another way while there is any: ledger.js BESIDE.)
test('a verifier process that checks ahead is work beside the node\'s thread for as long as it runs, however it ends', async () => {
  const listeners = process.listenerCount('exit');
  const nothingLeft = (what) => assert.deepEqual([BESIDE.size, left(), process.listenerCount('exit')], [0, [], listeners], what);
  nothingLeft('at first');
  // It ends by itself: every proof verified, or one refused.
  for (const [then, want] of [[ALL_OK, 2], ['echo "BLOCK_VERIFY_REFUSED item=1"; exit 1', 1]]) {
    const v = biniusVerifiers({ bin: stub(`sleep 0.5; ${then}`), workDir: RUN, threads: 1 });
    const pending = v.ahead(items(2));
    await until('the process', () => BESIDE.size > 0);
    assert.equal(BESIDE.size, 1);
    assert.equal(await pending, want);
    nothingLeft(then);
  }
  // It is stopped.
  const bin = stub(onStart(1, 'exec sleep 30'));
  const stopped = biniusVerifiers({ bin, workDir: RUN, threads: 1 }).ahead([item(1)]);
  await until('the process', () => pids(bin).length === 1);
  assert.equal(BESIDE.size, 1);
  stopped.stop();
  assert.equal(await stopped, 0);
  nothingLeft('stopped');
  // It is killed at its time limit.
  const late = biniusVerifiers({ bin: stub('exec sleep 30'), workDir: RUN, timeoutMs: 500, threads: 1 }).ahead([item(1)]);
  await until('the process', () => BESIDE.size > 0);
  assert.equal(BESIDE.size, 1);
  assert.equal(await late, 0);
  nothingLeft('past its time limit');
  // Two checkers, a process each: two, and one of them ends.
  const bins = [stub(onStart(1, 'exec sleep 30')), stub(onStart(1, 'exec sleep 30'))];
  const both = bins.map((path) => biniusVerifiers({ bin: path, workDir: RUN, threads: 1 }).ahead([item(1)]));
  await until('both processes', () => bins.every((path) => pids(path).length === 1));
  assert.equal(BESIDE.size, 2);
  both[0].stop();
  assert.equal(await both[0], 0);
  assert.equal(BESIDE.size, 1);
  both[1].stop();
  assert.equal(await both[1], 0);
  nothingLeft('both stopped');
});

// (Only what this program reads of its platform is stood in:
// the stub is a shell script, and runs where the test does.)
test('a verifier process is work beside the node\'s thread on Windows as well', async () => {
  const own = Object.getOwnPropertyDescriptor(process, 'platform');
  const bin = stub(onStart(1, 'exec sleep 30'));
  assert.equal(BESIDE.size, 0);
  let check = null;
  Object.defineProperty(process, 'platform', { ...own, value: 'win32' });
  try {
    check = biniusVerifiers({ bin, workDir: RUN, threads: 1 }).ahead([item(1)]);
    await until('the process', () => pids(bin).length === 1);
    assert.equal(process.platform, 'win32', 'control');
    assert.equal(BESIDE.size, 1);
    check.stop();
    assert.equal(await check, 0);
    assert.equal(BESIDE.size, 0);
  } finally {
    Object.defineProperty(process, 'platform', own);
    check?.stop();
  }
  assert.deepEqual(left(), []);
});

// (The listener for a process that cannot start.)
test('a verifier program that is not there checks nothing and leaves nothing: no work file, no work beside the thread, no listener', async () => {
  const listeners = process.listenerCount('exit');
  const v = biniusVerifiers({ bin: join(WORK, 'no-such-binary'), workDir: RUN, threads: 1 });
  assert.equal(await v.ahead(items(2)), 0);
  assert.equal(v.aheadRuns, 1, 'control: a process was asked for');
  assert.deepEqual([BESIDE.size, left(), process.listenerCount('exit')], [0, [], listeners]);
});

// (The listener for the end of the program itself.)
test('a program that ends while its verifier process runs takes that process with it', async () => {
  const bin = stub('echo $$ >> "$0.pids"; exec sleep 30');
  const given = join(WORK, 'stubs', 'item.bin');
  writeFileSync(given, serialize(item(1)), { mode: 0o600 });
  // It begins a check, and ends as soon as the verifier process has said its process id.
  const script = join(WORK, 'stubs', 'ends.mjs');
  writeFileSync(script, `
import { existsSync, readFileSync } from 'node:fs';
import { deserialize } from 'node:v8';
const [, , binius, given, bin, workDir] = process.argv;
const { biniusVerifiers } = await import(binius);
biniusVerifiers({ bin, workDir, threads: 1 }).ahead([deserialize(readFileSync(given))]).then(() => process.exit(3));
setInterval(() => {
  if (existsSync(bin + '.pids') && readFileSync(bin + '.pids', 'utf8').length > 1) process.exit(0);
}, 10);
`, { mode: 0o600 });
  const program = spawn(process.execPath, [script, pathToFileURL(join(here, 'qr', 'binius.js')).href, given, bin, join(WORK, 'ends')], { stdio: ['ignore', 'ignore', 'inherit'] });
  try {
    const [code] = await once(program, 'exit');
    assert.equal(code, 0, 'the program ended while the check went on');
    assert.equal(pids(bin).length, 1);
    // (The stub would sleep for 30 seconds: longer than this waits.)
    await until('the end of the verifier process', () => gone(pids(bin)[0]));
  } finally {
    program.kill('SIGKILL');
    for (const pid of pids(bin)) if (!gone(pid)) process.kill(pid, 'SIGKILL');
  }
});

// The last test of this file: it lowers this process's own priority, which cannot be put back.
test('the verifier process runs below the usual priority, and never above the program that started it', async () => {
  // (The stub waits before it asks: the priority is set just after the process starts.)
  const bin = stub(`sleep 1; nice >> "$0.nice"; ${ALL_OK}`);
  const v = biniusVerifiers({ bin, workDir: RUN });
  // 10 is PRIORITY_BELOW_NORMAL. A higher number is a lower priority; 19 is the lowest.
  const own = getPriority();
  assert.equal(await v.ahead([item(1)]), 1);
  assert.deepEqual(linesOf(`${bin}.nice`).map(Number), [Math.max(own, 10)], `this process runs at ${own}`);
  // A program that runs at the lowest priority does not start one that runs above it.
  setPriority(19);
  assert.equal(await v.ahead([item(1)]), 1);
  assert.deepEqual(linesOf(`${bin}.nice`).map(Number), [Math.max(own, 10), 19]);
});
