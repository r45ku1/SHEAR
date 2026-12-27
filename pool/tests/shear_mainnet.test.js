// The mainnet pool (Owner rulings of 20 Dec 2026). With no network named the pool starts on
// shear-mainnet-q1, on its pinned genesis (2026-12-21T00:00:00Z, 17 bits, no opening note:
// the mainnet premine is 0 SHE), and only in front of its Sentinel node, whose peer port is
// 127.0.0.1:30303 unless another is named. Its pages name mainnet and carry no testnet text.
// The Sentinel node here is a fixture node of that genesis on loopback; no live node is dialled.
import test from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import net from 'node:net';
import { mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import * as params from '../../crypto/qr/params.js';
import { QR_NETWORKS, RESERVE_LOCK_VOTES, bookId, genesisTimeMs } from '../../crypto/qr/params.js';
import { genesisAllocation, genesisHeader, headerId } from '../../crypto/qr/block.js';
import { RESERVE_MAINNET } from '../../crypto/qr/reserve.js';
import { UNIT_HIDDEN } from '../../crypto/qr/reserve_tx.js';
import { CLAIM_SLOTS } from '../../crypto/qr/dins.js';
import { encodePayCode } from '../../crypto/qr/pay_code.js';
import { deliveryKeys } from '../../crypto/qr/note_seal.js';
import { walletKeys } from '../../crypto/qr/tx_build.js';
import { MAINNET_DATE, mainnetSentinel, mainnetSpec } from './support/mainnet_sentinel.mjs';

const here = dirname(fileURLToPath(import.meta.url));
const repo = join(here, '../..');
const MAINNET = QR_NETWORKS.mainnet.name;

function pay() {
  const seed = Buffer.alloc(32, 0x5a);
  const keys = walletKeys(seed);
  const { d, addr } = keys.address(0);
  const to = deliveryKeys(seed, 0);
  return encodePayCode({ addr, d, xPublic: to.xPublic, hqcPublic: to.hqcPublic });
}

async function until(check, ms = 20000) {
  const end = Date.now() + ms;
  while (!(await check())) {
    assert.ok(Date.now() < end, 'timed out');
    await new Promise((r) => setTimeout(r, 50));
  }
}

// A loopback port that is free now (the stats setting takes no port 0).
function freePort() {
  return new Promise((resolve, reject) => {
    const srv = net.createServer();
    srv.on('error', reject);
    srv.listen(0, '127.0.0.1', () => {
      const { port } = srv.address();
      srv.close(() => resolve(port));
    });
  });
}

async function stats(port) {
  const r = await fetch(`http://127.0.0.1:${port}/api/stats`);
  assert.equal(r.status, 200);
  return r.json();
}

function spawnPool(env, unset = []) {
  const base = { ...process.env, SHEAR_FEE_BPS: '', SHEAR_FEE_DIR: '', SHEAR_FEE_TAG: '', SHEAR_STRATUM: '0', ...env };
  for (const k of unset) delete base[k];
  const child = spawn(process.execPath, ['pool/src/main.js'], { cwd: repo, env: base, stdio: ['ignore', 'pipe', 'pipe'] });
  let out = '';
  let err = '';
  child.stdout.on('data', (c) => { out += c.toString('utf8'); });
  child.stderr.on('data', (c) => { err += c.toString('utf8'); });
  const exited = new Promise((resolve) => child.on('exit', (code) => resolve(code)));
  return { child, exited, text: () => out, err: () => err };
}

function listening(run) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('boot_timeout')), 20000);
    const take = () => {
      const text = run.text();
      if (!text.includes('\n')) return false;
      clearTimeout(timer);
      resolve(JSON.parse(text.slice(0, text.indexOf('\n'))));
      return true;
    };
    if (take()) return;
    run.child.stdout.on('data', take);
    run.child.on('exit', (code) => {
      if (take()) return;
      clearTimeout(timer);
      reject(new Error(`boot_exit_${code}:${run.err()}`));
    });
  });
}

