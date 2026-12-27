// How `was` was made, once: node gen.mjs <the tree of commit bc16bac7d> <out folder>. A pool of
// that tree works twelve blocks of a developer chain and two shares with a fee, and counts the
// sequence of sequence.mjs. The keys and secrets in it are of that chain alone. It is not run by
// the tests: it is here to say what the folder holds, and to make one of another tree.
import { mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { countSequence } from './sequence.mjs';
const [tree, out] = process.argv.slice(2);
const at = (p) => import(pathToFileURL(join(tree, p)).href);
const { DiskStore } = await at('crypto/qr/store.js');
const { devNode, honestNodeBlock, walletKeys } = await at('crypto/qr/dev_kit.js');
const { shareTopTier, shareFloorTier } = await at('crypto/qr/share_dag.js');
const { claimKeySecret, claimKeyTag } = await at('crypto/qr/dins.js');
const { openShearShares } = await at('pool/src/shear_share.js');
const { openShearStats, STATS_FILE } = await at('pool/src/shear_stats.js');
const { mineShearShare } = await at('sheark-miner/shear_mine.mjs');
const { shareOnly } = await at('pool/tests/support/stratum_rig.js');
const { jobCache } = await at('pool/src/shear_job.js');
mkdirSync(out, { recursive: true, mode: 0o700 });
const clock = { ms: 1_900_000_000_000n };
const store = new DiskStore({ dir: join(out, 'chain'), snapshotEvery: 8 });
const { node } = devNode({ store, clock });
const keys = walletKeys(Buffer.alloc(32, 3));
const tag = claimKeyTag(claimKeySecret(keys.sk, 0));
const desk = openShearShares({ node, dir: out });
const cache = jobCache(node);
const mdir = mkdtempSync(join(tmpdir(), 'gen-'));
for (let i = 0; i < 12; i++) {
  const timeMs = node.tip.timeMs + 90_000n;
  const r = node.acceptBlock(honestNodeBlock({ node, keys, timeMs, pool: true, tier: shareTopTier(node.dag.bitsRule(node.tip, timeMs)) }).block);
  if (!r.ok) throw new Error(r.reason);
  clock.ms = node.tip.timeMs + 90_000n;
  if (i % 6 !== 5) continue;
  cache.tick?.();
  const got = cache.current();
  const fee = desk.openFee({ tag, feeBps: 100 });
  const job = { ...got.job, feeBps: 100, poolCommitment: fee.poolCommitment.toString('hex'), hash: 'dev' };
  const f = shareOnly(() => mineShearShare({ job, tag, tier: shareFloorTier(job.bits), feeBps: 100, poolCommitment: fee.poolCommitment, dir: mdir, send: () => {} }), job.bits);
  const a = desk.admit({ header: f.header, coinbase: f.coinbase, template: got.template, fee: { feeBps: 100, poolCommitment: fee.poolCommitment } });
  if (!a.ok) throw new Error(a.reason);
}
countSequence(openShearStats, join(out, STATS_FILE), node.genesis.id.toString('hex'));
const said = { genesis: node.genesis.id.toString('hex'), height: node.height, tip: Buffer.from(node.tip.id).toString('hex'), work: String(node.work), clock: String(clock.ms) };
writeFileSync(join(out, 'said.json'), `${JSON.stringify(said)}\n`);
desk.close(); node.close?.(); store.close?.();
console.log(JSON.stringify(said), readFileSync(join(out, STATS_FILE)).length);
setTimeout(() => process.exit(0), 100);
