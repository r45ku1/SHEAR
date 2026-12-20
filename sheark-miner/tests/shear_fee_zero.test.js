// A fee of zero is no pool commitment. The miner entry makes that commitment
// itself. A caller-supplied commitment is not what goes on the share.
import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { randomBytes } from 'node:crypto';
import { devNode } from '../../crypto/qr/dev_kit.js';
import { walletKeys } from '../../crypto/qr/tx_build.js';
import { claimKeySecret, claimKeyTag } from '../../crypto/qr/dins.js';
import { encodeCoinbase, shareFloorTier } from '../../crypto/qr/share_dag.js';

test('a zero fee sends a zero pool commitment, not the caller bytes', async () => {
  const { mineShearShare } = await import('../shear_mine.mjs');
  const { node } = devNode();
  const timeMs = node.tip.timeMs + 1n;
  const made = node.candidate({ timeMs });
  assert.equal(made.ok, true);
  const job = { prev: node.tip.id, bits: made.bits, timeMs, template: made.template, hash: 'dev' };
  const tag = claimKeyTag(claimKeySecret(walletKeys().sk, 0));
  const dir = mkdtempSync(join(tmpdir(), 'shear-fee0-'));
  const sent = [];
  try {
    const share = mineShearShare({
      job,
      tag,
      tier: shareFloorTier(made.bits),
      feeBps: 0,
      poolCommitment: randomBytes(48),
      dir,
      send: (bytes) => sent.push(bytes),
    });
    const zeros = Buffer.alloc(48);
    assert.equal(share.coinbase.feeBps, 0);
    assert.equal(share.coinbase.poolCommitment.equals(zeros), true);
    assert.equal(sent.length, 1);
    assert.equal(sent[0].subarray(sent[0].length - 48).equals(zeros), true);
    assert.equal(sent[0].subarray(sent[0].length - 48).equals(encodeCoinbase(share.coinbase).subarray(51)), true);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
