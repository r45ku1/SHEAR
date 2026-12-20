// The share DAG's bounds (owner ruling C-845, lane findings on Slice 4): how much new share work
// and how many new shares one block may commit, how long a share stays valid, and what the DAG
// keeps in memory. Driven through ShareDag.checkBlock and QPayout.applyBlock. A block seats the
// shares the next block commits (R163, Owner ruling SY-15 A): the count cap holds the seats
// (seat_count), and the next block commits the longest run of them below its window
// (seatsOwed), whatever their number and work.
import test from 'node:test';
import assert from 'node:assert/strict';
import { H } from './qr/suite.js';
import { QLedger } from './qr/ledger.js';
import { QPayout } from './qr/payout.js';
import { blockBody, bodyTemplate } from './qr/block.js';
import { RESERVE_REGTEST } from './qr/reserve.js';
import { QR_REGTEST_BOOK as BOOK } from './qr/params.js';
import * as rules from './qr/share_dag.js';
import {
  walletKeys, honestDagShare, honestDagBlock, attackDagShare, attackDagWire, honestMinedShare, attackPay, referenceVerifySpend, referenceVerifyClaim, referenceProofBytes, devShareHash,
} from './qr/dev_kit.js';


// The clock of these tests' hand-built DAGs: later than every header they make.
const now = () => 1n << 60n;
const { ShareDag, WINDOW_BLOCKS, blockWork, tierWork, shareFloorTier } = rules;
const bitsOf = (whole, frac = 0) => whole * 65536 + frac;
const hex = (b) => b.toString('hex');

// A developer chain: every block at `bitsAt(height)`, a header's time after its parent's.
function scene({ bitsAt = () => bitsOf(6) } = {}) {
  const ledger = new QLedger({ verifySpend: referenceVerifySpend, verifyClaim: referenceVerifyClaim, proofBytes: referenceProofBytes, book: BOOK, reserve: RESERVE_REGTEST });
  const bitsRule = (parent, timeMs) => (timeMs > parent.timeMs ? bitsAt(parent.height + 1) : null);
  const genesis = { id: H('emptyLeaf'), bits: bitsAt(0), timeMs: 1_800_000_000_000n };
  const dag = new ShareDag({ book: BOOK, genesis, shareHash: devShareHash, bitsRule, now });
  const payout = new QPayout({ ledger, dag });
  // `seated`: the shares the tip seated (as honestDagShare made them), which the next block
  // commits. Genesis seats none.
  const s = { ledger, dag, payout, alice: walletKeys(), bob: walletKeys(), seated: [] };
  const body = () => bodyTemplate(blockBody([]), ledger.state());
  s.body = body;
  s.share = (o = {}) => honestDagShare({ dag, keys: s.bob, tier: shareFloorTier(dag.bitsRule(o.parent ?? dag.tip, (o.parent ?? dag.tip).timeMs + 1n)), template: { ...body(), dagRoot: dag.root }, ...o });
  // A block on the tip, as the chain's payout gives its template: it commits what the tip
  // seated and seats `seats`.
  s.blockOf = (seats = [], o = {}) => honestDagBlock({ dag, payout, keys: s.alice, tier: shareFloorTier(dag.bitsRule(dag.tip, dag.tip.timeMs + 1n)), shares: s.seated, seats, ...o });
  s.mine = (seats = [], o = {}) => {
    const made = s.blockOf(seats, o);
    const r = payout.applyBlock([], made.block);
    assert.equal(r.ok, true, r.reason);
    s.seated = seats;
    return { ...made, r };
  };
  // A block on the tip without the payout's template, as an attacker may make it: the DAG
  // checks it (checkBlock) before any template is looked at.
  s.dagBlock = (seats = [], o = {}) => honestDagBlock({ dag, keys: s.alice, tier: 0, shares: s.seated, seats, body: body(), ...o });
  return s;
}

