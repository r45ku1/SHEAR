// The public testnet pool starts on the genesis it is given, behind the Sentinel node it is
// given, and serves a worker job. A fixture pay code is built here. The operator pay code is
// not read. The Sentinel node is a fixture node of the same genesis on loopback.
import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import { spawn } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { QR_NETWORKS, QR_REGTEST_BOOK, withGenesis } from '../../crypto/qr/params.js';
import { genesisBook, genesisHeader, headerId } from '../../crypto/qr/block.js';
import { encodePayCode } from '../../crypto/qr/pay_code.js';
import { deliveryKeys } from '../../crypto/qr/note_seal.js';
import { walletKeys } from '../../crypto/qr/tx_build.js';
import { testnetSentinel } from './support/testnet_sentinel.mjs';
import { hashBackendName, setHashBackend } from '../../crypto/shear_hash.js';

const here = dirname(fileURLToPath(import.meta.url));
const repo = join(here, '../..');
const DATE = '2026-12-18T00:40:00Z';

function pay() {
  const seed = Buffer.alloc(32, 0x5a);
  const keys = walletKeys(seed);
  const { d, addr } = keys.address(0);
  const to = deliveryKeys(seed, 0);
  return encodePayCode({ addr, d, xPublic: to.xPublic, hqcPublic: to.hqcPublic });
}

function specFor(text) {
  return { ...withGenesis(QR_NETWORKS.testnet, DATE), genesisPay: text };
}

function once(port, line) {
  return new Promise((resolve) => {
    const sock = net.connect({ host: '127.0.0.1', port });
    let buf = '';
    const finish = (out) => {
      sock.removeAllListeners();
      sock.destroy();
      resolve(out);
    };
    sock.setTimeout(8000);
    sock.on('timeout', () => finish({ timeout: true, buf }));
    sock.on('error', (err) => finish({ error: err.code || 'error', buf }));
    sock.on('data', (chunk) => {
      buf += chunk.toString('utf8');
      if (buf.includes('\n')) finish({ buf });
    });
    sock.on('close', () => finish({ closed: true, buf }));
    sock.on('connect', () => sock.write(line));
  });
}

async function until(check, ms = 20000) {
  const end = Date.now() + ms;
  while (!(await check())) {
    assert.ok(Date.now() < end, 'timed out');
    await new Promise((done) => setTimeout(done, 10));
  }
}

function jobLine(buf) {
  const nl = buf.indexOf('\n');
  assert.ok(nl > 0);
  return JSON.parse(buf.slice(0, nl));
}

test('shear-testnet-q1 serves a worker job on the genesis it is given', async () => {
  const text = pay();
  const spec = specFor(text);
  const expectId = headerId(genesisHeader(spec));
  const expectBook = genesisBook(spec);
  const { startShearPool } = await import('../src/shear_boot.js');
  const up = await testnetSentinel(DATE, text);
  const live = await startShearPool({ book: QR_NETWORKS.testnet.name, genesis: DATE, genesisPay: text, sentinel: up.sentinel });
  try {
    await until(() => live.ready());
    assert.equal(live.book, QR_NETWORKS.testnet.name);
    assert.equal(live.node.ledger.book.equals(expectBook), true);
    assert.equal(live.node.ledger.book.equals(QR_REGTEST_BOOK), false);
    assert.equal(live.node.tip.id.equals(expectId), true);
    const got = await once(live.port, '{"worker":"rig-a"}\n');
    assert.equal(got.timeout, undefined);
    const line = jobLine(got.buf);
    assert.equal(line.ok, true);
    assert.equal(line.book, QR_NETWORKS.testnet.name);
    assert.equal(line.job.prev, expectId.toString('hex'));
    assert.equal(line.figures.blockBytesLimit, live.node.ledger.blockBytesLimit());
    assert.equal(line.figures.epochBlocks, live.node.ledger.reserve.epochBlocks);
    assert.equal(line.figures.cutoffBlocks, live.node.ledger.reserve.cutoffBlocks);
  } finally {
    await live.close();
    await up.close();
  }
});

// A header may run 15 seconds ahead of the clock of the node that checks it. A clock that
// stood still at the pool's start would refuse every block made after that.
test('the testnet pool\'s node reads the wall clock', async () => {
  const text = pay();
  const { startShearPool } = await import('../src/shear_boot.js');
  const up = await testnetSentinel(DATE, text);
  const live = await startShearPool({ book: QR_NETWORKS.testnet.name, genesis: DATE, genesisPay: text, sentinel: up.sentinel });
  try {
    const first = live.node.now();
    assert.equal(typeof first, 'bigint');
    await new Promise((done) => setTimeout(done, 40));
    const later = live.node.now();
    assert.ok(later > first, 'the clock moved');
    assert.ok(later - BigInt(Date.now()) < 1000n && BigInt(Date.now()) - later < 1000n, 'it is the wall clock');
  } finally {
    await live.close();
    await up.close();
  }
});

