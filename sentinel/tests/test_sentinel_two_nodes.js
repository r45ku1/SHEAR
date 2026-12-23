// Shear Sentinel as a program: two node processes of a developer chain (shear-regtest-q1) on
// this machine, started from the command as an operator starts them. Nothing here is a
// stand-in: the proof verifier is the built binary and the proof of work is ShearHash.
// What is proved: a node starts from the command, mines alone, and keeps each share's secret;
// a second node that is given the first as its peer syncs to the same tip; a stopped node
// comes back from its own folder as the same node; a folder has one node at a time; the public
// testnet starts on its pinned genesis with no genesis option; regtest does not start without
// its natives; and no process is left. No node of a public network here listens on a port of
// its own network or dials the shipped seeds.
//
// Needs the built natives and a work folder (never a system temp folder):
//   QUILL_BINIUS_BIN=<shear-qr-binius-spend> QUILL_WORK_DIR=<folder> node --test test_sentinel_two_nodes.js
// Both are required: a run without them fails, it does not skip.
import test from 'node:test';
import assert from 'node:assert/strict';
import { fork, spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

import net from 'node:net';
import { claimKeySecret, claimKeyTag, shareCommit } from '../../crypto/qr/dins.js';
import { linkOver } from '../../crypto/qr/link.js';
import { encodeClaimTag } from '../../crypto/qr/claim_tag_text.js';
import { wireEncode, wireDecode } from '../../crypto/qr/wire.js';
import { QR_REGTEST_BOOK, pinnedGenesis } from '../../crypto/qr/params.js';
import { walletKeys } from '../../crypto/qr/tx_build.js';
import { listensWhere } from '../src/config.js';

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
// A wallet's hello to a node's wallet port: the status it answers.
function walletHello(port) {
  return new Promise((done, failed) => {
    const socket = net.connect(port, '127.0.0.1');
    socket.on('error', failed);
    const link = linkOver(socket, {
      role: 'initiator',
      book: QR_REGTEST_BOOK,
      onOpen: () => link.send(wireEncode({ t: 1, v: 1 })),
      onFrame: (f) => {
        done(wireDecode(f));
        link.close('done');
      },
      onClose: (r) => failed(new Error(`wallet link closed: ${r}`)),
    });
  });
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
test.after(async () => {
  for (const child of [...live]) child.kill('SIGKILL');
  if (root) rmSync(root, { recursive: true, force: true });
});

test('two node processes: one mines alone, the other syncs, and each comes back from its own folder', async () => {
  assert.ok(BIN && WORK, 'QUILL_BINIUS_BIN and QUILL_WORK_DIR must be set');
  mkdirSync(WORK, { recursive: true, mode: 0o700 });
  root = mkdtempSync(join(WORK, '.sentinel-two-'));
  // A chain that began four hours ago: its target is at the lowest by the first block.
  const genesis = `${new Date(Date.now() - 4 * 3600_000).toISOString().slice(0, 19)}Z`;
  const wallet = walletKeys();
  const cks = claimKeySecret(wallet.sk, 0);
  const tagBytes = claimKeyTag(cks);
  const tag = encodeClaimTag(tagBytes);
  // Every port is one the system gives: two nodes of one machine cannot both have a book's
  // own ports, the miner port among them.
  const common = ['--network', 'regtest', '--regtest-genesis', genesis, '--verifier', BIN, '--listen', '127.0.0.1:0', '--wallet-listen', '127.0.0.1:0', '--miner-listen', '127.0.0.1:0'];
  const dirA = join(root, 'a');
  const dirB = join(root, 'b');

  const a = start([...common, '--datadir', dirA, '--solo', '--claim-key', tag]);
  const upA = await a.up;
  assert.equal(upA.height, 0);
  assert.ok(upA.port > 0);
  // Each node's chain is in the folder of its book, under its own data folder.
  assert.deepEqual(readdirSync(dirA), ['shear-regtest-q1']);

  const b = start([...common, '--datadir', dirB, '--peer', `127.0.0.1:${upA.port}`]);
  await b.up;
  // The second node follows the first: same height, same tip.
  const same = await until('the second node to reach block 3 of the first', async () => {
    const [sa, sb] = [await a.status(), await b.status()];
    return sa.height >= 3 && sb.height === sa.height && sb.tip === sa.tip ? { sa, sb } : null;
  });
  assert.equal(same.sb.halted, null);
  assert.equal(same.sb.mined, null, 'a node that was not asked to mine does not');
  // A wallet reaches the second node on its wallet port, and the node tells it how far it is.
  const upB = await b.up;
  assert.ok(upB.walletPort > 0 && upB.walletPort !== upB.port);
  const hello = await walletHello(upB.walletPort);
  assert.equal(hello.t, 2);
  assert.ok(hello.height >= same.sb.height);
  assert.ok(same.sa.mined.blocks >= 3);
  assert.equal(same.sa.mined.refused, 0);

  // A folder has one node at a time: a second start on it is refused, and says so.
  const twice = spawnSync(process.execPath, [CMD, ...common, '--datadir', dirB], { encoding: 'utf8', timeout: 120_000 });
  assert.equal(twice.status, 2, twice.stderr);
  assert.match(twice.stderr, /another program has the chain folder open/);

  // The first node stops when asked, by itself, with 0.
  assert.deepEqual(await a.stop(), { code: 0, signal: null });
  // Every share and block it sent has its secret in the shares file, under the claim key.
  const lines = readFileSync(join(dirA, 'shear-regtest-q1', 'solo-shares.jsonl'), 'utf8').trimEnd().split('\n').map((l) => JSON.parse(l));
  assert.ok(lines.length >= same.sa.mined.blocks + same.sa.mined.shares);
  for (const l of lines) assert.equal(shareCommit(tagBytes, Buffer.from(l.s, 'hex')).toString('hex'), l.commitment);
  // The node that did not mine has no such file.
  assert.equal(readdirSync(join(dirB, 'shear-regtest-q1')).includes('solo-shares.jsonl'), false);

  // The second node, stopped and started again with no peer, is the same node from its folder.
  const last = await b.status();
  assert.deepEqual(await b.stop(), { code: 0, signal: null });
  const again = start([...common, '--datadir', dirB]);
  const upAgain = await again.up;
  assert.equal(upAgain.height, last.height);
  assert.equal((await again.status()).tip, last.tip);
  assert.deepEqual(await again.stop(), { code: 0, signal: null });
  assert.equal(live.size, 0, 'no process is left');
});

test('the public testnet starts on its pinned genesis with no genesis option', async () => {
  assert.ok(BIN && WORK, 'QUILL_BINIUS_BIN and QUILL_WORK_DIR must be set');
  const dir = mkdtempSync(join(WORK, '.sentinel-testnet-'));
  try {
    // No seed is dialled and every port is this machine's own: the test joins no network.
    // (Where to listen is written as an operator may write it who does not use the usual form:
    // the number of this machine's own address.)
    const own = '2130706433:0';
    const node = start(['--network', 'testnet', '--no-seeds', '--listen', own, '--wallet-listen', own, '--miner-listen', own, '--datadir', dir, '--verifier', BIN]);
    const up = await node.up;
    assert.equal(up.height, 0);
    assert.equal((await node.status()).tip, pinnedGenesis('testnet').id.toString('hex'));
    // The node says where it listens, serves wallets and serves a miner: an operator sees
    // whether each is this machine only, as with a proxy, or every address. It says it in
    // words, taken from the address the socket has and not from what was typed, and no line
    // names an address: a log that is shared shows none of the machine.
    const out = node.out.join('');
    assert.match(out, /node up: shear-testnet-q1, height 0, listening on this machine only, port \d+, wallets on this machine only, port \d+, miners on this machine only, port \d+, /);
    assert.doesNotMatch(out, /2130706433|127\.0\.0\.1/);
    assert.deepEqual(['0.0.0.0', '::', '::ffff:0.0.0.0', '127.0.0.1', '::1', '::ffff:127.0.0.1', '192.0.2.7', '2001:db8::7'].map(listensWhere),
      [...Array(3).fill('every address of this machine'), ...Array(3).fill('this machine only'), ...Array(2).fill('one address of this machine')]);
    assert.deepEqual(await node.stop(), { code: 0, signal: null });
    assert.deepEqual(readdirSync(dir), ['shear-testnet-q1']);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
  assert.equal(live.size, 0, 'no process is left');
});

test('regtest does not start without its natives, and a refused start leaves nothing behind', () => {
  assert.ok(BIN && WORK, 'QUILL_BINIUS_BIN and QUILL_WORK_DIR must be set');
  const dir = mkdtempSync(join(WORK, '.sentinel-refuse-'));
  try {
    const none = spawnSync(process.execPath, [CMD, '--network', 'regtest', '--regtest-genesis', '2026-12-13T00:00:00Z', '--datadir', dir, '--verifier', join(dir, 'no-such-program')], { encoding: 'utf8', timeout: 120_000 });
    assert.equal(none.status, 2, none.stderr);
    assert.match(none.stderr, /proof verifier program .* was not found/);
    // A refused start leaves nothing behind in the data folder.
    assert.deepEqual(readdirSync(dir), []);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('the command: --help, --version, --print-config and a bad option', () => {
  const run = (...args) => spawnSync(process.execPath, [CMD, ...args], { encoding: 'utf8', timeout: 120_000 });
  const help = run('--help');
  assert.equal(help.status, 0);
  assert.match(help.stdout, /Shear's Quantum-Immune Ledger Locks/);
  // The default network is mainnet, which has no corner label: the help starts with the usage.
  assert.equal(help.stdout.split('\n')[0], "Shear Sentinel: a full node of Shear's Quantum-Immune Ledger Locks.");
  assert.doesNotMatch(help.stdout, /Public Testnet/);
  assert.match(help.stdout, /default: mainnet/);
  assert.doesNotMatch(run('--help', '--network', 'mainnet').stdout, /Public Testnet/);
  // The testnet, when named, shows its label first (C-1048).
  assert.equal(run('--help', '--network', 'testnet').stdout.split('\n')[0], "Public Testnet: Shear v13 (Shear's Quantum-Immune Ledger Locks)");
  assert.doesNotMatch(help.stdout, /v12|QUILL/);
  assert.match(run('--version').stdout, /^shear-sentinel \d+\.\d+\.\d+\n$/);
  const shown = run('--print-config', '--network', 'regtest', '--regtest-genesis', '2026-12-13T00:00:00Z');
  assert.equal(shown.status, 0);
  assert.equal(JSON.parse(shown.stdout).book, 'shear-regtest-q1');
  // The settings of a node started with no option: mainnet, nodes on 30303, wallets on 44044.
  const defaults = run('--print-config');
  assert.equal(defaults.status, 0, defaults.stderr);
  const d = JSON.parse(defaults.stdout);
  assert.equal(d.network, 'mainnet');
  assert.equal(d.book, 'shear-mainnet-q1');
  assert.deepEqual(d.listen, { host: '0.0.0.0', port: 30303 });
  assert.deepEqual(d.wallet, { host: '127.0.0.1', port: 44044 });
  const bad = run('--fast-sync');
  assert.equal(bad.status, 2);
  assert.match(bad.stderr, /unknown option "--fast-sync"/);
});
