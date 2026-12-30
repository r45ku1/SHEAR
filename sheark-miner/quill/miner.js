// ShearK-Miner on Shear's Quantum-Immune Ledger Locks: mining on a node's miner service
// (sentinel/src/miner_service.js; whitepaper sections 5 and 7).
//
// For each share the miner draws a fresh secret (32 random bytes), makes its commitment under the
// claim key (crypto/qr/dins.js shareCommit), and asks the node for a job built for that
// commitment at the tier it picks. It searches nonces from a random start. A range search looks
// at one shared mark between hashes, and the first nonce that meets the tier ends it. With no
// range search it uses the batch hash. A
// nonce whose hash meets the tier is a share: its secret is kept, durably, BEFORE the nonce is
// sent, since a share whose secret is lost can never be claimed. One secret, one share: the next
// share starts anew. The node tells the miner of every new tip; work on a tip the node has left
// is dropped, not sent. A job is asked for again after CANDIDATE_MAX_MS, so its time and the
// transactions it holds stay fresh.
//
// A hash that fails, or a secret that cannot be kept, stops the miner: hashing on would be work
// thrown away. A node that goes away is dialled again, every retryMs.
//
// The RandomX key of a header is drawn from all of it but the time and the nonce (bytes 4..99
// and 108..111): every share has its own key, and every nonce of one search shares it. So the
// key is set up once for each share and the search is plain hashing on it.
import { randomBytes } from 'node:crypto';
import { encodeHeader, headerId, bodyRootFrom, QHEADER_VERSION } from '../../crypto/qr/block.js';
import { shareCommit } from '../../crypto/qr/dins.js';
import { tierWork, meetsWork, coinbaseDigest } from '../../crypto/qr/share_dag.js';
import { parseMinerLogin } from '../../crypto/qr/miner_login.js';
import { MINER_MSG as M } from '../../sentinel/src/miner_service.js';
import { pickTier, SHARE_EVERY_MS, CANDIDATE_MAX_MS } from '../../sentinel/src/solo.js';
import { endSearch, pumpHashes, searchMark, watchSearch } from './search_mark.js';

// The headers given to the batch hash at once (the addon's own limit is 256).
export const BATCH = 256;
export const RETRY_MS = 2_000;
const NONCE_LOW = (1n << 56n) - 1n;
// One search walks this many nonces, or fewer when the mark is set. It is the largest whole
// number a count can be. The mark, not this count, is what ends a search early.
const SEARCH_NONCES = Number.MAX_SAFE_INTEGER;

