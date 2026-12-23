// The share DAG and the credit windows of DINS (whitepaper section 5; owner rulings C-843 and
// C-844): which shares enter the DAG, what a block's DAG root commits, how every node finds the
// same windows, and that a block pays exactly its total. Driven through ShareDag.checkBlock and
// QPayout.applyBlock, the entries a block reaches. A block seats the shares the next block
// commits (R163, Owner ruling SY-15 A): a share sent now is seated by the next block and
// committed by the block after that, and a share rule a seat breaks is refused at seating.
import test from 'node:test';
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
import { H } from './qr/suite.js';
import { QLedger } from './qr/ledger.js';
import { QPayout } from './qr/payout.js';
import { shearHashPow } from './qr/pow.js';
import { blockBody, bodyTemplate, seatRoot, NO_SEAT_ROOT } from './qr/block.js';
import { RESERVE_REGTEST } from './qr/reserve.js';
import { QR_REGTEST_BOOK as BOOK, RHO_PER_SHE } from './qr/params.js';
import {
  ShareDag, WINDOW_BLOCKS, FLOOR_SHARES, SHARE_VALID_BLOCKS, POOL_FEE_RATES_BPS, COINBASE_LEN,
  blockWork, tierWork, shareFloorTier, shareTopTier, meetsWork, encodeCoinbase, decodeCoinbase, dagRootAfter,
} from './qr/share_dag.js';
import * as shareRules from './qr/share_dag.js';
import {
  walletKeys, honestDagShare, honestDagBlock, attackDagShare, attackDagBlock, attackDagWire, attackPay, honestMinedShare,
  referenceVerifySpend, referenceVerifyClaim, referenceProofBytes, devShareHash,
} from './qr/dev_kit.js';


// The clock of these tests' hand-built DAGs: later than every header they make.
const now = () => 1n << 60n;
const bitsOf = (whole, frac = 0) => whole * 65536 + frac;
const hex = (b) => b.toString('hex');
const ZERO = Buffer.alloc(48);

// A developer chain: every block at `bitsAt(height)`, a header's time after its parent's.
function scene({ bitsAt = () => bitsOf(6) } = {}) {
  const ledger = new QLedger({ verifySpend: referenceVerifySpend, verifyClaim: referenceVerifyClaim, proofBytes: referenceProofBytes, book: BOOK, reserve: RESERVE_REGTEST });
  const bitsRule = (parent, timeMs) => (timeMs > parent.timeMs ? bitsAt(parent.height + 1) : null);
  const genesis = { id: H('emptyLeaf'), bits: bitsAt(0), timeMs: 1_800_000_000_000n };
  const newDag = () => new ShareDag({ book: BOOK, genesis, shareHash: devShareHash, bitsRule, now });
  const dag = newDag();
  // What a header's body root covers besides the DAG root and the coinbase. Item 4b binds it
  // to the block's own body; the share rules only need it under the header.
  const body = bodyTemplate(blockBody([]), ledger.state());
  // `seated`: the shares the tip seated (as honestDagShare made them), which the next block
  // commits. Genesis seats none.
  const s = { ledger, dag, newDag, body, alice: walletKeys(), bob: walletKeys(), pool: walletKeys(), seated: [] };
  s.share = (o = {}) => honestDagShare({ dag, keys: s.bob, tier: shareFloorTier(dag.bitsRule(o.parent ?? dag.tip, (o.parent ?? dag.tip).timeMs + 1n)), template: { ...body, dagRoot: dag.root }, ...o });
  // A block on the tip: it commits what the tip seated and seats `seats`.
  s.blockOf = (seats = [], o = {}) => honestDagBlock({ dag, keys: s.alice, tier: shareFloorTier(dag.bitsRule(dag.tip, dag.tip.timeMs + 1n)), shares: s.seated, seats, body, ...o });
  // A block as a miner gets it from the chain: the payout's own template for these shares and
  // seats. The caller applies it, and then sets `s.seated` to its seats.
  s.payBlock = (payout, seats = [], o = {}) => honestDagBlock({ dag, payout, keys: s.alice, tier: shareFloorTier(dag.bitsRule(dag.tip, dag.tip.timeMs + 1n)), shares: s.seated, seats, ...o });
  s.mine = (seats = [], o = {}) => {
    const made = s.blockOf(seats, o);
    const r = dag.checkBlock(made.block);
    assert.equal(r.ok, true, r.reason);
    dag.commitBlock(r);
    s.seated = seats;
    return { ...made, r };
  };
  return s;
}

test('the ruled numbers: window 8 blocks of work, floor from 128 shares a block, fee rates 0.5 to 2%, eight blocks', () => {
  assert.equal(WINDOW_BLOCKS, 8n);
  assert.equal(FLOOR_SHARES, 128n);
  assert.equal(SHARE_VALID_BLOCKS, 8);
  assert.deepEqual([...POOL_FEE_RATES_BPS], [50, 100, 150, 200]);
});