test('the mainnet genesis is pinned: 2026-12-21T00:00:00Z, 17 bits, no opening note', () => {
  assert.equal(typeof params.pinnedGenesis, 'function', 'params.js names the pinned genesis');
  const pin = params.pinnedGenesis('mainnet');
  assert.notEqual(pin, null);
  assert.equal(pin.name, MAINNET);
  assert.equal(Date.UTC(2026, 11, 21, 0, 0, 0), 1797811200000);
  // (The pin of the node's release, v11.3.1, holds the time in ms and no date beside it.)
  assert.equal(pin.timeMs, 1797811200000n);
  assert.equal(new Date(Number(pin.timeMs)).toISOString().replace('.000Z', 'Z'), MAINNET_DATE);
  assert.equal(pin.bits, 0x00110000);
  assert.equal(pin.bits, 1114112);
  assert.equal(pin.note, null);
  // The id is the header of the date, the bits and an empty ledger, built here without the pin.
  const spec = mainnetSpec();
  assert.equal(genesisTimeMs(spec), 1797811200000n);
  const id = headerId(genesisHeader(spec));
  assert.equal(pin.id.length, 48);
  assert.deepEqual(pin.id, id);
  assert.deepEqual(pin.book, bookId(MAINNET, id));
  // The bytes are the caller's own.
  pin.id.fill(0);
  assert.deepEqual(params.pinnedGenesis('mainnet').id, id);
});

test('mainnet pays no one at genesis: 0 SHE, also when a pay code is given', () => {
  assert.equal(genesisAllocation({ ...mainnetSpec(), genesisPay: pay() }), null);
  assert.deepEqual(headerId(genesisHeader({ ...mainnetSpec(), genesisPay: pay() })), params.pinnedGenesis('mainnet').id);
});

test('the mainnet locks hold: 26 slots a claim, votes hide their lock size (C-1125 option B)', () => {
  assert.equal(CLAIM_SLOTS, 26);
  assert.equal(UNIT_HIDDEN, 255);
  assert.deepEqual([...RESERVE_LOCK_VOTES], [1n, 2n]);
  assert.equal(QR_NETWORKS.mainnet.genesisBits, 0x00110000);
});

test('a pool on shear-mainnet-q1 opens the pinned genesis and follows its Sentinel node', async () => {
  const { startShearPool } = await import('../src/shear_boot.js');
  const verifyDir = mkdtempSync(join(tmpdir(), 'shear-mainnet-verify-'));
  const up = await mainnetSentinel();
  let live = null;
  try {
    live = await startShearPool({ book: MAINNET, sentinel: up.sentinel, stats: { host: '127.0.0.1', port: 0 }, verifyDir });
    assert.equal(live.book, MAINNET);
    assert.deepEqual(live.node.genesis.id, params.pinnedGenesis('mainnet').id);
    assert.deepEqual(live.node.network.book, params.pinnedGenesis('mainnet').book);
    assert.deepEqual(live.node.network.reserve, RESERVE_MAINNET);
    // Its node follows no chain without mainnet's pinned block, as the
    // Sentinel of the release does.
    const cp = params.pinnedCheckpoint('mainnet');
    assert.notEqual(cp, null);
    assert.equal(live.node.checkpoint.height, cp.height);
    assert.ok(live.node.checkpoint.id.equals(cp.id));
    assert.equal(live.node.checkpoint.work, cp.work);
    // And it keeps every proof of its chain: the public supply figures are checked from them.
    assert.equal(live.node.keepProofs, true);
    await until(() => live.ready());
    const s = await stats(live.statsPort);
    assert.equal(s.book, MAINNET);
    assert.equal(s.height, 0);
  } finally {
    if (live !== null) await live.close();
    await up.close();
    rmSync(verifyDir, { recursive: true, force: true });
  }
});

test('mainnet without a Sentinel node stays unready, and takes no genesis date or pay code', async () => {
  const { startShearPool } = await import('../src/shear_boot.js');
  await assert.rejects(() => startShearPool({ book: MAINNET }), (e) => e.code === 'book_unready');
  const sentinel = { host: '127.0.0.1', port: 1 };
  await assert.rejects(() => startShearPool({ book: MAINNET, sentinel, genesis: '2026-12-22T00:00:00Z' }), (e) => e.code === 'genesis_pinned');
  await assert.rejects(() => startShearPool({ book: MAINNET, sentinel, genesisPay: pay() }), (e) => e.code === 'genesis_pinned');
});

test('the process settings: mainnet, and its Sentinel node at 127.0.0.1:30303, unless named', async () => {
  const { poolSettings } = await import('../src/main.js');
  assert.equal(typeof poolSettings, 'function');
  assert.deepEqual(poolSettings({}).book, MAINNET);
  assert.deepEqual(poolSettings({ SHEAR_NETWORK: '' }).book, MAINNET);
  assert.deepEqual(poolSettings({}).sentinel, { host: '127.0.0.1', port: 30303 });
  assert.deepEqual(poolSettings({ SHEAR_SENTINEL: '127.0.0.1:2690' }).sentinel, { host: '127.0.0.1', port: 2690 });
  // The developer book needs no node: there is no default to dial.
  assert.equal(poolSettings({ SHEAR_NETWORK: 'shear-regtest-q1' }).sentinel, null);
  assert.equal(poolSettings({ SHEAR_NETWORK: 'shear-regtest-q1' }).book, 'shear-regtest-q1');
});