test('a block commits less new share work than its window: every share it commits is in its windows, none is final unpaid', () => {
  // 6 bits: 64 units a block, a window of 512 units, tiers 0 to 6.
  const s = scene();
  s.mine();
  const windowWork = WINDOW_BLOCKS * blockWork(bitsOf(6));
  assert.equal(windowWork, 512n);
  const tiers = [6, 6, 6, 6, 6, 6, 6, 5, 4, 3, 2, 1, 0];
  assert.equal(tiers.reduce((sum, t) => sum + tierWork(t), 0n), windowWork - 1n);
  const shares = tiers.map((tier) => s.share({ tier }));
  // A tier-0 share whose id is above every one of theirs: in id order it comes last.
  const top = shares.map((m) => m.id).sort(Buffer.compare).at(-1);
  let one = s.share({ tier: 0 });
  for (let n = 0; Buffer.compare(one.id, top) <= 0; n++) {
    assert.ok(n < 10_000);
    one = s.share({ tier: 0 });
  }

  // Seats are not held to the window: a block may seat the whole window's work, and more.
  s.mine([...shares, one]);
  // One unit more is the whole window: the first of these shares would be final before any
  // block paid it, while its hash bonus went to others. So the next block commits the longest
  // run of the seats, in id order, below its window: all but the last.
  const bits = bitsOf(6);
  assert.deepEqual(s.dag.seatsOwed(bits).map((e) => e.id), shares.map((m) => m.id).sort(Buffer.compare));
  // A block that commits every seat is refused; the DAG would not take the whole window either,
  // nor would the chain give a template for it.
  const over = s.dagBlock([], { shares: [...shares, one] });
  const refused = s.dag.checkBlock(over.block);
  assert.deepEqual([refused.ok, refused.reason, refused.index], [false, 'share_seats', -1]);
  assert.equal(s.payout.applyBlock([], over.block).reason, 'share_seats');
  const sorted = [...shares, one].sort((a, b) => Buffer.compare(a.id, b.id)).map((m) => m.wire);
  const work = s.dag.checkShares(sorted, bits);
  assert.deepEqual([work.ok, work.reason, work.index], [false, 'block_share_work', shares.length]);
  assert.throws(() => s.blockOf([], { shares: [...shares, one] }), /qr_build_candidate:block_share_work/);
  // Nor may it commit fewer than the run: the share it would leave out is owed.
  const fewer = s.dag.checkBlock(s.dagBlock([], { shares: shares.slice(1) }).block);
  assert.deepEqual([fewer.ok, fewer.reason], [false, 'share_seats']);

  // Just under the window: every unit of every new share is in at least one of the block's
  // windows, and none of them is final yet. The share left out is seated again.
  const full = s.blockOf([one], { shares });
  const r = s.dag.checkBlock(full.block);
  assert.equal(r.ok, true, r.reason);
  const weight = new Map(r.pay.window.map((e) => [hex(e.commitment), e.work]));
  const final = new Set(r.pay.matured.map(hex));
  shares.forEach((made, i) => {
    const k = hex(made.wire.coinbase.commitment);
    assert.ok(weight.get(k) >= tierWork(tiers[i]), `share ${i} is in a window with every unit`);
    assert.equal(final.has(k), false);
  });
  assert.equal(r.pay.newWork, windowWork - 1n + tierWork(0));
  const applied = s.payout.applyBlock([], full.block);
  assert.equal(applied.ok, true, applied.reason);
  s.seated = [one];
  // Each of them holds credit after the block that committed it.
  for (const made of shares) assert.ok(s.payout.accrued(made.wire.coinbase.commitment) > 0n);
  // The share left out is still valid, and the next block commits it.
  const next = s.mine();
  assert.deepEqual(next.block.shares, [one.wire]);
  assert.ok(s.payout.accrued(one.wire.coinbase.commitment) > 0n);
  assert.equal(next.r.ok, true);
});

