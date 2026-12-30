#!/usr/bin/env node
// ShearK-Miner on Shear's Quantum-Immune Ledger Locks: the command. It mines on a node's miner
// port (a Shear Sentinel node: --miner-listen), or on a pool's (--pool), with ShearHash-v3 on
// the ShearHash library's own threads. See ./config.js for the options.
//
// Exit codes: 0 stopped when asked; 1 mining stopped on a fault (a failed hash, or a share's
// secret that could not be kept); 2 the settings were refused or the program is not complete.
import { mkdirSync, readFileSync } from 'node:fs';
import { dirname } from 'node:path';
import os from 'node:os';
import { setHashBackend, shearHashBatch, shearHashSearch, setHashWorkers, hashWorkerBytes, hashPages } from '../../crypto/shear_hash.js';
import { nativesMissing } from '../../sentinel/src/natives.js';
import { sharesFile } from '../../sentinel/src/solo.js';
import { networkLabel, DEFAULT_NETWORK } from '../../sentinel/src/config.js';
import { minerConfig, minerBook, MinerConfigError, USAGE } from './config.js';
import { quillMiner } from './miner.js';
import { dialNode } from './link.js';
import { poolMiner, dialPool, poolSharesFile } from './pool.js';
import { threadNotes, batchFor, THREADS_MAX } from './machine.js';
import { fitPlan } from './hash_mode.js';
import { hideTagText, openScreen, plainStatus, publicLine, terminalKind } from './screen.js';

const say = (line) => process.stdout.write(`${line}\n`);
const stamp = (line) => say(`${new Date().toISOString()} ${line}`);
const shown = (text) => (typeof text === 'string' ? hideTagText(text) : text);
let openScreenRef = null;
let stopping = false;
// How long a stop waits for a share's answer and its receipt before it says
// where the shares are and ends. A pool or a box that is gone must not hang.
const STOP_WAIT_MS = 10_000;

function putTerminalBack() {
  const screen = openScreenRef;
  if (!screen) return;
  try { process.stdout.write(screen.restore()); } catch { /* the terminal is already gone */ }
}

// The first Ctrl+C says it is stopping and puts the cursor back at once.
// A second one ends the program even if a share is still on its way.
function onSignal(screen, status, halt, resolve) {
  let asked = false;
  const stop = () => {
    if (asked) {
      putTerminalBack();
      process.exit(0);
    }
    asked = true;
    stopping = true;
    clearInterval(status);
    if (screen) {
      say('stopping');
      say(screen.summary());
    } else stamp('stopping');
    putTerminalBack();
    let timer;
    const cap = new Promise((done) => {
      timer = setTimeout(() => done('out'), STOP_WAIT_MS);
    });
    const wait = Promise.resolve().then(() => halt()).then(() => 'done', () => 'done');
    Promise.race([wait, cap]).then((which) => {
      clearTimeout(timer);
      if (which === 'out') stamp('stopping took too long: your shares are in the shares file');
      resolve(0);
    });
  };
  process.on('SIGINT', stop);
  process.on('SIGTERM', stop);
}
const STATUS_MS = 60_000;
const REDRAW_MS = 1_000;

// A terminal redraws. A pipe, --plain, or NO_COLOR prints plain lines.
function liveScreen(config) {
  if (process.stdout.isTTY !== true || config.plain === true || process.env.NO_COLOR !== undefined) return null;
  const screen = openScreen({
    columns: process.stdout.columns || 80,
    rows: process.stdout.rows || 24,
    theme: 'dark',
    terminal: terminalKind(process.platform, process.env),
    now: () => new Date(),
  });
  openScreenRef = screen;
  process.stdout.on('resize', () => {
    screen.resize(process.stdout.columns || 80, process.stdout.rows || 24);
  });
  return screen;
}

// Temperature only when the system file is readable without extra rights. A miss is left out.
function temperatureText() {
  if (process.platform !== 'linux') return null;
  try {
    const raw = Number(readFileSync('/sys/class/thermal/thermal_zone0/temp', 'utf8'));
    if (!Number.isFinite(raw)) return null;
    return `${Math.round(raw / 1000)} C`;
  } catch {
    return null;
  }
}
const threadsText = (n) => `${n} ${n === 1 ? 'thread' : 'threads'}`;