test('shares are whole when each one\'s coinbase and template are under its own header, told from the shares alone', () => {
  const { sharesWhole } = shareRules;
  const s = scene();
  const one = s.share().wire;
  const two = s.share({ template: { ...s.body, dagRoot: H('emptyLeaf') } }).wire;
  for (const honest of [[], [one], [one, two], [two, one]]) assert.equal(sharesWhole(honest), true);
  // One share broken, whichever it is: a coinbase or a template that is another share's, a part
  // no share has, or a part missing.
  const broken = [
    attackDagWire(one, 'coinbase', () => two.coinbase),
    attackDagWire(one, 'template', () => two.template),
    attackDagWire(one, 'more', () => 1n),
    attackDagWire(one, 'coinbase', () => undefined),
    attackDagWire(one, 'header', (header) => header.subarray(1)),
    null, 5,
  ];
  for (const [i, bad] of broken.entries()) {
    assert.equal(sharesWhole([bad]), false, `broken ${i}`);
    assert.equal(sharesWhole([two, bad]), false, `broken ${i}, after a whole one`);
  }
  for (const not of [undefined, null, {}, 'x', 5, one]) assert.equal(sharesWhole(not), false);
  // Whether a share shows its work is not asked here: that is its hash's to say.
  assert.equal(sharesWhole([s.share({ tier: 3 }), attackDagShare({ dag: s.dag, keys: s.bob, tier: 3, template: { ...s.body, dagRoot: s.dag.root } }, 'work', 'unmet')].map((x) => x.wire)), true);
});

test('work is 2^bits in whole units, a tier is 2^tier, the floor follows the block target alone', () => {
  assert.equal(blockWork(bitsOf(17)), 1n << 17n);
  assert.equal(blockWork(bitsOf(0)), 1n);
  assert.equal(blockWork(bitsOf(62)), 1n << 62n);
  // 2^17.5 = 185,363.8: rounded down, from whole-number roots, the same on every machine.
  assert.equal(blockWork(bitsOf(17, 0x8000)), 185_363n);
  for (let f = 1; f < 65536; f += 997) assert.ok(blockWork(bitsOf(20, f)) >= blockWork(bitsOf(20, f - 1)));
  assert.ok(blockWork(bitsOf(20, 0xffff)) < 1n << 21n);
  assert.throws(() => blockWork(bitsOf(63)), /qr_bits/);
  assert.throws(() => blockWork(-1), /qr_bits/);
  assert.throws(() => blockWork(1.5), /qr_bits/);
  assert.equal(tierWork(10), 1024n);
  assert.throws(() => tierWork(63), /qr_tier/);

  // 17 bits: 2^17 / 128 = 2^10, so the floor is tier 10 and no tier is above 17.
  assert.equal(shareFloorTier(bitsOf(17)), 10);
  assert.equal(shareTopTier(bitsOf(17)), 17);
  // A hair above 17 bits needs tier 11 to keep a block's worth at 128 floor shares or fewer.
  assert.equal(shareFloorTier(bitsOf(17, 1)), 11);
  assert.equal(shareTopTier(bitsOf(17, 0xffff)), 17);
  assert.equal(shareFloorTier(bitsOf(6)), 0);
  for (const bits of [bitsOf(4), bitsOf(9), bitsOf(12, 0x4000), bitsOf(30, 0xc000)]) {
    const floor = shareFloorTier(bits);
    assert.ok(blockWork(bits) <= FLOOR_SHARES * tierWork(floor));
    if (floor > 0) assert.ok(blockWork(bits) > FLOOR_SHARES * tierWork(floor - 1));
    assert.ok(tierWork(shareTopTier(bits)) <= blockWork(bits));
    assert.ok(tierWork(shareTopTier(bits) + 1) > blockWork(bits));
  }
  // A hash meets `work` units when hash x work is below the hash space: 1 in `work` hashes.
  assert.equal(meetsWork(Buffer.alloc(32, 0xff), 1n), true);
  assert.equal(meetsWork(Buffer.concat([Buffer.from([0x80]), Buffer.alloc(31)]), 2n), false);
  assert.equal(meetsWork(Buffer.concat([Buffer.from([0x7f]), Buffer.alloc(31, 0xff)]), 2n), true);
});

test('a coinbase is 99 bytes: commitment, tier, fee rate from the public list, pool commitment', () => {
  const s = scene();
  const { wire } = s.share({ feeBps: 150, poolKeys: s.pool });
  const bytes = encodeCoinbase(wire.coinbase);
  assert.equal(bytes.length, COINBASE_LEN);
  assert.deepEqual(decodeCoinbase(bytes), wire.coinbase);
  const solo = s.share().wire.coinbase;
  assert.deepEqual(decodeCoinbase(encodeCoinbase(solo)), { ...solo, feeBps: 0, poolCommitment: ZERO });
  for (const feeBps of [1, 75, 201, 0x10000]) assert.throws(() => encodeCoinbase({ ...wire.coinbase, feeBps }), /qr_coinbase_fee/);
  assert.throws(() => encodeCoinbase({ ...wire.coinbase, tier: 63 }), /qr_tier/);
  assert.throws(() => decodeCoinbase(bytes.subarray(1)), /qr_coinbase_len/);
});

