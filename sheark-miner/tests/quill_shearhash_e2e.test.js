// ShearK-Miner and a Shear Sentinel node as programs, with ShearHash-v3: a developer chain
// (shear-regtest-q1) node started from its command with its miner port on this machine, and
// the shear-k command mining on it. Nothing here is a stand-in: the proof verifier is the built
// binary, the node checks every share with ShearHash, and the miner hashes with the ShearHash
// library's own threads.
// What is proved: the miner's shares and blocks are taken by the node, the chain grows by the
// miner's blocks alone, every share's secret is in the miner's shares file under its claim key
// before the node has it, and both programs stop when asked, with 0.
//
// A mining test: it runs in a heavy slot only. Needs the built natives and a work folder:
//   QUILL_BINIUS_BIN=<shear-qr-binius-spend> QUILL_WORK_DIR=<folder> node --test quill_shearhash_e2e.test.js
// Both are required: a run without them fails, it does not skip.
import test from 'node:test';
import assert from 'node:assert/strict';
import { fork } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { randomBytes } from 'node:crypto';
import { claimKeyTag, shareCommit } from '../../crypto/qr/dins.js';
import { encodeClaimTag } from '../../crypto/qr/claim_tag_text.js';

const HERE = dirname(fileURLToPath(import.meta.url));
const SENTINEL = join(HERE, '..', '..', 'sentinel', 'bin', 'shear-sentinel.js');
const SHEARK = join(HERE, '..', 'quill', 'main.js');
const BIN = process.env.QUILL_BINIUS_BIN;
const WORK = process.env.QUILL_WORK_DIR;
const WAIT_MS = 20 * 60_000;

const live = new Set();
// tellsUp: the program sends an 'up' message on its process channel (the node does; shear-k
// does not, and is watched by its lines).
function start(cmd, args, { tellsUp = true } = {}) {
  const child = fork(cmd, args, { stdio: ['ignore', 'pipe', 'pipe', 'ipc'] });
  live.add(child);
  const out = [];
  child.stdout.on('data', (d) => out.push(String(d)));
  child.stderr.on('data', (d) => out.push(String(d)));
  const gone = new Promise((done) => child.once('exit', (code, signal) => { live.delete(child); done({ code, signal }); }));
  const up = tellsUp ? new Promise((done, failed) => {
    child.once('message', (m) => (m?.type === 'up' ? done(m) : failed(new Error(`first message: ${JSON.stringify(m)}`))));
    gone.then((r) => failed(new Error(`ended before it was up: ${JSON.stringify(r)} ${out.join('')}`)));
  }) : null;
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

async function until(what, check) {
  const end = Date.now() + WAIT_MS;
  for (;;) {
    const r = await check();
    if (r) return r;
    assert.ok(Date.now() < end, `timed out waiting for ${what}`);
    await new Promise((done) => setTimeout(done, 1000));
  }
}

let root = null;
test.after(() => {
  for (const child of [...live]) child.kill('SIGKILL');
  if (root) rmSync(root, { recursive: true, force: true });
});

test('shear-k mines a developer chain on a Sentinel node with ShearHash, and every secret is kept', async () => {
  assert.ok(BIN && WORK, 'QUILL_BINIUS_BIN and QUILL_WORK_DIR must be set');
  mkdirSync(WORK, { recursive: true, mode: 0o700 });
  root = mkdtempSync(join(WORK, '.sheark-e2e-'));
  // A chain that began four hours ago: its target is at the lowest by the first block.
  const genesis = `${new Date(Date.now() - 4 * 3600_000).toISOString().slice(0, 19)}Z`;
  const tagBytes = claimKeyTag(randomBytes(48));
  const tag = encodeClaimTag(tagBytes);
  const node = start(SENTINEL, ['--network', 'regtest', '--regtest-genesis', genesis, '--verifier', BIN, '--datadir', join(root, 'node'), '--listen', '127.0.0.1:0', '--no-wallet-service', '--miner-listen', '127.0.0.1:0']);
  const up = await node.up;
  assert.equal(up.height, 0);
  assert.ok(up.minerPort > 0 && up.minerPort !== up.port);
  const shares = join(root, 'miner', 'shares.jsonl');
  // shear-k has no process channel of its own: it is watched by its lines.
  const miner = start(SHEARK, ['--network', 'regtest', '--node', `127.0.0.1:${up.minerPort}`, '--claim-key', tag, '--worker', 'e2e-rig', '--shares', shares], { tellsUp: false });
  const blocks = () => miner.out.join('').split('\n').filter((l) => / block \d+$/.test(l)).length;
  const reached = await until('three blocks from shear-k on the node', async () => {
    const s = await node.status();
    return s.height >= 3 && blocks() >= 3 ? s : null;
  });
  assert.equal(reached.halted, null);
  assert.equal(reached.mined, null, 'the node was not asked to mine: every block is shear-k\'s');
  assert.deepEqual(await miner.stop(), { code: 0, signal: null }, miner.out.join(''));
  const text = miner.out.join('');
  assert.doesNotMatch(text, /share refused|mining stopped/);
  // Every share and block shear-k sent has its secret in the shares file, under the claim key.
  const lines = readFileSync(shares, 'utf8').trimEnd().split('\n').map((l) => JSON.parse(l));
  const sent = text.split('\n').filter((l) => / (block \d+|share at height \d+, tier \d+)$/.test(l)).length;
  assert.ok(lines.length >= sent && sent >= 3, `${lines.length} kept, ${sent} sent`);
  for (const l of lines) assert.equal(shareCommit(tagBytes, Buffer.from(l.s, 'hex')).toString('hex'), l.commitment);
  assert.equal(new Set(lines.map((l) => l.commitment)).size, lines.length, 'one secret, one share');
  assert.deepEqual(await node.stop(), { code: 0, signal: null });
  assert.equal(live.size, 0, 'no process is left');
});
