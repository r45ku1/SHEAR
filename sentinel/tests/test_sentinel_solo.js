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

// ---- The time in a job's header ----
//
// It is public for good in every share and block, so it says the minute and no more: the start of
// the minute of the node's clock, or a millisecond after the parent's time where that is later.

const MINUTE = 60_000;
const HOUR = 1_800_003_600_000;

// The time in every header the miner searches, and in what it sends, when it mines one share or
// block on a parent of time `parentMs` with a clock that reads `wallMs`.
function stamp(wallMs, parentMs) {
  const { node } = devNode({ genesisTimeMs: BigInt(parentMs), clock: { ms: BigInt(wallMs) } });
  const queue = [];
  const sent = [];
  const times = new Set();
  const refused = [];
  let ticks = 0;
  const take = (accept) => (wire) => {
    sent.push(decodeHeader(wire.header).timeMs);
    const r = accept(wire);
    if (!r.ok) refused.push(r.reason);
    return r;
  };
  const miner = soloMiner({
    node, claimKey: claimKeyTag(claimKeySecret(walletKeys().sk, 0)), keep: () => true,
    peers: { acceptBlock: take((b) => node.acceptBlock(b)), submitShare: take((s) => node.submitShare(s)) },
    hash: (header) => {
      times.add(decodeHeader(header).timeMs);
      return devShareHash(header);
    },
    now: () => wallMs, clock: () => (ticks += 1), later: (fn) => queue.push(fn), soon: (fn) => queue.push(fn),
  });
  miner.start();
  for (let i = 0; sent.length === 0 && i < 10_000 && queue.length > 0; i++) queue.shift()();
  miner.stop();
  assert.equal(sent.length, 1, 'the miner found one');
  assert.deepEqual(refused, [], 'and its node took it');
  assert.deepEqual([...times], sent, 'every header of the search has the one time');
  return Number(sent[0]);
}

test('a solo job is timed at the start of the minute of the node\'s clock', () => {
  const parent = HOUR - 90_000;
  for (const into of [0, 1, 17_123, 29_999, 30_000, 30_001, 59_999]) assert.equal(stamp(HOUR + into, parent), HOUR, `${into} ms into the minute`);
  assert.equal(stamp(HOUR + MINUTE, parent), HOUR + MINUTE, 'the next minute');
  assert.equal(stamp(HOUR - 1, parent), HOUR - MINUTE, 'the minute before');
});

test('three machines whose clocks differ by seconds inside one minute time their solo jobs alike', () => {
  const at = HOUR + 20_456;
  assert.deepEqual([0, 3_100, -7_700].map((off) => stamp(at + off, HOUR - 90_000)), [HOUR, HOUR, HOUR]);
});

test('a solo job on a parent at or after the minute\'s start is timed a millisecond after the parent', () => {
  for (const parent of [HOUR, HOUR + 1, HOUR + 41_000]) assert.equal(stamp(HOUR + 45_678, parent), parent + 1);
  // A parent just before the minute's start is not later than it.
  assert.equal(stamp(HOUR + 45_678, HOUR - 1), HOUR);
  // A parent ahead of this node's clock.
  assert.equal(stamp(HOUR + 45_678, HOUR + 50_000), HOUR + 50_001);
});

test('several solo blocks in one minute count up by a millisecond from its start, whatever the clock reads', () => {
  const { node, clock } = devNode({ genesisTimeMs: BigInt(HOUR - 90_000), clock: { ms: BigInt(HOUR + 5_000) } });
  const queue = [];
  const blocks = [];
  let ticks = 0;
  const miner = soloMiner({
    node, claimKey: claimKeyTag(claimKeySecret(walletKeys().sk, 0)), keep: () => true, hash: devShareHash,
    peers: {
      submitShare: (s) => node.submitShare(s),
      acceptBlock: (b) => {
        const r = node.acceptBlock(b);
        assert.equal(r.ok, true, r.reason);
        blocks.push(Number(decodeHeader(b.header).timeMs));
        clock.ms += 7_321n;
        return r;
      },
    },
    now: () => Number(clock.ms), clock: () => (ticks += 1), later: (fn) => queue.push(fn), soon: (fn) => queue.push(fn),
  });
  miner.start();
  for (let i = 0; blocks.length < 9; i++) {
    assert.ok(i < 100_000 && queue.length > 0, 'the miner goes on');
    queue.shift()();
  }
  miner.stop();
  // At 5, 12.3, ... 56.2 seconds: one minute. The ninth, at 63.6 seconds, is in the next.
  assert.deepEqual(blocks, [0, 1, 2, 3, 4, 5, 6, 7, MINUTE].map((ms) => HOUR + ms));
});

test('a solo search made again on the same tip is timed by the minute it is made in', () => {
  const { node, clock } = devNode({ genesisTimeMs: BigInt(HOUR - 90_000), clock: { ms: BigInt(HOUR + 5_000) } });
  const queue = [];
  const events = [];
  let steady = 0;
  let last = null;
  const miner = soloMiner({
    node, claimKey: claimKeyTag(claimKeySecret(walletKeys().sk, 0)), keep: () => true,
    // (A developer chain takes any hash for a share: none is kept, so the tip stands.)
    peers: { acceptBlock: () => ({ ok: false, reason: 'not_kept' }), submitShare: () => ({ ok: false, reason: 'not_kept' }) },
    hash: (header) => {
      last = Number(decodeHeader(header).timeMs) - HOUR;
      return Buffer.alloc(32, 0xff);
    },
    now: () => Number(clock.ms), clock: () => (steady += 1), later: (fn) => queue.push(fn), soon: (fn) => queue.push(fn),
    onEvent: (e) => events.push(e),
  });
  miner.start();
  const times = [];
  for (let i = 0; i < 9; i++) {
    last = null;
    queue.shift()();
    assert.deepEqual(events.filter((e) => e.type === 'stopped'), []);
    times.push(last);
    // The next turn makes the search again: this one is over, and is past CANDIDATE_MAX_MS.
    clock.ms += 15_001n;
    steady += 15_001;
  }
  miner.stop();
  // At 5, 20, 35, 50, 65, 80, 95, 110 and 125 seconds.
  assert.deepEqual(times, [0, 0, 0, 0, MINUTE, MINUTE, MINUTE, MINUTE, 2 * MINUTE]);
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

test('nothing is kept of the check of a found block that is not taken, and one that is taken is kept as any block is', () => {
  for (const taken of [false, true]) {
    let made = 0;
    const { node } = devNode({ shareHash: (header) => {
      made += 1;
      return devShareHash(header);
    } });
    const queue = [];
    let ticks = 0;
    let found = null;
    const miner = soloMiner({
      node, claimKey: claimKeyTag(claimKeySecret(walletKeys().sk, 0)), hash: devShareHash, keep: () => true,
      peers: {
        submitShare: (share) => node.submitShare(share),
        acceptBlock: (block) => {
          found = block;
          // (Not taken: its header is checked, and then it is refused.)
          if (taken) return node.acceptBlock(block);
          assert.equal(node.checkHeader(block.header).ok, true);
          return { ok: false, reason: 'refused_after_its_check' };
        },
      },
      now: () => Number(node.now()), clock: () => (ticks += 1), later: (fn) => queue.push(fn), soon: (fn) => queue.push(fn),
    });
    miner.start();
    for (let i = 0; found === null; i++) {
      assert.ok(i < 100_000 && queue.length > 0, 'the miner goes on');
      queue.shift()();
    }
    miner.stop();
    made = 0;
    node.dag.shareHash(found.header);
    assert.equal(made, taken ? 0 : 1, taken ? 'taken' : 'not taken');
  }
});