test('a block seats the shares it saw, the next commits them with the previous block header, in share id order, under one root', () => {
  const s = scene();
  const other = s.newDag();
  // Block 1 seats three shares, in share id order, under its seat root. Genesis seated none, so
  // block 1 commits none.
  const seated = [s.share(), s.share(), s.share({ feeBps: 100, poolKeys: s.pool })];
  const first = s.mine(seated);
  const ids = [...first.block.seats.map((w) => H('header', w.header))];
  assert.deepEqual(ids, [...ids].sort(Buffer.compare));
  assert.deepEqual(ids, seated.map((m) => m.id).sort(Buffer.compare));
  assert.deepEqual(first.block.template.seatRoot, seatRoot(ids));
  assert.deepEqual(first.block.shares, []);
  assert.deepEqual(first.r.dagRoot, dagRootAfter(ZERO, []));
  assert.deepEqual(first.block.template.dagRoot, first.r.dagRoot);

  // The next block commits block 1's seats, in share id order, and its root commits the first
  // block's own header share with them.
  const more = [s.share(), s.share()];
  const second = s.mine(more);
  assert.deepEqual(second.block.shares.map((w) => H('header', w.header)), ids);
  const want = [...ids, first.id].sort(Buffer.compare);
  assert.deepEqual(second.r.dagRoot, dagRootAfter(first.r.dagRoot, want));
  assert.deepEqual(second.block.template.seatRoot, seatRoot(more.map((m) => m.id).sort(Buffer.compare)));
  // Neither is the block maker's to leave out: a root without the header share is refused, and
  // so is a block that commits fewer of the seats, or another share in place of one.
  const third = s.blockOf([s.share()]);
  const without = attackDagBlock({ dag: s.dag, keys: s.alice, tier: 0, shares: s.seated, body: s.body }, 'dagRoot', dagRootAfter(second.r.dagRoot, more.map((m) => m.id).sort(Buffer.compare)));
  assert.equal(s.dag.checkBlock(without.block).reason, 'dag_root');
  assert.equal(s.dag.checkBlock(attackDagWire(third.block, 'shares', (w) => w.slice(1))).reason, 'share_seats');
  const swapped = s.dag.checkBlock(attackDagWire(third.block, 'shares', (w) => [s.share().wire, w[1]]));
  assert.deepEqual([swapped.reason, swapped.index], ['share_seats', 0]);
  assert.equal(s.dag.checkBlock(third.block).ok, true);
  // A block that seats none carries the root of no seats.
  assert.deepEqual(s.blockOf([]).block.template.seatRoot, NO_SEAT_ROOT);

  // Another node that sees the same blocks finds the same roots and the same pay statements.
  for (const b of [first, second]) {
    const r = other.checkBlock(b.block);
    assert.equal(r.ok, true, r.reason);
    assert.deepEqual(r.dagRoot, b.r.dagRoot);
    assert.deepEqual(r.pay, b.r.pay);
    other.commitBlock(r);
  }
});

