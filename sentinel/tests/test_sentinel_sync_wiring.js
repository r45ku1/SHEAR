// Shear Sentinel: how the node is given what checks a sync off its own thread
// (crypto/qr/binius.js `ahead`), on how many threads, and that it is ended with the node. With
// any of it left out a node still syncs, slowly, so no other test would fail: the source is read
// as text here.
//
// The last test needs the built natives, the proof verifier (QUILL_BINIUS_BIN) and a work folder
// (QUILL_WORK_DIR), as test_sentinel_status.js. A run without them fails; it does not skip.
import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

import { sentinelConfig } from '../src/config.js';
import { startSentinel } from '../src/sentinel.js';

const HERE = dirname(fileURLToPath(import.meta.url));
const CMD = join(HERE, '..', 'bin', 'shear-sentinel.js');
const BIN = process.env.QUILL_BINIUS_BIN;
const WORK = process.env.QUILL_WORK_DIR;
// The source without its comment lines: a line that was commented out is not there.
const SOURCE = readFileSync(join(HERE, '..', 'src', 'sentinel.js'), 'utf8').split('\n').filter((l) => !/^\s*\/\//.test(l)).join('\n');
const between = (text, from, to) => {
  const a = text.indexOf(from);
  assert.ok(a >= 0, `sentinel.js has "${from}"`);
  const b = text.indexOf(to, a);
  assert.ok(b > a, `sentinel.js has "${to}" after "${from}"`);
  return text.slice(a, b);
};

test('the node is given the verifier that checks proofs ahead, and its number of threads', () => {
  const made = between(SOURCE, 'new QNode({', '});');
  assert.match(made, /^\s*proofsAhead: verifier\.ahead,$/m);
  assert.match(made, /^\s*aheadThreads: verifier\.threads,$/m);
});

test('the node is given the verifier that checks what a wallet hands in off its thread', () => {
  assert.match(between(SOURCE, 'new QNode({', '});'), /^\s*proofLater: verifier\.later,$/m);
});

test('the verifier is given the threads the operator named', () => {
  const calls = SOURCE.split('\n').filter((l) => l.includes('biniusVerifiers('));
  assert.equal(calls.length, 1);
  assert.match(calls[0], /const verifier = biniusVerifiers\(\{.*\bthreads: config\.syncThreads\b.*\}\);$/);
});

test('a node that stops gives up its checks of proofs: after its peers are closed, before its chain is', () => {
  const stop = between(SOURCE, 'async stop() {', "log('node stopped')");
  const at = ['await peers.close();', 'verifier.close();', 'node.close();'].map((call) => {
    assert.equal(stop.split(call).length, 2, `stop() has "${call}" once`);
    return stop.indexOf(call);
  });
  assert.deepEqual(at, [...at].sort((a, b) => a - b), 'peers, then the verifier, then the node');
});

test('--print-config of the command shows the threads of a sync', () => {
  const shown = spawnSync(process.execPath, [CMD, '--print-config', '--sync-threads', '2'], { encoding: 'utf8', timeout: 120_000 });
  assert.equal(shown.status, 0, shown.stderr);
  assert.equal(JSON.parse(shown.stdout).syncThreads, 2);
});

test('a node started with --sync-threads 2 and --places 30 comes up with those settings, and stops', async () => {
  assert.ok(BIN && WORK, 'QUILL_BINIUS_BIN and QUILL_WORK_DIR must be set');
  mkdirSync(WORK, { recursive: true, mode: 0o700 });
  const dir = mkdtempSync(join(WORK, 'sentinel-sync-wiring-'));
  try {
    const config = sentinelConfig([
      '--network', 'regtest', '--regtest-genesis', '2026-12-20T00:00:00Z', '--verifier', BIN, '--datadir', dir,
      '--listen', '127.0.0.1:0', '--no-wallet-service', '--no-miner-service', '--sync-threads', '2', '--places', '30',
    ], { env: {} });
    const lines = [];
    const running = await startSentinel(config, { log: (l) => lines.push(l) });
    try {
      assert.equal(running.config.syncThreads, 2);
      assert.equal(running.node.height, 0);
      // The places the operator set are the peer layer's: 30 for nodes that come, 8 for its dials.
      assert.deepEqual([running.peers.limits.maxPeers, running.peers.limits.outboundReserve, running.peers.limits.joinBytes > 128 * 1024 * 1024], [38, 8, true]);
    } finally {
      await running.stop();
    }
    assert.equal(lines.at(-1), 'node stopped');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('the first thing a start does is remove the verifier\'s files a killed run left behind, also where the start is then refused', async () => {
  if (WORK) mkdirSync(WORK, { recursive: true, mode: 0o700 });
  const dir = mkdtempSync(join(WORK ?? HERE, '.sentinel-sweep-'));
  try {
    const config = sentinelConfig(['--network', 'regtest', '--regtest-genesis', '2026-12-20T00:00:00Z', '--datadir', dir], { env: {} });
    const folder = join(config.chainDir, 'verify');
    mkdirSync(folder, { recursive: true, mode: 0o700 });
    // (Of a process that had this one's number.)
    for (const end of ['json', 'proof']) writeFileSync(join(folder, `verify-${process.pid}-${'ab'.repeat(8)}.${end}`), 'x');
    writeFileSync(join(folder, 'other.txt'), 'x');
    // (No verifier program is found.)
    await assert.rejects(startSentinel(config, { exists: () => false }));
    assert.deepEqual(readdirSync(folder), ['other.txt']);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