// dial(): a promise of a link to the node (quill/link.js dialNode).
// worker: the worker name (crypto/qr/miner_login.js: never an address or a key).
// claimKey: the claim key's tag, 48 bytes. keep(record): store a share's secret, durably; it
// throws when it cannot. hashSearch(header, workHex, count, mark): a promise of one nonce that
// met the target, or a count, while mark is watched between hashes. hashBatch(headers): a promise
// of their proof-of-work hashes, 32 bytes each, in order, used when no range search is given.
// onEvent({ type, ... }): 'share', 'block', 'refused', 'dropped', 'stopped', and
// 'unreached' (a dial failed) or 'lost' (a link ended on a fault), each with its reason.
export function quillMiner({
  dial, worker, claimKey, keep, hashBatch, hashSearch, batch = BATCH, everyMs = SHARE_EVERY_MS, retryMs = RETRY_MS,
  clock = () => performance.now(), onEvent = () => {},
}) {
  if (typeof dial !== 'function') throw new Error('sheark_dial');
  if (!parseMinerLogin({ worker }).ok) throw new Error('sheark_worker');
  if (!Buffer.isBuffer(claimKey) || claimKey.length !== 48) throw new Error('sheark_claim_key');
  if (typeof keep !== 'function') throw new Error('sheark_keep');
  const ranged = typeof hashSearch === 'function';
  if (!ranged && typeof hashBatch !== 'function') throw new Error('sheark_hash');
  if (!Number.isInteger(batch) || batch < 1 || batch > BATCH) throw new Error('sheark_batch');
  let running = false;
  let link = null;
  let tipHeight = null;
  let wake = null;
  let stopMark = null;
  const rate = { hashes: 0, ms: 0 };
  const stats = { hashes: 0, batches: 0, shares: 0, blocks: 0, refused: 0, dropped: 0, dials: 0 };
  const sleep = (ms) => new Promise((r) => {
    const t = setTimeout(() => {
      wake = null;
      r();
    }, ms);
    wake = () => {
      clearTimeout(t);
      wake = null;
      r();
    };
  });
  const fail = (reason) => {
    const e = new Error(reason);
    e.stop = true;
    return e;
  };

  // One search: a fresh secret and commitment, the node's job for it, and nonces until a share,
  // a new tip, or a stale job. Returns when the search is over; throws a stop.
  // The node sends the tip this block led to before the result. The ids match only then.
  function blockFact(l, id, height, tier) {
    const tip = l?.tip;
    const committed = Buffer.isBuffer(id) && tip && Buffer.isBuffer(tip.id) && id.equals(tip.id);
    return {
      type: 'block',
      id,
      height,
      tier,
      phase: committed ? 'committed' : 'committing',
      committedHeight: committed && Number.isInteger(tip.height) ? tip.height : null,
    };
  }

  async function search(l) {
    const tip = l.tip;
    if (tip.reason !== undefined) {
      await sleep(retryMs);
      return;
    }
    const tier = pickTier({ floor: tip.floorTier, top: tip.topTier, hashesPerSec: rate.ms > 0 ? (rate.hashes * 1000) / rate.ms : 0, everyMs });
    const s = randomBytes(32);
    const commitment = shareCommit(claimKey, s);
    l.send({ t: M.getJob, commitment, tier });
    const job = await l.next();
    if (job === null) return;
    if (job.t !== M.job) throw fail('sheark_answer');
    if (job.reason !== undefined) {
      await sleep(retryMs);
      return;
    }
    onEvent({
      type: 'job',
      height: job.height,
      bits: job.bits,
      prev: Buffer.isBuffer(job.prev) ? job.prev.toString('hex') : null,
      timeMs: typeof job.timeMs === 'bigint' ? job.timeMs.toString() : job.timeMs,
      confirm: false,
    });
    const bodyRoot = bodyRootFrom({ ...job.template, coinbase: coinbaseDigest({ commitment, tier }) });
    const work = tierWork(tier);
    const high = BigInt(tier) << 56n;
    let n = BigInt(randomBytes(6).readUIntBE(0, 6));
    const since = clock();
    while (running && l.closed === null) {
      // A new tip, or a job grown old: this search is over.
      if (!l.tip.id.equals(job.prev)) {
        stats.dropped += 1;
        onEvent({ type: 'dropped', height: job.height });
        return;
      }
      if (clock() - since > CANDIDATE_MAX_MS) return;
      if (ranged) {
        const mark = searchMark();
        stopMark = mark;
        const left = CANDIDATE_MAX_MS - (clock() - since);
        const age = setTimeout(() => endSearch(mark), Math.max(0, left));
        const stopWatch = watchSearch(mark, () => !running || l.closed !== null);
        const book = (n) => {
          stats.hashes += n;
          rate.hashes += n;
        };
        const finish = pumpHashes(mark, book);
        const startNonce = high | (n & NONCE_LOW);
        const header = encodeHeader({ version: QHEADER_VERSION, prev: job.prev, bodyRoot, timeMs: job.timeMs, bits: job.bits, nonce: startNonce });
        const from = clock();
        rate.runningFrom = from;
        let found;
        let hashes = null;
        try {
          found = await hashSearch(header, work.toString(16), SEARCH_NONCES, mark);
          hashes = found != null && Number.isSafeInteger(found.hashes) && found.hashes >= 0 ? found.hashes : null;
        } catch {
          throw fail('sheark_hash_failed');
        } finally {
          clearTimeout(age);
          stopWatch();
          finish(hashes);
          if (stopMark === mark) stopMark = null;
          rate.runningFrom = null;
        }
        if (hashes === null) throw fail('sheark_hash_failed');
        rate.ms += clock() - from;
        stats.batches += 1;
        if (found.nonce == null) {
          n += BigInt(hashes);
          continue;
        }
        let nonce;
        try {
          nonce = BigInt(found.nonce);
        } catch {
          throw fail('sheark_hash_failed');
        }
        if ((nonce >> 56n) !== BigInt(tier)) throw fail('sheark_hash_failed');
        const digest = Buffer.isBuffer(found.digest) ? found.digest : null;
        // A failed hash must never read as a digest: all zeros would meet any target.
        if (!digest || digest.length !== 32 || digest.every((x) => x === 0) || !meetsWork(digest, work)) throw fail('sheark_hash_failed');
        if (!l.tip.id.equals(job.prev)) {
          stats.dropped += 1;
          onEvent({ type: 'dropped', height: job.height });
          return;
        }
        const hit = Buffer.from(header);
        hit.writeBigUInt64LE(nonce, 112);
        const id = headerId(hit);
        try {
          keep({ s, commitment, tier, id, height: job.height });
        } catch (e) {
          throw fail(String(e?.message ?? e));
        }
        l.send({ t: M.share, job: job.id, nonce });
        const r = await l.next();
        if (r === null) return;
        if (r.t !== M.result) throw fail('sheark_answer');
        if (r.kind === 1 || r.kind === 2) {
          if (r.kind === 2) stats.blocks += 1;
          else stats.shares += 1;
          onEvent(r.kind === 2 ? blockFact(l, id, job.height, tier) : { type: 'share', id, height: job.height, tier });
        } else {
          stats.refused += 1;
          onEvent({ type: 'refused', reason: Buffer.isBuffer(r.reason) ? r.reason.toString('latin1') : 'unknown', height: job.height });
        }
        return;
      }
      const headers = [];
      for (let i = 0; i < batch; i++, n++) {
        headers.push(encodeHeader({ version: QHEADER_VERSION, prev: job.prev, bodyRoot, timeMs: job.timeMs, bits: job.bits, nonce: high | (n & NONCE_LOW) }));
      }
      const from = clock();
      const digests = await hashBatch(headers);
      rate.hashes += headers.length;
      rate.ms += clock() - from;
      stats.hashes += headers.length;
      stats.batches += 1;
      if (!Array.isArray(digests) || digests.length !== headers.length) throw fail('sheark_hash_failed');
      let hit = -1;
      for (let i = 0; i < digests.length; i++) {
        const d = digests[i];
        // A failed hash must never read as a digest: all zeros would meet any target.
        if (!Buffer.isBuffer(d) || d.length !== 32 || d.every((x) => x === 0)) throw fail('sheark_hash_failed');
        if (hit < 0 && meetsWork(d, work)) hit = i;
      }
      if (hit < 0) continue;
      // The node left this tip while the batch was hashed: the share would be stale.
      if (!l.tip.id.equals(job.prev)) {
        stats.dropped += 1;
        onEvent({ type: 'dropped', height: job.height });
        return;
      }
      const header = headers[hit];
      const id = headerId(header);
      try {
        keep({ s, commitment, tier, id, height: job.height });
      } catch (e) {
        throw fail(String(e?.message ?? e));
      }
      l.send({ t: M.share, job: job.id, nonce: high | ((n - BigInt(batch) + BigInt(hit)) & NONCE_LOW) });
      const r = await l.next();
      if (r === null) return;
      if (r.t !== M.result) throw fail('sheark_answer');
      if (r.kind === 1 || r.kind === 2) {
        if (r.kind === 2) stats.blocks += 1;
        else stats.shares += 1;
        onEvent(r.kind === 2 ? blockFact(l, id, job.height, tier) : { type: 'share', id, height: job.height, tier });
      } else {
        stats.refused += 1;
        onEvent({ type: 'refused', reason: Buffer.isBuffer(r.reason) ? r.reason.toString('latin1') : 'unknown', height: job.height });
      }
      return;
    }
  }

  async function run() {
    while (running) {
      let l = null;
      try {
        stats.dials += 1;
        l = await dial();
      } catch (e) {
        // A node away, or not yet up: no fault of the miner's. Told, and dialled again.
        onEvent({ type: 'unreached', reason: String(e?.message ?? e) });
        if (running) await sleep(retryMs);
        continue;
      }
      try {
        link = l;
        l.send({ t: M.login, worker: Buffer.from(worker, 'latin1') });
        if ((await l.firstTip()) === null) throw new Error('closed');
        if (typeof l.watchTip === 'function') l.watchTip(() => endSearch(stopMark));
        while (running && l.closed === null) {
          tipHeight = l.tip.height;
          await search(l);
        }
        if (running && l.closed !== null) onEvent({ type: 'lost', reason: String(l.closed) });
      } catch (e) {
        if (e?.stop) {
          running = false;
          l?.close();
          link = null;
          onEvent({ type: 'stopped', reason: e.message });
          return;
        }
        onEvent({ type: 'lost', reason: String(e?.message ?? e) });
      }
      l?.close();
      link = null;
      if (running) await sleep(retryMs);
    }
  }

  return {
    stats,
    get running() {
      return running;
    },
    // The height of the latest tip the node told of.
    get tipHeight() {
      return link?.tip?.height ?? tipHeight;
    },
    get hashesPerSec() {
      let ms = rate.ms;
      if (rate.runningFrom != null) ms += Math.max(0, clock() - rate.runningFrom);
      return ms > 0 ? (rate.hashes * 1000) / ms : 0;
    },
    start() {
      if (running) return;
      running = true;
      run();
    },
    stop() {
      running = false;
      endSearch(stopMark);
      link?.close();
      wake?.();
    },
  };
}
