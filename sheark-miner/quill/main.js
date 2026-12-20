#!/usr/bin/env node
// ShearK-Miner on Shear's Quantum-Immune Ledger Locks: the command. It mines on a node's miner
// port (a Shear Sentinel node: --miner-listen), or on a pool's (--pool), with ShearHash-v3 on
// the ShearHash library's own threads. See ./config.js for the options.
//
// Exit codes: 0 stopped when asked; 1 mining stopped on a fault (a failed hash, or a share's
// secret that could not be kept); 2 the settings were refused or the program is not complete.
import { mkdirSync, readFileSync } from 'node:fs';
import { dirname } from 'node:path';
import { setHashBackend, shearHashBatch } from '../../crypto/shear_hash.js';
import { nativesMissing } from '../../sentinel/src/natives.js';
import { sharesFile } from '../../sentinel/src/solo.js';
import { networkLabel, DEFAULT_NETWORK } from '../../sentinel/src/config.js';
import { minerConfig, minerBook, MinerConfigError, USAGE } from './config.js';
import { quillMiner } from './miner.js';
import { dialNode } from './link.js';
import { poolMiner, dialPool, poolSharesFile } from './pool.js';

const say = (line) => process.stdout.write(`${line}\n`);
const stamp = (line) => say(`${new Date().toISOString()} ${line}`);
const STATUS_MS = 60_000;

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
  // RandomX light, with its JIT: every share has its own key, so a full dataset would be
  // built again for every share.
  setHashBackend('jit');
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
          stamp(`a share's sealed secret could not be left at the pool: ${e.reason}. It is in your shares file, which your wallet can read.`);
          lastReceiptFault = e.reason;
        }
      },
    });
  }
  const done = config.pool !== null ? onPool(config, kept, uploader) : new Promise((resolve) => {
    const miner = quillMiner({
      dial: () => dialNode({ host: config.node.host, port: config.node.port, book }),
      worker: config.worker,
      claimKey: config.claimKey,
      keep: kept.keep,
      hashBatch: shearHashBatch,
      onEvent: (e) => {
        // A node that cannot be reached is told once for each reason, not at every try.
        if (e.type === 'unreached' || e.type === 'lost') {
          if (e.reason !== lastFault) stamp(`${e.type === 'unreached' ? 'cannot reach the node' : 'the link to the node ended'}: ${e.reason}; trying again`);
          lastFault = e.reason;
          return;
        }
        lastFault = null;
        if (e.type === 'block') stamp(`block ${e.height}`);
        else if (e.type === 'share') stamp(`share at height ${e.height}, tier ${e.tier}`);
        else if (e.type === 'refused') stamp(`share refused: ${e.reason}`);
        else if (e.type === 'stopped') {
          stamp(`mining stopped: ${e.reason}`);
          clearInterval(status);
          resolve(1);
        }
      },
    });
    const status = setInterval(() => {
      const s = miner.stats;
      stamp(`${Math.round(miner.hashesPerSec)} hashes a second, ${s.shares} shares, ${s.blocks} blocks, ${s.refused} refused, tip ${miner.tipHeight ?? 'none: no node answers'}`);
    }, STATUS_MS);
    const stop = () => {
      miner.stop();
      clearInterval(status);
      stamp('stopped');
      resolve(0);
    };
    process.once('SIGINT', stop);
    process.once('SIGTERM', stop);
    stamp(`mining on ${config.node.host}:${config.node.port} as ${config.worker}; secrets kept in ${config.shares}`);
    miner.start();
  });
  const code = await done;
  kept.close();
  return code;
}

const percent = (bps) => `${bps / 100}%`;

// Mining on a pool: the same lines, without a tip (a pool tells none).
function onPool(config, kept, uploader) {
  let lastFault = null;
  return new Promise((resolve) => {
    const miner = poolMiner({
      dial: () => dialPool({ host: config.pool.host, port: config.pool.port, worker: config.worker, book: config.book, tls: config.pool.tls, maxFeeBps: config.maxFeeBps }),
      claimKey: config.claimKey,
      keep: kept.keep,
      hashBatch: shearHashBatch,
      onAccepted: uploader === null ? null : (share) => uploader.accepted(share),
      onEvent: (e) => {
        // A pool that gives no job is told once for each reason, not at every try.
        if (e.type === 'unreached' || e.type === 'lost') {
          const why = e.reason === 'pool_syncing' ? 'the pool is syncing its chain' : e.reason === 'pool_book' ? `the pool is not on ${config.book}` : e.reason;
          if (e.reason !== lastFault) stamp(`${e.type === 'unreached' ? 'no job from the pool' : 'the pool hung up'}: ${why}; trying again`);
          lastFault = e.reason;
          return;
        }
        lastFault = null;
        if (e.type === 'share') stamp(`share taken, tier ${e.tier}`);
        else if (e.type === 'stale') stamp('share too late: the chain had moved on');
        else if (e.type === 'refused') stamp(`share refused: ${e.reason}`);
        else if (e.type === 'fee') stamp(e.feeBps === 0 ? 'the pool takes no fee' : `the pool takes ${percent(e.feeBps)} of each share you find (you allow up to ${percent(config.maxFeeBps)})`);
        else if (e.type === 'stopped') {
          stamp(e.reason === 'pool_fee'
            ? `mining stopped: this pool takes ${percent(e.feeBps)} of each share, and you allow ${config.maxFeeBps === 0 ? 'no fee' : `${percent(config.maxFeeBps)} at most`}. To mine on it, start again with --max-fee ${e.feeBps / 100}`
            : `mining stopped: ${e.reason}`);
          clearInterval(status);
          drained().then(() => resolve(1));
        }
      },
    });
    // The receipts on their way are given their last try before the program ends.
    const drained = () => Promise.resolve(uploader === null ? null : uploader.drain()).catch(() => {});
    const status = setInterval(() => {
      const s = miner.stats;
      stamp(`${Math.round(miner.hashesPerSec)} hashes a second, ${s.shares} shares taken, ${s.stale} too late, ${s.refused} refused${uploader === null ? '' : `, ${uploader.stats.left} sealed secrets left for your wallet`}`);
    }, STATUS_MS);
    const stop = () => {
      clearInterval(status);
      Promise.resolve(miner.stop()).then(drained).then(() => {
        stamp('stopped');
        resolve(0);
      });
    };
    process.once('SIGINT', stop);
    process.once('SIGTERM', stop);
    stamp(`mining on the pool ${config.pool.host}:${config.pool.port}${config.pool.tls ? ' over TLS' : ''} as ${config.worker}; secrets kept in ${config.shares}${uploader === null ? '' : `, and left sealed for your wallet at ${config.pickupApi}`}`);
    miner.start();
  });
}

main().then((code) => {
  process.exitCode = code;
  // Timers and the link are let go: the process ends with the code.
  setImmediate(() => process.exit(code));
}, (e) => {
  process.stderr.write(`shear-k: ${e?.stack ?? e}\n`);
  process.exit(1);
});
