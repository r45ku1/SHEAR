// The data folder of the pool before (its chain with a snapshot, its fee secrets' file, its
// counts file), as that pool wrote it (support/data_folder/was, made once by gen.mjs beside it
// with the pool of commit bc16bac7d): this pool reads all of it, goes on from it, and writes the
// counts file byte for byte as that pool did, so that pool reads it after a way back. The folder
// is of a developer chain made for this test, and its fee secrets are worth nothing.
import test from 'node:test';
import assert from 'node:assert/strict';
import { chmodSync, cpSync, mkdtempSync, readFileSync, readdirSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { devNode } from '../../crypto/qr/dev_kit.js';
import { claimKeySecret, claimKeyTag } from '../../crypto/qr/dins.js';
import { DiskStore } from '../../crypto/qr/store.js';
import { honestNodeBlock, walletKeys } from '../../crypto/qr/tx_build.js';
import { shareTopTier } from '../../crypto/qr/share_dag.js';
import { FEE_SHARES_FILE, openShearShares } from '../src/shear_share.js';
import { STATS_FILE, STATS_MINUTE_MS, openShearStats } from '../src/shear_stats.js';
import { T0, countSequence } from './support/data_folder/sequence.mjs';

const WAS = join(dirname(fileURLToPath(import.meta.url)), 'support/data_folder/was');
const said = JSON.parse(readFileSync(join(WAS, 'said.json'), 'utf8'));
const folder = (t) => {
  const dir = join(mkdtempSync(join(tmpdir(), 'shear-data-folder-')), 'data');
  cpSync(WAS, dir, { recursive: true });
  // The pool made each folder for its owner alone; git keeps no such thing of a folder.
  chmodSync(dir, 0o700);
  for (const e of readdirSync(dir, { recursive: true, withFileTypes: true })) if (e.isDirectory()) chmodSync(join(e.parentPath, e.name), 0o700);
  t.after(() => rmSync(dirname(dir), { recursive: true, force: true }));
  return dir;
};
const hex = (b) => Buffer.from(b).toString('hex');

test('the chain folder of the pool before is opened whole, from its snapshot, and goes on', (t) => {
  const dir = folder(t);
  assert.ok(readdirSync(join(dir, 'chain/state')).length > 0, 'the folder holds a snapshot');
  const open = () => {
    const store = new DiskStore({ dir: join(dir, 'chain'), snapshotEvery: 8 });
    return { store, ...devNode({ store, clock: { ms: BigInt(said.clock) } }) };
  };
  let { node, store } = open();
  assert.deepEqual({ genesis: hex(node.genesis.id), height: node.height, tip: hex(node.tip.id), work: String(node.work) }, { genesis: said.genesis, height: said.height, tip: said.tip, work: said.work });
  // From the snapshot at 8: only the blocks after it are run again.
  assert.equal(node.replayed, said.height - 8);
  const timeMs = node.tip.timeMs + 90_000n;
  const r = node.acceptBlock(honestNodeBlock({ node, keys: walletKeys(Buffer.alloc(32, 3)), timeMs, pool: true, tier: shareTopTier(node.dag.bitsRule(node.tip, timeMs)) }).block);
  assert.equal(r.ok, true, r.reason);
  const tip = hex(node.tip.id);
  node.close?.();
  store.close?.();
  ({ node, store } = open());
  assert.deepEqual([node.height, hex(node.tip.id)], [said.height + 1, tip]);
  node.close?.();
  store.close?.();
});

test('the fee secrets of the pool before stay in their file as they are, and a new one is of their form', async (t) => {
  const dir = folder(t);
  const was = readFileSync(join(dir, FEE_SHARES_FILE));
  const { feeSharesFile } = await import('../src/shear_share.js');
  const { node } = devNode();
  const desk = openShearShares({ node, dir });
  const opened = desk.openFee({ tag: claimKeyTag(claimKeySecret(walletKeys(Buffer.alloc(32, 3)).sk, 0)), feeBps: 100 });
  assert.equal(opened.ok, true);
  desk.close();
  assert.deepEqual(readFileSync(join(dir, FEE_SHARES_FILE)), was, 'opening writes nothing');
  const file = feeSharesFile(dir);
  file.keep(Buffer.alloc(32, 7), Buffer.alloc(48, 9));
  file.close();
  const now = readFileSync(join(dir, FEE_SHARES_FILE));
  assert.deepEqual(now.subarray(0, was.length), was);
  const lines = now.toString('utf8').trim().split('\n').map((l) => JSON.parse(l));
  assert.equal(lines.length, was.toString('utf8').trim().split('\n').length + 1);
  for (const l of lines) assert.deepEqual([Object.keys(l).join(), /^[0-9a-f]{64}$/.test(l.s), /^[0-9a-f]{96}$/.test(l.commitment)], [Object.keys(lines[0]).join(), true, true]);
  node.close();
});

test('the counts file of the pool before is read for its totals, and the same work writes them again with no name', (t) => {
  const dir = folder(t);
  const file = join(dir, STATS_FILE);
  const was = readFileSync(file);
  const doc = JSON.parse(was);
  let at = T0 + 3_600_000;
  const stats = openShearStats({ now: () => at, file, chain: said.genesis });
  const pool = stats.pool();
  assert.deepEqual([pool.accepted, pool.stale, pool.refused, pool.blocks, pool.lastFoundAt, pool.recentBlocks], [doc.all.accepted, doc.all.stale, doc.all.refused, doc.all.blocks, doc.all.lastBlockAt, doc.all.found]);
  // Its names are not read: the file is written again without them, and a name begins again.
  assert.ok(doc.miners.length > 0, 'the fixture holds names');
  assert.deepEqual(JSON.parse(readFileSync(file, 'utf8')), { ...doc, miners: [] });
  stats.login('rig-b').share({ ok: true }, 1024n);
  at += STATS_MINUTE_MS;
  assert.equal(stats.save(), true);
  const next = JSON.parse(readFileSync(file, 'utf8'));
  assert.deepEqual([next.miners, next.all.accepted], [[], doc.all.accepted + 1]);
  // Written anew by the same sequence of logins, shares and closes.
  rmSync(file);
  countSequence(openShearStats, file, said.genesis);
  assert.equal(readFileSync(file, 'utf8'), `${JSON.stringify({ ...doc, miners: [] })}\n`);
});