// The thread count, taken before the first batch. No --threads and no SHEAR_THREADS uses the
// whole machine. A given count is kept. Returns the count, or null when the library cannot take it.
function setUpThreads(config, plan) {
  const cpus = os.availableParallelism();
  const count = plan.threads;
  if (!Number.isSafeInteger(count) || count < 1 || count > THREADS_MAX || !setHashWorkers(count)) {
    process.stderr.write('shear-k: this ShearHash library cannot set its thread count: unpack the whole pack again\n');
    return null;
  }
  for (const note of threadNotes({
    threads: count,
    cpus,
    workerBytes: hashWorkerBytes(),
    totalMem: os.totalmem(),
    mode: plan.mode,
  })) stamp(note);
  if (config.threads === null) {
    stamp(`One miner uses your whole rig: ${threadsText(count)}`);
    stamp('Updating: close your old miner windows, then start the new one.');
  }
  return count;
}

async function main() {
  let config;
  try {
    config = minerConfig(process.argv.slice(2));
  } catch (e) {
    if (!(e instanceof MinerConfigError)) throw e;
    process.stderr.write(`shear-k: ${e.message}\nTry --help.\n`);
    return 2;
  }
  if (config.help) {
    // The corner label is the public testnet's (C-1048); mainnet, the default network, has none.
    const label = networkLabel(DEFAULT_NETWORK);
    say(`${label === null ? '' : `${label}\n\n`}${USAGE.trimEnd()}`);
    return 0;
  }
  if (config.version) {
    const pkg = JSON.parse(readFileSync(new URL('./package.json', import.meta.url), 'utf8'));
    say(`shear-k ${pkg.version}`);
    return 0;
  }
  // A pool is told by its book's name in its login answer: the miner makes no link of its
  // own to a node, so it needs no genesis.
  const book = config.pool === null ? minerBook(config.network) : null;
  if (config.pool === null && book === null) {
    process.stderr.write(`shear-k: the ${config.book} network is not open yet: its genesis is not set. Use --network regtest for a developer chain.\n`);
    return 2;
  }
  const missing = nativesMissing();
  if (missing !== null) {
    process.stderr.write(`shear-k: ${missing}\n`);
    return 2;
  }
  // The fast mode keeps one full dataset and one cache. A machine without room for
  // them at the wanted count hashes the light way, or uses fewer threads when neither fits.
  const plan = fitPlan({
    asked: config.threads,
    cpus: os.availableParallelism(),
    freeBytes: os.freemem(),
    max: THREADS_MAX,
  });
  const hashMode = setHashBackend(plan.mode);
  if (plan.line) stamp(plan.line);
  mkdirSync(dirname(config.shares), { recursive: true, mode: 0o700 });
  const kept = config.pool === null ? sharesFile(config.shares) : poolSharesFile(config.shares);
  const label = networkLabel(config.network);
  if (label !== null) stamp(label);
  let lastFault = null;
  // The wallet's pickup key, when one is given: each share's secret is then also left at the
  // pool, sealed to it (quill/pickup.js). Loaded only when asked for.
  let uploader = null;
  if (config.pickupKey !== null) {
    const { decodePickupKey } = await import('../../crypto/qr/share_pickup.js');
    const { pickupUploader } = await import('./pickup.js');
    let to;
    try {
      to = decodePickupKey(config.pickupKey);
    } catch {
      kept.close();
      process.stderr.write('shear-k: pickup key: a character is mistyped or missing. Copy the shp1 key your wallet shows for pickup again, whole.\n');
      return 2;
    }
    let lastReceiptFault = null;
    uploader = pickupUploader({
      to,
      api: config.pickupApi,
      worker: config.worker,
      onEvent: (e) => {
        if (e.type === 'receipt') lastReceiptFault = null;
        else if (e.type === 'receipt_failed' && e.reason !== lastReceiptFault) {
          stamp(`a share's sealed secret could not be left at the pool: ${publicLine(e.reason)}. It is in your shares file, which your wallet can read.`);
          lastReceiptFault = e.reason;
        }
      },
    });
  }
  const threads = setUpThreads(config, plan);
  if (threads === null) {
    kept.close();
    return 2;
  }
  const batch = batchFor(threads);
  const done = config.pool !== null ? onPool(config, kept, uploader, threads, batch, hashMode) : new Promise((resolve) => {
    const screen = liveScreen(config);
    const note = (line) => {
      if (screen) screen.event({ type: 'note', text: line });
      else stamp(line);
    };
    const miner = quillMiner({
      dial: () => dialNode({ host: config.node.host, port: config.node.port, book }),
      worker: config.worker,
      claimKey: config.claimKey,
      keep: kept.keep,
      hashSearch: shearHashSearch,
      batch,
      onEvent: (e) => {
        // A node that cannot be reached is told once for each reason, not at every try.
        if (e.type === 'unreached' || e.type === 'lost') {
          if (e.reason !== lastFault) note(`${e.type === 'unreached' ? 'cannot reach the node' : 'the link to the node ended'}: ${publicLine(e.reason)}; trying again`);
          lastFault = e.reason;
          if (screen && e.type === 'lost') screen.event({ type: 'lost' });
          return;
        }
        lastFault = null;
        if (screen) {
          if (e.type === 'block') screen.event({ type: 'block', height: e.height, phase: e.phase, committedHeight: e.committedHeight, id: e.id });
          else if (e.type === 'job') screen.event({ type: 'job', prev: e.prev, bits: e.bits, timeMs: e.timeMs, height: e.height, answerMs: e.answerMs, confirm: e.confirm });
          else if (e.type === 'share') screen.event({ type: 'share' });
          else if (e.type === 'refused') screen.event({ type: 'refused', reason: e.reason });
          else if (e.type === 'stopped') {
            clearInterval(status);
            process.stdout.write(screen.restore());
            say(screen.summary());
            say(`mining stopped: ${publicLine(e.reason)}`);
            resolve(1);
          }
          if (e.type === 'share' || e.type === 'block' || e.type === 'refused' || e.type === 'job') process.stdout.write(screen.place());
          return;
        }
        if (e.type === 'block') stamp(`block ${e.height}`);
        else if (e.type === 'share') stamp(`share at height ${e.height}, tier ${e.tier}`);
        else if (e.type === 'refused') stamp(`share refused: ${publicLine(e.reason)}`);
        else if (e.type === 'stopped') {
          stamp(`mining stopped: ${publicLine(e.reason)}`);
          clearInterval(status);
          resolve(1);
        }
      },
    });
    if (screen) {
      const pkg = JSON.parse(readFileSync(new URL('./package.json', import.meta.url), 'utf8'));
      const temp = temperatureText();
      screen.facts({
        version: pkg.version,
        network: config.network,
        worker: config.worker,
        threads,
        cpus: os.availableParallelism(),
        processor: os.cpus()?.[0]?.model ?? null,
        hashMode,
        node: {},
        pages: hashPages(),
        ...(temp ? { temperature: temp } : {}),
      });
      for (const line of threadNotes({ threads, cpus: os.availableParallelism(), workerBytes: hashWorkerBytes(), totalMem: os.totalmem() })) {
        screen.event({ type: 'note', text: line });
      }
    }
    const status = setInterval(() => {
      const s = miner.stats;
      if (screen) {
        screen.sample(s.hashes);
        if (Number.isInteger(miner.tipHeight)) screen.seenHeight(miner.tipHeight);
        screen.facts({ memoryUsed: `${Math.round(process.memoryUsage().rss / (1024 * 1024))} MiB` });
        process.stdout.write(screen.place());
        return;
      }
      stamp(plainStatus({ rate: miner.hashesPerSec, shares: s.shares, blocks: s.blocks, refused: s.refused, tip: miner.tipHeight ?? null }));
    }, screen ? REDRAW_MS : STATUS_MS);
    onSignal(screen, status, () => miner.stop(), resolve);
    if (screen) process.stdout.write(screen.place());
    else stamp(`mining on your node as ${shown(config.worker)}; secrets kept in ${config.shares}; ${threadsText(threads)}`);
    miner.start();
  });
  const code = await done;
  kept.close();
  return code;
}

