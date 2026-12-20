// The job a worker login receives is the job the miner hashes. The share that
// comes back is the share the pool admits.
import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { QHEADER_LEN, decodeHeader } from '../../crypto/qr/block.js';
import { claimKeySecret, claimKeyTag } from '../../crypto/qr/dins.js';
import { walletKeys } from '../../crypto/qr/tx_build.js';
import { COINBASE_LEN, encodeCoinbase, shareFloorTier } from '../../crypto/qr/share_dag.js';

function oneLine(port, line) {
  return new Promise((resolve) => {
    const sock = net.connect({ host: '127.0.0.1', port });
    let buf = '';
    const finish = (out) => {
      sock.removeAllListeners();
      sock.destroy();
      resolve(out);
    };
    sock.setTimeout(4000);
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

test('the job from a worker login is a share the pool admits', async () => {
  const { mineShearShare } = await import('../shear_mine.mjs');
  const { startShearPool } = await import('../../pool/src/shear_boot.js');
  const { openShearShares } = await import('../../pool/src/shear_share.js');
  const tag = claimKeyTag(claimKeySecret(walletKeys().sk, 0));
  const live = await startShearPool({ book: 'shear-regtest-q1' });
  const dir = mkdtempSync(join(tmpdir(), 'shear-job-share-'));
  const desk = openShearShares({ node: live.node, dir });
  try {
    const shares = [];
    for (const worker of ['rig-a', 'rig-b']) {
      const reply = await oneLine(live.port, `{"worker":"${worker}"}\n`);
      assert.equal(reply.buf.includes('\n'), true, JSON.stringify(reply));
      const line = JSON.parse(reply.buf.slice(0, reply.buf.indexOf('\n')));
      assert.equal(line.ok, true);
      const sent = [];
      const share = mineShearShare({
        job: line.job,
        tag,
        tier: shareFloorTier(line.job.bits),
        feeBps: 0,
        poolCommitment: Buffer.alloc(48),
        dir,
        send: (bytes) => sent.push(bytes),
      });
      assert.equal(sent.length, 1);
      assert.equal(share.header.length, QHEADER_LEN);
      assert.equal(encodeCoinbase(share.coinbase).length, COINBASE_LEN);
      assert.equal(share.coinbase.feeBps, 0);
      assert.equal(share.coinbase.poolCommitment.equals(Buffer.alloc(48)), true);
      assert.equal(sent[0].subarray(0, QHEADER_LEN).equals(share.header), true);
      assert.equal(sent[0].subarray(QHEADER_LEN).equals(encodeCoinbase(share.coinbase)), true);
      const admitted = desk.admit(share);
      assert.equal(admitted.ok, true, admitted && admitted.reason);
      shares.push(share);
    }
    assert.equal(shares[0].coinbase.commitment.equals(shares[1].coinbase.commitment), false);
    assert.equal(decodeHeader(shares[0].header).nonce === decodeHeader(shares[1].header).nonce, false);
  } finally {
    rmSync(dir, { recursive: true, force: true });
    await live.close();
  }
});
