// The whitepaper's DINS settlement rule (section 5), checked on the reference model in dins_model.mjs: credit by work
// across the DAG window, each block paying exactly its total, the finder's own work filling a short window, and claims
// that wait for room in a block while the credit they collect never changes (owner ruling, 21 Nov 2026: no valid share
// is ever dropped or lost, whatever the overflow). Round 15 (owner ruling 21 Nov 2026: one claim tag per share):
// claims show a nullifier per share, fixed by the claim key and the share's own commitment secret, so any number of
// claims can be made under one claim key; the pool fee and the carried size penalty are in the model.
//
// Round 18 (owner ruling 21 Nov 2026, replacing the window-edge ruling of the lane round on 704cc861): the AVERAGED
// WINDOW. A block's header is its finder's own share, at the finder's committed tier; the block pays the average of
// the windows of N units ending after each unit of that share, and the units of it not yet covered are credited by
// later blocks, never lost. Every other share ends before the block; a share straddling a window's start is credited
// per unit of work at its own position; the rule is deterministic and takes no hash or caller-supplied position. The
// hash that finds a block is drawn by hashrate while other shares arrive by count, so a window snapped to a share's
// edge pays 38/81 or 115/216 where solo pays 1/2: the exact per-miner checks below (exact enumeration of how the block
// was found) replace the round-17 totals-only check and the fluid expected-stream check (c), which has no
// block-finding hash.
// Supply P2-1: the pool fee comes out of the share's credit, never on top. Supply P2-2: an uneven penalty is released
// in equal whole parts with the remainder in the last release block. Supply P2-4, PA P3-13: credit is never deferred
// and the settle result names no claimed entries; only a claim waits for room. Supply P3-3: the finder's fill is
// claimed like a share. CA NIT-3: the fee checks read the model's own entries.
// Round 19 (lane round on a0bce6de, following the averaged-window ruling's "the finder's own share (the block header,
// at its committed tier)"): H1 the block target is checked on the same share hash, so the block-finding hash is its
// finder's share, counted once (Supply P2-6); H2 no tier above the block target (Supply P3-4); H3 every coinbase
// carries a fresh hiding commitment to the finder's claim key, covered by the header's share hash, and a block without
// one is invalid (PA P3-21, Supply P3-5, CA P3-2); H4 the header share earns the hash bonus once, in the next block,
// whose DAG root commits it (WEB P3-1, Supply P3-6); CA P3-3 the exact finality boundary.
// Round 20 (lane round on 225f53d1: PA P2-22, Supply P2-7, P2-8, CA P3-2): ONE BINDING RULE. Every share carries its
// own fresh hiding commitment to the miner's claim key, inside the share's ShearHash (RandomX) input, so a new
// commitment needs new work and one result cannot be ground under fresh commitments; the share hash is that one hash,
// a share meets its tier on it and a block is a share whose same hash also meets the block target; the block's finder
// commitment is the winning share's own, and after each share the miner draws a fresh commitment, as it does a fresh
// nonce. A share with no commitment, a repeated commitment, or a header hash entered again under a new id is refused.
// Every share in these tests therefore carries its own commitment (`ownCommitment`).
// Round 21 (lane round on a78207bc: Supply P3-7, PA P2-23, WEB P3-1, CA P3-2): a share's tier and pool fee rate are
// inside its share hash with its commitment, so a hash cannot be presented again at another tier or with a fee added
// afterwards; a pool miner draws a fresh commitment to the pool's claim key for every share; a pool-found block's
// finder share pays its committed pool fee like any share. A fee-paying share therefore carries its fee-key commitment.
// No DINS settlement code exists in this repo yet (roadmap rows R135 and R152); this model is the rule the code will
// have to meet.
import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import * as dins from './dins_model.mjs';

const { newChain, settleBlock, tierWork, commitShare, shareTag, claim, creditFinal, FEE_DEN, FEE_CAP, CLAIM_SLOTS } = dins;

const sum = (entries) => entries.reduce((a, e) => a + e.credit, 0n);
const RULES = dins.RULES || {};
let coinbases = 0;
/** A fresh coinbase commitment to the finder's claim key: every block carries one, made afresh for every block. */
const coinbase = (finder) => {
  coinbases += 1;
  return commitShare(String(finder), `coinbase-secret-${coinbases}`);
};
let shareSecrets = 0;
/** A share with its own fresh commitment to its miner's claim key: every share carries one, made afresh for it. */
const ownCommitment = (s) => {
  shareSecrets += 1;
  const fee = s.fee && !s.feeCommitment ? { feeCommitment: commitShare('pool', `fee-secret-${shareSecrets}`) } : {};
  return { ...s, commitment: commitShare(String(s.miner), `share-secret-${shareSecrets}`), ...fee };
};
/** The public fields of a share a block's DAG root commits. */
const plain = (shares) => shares.map(({ id, miner, tier, commitment }) => ({ id, miner, tier, commitment }));
const gcd = (a, b) => (b === 0n ? a : gcd(b, a % b));
/** An exact fraction n/d in lowest terms, as text. */
const frac = (n, d) => {
  const g = gcd(n < 0n ? -n : n, d) || 1n;
  return `${n / g}/${d / g}`;
};

/** Credit units per rho on a chain: N units of work, each split into D parts by the averaging. */
function perRho(chain) {
  assert.equal(typeof chain.D, 'bigint', 'the chain names its averaging scale D (credit is in units of 1/(N x D) rho)');
  return chain.N * chain.D;
}

/** settleBlock, with a refusal reported as a failed assertion. */
function settle(chain, args) {
  let out;
  assert.doesNotThrow(() => { out = settleBlock(chain, args); }, `the model settles a block given ${Object.keys(args).join(', ')}`);
  return out;
}

