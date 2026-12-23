// Shear Sentinel: what the program that started a node reads of it, and what the node logs of
// its peers. The status reply on the process channel (bin/shear-sentinel.js) names, as `waiting`,
// the digests (hex) of the transactions the node holds in the open: most levy per byte first, at
// most STATUS_WAITING_MAX, and nothing held on its stem. A peer that breaks the protocol is one
// log line, with the reason and never an address.
//
// Needs the built natives, the proof verifier (QUILL_BINIUS_BIN) and a work folder
// (QUILL_WORK_DIR), as test_sentinel_two_nodes.js. Nothing here mines. A run without them fails;
// it does not skip.
import test from 'node:test';
import assert from 'node:assert/strict';
import { fork, spawnSync } from 'node:child_process';
import net from 'node:net';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

import { linkOver } from '../../crypto/qr/link.js';
import { QR_REGTEST_BOOK } from '../../crypto/qr/params.js';
import { itemDigest } from '../../crypto/qr/block.js';
import { QPeers } from '../../crypto/qr/peer.js';
import { walletKeys, devNode, honestNodeMiner, honestQClaim, honestQTx } from '../../crypto/qr/dev_kit.js';
import * as sentinel from '../src/sentinel.js';

const HERE = dirname(fileURLToPath(import.meta.url));
const CMD = join(HERE, '..', 'bin', 'shear-sentinel.js');
const BIN = process.env.QUILL_BINIUS_BIN;
const WORK = process.env.QUILL_WORK_DIR;
const GENESIS = '2026-12-20T00:00:00Z';

