// The pool's own node keeps every proof of its chain. The node of the release it is built on
// drops the proofs of every block 1,000 or more below its tip (Owner order C-1194, for nodes).
// The live pool's node never did, and its supply figures are checked from every proof: with the
// proofs gone from its own folder, which cannot be undone there, the public supply status would
// read "unproven" where it reads "verified". (crypto/qr/node.js keepProofs, the pool's copy:
// pool/NODE-FILES.md.)
import test from 'node:test';
import assert from 'node:assert/strict';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { PROOF_PRUNE_DEPTH } from '../../crypto/qr/block.js';
import { readdirSync, readFileSync } from 'node:fs';
import { honestNodeMiner, walletKeys } from '../../crypto/qr/dev_kit.js';

test('a pool\'s own node drops no proof, however far its chain goes', async () => {
  const { startShearPool } = await import('../src/shear_boot.js');
  const clock = { ms: 1_800_000_000_000n };
  const live = await startShearPool({ book: QR_REGTEST_NAME, clock });
  try {
    const { node } = live;
    assert.equal(node.keepProofs, true);
    const miner = honestNodeMiner({ node, keys: walletKeys(), clock });
    while (node.height < PROOF_PRUNE_DEPTH + 30) miner.mine();
    assert.equal(node.store.prunedTo(), 0, 'nothing marked as pruned');
    for (const h of [1, 2, 29, 30]) assert.equal(node.block(h).body.proofRoot, undefined, `block ${h} is whole`);
    assert.equal(node.pruneFault, null);
  } finally {
    await live.close();
  }
});

// No other way: nothing of the pool's own code calls the pruning job or writes a body over, no
// setting it reads asks for it, and the pruning job of its node does nothing when called.
test('no code, setting or tool of the pool drops a proof', async () => {
  const dirs = ['../src', '../pack', '../tree', '../tree/root/scripts', '../deploy'];
  let read = 0;
  for (const d of dirs) {
    let names = [];
    try {
      names = readdirSync(new URL(`${d}/`, import.meta.url));
    } catch {
      continue;
    }
    for (const name of names) {
      if (!/\.(js|mjs|py|sh|service|conf)$/.test(name) && name !== 'shear-pool') continue;
      const text = readFileSync(new URL(`${d}/${name}`, import.meta.url), 'utf8');
      read += 1;
      assert.doesNotMatch(text, /pruneProofs\s*\(|setPrunedTo|putBody|PRUNE_STEP/, `${d}/${name}`);
      assert.doesNotMatch(text, /SHEAR_[A-Z_]*PRUN/, `${d}/${name}: a setting that names pruning`);
    }
  }
  assert.ok(read >= 20, `${read} files read`);
  const boot = readFileSync(new URL('../src/shear_boot.js', import.meta.url), 'utf8');
  assert.equal([...boot.matchAll(/keepProofs: true/g)].length, 4, 'the mainnet node, the node of a developer chain behind a Sentinel, and both developer nodes of the pool');
  const { startShearPool } = await import('../src/shear_boot.js');
  const live = await startShearPool({ book: QR_REGTEST_NAME });
  try {
    assert.equal(live.node.pruneProofs(), 0);
  } finally {
    await live.close();
  }
});
