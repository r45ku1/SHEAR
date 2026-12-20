/**
 * Reference model of the whitepaper's DINS settlement rule (section 5), for the site tests only. It is not node code:
 * no DINS settlement code exists in this repo yet (roadmap rows R135 and R152). The model states the paper's rule in
 * the smallest exact form, so the tests can check the paper's claims about it.
 *
 * - A share has a miner and a tier; its work is 2^tier units. Shares enter the credited-work stream in DAG order, so
 *   every unit of work has a position in the stream.
 * - The averaged window (owner ruling, 21 Nov 2026, replacing the window edge at the last committed share): a block's
 *   header is its finder's own share, at the tier the finder committed to, and enters the stream after every share the
 *   block's DAG root commits, so every other share ends before the block. The block pays the average of the windows of
 *   N = k x 2^bits units ending after each unit of the finder's own share (W = 2^tier windows, each weighted 1/W), each
 *   at one rate per unit of work. The units of the finder's share that the block's windows do not yet cover are
 *   credited by later blocks' windows, never lost: the finder's share is the one share that straddles a block's end. A
 *   share that straddles a window's start is credited per unit, for its units inside that window. The rule takes no
 *   hash and no caller-supplied position, so every node that sees the same DAG roots and headers finds the same windows.
 *   Why the average: the hash that finds a block is drawn by hashrate, so its share is size-biased toward large tiers;
 *   a window snapped to an edge of that share pays a miner more or less than solo (38/81 or 115/216 where solo pays
 *   1/2). The two snap rules stay in the model as named alternatives (RULES), used only by the tests that show this.
 * - The header law (lane round on a0bce6de, following the ruling's "the finder's own share (the block header, at its
 *   committed tier)"): the block target is checked on the same share hash as the share tier (findsBlock), and no tier
 *   is above the block target, so the hash that finds a block is always a share at its finder's committed tier. It is
 *   counted once, as the header: never also as an ordinary share, by its commitment or by its id.
 * - One binding rule (lane round on 225f53d1): every share carries its own fresh hiding commitment to its miner's claim
 *   key, inside its ShearHash input (shearHash), so a new commitment is new work and one result cannot be ground under
 *   fresh commitments; a share meets its tier on that one hash, and a block is a share whose same hash also meets the
 *   block target. After each share the miner draws a fresh commitment, as it does a fresh nonce (mineTemplate), so no
 *   two shares carry one. A share with no commitment, or with one already seen, is refused, so a share hash entered
 *   again under a new id is refused too.
 * - Every block's coinbase carries a hiding commitment to the finder's claim key: the winning share's own commitment,
 *   inside the block's share hash (so a pool that swapped in its own key would have no block); a block without one,
 *   or without its committed tier, is refused, and a commitment already seen is refused. The finder
 *   claims its own share through it like a share's credit; while a window is not yet full, the block's own proof of
 *   work counts as the missing work and is credited to that share (the fill). A winning share mined through a pool
 *   pays that pool's fee like any share (lane round on a78207bc, WEB P3-1): settleBlock takes its committed fee rate and
 *   fee-key commitment (`finderFee`, `finderFeeCommitment`).
 * - The share's tier, and any pool fee rate with its fee-key commitment, sit in the coinbase beside its commitment, so
 *   they are inside the same share hash (lane round on a78207bc, Supply P3-7): a hash cannot be presented again at
 *   another tier, and no fee can be added to it afterwards. A pool miner draws a fresh commitment to the pool's claim
 *   key for every share, as it does its own (PA P2-23), and gives the pool its opening with the share.
 * - A block's total is its pot and levy (`R`) plus its hash bonus, less its own size penalty, plus its share of
 *   earlier penalties being released. The hash bonus is `bonus` per unit of the share work its DAG root commits for
 *   the first time: its shares and the previous block's header share, which the next DAG root commits (it keeps its one
 *   position in the credited work), so a header's bonus is paid once, in the next block. A penalty is taken from the
 *   oversized block's own total and released into the next `release` blocks' totals in equal whole-rho parts, the
 *   remainder in the last of them, never burned.
 * - A share may commit to a pool's fee rate from the chain's public list (at most 2%) and to the pool's claim key; the
 *   fee is taken out of that share's credit, never added on top: the miner claims the credit less the fee and the
 *   pool claims the fee under its own key. A fee-paying share without a fee-key commitment, or with one already
 *   seen, is refused, so the pool's fee is never stranded.
 * - Credit is never deferred: every share is credited by the windows that cover it when each block settles. Only a
 *   claim waits: a block holds at most `claimsPerBlock` claims, a claim beyond that waits for a later block, and the
 *   credit it collects is unchanged. The settle result names credit only, never which claim takes which entry.
 * - Claims: each share carries a hiding commitment to its miner's claim key (made with the share's own commitment
 *   secret). A claim covers eight slots: for each share it claims, a nullifier (tag) fixed by the claim key and that
 *   share's own commitment secret, and a dummy tag from the separate dummy generator in every unused slot (the dummy
 *   rules are checked in dummy_model.mjs). A tag already seen is refused, so no share is claimed twice, and a miner can
 *   make as many claims under one claim key as it needs. A share is claimed once its credit is final (no later window
 *   can reach it), since its one tag can be shown only once; the finder's own share likewise.
 *
 * Amounts are exact BigInt values. Credit is in units of 1/(N x D) rho, where D = 2^maxTier makes every 1/W weight
 * whole (a block's total R rho is R x N x D units); claim amounts are in units of 1/(N x D x FEE_DEN) rho, so the fee
 * split is exact too. Nothing rounds.
 */