// Every block and share the pool's node follows is checked with ShearHash. On the
// interpreter one check takes seconds and the pool falls behind its node; the Sentinel node
// checks on the light JIT backend, and so does the pool.
test('the testnet pool checks ShearHash on the light JIT backend', async () => {
  const text = pay();
  const { startShearPool } = await import('../src/shear_boot.js');
  setHashBackend('interpreter');
  assert.equal(hashBackendName(), 'interpreter');
  const up = await testnetSentinel(DATE, text);
  const live = await startShearPool({ book: QR_NETWORKS.testnet.name, genesis: DATE, genesisPay: text, sentinel: up.sentinel });
  try {
    assert.equal(hashBackendName(), 'jit');
  } finally {
    await live.close();
    await up.close();
  }
});

// A pool on a public book stands in front of a validating node: with none named it would
// serve jobs on its own genesis for ever, so it does not start.
test('shear-testnet-q1 without a Sentinel node stays unready', async () => {
  const { startShearPool } = await import('../src/shear_boot.js');
  await assert.rejects(
    () => startShearPool({ book: QR_NETWORKS.testnet.name, genesis: DATE, genesisPay: pay() }),
    (e) => e.code === 'book_unready',
  );
});

test('shear-testnet-q1 without a genesis, and mainnet, stay unready', async () => {
  const { startShearPool } = await import('../src/shear_boot.js');
  const sentinel = { host: '127.0.0.1', port: 1 };
  await assert.rejects(() => startShearPool({ book: QR_NETWORKS.testnet.name, sentinel }), (e) => e.code === 'book_unready');
  await assert.rejects(
    () => startShearPool({ book: QR_NETWORKS.mainnet.name, genesis: DATE, genesisPay: pay(), sentinel }),
    (e) => e.code === 'book_unready',
  );
});

function spawnPool(env) {
  const child = spawn(process.execPath, ['pool/src/main.js'], {
    cwd: repo,
    env: {
      ...process.env,
      SHEAR_FEE_BPS: '',
      SHEAR_FEE_DIR: '',
      SHEAR_FEE_TAG: '',
      SHEAR_STRATUM: '0',
      ...env,
    },
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  let out = '';
  let err = '';
  child.stdout.on('data', (c) => { out += c.toString('utf8'); });
  child.stderr.on('data', (c) => { err += c.toString('utf8'); });
  return { child, text: () => out, err: () => err };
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

test('the pool process serves a worker job for the pay file it is given', async () => {
  const text = pay();
  const spec = specFor(text);
  const expectId = headerId(genesisHeader(spec));
  const dir = mkdtempSync(join(tmpdir(), 'shear-testnet-boot-'));
  const file = join(dir, 'pay.txt');
  writeFileSync(file, `${text}\n`, { mode: 0o600 });
  const up = await testnetSentinel(DATE, text);
  const run = spawnPool({
    SHEAR_NETWORK: QR_NETWORKS.testnet.name,
    SHEAR_GENESIS: DATE,
    SHEAR_GENESIS_PAY_FILE: file,
    SHEAR_SENTINEL: `127.0.0.1:${up.port}`,
  });
  try {
    const heard = await listening(run);
    assert.equal(heard.event, 'listening');
    assert.equal(heard.book, QR_NETWORKS.testnet.name);
    // The pool gives work once it has its node: a login before that is told pool_syncing.
    let line;
    await until(async () => {
      const got = await once(heard.port, '{"worker":"rig-a"}\n');
      assert.equal(got.timeout, undefined);
      line = jobLine(got.buf);
      return line.ok === true || line.reason !== 'pool_syncing';
    });
    assert.equal(line.ok, true);
    assert.equal(line.book, QR_NETWORKS.testnet.name);
    assert.equal(line.job.prev, expectId.toString('hex'));
    assert.equal(typeof line.figures.blockBytesLimit, 'number');
    assert.ok(line.figures.blockBytesLimit > 0);
  } finally {
    run.child.kill('SIGTERM');
    await up.close();
    rmSync(dir, { recursive: true, force: true });
  }
});