test('a share enters the DAG once: no commitment, a commitment seen before or a repeated share is refused at seating', () => {
  const s = scene();
  const early = s.share();
  const paid = s.share({ feeBps: 200, poolKeys: s.pool });
  // Block 1 seats them, block 2 commits them and seats `pending`, which block 3 commits.
  s.mine([early, paid]);
  const pending = s.share({ feeBps: 50, poolKeys: s.pool });
  s.mine([pending]);
  const before = { root: s.dag.root, end: s.dag.end, tip: s.dag.tip.id, seen: s.dag.commitments.size, seats: s.dag.seats };
  // A block on the tip commits `pending` and seats `seats`: a seat that breaks a share rule is
  // refused as `seat:<the rule>`, at the seat's place.
  const refused = (seats, o) => {
    const r = s.dag.checkBlock(s.blockOf(seats, o).block);
    assert.equal(r.ok, false);
    return [r.reason, r.index];
  };
  const base = { dag: s.dag, keys: s.bob, tier: 3, template: { ...s.body, dagRoot: s.dag.root } };
  const fee = { ...base, feeBps: 100, poolKeys: s.pool };

  assert.deepEqual(refused([attackDagShare(base, 'commitment', ZERO)]), ['seat:share_commitment', 0]);
  // Seen before: as a share's commitment, as a pool's commitment, in an earlier block.
  assert.deepEqual(refused([attackDagShare(base, 'commitment', early.wire.coinbase.commitment)]), ['seat:share_commitment_seen', 0]);
  assert.deepEqual(refused([attackDagShare(base, 'commitment', paid.wire.coinbase.poolCommitment)]), ['seat:share_commitment_seen', 0]);
  assert.deepEqual(refused([attackDagShare(fee, 'poolCommitment', early.wire.coinbase.commitment)]), ['seat:share_pool_commitment_seen', 0]);
  assert.deepEqual(refused([attackDagShare(fee, 'poolCommitment', paid.wire.coinbase.poolCommitment)]), ['seat:share_pool_commitment_seen', 0]);
  // Seen in a share the same block commits (the tip's seat), as a share's or a pool's commitment.
  assert.deepEqual(refused([attackDagShare(base, 'commitment', pending.wire.coinbase.commitment)]), ['seat:share_commitment_seen', 0]);
  assert.deepEqual(refused([attackDagShare(fee, 'poolCommitment', pending.wire.coinbase.poolCommitment)]), ['seat:share_pool_commitment_seen', 0]);
  // Seen before among the same block's seats: the later of the two by share id is the one refused.
  const one = s.share();
  assert.deepEqual(refused([one, attackDagShare(base, 'commitment', one.wire.coinbase.commitment)]), ['seat:share_commitment_seen', 1]);
  // The same commitment as the block's own header share.
  const finder = s.blockOf([]);
  const copy = attackDagShare(base, 'commitment', finder.wire.coinbase.commitment);
  const withCopy = s.dag.checkBlock(attackDagWire(finder.block, 'seats', () => [copy.wire]));
  assert.deepEqual([withCopy.reason, withCopy.index], ['seat:share_commitment_seen', 0]);
  // A fee-paying share needs a commitment for the pool that is not its own; a share without
  // a fee carries none.
  assert.deepEqual(refused([attackDagShare(fee, 'poolCommitment', ZERO)]), ['seat:share_pool_commitment', 0]);
  assert.deepEqual(refused([attackDagShare(base, 'poolCommitment', randomBytes(48))]), ['seat:share_pool_commitment', 0]);
  // The same share again: committed in an earlier block, committed by this block, or seated
  // twice in one.
  assert.deepEqual(refused([early]), ['seat:share_repeat', 0]);
  assert.deepEqual(refused([pending]), ['seat:share_repeat', 0]);
  const twice = s.blockOf([one]);
  const r = s.dag.checkBlock(attackDagWire(twice.block, 'seats', (w) => [w[0], w[0]]));
  assert.deepEqual([r.reason, r.index], ['seat:share_repeat', 1]);
  // A fee rate off the public list.
  const off = s.dag.checkBlock(attackDagWire(s.blockOf([one]).block, 'seats', (w) => [attackDagWire(w[0], 'coinbase', (c) => ({ ...c, feeBps: 75 }))]));
  assert.deepEqual([off.reason, off.index], ['seat:malformed:qr_coinbase_fee', 0]);

  // Nothing changed, and an honest block still applies, and the next commits its seats.
  assert.deepEqual({ root: s.dag.root, end: s.dag.end, tip: s.dag.tip.id, seen: s.dag.commitments.size, seats: s.dag.seats }, before);
  const last = s.share({ feeBps: 50, poolKeys: s.pool });
  s.mine([one, last]);
  assert.equal(s.dag.commitments.has(`c:${hex(pending.wire.coinbase.commitment)}`), true);
  s.mine();
  for (const c of [one.wire.coinbase.commitment, last.wire.coinbase.commitment, last.wire.coinbase.poolCommitment]) assert.equal(s.dag.commitments.has(`c:${hex(c)}`), true);
});

