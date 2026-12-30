// ShearK-Miner on Shear's Quantum-Immune Ledger Locks: mining on a pool (`shear-k --pool`;
// the pool's miner port is pool/src/shear_login.js).
//
// The miner logs in with one line, its worker name and nothing else, and the pool answers with
// one job: the pool's node's own candidate. For each search the miner draws a fresh secret (32
// random bytes), makes its commitment under the claim key (crypto/qr/dins.js shareCommit) and
// puts it in the coinbase of that job, at the tier it picks: what it mines is claimed by the
// wallet of that claim key and by nobody else, the pool included. A nonce whose hash meets the
// tier is a share: its secret is kept, durably, BEFORE the share is sent, since a share whose
// secret is lost can never be claimed. One secret, one share. A range search, when one is
// given, looks at one shared mark between hashes. Every event that ends that search sets the
// mark in one place, and the first nonce that meets the tier is the one share. With no range search, the batch
// hash is used. A developer job keeps its own hash.
//
// A pool gives one job to a login. So the next job is asked for on a new connection, and the
// old one is closed only once the new one has its job (and every share sent on it has its
// answer): the worker stays connected. A pool's job changes only at a new tip or at the start
// of a minute (JOB_MINUTE_MS; the job's time is the minute's start), so a job is kept until
// its minute is over on the miner's clock, or a new tip is known: the miner's own
// block taken, or a share answered `share_stale` (the pool tells no tips). The next job is
// dialled while the job is still hashed, and a share's answer is waited for while the hashing
// goes on. A job with a fee takes one share (its pool commitment pays one); a job with none
// takes a share for each fresh secret, one waiting for its answer at a time.
//
// A dial for the next job that gives no seat leaves the live one mining: its shares are good
// while their parent is in the chain's last SHARE_VALID_BLOCKS blocks (crypto/qr/share_dag.js
// shareBefore), and it is left once a share on it is answered `share_stale`, or once it is
// older than those blocks take (jobLifeMs). It is dialled again every retryMs.
//
// A hash that fails, or a secret that cannot be kept, stops the miner: hashing on would be work
// thrown away. A pool that is away, or still syncing, is dialled again, every retryMs.
import net from 'node:net';
import tls from 'node:tls';
import { createHash, randomBytes } from 'node:crypto';
import { closeSync, existsSync, fchmodSync, fsyncSync, openSync, writeSync } from 'node:fs';
import { dirname } from 'node:path';
import { QHEADER_VERSION, TEMPLATE_KEYS, bodyRootFrom, encodeHeader, headerId } from '../../crypto/qr/block.js';
import { shareCommit } from '../../crypto/qr/dins.js';
import { blockWork, coinbaseDigest, encodeCoinbase, meetsWork, shareFloorTier, shareTopTier, tierWork, POOL_FEE_RATES_BPS, SHARE_VALID_BLOCKS } from '../../crypto/qr/share_dag.js';
import { BLOCK_INTERVAL_MS } from '../../crypto/qr/difficulty.js';
import { parseMinerLogin } from '../../crypto/qr/miner_login.js';
import { pickTier, SHARE_EVERY_MS } from '../../sentinel/src/solo.js';
import { endSearch, pumpHashes, searchMark, watchSearch } from './search_mark.js';

// The headers given to the batch hash at once (the addon's own limit is 256).
export const BATCH = 256;
export const DIAL_MS = 20_000;
export const REPLY_MS = 30_000;
export const RETRY_MS = 5_000;
// The pool's job minute: a job is made at a new tip or at a minute's start of the pool's clock.
export const JOB_MINUTE_MS = 60_000;
// The next minute's job is asked for this long after the minute's start on the miner's clock,
// so a clock a little ahead of the pool's is not given the minute's old job again.
export const MINUTE_SLACK_MS = 2_000;
// How long a job may be mined with no newer one had: about as long as the last
// SHARE_VALID_BLOCKS blocks, which its parent must be in, take at the chain's block interval.
export const JOB_LIFE_MS = SHARE_VALID_BLOCKS * Number(BLOCK_INTERVAL_MS);
// The longest line the pool may answer with: a job is a few hundred bytes.
const LINE_MAX = 65_536;
const NONCE_LOW = (1n << 56n) - 1n;
// One search walks this many nonces, or fewer when the mark is set. It is the largest whole
// number a count can be. The mark, not this count, is what ends a search early.
const SEARCH_NONCES = Number.MAX_SAFE_INTEGER;
const U64_MAX = (1n << 64n) - 1n;
const ZERO48 = Buffer.alloc(48);
const REASON = /^[a-z0-9_]{1,40}$/;

