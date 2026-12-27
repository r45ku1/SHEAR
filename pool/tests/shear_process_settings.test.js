// The pool process's settings (main.js). A book that is refused, or a genesis date or pay-code
// file given to any book, is refused before any other setting is read. Every setting the
// pool's owner must fix exits 2 with its own reason (the unit does not start it again for
// ever, deploy/shear-pool.service RestartPreventExitStatus=2); what may pass by itself, as a
// port another process holds, exits 1. SHEAR_STRATUM is a port in plain digits.
import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, mkdirSync, readdirSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const MAIN = join(here, '..', 'src', 'main.js');

// The process with these settings only (a Sentinel node that answers nothing unless one is
// given), and its exit and the reason it gave.
function run(env) {
  const out = spawnSync(process.execPath, [MAIN], {
    env: { PATH: process.env.PATH, TMPDIR: tmpdir(), SHEAR_VERIFY_DIR: process.env.SHEAR_VERIFY_DIR || '', SHEAR_SENTINEL: '127.0.0.1:1', SHEAR_STRATUM: '0', ...env },
    encoding: 'utf8',
    timeout: 60_000,
  });
  return { status: out.status, reason: String(out.stderr || '').trim().split('\n').pop(), stdout: out.stdout };
}

test('a genesis date, or a book that is refused, is refused before any other setting', () => {
  assert.deepEqual(run({ SHEAR_GENESIS: '2027-01-01T00:00:00Z', SHEAR_SENTINEL: 'no-port' }), { status: 2, reason: 'genesis_pinned', stdout: '' });
  assert.deepEqual(run({ SHEAR_GENESIS_PAY_FILE: 'x', SHEAR_FEE_BPS: '75' }), { status: 2, reason: 'genesis_pinned', stdout: '' });
  assert.deepEqual(run({ SHEAR_NETWORK: 'shear-other-q1', SHEAR_FEE_BPS: '75' }), { status: 2, reason: 'book_refused', stdout: '' });
});