test('with no network named, the pool process starts on shear-mainnet-q1', async () => {
  const verifyDir = mkdtempSync(join(tmpdir(), 'shear-mainnet-verify-'));
  const up = await mainnetSentinel();
  const statsPort = await freePort();
  const run = spawnPool({ SHEAR_SENTINEL: `127.0.0.1:${up.port}`, SHEAR_STATS: `127.0.0.1:${statsPort}`, SHEAR_VERIFY_DIR: verifyDir }, ['SHEAR_NETWORK', 'SHEAR_GENESIS', 'SHEAR_GENESIS_PAY_FILE']);
  try {
    const heard = await listening(run);
    assert.equal(heard.event, 'listening');
    assert.equal(heard.book, MAINNET);
    assert.equal(heard.stats, statsPort);
    const s = await stats(heard.stats);
    assert.equal(s.book, MAINNET);
    assert.equal(s.height, 0);
  } finally {
    run.child.kill('SIGTERM');
    await run.exited;
    await up.close();
    rmSync(verifyDir, { recursive: true, force: true });
  }
});

test('a mainnet process given a genesis date or a pay file stops with exit 2', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'shear-mainnet-pay-'));
  const file = join(dir, 'pay.txt');
  writeFileSync(file, `${pay()}\n`, { mode: 0o600 });
  try {
    for (const env of [{ SHEAR_GENESIS: '2026-12-22T00:00:00Z' }, { SHEAR_GENESIS_PAY_FILE: file }, { SHEAR_GENESIS: MAINNET_DATE, SHEAR_GENESIS_PAY_FILE: file }]) {
      const run = spawnPool({ SHEAR_NETWORK: MAINNET, SHEAR_SENTINEL: '127.0.0.1:1', ...env });
      assert.equal(await run.exited, 2, JSON.stringify(Object.keys(env)));
      // The refusal is the last line on standard error (the hash module may note its pages first).
      assert.match(run.err(), /(^|\n)genesis_pinned\n$/);
      assert.equal(run.text(), '');
    }
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

// What a page's markup draws or runs: its style sheet, and the names of its attributes, left out
// (the served pages keep style rules for a banner that is on none of them, and an attribute of
// the site's navbar that holds the word).
const drawn = (html) => html.replace(/<style>[\s\S]*?<\/style>/g, ' ').replace(/ data-testnet-pill="1"/g, '');

test('every file the pool serves carries no testnet banner, pill, label or countdown', () => {
  const served = [];
  const walk = (rel) => {
    for (const e of readdirSync(join(repo, rel), { withFileTypes: true })) {
      if (e.isDirectory()) walk(`${rel}/${e.name}`);
      else if (/\.(html|css|js)$/.test(e.name)) served.push(`${rel}/${e.name}`);
    }
  };
  walk('pool/public');
  assert.ok(served.includes('pool/public/shared/shear-chrome.js'));
  for (const rel of served) {
    const page = rel.endsWith('.html');
    const text = page ? drawn(readFileSync(join(repo, rel), 'utf8')) : readFileSync(join(repo, rel), 'utf8');
    assert.doesNotMatch(text, /testnet/i, rel);
    // The one pill is the pages' own, which says Mainnet (above).
    if (!page) assert.doesNotMatch(text, /shear-chrome-pill/, rel);
    assert.doesNotMatch(text, /countdown/i, rel);
  }
});

// The genesis date is a chain parameter (params.js), not a launch date: no README, pack text
// or page prints it, and none carries a countdown.
test('no README, pack text or page prints the genesis date or a countdown', () => {
  for (const rel of ['README.md', 'pool/README.md', 'pool/pack/README.txt', 'pool/pack/DEPENDENCIES.md', 'pool/public/index.html', 'pool/public/explorer.html', 'pool/public/miner.html']) {
    const text = readFileSync(join(repo, rel), 'utf8');
    assert.doesNotMatch(text, /2026-12-21|1797811200000|14:00|countdown/i, rel);
  }
});

test('a stopped mainnet process closes: its counts are written, and the folder it made is gone; its chain is on disk', async () => {
  const { existsSync, mkdirSync, statSync } = await import('node:fs');
  const { STATS_FILE } = await import('../src/shear_stats.js');
  const own = mkdtempSync(join(tmpdir(), 'shear-mainnet-stop-'));
  const temp = join(own, 'tmp');
  const statsDir = join(own, 'stats');
  mkdirSync(temp, { mode: 0o700 });
  mkdirSync(statsDir, { mode: 0o700 });
  const up = await mainnetSentinel();
  const statsPort = await freePort();
  const run = spawnPool({ SHEAR_SENTINEL: `127.0.0.1:${up.port}`, SHEAR_STATS: `127.0.0.1:${statsPort}`, SHEAR_STATS_DIR: statsDir, TMPDIR: temp }, ['SHEAR_NETWORK', 'SHEAR_GENESIS', 'SHEAR_GENESIS_PAY_FILE', 'SHEAR_VERIFY_DIR']);
  try {
    const heard = await listening(run);
    const made = readdirSync(temp).filter((n) => n.startsWith('shear-pool-verify-'));
    assert.equal(made.length, 1, readdirSync(temp).join());
    // The chain the pool's node holds is kept in its work folder, not in its memory.
    assert.ok(statSync(join(temp, made[0], 'chain')).isDirectory(), 'chain folder');
    // A rig logs in once the pool has its Sentinel node (until then it is told pool_syncing).
    let sock = null;
    let said = null;
    for (let tries = 0; tries < 100; tries++) {
      if (sock !== null) sock.destroy();
      sock = net.connect({ host: '127.0.0.1', port: heard.port });
      await new Promise((done, failed) => { sock.once('connect', done); sock.once('error', failed); });
      const line = new Promise((done) => {
        let got = '';
        sock.on('data', (c) => { got += c.toString('utf8'); if (got.includes('\n')) done(got.slice(0, got.indexOf('\n'))); });
      });
      sock.write('{"worker":"rig-stop"}\n');
      said = await line;
      if (JSON.parse(said).reason !== 'pool_syncing') break;
      await new Promise((r) => setTimeout(r, 100));
    }
    assert.equal(JSON.parse(said).ok, true, said);
    // A second stop while it closes does not end it before its counts are written.
    run.child.kill('SIGTERM');
    await new Promise((r) => setTimeout(r, 5));
    run.child.kill('SIGTERM');
    assert.equal(await run.exited, 0);
    const main = readFileSync(new URL('../src/main.js', import.meta.url), 'utf8');
    assert.doesNotMatch(main, /process\.once\('SIG/, 'a stop is listened for for as long as the pool closes');
    sock.destroy();
    assert.deepEqual(readdirSync(temp).filter((n) => n.startsWith('shear-pool-verify-')), []);
    // The rig only logged in: a login alone puts nothing on disk (the counts are written once a
    // share was taken; shear_stats_keep.test.js).
    assert.equal(existsSync(join(statsDir, STATS_FILE)), false);
  } finally {
    run.child.kill('SIGKILL');
    await run.exited;
    await up.close();
    rmSync(own, { recursive: true, force: true });
  }
});

// The shares a pool holds at its stop are kept in its work folder, beside its chain, with no
// folder named for them (pool/src/shear_kept.js; main.js names none). A share costs real work on
// this network, so the place is shown by a file put there that is no list of shares: the pool
// reads it at its start, says so, and removes it.
test('a mainnet pool keeps its held shares in its work folder: a file there is read at its start', async () => {
  const { existsSync } = await import('node:fs');
  const { startShearPool } = await import('../src/shear_boot.js');
  const { KEPT_SHARES_FILE } = await import('../src/shear_kept.js');
  const verifyDir = mkdtempSync(join(tmpdir(), 'shear-mainnet-kept-'));
  writeFileSync(join(verifyDir, KEPT_SHARES_FILE), Buffer.from('no shares'), { mode: 0o600 });
  const up = await mainnetSentinel();
  const log = [];
  let live = null;
  try {
    live = await startShearPool({ book: MAINNET, sentinel: up.sentinel, verifyDir, log: (line) => log.push(line) });
    assert.deepEqual(log.filter((l) => l.event === 'kept_shares_unread'), [{ event: 'kept_shares_unread', reason: 'form' }]);
    assert.equal(existsSync(join(verifyDir, KEPT_SHARES_FILE)), false);
  } finally {
    if (live !== null) await live.close();
    await up.close();
    rmSync(verifyDir, { recursive: true, force: true });
  }
});

test('the pool process does the same in the folder SHEAR_VERIFY_DIR names', async () => {
  const { existsSync } = await import('node:fs');
  const { KEPT_SHARES_FILE } = await import('../src/shear_kept.js');
  const verifyDir = mkdtempSync(join(tmpdir(), 'shear-mainnet-kept-'));
  writeFileSync(join(verifyDir, KEPT_SHARES_FILE), Buffer.from('no shares'), { mode: 0o600 });
  const up = await mainnetSentinel();
  const run = spawnPool({ SHEAR_SENTINEL: `127.0.0.1:${up.port}`, SHEAR_VERIFY_DIR: verifyDir }, ['SHEAR_NETWORK', 'SHEAR_GENESIS', 'SHEAR_GENESIS_PAY_FILE', 'SHEAR_STATS', 'SHEAR_STATS_DIR']);
  try {
    const lines = () => run.text().split('\n').filter((l) => l.trim() !== '').map((l) => JSON.parse(l));
    await until(() => lines().some((l) => l.event === 'listening' || l.port !== undefined));
    assert.deepEqual(lines().filter((l) => l.event === 'kept_shares_unread'), [{ event: 'kept_shares_unread', reason: 'form' }], run.text());
    assert.equal(existsSync(join(verifyDir, KEPT_SHARES_FILE)), false);
  } finally {
    run.child.kill('SIGKILL');
    await run.exited;
    await up.close();
    rmSync(verifyDir, { recursive: true, force: true });
  }
});

test('a supply folder that others can open is refused at start, as the work folder is', async () => {
  const { chmodSync, mkdirSync } = await import('node:fs');
  const verifyDir = mkdtempSync(join(tmpdir(), 'shear-mainnet-supply-'));
  mkdirSync(join(verifyDir, 'supply'));
  chmodSync(join(verifyDir, 'supply'), 0o755);
  const up = await mainnetSentinel();
  // (A pool that starts all the same is closed, so the file ends.)
  let started = null;
  try {
    const { startShearPool } = await import('../src/shear_boot.js');
    await assert.rejects(async () => {
      started = await startShearPool({ book: MAINNET, sentinel: { host: '127.0.0.1', port: up.port }, verifyDir, stats: { host: '127.0.0.1', port: 0 } });
    }, (e) => e.code === 'verify_dir_refused');
  } finally {
    if (started !== null) await started.close();
    await up.close();
    rmSync(verifyDir, { recursive: true, force: true });
  }
});

test('a chain or supply place that is a file or a link, or a work folder that is a link, is refused as a folder others could open', async () => {
  const { mkdirSync, symlinkSync } = await import('node:fs');
  const { startShearPool } = await import('../src/shear_boot.js');
  const up = await mainnetSentinel();
  const made = [];
  const cases = {
    'chain is a file': (d) => writeFileSync(join(d, 'chain'), ''),
    'supply is a file': (d) => writeFileSync(join(d, 'supply'), ''),
    'chain is a link to nowhere': (d) => symlinkSync(join(d, 'not-there'), join(d, 'chain')),
    'supply is a link to a folder': (d) => { mkdirSync(join(d, 'elsewhere'), { mode: 0o700 }); symlinkSync(join(d, 'elsewhere'), join(d, 'supply')); },
  };
  try {
    for (const [what, make] of Object.entries(cases)) {
      const verifyDir = mkdtempSync(join(tmpdir(), 'shear-mainnet-place-'));
      made.push(verifyDir);
      make(verifyDir);
      let started = null;
      await assert.rejects(async () => {
        started = await startShearPool({ book: MAINNET, sentinel: { host: '127.0.0.1', port: up.port }, verifyDir, stats: { host: '127.0.0.1', port: 0 } });
      }, (e) => e.code === 'verify_dir_refused', what);
      if (started !== null) await started.close();
    }
    // The work folder itself named through a link.
    const real = mkdtempSync(join(tmpdir(), 'shear-mainnet-real-'));
    made.push(real);
    const link = join(mkdtempSync(join(tmpdir(), 'shear-mainnet-link-')), 'work');
    made.push(dirname(link));
    symlinkSync(real, link);
    let started = null;
    await assert.rejects(async () => {
      started = await startShearPool({ book: MAINNET, sentinel: { host: '127.0.0.1', port: up.port }, verifyDir: link, stats: { host: '127.0.0.1', port: 0 } });
    }, (e) => e.code === 'verify_dir_refused', 'a work folder named through a link');
    if (started !== null) await started.close();
  } finally {
    await up.close();
    for (const d of made) rmSync(d, { recursive: true, force: true });
  }
});
