// The books this pool starts on: shear-mainnet-q1 and the developer book, and no other. The
// public test book is not one of them (Owner GO C-1236: this repo is the mainnet pool), so no
// book takes a genesis date or a pay-code file: mainnet's genesis is pinned, and the
// developer book makes its own.
import test from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { readdirSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { QR_NETWORKS, QR_REGTEST_NAME } from '../../crypto/qr/params.js';

const repo = join(dirname(fileURLToPath(import.meta.url)), '../..');
const read = (rel) => readFileSync(join(repo, rel), 'utf8');
const TESTNET = QR_NETWORKS.testnet.name;
// A port nothing listens on: no test here dials a live node.
const NOWHERE = { host: '127.0.0.1', port: 1 };

// startShearPool(opts) must refuse with `code`; a pool it starts after all is closed again.
async function refused(opts, code) {
  const { startShearPool } = await import('../src/shear_boot.js');
  let live = null;
  try {
    live = await startShearPool(opts);
  } catch (e) {
    assert.equal(e.code, code, JSON.stringify(opts));
    return;
  }
  await live.close();
  assert.fail(`started: ${JSON.stringify(opts)}`);
}

function run(env) {
  const clean = { ...process.env };
  for (const k of ['SHEAR_NETWORK', 'SHEAR_GENESIS', 'SHEAR_GENESIS_PAY_FILE', 'SHEAR_STATS', 'SHEAR_SEEDS']) delete clean[k];
  const child = spawn(process.execPath, ['pool/src/main.js'], { cwd: repo, env: { ...clean, SHEAR_STRATUM: '0', SHEAR_SENTINEL: '127.0.0.1:1', ...env }, stdio: ['ignore', 'pipe', 'pipe'] });
  let err = '';
  child.stderr.on('data', (c) => { err += c.toString('utf8'); });
  child.stdout.resume();
  return new Promise((resolve) => child.on('exit', (code) => resolve({ code, err })));
}

test('the pool takes the mainnet book and the developer book, and refuses the test book', async () => {
  const { SHEAR_LOCK_BOOKS, poolBookVerdict } = await import('../src/shear_book.js');
  assert.deepEqual([...SHEAR_LOCK_BOOKS], [QR_NETWORKS.mainnet.name, QR_REGTEST_NAME]);
  assert.deepEqual(poolBookVerdict(TESTNET), { ok: false, reason: 'book_refused' });
  await refused({ book: TESTNET, sentinel: NOWHERE, genesis: '2026-01-01T00:00:00Z', genesisPay: 'x' }, 'book_refused');
  await refused({ book: TESTNET, sentinel: NOWHERE }, 'book_refused');
  const r = await run({ SHEAR_NETWORK: TESTNET });
  assert.equal(r.code, 2);
  assert.match(r.err, /(^|\n)book_refused\n$/);
});

test('no book takes a genesis date or a pay-code file', async () => {
  await refused({ book: QR_REGTEST_NAME, genesis: '2026-01-01T00:00:00Z' }, 'genesis_pinned');
  await refused({ book: QR_REGTEST_NAME, genesisPay: 'x' }, 'genesis_pinned');
  for (const env of [{ SHEAR_GENESIS: '2026-01-01T00:00:00Z' }, { SHEAR_GENESIS_PAY_FILE: join(repo, 'no-such-pay-file') }]) {
    const r = await run({ SHEAR_NETWORK: QR_REGTEST_NAME, ...env });
    assert.equal(r.code, 2, JSON.stringify(env));
    assert.match(r.err, /(^|\n)genesis_pinned\n$/, JSON.stringify(env));
  }
});

test('the pool\'s code, docs and templates carry no test book', () => {
  const files = [];
  // (The tree holds the whole of the node's release beside the pool: of its deploy folder the
  // pool's own files are read, and of the READMEs the pool's.)
  const poolsOwn = (dir, name) => dir !== 'deploy' || /pool|shear-stats-cache/.test(name);
  for (const dir of ['pool/src', 'pool/deploy', 'deploy', 'pool/pack']) {
    for (const name of readdirSync(join(repo, dir))) if (/\.(m?js|md|txt|conf|service|sh|py)$/.test(name) && poolsOwn(dir, name)) files.push(`${dir}/${name}`);
  }
  assert.ok(files.includes('deploy/shear-pool.service') && files.includes('deploy/nginx-pool.shear.digital.conf'));
  files.push('pool/README.md');
  for (const rel of files) assert.doesNotMatch(read(rel), /testnet|openTestnet|RESERVE_TESTNET/i, rel);
  // The supply replay's thread builds the mainnet or the developer network, and nothing else.
  const worker = read('pool/src/shear_supply_worker.js');
  assert.match(worker, /throw new Error\('supply_spec'\)/);
});
