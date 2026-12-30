// Lanes round 1, D5. Uncommitted. Three runs on a private node: share of time in dataset rebuilds.
// QUILL_BINIUS_BIN and QUILL_WORK_DIR must be set. Nothing here is committed.
import { fork } from 'node:child_process';
import { mkdtempSync, rmSync, mkdirSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { randomBytes } from 'node:crypto';
import { claimKeyTag } from '../../crypto/qr/dins.js';
import { QR_REGTEST_BOOK } from '../../crypto/qr/params.js';
import { encodeClaimTag } from '../../crypto/qr/claim_tag_text.js';
import { setHashBackend, setHashWorkers, shearHashSearch, hashKeyBuilds, shearHash } from '../../crypto/shear_hash.js';
import { encodeHeader, QHEADER_VERSION } from '../../crypto/qr/block.js';
import { tierWork } from '../../crypto/qr/share_dag.js';
import { quillMiner } from '../quill/miner.js';
import { dialNode } from '../quill/link.js';

const HERE = dirname(fileURLToPath(import.meta.url));
const SENTINEL = join(HERE, '..', '..', 'sentinel', 'bin', 'shear-sentinel.js');
const BIN = process.env.QUILL_BINIUS_BIN;
const WORK = process.env.QUILL_WORK_DIR;
const RUN_MS = 60_000;
const LIVE = new Set();

function startNode(datadir) {
  const child = fork(SENTINEL, [
    '--network', 'regtest',
    '--regtest-genesis', `${new Date(Date.now() - 4 * 3600_000).toISOString().slice(0, 19)}Z`,
    '--verifier', BIN,
    '--datadir', datadir,
    '--listen', '127.0.0.1:0',
    '--no-wallet-service',
    '--miner-listen', '127.0.0.1:0',
  ], { stdio: ['ignore', 'pipe', 'pipe', 'ipc'] });
  LIVE.add(child);
  const out = [];
  child.stdout.on('data', (d) => out.push(String(d)));
  child.stderr.on('data', (d) => out.push(String(d)));
  const up = new Promise((done, failed) => {
    child.once('message', (m) => (m?.type === 'up' ? done(m) : failed(new Error(`first message ${JSON.stringify(m)}`))));
    child.once('exit', (code, signal) => failed(new Error(`node ended ${code} ${signal} ${out.join('')}`)));
  });
  return {
    up,
    stop: () => new Promise((done) => {
      child.once('exit', () => { LIVE.delete(child); done(); });
      child.kill('SIGTERM');
    }),
  };
}

async function oneSetup() {
  const header = encodeHeader({
    version: QHEADER_VERSION,
    prev: randomBytes(48),
    bodyRoot: randomBytes(48),
    timeMs: 1n,
    bits: 1,
    nonce: 1n,
  });
  const before = hashKeyBuilds();
  const t0 = performance.now();
  shearHash(header);
  const ms = performance.now() - t0;
  const built = hashKeyBuilds() - before;
  return { ms, built };
}

async function runOnce(root, n) {
  const node = startNode(join(root, `n${n}`));
  const up = await node.up;
  const tag = claimKeyTag(randomBytes(48));
  const counts = { buildMs: 0, hashMs: 0, builds: 0, searches: 0, shares: 0 };
  const hashSearch = async (header, workHex, count, mark) => {
    const t0 = performance.now();
    const b0 = hashKeyBuilds();
    let saw = null;
    const poll = setInterval(() => {
      const b = hashKeyBuilds();
      if (saw === null && b > b0) saw = performance.now();
    }, 20);
    try {
      return await shearHashSearch(header, workHex, count, mark);
    } finally {
      clearInterval(poll);
      const t1 = performance.now();
      const grew = hashKeyBuilds() - b0;
      if (grew > 0) {
        const at = saw ?? t0;
        counts.buildMs += Math.max(0, at - t0);
        counts.hashMs += Math.max(0, t1 - at);
        counts.builds += grew;
      } else {
        counts.hashMs += t1 - t0;
      }
      counts.searches += 1;
    }
  };
  const miner = quillMiner({
    dial: () => dialNode({ host: '127.0.0.1', port: up.minerPort, book: QR_REGTEST_BOOK }),
    worker: 'lanes-rig',
    claimKey: tag,
    keep: () => true,
    hashSearch,
    onEvent: (e) => { if (e.type === 'share' || e.type === 'block') counts.shares += 1; },
  });
  const wall0 = performance.now();
  miner.start();
  await new Promise((r) => setTimeout(r, RUN_MS));
  miner.stop();
  await new Promise((r) => setTimeout(r, 500));
  const wall = performance.now() - wall0;
  await node.stop();
  const spend = counts.buildMs + counts.hashMs;
  const share = spend > 0 ? counts.buildMs / spend : 0;
  console.log(`D5 run ${n} wall ${wall.toFixed(0)} buildMs ${counts.buildMs.toFixed(0)} hashMs ${counts.hashMs.toFixed(0)} builds ${counts.builds} searches ${counts.searches} shares ${counts.shares} share ${(share * 100).toFixed(2)}`);
  return { ...counts, wall, share };
}

async function capped(root) {
  const node = startNode(join(root, 'cap'));
  const up = await node.up;
  const link = await dialNode({ host: '127.0.0.1', port: up.minerPort, book: QR_REGTEST_BOOK });
  link.send({ t: 1, worker: Buffer.from('lanes-rig', 'latin1') });
  const tip = await link.firstTip();
  if (tip == null) throw new Error('no tip');
  const rows = [];
  for (let n = 0; n < 3; n += 1) {
    const header = encodeHeader({
      version: QHEADER_VERSION,
      prev: tip.id,
      bodyRoot: randomBytes(48),
      timeMs: 1n,
      bits: tip.bits ?? 1,
      nonce: (8n << 56n) | BigInt(n + 1),
    });
    const mark = new Uint8Array(new SharedArrayBuffer(4));
    const timer = setTimeout(() => { mark[0] = 1; }, 15_000);
    const b0 = hashKeyBuilds();
    const t0 = performance.now();
    let saw = null;
    const poll = setInterval(() => {
      if (saw === null && hashKeyBuilds() > b0) saw = performance.now();
    }, 20);
    const found = await shearHashSearch(header, tierWork(62).toString(16), Number.MAX_SAFE_INTEGER, mark);
    clearInterval(poll);
    clearTimeout(timer);
    const wall = performance.now() - t0;
    const buildMs = saw == null ? 0 : saw - t0;
    rows.push({ wall, buildMs, builds: hashKeyBuilds() - b0, hashes: found.hashes });
    console.log(`D5 cap ${n} wall ${wall.toFixed(0)} buildMs ${buildMs.toFixed(0)} builds ${hashKeyBuilds() - b0} hashes ${found.hashes} share ${(buildMs / wall * 100).toFixed(2)}`);
  }
  link.close();
  await node.stop();
  return rows;
}

const root = mkdtempSync(join(WORK, '.lanes-d5-'));
try {
  if (!BIN || !WORK) throw new Error('QUILL_BINIUS_BIN and QUILL_WORK_DIR must be set');
  mkdirSync(WORK, { recursive: true, mode: 0o700 });
  assertWorkers();
  const setups = [];
  for (let i = 0; i < 3; i += 1) setups.push(await oneSetup());
  for (const s of setups) console.log(`D5 setup ms ${s.ms.toFixed(0)} built ${s.built}`);
  for (let n = 1; n <= 3; n += 1) await runOnce(root, n);
  await capped(root);
  console.log('D5-DONE');
} finally {
  for (const child of LIVE) child.kill('SIGKILL');
  rmSync(root, { recursive: true, force: true });
}

function assertWorkers() {
  const backend = setHashBackend('jit-full');
  if (backend !== 'jit-full') throw new Error(`backend ${backend}`);
  if (setHashWorkers(2) !== true) throw new Error('workers not taken');
  void encodeClaimTag;
}
