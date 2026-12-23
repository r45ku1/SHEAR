// Shear Sentinel without its seed: node processes of a developer chain (shear-regtest-q1)
// on this machine, started from the command as an operator starts them. Nothing here is a
// stand-in: the proof verifier is the built binary and the proof of work is ShearHash.
// What is proved:
//   - two nodes that were given only a seed find each other through it (peer exchange), and
//     each saves the other in its own folder (peers.json) as a node it has seen for itself;
//   - the seed is shut down for good, and the two stay peers: blocks mined on one still reach
//     the other;
//   - a node stopped and started again, with the dead seed as its only setting, finds the
//     network from its saved peers and syncs to the tip;
//   - a new node given any node of the mesh as its seed (not the first seed) finds the rest;
//   - a node that is a peer of one node only, neither the seed nor the miner, is sent the
//     miner's new blocks by that node;
//   - and no process is left.
//
// Needs the built natives and a work folder (never a system temp folder):
//   QUILL_BINIUS_BIN=<shear-qr-binius-spend> QUILL_WORK_DIR=<folder> node --test test_sentinel_mesh.js
// Both are required: a run without them fails, it does not skip.
import test from 'node:test';
import assert from 'node:assert/strict';
import { fork } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

import { claimKeySecret, claimKeyTag } from '../../crypto/qr/dins.js';
import { encodeClaimTag } from '../../crypto/qr/claim_tag_text.js';
import { walletKeys } from '../../crypto/qr/tx_build.js';

const HERE = dirname(fileURLToPath(import.meta.url));
const CMD = join(HERE, '..', 'bin', 'shear-sentinel.js');
const BIN = process.env.QUILL_BINIUS_BIN;
const WORK = process.env.QUILL_WORK_DIR;
const WAIT_MS = 20 * 60_000;

