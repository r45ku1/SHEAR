// Shear Sentinel: mining alone (src/solo.js) on a developer node, and the private claim of
// what was mined. The miner is given the claim key's public tag only; the wallet that holds
// the claim key's secret claims the credit with the share secrets the miner kept. Money path:
// every share's secret is on disk before the share or block leaves, a solo share pays no pool,
// and what was mined is claimed into a note of exactly the credit less the fee.
import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, statSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

import { devNode, devShareHash, walletKeys, honestQClaim } from '../../crypto/qr/dev_kit.js';
import { claimKeySecret, claimKeyTag, shareCommit, CLAIM_SLOTS } from '../../crypto/qr/dins.js';
import { decodeHeader } from '../../crypto/qr/block.js';
import { shareFloorTier, shareTopTier } from '../../crypto/qr/share_dag.js';
import * as solo from '../src/solo.js';
import { soloMiner, sharesFile, shareRecord, pickTier, SHARE_EVERY_MS } from '../src/solo.js';

const HERE = dirname(fileURLToPath(import.meta.url));
const WORK = process.env.QUILL_WORK_DIR ?? HERE;

// A miner on a developer node, driven by hand: `run(until)` gives the miner turns until
// `until()` holds, and fails after `most` turns. The node's clock moves 90 seconds on with
// every block. The miner's own clock counts one millisecond each time it is read, so its hash
// rate reads as about 1,000 hashes a second; asked for a share every millisecond (everyMs 1),
// it mines at the floor tier, so most of what it finds are shares and some are blocks. (At the
// default interval it would mine at the top tier on a developer chain, where nearly every
// share is a block.)
function rig({ everyMs = 1 } = {}) {
  const { node, clock } = devNode({});
  const wallet = walletKeys();
  const cks = claimKeySecret(wallet.sk, 0);
  const order = [];
  const kept = [];
  const sent = { shares: [], blocks: [] };
  const matured = [];
  const peers = {
    acceptBlock(block) {
      order.push('send');
      const r = node.acceptBlock(block);
      if (r.ok) {
        sent.blocks.push(block);
        matured.push(...r.matured);
        clock.ms += 90_000n;
      }
      return r;
    },
    submitShare(share) {
      order.push('send');
      const r = node.submitShare(share);
      if (r.ok) sent.shares.push(share);
      return r;
    },
  };
  const queue = [];
  let ticks = 0;
  const events = [];
  const miner = soloMiner({
    node, peers, claimKey: claimKeyTag(cks), hash: devShareHash,
    keep: (record) => { order.push('keep'); kept.push(record); return true; },
    now: () => Number(clock.ms), clock: () => (ticks += 1), later: (fn) => queue.push(fn), soon: (fn) => queue.push(fn),
    onEvent: (e) => events.push(e), everyMs,
  });
  const run = (until, most = 100_000) => {
    for (let i = 0; !until(); i++) {
      assert.ok(i < most && queue.length > 0, 'the miner goes on');
      queue.shift()();
    }
  };
  return { node, clock, wallet, cks, order, kept, sent, matured, events, miner, run };
}

test('the tier for a steady share interval: never below the floor, never above the top', () => {
  assert.equal(pickTier({ floor: 3, top: 9, hashesPerSec: 0 }), 3);
  assert.equal(pickTier({ floor: 3, top: 9, hashesPerSec: NaN }), 3);
  // 100 hashes a second for 10 seconds is 1,000 hashes: tier 9 is 512, tier 10 is 1,024.
  assert.equal(pickTier({ floor: 0, top: 20, hashesPerSec: 100, everyMs: 10_000 }), 9);
  assert.equal(pickTier({ floor: 0, top: 20, hashesPerSec: 102.4, everyMs: 10_000 }), 10);
  assert.equal(pickTier({ floor: 0, top: 7, hashesPerSec: 100, everyMs: 10_000 }), 7);
  assert.equal(pickTier({ floor: 12, top: 20, hashesPerSec: 100, everyMs: 10_000 }), 12);
  assert.equal(pickTier({ floor: 0, top: 20, hashesPerSec: 100, everyMs: 1000 }), 6);
  assert.throws(() => pickTier({ floor: 5, top: 4, hashesPerSec: 1 }), /solo_tier_range/);
});

