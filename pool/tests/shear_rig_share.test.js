// A test that counts what a share does sends a share that is not also a block. On the
// developer book a share costs nothing, and one in 64 at the share floor meets the block's
// own work as well: the pool gives that one to its node as the block (shear_share.js), not as
// a share, and a test that then waits for the share waits in vain. (Seen as a test that
// failed one run in four: shear_sentinel_share.test.js, its node a block higher and nothing
// on the pool's stem.) So the rig's shares, and those the tests mine by hand, are shares only.
import test from 'node:test';
import assert from 'node:assert/strict';
import { rmSync } from 'node:fs';
import { claimKeySecret, claimKeyTag } from '../../crypto/qr/dins.js';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { devShareHash } from '../../crypto/qr/dev_kit.js';
import { blockWork, encodeCoinbase, meetsWork, shareFloorTier } from '../../crypto/qr/share_dag.js';
import { walletKeys } from '../../crypto/qr/tx_build.js';
import * as kit from './support/stratum_rig.js';

const socks = [];
const dirs = [];
const pools = [];
test.afterEach(async () => {
  for (const s of socks.splice(0)) s.destroy();
  for (const live of pools.splice(0)) await live.close();
  for (const d of dirs.splice(0)) rmSync(d, { recursive: true, force: true });
});

// So many that, were a share that is a block let through, one would be among them all but
// surely: (63/64)^640 is under 1 in 10,000.
const N = 640;

async function rigged() {
  const { startShearPool } = await import('../src/shear_boot.js');
  const live = await startShearPool({ book: QR_REGTEST_NAME });
  pools.push(live);
  const r = await kit.rig(live, { socks, dirs });
  const work = blockWork(r.login.job.bits);
  // (A block that any share meets would leave nothing to tell apart.)
  assert.equal(work > 1n, true);
  return { r, work };
}

test('a share the rig mines is never a block', async () => {
  const { r, work } = await rigged();
  let blocks = 0;
  for (let i = 0; i < N; i++) if (meetsWork(devShareHash(r.share().header), work)) blocks += 1;
  assert.equal(blocks, 0);
  // Its block is one still.
  assert.equal(meetsWork(devShareHash(r.block().header), work), true);
});

test('a share mined by hand through shareOnly is never a block, and its bytes are what the miner sends', async () => {
  assert.equal(typeof kit.shareOnly, 'function');
  const { mineShearShare } = await import('../../sheark-miner/shear_mine.mjs');
  const { r, work } = await rigged();
  const { job } = r.login;
  const tag = claimKeyTag(claimKeySecret(walletKeys().sk, 0));
  const sent = [];
  let blocks = 0;
  for (let i = 0; i < N; i++) {
    const found = kit.shareOnly(() => mineShearShare({ job, tag, tier: shareFloorTier(job.bits), feeBps: 0, poolCommitment: Buffer.alloc(48), dir: dirs[0], send: () => {} }), job.bits, (bytes) => sent.push(bytes));
    if (meetsWork(devShareHash(found.header), work)) blocks += 1;
    assert.equal(sent.length, i + 1);
    assert.equal(sent[i].equals(Buffer.concat([found.header, encodeCoinbase(found.coinbase)])), true);
  }
  assert.equal(blocks, 0);
});