const live = new Set();
function start(args) {
  const child = fork(CMD, args, { stdio: ['ignore', 'pipe', 'pipe', 'ipc'] });
  live.add(child);
  const out = [];
  child.stdout.on('data', (d) => out.push(String(d)));
  child.stderr.on('data', (d) => out.push(String(d)));
  const gone = new Promise((done) => child.once('exit', (code, signal) => { live.delete(child); done({ code, signal }); }));
  const up = new Promise((done, failed) => {
    child.once('message', (m) => (m?.type === 'up' ? done(m) : failed(new Error(`first message: ${JSON.stringify(m)}`))));
    gone.then((r) => failed(new Error(`ended before it was up: ${JSON.stringify(r)} ${out.join('')}`)));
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
  const stop = async () => {
    child.kill('SIGTERM');
    return gone;
  };
  return { child, up, gone, status, stop, out };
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

// The peers a node saved, from its folder: [{ host, port, tried }]; none before it has saved.
function savedPeers(dir) {
  const file = join(dir, 'shear-regtest-q1', 'peers.json');
  if (!existsSync(file)) return [];
  try {
    return JSON.parse(readFileSync(file, 'utf8')).peers;
  } catch {
    // (Read between the write and the rename of a save: the next look has it.)
    return [];
  }
}
const triedAt = (dir, port) => savedPeers(dir).some((p) => p.host === '127.0.0.1' && p.port === port && p.tried === true);

let root = null;
test.after(async () => {
  for (const child of [...live]) child.kill('SIGKILL');
  if (root) rmSync(root, { recursive: true, force: true });
});

test('a mesh outlives its seed: peers found through it are saved, stay synced when it is gone, and are found again after a restart', async () => {
  assert.ok(BIN && WORK, 'QUILL_BINIUS_BIN and QUILL_WORK_DIR must be set');
  mkdirSync(WORK, { recursive: true, mode: 0o700 });
  root = mkdtempSync(join(WORK, '.sentinel-mesh-'));
  // A chain that began four hours ago: its target is at the lowest by the first block.
  const genesis = `${new Date(Date.now() - 4 * 3600_000).toISOString().slice(0, 19)}Z`;
  const tag = encodeClaimTag(claimKeyTag(claimKeySecret(walletKeys().sk, 0)));
  const common = ['--network', 'regtest', '--regtest-genesis', genesis, '--verifier', BIN, '--listen', '127.0.0.1:0', '--wallet-listen', '127.0.0.1:0', '--miner-listen', '127.0.0.1:0'];
  const dir = (name) => join(root, name);

  // The seed: a node that mines nothing and is given no one.
  const a = start([...common, '--datadir', dir('a')]);
  const upA = await a.up;
  const seed = ['--seed', `127.0.0.1:${upA.port}`];
  // Two nodes that are given the seed and nothing else. The first mines.
  const b = start([...common, '--datadir', dir('b'), ...seed, '--solo', '--claim-key', tag]);
  const upB = await b.up;
  // The seed looks at the address the first node told it, and keeps it as seen for itself.
  await until('the seed to have seen the first node for itself', () => triedAt(dir('a'), upB.port));
  const c = start([...common, '--datadir', dir('c'), ...seed]);
  const upC = await c.up;

  // Told of the first node by the seed, the second dials it: they are peers of each other,
  // and each has the other in its own saved peers, as a node it has seen for itself.
  await until('the second node to find the first through the seed', async () => (await c.status()).peers >= 2 && triedAt(dir('c'), upB.port));
  await until('the first node to have seen the second for itself', () => triedAt(dir('b'), upC.port));
  const before = await until('all three at one tip past block 2', async () => {
    const [sa, sb, sc] = [await a.status(), await b.status(), await c.status()];
    return sb.height >= 2 && sa.tip === sb.tip && sc.tip === sb.tip ? sb : null;
  });

  // The seed is shut down, for good.
  assert.deepEqual(await a.stop(), { code: 0, signal: null });
  // The mesh goes on: what the first node mines still reaches the second.
  const after = await until('the two to be at one tip two blocks past the seed\'s end', async () => {
    const [sb, sc] = [await b.status(), await c.status()];
    return sb.height >= before.height + 2 && sc.tip === sb.tip ? { sb, sc } : null;
  });
  assert.equal(after.sc.halted, null);
  assert.ok(after.sc.peers >= 1 && after.sb.peers >= 1);

  // The second node is stopped; the chain moves on without it; it is started again with the
  // dead seed as its only setting. It finds the network from the peers it saved.
  assert.deepEqual(await c.stop(), { code: 0, signal: null });
  assert.ok(triedAt(dir('c'), upB.port), 'the saved peers are in its folder when it stops');
  const moved = await until('the chain to move on', async () => {
    const sb = await b.status();
    return sb.height >= after.sb.height + 1 ? sb : null;
  });
  const c2 = start([...common, '--datadir', dir('c'), ...seed]);
  const upC2 = await c2.up;
  assert.match(c2.out.join(''), /, [1-9]\d* saved peers\n/);
  await until('the restarted node to sync from its saved peers', async () => {
    const [sb, sc] = [await b.status(), await c2.status()];
    return sc.height >= moved.height && sc.tip === sb.tip && sc.peers >= 1;
  });

  // A new node, given the restarted node as its seed (any node will do), finds the miner too.
  const d = start([...common, '--datadir', dir('d'), '--seed', `127.0.0.1:${upC2.port}`]);
  await d.up;
  await until('a new node to find the rest through any node of the mesh', async () => {
    const [sb, sd] = [await b.status(), await d.status()];
    return sd.peers >= 2 && sd.tip === sb.tip && triedAt(dir('d'), upB.port);
  });

  // A node given the restarted node and no other (--connect) never meets the miner: what the
  // miner mines from now on reaches it through that one node, which is no seed and no miner.
  const e = start([...common, '--datadir', dir('e'), '--connect', `127.0.0.1:${upC2.port}`]);
  await e.up;
  const joined = await until('the node of one peer to be at the tip', async () => {
    const [sb, se] = [await b.status(), await e.status()];
    return se.peers === 1 && se.tip === sb.tip ? sb : null;
  });
  await until('two more blocks to reach it through the node between', async () => {
    const [sb, se] = [await b.status(), await e.status()];
    return sb.height >= joined.height + 2 && se.tip === sb.tip && se.peers === 1;
  });

  // No log line of any node names an address.
  for (const n of [a, b, c, c2, d, e]) for (const port of [upA.port, upB.port, upC.port, upC2.port]) assert.equal(n.out.join('').includes(`127.0.0.1:${port}`), false, 'a log names no peer address');
  for (const n of [e, b, c2, d]) assert.deepEqual(await n.stop(), { code: 0, signal: null });
  assert.equal(live.size, 0, 'no process is left');
});

test('--connect keeps to the nodes it names: nothing is asked, told or saved', async () => {
  assert.ok(BIN && WORK, 'QUILL_BINIUS_BIN and QUILL_WORK_DIR must be set');
  mkdirSync(WORK, { recursive: true, mode: 0o700 });
  const top = mkdtempSync(join(WORK, '.sentinel-connect-'));
  try {
    const genesis = `${new Date(Date.now() - 4 * 3600_000).toISOString().slice(0, 19)}Z`;
    const common = ['--network', 'regtest', '--regtest-genesis', genesis, '--verifier', BIN, '--listen', '127.0.0.1:0', '--wallet-listen', '127.0.0.1:0', '--miner-listen', '127.0.0.1:0'];
    const a = start([...common, '--datadir', join(top, 'a')]);
    const upA = await a.up;
    const b = start([...common, '--datadir', join(top, 'b'), '--connect', `127.0.0.1:${upA.port}`]);
    await b.up;
    await until('the two to be peers', async () => (await b.status()).peers === 1 && (await a.status()).peers === 1);
    // Two rounds of dialling later the first node has heard of no address, and the second has
    // saved none.
    await new Promise((done) => { setTimeout(done, 45_000); });
    assert.equal(existsSync(join(top, 'b', 'shear-regtest-q1', 'peers.json')), false);
    assert.equal(existsSync(join(top, 'a', 'shear-regtest-q1', 'peers.json')), false);
    assert.match(b.out.join(''), /1 named peers, 0 seeds, 0 saved peers/);
    assert.deepEqual(await b.stop(), { code: 0, signal: null });
    assert.deepEqual(await a.stop(), { code: 0, signal: null });
  } finally {
    rmSync(top, { recursive: true, force: true });
  }
  assert.equal(live.size, 0, 'no process is left');
});