// The interval the software aims at by default: one full claim of shares a day. A rig large
// enough to leave the floor then sends few, large shares, where a share every ten seconds was
// thousands a day, each one checked by every node and each one a claim slot.
test('by default a rig aims at one full claim of shares a day: few, large shares, the same expected credit', () => {
  const { CLAIM_EVERY_MS } = solo;
  assert.equal(CLAIM_EVERY_MS, 86_400_000);
  assert.equal(SHARE_EVERY_MS, Math.floor(CLAIM_EVERY_MS / CLAIM_SLOTS));
  for (const hashesPerSec of [50, 1_000, 30_000, 2_500_000, 4e9]) {
    const tier = pickTier({ floor: 0, top: 60, hashesPerSec });
    const aDay = (hashesPerSec * 86_400) / 2 ** tier;
    assert.ok(aDay >= CLAIM_SLOTS && aDay < 2 * CLAIM_SLOTS, `${hashesPerSec} H/s at tier ${tier}: ${aDay} shares a day`);
    // Work per share times shares found is the rig's hashes, whatever the tier: nothing is lost.
    assert.equal(aDay * 2 ** tier, hashesPerSec * 86_400);
  }
  // A rig too small for that stays at the floor and finds fewer; the largest stops at the top.
  assert.equal(pickTier({ floor: 30, top: 60, hashesPerSec: 1_000 }), 30);
  assert.equal(pickTier({ floor: 0, top: 12, hashesPerSec: 2_500_000 }), 12);
});

test('a solo miner: shares and blocks on its own node, each secret kept before it is sent', () => {
  const { node, cks, order, kept, sent, events, miner, run } = rig();
  miner.start();
  run(() => sent.blocks.length >= 3 && sent.shares.length >= 3);
  miner.stop();
  assert.equal(node.height, sent.blocks.length);
  assert.equal(miner.stats.refused, 0, JSON.stringify(events.filter((e) => e.type === 'refused')));
  // Kept, then sent, every time: never sent first.
  assert.equal(order.length % 2, 0);
  for (let i = 0; i < order.length; i += 2) assert.deepEqual(order.slice(i, i + 2), ['keep', 'send']);
  assert.equal(kept.length, sent.shares.length + sent.blocks.length);
  // Every share and block: a fresh secret, a fresh commitment under the claim key, no pool.
  const all = [...sent.shares, ...sent.blocks];
  assert.equal(new Set(kept.map((k) => k.s.toString('hex'))).size, kept.length);
  assert.equal(new Set(all.map((w) => w.coinbase.commitment.toString('hex'))).size, all.length);
  for (const w of all) {
    const k = kept.find((x) => x.commitment.equals(w.coinbase.commitment));
    assert.ok(k, 'the secret of every share sent was kept');
    assert.ok(shareCommit(claimKeyTag(cks), k.s).equals(w.coinbase.commitment));
    assert.equal(w.coinbase.feeBps ?? 0, 0, 'a solo share pays no pool');
    assert.equal(w.coinbase.poolCommitment, undefined);
    const h = decodeHeader(w.header);
    assert.equal(Number(h.nonce >> 56n), w.coinbase.tier);
    assert.ok(w.coinbase.tier >= shareFloorTier(h.bits) && w.coinbase.tier <= shareTopTier(h.bits));
  }
  // Every search starts from a fresh random nonce: no two headers share one.
  assert.equal(new Set(all.map((w) => decodeHeader(w.header).nonce)).size, all.length);
  assert.equal(events.filter((e) => e.type === 'block').length, sent.blocks.length);
});

test('a solo miner hashes its search itself: no header it did not send reaches the node', () => {
  // At the top tier a search misses many times before it finds (the rig's default floor tier
  // finds on every hash).
  const { node, miner, sent, run } = rig({ everyMs: 10_000 });
  const asked = new Set();
  const own = node.dag.shareHash;
  node.dag.shareHash = (header) => { asked.add(header.toString('hex')); return own(header); };
  miner.start();
  run(() => sent.blocks.length >= 2);
  miner.stop();
  const given = new Set([...sent.shares, ...sent.blocks].map((w) => w.header.toString('hex')));
  for (const block of sent.blocks) for (const s of [...block.shares, ...block.seats]) given.add(s.header.toString('hex'));
  assert.ok(miner.stats.hashes > given.size, `${miner.stats.hashes} hashes searched, ${given.size} headers sent`);
  for (const h of asked) assert.ok(given.has(h), 'the node was asked for the hash of a header the miner never sent');
});

test('mining stops, and nothing is sent, when a share\'s secret cannot be kept', () => {
  const { node } = devNode({});
  const sent = [];
  const events = [];
  const queue = [];
  let ticks = 0;
  const miner = soloMiner({
    node, peers: { acceptBlock: (b) => { sent.push(b); return node.acceptBlock(b); }, submitShare: (s) => { sent.push(s); return node.submitShare(s); } },
    claimKey: claimKeyTag(claimKeySecret(walletKeys().sk, 0)), hash: devShareHash,
    keep: () => { throw new Error('ENOSPC'); },
    now: () => Number(node.now()), clock: () => (ticks += 1), later: (fn) => queue.push(fn), soon: (fn) => queue.push(fn), onEvent: (e) => events.push(e),
  });
  miner.start();
  for (let i = 0; i < 100_000 && queue.length > 0; i++) queue.shift()();
  assert.equal(miner.running, false);
  assert.equal(sent.length, 0);
  assert.deepEqual(events, [{ type: 'stopped', reason: 'ENOSPC' }]);
});

