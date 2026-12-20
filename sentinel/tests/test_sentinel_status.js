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
import { fork } from 'node:child_process';
import net from 'node:net';
import { mkdirSync, mkdtempSync, rmSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

import { linkOver } from '../../crypto/qr/link.js';
import { QR_REGTEST_BOOK } from '../../crypto/qr/params.js';
import * as sentinel from '../src/sentinel.js';

const HERE = dirname(fileURLToPath(import.meta.url));
const CMD = join(HERE, '..', 'bin', 'shear-sentinel.js');
const BIN = process.env.QUILL_BINIUS_BIN;
const WORK = process.env.QUILL_WORK_DIR;
const GENESIS = '2026-12-20T00:00:00Z';

test('the status reply names the open mempool by rate, at most STATUS_WAITING_MAX, and nothing on the stem', () => {
  assert.equal(typeof sentinel.statusReply, 'function', 'sentinel/src/sentinel.js exports statusReply');
  assert.equal(sentinel.STATUS_WAITING_MAX, 10_000);
  const entries = Array.from({ length: 10_001 }, (_, i) => ({ id: i.toString(16).padStart(96, '0') }));
  // The order a block takes them in, which is not the order they are kept in.
  const byRate = [...entries].reverse();
  const onStem = 'ab'.repeat(48);
  const running = {
    node: { height: 7, tip: { id: Buffer.alloc(48, 1) }, halted: null, mempool: { entries, size: entries.length, byRate: () => byRate } },
    peers: { list: () => [{ key: 'a' }, { key: 'b' }], stemKeys: new Set([onStem]) },
    miner: null,
  };
  const r = sentinel.statusReply(running);
  assert.deepEqual(Object.keys(r).sort(), ['halted', 'height', 'mined', 'peers', 'tip', 'type', 'waiting']);
  assert.equal(r.type, 'status');
  assert.equal(r.height, 7);
  assert.equal(r.tip, '01'.repeat(48));
  assert.equal(r.peers, 2);
  assert.equal(r.halted, null);
  assert.equal(r.mined, null);
  assert.equal(r.waiting.length, sentinel.STATUS_WAITING_MAX);
  assert.deepEqual(r.waiting, byRate.slice(0, sentinel.STATUS_WAITING_MAX).map((e) => e.id));
  assert.ok(!r.waiting.includes(onStem), 'nothing on the stem');
  // A mempool of a few: all of them.
  const few = { ...running, node: { ...running.node, mempool: { entries: entries.slice(0, 3), size: 3, byRate: () => entries.slice(0, 3).reverse() } } };
  assert.deepEqual(sentinel.statusReply(few).waiting, entries.slice(0, 3).reverse().map((e) => e.id));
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