import { createHash, randomBytes } from 'node:crypto';

/** Fee rates are parts of FEE_DEN; the paper caps a pool fee at 2%. */
export const FEE_DEN = 10000n;
export const FEE_CAP = 200n;
/** A claim always covers twenty-six share slots. */
export const CLAIM_SLOTS = 26;

const h = (...parts) => {
  const x = createHash('sha256');
  for (const p of parts) x.update(String(p)).update('\x00');
  return x.digest('hex');
};

/** The hiding commitment a share carries: to the claim key, made with the share's own commitment secret. */
export function commitShare(keySecret, secret) {
  if (!keySecret || !secret) throw new Error('dins model: a commitment needs the claim key and the share secret');
  return h('dins-commit', keySecret, secret);
}

/** The nullifier a claim shows for one share: fixed by the claim key and that share's own commitment secret. */
export function shareTag(keySecret, secret) {
  if (!keySecret || !secret) throw new Error('dins model: a tag needs the claim key and the share secret');
  return h('dins-tag', keySecret, secret);
}

/** A dummy slot's tag: computed from the separate dummy generator with a fresh secret (x J in the circuit, never a
 * free random value), so it cannot be made to equal a real tag. */
function dummyTag() {
  return h('dins-dummy', randomBytes(32).toString('hex'));
}

/**
 * The share hash: the ShearHash of the share's header, as a 256-bit number. A share is a candidate block header whose
 * coinbase carries the share's commitment to its miner's claim key, under the header's transaction root, so the
 * commitment is inside the RandomX input: a new commitment is a new hash, new work, and one result cannot be ground
 * under fresh commitments. The coinbase also carries the share's tier and any pool fee rate and fee-key commitment, so
 * they are inside the same hash: a hash cannot be presented again at another tier, nor a fee added afterwards (Supply
 * P3-7). Modelled as one hash over the template, the nonce, the commitment, the tier, the fee rate and the fee-key
 * commitment.
 */