// SHEAR_REGTEST_GENESIS is the developer book's (a developer chain behind a Sentinel node). A
// mainnet pool with it set stops with its reason before it opens anything: no chain, no other
// book's, and no file in its work folder.
test('a mainnet pool with SHEAR_REGTEST_GENESIS set stops with book_unready and opens no chain', () => {
  const work = mkdtempSync(join(tmpdir(), 'pool-regtest-genesis-'));
  try {
    for (const env of [{}, { SHEAR_NETWORK: 'shear-mainnet-q1' }]) {
      assert.deepEqual(run({ ...env, SHEAR_REGTEST_GENESIS: '2026-12-20T00:00:00Z', SHEAR_VERIFY_DIR: work }), { status: 2, reason: 'book_unready', stdout: '' });
      assert.deepEqual(readdirSync(work), [], 'nothing was made in the work folder');
    }
    // The developer book with it and no Sentinel node named, or with a time that is none.
    assert.deepEqual(run({ SHEAR_NETWORK: 'shear-regtest-q1', SHEAR_SENTINEL: '', SHEAR_REGTEST_GENESIS: '2026-12-20T00:00:00Z', SHEAR_VERIFY_DIR: work }), { status: 2, reason: 'book_unready', stdout: '' });
    assert.deepEqual(run({ SHEAR_NETWORK: 'shear-regtest-q1', SHEAR_REGTEST_GENESIS: 'tomorrow', SHEAR_VERIFY_DIR: work }), { status: 2, reason: 'book_unready', stdout: '' });
    assert.deepEqual(readdirSync(work), []);
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});

test('every setting the owner must fix exits 2 with its own reason', () => {
  const cases = [
    [{ SHEAR_FEE_BPS: '75' }, 'fee_unopened'],
    [{ SHEAR_SENTINEL: 'no-port' }, 'sentinel_refused'],
    [{ SHEAR_SEEDS: 'no-port' }, 'seeds_refused'],
    [{ SHEAR_STATS: '192.0.2.1:8088' }, 'stats_refused'],
    [{ SHEAR_POOL_HOST: 'Not A Host' }, 'pool_host_refused'],
    [{ SHEAR_STRATUM: 'abc' }, 'stratum_refused'],
    [{ SHEAR_STRATUM: '65536' }, 'stratum_refused'],
    [{ SHEAR_STRATUM_PROXY: 'v3' }, 'stratum_proxy_refused'],
    [{ SHEAR_STRATUM_PROXY: 'V1' }, 'stratum_proxy_refused'],
  ];
  for (const [env, reason] of cases) {
    const got = run(env);
    assert.deepEqual({ status: got.status, reason: got.reason }, { status: 2, reason }, JSON.stringify(env));
  }
});

test('SHEAR_STRATUM is a port in plain digits, or none', async () => {
  const { stratumPort } = await import('../src/main.js');
  assert.equal(typeof stratumPort, 'function', 'stratumPort');
  assert.equal(stratumPort(''), 0);
  assert.equal(stratumPort('0'), 0);
  assert.equal(stratumPort('3333'), 3333);
  assert.equal(stratumPort('65535'), 65535);
  for (const raw of ['0x0D05', ' 3333', '3333 ', '1e3', '03333', '65536', '-1', 'abc', '33.3']) {
    assert.throws(() => stratumPort(raw), (err) => err.code === 'stratum_refused', raw);
  }
});

test('a verifier work folder that others can open is refused with its reason, exit 2', () => {
  const base = mkdtempSync(join(tmpdir(), 'shear-settings-'));
  try {
    const open = join(base, 'open');
    mkdirSync(open, { mode: 0o755 });
    const got = run({ SHEAR_VERIFY_DIR: open });
    assert.deepEqual({ status: got.status, reason: got.reason }, { status: 2, reason: 'verify_dir_refused' });
  } finally {
    rmSync(base, { recursive: true, force: true });
  }
});

test('the exit of each refusal: 2 for what the owner must fix, 1 for what may pass by itself', async () => {
  const { exitCodeOf } = await import('../src/main.js');
  assert.equal(typeof exitCodeOf, 'function', 'exitCodeOf');
  for (const code of ['book_refused', 'book_unready', 'genesis_pinned', 'fee_unopened', 'fee_refused', 'fee_folder', 'stats_folder', 'sentinel_refused', 'seeds_refused', 'stats_refused', 'pool_host_refused', 'stratum_refused', 'stratum_proxy_refused', 'verifier_missing', 'verify_dir_refused', 'natives_missing']) {
    assert.equal(exitCodeOf(code), 2, code);
  }
  for (const code of ['EADDRINUSE', 'boot_error', undefined]) assert.equal(exitCodeOf(code), 1, String(code));
});

test('a stratum port that is in use is refused, and what the pool had opened is closed', { timeout: 30_000 }, async () => {
  const net = await import('node:net');
  const held = net.createServer();
  await new Promise((r) => held.listen(0, '127.0.0.1', r));
  const { startShearPool } = await import('../src/shear_boot.js');
  try {
    await assert.rejects(startShearPool({ book: 'shear-regtest-q1', port: held.address().port }), (err) => err.code === 'EADDRINUSE');
  } finally {
    await new Promise((r) => held.close(r));
  }
});

test('a pool given no work folder for its verifier removes the one it made when it closes', { timeout: 120_000 }, async () => {
  const { startShearPool } = await import('../src/shear_boot.js');
  const made = () => readdirSync(tmpdir()).filter((n) => n.startsWith('shear-pool-verify-'));
  const before = made();
  const saved = process.env.SHEAR_VERIFY_DIR;
  delete process.env.SHEAR_VERIFY_DIR;
  let live = null;
  try {
    live = await startShearPool({ book: 'shear-mainnet-q1', sentinel: { host: '127.0.0.1', port: 1 } });
    assert.equal(made().length, before.length + 1, 'the pool made its folder');
  } finally {
    if (saved !== undefined) process.env.SHEAR_VERIFY_DIR = saved;
    if (live !== null) await live.close();
  }
  assert.deepEqual(made(), before);
});

test('SHEAR_STRATUM_PROXY is v1 or v2, for a port behind the TLS front, or unset (Owner card R4-1)', async () => {
  const { stratumProxy } = await import('../src/main.js');
  assert.equal(typeof stratumProxy, 'function', 'stratumProxy');
  assert.equal(stratumProxy(''), false);
  assert.equal(stratumProxy(undefined), false);
  assert.equal(stratumProxy('v1'), 'v1');
  assert.equal(stratumProxy('v2'), 'v2');
  for (const raw of ['v3', 'V1', 'V2', ' v2', 'v1 ', 'on', '1', 'true']) assert.throws(() => stratumProxy(raw), (err) => err.code === 'stratum_proxy_refused', raw);
});

test('a mainnet pool whose hash or key exchange library does not load stops with natives_missing, exit 2', async () => {
  const { openMainnet } = await import('../src/shear_boot.js');
  const { exitCodeOf } = await import('../src/main.js');
  const dir = mkdtempSync(join(tmpdir(), 'shear-settings-'));
  try {
    let err = null;
    try {
      openMainnet(dir, { hqc: () => false });
    } catch (e) {
      err = e;
    }
    assert.equal(err?.code, 'natives_missing');
    assert.match(String(err.detail), /HQC library/);
    assert.equal(exitCodeOf('natives_missing'), 2);
    // The hash library too; and on this machine, where both load, the pool's own look finds
    // nothing missing (a start with neither named is every other mainnet test).
    assert.throws(() => openMainnet(dir, { hashKind: () => 'interpreter' }), (e) => e.code === 'natives_missing' && /ShearHash library/.test(e.detail));
    const { poolNativesMissing } = await import('../src/shear_boot.js');
    assert.equal(poolNativesMissing(), null);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