const percent = (bps) => `${bps / 100}%`;

// Mining on a pool: the same lines, without a tip (a pool tells none).
function onPool(config, kept, uploader, threads, batch, hashMode) {
  let lastFault = null;
  return new Promise((resolve) => {
    const screen = liveScreen(config);
    let reconnects = 0;
    const note = (line) => {
      if (screen) screen.event({ type: 'note', text: line });
      else stamp(line);
    };
    const miner = poolMiner({
      dial: () => dialPool({ host: config.pool.host, port: config.pool.port, worker: config.worker, book: config.book, tls: config.pool.tls, maxFeeBps: config.maxFeeBps }),
      claimKey: config.claimKey,
      keep: kept.keep,
      hashSearch: shearHashSearch,
      hashBatch: shearHashBatch,
      batch,
      onAccepted: uploader === null ? null : (share) => uploader.accepted(share),
      onEvent: (e) => {
        // A pool that gives no job is told once for each reason, not at every try.
        if (e.type === 'unreached' || e.type === 'lost') {
          const why = e.reason === 'pool_syncing' ? 'the pool is syncing its chain' : e.reason === 'pool_book' ? `the pool is not on ${config.book}` : e.reason;
          if (e.reason !== lastFault) note(`${e.type === 'unreached' ? 'no job from the pool' : 'the pool hung up'}: ${publicLine(why)}; trying again`);
          lastFault = e.reason;
          if (screen && e.type === 'lost') {
            reconnects += 1;
            screen.event({ type: 'lost' });
            screen.facts({ pool: { reconnects } });
          }
          return;
        }
        lastFault = null;
        if (screen) {
          if (e.type === 'share') screen.event({ type: 'share' });
          else if (e.type === 'block') screen.event({ type: 'block', phase: e.phase || 'committing', id: e.id });
          else if (e.type === 'job') screen.event({ type: 'job', prev: e.prev, bits: e.bits, timeMs: e.timeMs, answerMs: e.answerMs, confirm: e.confirm });
          else if (e.type === 'stale') screen.event({ type: 'stale' });
          else if (e.type === 'refused') screen.event({ type: 'refused', reason: e.reason });
          else if (e.type === 'fee') screen.facts({ pool: { feeText: e.feeBps === 0 ? 'none' : percent(e.feeBps) } });
          else if (e.type === 'stopped') {
            const why = e.reason === 'pool_fee'
              ? `mining stopped: this pool takes ${percent(e.feeBps)} of each share, and you allow ${config.maxFeeBps === 0 ? 'no fee' : `${percent(config.maxFeeBps)} at most`}. To mine on it, start again with --max-fee ${e.feeBps / 100}`
              : `mining stopped: ${publicLine(e.reason)}`;
            clearInterval(status);
            drained().then(() => {
              process.stdout.write(screen.restore());
              say(screen.summary());
              say(why);
              resolve(1);
            });
          }
          if (!stopping && (e.type === 'share' || e.type === 'block' || e.type === 'stale' || e.type === 'refused' || e.type === 'job')) process.stdout.write(screen.place());
          return;
        }
        if (e.type === 'share') stamp(`share taken, tier ${e.tier}`);
        else if (e.type === 'stale') stamp('share too late: the chain had moved on');
        else if (e.type === 'refused') stamp(`share refused: ${publicLine(e.reason)}`);
        else if (e.type === 'fee') stamp(e.feeBps === 0 ? 'the pool takes no fee' : `the pool takes ${percent(e.feeBps)} of each share you find (you allow up to ${percent(config.maxFeeBps)})`);
        else if (e.type === 'stopped') {
          stamp(e.reason === 'pool_fee'
            ? `mining stopped: this pool takes ${percent(e.feeBps)} of each share, and you allow ${config.maxFeeBps === 0 ? 'no fee' : `${percent(config.maxFeeBps)} at most`}. To mine on it, start again with --max-fee ${e.feeBps / 100}`
            : `mining stopped: ${publicLine(e.reason)}`);
          clearInterval(status);
          drained().then(() => resolve(1));
        }
      },
    });
    if (screen) {
      const pkg = JSON.parse(readFileSync(new URL('./package.json', import.meta.url), 'utf8'));
      const temp = temperatureText();
      screen.facts({
        version: pkg.version,
        network: config.network,
        worker: config.worker,
        threads,
        cpus: os.availableParallelism(),
        processor: os.cpus()?.[0]?.model ?? null,
        hashMode,
        pool: { name: `${config.pool.host}:${config.pool.port}`, reconnects: 0 },
        pages: hashPages(),
        ...(temp ? { temperature: temp } : {}),
      });
    }
    // The receipts on their way are given their last try before the program ends.
    const drained = () => Promise.resolve(uploader === null ? null : uploader.drain()).catch(() => {});
    const status = setInterval(() => {
      const s = miner.stats;
      if (screen) {
        screen.sample(s.hashes);
        screen.facts({ memoryUsed: `${Math.round(process.memoryUsage().rss / (1024 * 1024))} MiB` });
        process.stdout.write(screen.place());
        return;
      }
      const left = uploader === null ? null : uploader.stats.left;
      stamp(plainStatus({ rate: miner.hashesPerSec, accepted: s.shares, stale: s.stale, refused: s.refused, ...(left == null ? {} : { left }) }));
    }, screen ? REDRAW_MS : STATUS_MS);
    onSignal(screen, status, () => miner.stop().then(() => drained()), resolve);
    if (screen) process.stdout.write(screen.place());
    else stamp(`mining on the pool ${config.pool.host}:${config.pool.port}${config.pool.tls ? ' over TLS' : ''} as ${shown(config.worker)}; secrets kept in ${config.shares}${uploader === null ? '' : `, and left sealed for your wallet at ${config.pickupApi}`}; ${threadsText(threads)}`);
    miner.start();
  });
}

function failOut(e) {
  putTerminalBack();
  process.stderr.write(`shear-k: ${e?.stack ?? e}\n`);
  process.exit(1);
}

process.on('uncaughtException', failOut);
process.on('unhandledRejection', failOut);

main().then((code) => {
  process.exitCode = code;
  // Timers and the link are let go: the process ends with the code.
  setImmediate(() => process.exit(code));
}, failOut);
