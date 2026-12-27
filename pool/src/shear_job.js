// A stratum job is the node's own candidate. Block size, claim room, epoch and cutoff are
// read from that node at the moment the job is made. The developer book's share hash is
// named on the job so the miner entry can hash it.
import { devShareHash } from '../../crypto/qr/dev_kit.js';
import { randomBytes } from 'node:crypto';
import { QHEADER_VERSION, encodeHeader } from '../../crypto/qr/block.js';

export function serveNodeFigures(node) {
  const anchor = node.ledger.newestAnchor();
  return {
    blockBytesLimit: node.ledger.blockBytesLimit(),
    claimRoom: anchor ? anchor.claimSize : null,
    epochBlocks: node.ledger.reserve.epochBlocks,
    cutoffBlocks: node.ledger.reserve.cutoffBlocks,
  };
}

function wireVal(v) {
  if (typeof v === 'bigint') return v.toString();
  if (Buffer.isBuffer(v)) return v.toString('hex');
  if (Array.isArray(v)) return v.map(wireVal);
  if (v && typeof v === 'object') {
    const out = {};
    for (const [k, x] of Object.entries(v)) out[k] = wireVal(x);
    return out;
  }
  return v;
}

// Every job made in one minute carries one header time (the Owner's card R4-4): the start of
// the minute, or a millisecond after the parent's time where that is later, the earliest time
// the chain takes. A block the pool finds then tells no login second of the miner that found
// it. Its time is early by up to a minute at the login, and by as long again as the miner keeps
// the job: about two minutes at most in all. A job is not timed a millisecond after its parent
// while the minute's start is later: that would make every block the pool finds read as a
// whole interval early, and the difficulty rule would raise the target's work for it.
export const JOB_TIME_MS = 60_000n;

export function makeJob(node, at = null) {
  const wall = at === null ? node.now() : BigInt(at);
  const minute = wall - (wall % JOB_TIME_MS);
  const timeMs = minute > node.tip.timeMs ? minute : node.tip.timeMs + 1n;
  const made = node.candidate({ timeMs });
  if (!made.ok) return made;
  const job = {
    prev: node.tip.id.toString('hex'),
    bits: made.bits,
    timeMs: timeMs.toString(),
    template: wireVal(made.template),
  };
  if (node.network.shareHash === devShareHash) job.hash = 'dev';
  return {
    ok: true,
    timeMs,
    figures: serveNodeFigures(node),
    job,
    template: made.template,
    // The rest of the block this job is the template of, for a share that turns out to be
    // the block itself (shear_share.js).
    block: { shares: made.shares, seats: made.seats, txs: made.txs, next: made.next },
  };
}

// A login is given the job of the tip from this cache (Owner ruling C-1244 card P1): the node's
// candidate is made once for a tip and shared by the logins on it. The tip is its height and
// id, so a branch of the same height is
// another tip. The job is made by the pool's own clock (tick, each JOB_TICK_MS, shear_login.js),
// at a new tip or at the minute's start (the Owner's card K5-1), when its time changes too, and
// never at a login. A login is given the job made;
// only where the tip or the minute moved since the last tick does it make one, within one
// tick of that public moment. (Cost: a share or transaction that comes within the minute is in
// the pool's jobs up to a minute later.) A job the node could not make, or that threw as it
// was made, is a refusal (its reason, or chain_unread), made again by the clock after
// JOB_RETRY_MS. The fee commitment is not part of it: each connection opens its own
// (shear_login.js).
export const JOB_RETRY_MS = 1_000;
export const JOB_TICK_MS = 50;

export function jobCache(node, { make = makeJob, now = Date.now } = {}) {
  let key = null;
  let at = 0;
  let job = null;
  // The key of the job due now, and the clock read it is made from (one read: the minute of
  // the key is the minute of the job).
  const due = () => {
    const wall = typeof node.now === 'function' ? BigInt(node.now()) : BigInt(Math.floor(now()));
    const minute = wall - (wall % JOB_TIME_MS);
    return { tip: `${node.height}:${Buffer.from(node.tip.id).toString('hex')}:${minute}`, wall };
  };
  const build = (tip, wall, t) => {
    // Made first: a job that throws leaves none kept, so no old tip's job is given later.
    job = null;
    key = tip;
    at = t;
    let made;
    try {
      made = make(node, wall);
    } catch {
      made = null;
    }
    job = made && typeof made === 'object' ? made : { ok: false, reason: 'chain_unread' };
    return job;
  };
  return {
    // The pool's clock: the job of a new tip or a new minute, and a refusal tried again.
    tick() {
      const { tip, wall } = due();
      const t = now();
      const age = t - at;
      if (job === null || tip !== key || (!job.ok && (age >= JOB_RETRY_MS || age < 0))) return build(tip, wall, t);
      return job;
    },
    // A login's job: the one made.
    current() {
      const { tip, wall } = due();
      if (job === null || tip !== key) return build(tip, wall, now());
      return job;
    },
  };
}

// The pool's own hash check (shear_login.js, after a share it could not hash): one hash of a
// header on its tip with a nonce of its own (so no hash kept from before stands for it), made
// as a share's is. Whether it worked.
export function selfHash(node) {
  try {
    const nonce = randomBytes(8).readBigUInt64LE(0) & 0x00ff_ffff_ffff_ffffn;
    const header = encodeHeader({ version: QHEADER_VERSION, prev: Buffer.from(node.tip.id), bodyRoot: Buffer.alloc(48), timeMs: BigInt(node.tip.timeMs) + 1n, bits: 0, nonce });
    const digest = node.dag.shareHash(header);
    return Buffer.isBuffer(digest) && digest.length === 32 && !digest.every((x) => x === 0);
  } catch {
    return false;
  }
}