test('a share meets its committed tier on its own hash: tier, floor, target and coinbase are inside it', () => {
  // 9 bits: 512 units a block, so the floor is tier 2 and the top tier 9.
  const s = scene({ bitsAt: () => bitsOf(9) });
  // Block 1 seats a share: every block below commits it, and seats the share under test.
  s.mine([s.share()]);
  const refused = (share) => {
    const r = s.dag.checkBlock(s.blockOf([share]).block);
    assert.deepEqual([r.ok, r.index], [false, 0]);
    return r.reason;
  };
  const base = { dag: s.dag, keys: s.bob, tier: 4, template: { ...s.body, dagRoot: s.dag.root } };
  assert.equal(shareFloorTier(bitsOf(9)), 2);
  assert.equal(refused(attackDagShare(base, 'tier', 1)), 'seat:share_floor');
  assert.equal(refused(attackDagShare(base, 'tier', 10)), 'seat:share_tier_high');
  assert.equal(s.dag.checkBlock(s.blockOf([s.share({ tier: 2 }), s.share({ tier: 9 })]).block).ok, true);
  // The tier is the high byte of the nonce: a share cannot be shown again at another tier.
  assert.equal(refused(attackDagShare(base, 'nonceTier', 5)), 'seat:share_tier');
  assert.equal(refused(attackDagShare(base, 'work', 'unmet')), 'seat:share_work');
  // The coinbase is under the header's body root: a new commitment, tier or fee needs new work.
  const honest = s.share({ tier: 4 });
  const swap = (field, value) => refused({ ...honest, wire: attackDagWire(honest.wire, 'coinbase', (c) => ({ ...c, [field]: value })) });
  assert.equal(swap('tier', 5), 'seat:share_coinbase');
  assert.equal(swap('feeBps', 100), 'seat:share_coinbase');
  assert.equal(refused({ ...honest, wire: attackDagWire(honest.wire, 'template', (t) => ({ ...t, items: 1n })) }), 'seat:share_coinbase');
  // The target a share carries is the one the difficulty rule gives after its parent.
  assert.equal(refused(attackDagShare(base, 'bits', bitsOf(8))), 'seat:share_bits');
  assert.equal(refused(attackDagShare({ ...base, timeMs: s.dag.tip.timeMs }, 'bits', bitsOf(9))), 'seat:share_time');
  // A seat with a part no share has.
  assert.equal(refused({ ...honest, wire: attackDagWire(honest.wire, 'extra', () => 1) }), 'malformed:seat');

  // The block's own header is a share too, and its same hash meets the block target.
  const blockRefused = (made) => {
    const r = s.dag.checkBlock(made.block);
    assert.deepEqual([r.ok, r.index], [false, -1]);
    return r.reason;
  };
  const own = { dag: s.dag, keys: s.alice, tier: 2, shares: s.seated, body: s.body };
  assert.equal(blockRefused(attackDagBlock(own, 'work', 'unmet')), 'block_work');
  assert.equal(blockRefused(attackDagBlock(own, 'tier', 1)), 'share_floor');
  assert.equal(blockRefused(attackDagBlock(own, 'tier', 10)), 'share_tier_high');
  assert.equal(blockRefused(attackDagBlock(own, 'commitment', ZERO)), 'share_commitment');
  assert.equal(blockRefused(attackDagBlock(own, 'prev', H('emptyLeaf'))), 'block_prev');
  const good = s.blockOf([]);
  assert.equal(blockRefused({ block: attackDagWire(good.block, 'credits', () => []) }), 'malformed:block');
  assert.equal(s.dag.checkBlock(good.block).ok, true);
});

test('a share stays valid across the last eight blocks, and the shares of a block are in id order', () => {
  const s = scene();
  const onGenesis = [s.share(), s.share(), s.share(), s.share()];
  s.mine([onGenesis[0]]);
  s.mine([onGenesis[1]]);
  for (let h = 3; h < SHARE_VALID_BLOCKS - 1; h++) s.mine();
  // Built on genesis, seated by block 7 (genesis is then still one of the seven newest blocks),
  // committed by block 8: the eighth block after its parent.
  assert.equal(s.dag.blocks.length, SHARE_VALID_BLOCKS - 1);
  s.mine([onGenesis[2]]);
  // Seated by block 8 it is one too late: block 9 could not commit it.
  const late = s.dag.checkBlock(s.blockOf([onGenesis[3]]).block);
  assert.deepEqual([late.reason, late.index], ['seat_stale', 0]);
  const nowhere = attackDagShare({ dag: s.dag, keys: s.bob, tier: 0, template: { ...s.body, dagRoot: s.dag.root } }, 'prev', randomBytes(48));
  assert.equal(s.dag.checkBlock(s.blockOf([nowhere]).block).reason, 'seat_stale');
  const tipWork = s.dag.tipShare.work;
  const eighth = s.mine();
  assert.deepEqual(eighth.block.shares, [onGenesis[2].wire]);
  assert.equal(eighth.r.pay.newWork, tierWork(0) + tipWork);
  // After block 8 the DAG takes a share on genesis no more: no block may commit it.
  const stale = s.dag.checkShares([onGenesis[3].wire], s.dag.tip.bits);
  assert.deepEqual([stale.reason, stale.index], ['share_stale', 0]);
  // A share built on any of the seven newest of the last eight blocks is seated; one on the
  // oldest is not (the next block could not commit it).
  assert.equal(s.dag.blocks.length, SHARE_VALID_BLOCKS);
  const [oldest, a, , , b, , , c] = s.dag.blocks;
  const tooOld = s.dag.checkBlock(s.blockOf([s.share({ parent: oldest })]).block);
  assert.deepEqual([tooOld.reason, tooOld.index], ['seat_stale', 0]);
  const three = [s.share({ parent: a }), s.share({ parent: b }), s.share({ parent: c })];
  const made = s.blockOf(three);
  const swapped = s.dag.checkBlock(attackDagWire(made.block, 'seats', (w) => [w[1], w[0], w[2]]));
  assert.deepEqual([swapped.reason, swapped.index], ['seat_order', 1]);
  const seating = s.dag.checkBlock(made.block);
  assert.equal(seating.ok, true, seating.reason);
  s.dag.commitBlock(seating);
  s.seated = three;
  // The next block commits all three, in id order (the share on `a` is then on the oldest of
  // the eight); in any other order they are not the seats.
  const next = s.blockOf();
  const disorder = s.dag.checkBlock(attackDagWire(next.block, 'shares', (w) => [w[1], w[0], w[2]]));
  assert.deepEqual([disorder.reason, disorder.index], ['share_seats', 0]);
  assert.equal(s.dag.blocks[0].id.equals(a.id), true);
  const r = s.dag.checkBlock(next.block);
  assert.equal(r.ok, true, r.reason);
  assert.equal(r.pay.newWork, 3n * tierWork(0) + s.dag.tipShare.work);
});

