// ShearK-Miner on Shear's Quantum-Immune Ledger Locks: mining on a pool (`shear-k --pool`;
// the pool's miner port is pool/src/shear_login.js).
//
// The miner logs in with one line, its worker name and nothing else, and the pool answers with
// one job: the pool's node's own candidate. For each search the miner draws a fresh secret (32
// random bytes), makes its commitment under the claim key (crypto/qr/dins.js shareCommit) and
// puts it in the coinbase of that job, at the tier it picks: what it mines is claimed by the
// wallet of that claim key and by nobody else, the pool included. A nonce whose hash meets the
// tier is a share: its secret is kept, durably, BEFORE the share is sent, since a share whose
// secret is lost can never be claimed. One secret, one share.
//
// A pool gives one job to a login. So the next job is asked for on a new connection, and the
// old one is closed only once the new one has its job: the worker stays connected. A job is
// left after jobMaxMs without a share, so its time and what it holds stay fresh; the pool tells
// no tips, and a share on a tip the chain has left is answered `share_stale`.
//
// A hash that fails, or a secret that cannot be kept, stops the miner: hashing on would be work
// thrown away. A pool that is away, or still syncing, is dialled again, every retryMs.
import net from 'node:net';
import tls from 'node:tls';
import { createHash, randomBytes } from 'node:crypto';
import { closeSync, existsSync, fchmodSync, fsyncSync, openSync, writeSync } from 'node:fs';
import { dirname } from 'node:path';
import { QHEADER_VERSION, TEMPLATE_KEYS, bodyRootFrom, encodeHeader } from '../../crypto/qr/block.js';
import { shareCommit } from '../../crypto/qr/dins.js';
import { coinbaseDigest, encodeCoinbase, meetsWork, shareFloorTier, shareTopTier, tierWork, POOL_FEE_RATES_BPS } from '../../crypto/qr/share_dag.js';
import { parseMinerLogin } from '../../crypto/qr/miner_login.js';
import { pickTier, SHARE_EVERY_MS, CANDIDATE_MAX_MS } from '../../sentinel/src/solo.js';