test('the status reply names the open mempool by rate, at most STATUS_WAITING_MAX', () => {
  assert.equal(typeof sentinel.statusReply, 'function', 'sentinel/src/sentinel.js exports statusReply');
  assert.equal(sentinel.STATUS_WAITING_MAX, 10_000);
  const entries = Array.from({ length: 10_001 }, (_, i) => ({ id: i.toString(16).padStart(96, '0') }));
  // The order a block takes them in, which is not the order they are kept in.
  const byRate = [...entries].reverse();
  const running = {
    node: { height: 7, tip: { id: Buffer.alloc(48, 1) }, halted: null, mempool: { entries, size: entries.length, byRate: () => byRate } },
    peers: { list: () => [{ key: 'a' }, { key: 'b' }] },
    miner: null,
  };
  const r = sentinel.statusReply(running);
  assert.deepEqual(Object.keys(r).sort(), ['halted', 'height', 'mined', 'peers', 'tip', 'type', 'waiting']);
  assert.equal(r.type, 'status');
  assert.equal(r.height, 7);
  assert.equal(r.tip, '01'.repeat(48));
  assert.equal(r.peers, 2);
  assert.equal(r.halted, null);
  // Why a node halted is told by its code and the system's word, without the file's name: the
  // name holds the data folder, and with it the account of who runs the node, and the line
  // that says it is what an operator shows when asking for help.
  for (const [said, shown] of [
    ["qr_node_store:EACCES: permission denied, open '/home/user/.shear/shear-mainnet-q1/chain/blocks/7.head'", 'qr_node_store:EACCES: permission denied, open a file of the data folder'],
    ["qr_node_store:EPERM: operation not permitted, rename 'C:\\Users\\user\\a.tmp' -> 'C:\\Users\\user\\a'", 'qr_node_store:EPERM: operation not permitted, rename a file of the data folder'],
    // (A folder's name may have the mark in it that the system puts around the name.)
    ["qr_node_store:ENOENT: no such file or directory, open '/srv/o'neil's/shear-mainnet-q1/chain/blocks/7.head'", 'qr_node_store:ENOENT: no such file or directory, open a file of the data folder'],
    ["qr_node_prune:EPERM: operation not permitted, rename '/srv/o'neil/a.tmp' -> '/srv/o'neil/a'", 'qr_node_prune:EPERM: operation not permitted, rename a file of the data folder'],
    ['qr_node_store:ENOSPC: no space left on device, write', 'qr_node_store:ENOSPC: no space left on device, write'],
  ]) {
    assert.equal(sentinel.statusReply({ ...running, node: { ...running.node, halted: said } }).halted, shown);
    assert.equal(sentinel.faultWords(said), shown);
  }
  assert.equal(sentinel.faultWords(null), null);
  // (The line a node writes each minute is made with the same words.)
  assert.match(readFileSync(new URL('../src/sentinel.js', import.meta.url), 'utf8'), /HALTED: \$\{faultWords\(node\.halted\)\}.*proof pruning waits: \$\{faultWords\(node\.pruneFault\)\}/);
  // So is the line of the wallet service for a fault on a wallet's link.
  assert.match(readFileSync(new URL('../src/wallet_service.js', import.meta.url), 'utf8'), /wallet link: \$\{faultWords\(String\(e\?\.message \?\? e\)\)\}/);
  // So is the line of a node whose own mining stopped on a fault.
  assert.match(readFileSync(new URL('../src/sentinel.js', import.meta.url), 'utf8'), /mining stopped: \$\{faultWords\(e\.reason\)\}/);
  // A fault that ends the program is told the same way, with where in the program it was by
  // file and line and no folder: the fault of a real file call here.
  const dir = mkdtempSync(join(process.env.TMPDIR ?? WORK, ".o'neil-"));
  try {
    let fault = null;
    try {
      readFileSync(join(dir, 'chain', '7.head'));
    } catch (e) {
      fault = e;
    }
    const text = sentinel.faultText(fault);
    assert.match(text, /^Error: ENOENT: no such file or directory, open a file of the data folder\n {4}at .*\(test_sentinel_status\.js:\d+:\d+\)/);
    for (const part of [dir, 'neil', dirname(fileURLToPath(import.meta.url)), '7.head', 'file:']) assert.equal(text.includes(part), false, `nothing of a folder: ${part}`);
    assert.equal(sentinel.faultText('a word'), 'Error: a word');
    // The kind of fault is kept, and a thing thrown that cannot be read is still told.
    assert.match(sentinel.faultText(new TypeError("no 'x' of it")), /^TypeError: no a file of the data folder of it\n/);
    assert.equal(sentinel.faultText({ get message() { throw new Error(dir); } }), 'Error: a fault that cannot be told');
    assert.equal(sentinel.faultText(null), 'Error: null');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
  // The command itself, to its end: a file fault thrown from a timer, as one met on a link or
  // in a look at the chain is, ends the program with 1 and that line, and with nothing more.
  // (The program has work left, as a node has: it is the fault that ends it, at once. The fault
  // comes once the command has set what tells it, however long the command took to load.)
  const run = mkdtempSync(join(process.env.TMPDIR ?? WORK, ".o'neil-run-"));
  try {
    const pre = join(run, 'pre.mjs');
    writeFileSync(pre, `import { readFileSync } from 'node:fs';\nconst go = () => { if (process.listenerCount('uncaughtException') === 0) setTimeout(go, 5); else setTimeout(() => { readFileSync(${JSON.stringify(join(run, 'chain', '7.head'))}); }, 0); };\nsetTimeout(go, 5);\nsetInterval(() => {}, 1000);\n`);
    const r = spawnSync(process.execPath, ['--import', pathToFileURL(pre).href, fileURLToPath(new URL('../bin/shear-sentinel.js', import.meta.url)), '--help'], { encoding: 'utf8', timeout: 20_000 });
    const said = r.stderr.split('\n').filter((l) => !l.startsWith('ShearK-Miner:')).join('\n');
    assert.equal(r.status, 1, said);
    assert.match(said, /^shear-sentinel: fault: Error: ENOENT: no such file or directory, open a file of the data folder\n {4}at [\w.]+ \(pre\.mjs:2:\d+\)\n$/);
    for (const part of [run, 'neil', '7.head', 'file:']) assert.equal(said.includes(part), false, `nothing of a folder: ${part}`);
  } finally {
    rmSync(run, { recursive: true, force: true });
  }
  // (The command tells every fault that ends it this way, one thrown from a timer or a link too.)
  const bin = readFileSync(new URL('../bin/shear-sentinel.js', import.meta.url), 'utf8');
  assert.ok(/process\.on\('uncaughtException', ended\)/.test(bin) && /faultText\(e\)/.test(bin) && !/e\?\.stack/.test(bin));
  assert.equal(r.mined, null);
  assert.equal(r.waiting.length, sentinel.STATUS_WAITING_MAX);
  assert.deepEqual(r.waiting, byRate.slice(0, sentinel.STATUS_WAITING_MAX).map((e) => e.id));
  // A mempool of a few: all of them.
  const few = { ...running, node: { ...running.node, mempool: { entries: entries.slice(0, 3), size: 3, byRate: () => entries.slice(0, 3).reverse() } } };
  assert.deepEqual(sentinel.statusReply(few).waiting, entries.slice(0, 3).reverse().map((e) => e.id));
});

// A developer node with its peer layer, and two payments of Alice's, each from a coin of its own:
// one taken into the open mempool, one handed in to the peer layer, which holds it on its stem.
function stemAndOpen() {
  const a = devNode();
  const { node } = a;
  const alice = walletKeys();
  const miner = honestNodeMiner({ node, keys: alice, clock: a.clock });
  const send = (tx) => {
    assert.deepEqual(node.submitTx(tx), { ok: true });
    const mined = miner.mineHeld({ limit: node.ledger.blockBytesLimit() });
    assert.equal(mined.txs.length, 1);
    miner.settle();
    return mined;
  };
  while (miner.credits.length < 9) miner.mine();
  miner.settle();
  const { d, addr } = alice.address(0);
  const claim = honestQClaim({ ledger: node.ledger, shares: miner.credits.splice(0, 8), addr, fee: 1n });
  const claimed = send(claim.tx);
  const coin = { keys: alice, note: { ...claim.note, d }, index: miner.placed(claimed, claim.tx).positions[0] };
  const half = (coin.note.value - 100n) / 2n;
  const split = honestQTx({ ledger: node.ledger, inputs: [coin], fee: 100n, outputs: [{ addr: alice.address(1).addr, value: half }, { addr: alice.address(2).addr, value: coin.note.value - 100n - half }] });
  const at = miner.placed(send(split.tx), split.tx).positions.flat();
  const [one, two] = [0, 1].map((k) => ({ keys: alice, note: { ...split.notes[k], d: alice.address(1 + k).d }, index: at[k] }));
  const bob = walletKeys();
  const pay = (input, fee, i) => honestQTx({ ledger: node.ledger, inputs: [input], fee, outputs: [{ addr: bob.address(i).addr, value: 700n }, { addr: alice.address(10 + i).addr, value: input.note.value - 700n - fee }] }).tx;
  return { node, open: pay(one, 300n, 1), stemmed: pay(two, 200n, 2) };
}

test('a real node and its peer layer: a transaction held on the stem is not in the status reply\'s `waiting`; the one in the open mempool is', () => {
  const { node, open, stemmed } = stemAndOpen();
  const peers = new QPeers({ node });
  try {
    assert.deepEqual(peers.submitTx(stemmed), { ok: true });
    assert.equal(peers.stem.size, 1, 'control: held on the stem');
    assert.deepEqual(node.submitTx(open), { ok: true });
    assert.equal(node.mempool.size, 1, 'control: one in the open mempool');
    const stemId = itemDigest(stemmed, QR_REGTEST_BOOK).toString('hex');
    const openId = itemDigest(open, QR_REGTEST_BOOK).toString('hex');
    const r = sentinel.statusReply({ node, peers, miner: null });
    assert.deepEqual(r.waiting, [openId], 'the open mempool, and nothing else');
    // Nothing on the stem, by the digest a block would name it by or by the stem's own key.
    assert.ok(!r.waiting.includes(stemId), 'nothing on the stem');
    for (const key of peers.stem.keys()) assert.ok(!r.waiting.includes(key), 'nothing on the stem');
  } finally {
    peers.close();
  }
});

test('a peer fault is one log line with the reason and no address', () => {
  assert.equal(typeof sentinel.peerFaultLine, 'function', 'sentinel/src/sentinel.js exports peerFaultLine');
  assert.equal(sentinel.peerFaultLine('wire'), 'peer fault: wire');
  assert.equal(sentinel.peerFaultLine('block:qr_bad_root'), 'peer fault: block:qr_bad_root');
  // Whatever a reason carries, the line holds no dotted address and stays one short line.
  const odd = sentinel.peerFaultLine(`x 127.0.0.1:9 \n${'y'.repeat(300)}`);
  assert.doesNotMatch(odd, /\d+\.\d+\.\d+\.\d+/);
  assert.doesNotMatch(odd, /\n/);
  assert.ok(odd.length <= 'peer fault: '.length + 120);
});

test('the node program answers its status with `waiting`, and logs a peer that breaks the protocol without its address', async () => {
  assert.ok(BIN && WORK, 'QUILL_BINIUS_BIN and QUILL_WORK_DIR must be set');
  mkdirSync(WORK, { recursive: true, mode: 0o700 });
  const dir = mkdtempSync(join(WORK, 'sentinel-status-'));
  const child = fork(CMD, [
    '--network', 'regtest', '--regtest-genesis', GENESIS, '--verifier', BIN, '--datadir', dir,
    '--listen', '127.0.0.1:0', '--no-wallet-service', '--no-miner-service',
  ], { stdio: ['ignore', 'pipe', 'pipe', 'ipc'] });
  let out = '';
  child.stdout.on('data', (d) => { out += String(d); });
  child.stderr.on('data', (d) => { out += String(d); });
  const gone = new Promise((done) => child.once('exit', (code, signal) => done({ code, signal })));
  try {
    const up = await new Promise((done, failed) => {
      child.once('message', (m) => (m?.type === 'up' ? done(m) : failed(new Error(`first message: ${JSON.stringify(m)}`))));
      gone.then((r) => failed(new Error(`ended before it was up: ${JSON.stringify(r)} ${out}`)));
    });
    const status = await new Promise((done) => {
      const take = (m) => {
        if (m?.type !== 'status') return;
        child.off('message', take);
        done(m);
      };
      child.on('message', take);
      child.send({ type: 'status' });
    });
    assert.equal(status.height, 0);
    assert.deepEqual(status.waiting, [], 'the status reply names the open mempool: empty');

    // A peer that opens the link and sends a frame that is no message.
    const socket = net.connect(up.port, '127.0.0.1');
    socket.on('error', () => {});
    const local = await new Promise((done) => socket.once('connect', () => done(socket.localPort)));
    const link = linkOver(socket, { role: 'initiator', book: QR_REGTEST_BOOK, onOpen: () => link.send(Buffer.from([0xff, 0x00, 0xff, 0x00])) });
    const end = Date.now() + 30_000;
    while (!/peer fault: /.test(out)) {
      assert.ok(Date.now() < end, `no peer fault was logged: ${out.slice(-2000)}`);
      await new Promise((done) => { setTimeout(done, 50); });
    }
    socket.destroy();
    const lines = out.split('\n').filter((l) => l.includes('peer fault: '));
    assert.equal(lines.length, 1, lines.join('\n'));
    assert.match(lines[0], /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z peer fault: [A-Za-z0-9_:-]+$/);
    assert.ok(!lines[0].includes('127.0.0.1'), 'no address');
    assert.ok(!lines[0].includes(`:${local}`) && !lines[0].includes(` ${local}`), 'no port of the peer');
  } finally {
    child.kill('SIGTERM');
    await gone;
    rmSync(dir, { recursive: true, force: true });
  }
});

test('the node\'s own shares are logged as a count now and then: at every hundred, and at a tick with any since', () => {
  const lines = [];
  const own = sentinel.ownShareLog((line) => lines.push(line));
  own.tick();
  for (let i = 0; i < 99; i++) own.share();
  assert.deepEqual(lines, []);
  own.share();
  assert.deepEqual(lines, ['own shares since the last count: 100']);
  own.share();
  own.share();
  own.tick();
  own.tick();
  assert.deepEqual(lines, ['own shares since the last count: 100', 'own shares since the last count: 2']);
  assert.equal(sentinel.OWN_SHARES_MS, 600_000);
});