// Every unit of credited work on one line, and the windows counted one by one: the block pays
// the average of the windows that end after each unit of the finder's own share, each window
// the most recent credited work up to that unit, 8 times the block's target work. Work the line
// does not hold, or that was final before, is the finder's.
class UnitModel {
  constructor() {
    this.owner = [];
    this.shares = [];
    this.final = 0;
  }

  add(share) {
    const work = Number(tierWork(share.wire.coinbase.tier));
    const who = hex(share.wire.coinbase.commitment);
    for (let i = 0; i < work; i++) this.owner.push(who);
    const fee = share.wire.coinbase.feeBps ? hex(share.wire.coinbase.poolCommitment) : null;
    this.shares.push({ who, fee, last: this.owner.length, done: false });
    return work;
  }

  block(bits, added, finder) {
    for (const a of [...added].sort((x, y) => Buffer.compare(x.id, y.id))) this.add(a);
    const end = this.owner.length;
    const top = this.add(finder);
    const me = hex(finder.wire.coinbase.commitment);
    const size = Number(WINDOW_BLOCKS * blockWork(bits));
    const weight = new Map();
    for (let j = 1; j <= top; j++) {
      for (let u = end + j - size + 1; u <= end + j; u++) {
        const who = u >= 1 && u > this.final ? this.owner[u - 1] : me;
        weight.set(who, (weight.get(who) ?? 0n) + 1n);
      }
    }
    this.final = Math.max(this.final, end - size + 1);
    const matured = [];
    for (const sh of this.shares) {
      if (sh.done || sh.last > this.final) continue;
      sh.done = true;
      matured.push(sh.who);
      if (sh.fee) matured.push(sh.fee);
    }
    const window = this.shares.filter((sh) => !sh.done).map((sh) => [sh.who, weight.get(sh.who)]);
    return { window, matured, top: BigInt(top), size: BigInt(size) };
  }
}

test('every node finds the same windows: the average over the units of the finder share, counted unit by unit', () => {
  // Blocks 1 to 12 at 5 bits, 13 to 18 at 8 bits (the window grows eightfold and would reach
  // behind work that is already final), then 5.5 bits.
  const bitsAt = (h) => (h <= 12 ? bitsOf(5) : h <= 18 ? bitsOf(8) : bitsOf(5, 0x8000));
  const s = scene({ bitsAt });
  const model = new UnitModel();
  let seed = 20261212;
  const pick = (n) => {
    seed = (Math.imul(seed, 1103515245) + 12345) >>> 0;
    return (seed >>> 8) % n;
  };
  const final = new Set();
  let finalBeforeRise = 0;
  let tipWork = 0n;
  for (let h = 1; h <= 24; h++) {
    // Block h commits what block h - 1 seated, and seats new shares on any of the seven newest
    // blocks (block h + 1 commits them while their parent is still one of its last eight).
    const shares = s.seated;
    const seats = [];
    const seatable = s.dag.blocks.slice(-(SHARE_VALID_BLOCKS - 1));
    for (let i = pick(4); i > 0; i--) {
      const parent = seatable[pick(seatable.length)];
      const bits = bitsAt(parent.height + 1);
      const tier = shareFloorTier(bits) + pick(shareTopTier(bits) - shareFloorTier(bits) + 1);
      seats.push(s.share({ parent, tier, ...(pick(3) === 0 ? { feeBps: POOL_FEE_RATES_BPS[pick(4)], poolKeys: s.pool } : {}) }));
    }
    const bits = bitsAt(h);
    // A block commits less new share work than its window: seat no more than block h + 1 holds,
    // so it commits them all.
    const room = WINDOW_BLOCKS * blockWork(bitsAt(h + 1));
    while (seats.reduce((sum, sh) => sum + tierWork(sh.wire.coinbase.tier), 0n) >= room) seats.pop();
    const made = s.mine(seats, { tier: shareFloorTier(bits) + pick(shareTopTier(bits) - shareFloorTier(bits) + 1) });
    assert.equal(made.block.shares.length, shares.length);
    const want = model.block(bits, shares, made);
    const got = made.r.pay;

    assert.deepEqual(got.window.map((e) => [hex(e.commitment), e.work]), want.window, `window of block ${h}`);
    assert.deepEqual(got.matured.map(hex), want.matured, `final shares of block ${h}`);
    // The weights are every unit of every window: the block pays exactly its total.
    assert.equal(got.window.reduce((sum, e) => sum + e.work, 0n), want.top * want.size);
    // The finder's own share is last, and a pool share carries its fee into the window.
    assert.deepEqual(got.window.at(-1).commitment, made.wire.coinbase.commitment);
    for (const e of got.window) assert.ok(!final.has(hex(e.commitment)), 'a final share is never paid again');
    // The hash bonus: the work committed for the first time, the previous header among it.
    assert.equal(got.newWork, shares.reduce((sum, sh) => sum + tierWork(sh.wire.coinbase.tier), tipWork));
    tipWork = tierWork(made.wire.coinbase.tier);
    want.matured.forEach((c) => final.add(c));
    if (h === 12) finalBeforeRise = final.size;
  }
  assert.ok(finalBeforeRise > 0, 'shares were final before the target rose');
  assert.ok(final.size > finalBeforeRise);
});

