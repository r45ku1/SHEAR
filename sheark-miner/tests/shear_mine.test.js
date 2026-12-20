// ShearK-Miner builds a lock-book share from a job. It is given only the claim key's
// public tag. The per-share secret is flushed to an owner-only file before the share is sent.
import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, readdirSync, readFileSync, rmSync, statSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { randomBytes } from 'node:crypto';
import { devNode } from '../../crypto/qr/dev_kit.js';
import { walletKeys } from '../../crypto/qr/tx_build.js';
import { claimKeySecret, claimKeyTag, shareCommit } from '../../crypto/qr/dins.js';
import { QHEADER_LEN, decodeHeader } from '../../crypto/qr/block.js';
import { COINBASE_LEN, POOL_FEE_RATES_BPS, encodeCoinbase, shareFloorTier } from '../../crypto/qr/share_dag.js';

test('two miner runs send different shares, and each secret is flushed before the send', async () => {
  const { mineShearShare } = await import('../shear_mine.mjs');
  const { node } = devNode();
  const timeMs = node.tip.timeMs + 1n;
  const made = node.candidate({ timeMs });
  assert.equal(made.ok, true);
  const tier = shareFloorTier(made.bits);
  const job = { prev: node.tip.id, bits: made.bits, timeMs, template: made.template, hash: 'dev' };
  const minerKeys = walletKeys();
  const claimSecret = claimKeySecret(minerKeys.sk, 0);
  const tag = claimKeyTag(claimSecret);
  const poolTag = claimKeyTag(claimKeySecret(walletKeys().sk, 0));
  const feeBps = POOL_FEE_RATES_BPS[0];
  const poolCommitment = shareCommit(poolTag, randomBytes(32));
  const dir = mkdtempSync(join(tmpdir(), 'shear-mine-'));
  const sent = [];
  const secrets = [];

  const send = (bytes) => {
    assert.ok(Buffer.isBuffer(bytes));
    const files = readdirSync(dir).filter((name) => !secrets.some((row) => row.name === name));
    assert.equal(files.length, 1);
    const name = files[0];
    const info = statSync(join(dir, name));
    assert.equal(info.size, 32);
    assert.equal(info.mode & 0o777, 0o600);
    const secret = readFileSync(join(dir, name));
    assert.equal(secret.length, 32);
    assert.equal(bytes.includes(secret), false);
    assert.equal(bytes.includes(claimSecret), false);
    assert.equal(bytes.includes(minerKeys.sk), false);
    secrets.push({ name, secret });
    sent.push(bytes);
  };

  try {
    const runs = [
      { feeBps: 0, poolCommitment: Buffer.alloc(48) },
      { feeBps, poolCommitment },
    ];
    const shares = runs.map((run) => mineShearShare({ job, tag, tier, dir, send, ...run }));
    assert.equal(sent.length, 2);
    assert.equal(secrets.length, 2);
    assert.equal(secrets[0].secret.equals(secrets[1].secret), false);

    for (let i = 0; i < shares.length; i++) {
      const share = shares[i];
      const wire = sent[i];
      assert.equal(share.header.length, QHEADER_LEN);
      assert.equal(encodeCoinbase(share.coinbase).length, COINBASE_LEN);
      assert.equal(wire.subarray(0, QHEADER_LEN).equals(share.header), true);
      assert.equal(wire.subarray(QHEADER_LEN).equals(encodeCoinbase(share.coinbase)), true);
      assert.equal(share.coinbase.tier, tier);
      assert.equal(share.coinbase.feeBps, runs[i].feeBps);
      assert.equal(share.coinbase.poolCommitment.equals(runs[i].poolCommitment), true);
      assert.equal(share.coinbase.commitment.equals(shareCommit(tag, secrets[i].secret)), true);
      assert.equal(node.submitShare(share).ok, true);
    }
    assert.equal(shares[0].coinbase.commitment.equals(shares[1].coinbase.commitment), false);
    assert.equal(decodeHeader(shares[0].header).nonce === decodeHeader(shares[1].header).nonce, false);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