test('a block seats, and so commits, at most 1,024 new shares, refused before any share is hashed', () => {
  const s = scene();
  assert.equal(rules.MAX_BLOCK_SHARES, 1024);
  assert.equal(BigInt(rules.MAX_BLOCK_SHARES), WINDOW_BLOCKS * rules.FLOOR_SHARES);
  let hashed = 0;
  const counting = new ShareDag({ book: BOOK, genesis: { id: H('emptyLeaf'), bits: bitsOf(6), timeMs: 1_800_000_000_000n }, shareHash: (h) => { hashed += 1; return devShareHash(h); }, bitsRule: s.dag.bitsRule, now });
  const one = s.share({ tier: 0 }).wire;
  // The seats a block names: no more than 1,024, so the run the next block commits is no longer.
  const seats = counting.checkSeats(new Array(1025).fill(one));
  assert.deepEqual({ ok: seats.ok, reason: seats.reason, index: seats.index }, { ok: false, reason: 'seat_count', index: -1 });
  assert.equal(hashed, 0);
  // The shares a block commits, as the DAG and the share pool check them: the same cap.
  const many = counting.checkShares(new Array(1025).fill(one), bitsOf(6));
  assert.deepEqual({ ok: many.ok, reason: many.reason, index: many.index }, { ok: false, reason: 'block_share_count', index: -1 });
  assert.equal(hashed, 0);
  // At the cap the shares themselves are looked at.
  assert.equal(counting.checkSeats(new Array(1024).fill(one)).reason, 'seat:share_repeat');
  assert.ok(hashed > 0);
  hashed = 0;
  assert.equal(counting.checkShares(new Array(1024).fill(one), bitsOf(6)).reason, 'share_repeat');
  assert.ok(hashed > 0);
  // A block that names 1,025 seats is refused for that.
  const block = s.dagBlock([s.share({ tier: 0 })]).block;
  const r = s.dag.checkBlock(attackDagWire(block, 'seats', () => new Array(1025).fill(one)));
  assert.deepEqual([r.ok, r.reason, r.index], [false, 'seat_count', -1]);
  assert.equal(s.dag.checkBlock(block).ok, true);
});

test('a share stays valid across the last eight blocks, the length of the payout window', () => {
  const s = scene();
  assert.equal(rules.SHARE_VALID_BLOCKS, 8);
  assert.equal(BigInt(rules.SHARE_VALID_BLOCKS), WINDOW_BLOCKS);
  const onGenesis = [s.share(), s.share()];
  for (let h = 1; h <= 6; h++) s.mine();
  assert.equal(s.dag.blocks.length, 7);
  assert.equal(s.dag.blocks[0].height, 0);
  // Built on genesis, seated by block 7 and committed by block 8: the eighth block after its
  // parent.
  s.mine([onGenesis[0]]);
  assert.equal(s.dag.blocks.length, 8);
  assert.equal(s.dag.blocks[0].height, 0);
  // Seated by block 8 it is one too late: block 9 could not commit it.
  const late = s.dag.checkBlock(s.dagBlock([onGenesis[1]]).block);
  assert.deepEqual([late.reason, late.index], ['seat_stale', 0]);
  const eighth = s.mine();
  assert.deepEqual(eighth.block.shares, [onGenesis[0].wire]);
  assert.ok(s.payout.accrued(onGenesis[0].wire.coinbase.commitment) > 0n);
  // After block 8 no block may commit a share on genesis: the DAG takes it no more.
  const r = s.dag.checkShares([onGenesis[1].wire], s.dag.tip.bits);
  assert.deepEqual([r.reason, r.index], ['share_stale', 0]);
  assert.equal(s.dag.blocks.length, 8);
  assert.equal(s.dag.blocks[0].height, 1);
});

test('a pool fee rate outside the public list is refused by the payout itself, with or without a DAG', () => {
  const ledger = new QLedger({ verifySpend: referenceVerifySpend, verifyClaim: referenceVerifyClaim, proofBytes: referenceProofBytes, book: BOOK, reserve: RESERVE_REGTEST });
  const payout = new QPayout({ ledger, hashBonusRho: 1n });
  const pool = walletKeys();
  const bob = walletKeys();
  for (const feeBps of [1, 75, 125, 199]) {
    const made = honestMinedShare({ keys: bob, work: 1_000n, feeBps: 200, poolKeys: pool });
    const pay = attackPay({ window: [made.entry], newWork: 0n, matured: [] }, 'window', (w) => [{ ...w[0], feeBps }]);
    assert.equal(payout.applyBlock([], pay).reason, 'pay_fee_rate', `${feeBps} basis points`);
  }
  for (const feeBps of rules.POOL_FEE_RATES_BPS) {
    const made = honestMinedShare({ keys: bob, work: 1_000n, feeBps, poolKeys: pool });
    assert.equal(payout.applyBlock([], { window: [made.entry], newWork: 0n, matured: [] }).ok, true);
  }
});