// One line of the shares file: the secret and its commitment, which is all a claim needs. It
// is the wallet's short form (wallet/lib/qr/qr_mined_shares.dart), read as it is written.
export function poolShareLine({ s, commitment }) {
  if (!Buffer.isBuffer(s) || s.length !== 32 || !Buffer.isBuffer(commitment) || commitment.length !== 48) throw new Error('sheark_share_record');
  return `${JSON.stringify({ s: s.toString('hex'), commitment: commitment.toString('hex') })}\n`;
}

function syncFolder(dir) {
  const fd = openSync(dir, 'r');
  try {
    fsyncSync(fd);
  } finally {
    closeSync(fd);
  }
}

// The shares file: owner-only, append-only, one write a line and flushed on every line.
// A file that was there keeps the rights it had unless they are set, so they are set; a
// new file's folder is synced once, so the file's name is on disk before a secret is in
// it. (Windows has neither: its files take their rights from the folder.)
// keep(record): true once the line is on disk; it throws when it is not.
export function poolSharesFile(path, { syncDir = syncFolder } = {}) {
  const fresh = !existsSync(path);
  const fd = openSync(path, 'a', 0o600);
  try {
    if (process.platform !== 'win32') {
      fchmodSync(fd, 0o600);
      if (fresh) syncDir(dirname(path));
    }
  } catch (e) {
    closeSync(fd);
    throw e;
  }
  return {
    keep(record) {
      const line = Buffer.from(poolShareLine(record), 'utf8');
      if (writeSync(fd, line) !== line.length) throw new Error('sheark_share_write');
      fsyncSync(fd);
      return true;
    },
    close: () => closeSync(fd),
  };
}

const hex48 = (v) => (typeof v === 'string' && /^[0-9a-f]{96}$/.test(v) ? Buffer.from(v, 'hex') : null);
function u64(v) {
  if (typeof v === 'number' && Number.isSafeInteger(v) && v >= 0) return BigInt(v);
  if (typeof v === 'string' && /^(0|[1-9][0-9]{0,19})$/.test(v)) {
    const n = BigInt(v);
    if (n <= U64_MAX) return n;
  }
  return null;
}

// The most a pool may take of a share unless the miner's owner says less: the chain's top rate.
export const MAX_FEE_DEFAULT_BPS = 200;

// The job of a login answer, in the node's own types; it throws on any other shape.
function jobOf(job) {
  if (!job || typeof job !== 'object' || !job.template || typeof job.template !== 'object') throw new Error('pool_job');
  const prev = hex48(job.prev);
  const timeMs = u64(job.timeMs);
  if (prev === null || timeMs === null || !Number.isInteger(job.bits)) throw new Error('pool_job');
  if (job.hash !== undefined && job.hash !== 'dev' && job.hash !== 'shear') throw new Error('pool_job');
  const template = {};
  for (const key of TEMPLATE_KEYS) {
    const raw = job.template[key];
    const value = hex48(raw) ?? u64(raw);
    if (value === null) throw new Error('pool_job');
    template[key] = value;
  }
  // The pool's fee for a share of this job, and the pool commitment it is paid under: a
  // rate the chain has with a commitment, or neither. A job that names none takes none.
  const feeBps = job.feeBps === undefined ? 0 : job.feeBps;
  if (feeBps !== 0 && !POOL_FEE_RATES_BPS.includes(feeBps)) throw new Error('pool_job');
  const poolCommitment = job.poolCommitment === undefined ? ZERO48 : hex48(job.poolCommitment);
  if (poolCommitment === null || (feeBps === 0) !== poolCommitment.equals(ZERO48)) throw new Error('pool_job');
  // A developer book names its own hash on the job; every other job is ShearHash.
  return { prev, timeMs, bits: job.bits, template, dev: job.hash === 'dev', feeBps, poolCommitment };
}