export function shearHash({ template, nonce, commitment, tier, fee = 0n, feeCommitment } = {}) {
  if (!commitment) throw new Error('dins model: a share hash needs the share header with its commitment inside');
  if (!template || nonce === undefined) throw new Error('dins model: a share hash needs the share header: its template and nonce');
  if (!Number.isInteger(tier) || tier < 0) throw new Error('dins model: a share hash needs the share header with its tier inside');
  if (typeof fee !== 'bigint' || fee < 0n) throw new Error('dins model: a fee rate is a BigInt >= 0');
  if (fee > 0n && !feeCommitment) throw new Error("dins model: a fee-paying share carries its fee-key commitment to the pool's claim key");
  return BigInt(`0x${h('dins-shearhash', template, nonce, commitment, tier, fee, fee > 0n ? feeCommitment : '')}`);
}

/**
 * The header law: one share hash is checked against the share's tier and against the block target. A tier-t share
 * meets 2^-t of the hash range (work 2^t units) and the block target 2^-bits of it, and no tier is above the block
 * target, so a hash that finds a block always meets its tier: the block-finding hash is its finder's share. A presented
 * `hash` must be the ShearHash of the header as presented, its tier, fee rate and commitment inside, so a hash
 * re-presented under another commitment, at another tier or with another fee rate does not verify.
 * Returns { share, block, hash }.
 */
export function findsBlock(chain, { tier, template, nonce, commitment, fee = 0n, feeCommitment, hash }) {
  if (!Number.isInteger(tier) || tier < 0) throw new Error('dins model: a tier is a whole number >= 0');
  if (tier > chain.bits) throw new Error('dins model: a tier sits at or below the block target');
  if (!chain.feeRates.includes(fee)) throw new Error('dins model: a fee rate comes from the public list');
  const v = shearHash({ template, nonce, commitment, tier, fee, feeCommitment });
  if (hash !== undefined && BigInt(hash) !== v) throw new Error('dins model: the share hash is the ShearHash of its header, its tier, fee rate and commitment inside; this hash is not');
  const meets = (t) => v >> BigInt(256 - t) === 0n;
  return { share: meets(tier), block: meets(chain.bits), hash: v };
}

/**
 * A miner's search on one template (the miner side, for the tests). Before every search the miner draws a fresh nonce
 * and a fresh commitment to its claim key (a fresh commitment secret; seeded here so the tests repeat), puts the
 * commitment into the template's coinbase and hashes the header. Every hash that meets its tier is a share under its own
 * commitment; the first that also meets the block target is the block, whose finder commitment is that winning
 * share's own. After each share it finds, the miner draws a fresh commitment for the next search, as it does a fresh
 * nonce, so no two shares on one template carry the same commitment. Stops at the block or after `tries` searches.
 * A pool miner (`pool`: { key, fee }, the pool's claim key and its fee rate from the public list) also draws a fresh
 * commitment to the pool's claim key for every search, from a fresh fee secret it gives the pool with the share, so no
 * two of its shares carry the same fee-key commitment either (PA P2-23).
 * Returns { shares, block }: the shares that did not find the block, each { id, miner, tier, commitment, secret,
 * fee, feeCommitment, feeSecret, template, nonce, hash } (the id is the share hash; the fee fields only for a pool
 * miner), and the block (null when none was found), { id, finderTier, finderCommitment, secret, finderFee,
 * finderFeeCommitment, feeSecret, template, nonce, hash }.
 */
export function mineTemplate(chain, { miner, keySecret, template, tier, tries, pool }) {
  if (!keySecret || !template) throw new Error('dins model: a search needs the claim key and the template');
  if (!Number.isInteger(tries) || tries < 1) throw new Error('dins model: a search makes at least one try');
  if (pool !== undefined && (!pool.key || typeof pool.fee !== 'bigint' || pool.fee <= 0n)) throw new Error("dins model: a pool search names the pool's claim key and its fee rate");
  const shares = [];
  for (let i = 0; i < tries; i++) {
    const secret = h('dins-fresh-secret', keySecret, template, i);
    const nonce = h('dins-fresh-nonce', keySecret, template, i);
    const commitment = commitShare(keySecret, secret);
    const feeSecret = pool ? h('dins-fresh-fee-secret', keySecret, template, i) : undefined;
    const fees = pool ? { fee: pool.fee, feeCommitment: commitShare(pool.key, feeSecret) } : {};
    const r = findsBlock(chain, { tier, template, nonce, commitment, ...fees });
    if (!r.share) continue;
    const id = r.hash.toString(16).padStart(64, '0');
    if (r.block) {
      const finderFees = pool ? { finderFee: fees.fee, finderFeeCommitment: fees.feeCommitment, feeSecret } : {};
      return { shares, block: { id, finderTier: tier, finderCommitment: commitment, secret, ...finderFees, template, nonce, hash: r.hash } };
    }
    shares.push({ id, miner, tier, commitment, secret, ...fees, ...(pool ? { feeSecret } : {}), template, nonce, hash: r.hash });
  }
  return { shares, block: null };
}