test('when the target rises the window would start in work that is already final: that work is the finder\'s, never paid again', () => {
  // Blocks 1 to 10 at 5 bits (32 units a block, a window of 256), then one at 8 bits (a window
  // of 2,048 units, longer than the whole line).
  const s = scene({ bitsAt: (h) => (h <= 10 ? bitsOf(5) : bitsOf(8)) });
  const final = new Set();
  const mined = [];
  // Each block commits the two shares the block before seated; block 10 seats one of tier 4.
  for (let h = 1; h <= 10; h++) {
    const made = s.mine(h < 10 ? [s.share({ tier: 3 }), s.share({ tier: 4 })] : [s.share({ tier: 4 })], { tier: 5 });
    made.r.matured.forEach((m) => final.add(hex(m.commitment)));
    mined.push(made);
  }
  assert.ok(final.size > 0, 'shares were final before the target rose');
  const frontier = s.dag.frontier;
  const end = s.dag.end;
  assert.ok(frontier > 0n);
  const notFinal = end - frontier;

  // Block 11 commits the tier-4 share (16 units) block 10 seated.
  const made = s.blockOf([], { tier: 8 });
  assert.equal(made.block.shares.length, 1);
  const r = s.dag.checkBlock(made.block);
  assert.equal(r.ok, true, r.reason);
  const top = tierWork(8);
  const windowWork = WINDOW_BLOCKS * blockWork(bitsOf(8));
  // The window's start (end + 16 - 2,048 + 1) is far behind the frontier, which stays.
  assert.ok(end + 16n - windowWork + 1n < frontier);
  assert.equal(r.next.frontier, frontier);
  assert.deepEqual(r.pay.matured, []);
  for (const e of r.pay.window) assert.equal(final.has(hex(e.commitment)), false, 'a final share is never paid again');
  // Every unit that is not final is in all `top` windows; the finder takes every other unit.
  const others = r.pay.window.slice(0, -1).reduce((sum, e) => sum + e.work, 0n);
  assert.equal(others, top * (notFinal + 16n));
  assert.equal(r.pay.window.at(-1).work, top * windowWork - others);
  assert.deepEqual(r.pay.window.at(-1).commitment, made.wire.coinbase.commitment);
  // The block pays exactly its total, and every rho of it is credit.
  const before = s.payout.paid;
  const applied = s.payout.applyBlock([], made.block);
  assert.equal(applied.ok, true, applied.reason);
  assert.equal(s.payout.paid - before, applied.total.total);
  let held = 0n;
  for (const amount of s.payout.pending.values()) held += amount;
  assert.equal(held + s.ledger.credited, s.payout.paid);
});

