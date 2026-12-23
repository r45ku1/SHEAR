// A share the miner sends on the login socket is credited by the node, then claimed.
// Submitting the claim does not put the note in the tree. The note is there only after a block.
import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { decodeHeader, headerId } from '../../crypto/qr/block.js';
import { honestQClaim } from '../../crypto/qr/dev_kit.js';
import { claimKeySecret, claimKeyTag } from '../../crypto/qr/dins.js';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { blockWork, meetsWork, shareFloorTier, shareTopTier } from '../../crypto/qr/share_dag.js';
import { honestNodeBlock, settleNode, walletKeys } from '../../crypto/qr/tx_build.js';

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

function hasLeaf(node, cm) {
  const row = node.ledger.tree.done[0];
  if (!row) return false;
  return row.some((leaf) => Buffer.isBuffer(leaf) && leaf.equals(cm));
}

function mineOne(live, keys) {
  assert.ok(live.clock, 'pool_clock');
  const timeMs = live.node.tip.timeMs + 1000n;
  live.clock.ms = timeMs;
  const tier = shareTopTier(live.node.dag.bitsRule(live.node.tip, timeMs));
  const made = honestNodeBlock({ node: live.node, keys, timeMs, pool: true, tier });
  const accepted = live.node.acceptBlock(made.block);
  assert.equal(accepted.ok, true, accepted.reason);
  return accepted;
}

test('a pooled share is credited by the node and claimed into a note', async () => {
  const { mineShearShare } = await import('../../sheark-miner/shear_mine.mjs');
  const { startShearPool } = await import('../src/shear_boot.js');
  const minerKeys = walletKeys();
  const cks = claimKeySecret(minerKeys.sk, 0);
  const tag = claimKeyTag(cks);
  const blockKeys = walletKeys();
  const live = await startShearPool({ book: QR_REGTEST_NAME });
  const dir = mkdtempSync(join(tmpdir(), 'shear-socket-claim-'));
  let sock;
  try {
    sock = await connected(live.port);
    const loginWait = readLine(sock);
    sock.write('{"worker":"rig-a"}\n');
    const login = JSON.parse(await loginWait);
    assert.equal(login.ok, true);
    const replyWait = readLine(sock);
    const share = shareOnly((header) => live.node.dag.shareHash(header), (keep) => mineShearShare({
      job: login.job,
      tag,
      tier: shareFloorTier(login.job.bits),
      feeBps: 0,
      poolCommitment: Buffer.alloc(48),
      dir,
      send: keep,
    }), (bytes) => sock.write(bytes));
    const reply = JSON.parse(await replyWait);
    assert.equal(reply.ok, true, reply.reason);
    const want = share.coinbase.commitment;
    assert.equal(live.node.shares.has(headerId(share.header)), true);

    let credit = null;
    for (let i = 0; i < 32 && !credit; i++) {
      const accepted = mineOne(live, blockKeys);
      credit = accepted.matured.find((m) => m.commitment.equals(want)) ?? null;
    }
    assert.ok(credit, 'the node credited the pooled share');
    assert.ok(credit.amount > 1n);
    const anchorSize = () => (live.node.ledger.newestAnchor() ?? { claimSize: 0 }).claimSize;
    if (credit.index >= anchorSize()) settleNode(live.node, () => mineOne(live, blockKeys));
    assert.ok(credit.index < anchorSize());

    const secret = readFileSync(join(dir, `${want.toString('hex')}.secret`));
    assert.equal(secret.length, 32);
    const fee = 1n;
    const claim = honestQClaim({
      ledger: live.node.ledger,
      shares: [{ share: { cks, s: secret, amount: credit.amount }, index: credit.index }],
      addr: minerKeys.address(0).addr,
      fee,
    });
    assert.equal(claim.note.value, credit.amount - fee);
    assert.equal(hasLeaf(live.node, claim.tx.cm), false);
    assert.equal(live.node.submitTx(claim.tx).ok, true);
    assert.equal(hasLeaf(live.node, claim.tx.cm), false);
    for (let i = 0; i < 4 && !hasLeaf(live.node, claim.tx.cm); i++) mineOne(live, blockKeys);
    assert.equal(hasLeaf(live.node, claim.tx.cm), true);
    const again = honestQClaim({
      ledger: live.node.ledger,
      shares: [{ share: { cks, s: secret, amount: credit.amount }, index: credit.index }],
      addr: minerKeys.address(1).addr,
      fee,
    });
    assert.equal(live.node.submitTx(again.tx).ok, false);
  } finally {
    if (sock) sock.destroy();
    rmSync(dir, { recursive: true, force: true });
    await live.close();
  }
});