/**
 * The settlement rules. AVERAGED is the paper's rule and the default; the two snap rules are the alternatives the owner
 * ruling rejected, kept only so the tests can show they miss solo: ENDS_BEFORE_FINDER ends the one window where the
 * finder's own share starts (the share is paid by later blocks; the round-17 rule gives the same expected figures),
 * FINDER_CLOSES ends it where the finder's own share ends.
 */
export const RULES = Object.freeze({
  AVERAGED: 'averaged',
  ENDS_BEFORE_FINDER: 'window-ends-before-finder-share',
  FINDER_CLOSES: 'finder-share-closes-window',
});

/**
 * A chain with block target 2^bits units and a credit window of k blocks' target work. `feeRates` is the public
 * list of pool fee rates (parts of FEE_DEN); `release` is the number of later blocks a size penalty is released over;
 * `claimsPerBlock` is how many claims one block has room for; `maxTier` is the top of the public tier ladder (it sets
 * the averaging scale D = 2^maxTier); `rule` is one of RULES; `bonus` is the hash bonus in rho per unit of share work.
 */
export function newChain({ bits, k, feeRates = [0n], release, claimsPerBlock = Infinity, maxTier = 16, rule = RULES.AVERAGED, bonus = 0n }) {
  if (!Number.isInteger(bits) || bits < 0 || !Number.isInteger(k) || k < 1) throw new Error('dins model: bits >= 0 and k >= 1');
  if (typeof bonus !== 'bigint' || bonus < 0n) throw new Error('dins model: the hash bonus is a BigInt >= 0 per unit of share work');
  for (const f of feeRates) if (typeof f !== 'bigint' || f < 0n || f > FEE_CAP) throw new Error('dins model: a fee rate is a BigInt from 0 to 2%');
  if (release !== undefined && (!Number.isInteger(release) || release < 1)) throw new Error('dins model: release >= 1 block');
  if (claimsPerBlock !== Infinity && (!Number.isInteger(claimsPerBlock) || claimsPerBlock < 1)) throw new Error('dins model: a block has room for at least one claim');
  if (!Number.isInteger(maxTier) || maxTier < 0) throw new Error('dins model: maxTier is a whole number >= 0');
  if (!Object.values(RULES).includes(rule)) throw new Error('dins model: no such settlement rule');
  return {
    bits, k, N: BigInt(k) << BigInt(bits), D: 1n << BigInt(maxTier), maxTier, rule, feeRates: [...feeRates], release, claimsPerBlock, bonus,
    height: 0, units: 0n, position: 0n, stream: [], shares: new Map(), releases: new Map(), tags: new Set(), claimsThisBlock: 0,
    commitments: new Set(), feeCommitments: new Set(), lastHeader: null,
  };
}

/** Work of a share of the given tier, in units. */
export function tierWork(tier) {
  if (!Number.isInteger(tier) || tier < 0) throw new Error('dins model: a tier is a whole number >= 0');
  return 1n << BigInt(tier);
}

const SETTLE_ARGS = new Set(['shares', 'R', 'finder', 'finderTier', 'finderCommitment', 'finderFee', 'finderFeeCommitment', 'penalty']);

