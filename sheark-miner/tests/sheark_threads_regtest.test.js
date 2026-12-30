// shear-k itself, on a private regtest chain: -t 2 and no thread option, each more than once.
// The chain takes the shares. The system's task list, not only the start line, shows the count.
// Needs the built proof verifier and a work folder, and it fails closed without them:
//   QUILL_BINIUS_BIN=<shear-qr-binius-spend> QUILL_WORK_DIR=<folder> node --test sheark_threads_regtest.test.js
import test from 'node:test';
import assert from 'node:assert/strict';
import { fork, spawn } from 'node:child_process';
import { mkdtempSync, readFileSync, readdirSync, rmSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { randomBytes } from 'node:crypto';
import os from 'node:os';
import { claimKeyTag } from '../../crypto/qr/dins.js';
import { encodeClaimTag } from '../../crypto/qr/claim_tag_text.js';
import { hashWorkerBytes } from '../../crypto/shear_hash.js';
import { miningCount } from '../quill/machine.js';

const HERE = dirname(fileURLToPath(import.meta.url));
const SENTINEL = join(HERE, '..', '..', 'sentinel', 'bin', 'shear-sentinel.js');
const SHEARK = join(HERE, '..', 'quill', 'main.js');
const BIN = process.env.QUILL_BINIUS_BIN;
const WORK = process.env.QUILL_WORK_DIR;
const WAIT_MS = 10 * 60_000;

const live = new Set();

function startNode(args) {
  const child = fork(SENTINEL, args, { stdio: ['ignore', 'pipe', 'pipe', 'ipc'] });
  live.add(child);
  const out = [];
  child.stdout.on('data', (d) => out.push(String(d)));
  child.stderr.on('data', (d) => out.push(String(d)));
  const gone = new Promise((done) => child.once('exit', (code, signal) => { live.delete(child); done({ code, signal }); }));
  const up = new Promise((done, failed) => {
    child.once('message', (m) => (m?.type === 'up' ? done(m) : failed(new Error(`first message ${JSON.stringify(m)}`))));
    gone.then((r) => failed(new Error(`node ended before it was up ${JSON.stringify(r)} ${out.join('')}`)));
  });
  const status = () => new Promise((done) => {
    const take = (m) => {
      if (m?.type !== 'status') return;
      child.off('message', take);
      done(m);
    };
    child.on('message', take);
    child.send({ type: 'status' });
  });
  return { child, up, gone, status, out, stop: () => { child.kill('SIGTERM'); return gone; } };
}

function tasksOf(pid) {
  try {
    return readdirSync(`/proc/${pid}/task`).sort();
  } catch {
    return [];
  }
}

function commOf(pid, tid) {
  try { return readFileSync(`/proc/${pid}/task/${tid}/comm`, 'utf8').trim(); } catch { return '?'; }
}

function startMiner(args, shares) {
  const child = spawn(process.execPath, [SHEARK, ...args, '--shares', shares], { stdio: ['ignore', 'pipe', 'pipe'] });
  live.add(child);
  let out = '';
  let atStart = [];
  let poolAlready = false;
  let atShare = [];
  child.stdout.on('data', (d) => {
    out += d;
    // The start line is written before the first batch, so the task list here is the
    // process without its hash threads.
    if (atStart.length === 0 && /mining on /.test(out)) {
      atStart = tasksOf(child.pid);
      poolAlready = atStart.some((tid) => commOf(child.pid, tid) === 'libuv-worker');
    }
    // The share line is written before the next block's dataset build. The task list
    // here is the one the test compares with a later list.
    if (atShare.length === 0 && / (?:block \d+|share at height \d+, tier \d+)$/m.test(out)) atShare = tasksOf(child.pid);
  });
  child.stderr.on('data', (d) => { out += d; });
  const gone = new Promise((done) => child.once('exit', (code, signal) => { live.delete(child); done({ code, signal }); }));
  return {
    child, gone, out: () => out, atStart: () => atStart, poolAlready: () => poolAlready, atShare: () => atShare,
    stop: () => { child.kill('SIGTERM'); return gone; },
  };
}

async function until(what, check) {
  const end = Date.now() + WAIT_MS;
  for (;;) {
    const r = await check();
    if (r) return r;
    const label = typeof what === 'function' ? what() : what;
    assert.ok(Date.now() < end, `timed out waiting for ${label}`);
    await new Promise((done) => setTimeout(done, 200));
  }
}

let root = null;
test.after(() => {
  for (const child of [...live]) child.kill('SIGKILL');
  if (root) rmSync(root, { recursive: true, force: true });
});

test('shear-k mines a private chain on 2 threads and on the whole machine, and the system shows the count', async () => {
  assert.equal(process.platform, 'linux');
  assert.ok(BIN && WORK, 'QUILL_BINIUS_BIN and QUILL_WORK_DIR must be set');
  const { mkdirSync } = await import('node:fs');
  mkdirSync(WORK, { recursive: true, mode: 0o700 });
  root = mkdtempSync(join(WORK, '.sheark-threads-'));
  const machineThreads = miningCount({
    asked: null,
    cpus: os.availableParallelism(),
    workerBytes: hashWorkerBytes(),
    totalMem: os.totalmem(),
  });
  const runs = [
    { label: 't2-a', args: ['-t', '2'], threads: 2, whole: false },
    { label: 't2-b', args: ['-t', '2'], threads: 2, whole: false },
    { label: 'default-a', args: [], threads: machineThreads, whole: true },
    { label: 'default-b', args: [], threads: machineThreads, whole: true },
  ];
  for (const run of runs) {
    const genesis = `${new Date(Date.now() - 4 * 3600_000).toISOString().slice(0, 19)}Z`;
    const tag = encodeClaimTag(claimKeyTag(randomBytes(48)));
    const node = startNode(['--network', 'regtest', '--regtest-genesis', genesis, '--verifier', BIN, '--datadir', join(root, run.label, 'node'), '--listen', '127.0.0.1:0', '--no-wallet-service', '--miner-listen', '127.0.0.1:0']);
    const up = await node.up;
    assert.equal(up.height, 0, run.label);
    assert.ok(up.minerPort > 0, run.label);
    const shares = join(root, run.label, 'shares.jsonl');
    const miner = startMiner(['--network', 'regtest', '--node', `127.0.0.1:${up.minerPort}`, '--claim-key', tag, '--worker', 'thread-rig', ...run.args], shares);
    const taken = await until(`${run.label} share`, async () => {
      const text = miner.out();
      if (miner.atStart().length === 0) return null;
      if (!/ (?:block \d+|share at height \d+, tier \d+)$/m.test(text)) return null;
      if (/share refused|mining stopped/.test(text)) return { bad: text };
      return { text };
    });
    assert.ok(!taken.bad, taken.bad);
    // Node's pool and the hash threads stay for the whole run and are both named
    // libuv-worker. A dataset build adds four threads of that same name, then joins
    // them and starts four more for the next block. The hash threads are the ones
    // present in two lists that do not share those short-lived threads. The pool is
    // in that set only when it was not already running at the start line.
    const runtimePool = Number(process.env.UV_THREADPOOL_SIZE) || 4;
    const baseline = new Set(miner.atStart());
    const poolAlready = miner.poolAlready();
    let first = miner.atShare().filter((tid) => !baseline.has(tid));
    let detail = `${run.label} no second task list yet`;
    const counted = await until(() => detail, async () => {
      const added = tasksOf(miner.child.pid).filter((tid) => !baseline.has(tid));
      if (first.length === 0) {
        if (added.length === 0) return null;
        first = added;
      }
      const earlier = new Set(first);
      const both = added.filter((tid) => earlier.has(tid));
      const names = both.map((tid) => commOf(miner.child.pid, tid));
      detail = `${run.label} stayed ${both.length} now ${added.length} comm ${[...new Set(names)].join(',')}`;
      if (new Set(names).size !== 1 || names[0] !== 'libuv-worker') return null;
      if (!poolAlready && both.length === run.threads + runtimePool) return { names, hashThreads: run.threads, stayed: both.length };
      if (poolAlready && both.length === run.threads) return { names, hashThreads: run.threads, stayed: both.length };
      return null;
    });
    assert.match(taken.text, new RegExp(`; ${run.threads} threads`), run.label);
    if (run.whole) assert.match(taken.text, new RegExp(`One miner uses your whole rig: ${run.threads} threads`), run.label);
    assert.deepEqual([...new Set(counted.names)], ['libuv-worker'], `${run.label} comm ${counted.names.join(',')}`);
    assert.equal(counted.hashThreads, run.threads, `${run.label} stayed ${counted.stayed} pool already ${poolAlready} runtime pool ${runtimePool}`);
    console.log(`os-threads ${run.label} start=${miner.atStart().length} stayed=${counted.stayed} hash=${counted.hashThreads} poolAlready=${poolAlready}`);
    const lines = readFileSync(shares, 'utf8').trim().split('\n').filter(Boolean);
    assert.ok(lines.length >= 1, run.label);
    const stopped = await miner.stop();
    assert.deepEqual(stopped, { code: 0, signal: null }, taken.text);
    const height = await node.status();
    assert.ok(height.height >= 1 || /share at height/.test(taken.text), `${run.label} chain did not take the share`);
    assert.deepEqual(await node.stop(), { code: 0, signal: null });
  }
  assert.equal(live.size, 0);
});
