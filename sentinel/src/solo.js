// Shear Sentinel: mining alone on one's own node (--solo; whitepaper sections 5 and 7).
//
// The miner searches the node's own candidate. Every search has a fresh commitment under the
// miner's claim key and starts from a fresh random nonce. A header whose hash meets its tier
// is a share: it goes to the node's peer layer as any miner's share does, on the stem. One
// that also meets the block target is a block, and goes in through the peer layer too. No fee
// is set and no pool commitment is made: a solo share pays no pool.
//
// The node holds the claim key's public tag only. The secret of each share (32 random bytes)
// is written to the shares file, flushed to disk, BEFORE the share or block leaves this
// process: a share whose secret is lost can never be claimed. The file is the miner's own
// (mode 0600) and is what the wallet reads to claim; it never leaves the machine.
import { randomBytes } from 'node:crypto';
import { closeSync, fsyncSync, openSync, writeSync } from 'node:fs';

import { encodeHeader, headerId, bodyRootFrom, QHEADER_VERSION } from '../../crypto/qr/block.js';
import { shareCommit, CLAIM_SLOTS } from '../../crypto/qr/dins.js';
import { blockWork, tierWork, meetsWork, shareFloorTier, shareTopTier, coinbaseDigest } from '../../crypto/qr/share_dag.js';

// How often a rig aims to fill one claim with its own shares: once a day.
export const CLAIM_EVERY_MS = 86_400_000;
// The interval between a miner's own shares that the tier is picked for: a full claim of shares
// (CLAIM_SLOTS) in that time. A rig large enough to leave the floor then sends few, large
// shares. A share's credit follows its work, so the rig is paid the same; every node has
// fewer shares to check, and the rig's claims fill their slots.
export const SHARE_EVERY_MS = Math.floor(CLAIM_EVERY_MS / CLAIM_SLOTS);
// How long the search holds the node's thread before the node's other work gets a turn.
export const SLICE_MS = 40;
// A candidate is made again after this long without a new tip: the transactions and seats
// it holds are then fresh, and so is its time once the minute has turned (jobTime).
export const CANDIDATE_MAX_MS = 15_000;
// How long the miner waits before it asks again when the node gives no candidate.
export const RETRY_MS = 2_000;

// A job's header time is public for good in every share and block, so it says the minute and no
// more. It is the start of the minute of the clock (nowMs, wall, Unix ms), or a millisecond after
// the parent's time where that is later, the earliest time the chain takes. The pool's jobs
// (pool/src/shear_job.js) and the miner service's (miner_service.js) are timed by the same rule. A
// job is not timed a millisecond after its parent while the minute's start is later: that would
// make every block read as a whole interval early, and the difficulty rule would raise the
// target's work for it. The rule rounds the time and does not hide it: a clock that is wrong
// still sets the minute, and whoever asks this node for jobs sees when its minute turns.
export const JOB_TIME_MS = 60_000n;
export function jobTime(nowMs, parentMs) {
  const wall = BigInt(Math.floor(nowMs));
  const minute = wall - (wall % JOB_TIME_MS);
  return minute > parentMs ? minute : parentMs + 1n;
}

// The tier for a steady share interval at this hash rate (whitepaper section 5: "the mining
// software picks the tier that gives it a steady share interval"): the highest tier whose
// expected time is not above the interval, never below the floor and never above the top.
export function pickTier({ floor, top, hashesPerSec, everyMs = SHARE_EVERY_MS }) {
  if (!Number.isInteger(floor) || !Number.isInteger(top) || floor < 0 || top < floor) throw new Error('solo_tier_range');
  if (!(hashesPerSec > 0) || !Number.isFinite(hashesPerSec)) return floor;
  const hashes = (hashesPerSec * everyMs) / 1000;
  let tier = floor;
  while (tier < top && 2 ** (tier + 1) <= hashes) tier += 1;
  return tier;
}

// One line of the shares file: what the wallet needs to claim the share's credit.
export function shareRecord({ s, commitment, tier, id, height }) {
  return `${JSON.stringify({ s: s.toString('hex'), commitment: commitment.toString('hex'), tier, id: id.toString('hex'), height })}\n`;
}

// Append-only, flushed on every line. keep(record): true once the line is on disk.
export function sharesFile(path) {
  const fd = openSync(path, 'a', 0o600);
  return {
    keep(record) {
      writeSync(fd, shareRecord(record));
      fsyncSync(fd);
      return true;
    },
    close: () => closeSync(fd),
  };
}