/** A share's fee rate from the public list; a fee-paying share carries a fee-key commitment never seen before. */
function checkFee(chain, fee, feeCommitment, seen) {
  if (!chain.feeRates.includes(fee)) throw new Error('dins model: a fee rate comes from the public list');
  if (fee === 0n) return;
  if (!feeCommitment) throw new Error("dins model: a fee-paying share carries its own fee-key commitment to the pool's claim key; a share without one is refused");
  if (seen.has(feeCommitment) || chain.feeCommitments.has(feeCommitment)) throw new Error('dins model: a fee-key commitment is made afresh for every share; one seen before is refused');
  seen.add(feeCommitment);
}

/** A tier on the public ladder and at or below the block target. */
function checkTier(chain, tier) {
  tierWork(tier);
  if (tier > chain.maxTier) throw new Error('dins model: a tier is on the public ladder');
  if (tier > chain.bits) throw new Error('dins model: a tier sits at or below the block target');
}

/** Append one share to the credited-work stream, after every share already in it (checked by settleBlock first). */
function enter(chain, s, fee) {
  if (chain.shares.has(s.id)) throw new Error('dins model: a share enters the DAG once');
  if (!chain.feeRates.includes(fee)) throw new Error('dins model: a fee rate comes from the public list');
  checkTier(chain, s.tier);
  chain.commitments.add(s.commitment);
  if (fee > 0n) chain.feeCommitments.add(s.feeCommitment);
  const work = tierWork(s.tier);
  const entry = { id: s.id, miner: s.miner, work, start: chain.units, end: chain.units + work, credit: 0n, fee, commitment: s.commitment, feeCommitment: s.feeCommitment };
  chain.units += work;
  chain.stream.push(entry);
  chain.shares.set(s.id, entry);
  return entry;
}

/**
 * Settle one block. `shares` are the shares the block's DAG root commits for the first time, in DAG order:
 * { id, miner, tier, commitment, fee?, feeCommitment? }. `R` is the block's pot and levy in rho (BigInt); the hash
 * bonus is added from the chain's `bonus` and the work this DAG root commits. `finder` is the miner that found the
 * block, `finderTier` the tier its header commits to (the header is the finder's own share, `block@<height>`) and
 * `finderCommitment` the coinbase's hiding commitment to its claim key; both are required. A winning share mined
 * through a pool names its committed `finderFee` and `finderFeeCommitment`, and pays that fee like any share; a solo
 * winning share names neither (no fee). `penalty` is the block's own
 * size penalty in rho. Nothing else is an input: the windows follow from the committed shares and the header. A block
 * that breaks a rule is refused before anything changes.
 * Returns { height, total, released, bonusWork, end, entries }: `total` is the block's total in units, `bonusWork` the
 * share work its DAG root commits for the first time (its shares and the previous block's header share), `end` the end
 * of the finder's own share in the credited-work stream (the end of the block's last window) and `entries` the credit
 * this block gives, oldest work first, each with the `units` of work its windows cover (in 1/D of a unit, averaged over
 * the windows) and its `fee` rate; the finder's own share's entry also names its `fill`, the missing work of windows not
 * yet full.
 */
