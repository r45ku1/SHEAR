// A share the miner sends on the login socket is the share the pool admits.
// A text line after login is still a hang-up.
import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { QHEADER_LEN, decodeHeader, headerId } from '../../crypto/qr/block.js';
import { claimKeySecret, claimKeyTag } from '../../crypto/qr/dins.js';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { COINBASE_LEN, blockWork, meetsWork, shareFloorTier } from '../../crypto/qr/share_dag.js';
import { walletKeys } from '../../crypto/qr/tx_build.js';

// A mined share that is not the block as well, its bytes given to `send`. On this book a share's
// work meets the block's one time in sixty-four, and such a share is the header of the block:
// what is asked of a share below is asked of one that is a share only. `mine(send)` mines one.
function shareOnly(hash, mine, send = () => {}) {
  for (;;) {
    let bytes = null;
    const share = mine((b) => { bytes = b; });
    if (!meetsWork(hash(share.header), blockWork(decodeHeader(share.header).bits))) {
      send(bytes);
      return share;
    }
  }
}

function readLine(sock) {
  return new Promise((resolve, reject) => {
    let buf = '';
    const timer = setTimeout(() => {
      cleanup();
      reject(new Error('share_reply_timeout'));
    }, 60000);
    function onData(chunk) {
      buf += chunk.toString('utf8');
      const nl = buf.indexOf('\n');
      if (nl < 0) return;
      cleanup();
      resolve(buf.slice(0, nl));
    }
    function onClose() {
      cleanup();
      reject(new Error('share_socket_closed'));
    }
    function onError(err) {
      cleanup();
      reject(err);
    }
    function cleanup() {
      clearTimeout(timer);
      sock.off('data', onData);
      sock.off('close', onClose);
      sock.off('error', onError);
    }
    sock.on('data', onData);
    sock.on('close', onClose);
    sock.on('error', onError);
  });
}

function connected(port) {
  return new Promise((resolve, reject) => {
    const sock = net.connect({ host: '127.0.0.1', port });
    sock.once('connect', () => resolve(sock));
    sock.once('error', reject);
  });
}

test('a share the miner sends on the login socket is admitted', async () => {
  const { mineShearShare } = await import('../../sheark-miner/shear_mine.mjs');
  const { startShearPool } = await import('../src/shear_boot.js');
  const tag = claimKeyTag(claimKeySecret(walletKeys().sk, 0));
  const live = await startShearPool({ book: QR_REGTEST_NAME });
  const dir = mkdtempSync(join(tmpdir(), 'shear-socket-share-'));
  const socks = [];
  try {
    assert.equal(live.node.shares.size, 0);
    const sock = await connected(live.port);
    socks.push(sock);
    const loginWait = readLine(sock);
    sock.write('{"worker":"rig-a"}\n');
    const login = JSON.parse(await loginWait);
    assert.equal(login.ok, true);
    assert.equal(live.node.shares.size, 0);

    const replyWait = readLine(sock);
    const share = shareOnly((header) => live.node.dag.shareHash(header), (keep) => mineShearShare({
      job: login.job,
      tag,
      tier: shareFloorTier(login.job.bits),
      feeBps: 0,
      poolCommitment: Buffer.alloc(48),
      dir,
      send: keep,
    }), (bytes) => {
      assert.equal(bytes.length, QHEADER_LEN + COINBASE_LEN);
      sock.write(bytes);
    });
    let text = null;
    let failed = null;
    try {
      text = await replyWait;
    } catch (err) {
      failed = err;
    }
    const id = headerId(share.header);
    assert.equal(live.node.shares.has(id), true, `${failed ? failed.message : 'no_reply'} size=${live.node.shares.size}`);
    const reply = JSON.parse(text);
    assert.equal(reply.ok, true, reply.reason);
    const held = live.node.shares.get(id);
    assert.equal(held.coinbase.commitment.equals(share.coinbase.commitment), true);

    const before = live.node.shares.size;
    const junk = await connected(live.port);
    socks.push(junk);
    const junkLogin = readLine(junk);
    junk.write('{"worker":"rig-b"}\n');
    const junkJob = JSON.parse(await junkLogin);
    assert.equal(junkJob.ok, true);
    const closed = await new Promise((resolve) => {
      const timer = setTimeout(() => resolve(junk.destroyed), 1500);
      junk.once('close', () => {
        clearTimeout(timer);
        resolve(true);
      });
      junk.write('{"worker":"again"}\n');
    });
    assert.equal(closed, true);
    assert.equal(live.node.shares.size, before);
  } finally {
    for (const s of socks) s.destroy();
    rmSync(dir, { recursive: true, force: true });
    await live.close();
  }
});

// A full pool drops the oldest share. The nonce record has to drop it too.
test('a full share pool does not keep every nonce', async () => {
  const { mineShearShare } = await import('../../sheark-miner/shear_mine.mjs');
  const { startShearPool } = await import('../src/shear_boot.js');
  const { SHARE_POOL_MAX } = await import('../../crypto/qr/share_pool.js');
  const tag = claimKeyTag(claimKeySecret(walletKeys().sk, 0));
  const live = await startShearPool({ book: QR_REGTEST_NAME });
  const dir = mkdtempSync(join(tmpdir(), 'shear-socket-nonce-'));
  const socks = [];
  try {
    const sock = await connected(live.port);
    socks.push(sock);
    const loginWait = readLine(sock);
    sock.write('{"worker":"rig-a"}\n');
    const login = JSON.parse(await loginWait);
    assert.equal(login.ok, true);
    const mine = () => shareOnly((header) => live.node.dag.shareHash(header), (keep) => mineShearShare({
      job: login.job,
      tag,
      tier: shareFloorTier(login.job.bits),
      feeBps: 0,
      poolCommitment: Buffer.alloc(48),
      dir,
      send: keep,
    }));
    const first = mine();
    const firstAdmit = live.desk.admit(first);
    assert.equal(firstAdmit.ok, true, firstAdmit.reason);
    for (let i = 0; i < SHARE_POOL_MAX; i++) {
      const admitted = live.desk.admit(mine());
      assert.equal(admitted.ok, true, admitted.reason);
    }
    assert.equal(live.node.shares.size, SHARE_POOL_MAX);
    assert.equal(live.node.shares.has(headerId(first.header)), false);
    const again = live.desk.admit(first);
    assert.equal(again.ok, true, again.reason);
  } finally {
    for (const s of socks) s.destroy();
    rmSync(dir, { recursive: true, force: true });
    await live.close();
  }
});