test('the payout takes the block and finds its total and credit from the DAG: every rho is paid once', () => {
  // 4 bits: 16 units a block, a window of 128 units, tiers 0 to 4.
  const s = scene({ bitsAt: () => bitsOf(4) });
  const payout = new QPayout({ ledger: s.ledger, dag: s.dag });
  const model = new UnitModel();
  let paid = 0n;
  let tipWork = 0n;
  const feeShares = [];
  const credited = new Map();
  for (let h = 1; h <= 24; h++) {
    // Block h commits the two shares block h - 1 seated, and seats two new ones.
    const shares = s.seated;
    const seats = [s.share({ tier: h % 5 }), s.share({ tier: 2, feeBps: 200, poolKeys: s.pool })];
    feeShares.push(seats[1]);
    const made = s.payBlock(payout, seats, { tier: (h + 2) % 5 });
    const want = model.block(bitsOf(4), shares, made);
    const before = new Map(payout.pending);
    const r = payout.applyBlock([], made.block);
    assert.equal(r.ok, true, r.reason);
    s.seated = seats;
    assert.deepEqual(r.id, made.id);
    assert.deepEqual(r.dagRoot, made.block.template.dagRoot);
    // The total: the pot and one rho of hash bonus for each unit committed for the first time.
    const newWork = shares.reduce((sum, sh) => sum + tierWork(sh.wire.coinbase.tier), tipWork);
    assert.deepEqual(r.total, { pot: RHO_PER_SHE, hashBonus: newWork, levy: 0n, penalty: 0n, released: 0n, total: RHO_PER_SHE + newWork });
    tipWork = tierWork(made.wire.coinbase.tier);
    paid += r.total.total;
    // Final shares enter the claim tree with all they accrued, and leave the pending credit.
    for (const c of want.matured) {
      assert.ok(before.get(c) > 0n);
      credited.set(c, before.get(c));
      assert.equal(payout.pending.has(c), false);
    }
    assert.equal(r.credits.length, want.matured.length);
    assert.deepEqual(r.matured.map((m) => [hex(m.commitment), m.amount]), want.matured.map((c) => [c, before.get(c)]));
    // The header committed to the ledger as it now stands.
    assert.deepEqual({ ...s.ledger.state() }, Object.fromEntries(Object.keys(s.ledger.state()).map((k) => [k, made.block.template[k]])));
    const pending = [...payout.pending.values()].reduce((a, b) => a + b, 0n);
    assert.equal(pending + s.ledger.credited, paid);
    assert.equal(payout.paid, paid);
  }
  assert.ok(credited.size > 0);
  assert.equal([...credited.values()].reduce((a, b) => a + b, 0n), s.ledger.credited);
  // A pool's fee came out of its share's credit: 2% of each payment, rounded down.
  const done = feeShares.find((f) => credited.has(hex(f.wire.coinbase.commitment)));
  const mine = credited.get(hex(done.wire.coinbase.commitment));
  const fee = credited.get(hex(done.wire.coinbase.poolCommitment));
  assert.ok(fee > 0n && fee <= (mine + fee) / 50n && fee > (mine + fee) / 50n - 24n);
});