export function settleBlock(chain, args) {
  for (const key of Object.keys(args)) {
    if (key === 'after') throw new Error('dins model: the window end comes from the DAG root, never from the caller');
    if (!SETTLE_ARGS.has(key)) throw new Error(`dins model: settleBlock takes no ${key}`);
  }
  const { shares, R, finder, finderTier, finderCommitment, finderFee = 0n, finderFeeCommitment, penalty = 0n } = args;
  if (!Number.isInteger(finderTier) || finderTier < 0) throw new Error('dins model: the header names the tier its finder committed to');
  checkTier(chain, finderTier);
  if (!finderCommitment) throw new Error("dins model: the coinbase carries the finder's commitment to its claim key; a block without it is invalid");
  if (chain.commitments.has(finderCommitment)) throw new Error("dins model: the finder's commitment is the winning share's own, made afresh for every share; one seen before is refused");
  const seenFees = new Set();
  checkFee(chain, finderFee, finderFeeCommitment, seenFees);
  const pen = BigInt(penalty);
  if (pen < 0n) throw new Error('dins model: a size penalty is >= 0');
  if (pen > 0n && chain.release === undefined) throw new Error('dins model: a penalty needs a release period');
  // Every committed share is checked before anything changes. Every share carries its own commitment, inside its share
  // hash, so a share hash entered again under a new id carries a commitment already seen, or none. The header share is
  // counted once: a committed share with a header's id, with no commitment, or with a commitment already seen (the
  // header's, or another share's), is refused.
  const ids = new Set();
  const seen = new Set([finderCommitment]);
  let shareWork = 0n;
  for (const s of shares) {
    if (String(s.id).startsWith('block@')) throw new Error('dins model: the header share is counted once, never again as an ordinary share');
    if (!s.commitment) throw new Error("dins model: every share carries its own commitment to its miner's claim key, inside its share hash; a share without one is refused");
    if (seen.has(s.commitment) || chain.commitments.has(s.commitment)) throw new Error('dins model: a share is counted once: its commitment, or the header share\'s, is already seen');
    if (ids.has(s.id) || chain.shares.has(s.id)) throw new Error('dins model: a share enters the DAG once');
    checkFee(chain, s.fee === undefined ? 0n : s.fee, s.feeCommitment, seenFees);
    checkTier(chain, s.tier);
    ids.add(s.id);
    seen.add(s.commitment);
    shareWork += tierWork(s.tier);
  }
  // The hash bonus: the work this DAG root commits for the first time, the previous block's header share among it.
  const bonusWork = shareWork + (chain.lastHeader ? chain.lastHeader.work : 0n);
  const released = chain.releases.get(chain.height + 1) || 0n;
  const rate = BigInt(R) + chain.bonus * bonusWork - pen + released;
  if (rate < 0n) throw new Error("dins model: a penalty is taken from the block's own total");
  chain.height += 1;
  chain.claimsThisBlock = 0;
  chain.releases.delete(chain.height);
  if (pen > 0n) {
    // Equal whole-rho parts over the release blocks; the remainder of an uneven division goes to the last of them.
    const K = BigInt(chain.release);
    for (let i = 1; i <= chain.release; i++) {
      const part = pen / K + (i === chain.release ? pen % K : 0n);
      chain.releases.set(chain.height + i, (chain.releases.get(chain.height + i) || 0n) + part);
    }
  }
  const total = rate * chain.N * chain.D;
  // Every share the DAG root commits ends before the block; the header, the finder's own share, comes after them.
  for (const s of shares) enter(chain, s, s.fee === undefined ? 0n : s.fee);
  const P = chain.units;
  // The header is the winning share: it pays its committed pool fee like any share (WEB P3-1).
  const own = enter(chain, { id: `block@${chain.height}`, miner: finder, tier: finderTier, commitment: finderCommitment, feeCommitment: finderFeeCommitment }, finderFee);
  chain.position = own.end;
  // The next block's DAG root commits this header for the hash bonus; it keeps this one position in credited work.
  chain.lastHeader = own;
  // The windows: each ends at `e` and is weighted `weight` (in 1/D of a window). The averaged window ends one after each
  // unit of the finder's own share, each weighted 1/W; the snap rules (tests only) end one window at an edge of it.
  const W = own.work;
  const ends = chain.rule === RULES.AVERAGED
    ? Array.from({ length: Number(W) }, (_, c) => [P + BigInt(c) + 1n, chain.D / W])
    : [[chain.rule === RULES.ENDS_BEFORE_FINDER ? P : own.end, chain.D]];
  // Each window holds the N units of credited work before its end, walked from the newest share back. A share that
  // straddles a window's start is credited for its units inside that window only, at its own position.
  const covered = new Map();
  let fill = 0n;
  for (const [e, weight] of ends) {
    let room = chain.N;
    for (let i = chain.stream.length - 1; i >= 0 && room > 0n; i--) {
      const s = chain.stream[i];
      if (s.start >= e) continue;
      const inside = (s.end < e ? s.end : e) - s.start;
      const units = inside < room ? inside : room;
      covered.set(s, (covered.get(s) || 0n) + units * weight);
      room -= units;
    }
    // A window reaching back before the first share: the block's own proof of work is the missing work.
    fill += room * weight;
  }
  if (fill > 0n || covered.has(own)) covered.set(own, (covered.get(own) || 0n) + fill);
  const entries = [...covered].sort(([a], [b]) => (a.start < b.start ? -1 : 1)).map(([s, units]) => {
    const credit = units * rate;
    s.credit += credit;
    const entry = { id: `${s.id}@${chain.height}`, share: s.id, miner: s.miner, fee: s.fee, units, credit };
    if (s === own) entry.fill = fill;
    return entry;
  });
  return { height: chain.height, total, released, bonusWork, end: own.end, entries };
}

