// A testnet job has no developer hash. The miner must hash it with ShearHash.
import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { devNode } from '../../crypto/qr/dev_kit.js';
import { walletKeys } from '../../crypto/qr/tx_build.js';
import { claimKeySecret, claimKeyTag } from '../../crypto/qr/dins.js';
import { meetsWork, tierWork } from '../../crypto/qr/share_dag.js';
import { shearHashPow } from '../../crypto/qr/pow.js';

test('a job without the developer hash is mined with ShearHash', async () => {
  const { mineShearShare } = await import('../shear_mine.mjs');
  const { node } = devNode();
  const timeMs = node.tip.timeMs + 1n;
  const made = node.candidate({ timeMs });
  assert.equal(made.ok, true);
  const job = { prev: node.tip.id, bits: made.bits, timeMs, template: made.template };
  const tag = claimKeyTag(claimKeySecret(walletKeys().sk, 0));
  const dir = mkdtempSync(join(tmpdir(), 'shear-hash-job-'));
  const sent = [];
  try {
    const share = mineShearShare({
      job,
      tag,
      tier: 1,
      feeBps: 0,
      poolCommitment: Buffer.alloc(48),
      dir,
      send: (bytes) => sent.push(bytes),
    });
    assert.equal(sent.length, 1);
    assert.equal(meetsWork(shearHashPow(share.header), tierWork(1)), true);
    assert.equal(sent[0].subarray(0, share.header.length).equals(share.header), true);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