test('with a DAG the payout takes no pay statement, and a refused block changes nothing', () => {
  const s = scene();
  const payout = new QPayout({ ledger: s.ledger, dag: s.dag });
  // Block 1 seats a share; every block below commits it.
  const seated = [s.share()];
  assert.equal(payout.applyBlock([], s.payBlock(payout, seated).block).ok, true);
  s.seated = seated;
  const state = () => ({ root: s.dag.root, end: s.dag.end, tip: s.dag.tip.id, seats: s.dag.seats, height: s.ledger.height, paid: payout.paid, pending: new Map(payout.pending) });
  const before = state();

  // A pay statement is not a block: the block maker states no window, work or credit.
  const finder = honestMinedShare({ keys: s.alice, work: 1_000n });
  const stated = attackPay({ window: [finder.entry], newWork: 0n, matured: [] }, 'newWork', () => 1_000_000n);
  assert.equal(payout.applyBlock([], stated).reason, 'malformed:block');
  const made = s.payBlock(payout, [s.share()]);
  assert.equal(payout.applyBlock([], attackDagWire(made.block, 'pay', () => stated)).reason, 'malformed:block');
  // A header mined over a template that is not the chain's: the body and the ledger after the
  // block are not the miner's to state.
  const own = { dag: s.dag, payout, keys: s.alice, tier: 0, shares: s.seated };
  assert.equal(payout.applyBlock([], attackDagBlock(own, 'template', (t) => ({ ...t, items: t.items + 1n })).block).reason, 'block_template');
  assert.equal(payout.applyBlock([], attackDagBlock(own, 'template', (t) => ({ ...t, claimRoot: Buffer.alloc(48, 7) })).block).reason, 'block_template');
  // A block the DAG refuses: it seats a share without a commitment.
  const bad = attackDagShare({ dag: s.dag, keys: s.bob, tier: 0, template: { ...s.body, dagRoot: s.dag.root } }, 'commitment', ZERO);
  assert.equal(payout.applyBlock([], s.blockOf([bad]).block).reason, 'seat:share_commitment');
  // A block the ledger refuses, after the DAG passed it.
  const r = payout.applyBlock([{ kind: 'nothing' }], made.block);
  assert.equal(r.ok, false);
  assert.deepEqual(state(), before);
  assert.equal(payout.applyBlock([], made.block).ok, true);
});

// (QNode.syncChain goes by it: which refusals are of the parts the share DAG judges.)
test('the payout says whether it was the share DAG that refused the last block it was given', () => {
  const s = scene();
  const payout = new QPayout({ ledger: s.ledger, dag: s.dag });
  const own = { dag: s.dag, payout, keys: s.alice, tier: 0, shares: s.seated };
  const unnamed = attackDagShare({ dag: s.dag, keys: s.bob, tier: 0, template: { ...s.body, dagRoot: s.dag.root } }, 'commitment', ZERO);
  const good = s.payBlock(payout, [s.share()]).block;
  const given = (block, txs = []) => {
    const r = payout.applyBlock(txs, block);
    return [r.ok ? null : r.reason, payout.refusedAt];
  };
  // A seat, the block's own header share, and its DAG root: each a verdict of the DAG.
  const byDag = [
    [s.blockOf([unnamed]).block, 'seat:share_commitment'],
    [attackDagBlock(own, 'commitment', ZERO).block, 'share_commitment'],
    [attackDagBlock(own, 'dagRoot', Buffer.alloc(48, 7)).block, 'dag_root'],
  ];
  // Its form, its list, its transactions, its template: none is.
  const after = [
    [() => given(attackDagWire(good, 'next', () => [Buffer.alloc(48, 7)])), 'next_list'],
    [() => given(good, [{ kind: 'nothing' }]), 'tx_kind'],
    [() => given(attackDagBlock(own, 'template', (t) => ({ ...t, items: t.items + 1n })).block), 'block_template'],
  ];
  for (const [block, reason] of byDag) {
    for (const [other, why] of after) {
      assert.deepEqual(given(block), [reason, 'dag']);
      assert.deepEqual(other(), [why, null], `${why} after ${reason}`);
    }
  }
  assert.deepEqual(given(byDag[0][0]), ['seat:share_commitment', 'dag']);
  assert.throws(() => payout.applyBlock(null, good, { body: { items: [] } }), /qr_body_whole/);
  assert.equal(payout.refusedAt, null, 'a body that cannot be read');
  assert.deepEqual(given(byDag[0][0]), ['seat:share_commitment', 'dag']);
  assert.deepEqual(given(good), [null, null], 'a block it takes');
});

test('the payout and its DAG are of one book, and the developer proof of work is for regtest only', () => {
  const s = scene();
  const genesis = { id: H('emptyLeaf'), bits: bitsOf(6), timeMs: 1_800_000_000_000n };
  const bitsRule = () => bitsOf(6);
  const otherBook = H('emptyLeaf');
  assert.throws(() => new ShareDag({ book: otherBook, genesis, shareHash: devShareHash, bitsRule, now }), /qr_dag_dev_hash/);
  assert.throws(() => new ShareDag({ book: otherBook, genesis, shareHash: (header) => H('header', header), bitsRule, now }), /qr_dag_real_pow/);
  const elsewhere = new ShareDag({ book: otherBook, genesis, shareHash: shearHashPow, bitsRule, now });
  assert.throws(() => new QPayout({ ledger: s.ledger, dag: elsewhere }), /qr_payout_dag/);
  assert.throws(() => new QPayout({ ledger: s.ledger, dag: {} }), /qr_payout_dag/);
  assert.throws(() => new ShareDag({ book: BOOK, genesis, shareHash: devShareHash, now }), /qr_dag/);
  assert.throws(() => new ShareDag({ book: BOOK, genesis, shareHash: devShareHash, bitsRule }), /qr_dag/, 'no DAG without a clock');
  assert.throws(() => new ShareDag({ book: BOOK, genesis, shareHash: devShareHash, bitsRule, now, pay: [] }), /qr_dag/);
});