// The next line the pool sends, or null when it sends none in time or hangs up.
function lineOf(socket, ms) {
  return new Promise((resolve) => {
    let buf = Buffer.alloc(0);
    const done = (v) => {
      clearTimeout(timer);
      socket.off('data', onData);
      socket.off('close', onClose);
      resolve(v);
    };
    const timer = setTimeout(() => done(null), ms);
    function onData(chunk) {
      buf = Buffer.concat([buf, chunk]);
      const nl = buf.indexOf(0x0a);
      if (nl >= 0) done(buf.subarray(0, nl).toString('utf8'));
      else if (buf.length > LINE_MAX) done(null);
    }
    function onClose() {
      done(null);
    }
    socket.on('data', onData);
    socket.on('close', onClose);
  });
}

function parsed(text) {
  if (text === null) return null;
  try {
    const msg = JSON.parse(text);
    return msg && typeof msg === 'object' && !Array.isArray(msg) ? msg : null;
  } catch {
    return null;
  }
}
const reasonOf = (msg, other) => (msg && typeof msg.reason === 'string' && REASON.test(msg.reason) ? msg.reason : other);

// Log in on a pool's miner port. worker: the worker name (crypto/qr/miner_login.js: never an
// address or a key). book: the book the miner is on; a pool of another book is refused.
// A promise of a seat: { job, submit(bytes), close(), closed }. submit sends one share and
// gives the pool's answer, or null when none came. It rejects with the reason there is no job:
// `pool_syncing` and the pool's other refusals as it says them, `pool_book`, `pool_job`,
// `pool_login` (no answer), `dial_timeout`, or the socket's own fault.
// tls: connect with TLS. The pool's certificate is checked against the host's name, and a
// connection whose certificate does not check gives no job and sends nothing. No ALPN is
// offered: a pool's edge tells a miner from a browser by that. ca: for tests.
// maxFeeBps: the most the pool may take of a share, in basis points; unless it is given,
// the most any pool may take. A pool whose job names more gives no seat: it rejects with `pool_fee`, the
// pool's fee on the error (`feeBps`), marked a stop (the fee is the pool's standing
// answer, and the owner's to allow: dialling again would change nothing).
export function dialPool({ host, port, worker, book, timeoutMs = DIAL_MS, replyMs = REPLY_MS, tls: secure = false, ca = null, maxFeeBps = MAX_FEE_DEFAULT_BPS }) {
  return new Promise((resolve, reject) => {
    const began = Date.now();
    if (!parseMinerLogin({ worker }).ok) {
      reject(new Error('pool_worker'));
      return;
    }
    const socket = secure
      ? tls.connect({ host, port, rejectUnauthorized: true, ...(net.isIP(host) === 0 ? { servername: host } : {}), ...(ca === null ? {} : { ca }) })
      : net.connect(port, host);
    let settled = false;
    let closed = false;
    const end = (err, seat) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      if (err) {
        socket.destroy();
        reject(err);
      } else {
        resolve(seat);
      }
    };
    const timer = setTimeout(() => end(new Error('dial_timeout')), timeoutMs);
    socket.on('error', (e) => end(new Error(typeof e?.code === 'string' ? e.code : 'pool_unreached')));
    socket.on('close', () => {
      closed = true;
    });
    socket.once(secure ? 'secureConnect' : 'connect', async () => {
      const answer = lineOf(socket, timeoutMs);
      socket.write(`${JSON.stringify({ worker })}\n`);
      const msg = parsed(await answer);
      if (msg === null) return end(new Error('pool_login'));
      if (msg.ok !== true) return end(new Error(reasonOf(msg, 'pool_login')));
      if (msg.book !== book) return end(new Error('pool_book'));
      let job;
      try {
        job = jobOf(msg.job);
      } catch {
        return end(new Error('pool_job'));
      }
      if (job.feeBps > maxFeeBps) {
        const above = new Error('pool_fee');
        above.feeBps = job.feeBps;
        above.stop = true;
        return end(above);
      }
      return end(null, {
        job,
        answerMs: Date.now() - began,
        get closed() {
          return closed;
        },
        async submit(bytes) {
          const reply = lineOf(socket, replyMs);
          socket.write(bytes);
          return parsed(await reply);
        },
        close() {
          socket.end(() => socket.destroy());
        },
      });
    });
  });
}