test('a hash that fails is never taken for a share', () => {
  const { node } = devNode({});
  const sent = [];
  const events = [];
  const queue = [];
  let ticks = 0;
  const miner = soloMiner({
    node, peers: { acceptBlock: (b) => sent.push(b), submitShare: (s) => sent.push(s) },
    claimKey: claimKeyTag(claimKeySecret(walletKeys().sk, 0)), hash: () => Buffer.alloc(32), keep: () => true,
    now: () => Number(node.now()), clock: () => (ticks += 1), later: (fn) => queue.push(fn), soon: (fn) => queue.push(fn), onEvent: (e) => events.push(e),
  });
  miner.start();
  for (let i = 0; i < 1000 && queue.length > 0; i++) queue.shift()();
  assert.equal(sent.length, 0);
  assert.deepEqual(events, [{ type: 'stopped', reason: 'solo_hash_failed' }]);
});

test('what was mined alone is claimed privately: twenty-six slots, one note of the credit less the fee', () => {
  const { node, wallet, cks, kept, matured, miner, run } = rig();
  miner.start();
  // Mine until twenty-six of the miner's own shares are final and under an anchor.
  const mine = () => matured.filter((m) => kept.some((k) => k.commitment.equals(m.commitment)));
  const anchored = () => (node.ledger.newestAnchor() ?? { claimSize: 0 }).claimSize;
  run(() => mine().filter((m) => m.index < anchored()).length >= CLAIM_SLOTS);
  miner.stop();
  const credits = mine().filter((m) => m.index < anchored()).slice(0, CLAIM_SLOTS);
  // The wallet's side: the kept secrets and the claim key's secret, which the node never had.
  const shares = credits.map((m) => ({ share: { cks, s: kept.find((k) => k.commitment.equals(m.commitment)).s, amount: m.amount }, index: m.index }));
  const total = credits.reduce((sum, m) => sum + m.amount, 0n);
  assert.ok(total > 0n);
  const fee = 10n;
  const claim = honestQClaim({ ledger: node.ledger, shares, addr: wallet.address(0).addr, fee });
  assert.equal(claim.tx.nfs.length, CLAIM_SLOTS);
  assert.equal(claim.note.value, total - fee);
  assert.deepEqual(node.submitTx(claim.tx), { ok: true });
  // The miner goes on and the claim is mined: its note is in the chain's note tree.
  const before = node.ledger.tree.size;
  miner.start();
  run(() => node.ledger.tree.size > before);
  miner.stop();
  assert.equal(node.mempool.entries.length, 0);
  assert.ok(node.ledger.tree.done[0].some((leaf) => leaf.equals(claim.tx.cm)), 'the claimed note is on the chain');
  // The same shares cannot be claimed twice.
  const again = honestQClaim({ ledger: node.ledger, shares, addr: wallet.address(1).addr, fee });
  assert.equal(node.submitTx(again.tx).ok, false);
});

test('the shares file: one line a share, the wallet\'s to read, this user\'s alone', () => {
  const dir = mkdtempSync(join(WORK, '.sentinel-shares-'));
  try {
    const path = join(dir, 'solo-shares.jsonl');
    const file = sharesFile(path);
    const a = { s: Buffer.alloc(32, 1), commitment: Buffer.alloc(48, 2), tier: 3, id: Buffer.alloc(48, 4), height: 5 };
    const b = { ...a, s: Buffer.alloc(32, 9), height: 6 };
    assert.equal(file.keep(a), true);
    // On disk at once, before the file is closed.
    assert.equal(readFileSync(path, 'utf8'), shareRecord(a));
    file.keep(b);
    file.close();
    const lines = readFileSync(path, 'utf8').split('\n');
    assert.equal(lines.length, 3);
    assert.deepEqual(JSON.parse(lines[1]), { s: '09'.repeat(32), commitment: '02'.repeat(48), tier: 3, id: '04'.repeat(48), height: 6 });
    if (process.platform !== 'win32') assert.equal(statSync(path).mode & 0o077, 0);
    // Opened again, it is added to, never written over.
    const more = sharesFile(path);
    more.keep(a);
    more.close();
    assert.equal(readFileSync(path, 'utf8').split('\n').length, 4);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