// node: the QNode. peers: its QPeers. claimKey: the claim key's tag (48 bytes).
// hash(header): the proof-of-work hash, 32 bytes. It is the miner's own way to the hash, not
// the node's (node.dag.shareHash keeps every header it is asked for: a search would fill it).
// keep(record): store a share's secret, durably; it throws when it cannot.
// now(): wall clock, ms. clock(): a steady clock, ms. later(fn, ms) / soon(fn): timers.
// onEvent({ type, ... }): 'share', 'block', 'refused', 'stopped'.
export function soloMiner({
  node, peers, claimKey, keep, hash, now = () => Date.now(), clock = () => performance.now(),
  later = (fn, ms) => setTimeout(fn, ms), soon = (fn) => setImmediate(fn), onEvent = () => {}, everyMs = SHARE_EVERY_MS,
}) {
  if (!Buffer.isBuffer(claimKey) || claimKey.length !== 48) throw new Error('solo_claim_key');
  if (typeof keep !== 'function') throw new Error('solo_keep');
  if (typeof hash !== 'function') throw new Error('solo_hash');
  let running = false;
  let search = null;
  // The hash rate seen so far: hashes and the time they took.
  const rate = { hashes: 0, ms: 0 };
  const miner = {
    stats: { hashes: 0, shares: 0, blocks: 0, refused: 0 },
    get running() { return running; },
    get hashesPerSec() { return rate.ms > 0 ? (rate.hashes * 1000) / rate.ms : 0; },
    start() {
      if (running) return;
      running = true;
      soon(turn);
    },
    stop() {
      running = false;
      search = null;
    },
  };

  // A new search on the node's tip: a fresh secret, a fresh commitment, a fresh nonce.
  function begin() {
    const tip = node.tip;
    const timeMs = jobTime(now(), tip.timeMs);
    const s = randomBytes(32);
    const commitment = shareCommit(claimKey, s);
    const bits = node.dag.bitsRule(tip, timeMs);
    if (bits === null) return null;
    const tier = pickTier({ floor: shareFloorTier(bits), top: shareTopTier(bits), hashesPerSec: miner.hashesPerSec, everyMs });
    const coinbase = { commitment, tier };
    const made = node.candidate({ timeMs, coinbase });
    if (!made.ok) return null;
    const bodyRoot = bodyRootFrom({ ...made.template, coinbase: coinbaseDigest(coinbase) });
    return {
      tipId: tip.id, height: tip.height + 1, timeMs, bits: made.bits, s, coinbase, made, bodyRoot,
      high: BigInt(tier) << 56n,
      n: BigInt(randomBytes(6).readUIntBE(0, 6)),
      shareWork: tierWork(tier),
      blockWork: blockWork(made.bits),
      since: clock(),
    };
  }

  function found(q, header, isBlock) {
    const id = headerId(header);
    // The secret is on disk before anything is sent. If it cannot be kept, mining stops:
    // a share nobody can claim is work thrown away.
    keep({ s: q.s, commitment: q.coinbase.commitment, tier: q.coinbase.tier, id, height: q.height });
    const wire = { header, coinbase: q.coinbase, template: q.made.template };
    // (Nothing is kept of the check of an own share, which goes to its stem, or of a block that is
    // not taken; one that is taken is kept as any block: QNode.unkept, QNode.keeping.)
    const r = node.unkept(() => (isBlock
      ? node.keeping(() => peers.acceptBlock({ ...wire, shares: q.made.shares, seats: q.made.seats, txs: q.made.txs, next: q.made.next }), (x) => x?.ok === true)
      : peers.submitShare(wire)));
    if (r.ok) {
      if (isBlock) miner.stats.blocks += 1;
      else miner.stats.shares += 1;
      onEvent({ type: isBlock ? 'block' : 'share', id, height: q.height, tier: q.coinbase.tier });
    } else {
      miner.stats.refused += 1;
      onEvent({ type: 'refused', what: isBlock ? 'block' : 'share', reason: r.reason, height: q.height });
    }
  }

  function turn() {
    if (!running) return;
    if (node.halted) {
      running = false;
      onEvent({ type: 'stopped', reason: 'node_halted' });
      return;
    }
    try {
      if (search === null || !search.tipId.equals(node.tip.id) || clock() - search.since > CANDIDATE_MAX_MS) search = begin();
      if (search === null) {
        later(turn, RETRY_MS);
        return;
      }
      const q = search;
      const from = clock();
      let hashes = 0;
      while (clock() - from < SLICE_MS) {
        const header = encodeHeader({ version: QHEADER_VERSION, prev: q.tipId, bodyRoot: q.bodyRoot, timeMs: q.timeMs, bits: q.bits, nonce: q.high | (q.n & 0xffffffffffffn) });
        q.n += 1n;
        const digest = hash(header);
        // A failed hash must never read as a digest: all zeros would meet any target.
        if (!Buffer.isBuffer(digest) || digest.length !== 32 || digest.every((x) => x === 0)) throw new Error('solo_hash_failed');
        hashes += 1;
        if (!meetsWork(digest, q.shareWork)) continue;
        // One commitment, one share: the next search starts anew.
        search = null;
        found(q, header, meetsWork(digest, q.blockWork));
        break;
      }
      rate.hashes += hashes;
      rate.ms += clock() - from;
      miner.stats.hashes += hashes;
    } catch (e) {
      running = false;
      onEvent({ type: 'stopped', reason: String(e?.message ?? e) });
      return;
    }
    soon(turn);
  }

  return miner;
}