// dial(): a promise of a seat on the pool (dialPool). claimKey: the claim key's tag, 48 bytes.
// keep(record): store a share's secret ({ s, commitment }), durably; it throws when it cannot.
// hashSearch(header, workHex, count, mark): a promise of one nonce that met the target, or a
// count, while mark is watched between hashes. hashBatch(headers): a promise of their
// proof-of-work hashes, 32 bytes each, in order, used when no range search is given. A
// developer job uses neither: it hashes with its own hash.
// onEvent({ type, ... }): 'share', 'stale', 'refused', 'stopped', and 'unreached' (no job was
// given) or 'lost' (the pool hung up), each with its reason; 'expired' when a job mined with
// no newer one had is left at jobLifeMs (its parent may have left the chain's last blocks);
// and 'fee' ({ feeBps }) when the
// pool's fee for a share is first known (also when it is none), and when it changes. A pool whose fee
// is above what the dial allows stops the miner: 'stopped', reason `pool_fee`, with the
// pool's `feeBps`. No event holds the claim key, a secret or a commitment.
// onAccepted({ s, commitment, reply }): told of every share the pool took, with the pool's
// answer; what it does never stops or delays the mining (its faults are its own).
// wall(): the miner's clock, in ms since 1970, for the pool's minute (minuteMs, read
// minuteSlackMs late); clock(): a steady clock in ms, for the hash rate and a job's age.
export function poolMiner({
  dial, claimKey, keep, hashBatch, hashSearch, batch = BATCH, everyMs = SHARE_EVERY_MS, retryMs = RETRY_MS,
  minuteMs = JOB_MINUTE_MS, minuteSlackMs = MINUTE_SLACK_MS, jobLifeMs = JOB_LIFE_MS,
  clock = () => performance.now(), wall = () => Date.now(), onEvent = () => {}, onAccepted = null,
}) {
  if (typeof dial !== 'function') throw new Error('sheark_dial');
  if (!Buffer.isBuffer(claimKey) || claimKey.length !== 48) throw new Error('sheark_claim_key');
  if (typeof keep !== 'function') throw new Error('sheark_keep');
  const ranged = typeof hashSearch === 'function';
  if (!ranged && typeof hashBatch !== 'function') throw new Error('sheark_hash');
  if (!Number.isInteger(batch) || batch < 1 || batch > BATCH) throw new Error('sheark_batch');
  let running = false;
  // Whether this run's 'stopped' is told: it is told once.
  let told = false;
  let wake = null;
  let ended = Promise.resolve();
  // The fee of the last job that was mined, in basis points; null before the first.
  let feeSeen = null;
  // The seat whose job is hashed, or null; and every seat not closed yet: the live one, and
  // those left whose shares still wait for their answers.
  let live = null;
  const open = new Set();
  // The dial on its way, or null; and what it gave that is not taken up yet ({ seat, n }).
  let dialing = null;
  let given;
  let dialsBegun = 0;
  // The dials begun before the miner's own block was taken: their jobs may be of the tip before.
  let tipDials = 0;
  // No dial is begun for retryMs after one that gave no seat, or after a seat was lost.
  let held = false;
  let holdTimer = null;
  // The answers of the share that was the miner's own block: the next job is asked for once
  // they are in, so it is a job of that block's tip.
  let afterBlock = null;
  const rate = { hashes: 0, ms: 0 };
  const stats = { hashes: 0, batches: 0, shares: 0, stale: 0, refused: 0, dials: 0 };
  // Until woken: by a dial that ends, by the end of a hold, by an answer, or by stop().
  const nap = () => new Promise((r) => {
    wake = () => {
      wake = null;
      r();
    };
  });
  const fail = (reason) => {
    const e = new Error(reason);
    e.stop = true;
    return e;
  };
  const halt = (reason, more = {}) => {
    running = false;
    endSearch(live?.mark);
    for (const l of open) endSearch(l.mark);
    if (!told) {
      told = true;
      onEvent({ type: 'stopped', reason, ...more });
    }
    wake?.();
  };
  // A dial that gave no seat is tried again after retryMs, including while a search is still hashing.
  const hold = () => {
    held = true;
    clearTimeout(holdTimer);
    holdTimer = setTimeout(() => {
      held = false;
      holdTimer = null;
      if (running && dialing === null && given === undefined && (live === null || (live.ended === null && due(live)))) begin();
      wake?.();
    }, retryMs);
  };
  const minuteOf = (ms) => Math.floor((ms - minuteSlackMs) / minuteMs);
  // A job is due to change when its minute is over, or when it may be of the tip before the
  // miner's own block.
  const due = (l) => l.redo || minuteOf(wall()) !== l.minute;
  // A job of the developer book names the developer hash: SHA-256 of the header (the same as
  // devShareHash of the developer kit, which is test code and is never loaded by this program;
  // a packed miner does not carry it). A share DAG refuses that hash on any other book.
  const devBatch = async (headers) => headers.map((h) => createHash('sha256').update(h).digest());

  // A seat taken up: its job, the minute it was had in, and the shares sent on it, one after
  // another (`chain`; `pending` of them not answered yet).
  function adopt(seat, n) {
    const l = { seat, job: seat.job, minute: minuteOf(wall()), since: clock(), redo: n <= tipDials, search: null, mark: null, ended: null, refused: false, pending: 0, chain: Promise.resolve() };
    open.add(l);
    const job = seat.job;
    const told = {
      type: 'job',
      prev: Buffer.isBuffer(job?.prev) ? job.prev.toString('hex') : null,
      confirm: n > tipDials,
    };
    if (Number.isInteger(job?.bits)) told.bits = job.bits;
    if (typeof job?.timeMs === 'bigint') told.timeMs = job.timeMs.toString();
    else if (job?.timeMs != null) told.timeMs = String(job.timeMs);
    if (typeof seat.answerMs === 'number' && Number.isFinite(seat.answerMs)) told.answerMs = seat.answerMs;
    onEvent(told);
    return l;
  }

  // A seat left: nothing more is hashed on it, and it is closed once its shares have their answers.
  function retire(l, why) {
    if (l.ended === null) l.ended = why;
    endSearch(l.mark);
    l.chain = l.chain.then(() => {
      if (open.delete(l)) l.seat.close();
    });
    return l.chain;
  }

  // A share found on seat l: sent once the share before it on that seat has its answer, and its
  // secret kept first. One that is not sent (the miner was stopped, or the seat's job was left
  // on a refused share, or the pool hung up) keeps no secret.
  function send(l, share) {
    l.pending += 1;
    l.chain = l.chain.then(async () => {
      try {
        if (!running || l.refused || l.seat.closed) return;
        try {
          keep({ s: share.s, commitment: share.commitment });
        } catch (e) {
          halt(String(e?.message ?? e));
          return;
        }
        let reply = null;
        try {
          reply = await l.seat.submit(share.bytes);
        } catch {
          reply = null;
        }
        answered(l, share, reply);
      } finally {
        l.pending -= 1;
        wake?.();
      }
    });
  }

  function answered(l, share, reply) {
    if (reply !== null && reply.ok === true) {
      stats.shares += 1;
      onEvent({ type: 'share', tier: share.tier });
      // The pool's answer says the share was taken. It is not the chain's tip. A block stays
      // at "Sentinels committing" until a later job's prev is this block's id.
      if (share.block) onEvent({ type: 'block', phase: 'committing', id: share.id });
      if (onAccepted !== null) {
        try {
          Promise.resolve(onAccepted({ s: share.s, commitment: share.commitment, reply })).catch(() => {});
        } catch {
          // Its faults are its own.
        }
      }
      // The miner's own block: the chain is on it now.
      if (share.block) tipDials = dialsBegun;
      return;
    }
    if (reasonOf(reply, '') === 'share_stale') {
      stats.stale += 1;
      onEvent({ type: 'stale' });
    } else {
      stats.refused += 1;
      onEvent({ type: 'refused', reason: reasonOf(reply, 'no_answer') });
    }
    // The job is left, as a refused share has always left it: nothing more is sent on it.
    // (`share_stale`: its parent is no longer in the chain's last blocks.)
    const liveJob = l === live && l.ended === null;
    l.refused = true;
    if (l.ended === null) l.ended = 'refused';
    // The job is left, so the next one is asked for while this search is still returning.
    if (liveJob && running && dialing === null && !held) begin();
    endSearch(l.mark);
  }

  // A fresh search on a job: a fresh secret and commitment, at the tier the hash rate gives.
  function searchOf(job) {
    const floor = shareFloorTier(job.bits);
    const tier = pickTier({ floor, top: Math.max(floor, shareTopTier(job.bits)), hashesPerSec: rate.ms > 0 ? (rate.hashes * 1000) / rate.ms : 0, everyMs });
    const s = randomBytes(32);
    const commitment = shareCommit(claimKey, s);
    // The pool's fee as the job names it, which the dial held to what the owner allows:
    // the share pays it under the job's own pool commitment, or names none.
    if (job.feeBps !== feeSeen) {
      feeSeen = job.feeBps;
      onEvent({ type: 'fee', feeBps: job.feeBps });
    }
    const coinbase = { commitment, tier, feeBps: job.feeBps, poolCommitment: job.poolCommitment };
    return {
      hash: job.dev ? devBatch : hashBatch, tier, s, commitment, coinbase,
      bodyRoot: bodyRootFrom({ ...job.template, coinbase: coinbaseDigest(coinbase) }),
      work: tierWork(tier), high: BigInt(tier) << 56n, n: BigInt(randomBytes(6).readUIntBE(0, 6)),
    };
  }

  // One nonce range on the live job. The threads look at one shared mark between hashes.
  // A stop or a new job sets that mark. The first nonce that meets the tier is kept, then sent.
  async function stepRange(l, q) {
    const { job } = l;
    const lifeLeft = jobLifeMs - (clock() - l.since);
    if (!(lifeLeft > 0)) return;
    const mark = searchMark();
    l.mark = mark;
    const minuteLeft = (l.minute + 1) * minuteMs + minuteSlackMs - wall();
    const left = minuteLeft > 0 ? Math.min(minuteLeft, lifeLeft) : lifeLeft;
    const delay = Math.min(left, 2_147_483_647);
    const age = delay > 0 && Number.isFinite(delay) ? setTimeout(() => endSearch(mark), delay) : null;
    const stopWatch = watchSearch(mark, () => !running || l.seat.closed || l.refused || l.ended !== null);
    const book = (n) => {
      stats.hashes += n;
      rate.hashes += n;
    };
    const finish = pumpHashes(mark, book);
    const startNonce = q.high | (q.n & NONCE_LOW);
    const header = encodeHeader({ version: QHEADER_VERSION, prev: job.prev, bodyRoot: q.bodyRoot, timeMs: job.timeMs, bits: job.bits, nonce: startNonce });
    const from = clock();
    rate.runningFrom = from;
    let found;
    let hashes = null;
    try {
      found = await hashSearch(header, q.work.toString(16), SEARCH_NONCES, mark);
      hashes = found != null && Number.isSafeInteger(found.hashes) && found.hashes >= 0 ? found.hashes : null;
    } catch {
      throw fail('sheark_hash_failed');
    } finally {
      if (age !== null) clearTimeout(age);
      stopWatch();
      finish(hashes);
      if (l.mark === mark) l.mark = null;
      rate.runningFrom = null;
    }
    if (hashes === null) throw fail('sheark_hash_failed');
    rate.ms += clock() - from;
    stats.batches += 1;
    if (found.nonce == null) {
      q.n += BigInt(hashes);
      return;
    }
    let nonce;
    try {
      nonce = BigInt(found.nonce);
    } catch {
      throw fail('sheark_hash_failed');
    }
    if ((nonce >> 56n) !== BigInt(q.tier)) throw fail('sheark_hash_failed');
    const digest = Buffer.isBuffer(found.digest) ? found.digest : null;
    // A failed hash must never read as a digest: all zeros would meet any target.
    if (!digest || digest.length !== 32 || digest.every((x) => x === 0) || !meetsWork(digest, q.work)) throw fail('sheark_hash_failed');
    // What came meanwhile (an answer, a dial, a stop) is seen to between searches.
    await new Promise((r) => setImmediate(r));
    if (!running || l.refused) return;
    // One secret, one share: the next search has its own.
    l.search = null;
    const block = meetsWork(digest, blockWork(job.bits));
    const hit = Buffer.from(header);
    hit.writeBigUInt64LE(nonce, 112);
    const id = block ? headerId(hit).toString('hex') : null;
    send(l, { s: q.s, commitment: q.commitment, tier: q.tier, block, id, bytes: Buffer.concat([hit, encodeCoinbase(q.coinbase)]) });
    if (l.ended !== null) return;
    if (block) l.ended = 'block';
    else if (job.feeBps !== 0) l.ended = 'spent';
  }

  // One batch of nonces on the live job; a share it finds is sent (not waited for). Throws a stop.
  // A range search, when one is given, is used instead, except on a developer job.
  async function step(l) {
    const { job } = l;
    if (l.search === null) l.search = searchOf(job);
    const q = l.search;
    if (ranged && !job.dev) return stepRange(l, q);
    const headers = [];
    for (let i = 0; i < batch; i++, q.n++) {
      headers.push(encodeHeader({ version: QHEADER_VERSION, prev: job.prev, bodyRoot: q.bodyRoot, timeMs: job.timeMs, bits: job.bits, nonce: q.high | (q.n & NONCE_LOW) }));
    }
    const from = clock();
    let digests;
    try {
      digests = await q.hash(headers);
    } catch {
      throw fail('sheark_hash_failed');
    }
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
      if (hit < 0 && meetsWork(d, q.work)) hit = i;
    }
    // What came meanwhile (an answer, a dial, a stop) is seen to between batches.
    await new Promise((r) => setImmediate(r));
    if (hit < 0 || !running || l.refused) return;
    // One secret, one share: the next search has its own.
    l.search = null;
    const block = meetsWork(digests[hit], blockWork(job.bits));
    const id = block ? headerId(headers[hit]).toString('hex') : null;
    send(l, { s: q.s, commitment: q.commitment, tier: q.tier, block, id, bytes: Buffer.concat([headers[hit], encodeCoinbase(q.coinbase)]) });
    if (l.ended !== null) return;
    // After the miner's own block the chain is on another tip; a job with a fee takes one
    // share, since its pool commitment pays one (pool/src/shear_share.js admit).
    if (block) l.ended = 'block';
    else if (job.feeBps !== 0) l.ended = 'spent';
  }

  // A seat, or null: why there is none is told, once for the caller to say.
  async function take() {
    try {
      stats.dials += 1;
      return await dial();
    } catch (e) {
      // A refusal that dialling again would not change ends the mining.
      if (e?.stop) {
        halt(String(e.message), Number.isInteger(e.feeBps) ? { feeBps: e.feeBps } : {});
        return null;
      }
      onEvent({ type: 'unreached', reason: String(e?.message ?? e) });
      return null;
    }
  }

  function begin() {
    const n = ++dialsBegun;
    dialing = take().then((seat) => {
      dialing = null;
      // No seat: try again after retryMs, while the live search keeps hashing.
      if (seat === null) {
        if (running) hold();
        wake?.();
        return;
      }
      given = { seat, n };
      // A new job is here: the search on the job before it ends, and nothing found after is sent.
      if (live !== null) endSearch(live.mark);
      wake?.();
    });
  }

  // What the dial gave: a seat is moved to at once, and the one before goes once its shares
  // have their answers; with none, the live seat (if any) is mined on, and the next dial
  // waits retryMs.
  function takeUp() {
    if (given === undefined) return;
    const { seat, n } = given;
    given = undefined;
    if (seat === null) {
      if (running) hold();
      return;
    }
    if (!running) {
      seat.close();
      return;
    }
    if (live !== null) retire(live, 'replaced');
    live = adopt(seat, n);
  }

  async function run() {
    while (running) {
      takeUp();
      if (live !== null && live.ended === null) {
        if (live.seat.closed) {
          live.ended = 'closed';
          onEvent({ type: 'lost', reason: 'closed' });
          // As with no seat: the next dial waits retryMs, unless one is on its way.
          if (dialing === null) hold();
        } else if (clock() - live.since > jobLifeMs) {
          // No newer job for as long as its parent's window takes: its shares would most likely
          // be answered share_stale, so it is not mined on.
          live.ended = 'old';
          onEvent({ type: 'expired' });
        }
      }
      if (live !== null && live.ended !== null) {
        const answers = retire(live, live.ended);
        if (live.ended === 'block') afterBlock = answers;
        live = null;
      }
      if (!running) break;
      if (live === null) {
        if (afterBlock !== null) {
          const answers = afterBlock;
          afterBlock = null;
          await answers;
          continue;
        }
        if (dialing === null && !held) begin();
        if (given === undefined) await nap();
        continue;
      }
      // The next job is dialled while this one is hashed.
      if (dialing === null && !held && due(live)) begin();
      // A share waits for its answer while the hash goes on; one more found meanwhile is sent
      // after it, and the hash waits only while both are on their way.
      if (live.pending >= 2) {
        await live.chain;
        continue;
      }
      try {
        await step(live);
      } catch (e) {
        if (e?.stop) {
          halt(e.message);
          break;
        }
        onEvent({ type: 'lost', reason: String(e?.message ?? e) });
        if (live.ended === null) live.ended = 'lost';
        if (dialing === null) hold();
      }
    }
    // Stopped: the dial on its way ends (its seat is closed), and every share sent has its answer.
    while (dialing !== null) await dialing;
    takeUp();
    if (live !== null) retire(live, 'stopped');
    live = null;
    afterBlock = null;
    clearTimeout(holdTimer);
    holdTimer = null;
    held = false;
    await Promise.all([...open].map((l) => l.chain));
  }

  return {
    stats,
    get running() {
      return running;
    },
    get hashesPerSec() {
      let ms = rate.ms;
      if (rate.runningFrom != null) ms += Math.max(0, clock() - rate.runningFrom);
      return ms > 0 ? (rate.hashes * 1000) / ms : 0;
    },
    start() {
      if (running) return;
      running = true;
      told = false;
      ended = run().catch(() => {});
    },
    // A promise of the miner being idle: a share on its way when it was stopped has been
    // answered and counted by then.
    stop() {
      running = false;
      endSearch(live?.mark);
      for (const l of open) endSearch(l.mark);
      wake?.();
      return ended;
    },
  };
}