/** A share's credit is final once no later window can reach it: every later window ends after the newest finder's
 * share, so the earliest ends at `position + 1` and starts at `position + 1 - N`; a share is final once it ends there
 * or before (`end + N <= position + 1`), after the last block whose window covers it. */
export function creditFinal(chain, id) {
  const s = chain.shares.get(id);
  if (!s) throw new Error('dins model: no such share');
  return s.end + chain.N <= chain.position + 1n;
}

/**
 * A claim of up to twenty-six shares (a finder's own share among them, fill included) under one claim key, in the block
 * being built. `kind` 'miner' claims a share's credit less its pool fee; 'fee' is the pool claiming the fee part, under the
 * pool's claim key, with the share's fee commitment secret. `amount`, when given, is the amount the claim states;
 * it must be exactly the summed credit less any pool fee. The claim is checked as a node checks one (room in the
 * block, the proof opens each commitment, the amount, no tag repeats) and is either recorded whole or refused whole.
 * Returns what the chain sees: { tags, amount }, the twenty-six tags in sorted order.
 */
export function claim(chain, { keySecret, shares, kind = 'miner', amount: stated }) {
  if (!Array.isArray(shares) || shares.length > CLAIM_SLOTS) throw new Error('dins model: a claim covers at most twenty-six shares');
  if (kind !== 'miner' && kind !== 'fee') throw new Error('dins model: a claim is a miner claim or a pool fee claim');
  if (chain.claimsThisBlock >= chain.claimsPerBlock) throw new Error('dins model: no room for claims in this block; the claim waits for a later block');
  const ids = new Set();
  const tags = [];
  let amount = 0n;
  for (const { id, secret } of shares) {
    if (ids.has(id)) throw new Error('dins model: a share appears once in a claim');
    ids.add(id);
    const s = chain.shares.get(id);
    if (!s) throw new Error('dins model: no such share');
    const opened = kind === 'fee' ? s.feeCommitment : s.commitment;
    if (!opened || commitShare(keySecret, secret) !== opened) throw new Error('dins model: the claim does not open the share commitment');
    if (kind === 'fee' && s.fee === 0n) throw new Error('dins model: the share pays no fee');
    if (!creditFinal(chain, id)) throw new Error('dins model: the share is still in the credit window');
    tags.push(shareTag(keySecret, secret));
    amount += kind === 'fee' ? s.credit * s.fee : s.credit * (FEE_DEN - s.fee);
  }
  if (stated !== undefined && stated !== amount) throw new Error('dins model: the amount claimed is the summed credit less any pool fee');
  while (tags.length < CLAIM_SLOTS) tags.push(dummyTag());
  for (let i = 0; i < tags.length; i++) {
    if (chain.tags.has(tags[i]) || tags.indexOf(tags[i]) !== i) throw new Error('dins model: a nullifier already seen');
  }
  for (const t of tags) chain.tags.add(t);
  chain.claimsThisBlock += 1;
  return { tags: [...tags].sort(), amount };
}