// The headers given to the batch hash at once (the addon's own limit is 256).
export const BATCH = 256;
export const DIAL_MS = 20_000;
export const REPLY_MS = 30_000;
export const RETRY_MS = 5_000;
// The longest line the pool may answer with: a job is a few hundred bytes.
const LINE_MAX = 65_536;
const NONCE_LOW = (1n << 56n) - 1n;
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
// hashBatch(headers): a promise of their proof-of-work hashes, 32 bytes each, in order.
// onEvent({ type, ... }): 'share', 'stale', 'refused', 'stopped', and 'unreached' (no job was
// given) or 'lost' (the pool hung up), each with its reason; and 'fee' ({ feeBps }) when the
// pool's fee for a share is first known (also when it is none), and when it changes. A pool whose fee
// is above what the dial allows stops the miner: 'stopped', reason `pool_fee`, with the
// pool's `feeBps`. No event holds the claim key, a secret or a commitment.
// onAccepted({ s, commitment, reply }): told of every share the pool took, with the pool's
// answer; what it does never stops or delays the mining (its faults are its own).
export function poolMiner({
  dial, claimKey, keep, hashBatch, batch = BATCH, everyMs = SHARE_EVERY_MS, jobMaxMs = CANDIDATE_MAX_MS, retryMs = RETRY_MS,
  clock = () => performance.now(), onEvent = () => {}, onAccepted = null,
}) {
  if (typeof dial !== 'function') throw new Error('sheark_dial');
  if (!Buffer.isBuffer(claimKey) || claimKey.length !== 48) throw new Error('sheark_claim_key');
  if (typeof keep !== 'function') throw new Error('sheark_keep');
  if (typeof hashBatch !== 'function') throw new Error('sheark_hash');
  if (!Number.isInteger(batch) || batch < 1 || batch > BATCH) throw new Error('sheark_batch');
  let running = false;
  let seat = null;
  let wake = null;
  let ended = Promise.resolve();
  // The fee of the last job that was mined, in basis points; null before the first.
  let feeSeen = null;
  const rate = { hashes: 0, ms: 0 };
  const stats = { hashes: 0, batches: 0, shares: 0, stale: 0, refused: 0, dials: 0 };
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
  // A job of the developer book names the developer hash: SHA-256 of the header (the same as
  // devShareHash of the developer kit, which is test code and is never loaded by this program;
  // a packed miner does not carry it). A share DAG refuses that hash on any other book.
  const devBatch = async (headers) => headers.map((h) => createHash('sha256').update(h).digest());

  // One search on one job: a fresh secret and commitment, and nonces until a share or until
  // the job is old. Returns when the search is over; throws a stop, or the pool's loss.
  async function search(l) {
    const { job } = l;
    const hash = job.dev ? devBatch : hashBatch;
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
    const bodyRoot = bodyRootFrom({ ...job.template, coinbase: coinbaseDigest(coinbase) });
    const work = tierWork(tier);
    const high = BigInt(tier) << 56n;
    let n = BigInt(randomBytes(6).readUIntBE(0, 6));
    const since = clock();
    while (running) {
      if (l.closed) throw new Error('closed');
      if (clock() - since > jobMaxMs) return;
      const headers = [];
      for (let i = 0; i < batch; i++, n++) {
        headers.push(encodeHeader({ version: QHEADER_VERSION, prev: job.prev, bodyRoot, timeMs: job.timeMs, bits: job.bits, nonce: high | (n & NONCE_LOW) }));
      }
      const from = clock();
      let digests;
      try {
        digests = await hash(headers);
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
        if (hit < 0 && meetsWork(d, work)) hit = i;
      }
      if (hit < 0) continue;
      if (!running) return;
      try {
        keep({ s, commitment });
      } catch (e) {
        throw fail(String(e?.message ?? e));
      }
      const reply = await l.submit(Buffer.concat([headers[hit], encodeCoinbase(coinbase)]));
      if (reply !== null && reply.ok === true) {
        stats.shares += 1;
        onEvent({ type: 'share', tier });
        if (onAccepted !== null) {
          try {
            Promise.resolve(onAccepted({ s, commitment, reply })).catch(() => {});
          } catch {
            // Its faults are its own.
          }
        }
      } else if (reasonOf(reply, '') === 'share_stale') {
        stats.stale += 1;
        onEvent({ type: 'stale' });
      } else {
        stats.refused += 1;
        onEvent({ type: 'refused', reason: reasonOf(reply, 'no_answer') });
      }
      return;
    }
  }

  // A seat, or null: why there is none is told, once for the caller to say.
  async function take() {
    try {
      stats.dials += 1;
      return await dial();
    } catch (e) {
      // A refusal that dialling again would not change ends the mining.
      if (e?.stop) {
        running = false;
        onEvent({ type: 'stopped', reason: String(e.message), ...(Number.isInteger(e.feeBps) ? { feeBps: e.feeBps } : {}) });
        return null;
      }
      onEvent({ type: 'unreached', reason: String(e?.message ?? e) });
      return null;
    }
  }

  async function run() {
    while (running) {
      if (seat === null) {
        seat = await take();
        if (seat === null) {
          if (running) await sleep(retryMs);
          continue;
        }
        if (!running) break;
      }
      try {
        await search(seat);
      } catch (e) {
        seat.close();
        seat = null;
        if (e?.stop) {
          running = false;
          onEvent({ type: 'stopped', reason: e.message });
          return;
        }
        onEvent({ type: 'lost', reason: String(e?.message ?? e) });
        if (running) await sleep(retryMs);
        continue;
      }
      // The next job on a new connection; then the old one goes.
      const next = running ? await take() : null;
      seat.close();
      seat = next;
      if (seat === null && running) await sleep(retryMs);
    }
    seat?.close();
    seat = null;
  }

  return {
    stats,
    get running() {
      return running;
    },
    get hashesPerSec() {
      return rate.ms > 0 ? (rate.hashes * 1000) / rate.ms : 0;
    },
    start() {
      if (running) return;
      running = true;
      ended = run().catch(() => {});
    },
    // A promise of the miner being idle: a share on its way when it was stopped has been
    // answered and counted by then.
    stop() {
      running = false;
      wake?.();
      return ended;
    },
  };
}