/** A seeded generator in [0, 1) (mulberry32), so the property test is the same on every run. */
function mulberry32(seed) {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

/** One round of shares: each miner's hashes split into shares of its tier, interleaved in DAG order. */
function roundShares(mix, round) {
  const lists = mix.map(({ miner, hashes, tier, fee }) => {
    const w = tierWork(tier);
    assert.equal(BigInt(hashes) % w, 0n, `${miner}: ${hashes} hashes make whole shares of tier ${tier}`);
    return Array.from({ length: Number(BigInt(hashes) / w) }, (_, j) => ownCommitment({ id: `${miner}.r${round}.s${j}`, miner, tier, fee }));
  });
  const out = [];
  for (let j = 0; lists.some((l) => j < l.length); j++) for (const l of lists) if (j < l.length) out.push(l[j]);
  return out;
}

const POOL = 'pool';

/**
 * Each miner's pay on a run of the expected share stream (2^bits hashes a round, split by hashrate), the blocks found
 * by the miners in turn (the block header, at tier 0 or 1 by turns, is its finder's own share, carrying the finder's
 * committed pool fee rate like any of its shares: WEB P3-1). Every entry a block credits is taken: credit is never
 * deferred. All amounts are in units of 1/(N x D x FEE_DEN) rho: `credit` is the miner's credit before any pool fee,
 * `pay` its credit less the fee, and the pool's fee credit is `pay.get(POOL)`. The fee of each entry is the model's own
 * (`e.fee`), never the test's. `penalties` are the blocks' own size penalties; after the last block the chain runs
 * `release` more blocks with no new emission, so every penalty is released before the totals are compared. Each
 * miner's expected credit against solo is checked exactly by `exactExpectation`, not on this stream, which has no
 * block-finding hash.
 */
function expectedPay({ bits, k, mix, blocks, totals, penalties = [0n], release, feeRates = [0n] }) {
  const H = 1n << BigInt(bits);
  assert.equal(mix.reduce((a, m) => a + BigInt(m.hashes), 0n), H, 'the mix makes 2^bits hashes a round');
  const chain = newChain({ bits, k, feeRates, release });
  const unitsPerRho = perRho(chain);
  const credit = new Map(mix.map((m) => [m.miner, 0n]));
  const pay = new Map([...mix.map((m) => [m.miner, 0n]), [POOL, 0n]]);
  const shareCredit = new Map(mix.map((m) => [m.miner, 0n]));
  const feePaid = new Map(mix.map((m) => [m.miner, 0n]));
  // Every entry, the finder's own share (with any fill) among them, pays the fee rate the model's entry carries.
  const take = (e) => {
    assert.equal(typeof e.fee, 'bigint', 'the model names each entry\'s fee');
    credit.set(e.miner, credit.get(e.miner) + e.credit * FEE_DEN);
    shareCredit.set(e.miner, shareCredit.get(e.miner) + e.credit * FEE_DEN);
    feePaid.set(e.miner, feePaid.get(e.miner) + e.credit * e.fee);
    pay.set(e.miner, pay.get(e.miner) + e.credit * (FEE_DEN - e.fee));
    pay.set(POOL, pay.get(POOL) + e.credit * e.fee);
  };
  let paidTotal = 0n;
  let emitted = 0n;
  const runs = blocks + (release || 0);
  for (let b = 0; b < runs; b++) {
    const R = b < blocks ? totals[b % totals.length] : 0n;
    const penalty = b < blocks ? penalties[b % penalties.length] : 0n;
    const f = mix[b % mix.length];
    const finderFee = f.fee ? { finderFee: f.fee, finderFeeCommitment: commitShare(POOL, `finder-fee-${b}-${coinbases}`) } : {};
    const out = settle(chain, { shares: roundShares(mix, b), R, finder: f.miner, finderTier: b % 2, finderCommitment: coinbase(f.miner), penalty, ...finderFee });
    out.entries.forEach(take);
    paidTotal += out.total;
    emitted += R * unitsPerRho;
  }
  return { credit, pay, chain, paidTotal, emitted, shareCredit, feePaid };
}

/**
 * The exact expected credit of one block, over the exact distribution of how the block was found (the analysis behind
 * the owner ruling of 21 Nov 2026). Hashes are independent: a hash is miner i's with probability hashrate_i / H, and it
 * is a share when it meets i's tier. The hash that finds the block is also a share at its finder's committed tier, so
 * the finder's own share is miner j's with probability hashrate_j / H (drawn by hashrate); every older share is miner
 * i's with probability proportional to hashrate_i / 2^tier_i (drawn by count), independently of the others. Older
 * shares are enumerated until they cover N units, so every window of every rule is full. `rule` is one of the model's
 * RULES (the averaged window when left out).
 *
 * `law` is how the block target relates to the share hash. 'nested' (the paper's law, the default): the block target
 * is checked on the same share hash, so the hash that finds a block is its finder's share, counted once, and the stream
 * before it is shares drawn by count, as above. 'header-extra' (the variant Supply P2-6 names, never the paper's): the
 * block target is checked on another value, independently of the share tier, and the header is credited at its tier
 * as an extra share. A hash that meets both is then counted twice in its block: as an ordinary share and as the
 * header. Walking back from the block, each hash that did anything is miner i's with weight hashrate_i x P(it met i's
 * tier or the block target), and adds one share of miner i (it met just one of them) or two (it met both); the hash
 * that found this block also meets its finder's tier with probability 2^-tier, and then adds an ordinary share of the
 * finder just before the header.
 *
 * Returns, per miner, numerators over `den` (each amount a fraction of the block total): `credit` the expected credit
 * before any pool fee, `fee` the expected pool fee (its committed rate of every share it is credited for, the finder's
 * own among them) and `shares` the expected credit of shares other than the finder's own; with `leaves` (the share orders enumerated), `paidEveryLeaf` (each order paid exactly the block total) and
 * `fullEveryLeaf` (no order needed a fill).
 */
function exactExpectation({ bits, k, mix, rule, feeRates = [0n], law = 'nested' }) {
  const H = mix.reduce((a, m) => a + BigInt(m.hashrate), 0n);
  const N = BigInt(k) << BigInt(bits);
  const T = Math.max(...mix.map((m) => m.tier));
  const B = 1n << BigInt(bits);
  // Each step back: [miner index, weight, shares it adds].
  const steps = law === 'nested'
    ? mix.map((m, i) => [i, BigInt(m.hashrate) << BigInt(T - m.tier), 1])
    : mix.flatMap((m, i) => {
      const base = BigInt(m.hashrate) << BigInt(T - m.tier);
      return [[i, base * (B + tierWork(m.tier) - 2n), 1], [i, base, 2]];
    }).filter(([, weight]) => weight > 0n);
  const W = steps.reduce((a, [, x]) => a + x, 0n);
  // Every older share covers at least one unit, so at most N of them are drawn: one common denominator H x W^N.
  const depthMax = Number(N);
  const zero = () => mix.map(() => 0n);
  const acc = { credit: zero(), fee: zero(), shares: zero() };
  let leaves = 0;
  let total = 1n;
  let paidEveryLeaf = true;
  let fullEveryLeaf = true;
  const leaf = (j, older, num, depth) => {
    leaves += 1;
    const chain = newChain({ bits, k, feeRates, ...(rule ? { rule } : {}) });
    let n = 0;
    const shares = [...older].reverse().map((s) => ownCommitment({ ...s, id: `s${n++}` }));
    // The finder's own share pays its committed pool fee like any of its shares (WEB P3-1).
    const finderFee = mix[j].fee ? { finderFee: mix[j].fee, finderFeeCommitment: commitShare(POOL, `finder-fee-${leaves}`) } : {};
    const out = settle(chain, { shares, R: 1n, finder: mix[j].miner, finderTier: mix[j].tier, finderCommitment: coinbase(mix[j].miner), ...finderFee });
    total = out.total;
    if (sum(out.entries) !== out.total) paidEveryLeaf = false;
    if (out.entries.some((e) => e.fill)) fullEveryLeaf = false;
    const scale = num * W ** BigInt(depthMax - depth);
    for (const [i, m] of mix.entries()) {
      for (const e of out.entries) {
        if (e.miner !== m.miner) continue;
        acc.credit[i] += scale * e.credit * FEE_DEN;
        acc.fee[i] += scale * e.credit * e.fee;
        if (!String(e.share).startsWith('block@')) acc.shares[i] += scale * e.credit * FEE_DEN;
      }
    }
  };
  const walk = (j, older, covered, num, depth) => {
    if (covered >= N) return leaf(j, older, num, depth);
    for (const [i, weight, count] of steps) {
      const m = mix[i];
      const s = { miner: m.miner, tier: m.tier, ...(m.fee === undefined ? {} : { fee: m.fee }) };
      walk(j, [...older, ...Array.from({ length: count }, () => s)], covered + BigInt(count) * tierWork(m.tier), num * weight, depth + 1);
    }
  };
  for (const j of mix.keys()) {
    const h = BigInt(mix[j].hashrate);
    if (law === 'nested') {
      walk(j, [], 0n, h << BigInt(T), 0);
      continue;
    }
    // The block's own hash met its finder's tier too (weight 2^-tier): an ordinary share of the finder before the header.
    const own = { miner: mix[j].miner, tier: mix[j].tier, ...(mix[j].fee === undefined ? {} : { fee: mix[j].fee }) };
    const twice = h << BigInt(T - mix[j].tier);
    walk(j, [own], tierWork(mix[j].tier), twice, 0);
    if ((h << BigInt(T)) > twice) walk(j, [], 0n, (h << BigInt(T)) - twice, 0);
  }
  return { ...acc, den: (H << BigInt(T)) * W ** BigInt(depthMax) * total * FEE_DEN, H, leaves, paidEveryLeaf, fullEveryLeaf };
}

/** Each miner's expected credit, as exact fractions of the block total, in mix order. */
const credits = (e, mix) => mix.map((_, i) => frac(e.credit[i], e.den));
/** Each miner's solo share of the block: its hashrate over the total. */
const soloShares = (mix) => {
  const H = mix.reduce((a, m) => a + BigInt(m.hashrate), 0n);
  return mix.map((m) => frac(BigInt(m.hashrate), H));
};

// The exact cases of the owner ruling's analysis: for each, the expected credit of every miner under the averaged
// window (its solo share) and under the two snap rules (the window ends before the finder's share; the finder's share
// closes the window). The round-17 rule (the window ends at the last committed share, drawn by count like any other)
// gives the same figures as the window ending before the finder's share.
const EXACT_CASES = [
  { name: 'tiers 0 and 1, equal hashrate', bits: 2, k: 1, mix: [{ miner: 'a', hashrate: 1, tier: 0 }, { miner: 'b', hashrate: 1, tier: 1 }], before: ['43/81', '38/81'], closes: ['101/216', '115/216'] },
  { name: 'tiers 0 and 2, equal hashrate', bits: 2, k: 1, mix: [{ miner: 'a', hashrate: 1, tier: 0 }, { miner: 'b', hashrate: 1, tier: 2 }], before: ['369/625', '256/625'], closes: ['369/1000', '631/1000'] },
  { name: 'tiers 0 and 2, block target 2^3', bits: 3, k: 1, mix: [{ miner: 'a', hashrate: 1, tier: 0 }, { miner: 'b', hashrate: 1, tier: 2 }], before: ['213857/390625', '176768/390625'], closes: ['566089/1250000', '683911/1250000'] },
  { name: 'three tiers at hashrate 2:1:1', bits: 3, k: 1, mix: [{ miner: 'a', hashrate: 2, tier: 0 }, { miner: 'b', hashrate: 1, tier: 1 }, { miner: 'c', hashrate: 1, tier: 2 }], before: ['113877942/214358881', '53595779/214358881', '46885160/214358881'], closes: ['146112199/311794736', '77984957/311794736', '21924395/77948684'] },
  { name: 'k = 2, tiers 0 and 1', bits: 2, k: 2, mix: [{ miner: 'a', hashrate: 1, tier: 0 }, { miner: 'b', hashrate: 1, tier: 1 }], before: ['3383/6561', '3178/6561'], closes: ['16949/34992', '18043/34992'] },
  { name: 'hashrate 3:1, tiers 0 and 2, k = 2', bits: 2, k: 2, mix: [{ miner: 'a', hashrate: 3, tier: 0 }, { miner: 'b', hashrate: 1, tier: 2 }], before: ['640516323/815730721', '175214398/815730721'], closes: ['1435756371/2007952544', '572196173/2007952544'] },
];

describe('DINS reference model: settlement, credit never deferred, claims wait for room', () => {
  it('(a) credit is never deferred: every share is credited by the windows that cover it whatever the claim room; only a claim waits, its credit unchanged (Supply P2-4, PA P3-13)', () => {
    const chain = newChain({ bits: 4, k: 2, claimsPerBlock: 2 });
    const mix = [{ miner: 'a', hashes: 8, tier: 0 }, { miner: 'b', hashes: 4, tier: 1 }, { miner: 'c', hashes: 4, tier: 2 }];
    const out1 = settleBlock(chain, { shares: roundShares(mix, 0), R: 50n, finder: 'a', finderTier: 0, finderCommitment: coinbase('a') });
    // The settle result names credit only: no claimed, carried or dropped entries, so a node keeps no per-round list
    // of which claim takes which entry. It names the share work its DAG root commits for the hash bonus (bonusWork).
    assert.deepEqual(Object.keys(out1).sort(), ['bonusWork', 'end', 'entries', 'height', 'released', 'total']);
    assert.equal(sum(out1.entries), out1.total, 'the whole block total is credited at once');
    // Many rounds of shares from three claim keys; claims are made only as block room allows.
    const keys = ['K1', 'K2', 'K3'];
    const mine = [];
    for (let r = 1; r <= 12; r++) {
      const shares = roundShares(mix, r).map((s, j) => {
        const key = keys[j % 3];
        const secret = `${key}-${s.id}`;
        mine.push({ id: s.id, key, secret });
        return { ...s, commitment: commitShare(key, secret) };
      });
      settleBlock(chain, { shares, R: 7n + BigInt(r), finder: 'a', finderTier: 0, finderCommitment: coinbase('a') });
    }
    // Other miners' work, and each block's header share, move every window past these shares, so their credit is
    // final.
    for (let r = 0; r < 2 * Number(chain.N); r++) settleBlock(chain, { shares: [ownCommitment({ id: `z.${r}`, miner: 'z', tier: 0 })], R: 1n, finder: 'a', finderTier: 0, finderCommitment: coinbase('a') });
    const before = new Map(mine.map((s) => [s.id, chain.shares.get(s.id).credit]));
    for (const s of mine) assert.ok(before.get(s.id) > 0n, `${s.id} is credited`);
    const waiting = keys.flatMap((key) => {
      const own = mine.filter((s) => s.key === key);
      return Array.from({ length: Math.ceil(own.length / CLAIM_SLOTS) }, (_, i) => ({ key, shares: own.slice(i * CLAIM_SLOTS, (i + 1) * CLAIM_SLOTS) }));
    });
    assert.ok(waiting.length > 2, 'more claims than one block has room for');
    let claimed = 0n;
    let waits = 0;
    while (waiting.length) {
      for (let room = 0; room < 2 && waiting.length; room++) {
        const c = waiting.shift();
        claimed += claim(chain, { keySecret: c.key, shares: c.shares.map(({ id, secret }) => ({ id, secret })) }).amount;
      }
      if (waiting.length) {
        const c = waiting[0];
        assert.throws(() => claim(chain, { keySecret: c.key, shares: c.shares.map(({ id, secret }) => ({ id, secret })) }), /no room for claims in this block/, 'a third claim waits for a later block');
        waits += 1;
        settleBlock(chain, { shares: [], R: 1n, finder: 'a', finderTier: 0, finderCommitment: coinbase('a') });
      }
    }
    assert.ok(waits > 0, 'claims waited');
    for (const s of mine) assert.equal(chain.shares.get(s.id).credit, before.get(s.id), `${s.id}: its credit is unchanged by the wait`);
    assert.equal(claimed, [...before.values()].reduce((a, x) => a + x, 0n) * FEE_DEN, 'every share is collected in full; none is dropped');
  });

  it("(b) each block pays out exactly its total, short window or full, every entry at one rate per unit; the finder's own share takes the fill of a short window and, in a full one, the average of its windows", () => {
    const chain = newChain({ bits: 5, k: 4 });
    const unitsPerRho = perRho(chain);
    const mix = [{ miner: 'a', hashes: 16, tier: 3 }, { miner: 'b', hashes: 8, tier: 0 }, { miner: 'c', hashes: 8, tier: 2 }];
    for (let r = 0; r < 12; r++) {
      const R = [3n, 50n, 1n, 997n][r % 4];
      const finderTier = r % 3;
      const out = settle(chain, { shares: roundShares(mix, r), R, finder: 'c', finderTier, finderCommitment: coinbase('c') });
      assert.equal(out.total, R * unitsPerRho);
      assert.equal(sum(out.entries), out.total, `round ${r}: the block pays exactly its total`);
      for (const e of out.entries) {
        assert.equal(typeof e.units, 'bigint', `round ${r}: ${e.id} names the units of work the windows credit`);
        assert.equal(e.credit, e.units * R, `round ${r}: ${e.id} is credited at one rate per unit`);
      }
      assert.equal(out.entries.reduce((a, e) => a + e.units, 0n), unitsPerRho, `round ${r}: the windows hold exactly N units each`);
      const own = out.entries.find((e) => e.share === `block@${r + 1}`);
      assert.ok(own && own.miner === 'c', `round ${r}: the finder's own share is credited`);
      const W = tierWork(finderTier);
      if (r < 3) {
        assert.ok(own.fill > 0n, `round ${r}: the finder's own share fills the short window`);
        assert.ok(own.units > W * chain.D, `round ${r}: the fill is credited to the finder's own share`);
      } else {
        assert.equal(own.fill, 0n, `round ${r}: a full window has no fill`);
        // The windows end after each of the W units of the finder's share; window c covers c of them, so on average
        // the block covers (W + 1) / 2 of its units.
        assert.equal(own.units, (W + 1n) * chain.D / 2n, `round ${r}: the finder's share is credited the average of its windows`);
      }
    }
  });

  it('(e) with per-share pool fees from the public list and size penalties carried over later blocks, every miner\'s expected credit before its fee is exactly its solo share, and the pool is paid exactly its fee, both read from the model\'s entries', () => {
    const feeRates = [0n, 100n, 200n];
    // Exact, over how the block was found: each miner's expected credit before its pool fee is its solo share with fees
    // in play, and its fee is exactly its rate of the credit of every share it is credited for, the finder's own share
    // among them (WEB P3-1: a pool-found block's finder share pays its committed fee like any share), so its expected
    // pay is exactly its solo share less its opted-in fee.
    for (const [bits, mix] of [
      [2, [{ miner: 'a', hashrate: 1, tier: 0, fee: 200n }, { miner: 'b', hashrate: 1, tier: 1 }]],
      [3, [{ miner: 'a', hashrate: 2, tier: 0, fee: 100n }, { miner: 'b', hashrate: 1, tier: 1, fee: 200n }, { miner: 'c', hashrate: 1, tier: 2 }]],
    ]) {
      const e = exactExpectation({ bits, k: 1, mix, feeRates });
      assert.deepEqual(credits(e, mix), soloShares(mix), `bits ${bits}: every miner's expected credit before its fee is its solo share`);
      const H = mix.reduce((a, m) => a + BigInt(m.hashrate), 0n);
      for (const [i, m] of mix.entries()) {
        assert.equal(e.fee[i] * FEE_DEN, e.credit[i] * (m.fee || 0n), `bits ${bits}: ${m.miner} pays exactly its committed rate on all its credit, its finder's share included`);
        assert.equal(frac(e.credit[i] - e.fee[i], e.den), frac(BigInt(m.hashrate) * (FEE_DEN - (m.fee || 0n)), H * FEE_DEN), `bits ${bits}: ${m.miner}'s expected pay is its solo share less its opted-in fee`);
        if (m.fee) assert.ok(e.fee[i] > e.shares[i] * m.fee / FEE_DEN, `bits ${bits}: ${m.miner}'s finder share pays its fee too`);
      }
    }
    const cases = [
      { bits: 6, k: 2, mix: [{ miner: 'a', hashes: 32, tier: 1, fee: 200n }, { miner: 'b', hashes: 16, tier: 3 }, { miner: 'c', hashes: 16, tier: 0, fee: 100n }] },
      { bits: 4, k: 1, mix: [{ miner: 'a', hashes: 8, tier: 3, fee: 100n }, { miner: 'b', hashes: 4, tier: 2 }, { miner: 'c', hashes: 4, tier: 0, fee: 200n }] },
    ];
    for (const c of cases) {
      for (const release of [1, 4]) {
        const blocks = 3 * c.k + 2;
        const r = expectedPay({ ...c, blocks, totals: [50n, 70n, 1234n], penalties: [0n, 40n, 0n, 4n], release, feeRates });
        assert.equal(r.paidTotal, r.emitted, `release ${release}: every penalty is released into later blocks, none burned or minted`);
        assert.equal(r.chain.releases.size, 0, 'nothing is left to release');
        let fees = 0n;
        for (const m of c.mix) {
          const fee = m.fee || 0n;
          assert.ok(r.credit.get(m.miner) > 0n, `release ${release}: ${m.miner} is credited`);
          // The model's entries carry each share's committed fee rate; the pool's part is exactly that rate of the
          // share credit, the finder's own share, its fill included, paying it like any share (CA NIT-1).
          assert.equal(r.feePaid.get(m.miner) * FEE_DEN, r.shareCredit.get(m.miner) * fee, `${m.miner}: the model's entries take exactly its committed rate`);
          assert.equal(r.pay.get(m.miner) + r.feePaid.get(m.miner), r.credit.get(m.miner), `${m.miner}: pay plus fee is the whole credit`);
          fees += r.feePaid.get(m.miner);
        }
        assert.equal(r.pay.get(POOL), fees, "the pool's claim key is credited exactly the fees");
        const total = [...r.pay.values()].reduce((a, x) => a + x, 0n);
        assert.equal(total, r.emitted * FEE_DEN, 'miners and the pool together are paid exactly the emission');
      }
    }
    // A share's fee rate must come from the chain's public list, and no rate on it exceeds 2%.
    assert.throws(() => newChain({ bits: 2, k: 1, feeRates: [0n, 300n] }), /fee rate/);
    const chain = newChain({ bits: 2, k: 1, feeRates });
    assert.throws(() => settleBlock(chain, { shares: [ownCommitment({ id: 'x', miner: 'x', tier: 0, fee: 150n })], R: 1n, finder: 'x', finderTier: 0, finderCommitment: coinbase('x') }), /public list/);
  });

  it('(f) an uneven size penalty is taken from the oversized block and released in equal whole parts, the remainder in the last release block (Supply P2-2)', () => {
    for (const [pen, parts] of [[8n, [2n, 2n, 2n, 2n]], [7n, [1n, 1n, 1n, 4n]], [6n, [1n, 1n, 1n, 3n]], [3n, [0n, 0n, 0n, 3n]]]) {
      const p = newChain({ bits: 2, k: 1, release: 4 });
      let first;
      assert.doesNotThrow(() => { first = settleBlock(p, { shares: [ownCommitment({ id: 'p0', miner: 'a', tier: 2 })], R: 50n, finder: 'a', finderTier: 0, finderCommitment: coinbase('a'), penalty: pen }); }, `a penalty of ${pen} over four blocks is accepted`);
      assert.equal(first.total, (50n - pen) * perRho(p), "the penalty comes off the oversized block's own total");
      const got = [];
      for (let i = 1; i <= 4; i++) {
        const out = settleBlock(p, { shares: [ownCommitment({ id: `p${i}`, miner: 'a', tier: 2 })], R: 50n, finder: 'a', finderTier: 0, finderCommitment: coinbase('a') });
        got.push(out.released);
        assert.equal(out.total, (50n + out.released) * perRho(p));
      }
      assert.deepEqual(got, parts, `penalty ${pen}: equal parts, remainder last`);
      assert.equal(got.reduce((a, x) => a + x, 0n), pen, `penalty ${pen}: released whole, none burned`);
      assert.equal(settleBlock(p, { shares: [ownCommitment({ id: 'p5', miner: 'a', tier: 2 })], R: 50n, finder: 'a', finderTier: 0, finderCommitment: coinbase('a') }).released, 0n, 'released over exactly the fixed number of blocks');
    }
  });
});

// Owner ruling 21 Nov 2026 (round 18, replacing the window-edge ruling of the lane round on 704cc861): the AVERAGED
// WINDOW. A block's header is its finder's own share at the finder's committed tier; the block pays the average of the
// windows of N units ending after each unit of that share; its units not yet covered are credited by later blocks.
// Every other share ends before the block; a share straddling a window's start is credited per unit at its own
// position; no hash and no caller-supplied position enters the rule.
describe('DINS reference model: the averaged credit window over the finder\'s own share', () => {
  // (1) The snap rules of the owner ruling's analysis, kept in the model as named alternatives for these tests only:
  // the hash that finds a block is drawn by hashrate, so its share is size-biased toward large tiers, and a window that
  // snaps to an edge of that share misses solo either way.
  it("(1) the two snap rules miss solo: with the window ending before the finder's share the tier-1 miner gets 38/81, with the finder's share closing the window 115/216, where solo and the averaged window pay 1/2", () => {
    assert.ok(RULES.AVERAGED && RULES.ENDS_BEFORE_FINDER && RULES.FINDER_CLOSES, 'the model names the averaged window and the two snap rules');
    assert.equal(newChain({ bits: 2, k: 1 }).rule, RULES.AVERAGED, 'the averaged window is the default settlement');
    const mix = EXACT_CASES[0].mix;
    assert.deepEqual(credits(exactExpectation({ bits: 2, k: 1, mix, rule: RULES.ENDS_BEFORE_FINDER }), mix), ['43/81', '38/81'], "window ends before the finder's share: b gets 38/81");
    assert.deepEqual(credits(exactExpectation({ bits: 2, k: 1, mix, rule: RULES.FINDER_CLOSES }), mix), ['101/216', '115/216'], "the finder's share closes the window: b gets 115/216");
    assert.deepEqual(credits(exactExpectation({ bits: 2, k: 1, mix, rule: RULES.AVERAGED }), mix), ['1/2', '1/2'], 'the averaged window: each gets 1/2');
    // Neither a position inside a share nor a hash is ever an input.
    const chain = newChain({ bits: 2, k: 1 });
    assert.throws(() => settleBlock(chain, { shares: [], R: 1n, finder: 'b', finderTier: 1, after: 1n }), /the window end comes from the DAG root/, 'a position inside a share is never an input');
    assert.throws(() => settleBlock(chain, { shares: [], R: 1n, finder: 'b', finderTier: 1, hash: 'ab' }), /takes no hash/, 'a hash is never an input');
    assert.throws(() => newChain({ bits: 2, k: 1, rule: 'window-ends-at-the-last-share' }), /rule/, 'only the named rules exist');
  });

  // (2) Exact fractions over how the block was found: the finder's own share drawn by hashrate, every other share by
  // count (see exactExpectation).
  it("(2) the averaged window pays every miner exactly its solo share: 1/2 each for tiers 0/1 and 0/2, 1/2, 1/4 and 1/4 for three tiers at hashrate 2:1:1, 1/2 each at k = 2, 3/4 and 1/4 at hashrate 3:1", () => {
    assert.ok(RULES.AVERAGED, 'the model names the averaged window');
    for (const c of EXACT_CASES) {
      const e = exactExpectation({ bits: c.bits, k: c.k, mix: c.mix });
      assert.deepEqual(credits(e, c.mix), soloShares(c.mix), `${c.name}: every miner's expected credit is exactly its solo share`);
      assert.equal(e.paidEveryLeaf, true, `${c.name}: every share order pays exactly the block total`);
      assert.equal(e.fullEveryLeaf, true, `${c.name}: every window is full (no fill)`);
    }
  });

  it('(3) two independently built node views find the same windows and give identical credits', () => {
    const blocks = [
      { finder: 'f', finderTier: 1, shares: [{ id: 'u1', miner: 'a', tier: 2 }, { id: 'u2', miner: 'b', tier: 0 }] },
      { finder: 'g', finderTier: 0, shares: [{ id: 'u3', miner: 'c', tier: 1 }, { id: 'u4', miner: 'a', tier: 0 }, { id: 'u5', miner: 'b', tier: 2 }] },
      { finder: 'f', finderTier: 2, shares: [{ id: 'u6', miner: 'b', tier: 1 }] },
      { finder: 'h', finderTier: 1, shares: [] },
      { finder: 'f', finderTier: 0, shares: [{ id: 'u7', miner: 'c', tier: 0 }, { id: 'u8', miner: 'a', tier: 1 }] },
      { finder: 'g', finderTier: 2, shares: [{ id: 'u9', miner: 'a', tier: 2 }] },
    ].map((blk) => ({ ...blk, shares: blk.shares.map(ownCommitment) }));
    // Node A builds every object afresh; node B gets copies with their fields in another order. Both see the same DAG
    // roots and headers, so the same shares in the same DAG order and the same finder's share.
    const nodeA = newChain({ bits: 2, k: 2 });
    const nodeB = newChain({ bits: 2, k: 2 });
    perRho(nodeA);
    let committed = 0n;
    for (const [h, blk] of blocks.entries()) {
      const cb = coinbase(blk.finder);
      const a = settle(nodeA, { shares: blk.shares.map((s) => ({ ...s })), R: 9n, finder: blk.finder, finderTier: blk.finderTier, finderCommitment: cb });
      const b = settle(nodeB, { finderCommitment: cb, finderTier: blk.finderTier, R: 9n, finder: blk.finder, shares: blk.shares.map(({ tier, miner, id, commitment }) => ({ commitment, tier, id, miner })) });
      for (const s of blk.shares) committed += tierWork(s.tier);
      for (const s of blk.shares) assert.ok(nodeA.shares.get(s.id).end <= committed, `block ${h + 1}: ${s.id} ends before the block`);
      const own = nodeA.shares.get(`block@${h + 1}`);
      assert.equal(own.start, committed, `block ${h + 1}: the finder's own share starts where the committed shares end`);
      committed += tierWork(blk.finderTier);
      assert.equal(a.end, committed, `block ${h + 1}: the windows reach the end of the finder's own share, the one share that straddles the block's end`);
      assert.equal(b.end, a.end, `block ${h + 1}: both nodes find the same windows`);
      assert.deepEqual(b.entries, a.entries, `block ${h + 1}: both nodes give identical credits`);
    }
    for (const [id, s] of nodeA.shares) assert.equal(nodeB.shares.get(id).credit, s.credit, `${id}: the same credit on both nodes`);
  });

  it('(4) every block pays exactly its total R, at one rate per unit in every window, whatever the finder\'s tier', () => {
    const chain = newChain({ bits: 3, k: 2, release: 2 });
    const unitsPerRho = perRho(chain);
    const mix = [{ miner: 'a', hashes: 4, tier: 1 }, { miner: 'b', hashes: 2, tier: 0 }, { miner: 'c', hashes: 2, tier: 1 }];
    let emitted = 0n;
    let paid = 0n;
    for (let h = 0; h < 14; h++) {
      const R = h < 12 ? [5n, 81n, 1n, 216n][h % 4] : 0n;
      const penalty = h === 5 ? 6n : 0n;
      const out = settle(chain, { shares: roundShares(mix, h), R, finder: ['a', 'b', 'c'][h % 3], finderTier: h % 4, finderCommitment: coinbase(['a', 'b', 'c'][h % 3]), penalty });
      const rate = R - penalty + out.released;
      assert.equal(out.total, rate * unitsPerRho, `block ${h + 1}: the total is R, less its penalty, plus any release`);
      assert.equal(sum(out.entries), out.total, `block ${h + 1}: the block pays exactly its total`);
      assert.equal(out.entries.reduce((a, e) => a + e.units, 0n), unitsPerRho, `block ${h + 1}: N units in every window`);
      for (const e of out.entries) assert.equal(e.credit, e.units * rate, `block ${h + 1}: ${e.id} at one rate per unit`);
      emitted += R * unitsPerRho;
      paid += out.total;
    }
    assert.equal(paid, emitted, 'the run pays exactly its emission; the penalty is released, never burned');
  });

  it("(5) the units of the finder's own share that a block does not yet cover are credited by later blocks, never lost", () => {
    const chain = newChain({ bits: 2, k: 1 });
    const unitsPerRho = perRho(chain);
    const D = chain.D;
    // N = 4. Block 1 commits x (tier 2, units 0-3); its header is F's own share at tier 2 (units 4-7). Its windows end
    // after each unit of F's share: [1,5), [2,6), [3,7), [4,8). F's unit j is in 4 - j of them, so its last units are
    // not yet covered; x, which ends before the block, is in 3 + 2 + 1 + 0 of them.
    const b1 = settle(chain, { shares: [ownCommitment({ id: 'x', miner: 'a', tier: 2 })], R: 1n, finder: 'F', finderTier: 2, finderCommitment: commitShare('F', 'f-secret') });
    const own = b1.entries.find((e) => e.share === 'block@1');
    assert.equal(b1.end, 8n, "block 1's windows reach the end of F's share");
    assert.equal(chain.shares.get('x').end, 4n, 'x ends before the block');
    assert.equal(own.units, (1n + 2n + 3n + 4n) * D / 4n, "F's share is credited the average of its four windows");
    assert.equal(b1.entries.find((e) => e.share === 'x').units, (3n + 2n + 1n) * D / 4n);
    const after1 = chain.shares.get('block@1').credit;
    assert.equal(after1, (10n * D) / 4n);
    // Block 2 commits y (unit 8); its header is G's tier-0 share (unit 9). Its window [6,10) covers F's units 6 and 7.
    const b2 = settle(chain, { shares: [ownCommitment({ id: 'y', miner: 'b', tier: 0 })], R: 1n, finder: 'G', finderTier: 0, finderCommitment: commitShare('G', 'g-1') });
    assert.equal(b2.entries.find((e) => e.share === 'block@1').units, 2n * D, "block 2 credits F's two units block 1 left least covered");
    assert.equal(chain.shares.get('block@1').credit, after1 + 2n * D, "F's credit grows with the later block");
    assert.equal(creditFinal(chain, 'block@1'), false, "F's share is still in a window, so its credit is not yet final");
    // A run of later blocks: every unit any block emits is credited to some share, and F's share, once out of every
    // window, is claimed in full.
    let emitted = b1.total + b2.total;
    for (let h = 3; h <= 20; h++) {
      const out = settle(chain, { shares: [ownCommitment({ id: `z${h}`, miner: 'z', tier: h % 3 })], R: BigInt(h), finder: 'G', finderTier: h % 2, finderCommitment: commitShare('G', `g-${h}`) });
      emitted += out.total;
    }
    const credited = [...chain.shares.values()].reduce((a, s) => a + s.credit, 0n);
    assert.equal(credited, emitted, 'every unit the run emitted is credited to a share; none is lost');
    assert.ok(emitted > 0n && emitted % unitsPerRho === 0n);
    assert.equal(creditFinal(chain, 'block@1'), true, "F's share has left every window");
    const r = claim(chain, { keySecret: 'F', shares: [{ id: 'block@1', secret: 'f-secret' }] });
    assert.equal(r.amount, chain.shares.get('block@1').credit * FEE_DEN, "F claims its share's whole credit");
    assert.ok(chain.shares.get('block@1').credit > after1, "F is paid more than block 1's windows gave it");
  });

  // (6) The per-miner exact checks replace the round-17 totals-only check: on the snap rules (the round-17 rule gives the
  // figures of the window ending before the finder's share) every miner's expected credit misses its solo share.
  it('(6) the per-miner checks fail on the snap rules: every case gives the analysis figures, and every miner misses its solo share', () => {
    assert.ok(RULES.ENDS_BEFORE_FINDER && RULES.FINDER_CLOSES, 'the model names the two snap rules');
    for (const c of EXACT_CASES) {
      const solo = soloShares(c.mix);
      for (const [rule, want] of [[RULES.ENDS_BEFORE_FINDER, c.before], [RULES.FINDER_CLOSES, c.closes]]) {
        const e = exactExpectation({ bits: c.bits, k: c.k, mix: c.mix, rule });
        const got = credits(e, c.mix);
        assert.deepEqual(got, want, `${c.name}, ${rule}: the analysis figures`);
        for (const [i, m] of c.mix.entries()) assert.notEqual(got[i], solo[i], `${c.name}, ${rule}: ${m.miner} misses its solo share`);
        assert.equal(e.paidEveryLeaf, true, `${c.name}, ${rule}: the total is still paid exactly; only the split is wrong`);
      }
    }
  });

  // (7) A seeded property test: 100 random cases (2 or 3 miners, hashrate 1-5, tiers 0 to min(bits, 2), block target
  // 2^1 to 2^3, k 1 or 2, so N <= 8), each enumerated exactly, so no tolerance is needed.
  it("(7) property: over seeded random tiers and hashrates, each miner's expected credit is exactly its solo share", (t) => {
    assert.ok(RULES.AVERAGED, 'the model names the averaged window');
    const rand = mulberry32(0x5eed1121);
    const pick = (n) => Math.floor(rand() * n);
    const shapes = [[1, 1], [2, 1], [1, 2], [3, 1], [2, 2]];
    const started = Date.now();
    let leaves = 0;
    let mixedTiers = 0;
    const CASES = 100;
    for (let c = 0; c < CASES; c++) {
      const [bits, k] = shapes[pick(shapes.length)];
      const mix = Array.from({ length: 2 + pick(2) }, (_, i) => ({ miner: `m${i}`, hashrate: 1 + pick(5), tier: pick(Math.min(bits, 2) + 1) }));
      if (new Set(mix.map((m) => m.tier)).size > 1) mixedTiers += 1;
      const e = exactExpectation({ bits, k, mix });
      leaves += e.leaves;
      const label = `case ${c} (bits ${bits}, k ${k}, ${mix.map((m) => `${m.hashrate}@t${m.tier}`).join(' ')})`;
      assert.deepEqual(credits(e, mix), soloShares(mix), `${label}: every miner's expected credit is exactly its solo share`);
      assert.equal(e.paidEveryLeaf, true, `${label}: every share order pays exactly the block total`);
    }
    assert.ok(mixedTiers >= CASES / 2, 'most cases mix tiers');
    t.diagnostic(`property cases=${CASES} leaves=${leaves} ms=${Date.now() - started}`);
  });

  it("(8) a share straddling a window's start is paid exactly per unit of its work inside that window, at its own position", () => {
    const chain = newChain({ bits: 2, k: 1 });
    const D = chain.D;
    perRho(chain);
    // N = 4. Block 1: s1 (tier 2, units 0-3), header f's tier-0 share (unit 4). Block 2: s2 (tier 0, unit 5), header
    // g's tier-1 share (units 6-7). Block 2's windows are [3,7) and [4,8): s1 straddles the first one's start with one
    // unit inside it and is outside the second.
    settle(chain, { shares: [ownCommitment({ id: 's1', miner: 'a', tier: 2 })], R: 10n, finder: 'f', finderTier: 0, finderCommitment: coinbase('f') });
    const out = settle(chain, { shares: [ownCommitment({ id: 's2', miner: 'b', tier: 0 })], R: 10n, finder: 'g', finderTier: 1, finderCommitment: coinbase('g') });
    const by = new Map(out.entries.map((e) => [e.share, e]));
    assert.deepEqual([...by.keys()], ['s1', 'block@1', 's2', 'block@2'], 'oldest work first');
    assert.equal(by.get('s1').units, D / 2n, 's1: one unit, in one of the two windows');
    assert.equal(by.get('block@1').units, D, 'block@1: one unit, in both windows');
    assert.equal(by.get('s2').units, D);
    assert.equal(by.get('block@2').units, 3n * D / 2n, "the finder's share: one unit in the first window, two in the second");
    for (const e of out.entries) assert.equal(e.credit, e.units * 10n, `${e.share}: credited per unit at the block's rate`);
    // s1 over both blocks: three units in block 1's window [1,5), and half of one unit in block 2's.
    assert.equal(chain.shares.get('s1').credit, (3n * D + D / 2n) * 10n);
  });
});

// Owner ruling 21 Nov 2026 (round 15): one claim tag per share. A claim shows, for each share it claims, a nullifier
// fixed by the claim key and that share's own commitment secret; a miner can make any number of claims under one claim
// key; a claim always covers twenty-six slots, unused ones holding dummy tags.
describe('DINS reference model: claims with one tag per share', () => {
  function claimChain() {
    const chain = newChain({ bits: 2, k: 1, feeRates: [0n, 200n] });
    let f = 0;
    const filler = () => { f += 1; return { id: `filler.${f}`, miner: 'filler', tier: 0, commitment: commitShare('filler-key', `filler-secret-${f}`) }; };
    const mine = (shares) => settleBlock(chain, { shares: shares.map(({ secret, ...s }) => s), R: 50n, finder: 'filler', finderTier: 0, finderCommitment: coinbase('filler') });
    // N units of other miners' work after a share move every window past it, so its credit is final.
    const settleOut = () => { for (let i = 0n; i < chain.N; i++) mine([filler()]); };
    return { chain, mine, settleOut };
  }
  const share = (key, i, extra = {}) => {
    const secret = `${key}-share-secret-${i}`;
    return { id: `${key}.s${i}`, miner: key, tier: 0, commitment: commitShare(key, secret), secret, ...extra };
  };
  const open = (shares) => shares.map((s) => ({ id: s.id, secret: s.secret }));

  it('(a) a ninth share under one claim key is claimable', () => {
    const { chain, mine, settleOut } = claimChain();
    const nine = Array.from({ length: 9 }, (_, i) => share('K', i));
    for (const s of nine) mine([s]);
    settleOut();
    const first = claim(chain, { keySecret: 'K', shares: open(nine.slice(0, 8)) });
    const ninth = claim(chain, { keySecret: 'K', shares: open(nine.slice(8)) });
    assert.equal(first.tags.length, CLAIM_SLOTS);
    assert.equal(ninth.tags.length, CLAIM_SLOTS);
    const credited = nine.reduce((a, s) => a + chain.shares.get(s.id).credit, 0n);
    for (const s of nine) assert.ok(chain.shares.get(s.id).credit > 0n, `${s.id} has credit`);
    assert.equal(first.amount + ninth.amount, credited * FEE_DEN, 'all nine shares are collected under one claim key; none is stranded');
  });

  it('(b) a share earned after an earlier claim under the same claim key is claimable', () => {
    const { chain, mine, settleOut } = claimChain();
    const early = [share('K', 0), share('K', 1), share('K', 2)];
    for (const s of early) mine([s]);
    settleOut();
    claim(chain, { keySecret: 'K', shares: open(early) });
    const late = share('K', 3);
    mine([late]);
    assert.throws(() => claim(chain, { keySecret: 'K', shares: open([late]) }), /still in the credit window/, 'a share is claimed once its credit is final');
    settleOut();
    const out = claim(chain, { keySecret: 'K', shares: open([late]) });
    assert.ok(chain.shares.get(late.id).credit > 0n);
    assert.equal(out.amount, chain.shares.get(late.id).credit * FEE_DEN, 'the later share is collected in full under the same key');
  });

  it('(c) a double claim of one share is refused', () => {
    const { chain, mine, settleOut } = claimChain();
    const s0 = share('K', 0);
    mine([s0]);
    settleOut();
    claim(chain, { keySecret: 'K', shares: open([s0]) });
    assert.throws(() => claim(chain, { keySecret: 'K', shares: open([s0]) }), /nullifier already seen/, 'the same share in a second claim');
    assert.throws(() => claim(chain, { keySecret: 'K', shares: open([s0, s0]) }), /once in a claim|nullifier already seen/, 'the same share twice in one claim');
    const t0 = share('T', 0);
    mine([t0]);
    settleOut();
    assert.throws(() => claim(chain, { keySecret: 'T', shares: open([t0, t0]) }), /once in a claim/, 'a fresh share listed twice in one claim');
    claim(chain, { keySecret: 'T', shares: open([t0]) });
    assert.throws(() => claim(chain, { keySecret: 'T', shares: open([t0]) }), /nullifier already seen/);
  });

  // The property tested: a share's tag is a one-way function of two secrets the chain never sees, the claim key's and
  // the share's own commitment secret. So (1) the tag function cannot be evaluated without the share's secret; (2)
  // every share has its own tag, even under one claim key, so two claims under one key share no tag; (3) no tag equals
  // anything that can be computed from public share data (the share's id, commitment, tier, position or credit, raw or
  // hashed, or the tag function itself fed public data in place of the secrets); (4) a claim lists its twenty-six tags in
  // sorted order and every tag, real or dummy, has the same form, so slot order and form say nothing about which shares
  // it holds or how many. A model cannot prove a hash one-way; this pins that the tag takes the secret and that public
  // data matches none.
  it("(d) a claim's tags cannot be linked to share IDs: each tag takes the share's own secret, and public data matches none", () => {
    const { chain, mine, settleOut } = claimChain();
    const shares = Array.from({ length: 16 }, (_, i) => share('K', i));
    for (const s of shares) mine([s]);
    settleOut();
    assert.equal(shareTag.length, 2, 'the tag function takes the claim key and the share secret');
    assert.throws(() => shareTag('K'), /share secret/, 'no tag without the share secret');
    const tags = shares.map((s) => shareTag('K', s.secret));
    assert.equal(new Set(tags).size, shares.length, 'every share under one key has its own tag');
    const c1 = claim(chain, { keySecret: 'K', shares: open(shares.slice(0, 8)) });
    const c2 = claim(chain, { keySecret: 'K', shares: open(shares.slice(8)) });
    assert.equal(c1.tags.filter((t) => c2.tags.includes(t)).length, 0, 'two claims under one key show no common tag');
    const hash = (x) => createHash('sha256').update(String(x)).digest('hex');
    for (const c of [c1, c2]) {
      assert.equal(c.tags.length, CLAIM_SLOTS);
      assert.deepEqual(c.tags, [...c.tags].sort(), 'tags are listed in sorted order');
      for (const t of c.tags) assert.match(t, /^[0-9a-f]{64}$/, 'real and dummy tags have one form');
    }
    for (const [i, s] of shares.entries()) {
      const c = i < 8 ? c1 : c2;
      assert.ok(c.tags.includes(tags[i]), `${s.id}: the claim shows its tag`);
      const entry = chain.shares.get(s.id);
      const pub = [s.id, entry.commitment, String(s.tier), String(entry.start), String(entry.end), String(entry.credit)];
      const candidates = [...pub, ...pub.map(hash)];
      for (const x of pub) for (const y of pub) candidates.push(shareTag(x, y));
      for (const x of pub) candidates.push(shareTag('K', x));
      for (const cand of candidates) {
        assert.equal(c1.tags.includes(cand) || c2.tags.includes(cand), false, `${s.id}: public data gives no tag`);
      }
      for (const other of shares) if (other !== s) assert.notEqual(shareTag('K', other.secret), tags[i], 'another share secret gives another tag');
    }
  });

  it('claims: twenty-six slots at most, each commitment opened with its own key, credit final, refused whole, the pool fee taken out of the share\'s credit and claimed under the pool key', () => {
    const { chain, mine, settleOut } = claimChain();
    const nine = Array.from({ length: 9 }, (_, i) => share('X', i));
    for (const s of nine) mine([s]);
    // One more than a claim's slots is refused for that alone, before anything else is looked at.
    assert.throws(() => claim(chain, { keySecret: 'X', shares: open(Array.from({ length: CLAIM_SLOTS + 1 }, (_, i) => nine[i % 9])) }), /at most twenty-six shares/);
    assert.equal(CLAIM_SLOTS, 26);
    // The first share has left every window (the eight later shares and nine header shares put 17 units after it;
    // N = 4); the last is still in one.
    assert.equal(creditFinal(chain, nine[0].id), true);
    assert.equal(creditFinal(chain, nine[8].id), false);
    assert.throws(() => claim(chain, { keySecret: 'X', shares: open([nine[0], nine[8]]) }), /still in the credit window/, 'refused while the credit can still grow');
    settleOut();
    assert.equal(creditFinal(chain, nine[8].id), true);
    assert.throws(() => claim(chain, { keySecret: 'Y', shares: open(nine.slice(0, 2)) }), /does not open/, 'another key cannot claim the shares');
    assert.throws(() => claim(chain, { keySecret: 'X', shares: [{ id: 'nope', secret: 'x' }] }), /no such share/);
    // A refused claim records nothing: the same shares are then claimable.
    const ok = claim(chain, { keySecret: 'X', shares: open(nine.slice(0, 8)) });
    assert.ok(ok.amount > 0n);
    // Pool fee (Supply P2-1): a share mined through a pool at 2% commits to the pool's claim key; the fee is taken out
    // of the share's credit, never minted on top. A miner claim that states the whole credit is refused; the miner
    // claims its credit less the fee and the pool the fee part with its own key: together exactly the share's credit.
    const { chain: pc, mine: pmine, settleOut: psettle } = claimChain();
    const feeSecret = 'pool-fee-secret-0';
    const pooled = share('M', 0, { fee: 200n, feeCommitment: commitShare('P', feeSecret) });
    pmine([pooled]);
    psettle();
    const credit = pc.shares.get(pooled.id).credit;
    assert.ok(credit > 0n);
    assert.throws(() => claim(pc, { keySecret: 'M', shares: open([pooled]), amount: credit * FEE_DEN }), /the amount claimed is the summed credit less any pool fee/, 'a miner claim of the whole credit is refused');
    const miner = claim(pc, { keySecret: 'M', shares: open([pooled]), amount: credit * (FEE_DEN - 200n) });
    assert.throws(() => claim(pc, { keySecret: 'M', shares: [{ id: pooled.id, secret: feeSecret }], kind: 'fee' }), /does not open/, 'only the pool key opens the fee commitment');
    assert.throws(() => claim(pc, { keySecret: 'P', shares: [{ id: pooled.id, secret: feeSecret }], kind: 'fee', amount: credit * 201n }), /less any pool fee|the amount claimed/, 'a pool claim above the fee is refused');
    const pool = claim(pc, { keySecret: 'P', shares: [{ id: pooled.id, secret: feeSecret }], kind: 'fee' });
    assert.equal(miner.amount, credit * (FEE_DEN - 200n));
    assert.equal(pool.amount, credit * 200n);
    assert.equal(miner.amount + pool.amount, credit * FEE_DEN, 'the share is collected exactly once, split by its fee, never more than its credit');
    assert.throws(() => claim(pc, { keySecret: 'P', shares: [{ id: pooled.id, secret: feeSecret }], kind: 'fee' }), /nullifier already seen/);
  });

  it("the finder's fill is credited to the finder's own share and claimed like a share: a commitment to the finder's claim key in the coinbase, its own tag, final once out of every window (Supply P3-3)", () => {
    const chain = newChain({ bits: 2, k: 1 });
    perRho(chain);
    const out = settle(chain, { shares: [], R: 50n, finder: 'F', finderTier: 1, finderCommitment: commitShare('F', 'fill-secret') });
    const own = out.entries.find((e) => e.share === 'block@1');
    assert.ok(own, "a block with no shares credits its finder's own share");
    assert.ok(own.fill > 0n, 'the missing work is filled by the block\'s own proof of work');
    assert.equal(own.credit, out.total, "the whole total goes to the finder's own share");
    assert.throws(() => claim(chain, { keySecret: 'G', shares: [{ id: 'block@1', secret: 'fill-secret' }] }), /does not open/, 'only the finder\'s key opens it');
    assert.throws(() => claim(chain, { keySecret: 'F', shares: [{ id: 'block@1', secret: 'fill-secret' }] }), /still in the credit window/, 'claimed once its credit is final');
    for (let i = 0; i < 4; i++) settle(chain, { shares: [ownCommitment({ id: `o${i}`, miner: 'o', tier: 0 })], R: 50n, finder: 'G', finderTier: 0, finderCommitment: coinbase('G') });
    let r;
    assert.doesNotThrow(() => { r = claim(chain, { keySecret: 'F', shares: [{ id: 'block@1', secret: 'fill-secret' }] }); }, "the finder's share has a claim path");
    const credit = chain.shares.get('block@1').credit;
    assert.ok(credit > out.total, 'later windows add to its credit');
    assert.equal(r.amount, credit * FEE_DEN, 'its whole credit is collected');
    assert.throws(() => claim(chain, { keySecret: 'F', shares: [{ id: 'block@1', secret: 'fill-secret' }] }), /nullifier already seen/, 'it is claimed once');
  });
});

// Lane round on a0bce6de, following the averaged-window ruling ("the finder's own share (the block header, at its
// committed tier)"): the header share's rules H1-H4, and the exact finality boundary (CA P3-3).
describe("DINS reference model: the block header is its finder's share, counted once", () => {
  // H1: the header law. 'nested' (the paper's) pays solo; 'header-extra' (the block target checked on another value,
  // so the hash that finds a block, when it also meets its tier, is counted twice: as an ordinary share and as the
  // header) pays a tier-0 miner less. The Supply lane's Monte Carlo of that variant gave 0.4824 and 0.4581 for the
  // tier-0 miner; the exact figures are below. The other reading (the header not credited at all) is the window that
  // ends before the finder's share, 43/81 and 38/81 in (1).
  const HEADER_CASES = [
    { name: 'tiers 0 and 1, block target 2^2', bits: 2, k: 1, mix: [{ miner: 'a', hashrate: 1, tier: 0 }, { miner: 'b', hashrate: 1, tier: 1 }], extra: ['4235/8788', '4553/8788'], approx: 0.4824 },
    { name: 'tiers 0 and 2, block target 2^3', bits: 3, k: 1, mix: [{ miner: 'a', hashrate: 1, tier: 0 }, { miner: 'b', hashrate: 1, tier: 2 }], extra: ['3980386111155/8698195555424', '4717809444269/8698195555424'], approx: 0.4581 },
  ];

  it("(9) H1: the block target is checked on the finder's share hash, so the hash that finds a block is its finder's share, counted once: a tier-0 miner gets exactly its solo share, where the header counted again pays it less (Supply P2-6)", () => {
    assert.equal(typeof dins.findsBlock, 'function', 'the model checks the block target on the share hash (findsBlock)');
    assert.equal(typeof dins.shearHash, 'function', "the share hash is the ShearHash of the share's header, commitment inside (shearHash)");
    const chain = newChain({ bits: 4, k: 1 });
    let blocks = 0;
    for (let i = 0; i < 2048; i++) {
      const commitment = commitShare('M', `nine-secret-${i}`);
      for (const tier of [0, 2, 4]) {
        const r = dins.findsBlock(chain, { tier, template: 'nine', nonce: `nonce-${i}`, commitment });
        if (!r.block) continue;
        blocks += 1;
        assert.equal(r.share, true, `nonce-${i}: a hash that meets the block target meets its tier`);
      }
    }
    assert.ok(blocks > 0, 'some hashes find a block');
    for (const c of HEADER_CASES) {
      const nested = exactExpectation({ bits: c.bits, k: c.k, mix: c.mix });
      assert.deepEqual(credits(nested, c.mix), soloShares(c.mix), `${c.name}: the paper's law pays each miner exactly its solo share`);
      const extra = exactExpectation({ bits: c.bits, k: c.k, mix: c.mix, law: 'header-extra' });
      assert.deepEqual(credits(extra, c.mix), c.extra, `${c.name}: the header counted again`);
      assert.ok(extra.credit[0] * 2n < extra.den, `${c.name}: the tier-0 miner gets less than 1/2`);
      const approx = Number((extra.credit[0] * 1000000n) / extra.den) / 1e6;
      assert.ok(Math.abs(approx - c.approx) < 0.001,`${c.name}: ${approx} is about ${c.approx}, the lane's Monte Carlo figure`);
      assert.equal(extra.paidEveryLeaf, true, `${c.name}: the total is still paid exactly; only the split is wrong`);
    }
    // The model refuses the header share counted again, by its commitment (the same share hash) or by its id.
    const cb = commitShare('F', 'header-once');
    const twice = newChain({ bits: 2, k: 1 });
    settle(twice, { shares: [], R: 1n, finder: 'F', finderTier: 1, finderCommitment: cb });
    assert.throws(() => settleBlock(twice, { shares: [{ id: 'again', miner: 'F', tier: 1, commitment: cb }], R: 1n, finder: 'G', finderTier: 0, finderCommitment: commitShare('G', 'g-once') }), /counted once/, 'the header share is never also committed as an ordinary share');
    assert.throws(() => settleBlock(twice, { shares: [{ id: 'block@1', miner: 'F', tier: 1 }], R: 1n, finder: 'G', finderTier: 0, finderCommitment: commitShare('G', 'g-twice') }), /counted once/, 'nor under its own id');
  });

  it('(10) H2: a tier above the block target is refused, for the header and for any share; a tier at it is accepted (Supply P3-4)', () => {
    const fresh = () => newChain({ bits: 2, k: 1 });
    assert.throws(() => settleBlock(fresh(), { shares: [], R: 1n, finder: 'f', finderTier: 3, finderCommitment: coinbase('f') }), /block target/, 'bits 2, finderTier 3 is refused');
    assert.throws(() => settleBlock(fresh(), { shares: [ownCommitment({ id: 'x', miner: 'x', tier: 3 })], R: 1n, finder: 'f', finderTier: 0, finderCommitment: coinbase('f') }), /block target/, 'a tier-3 share under a block target of 2^2 is refused');
    const at = settle(fresh(), { shares: [ownCommitment({ id: 'y', miner: 'y', tier: 2 })], R: 1n, finder: 'f', finderTier: 2, finderCommitment: coinbase('f') });
    assert.equal(sum(at.entries), at.total, 'a tier at the block target is accepted');
    assert.equal(typeof dins.findsBlock, 'function', 'the model checks share hashes against tiers (findsBlock)');
    assert.throws(() => dins.findsBlock(fresh(), { tier: 3, template: 't', nonce: 'n', commitment: 'c' }), /block target/, 'no hash is checked at a tier above the block target');
  });

  it("(11) H3: every block names its finder's committed tier and carries the finder's coinbase commitment; a block without either is refused and changes nothing (CA P3-2)", () => {
    const chain = newChain({ bits: 2, k: 1 });
    assert.throws(() => settleBlock(chain, { shares: [], R: 1n, finder: 'F', finderCommitment: commitShare('F', 'no-tier') }), /tier/, 'no default tier');
    assert.throws(() => settleBlock(chain, { shares: [], R: 1n, finder: 'F', finderTier: 0 }), /commitment/, 'a block with no finder commitment is invalid');
    assert.throws(() => settleBlock(chain, { shares: [{ id: 'x', miner: 'x', tier: 0 }], R: 1n, finder: 'F', finderTier: 0 }), /commitment/, 'with shares too');
    assert.equal(chain.height, 0, 'a refused block changes nothing');
    assert.equal(chain.units, 0n, 'no share entered');
  });

  it('(12) H3: two blocks by one finder carry unlinkable coinbase commitments, made afresh for every block; a repeated one is refused (PA P3-21)', () => {
    const chain = newChain({ bits: 2, k: 1 });
    const first = commitShare('F', 'coinbase-1');
    const second = commitShare('F', 'coinbase-2');
    assert.notEqual(first, second, 'one claim key, two fresh secrets: two commitments');
    settle(chain, { shares: [], R: 1n, finder: 'F', finderTier: 0, finderCommitment: first });
    settle(chain, { shares: [ownCommitment({ id: 'm', miner: 'm', tier: 0 })], R: 1n, finder: 'F', finderTier: 0, finderCommitment: second });
    // Public data gives neither: the claim key with a height, an id or itself in place of the fresh secret.
    for (const pub of ['F', '1', '2', 'block@1', 'block@2', 'm']) {
      assert.notEqual(commitShare('F', pub), first, `${pub}: public data does not give the first commitment`);
      assert.notEqual(commitShare('F', pub), second, `${pub}: public data does not give the second commitment`);
    }
    assert.throws(() => settleBlock(chain, { shares: [], R: 1n, finder: 'F', finderTier: 0, finderCommitment: first }), /afresh/, 'a fixed commitment repeated in a later coinbase is refused');
    assert.equal(chain.height, 2, 'the refused block changes nothing');
    for (let i = 0; i < 4; i++) settle(chain, { shares: [ownCommitment({ id: `o${i}`, miner: 'o', tier: 0 })], R: 1n, finder: 'G', finderTier: 0, finderCommitment: coinbase('G') });
    const c = claim(chain, { keySecret: 'F', shares: [{ id: 'block@1', secret: 'coinbase-1' }, { id: 'block@2', secret: 'coinbase-2' }] });
    assert.notEqual(shareTag('F', 'coinbase-1'), shareTag('F', 'coinbase-2'), 'each header share has its own tag');
    assert.ok(c.tags.includes(shareTag('F', 'coinbase-1')) && c.tags.includes(shareTag('F', 'coinbase-2')), 'both header shares are claimed under the one key');
  });

  it("(13) H3: a pool cannot take the header share's credit without the finder's key: the winning share's commitment is inside its ShearHash input, so the same header under the pool's own commitment is another hash, which neither verifies as the found one nor finds the block, and only the finder's key opens the header share (Supply P3-5)", () => {
    assert.equal(typeof dins.mineTemplate, 'function', 'the model mines a template with a fresh commitment for every search (mineTemplate)');
    const chain = newChain({ bits: 10, k: 1 });
    // The pool supplies the template; the miner puts a fresh commitment of its own into it for every search. The pool
    // would swap in its own commitment.
    const poolC = commitShare('P', 'pool-secret-1');
    const found = [];
    for (let t = 0; found.length < 4 && t < 64; t++) {
      const run = dins.mineTemplate(chain, { miner: 'F', keySecret: 'F', template: `pool-template-${t}`, tier: 0, tries: 4096 });
      if (run.block) found.push(run.block);
    }
    assert.equal(found.length, 4, 'the finder finds four blocks');
    let swapped = 0;
    for (const b of found) {
      assert.throws(() => dins.findsBlock(chain, { tier: 0, template: b.template, nonce: b.nonce, commitment: poolC, hash: b.hash }), /commitment inside/, "the found hash does not verify under the pool's commitment");
      if (dins.findsBlock(chain, { tier: 0, template: b.template, nonce: b.nonce, commitment: poolC }).block) swapped += 1;
    }
    assert.equal(swapped, 0, "none of the finder's four block headers meets the block target under the pool's commitment");
    const small = newChain({ bits: 2, k: 1 });
    settle(small, { shares: [], R: 50n, finder: 'F', finderTier: 0, finderCommitment: found[0].finderCommitment });
    for (let i = 0; i < 4; i++) settle(small, { shares: [ownCommitment({ id: `q${i}`, miner: 'q', tier: 0 })], R: 50n, finder: 'G', finderTier: 0, finderCommitment: coinbase('G') });
    assert.throws(() => claim(small, { keySecret: 'P', shares: [{ id: 'block@1', secret: found[0].secret }] }), /does not open/, "the pool's key does not open the finder's commitment");
    const r = claim(small, { keySecret: 'F', shares: [{ id: 'block@1', secret: found[0].secret }] });
    assert.equal(r.amount, small.shares.get('block@1').credit * FEE_DEN, "the finder collects its header share's whole credit");
  });

  it("(14) H4: the header share's work earns the hash bonus once, in the next block, whose DAG root commits it: two node builds agree on every block's total (WEB P3-1, Supply P3-6)", () => {
    const bonus = 3n;
    const blocks = [
      { finder: 'f', finderTier: 1, shares: [{ id: 'u1', miner: 'a', tier: 2 }, { id: 'u2', miner: 'b', tier: 0 }] },
      { finder: 'g', finderTier: 0, shares: [{ id: 'u3', miner: 'c', tier: 1 }, { id: 'u4', miner: 'a', tier: 0 }, { id: 'u5', miner: 'b', tier: 2 }] },
      { finder: 'f', finderTier: 2, shares: [{ id: 'u6', miner: 'b', tier: 1 }] },
      { finder: 'h', finderTier: 1, shares: [] },
      { finder: 'f', finderTier: 0, shares: [{ id: 'u7', miner: 'c', tier: 0 }, { id: 'u8', miner: 'a', tier: 1 }] },
      { finder: 'g', finderTier: 2, shares: [{ id: 'u9', miner: 'a', tier: 2 }] },
    ].map((blk) => ({ ...blk, shares: blk.shares.map(ownCommitment) }));
    const nodeA = newChain({ bits: 2, k: 2, bonus });
    const nodeB = newChain({ bonus, k: 2, bits: 2 });
    const unitsPerRho = perRho(nodeA);
    let prevHeader = 0n;
    let bonusPaid = 0n;
    for (const [h, blk] of blocks.entries()) {
      const cb = coinbase(blk.finder);
      const R = 9n + BigInt(h);
      const a = settle(nodeA, { shares: blk.shares.map((s) => ({ ...s })), R, finder: blk.finder, finderTier: blk.finderTier, finderCommitment: cb });
      const b = settle(nodeB, { finderCommitment: cb, finderTier: blk.finderTier, R, finder: blk.finder, shares: blk.shares.map(({ tier, miner, id, commitment }) => ({ commitment, tier, id, miner })) });
      // The work this DAG root commits for the first time: its shares and the previous block's header share.
      const work = blk.shares.reduce((x, s) => x + tierWork(s.tier), 0n) + prevHeader;
      assert.equal(a.bonusWork, work, `block ${h + 1}: the hash bonus counts its shares and the previous block's header share`);
      assert.equal(a.total, (R + bonus * work) * unitsPerRho, `block ${h + 1}: the total is R plus the hash bonus on that work`);
      assert.equal(b.total, a.total, `block ${h + 1}: both node builds find the same total`);
      assert.deepEqual(b.entries, a.entries, `block ${h + 1}: and the same credits`);
      assert.equal(sum(a.entries), a.total, `block ${h + 1}: the block pays exactly its total`);
      bonusPaid += work;
      prevHeader = tierWork(blk.finderTier);
    }
    const shareWork = blocks.reduce((x, blk) => x + blk.shares.reduce((y, s) => y + tierWork(s.tier), 0n), 0n);
    const headerWork = blocks.reduce((x, blk) => x + tierWork(blk.finderTier), 0n);
    assert.equal(bonusPaid, shareWork + headerWork - prevHeader, "every header share's bonus is paid once; the last one's is due in the next block");
    const next = settle(nodeA, { shares: [], R: 0n, finder: 'h', finderTier: 0, finderCommitment: coinbase('h') });
    assert.equal(next.bonusWork, prevHeader, "the next block pays the last header share's bonus, once");
  });

  it('(15) a share is final exactly when the earliest later window starts at or after its end (CA P3-3)', () => {
    const chain = newChain({ bits: 2, k: 1 });
    // N = 4. Block 1: x (unit 0), header (unit 1). Block 2: header (unit 2). Position 3: the next block's windows end at
    // 4 or later, and the window [0,4) still covers x.
    settle(chain, { shares: [ownCommitment({ id: 'x', miner: 'a', tier: 0 })], R: 1n, finder: 'F', finderTier: 0, finderCommitment: coinbase('F') });
    settle(chain, { shares: [], R: 1n, finder: 'F', finderTier: 0, finderCommitment: coinbase('F') });
    assert.equal(chain.position, 3n);
    assert.equal(creditFinal(chain, 'x'), false, 'the next window can still reach x');
    const before = chain.shares.get('x').credit;
    settle(chain, { shares: [], R: 1n, finder: 'F', finderTier: 0, finderCommitment: coinbase('F') });
    assert.ok(chain.shares.get('x').credit > before, "and it does: block 3's window [0,4) credits x");
    // Position 4: the earliest later window is [1,5), which starts at x's end, so x is final now, not a block later.
    assert.equal(chain.position, 4n);
    assert.equal(creditFinal(chain, 'x'), true, 'x is final once the earliest later window starts at its end');
    const now = chain.shares.get('x').credit;
    settle(chain, { shares: [], R: 1n, finder: 'F', finderTier: 0, finderCommitment: coinbase('F') });
    assert.equal(chain.shares.get('x').credit, now, 'the next block leaves its credit unchanged');
  });
});

// Lane round on 225f53d1 (PA P2-22, Supply P2-7, P2-8, CA P3-2, WEB P3-1): one binding rule. Every share carries its own
// fresh commitment to the miner's claim key inside its ShearHash input; the share hash is that one hash, met by the
// share's tier and, for a block, by the block target; the block's finder commitment is the winning share's own.
describe("DINS reference model: each share's commitment inside its one share hash", () => {
  /** A miner's search on one template that finds at least `minShares` shares (and a block, when `block` is set). */
  function search(chain, { miner, template, tier, tries, minShares, block = false, pool }) {
    let run;
    for (let t = 0; t < 64; t++) {
      run = dins.mineTemplate(chain, { miner, keySecret: miner, template: `${template}-${t}`, tier, tries, ...(pool ? { pool } : {}) });
      if (run.shares.length >= minShares && (!block || run.block)) return run;
    }
    assert.fail(`no search on ${template} found ${minShares} shares${block ? ' and a block' : ''}`);
  }

  it('(16) many shares from one miner on one template all carry distinct commitments: none is refused, none is linkable by commitment (PA P2-22)', () => {
    assert.equal(typeof dins.mineTemplate, 'function', 'the model mines a template with a fresh commitment for every search (mineTemplate)');
    const chain = newChain({ bits: 8, k: 1 });
    const run = search(chain, { miner: 'M', template: 'one-template', tier: 0, tries: 40, minShares: 8 });
    const cs = run.shares.map((s) => s.commitment);
    assert.equal(new Set(cs).size, cs.length, 'every share on the one template carries its own commitment');
    assert.equal(new Set(run.shares.map((s) => s.nonce)).size, cs.length, 'and its own nonce');
    for (const s of run.shares) {
      const v = dins.findsBlock(chain, { tier: s.tier, template: s.template, nonce: s.nonce, commitment: s.commitment, hash: s.hash });
      assert.equal(v.share, true, `${s.id}: verifies under its own commitment`);
    }
    settle(chain, { shares: plain(run.shares), R: 1n, finder: 'G', finderTier: 0, finderCommitment: coinbase('G') });
    for (const s of run.shares) {
      assert.ok(chain.shares.has(s.id), `${s.id}: not refused`);
      assert.ok(chain.shares.get(s.id).credit > 0n, `${s.id}: credited`);
    }
    // Public data gives no commitment: the claim key with the template, a share's id, nonce or position in place of
    // the fresh secret, and no share's secret opens another share's commitment.
    for (const [i, s] of run.shares.entries()) {
      for (const pub of [s.template, s.id, s.nonce, String(i), 'one-template']) assert.notEqual(commitShare('M', pub), s.commitment, `${s.id}: public data does not give its commitment`);
      for (const o of run.shares) if (o !== s) assert.notEqual(commitShare('M', o.secret), s.commitment, `${s.id}: another share's secret does not open it`);
    }
  });

  it('(17) a share with no commitment is refused and changes nothing (CA P3-2)', () => {
    const chain = newChain({ bits: 2, k: 1 });
    assert.throws(() => settleBlock(chain, { shares: [{ id: 'nc', miner: 'A', tier: 1 }], R: 1n, finder: 'F', finderTier: 0, finderCommitment: coinbase('F') }), /commitment/, 'a share with no commitment is refused');
    assert.equal(chain.height, 0, 'the refused block changes nothing');
    assert.equal(chain.units, 0n, 'no share entered');
    settle(chain, { shares: [ownCommitment({ id: 'ok', miner: 'A', tier: 1 })], R: 1n, finder: 'F', finderTier: 0, finderCommitment: coinbase('F') });
    assert.throws(() => settleBlock(chain, { shares: [ownCommitment({ id: 'ok2', miner: 'A', tier: 0 }), { id: 'nc2', miner: 'A', tier: 0 }], R: 1n, finder: 'F', finderTier: 0, finderCommitment: coinbase('F') }), /commitment/, 'among committed shares too');
    assert.equal(chain.height, 1, 'the refused block changes nothing');
    assert.equal(chain.shares.has('ok2'), false, 'no share of the refused block entered');
    // CA P3-2 (lane round on a78207bc): a null or empty commitment is no commitment, refused the same way.
    for (const commitment of [null, '']) {
      assert.throws(() => settleBlock(chain, { shares: [{ id: `nn-${commitment}`, miner: 'A', tier: 1, commitment }], R: 1n, finder: 'F', finderTier: 0, finderCommitment: coinbase('F') }), /a share without one is refused/, `a ${JSON.stringify(commitment)} commitment is refused`);
      assert.equal(chain.height, 1, `the block with a ${JSON.stringify(commitment)} commitment changes nothing`);
      assert.equal(chain.commitments.has(commitment), false, `${JSON.stringify(commitment)} never enters the seen commitments`);
    }
  });

  it('(18) a header hash entered again under a new id is refused: its work is counted once, never 4 units for one 2-unit hash (CA P3-2)', () => {
    const chain = newChain({ bits: 2, k: 1 });
    const cb = commitShare('F', 'header-hash-once');
    settle(chain, { shares: [], R: 1n, finder: 'F', finderTier: 1, finderCommitment: cb });
    const work = (miner) => chain.stream.filter((s) => s.miner === miner).reduce((a, s) => a + s.work, 0n);
    assert.equal(work('F'), 2n, 'the tier-1 header is 2 units of F');
    // The same hash under a fresh id: it carries the header's own commitment (the commitment is inside the hash), or
    // it is presented with none.
    assert.throws(() => settleBlock(chain, { shares: [{ id: 'again', miner: 'F', tier: 1 }], R: 1n, finder: 'G', finderTier: 0, finderCommitment: coinbase('G') }), /commitment/, 'the header hash re-entered with no commitment is refused');
    assert.throws(() => settleBlock(chain, { shares: [{ id: 'again', miner: 'F', tier: 1, commitment: cb }], R: 1n, finder: 'G', finderTier: 0, finderCommitment: coinbase('G') }), /counted once/, "the header hash re-entered with its own commitment is refused");
    assert.equal(chain.height, 1, 'the refused blocks change nothing');
    settle(chain, { shares: [ownCommitment({ id: 'other', miner: 'H', tier: 0 })], R: 1n, finder: 'G', finderTier: 0, finderCommitment: coinbase('G') });
    assert.equal(work('F'), 2n, 'F holds 2 units of work for its one 2-unit hash, never 4');
  });

  it('(19) grinding: a ShearHash result re-presented under a fresh commitment does not verify, since the commitment is inside the hash input; a fresh commitment is a new hash, new work (Supply P2-8)', () => {
    assert.equal(typeof dins.shearHash, 'function', "the model hashes the share's header, commitment inside (shearHash)");
    assert.equal(dins.shareHash, undefined, 'no share hash over a RandomX result taken outside its input');
    const chain = newChain({ bits: 4, k: 1 });
    const header = { template: 'grind-template', nonce: 'grind-nonce', commitment: commitShare('M', 'grind-1'), tier: 0 };
    const v = dins.shearHash(header);
    assert.equal(dins.findsBlock(chain, { tier: 0, ...header, hash: v }).share, true, 'the hash verifies under its own commitment');
    for (let i = 2; i < 66; i++) {
      const fresh = commitShare('M', `grind-${i}`);
      assert.throws(() => dins.findsBlock(chain, { tier: 0, ...header, commitment: fresh, hash: v }), /commitment inside/, `commitment ${i}: the old result does not verify under it`);
      assert.notEqual(dins.shearHash({ ...header, commitment: fresh }), v, `commitment ${i}: a new commitment is a new hash`);
    }
    assert.throws(() => dins.shearHash({ template: 'grind-template', nonce: 'grind-nonce' }), /commitment/, 'no share hash without its commitment');
  });

  it("(20) the block's finder commitment is the winning share's own commitment; after each share the miner draws a fresh one, so no two shares on the template share a commitment (PA P2-22)", () => {
    assert.equal(typeof dins.mineTemplate, 'function', 'the model mines a template with a fresh commitment for every search (mineTemplate)');
    const chain = newChain({ bits: 3, k: 1 });
    const run = search(chain, { miner: 'F', template: 'block-template', tier: 1, tries: 400, minShares: 1, block: true });
    const { block } = run;
    const win = dins.findsBlock(chain, { tier: block.finderTier, template: block.template, nonce: block.nonce, commitment: block.finderCommitment, hash: block.hash });
    assert.equal(win.block, true, "the block's hash is the winning share's ShearHash, its finder commitment inside");
    assert.equal(win.share, true, 'the winning hash is a share at its tier');
    assert.equal(block.finderCommitment, commitShare('F', block.secret), "the finder commitment opens with the winning share's own secret");
    const all = [...run.shares.map((s) => s.commitment), block.finderCommitment];
    assert.equal(new Set(all).size, all.length, "no share on the template shares the winning share's commitment, or another's");
    const out = settle(chain, { shares: plain(run.shares), R: 1n, finder: 'F', finderTier: block.finderTier, finderCommitment: block.finderCommitment });
    const header = chain.shares.get(`block@${out.height}`);
    assert.equal(header.commitment, block.finderCommitment, "the header share is the winning share, under its own commitment");
    assert.throws(() => settleBlock(chain, { shares: [{ id: block.id, miner: 'F', tier: block.finderTier, commitment: block.finderCommitment }], R: 1n, finder: 'G', finderTier: 0, finderCommitment: coinbase('G') }), /counted once/, 'the winning share is never entered again as an ordinary share');
    for (let i = 0; i < 16; i++) settle(chain, { shares: [ownCommitment({ id: `w${i}`, miner: 'w', tier: 0 })], R: 1n, finder: 'G', finderTier: 0, finderCommitment: coinbase('G') });
    const r = claim(chain, { keySecret: 'F', shares: [{ id: `block@${out.height}`, secret: block.secret }] });
    assert.equal(r.amount, header.credit * FEE_DEN, "the finder claims its header share through the winning share's own commitment");
  });

  it('(21) the committed tier and fee rate are inside the share hash: a tier-0 hash re-presented at tier 2, or with a fee rate added after hashing, does not verify, so 4000 hashes earn 4000 units, never 11807 (Supply P3-7)', () => {
    const chain = newChain({ bits: 4, k: 1, feeRates: [0n, FEE_CAP] });
    const hdr = { template: 't21', nonce: 'n21', commitment: commitShare('M', 's21'), tier: 0, fee: 0n };
    const v = dins.shearHash(hdr);
    const feeCommitment = commitShare('P', 'fee-21');
    assert.notEqual(dins.shearHash({ ...hdr, tier: 2 }), v, 'another tier is another hash');
    assert.notEqual(dins.shearHash({ ...hdr, fee: FEE_CAP, feeCommitment }), v, 'a fee rate added is another hash');
    assert.throws(() => dins.findsBlock(chain, { ...hdr, tier: 2, hash: v }), /inside/, 'a tier-0 hash re-presented at tier 2 is refused');
    assert.throws(() => dins.findsBlock(chain, { ...hdr, fee: FEE_CAP, feeCommitment, hash: v }), /inside/, 'a fee rate added after hashing is refused');
    assert.throws(() => dins.shearHash({ template: 't21', nonce: 'n21', commitment: hdr.commitment }), /tier/, 'no share hash without its tier');
    // Every tier-0 hash, re-presented at the highest tier its value meets: each is refused, so the credit is the work.
    let work = 0n;
    let credit = 0n;
    let retried = 0;
    for (let i = 0; i < 4000; i++) {
      const h0 = { template: 't21-run', nonce: `n${i}`, commitment: commitShare('M', `r21-${i}`), tier: 0, fee: 0n };
      const r = dins.findsBlock(chain, h0);
      assert.equal(r.share, true, 'every hash is a tier-0 share');
      work += 1n;
      let best = 0;
      for (let t = 1; t <= chain.bits; t++) if (r.hash >> BigInt(256 - t) === 0n) best = t;
      let accepted = false;
      if (best > 0) {
        retried += 1;
        try {
          accepted = dins.findsBlock(chain, { ...h0, tier: best, hash: r.hash }).share;
        } catch (err) {
          assert.match(err.message, /inside/, `n${i}: refused because the tier is inside the hash`);
        }
      }
      credit += accepted ? tierWork(best) : tierWork(0);
    }
    assert.ok(retried > 1000, 'many hashes meet a higher tier by value');
    assert.equal(credit, work, '4000 hashes of tier-0 work earn 4000 units, never more by a tier named afterwards');
  });

  it("(22) a pool miner draws a fresh commitment to the pool's claim key for every share: two shares from one pool template carry different fee-key commitments, each opened only by the pool, and a repeated one is refused (PA P2-23)", () => {
    const chain = newChain({ bits: 8, k: 1, feeRates: [0n, FEE_CAP] });
    const run = search(chain, { miner: 'M', template: 'pool-template', tier: 0, tries: 40, minShares: 8, pool: { key: 'P', fee: FEE_CAP } });
    for (const s of run.shares) {
      assert.equal(s.fee, FEE_CAP, `${s.id}: the share commits to the pool's fee rate`);
      assert.equal(typeof s.feeCommitment, 'string', `${s.id}: the share carries a commitment to the pool's claim key`);
    }
    const fcs = run.shares.map((s) => s.feeCommitment);
    assert.equal(new Set(fcs).size, fcs.length, 'every share on the one pool template carries its own fee-key commitment');
    for (const s of run.shares) {
      assert.equal(s.feeCommitment, commitShare('P', s.feeSecret), `${s.id}: the pool's key opens its fee-key commitment`);
      assert.notEqual(s.feeCommitment, commitShare('M', s.feeSecret), `${s.id}: the miner's key does not`);
      for (const pub of [s.template, s.id, s.nonce, 'pool-template']) assert.notEqual(commitShare('P', pub), s.feeCommitment, `${s.id}: public data does not give its fee-key commitment`);
      assert.equal(dins.findsBlock(chain, { tier: s.tier, template: s.template, nonce: s.nonce, commitment: s.commitment, fee: s.fee, feeCommitment: s.feeCommitment, hash: s.hash }).share, true, `${s.id}: verifies with its fee rate and fee-key commitment inside`);
    }
    const pub = (shares) => shares.map(({ id, miner, tier, commitment, fee, feeCommitment }) => ({ id, miner, tier, commitment, fee, feeCommitment }));
    // A share that repeats another's fee-key commitment, or pays a fee with none, is refused and changes nothing.
    const [a, b] = run.shares;
    assert.throws(() => settleBlock(chain, { shares: pub([a, { ...b, feeCommitment: a.feeCommitment }]), R: 1n, finder: 'G', finderTier: 0, finderCommitment: coinbase('G') }), /fee-key commitment/, 'a repeated fee-key commitment is refused');
    assert.throws(() => settleBlock(chain, { shares: pub([{ ...a, feeCommitment: undefined }]), R: 1n, finder: 'G', finderTier: 0, finderCommitment: coinbase('G') }), /fee-key commitment/, 'a fee-paying share with no fee-key commitment is refused');
    assert.equal(chain.height, 0, 'the refused blocks change nothing');
    settle(chain, { shares: pub(run.shares), R: 1n, finder: 'G', finderTier: 0, finderCommitment: coinbase('G') });
    for (let i = 0; i < 300; i++) settle(chain, { shares: [ownCommitment({ id: `z22.${i}`, miner: 'z', tier: 0 })], R: 1n, finder: 'G', finderTier: 0, finderCommitment: coinbase('G') });
    const eight = run.shares.slice(0, 8);
    const pool = claim(chain, { keySecret: 'P', kind: 'fee', shares: eight.map((s) => ({ id: s.id, secret: s.feeSecret })) });
    assert.equal(pool.amount, eight.reduce((x, s) => x + chain.shares.get(s.id).credit * FEE_CAP, 0n), 'the pool claims exactly its fee on each share');
    assert.equal(new Set(eight.map((s) => shareTag('P', s.feeSecret))).size, 8, 'each fee claim slot shows its own tag');
  });

  it("(23) a pool-found block: the finder's share pays its committed pool fee like any share, out of its credit, to the pool's claim key; the block still pays exactly its total (WEB P3-1)", () => {
    const chain = newChain({ bits: 3, k: 1, feeRates: [0n, FEE_CAP] });
    const run = search(chain, { miner: 'F', template: 'pool-block', tier: 1, tries: 400, minShares: 1, block: true, pool: { key: 'P', fee: FEE_CAP } });
    const { block } = run;
    assert.equal(block.finderFee, FEE_CAP, "the winning share carries its committed fee rate");
    assert.equal(block.finderFeeCommitment, commitShare('P', block.feeSecret), "and its own fresh commitment to the pool's claim key");
    const win = dins.findsBlock(chain, { tier: block.finderTier, template: block.template, nonce: block.nonce, commitment: block.finderCommitment, fee: block.finderFee, feeCommitment: block.finderFeeCommitment, hash: block.hash });
    assert.equal(win.block, true, "the block's hash is the winning share's ShearHash, its fee rate inside");
    const pub = run.shares.map(({ id, miner, tier, commitment, fee, feeCommitment }) => ({ id, miner, tier, commitment, fee, feeCommitment }));
    const fresh = () => newChain({ bits: 3, k: 1, feeRates: [0n, FEE_CAP] });
    assert.throws(() => settleBlock(fresh(), { shares: [], R: 1n, finder: 'F', finderTier: 1, finderCommitment: coinbase('F'), finderFee: 150n, finderFeeCommitment: commitShare('P', 'x23') }), /public list/, "the finder's fee rate comes from the public list");
    assert.throws(() => settleBlock(fresh(), { shares: [], R: 1n, finder: 'F', finderTier: 1, finderCommitment: coinbase('F'), finderFee: FEE_CAP }), /fee-key commitment/, "a fee-paying finder's share carries its fee-key commitment");
    const out = settle(chain, { shares: pub, R: 50n, finder: 'F', finderTier: block.finderTier, finderCommitment: block.finderCommitment, finderFee: block.finderFee, finderFeeCommitment: block.finderFeeCommitment });
    assert.equal(sum(out.entries), out.total, 'the block pays exactly its total');
    const own = out.entries.find((e) => e.share === `block@${out.height}`);
    assert.equal(own.fee, FEE_CAP, "the finder's share is credited with its committed fee rate");
    for (let i = 0; i < 16; i++) settle(chain, { shares: [ownCommitment({ id: `w23.${i}`, miner: 'w', tier: 0 })], R: 1n, finder: 'G', finderTier: 0, finderCommitment: coinbase('G') });
    const id = `block@${out.height}`;
    const credit = chain.shares.get(id).credit;
    assert.throws(() => claim(chain, { keySecret: 'F', shares: [{ id, secret: block.secret }], amount: credit * FEE_DEN }), /less any pool fee/, "the finder cannot claim its share's whole credit");
    const miner = claim(chain, { keySecret: 'F', shares: [{ id, secret: block.secret }], amount: credit * (FEE_DEN - FEE_CAP) });
    const pool = claim(chain, { keySecret: 'P', kind: 'fee', shares: [{ id, secret: block.feeSecret }] });
    assert.equal(pool.amount, credit * FEE_CAP, "the pool claims its fee from the finder's share");
    assert.equal(miner.amount + pool.amount, credit * FEE_DEN, "together exactly the finder share's credit, never more");
  });

  it('(24) the fee rate and the fee-key commitment are each inside the share hash: a 1% share re-presented at 2%, or with another fee-key commitment swapped in after hashing, does not verify; a fee with no fee-key commitment has no share hash and a fee rate off the public list is refused (Supply P3-8, CA P3-4)', () => {
    const chain = newChain({ bits: 4, k: 1, feeRates: [0n, FEE_CAP / 2n, FEE_CAP] });
    const s = { template: 't24', nonce: 'n24', commitment: commitShare('M', 's24'), tier: 0, fee: FEE_CAP / 2n, feeCommitment: commitShare('P', 'f24') };
    const v = dins.shearHash(s);
    const swapped = commitShare('P2', 'f24');
    assert.equal(dins.findsBlock(chain, { ...s, hash: v }).share, true, 'the share verifies as it was hashed');
    assert.notEqual(dins.shearHash({ ...s, fee: FEE_CAP }), v, 'another fee rate alone is another hash');
    assert.notEqual(dins.shearHash({ ...s, feeCommitment: swapped }), v, 'another fee-key commitment alone is another hash');
    assert.throws(() => dins.findsBlock(chain, { ...s, fee: FEE_CAP, hash: v }), /inside/, 'a 1% share re-presented at 2% after hashing is refused');
    assert.throws(() => dins.findsBlock(chain, { ...s, feeCommitment: swapped, hash: v }), /inside/, "a fee-key commitment swapped for another pool's key after hashing is refused, so no one can redirect the share's fee");
    assert.throws(() => dins.shearHash({ ...s, feeCommitment: undefined }), /fee-key commitment/, 'a fee-paying share has no share hash without its fee-key commitment');
    assert.throws(() => dins.findsBlock(chain, { ...s, fee: 150n }), /public list/, 'a fee rate off the public list is refused');
  });

  it("(25) a fee-key commitment seen in an earlier block, or a share repeating its block's finder's fee-key commitment, is refused and changes nothing, so every pool fee claim opens a tag of its own and no fee is stranded (Supply P3-9, CA P3-3)", () => {
    const chain = newChain({ bits: 8, k: 1, feeRates: [0n, FEE_CAP] });
    const run = search(chain, { miner: 'M', template: 'pool-repeat', tier: 0, tries: 40, minShares: 3, pool: { key: 'P', fee: FEE_CAP } });
    const pub = (shares) => shares.map(({ id, miner, tier, commitment, fee, feeCommitment }) => ({ id, miner, tier, commitment, fee, feeCommitment }));
    const [a, b, c] = run.shares;
    settle(chain, { shares: pub([a]), R: 1n, finder: 'G', finderTier: 0, finderCommitment: coinbase('G') });
    const h1 = chain.height;
    assert.throws(() => settleBlock(chain, { shares: pub([{ ...b, feeCommitment: a.feeCommitment }]), R: 1n, finder: 'G', finderTier: 0, finderCommitment: coinbase('G') }), /fee-key commitment/, 'a fee-key commitment seen in an earlier block is refused');
    assert.throws(() => settleBlock(chain, { shares: pub([{ ...b, feeCommitment: c.feeCommitment }]), R: 1n, finder: 'F', finderTier: 0, finderCommitment: coinbase('F'), finderFee: FEE_CAP, finderFeeCommitment: c.feeCommitment }), /fee-key commitment/, "a share repeating its block's finder's fee-key commitment is refused");
    assert.equal(chain.height, h1, 'the refused blocks change nothing');
    assert.equal(chain.shares.has(b.id), false, 'the refused share is not entered');
    settle(chain, { shares: pub([b, c]), R: 1n, finder: 'G', finderTier: 0, finderCommitment: coinbase('G') });
    for (let i = 0; i < 300; i++) settle(chain, { shares: [ownCommitment({ id: `z25.${i}`, miner: 'z', tier: 0 })], R: 1n, finder: 'G', finderTier: 0, finderCommitment: coinbase('G') });
    // The stranded-fee case: two entries under one fee-key commitment show one tag, so the second fee claim would be
    // refused as a nullifier already seen. With the repeats refused, every share's fee is claimed, each under its own tag.
    const three = [a, b, c];
    assert.equal(new Set(three.map((s) => shareTag('P', s.feeSecret))).size, 3, 'each fee claim slot shows its own tag');
    const pool = claim(chain, { keySecret: 'P', kind: 'fee', shares: three.map((s) => ({ id: s.id, secret: s.feeSecret })) });
    assert.equal(pool.amount, three.reduce((x, s) => x + chain.shares.get(s.id).credit * FEE_CAP, 0n), 'the pool claims exactly its fee on every share, none stranded');
  });
});
