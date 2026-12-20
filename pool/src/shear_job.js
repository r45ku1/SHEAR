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

export function makeJob(node) {
  // A header's time is the clock's, and after its parent's, as a solo miner's search is timed
  // (sentinel/src/solo.js). A job timed a millisecond after its parent would make every block
  // the pool finds read as a whole interval early, and the difficulty rule would raise the
  // target's work for it though the blocks came on time.
  const wall = node.now();
  const timeMs = wall > node.tip.timeMs ? wall : node.tip.timeMs + 1n;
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