test('the DAG keeps share ids and hashes only while a share on that parent could still be committed', () => {
  const s = scene();
  const body = s.body;
  // A block on the tip that seats `seats`: a share the DAG still holds is refused at seating.
  const tryBlock = (seats) => s.dag.checkBlock(s.dagBlock(seats).block);
  const first = s.share({ tier: 2 });
  const firstBlock = s.mine([first, s.share()]);
  // Seated, it may not be seated again by the block that commits it.
  assert.deepEqual([tryBlock([first]).reason, tryBlock([first]).index], ['seat:share_repeat', 0]);
  s.mine([s.share(), s.share()]);
  // While its parent is one of the last eight blocks, a committed share is refused as a repeat.
  assert.deepEqual([tryBlock([first]).reason, tryBlock([first]).index], ['seat:share_repeat', 0]);
  const asShare = { id: firstBlock.id, wire: { header: firstBlock.block.header, coinbase: firstBlock.block.coinbase, template: firstBlock.block.template } };
  assert.equal(tryBlock([asShare]).reason, 'seat:share_repeat');

  for (let h = 3; h <= 40; h++) s.mine([s.share(), s.share()]);
  // 40 blocks, each seating two shares (block h + 1 commits them) and with its own header
  // share. Kept: the shares that build on the last eight blocks (two a block and each next
  // header), and nothing older.
  const most = rules.SHARE_VALID_BLOCKS * 3;
  assert.ok(s.dag.ids.size <= most, `${s.dag.ids.size} ids kept`);
  assert.ok(s.dag.hashes.size <= most, `${s.dag.hashes.size} hashes kept`);
  assert.ok(s.dag.ids.size >= rules.SHARE_VALID_BLOCKS);
  // Every commitment is kept for good: the 40 header shares and the two shares each of blocks
  // 2 to 40 committed (the two block 40 seated are not committed yet).
  assert.equal(s.dag.commitments.size, 40 + 2 * 39);

  // A share whose id was dropped is still refused: its parent is too old to build on.
  assert.deepEqual([tryBlock([first]).reason, tryBlock([first]).index], ['seat_stale', 0]);
  assert.equal(tryBlock([asShare]).reason, 'seat_stale');
  // And its commitment can never be used again.
  const again = attackDagShare({ dag: s.dag, keys: s.bob, tier: 0, template: { ...body(), dagRoot: s.dag.root } }, 'commitment', first.wire.coinbase.commitment);
  assert.equal(tryBlock([again]).reason, 'seat:share_commitment_seen');
  // A share committed inside the window is still a repeat.
  const late = s.share();
  s.mine([late]);
  s.mine();
  assert.equal(tryBlock([late]).reason, 'seat:share_repeat');
});

test('a share on the oldest block it may build on leaves no id or hash behind when that block goes', () => {
  // C-847 item 4. A share on the eighth-newest block is committed in the block that pushes its
  // parent out: its id and hash are dropped with the parent, at once. (It was seated by the
  // block before, when its parent was the seventh-newest: the oldest a seat may build on.)
  const s = scene();
  const body = s.body;
  const tryBlock = (seats) => s.dag.checkBlock(s.dagBlock(seats).block);
  while (s.dag.blocks.length < rules.SHARE_VALID_BLOCKS) s.mine();
  // A seat on the eighth-newest block is refused: the next block could not commit it.
  assert.equal(tryBlock([s.share({ parent: s.dag.blocks[0] })]).reason, 'seat_stale');
  const old = [];
  let seated = null;
  for (let i = 0; i <= 30; i++) {
    const parent = s.dag.blocks[1];
    const share = i < 30 ? s.share({ parent }) : null;
    const made = s.mine(share ? [share] : []);
    if (seated) {
      assert.deepEqual(made.block.shares, [seated.share.wire], `block ${i}: commits the seat`);
      assert.equal(s.dag.blocks.some((b) => b.id.equals(seated.parent.id)), false, 'its parent has left');
      assert.equal(s.dag.ids.has(hex(seated.share.id)), false, `block ${i}: id kept`);
      old.push({ share: seated.share, made });
    }
    seated = share && { share, parent };
  }
  assert.equal(old.length, 30);
  // What is kept is what a share on one of the eight blocks could repeat: each block's own
  // header share but the oldest's, and nothing of the thirty.
  assert.equal(s.dag.ids.size, rules.SHARE_VALID_BLOCKS - 1);
  assert.equal(s.dag.hashes.size, rules.SHARE_VALID_BLOCKS - 1);
  assert.equal(s.dag.marksOf.size, rules.SHARE_VALID_BLOCKS - 1);
  // None of them can be seated (so committed) again: the parent is too old, and the commitment
  // is taken for good.
  for (const { share } of [old[0], old[29]]) {
    assert.deepEqual([tryBlock([share]).reason, tryBlock([share]).index], ['seat_stale', 0]);
    assert.equal(s.dag.checkShares([share.wire], s.dag.tip.bits).reason, 'share_stale');
    const again = attackDagShare({ dag: s.dag, keys: s.bob, tier: 0, template: { ...body(), dagRoot: s.dag.root } }, 'commitment', share.wire.coinbase.commitment);
    assert.equal(tryBlock([again]).reason, 'seat:share_commitment_seen');
  }
});
