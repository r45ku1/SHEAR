// A stratum job is the node's own candidate. Block size, claim room, epoch and cutoff are
// read from that node at the moment the job is made. The developer book's share hash is
// named on the job so the miner entry can hash it.
import { devShareHash } from '../../crypto/qr/dev_kit.js';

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

// Every job made in one minute carries one header time: the start of the minute, or a
// millisecond after the parent's time where that is later, the earliest time the chain takes. A
// solo miner's jobs are timed so too (sentinel/src/solo.js jobTime). A job is not timed a
// millisecond after its parent while the minute's start is later: that would make every block the
// pool finds read as a whole interval early, and the difficulty rule would raise the target's
// work for it.
export const JOB_TIME_MS = 60_000n;

export function makeJob(node) {
  const wall = node.now();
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
