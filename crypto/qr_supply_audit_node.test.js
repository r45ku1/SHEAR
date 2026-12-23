// R69, the Public Supply Audit (whitepaper section 6), on the QUILL rules (C-927) and the
// Owner's ruling SY-4 B (C-939): no consensus change, the audit is a node and tool replay that
// publishes the figures as plain fields. Checked where they are used: a developer node replays
// its own chain (QNode.supplyAudit), and a tool replays the blocks a node serves and compares
// them with what that node published (auditSupply). The chain here has the pot step at an epoch
// end, a hash bonus moved by a passed ballot, a locked return minted, a lock made and one
// withdrawn: every figure the audit checks moves at least once.
import test from 'node:test';
import assert from 'node:assert/strict';
import { RESERVE_LOCK_UNITS, QR_REGTEST, bookId } from './qr/params.js';
import { QBATCH_KIND } from './qr/batch.js';
import { RESERVE_PERIODS, stepHashBonus } from './qr/reserve.js';
import { potRho, QPayout, sizePenalty, releaseParts } from './qr/payout.js';
import { ShareDag } from './qr/share_dag.js';
import { QLedger } from './qr/ledger.js';
import { pruneProofs, pruneDelivery, prunedTxs, headerId } from './qr/block.js';
import { readFileSync } from 'node:fs';
import { PEER_MSG } from './qr/peer.js';
import { auditSupply, replaySupply, supplyReplay, claimsBeyondHeld, SUPPLY_FIELDS, SUPPLY_STATUSES, SUPPLY_PENDING_REASONS } from './qr/supply.js';
import { walletKeys, devNode, honestNodeMiner, honestQClaim, honestQLockTx, honestLockStates, honestQReserve, attackServed, attackHeader, referenceVerifyReserve, honestQTx, honestQBatch } from './qr/dev_kit.js';

const PI = RESERVE_LOCK_UNITS[0];

let chain = null;
// One chain for the file: built once, only read by the tests.
function built() {
  if (chain) return chain;
  const { node, clock } = devNode();
  const { ledger } = node;
  const alice = walletKeys();
  const miner = honestNodeMiner({ node, keys: alice, clock });
  let at = 10;
  const fresh = () => alice.address((at += 1));
  const coinOf = (note, a, index) => ({ keys: alice, note: { ...note, d: a.d }, index });
  const send = (...txs) => {
    for (const tx of txs) assert.deepEqual(node.submitTx(tx), { ok: true });
    // R163: the next block names them, and the block after it holds them.
    const mined = miner.mineIn(txs, { limit: ledger.blockBytesLimit() });
    assert.equal(mined.txs.length, txs.length);
    const height = node.height;
    miner.settle();
    return { r: mined.r, height, at: txs.map((tx) => miner.placed(mined, tx)) };
  };
  while (miner.credits.length < 32) miner.mine();
  miner.settle();
  const to = alice.address(0);
  const claims = Array.from({ length: 4 }, () => honestQClaim({ ledger, shares: miner.credits.splice(0, 8), addr: to.addr, fee: 10n }));
  const claimed = send(...claims.map((c) => c.tx));
  const coins = claims.map((c, i) => coinOf(c.note, to, claimed.at[i].positions[0]));
  // A block over the size median and a batch (C-952 item 5): 27 coins of one share each, then
  // 25 spends in one block (about 9 MiB, over the 6 MiB median and under twice it) and a batch
  // of two spends. Early, so the 100 blocks of the penalty's release are all on the chain.
  while (miner.credits.length < 27) miner.mine();
  miner.settle();
  const singles = [];
  for (let k = 0; k < 3; k++) {
    const cs = Array.from({ length: 9 }, () => honestQClaim({ ledger, shares: miner.credits.splice(0, 1), addr: to.addr, fee: 10n }));
    const done = send(...cs.map((c) => c.tx));
    cs.forEach((c, i) => singles.push(coinOf(c.note, to, done.at[i].positions[0])));
  }
  const pay = (coin) => ({ inputs: [coin], fee: 100n, outputs: [{ addr: fresh().addr, value: 400n }, { addr: fresh().addr, value: coin.note.value - 500n }] });
  const big = send(...singles.splice(0, 25).map((coin) => honestQTx({ ledger, ...pay(coin) }).tx));
  const batched = send(honestQBatch({ ledger, spends: singles.splice(0, 2).map(pay) }).batch);
  // Epoch 0: two locks of pi SHE.
  const owner = fresh();
  const lockTx = honestQLockTx({ ledger, inputs: coins.splice(0, 1), locks: 2, unit: 0, owner: owner.addr, changeAddr: fresh().addr, fee: 100n });
  const locked = send(lockTx.tx);
  const held = honestLockStates({ built: lockTx, positions: locked.at[0].lockPositions, terms: locked.r.lockTerms, keys: alice, d: owner.d });
  // One full period held: the first lock claims its locked return.
  const period = ledger.reserve.epochBlocks / RESERVE_PERIODS;
  while (ledger.height < (Number(held[0].lock.next) + 1) * period) miner.mine();
  miner.settle();
  const claim = honestQReserve({ ledger, mode: 'claim', lock: held[0], addr: fresh().addr, fee: 100n });
  const claimedAt = send(claim.tx);
  // Epoch 0 ends (the pot steps); a deposit opens epoch 1, where the second lock votes up and
  // the first is withdrawn (a lock that has voted stays until its ballot has closed; C-1223 P2).
  while (!ledger.reserveEpoch().waiting) miner.mine();
  miner.settle();
  send(honestQLockTx({ ledger, inputs: coins.splice(0, 1), locks: 1, unit: 0, owner: fresh().addr, changeAddr: fresh().addr, fee: 100n }).tx);
  const voteTo = fresh();
  const vote = honestQReserve({ ledger, mode: 'vote', lock: held[1], choice: 'up', input: coins[0], addr: voteTo.addr, fee: 100n });
  send(vote.tx);
  send(honestQReserve({ ledger, mode: 'withdraw', lock: { ...claim.next, index: claimedAt.at[0].lockPositions[0] }, addr: fresh().addr, fee: 100n }).tx);
  // Epoch 1 ends with its ballot up; the hash bonus pays 2 rho a unit of work from the next block.
  while (!ledger.reserveEpoch().waiting) miner.mine();
  for (let k = 0; k < 3; k++) miner.mine();
  miner.settle();
  assert.equal(ledger.ballotResult(1), 'up');
  assert.equal(node.payout.hashBonusRho, 2n);
  chain = { node, ledger, claim, bigHeight: big.height, batchHeight: batched.height };
  return chain;
}

// The blocks a node serves, read as the node reads them (QNode.block): a height it does not hold
// throws (qr_node_height), as a real store or server may, never a quiet null.
const served = (node) => (h) => node.block(h);

test('a node replays its own chain from genesis and publishes the figures: verified, each figure as the rules give it, the identity both ways', async () => {
  const { node, ledger, claim } = built();
  const pub = (await node.supplyAudit());
  assert.equal(pub.status, 'verified', `${pub.check} at ${pub.at}`);
  assert.deepEqual([pub.network, pub.book, pub.genesis, pub.height], [QR_REGTEST.name, node.ledger.book.toString('hex'), node.genesis.id.toString('hex'), node.height]);
  // The pot by the schedule, block by block, across the step at the epoch end.
  let pot = 0n;
  for (let h = 1; h <= node.height; h++) pot += potRho(Math.floor((h - 1) / ledger.reserve.epochBlocks));
  assert.ok(node.height > ledger.reserve.epochBlocks, 'the pot stepped');
  assert.equal(pub.potEmitted, pot);
  assert.ok(pub.hashBonusEmitted > 0n);
  assert.equal(pub.lockedReturnMinted, claim.mint);
  assert.equal(pub.lockedReturnMinted, ledger.reserveMinted);
  assert.ok(pub.lockedReturnAccrued >= pub.lockedReturnMinted, 'the mint is within what the full periods held permit');
  assert.equal(pub.lockedShe, ledger.lockedRho());
  assert.equal(pub.lockedShe, 2n * PI, 'three locks made, one withdrawn');
  assert.equal(pub.burned, 0n);
  // The penalty of the block over the median has been released in full: none is carried.
  assert.equal(pub.circulating, pub.potEmitted + pub.hashBonusEmitted + pub.lockedReturnMinted - pub.burned);
  assert.ok(SUPPLY_STATUSES.includes(pub.status));
  for (const k of SUPPLY_FIELDS) assert.equal(typeof pub[k], 'bigint', k);
});

test('a tool replays the blocks a node serves, whole or without their proofs, and finds what it published: verified, difference 0', async () => {
  const { node } = built();
  const pub = (await node.supplyAudit());
  const out = auditSupply({ network: node.network, fetch: served(node), published: pub });
  assert.deepEqual([out.status, out.height, out.difference], ['verified', node.height, 0n]);
  for (const k of SUPPLY_FIELDS) assert.equal(out[k], pub[k], k);
  // The same from bodies that dropped their proofs (as a node serves them 1,000 blocks down).
  const bare = (h) => {
    const b = served(node)(h);
    return b && { ...b, body: pruneProofs(b.body) };
  };
  // Every figure still holds, but no proof was checked again: not 'verified' (C-952 item 1).
  const pruned = auditSupply({ network: node.network, fetch: bare, published: pub });
  assert.deepEqual([pruned.status, pruned.difference, pruned.proofsChecked, pruned.proofsUnchecked], ['unproven', 0n, [], [[1, node.height]]]);
  for (const k of SUPPLY_FIELDS) assert.equal(pruned[k], pub[k], k);
});

test('a chain whose first blocks dropped their proofs: the audit says which heights it checked proofs for, and is unproven, never verified', async () => {
  const { node } = built();
  const pub = (await node.supplyAudit());
  assert.deepEqual([pub.status, pub.proofsChecked, pub.proofsUnchecked], ['verified', [[1, node.height]], []]);
  const cut = Math.floor(node.height / 2);
  const prefix = (h) => {
    const b = served(node)(h);
    return b && (h <= cut ? { ...b, body: pruneProofs(b.body) } : b);
  };
  const out = auditSupply({ network: node.network, fetch: prefix, published: pub });
  assert.deepEqual([out.status, out.height, out.difference], ['unproven', node.height, 0n]);
  assert.deepEqual([out.proofsChecked, out.proofsUnchecked], [[[cut + 1, node.height]], [[1, cut]]]);
  // The replay alone says the same, and stops short of 'verified' on a gap in the middle too.
  const gap = (h) => {
    const b = served(node)(h);
    return b && (h === cut ? { ...b, body: pruneProofs(b.body) } : b);
  };
  const r = replaySupply({ network: node.network, fetch: gap, height: node.height });
  assert.deepEqual([r.status, r.proofsChecked, r.proofsUnchecked], ['unproven', [[1, cut - 1], [cut + 1, node.height]], [[cut, cut]]]);
  // A body without its delivery ciphertexts too cannot be replayed: pending there, never a
  // verdict on the block.
  const lean = (h) => {
    const b = served(node)(h);
    return b && (h === cut ? { ...b, body: pruneDelivery(pruneProofs(b.body)) } : b);
  };
  const l = auditSupply({ network: node.network, fetch: lean, published: pub });
  assert.deepEqual([l.status, l.height, l.reason, l.proofsChecked, l.proofsUnchecked], ['pending', cut - 1, 'lean_body', [[1, cut - 1]], []]);
  // A one-rho figure is still a mismatch, whatever proofs were checked.
  const off = auditSupply({ network: node.network, fetch: prefix, published: { ...pub, potEmitted: pub.potEmitted + 1n } });
  assert.deepEqual([off.status, off.check], ['mismatch', 'published:potEmitted']);
});

test('attack: a published figure one rho off is a mismatch at its height, with the difference', async () => {
  const { node } = built();
  const pub = (await node.supplyAudit());
  const more = auditSupply({ network: node.network, fetch: served(node), published: { ...pub, circulating: pub.circulating + 1n } });
  assert.deepEqual([more.status, more.at, more.check, more.difference], ['mismatch', node.height, 'published:circulating', 1n]);
  for (const k of SUPPLY_FIELDS.filter((f) => f !== 'circulating')) {
    const off = auditSupply({ network: node.network, fetch: served(node), published: { ...pub, [k]: pub[k] + 1n } });
    assert.deepEqual([off.status, off.check, off.difference], ['mismatch', `published:${k}`, 0n], k);
  }
});

test('attack: a block that is not the one the chain holds stops the replay there as a mismatch, and nothing after it is counted', async () => {
  const { node } = built();
  const pub = (await node.supplyAudit());
  const at = 3;
  const fetch = (h) => (h === at ? attackServed(node.block(h), 'template.bytes', (b) => b + 1n) : served(node)(h));
  const out = auditSupply({ network: node.network, fetch, published: pub });
  assert.equal(out.status, 'mismatch');
  assert.equal(out.at, at);
  assert.match(out.check, /^block:/);
  assert.equal(out.height, at - 1, 'the figures stand at the last block that held');
});

test('a replay against another network is unverifiable, and one that cannot have every block is pending', async () => {
  const { node } = built();
  const pub = (await node.supplyAudit());
  // A tool of another network: another name, so another book.
  const other = { ...node.network, name: 'shear-other', book: bookId('shear-other', node.network.genesis.id) };
  assert.equal(auditSupply({ network: other, fetch: served(node), published: pub }).status, 'unverifiable');
  // Published as of another genesis.
  assert.equal(auditSupply({ network: node.network, fetch: served(node), published: { ...pub, genesis: '00'.repeat(48) } }).status, 'unverifiable');
  // The blocks past 5 cannot be had.
  const short = auditSupply({ network: node.network, fetch: (h) => (h <= 5 ? node.block(h) : null), published: pub });
  assert.deepEqual([short.status, short.height, short.reason, short.difference], ['pending', 5, 'no_block', null]);
  // A store that fails says so, by a fixed code: what it threw is not passed on.
  const failing = auditSupply({ network: node.network, fetch: (h) => (h <= 2 ? node.block(h) : node.block(-1)), published: pub });
  assert.deepEqual([failing.status, failing.height, failing.reason], ['pending', 2, 'fetch_failed']);
  assert.equal(JSON.stringify(failing, (k, v) => (typeof v === 'bigint' ? `${v}` : v)).includes('qr_node_height'), false);
  const thrown = replaySupply({ network: node.network, fetch: () => { throw new Error('/some/store/path: EACCES'); }, height: 3 });
  assert.deepEqual([thrown.status, thrown.reason], ['pending', 'fetch_failed']);
  // Every reason a pending audit gives is one of the fixed codes.
  assert.deepEqual(SUPPLY_PENDING_REASONS, ['no_block', 'fetch_failed', 'lean_body', 'time_budget', 'memory_budget', 'no_verdict']);
  for (const r of [short, failing, thrown]) assert.ok(SUPPLY_PENDING_REASONS.includes(r.reason), r.reason);
  assert.equal(replaySupply({ network: node.network, fetch: served(node), height: 5 }).status, 'verified');
});

// A chain for the locked-return bound (C-952 item 2), on a proof system that lets one marked
// claim through: the audit is the check that does not lean on the proofs.
let lockChain = null;
function boundChain() {
  if (lockChain) return lockChain;
  const forged = new Set();
  const verifyReserve = (pub, proof) => (forged.has(pub.lockNf.toString('hex')) ? { ok: true } : referenceVerifyReserve(pub, proof));
  const { node, clock } = devNode({ verifiers: { verifyReserve } });
  const { ledger } = node;
  const alice = walletKeys();
  const miner = honestNodeMiner({ node, keys: alice, clock });
  let at = 10;
  const fresh = () => alice.address((at += 1));
  const send = (...txs) => {
    for (const tx of txs) assert.deepEqual(node.submitTx(tx), { ok: true });
    const mined = miner.mineIn(txs, { limit: ledger.blockBytesLimit() });
    assert.equal(mined.txs.length, txs.length);
    const height = node.height;
    miner.settle();
    return { r: mined.r, height, at: txs.map((tx) => miner.placed(mined, tx)) };
  };
  while (miner.credits.length < 8) miner.mine();
  miner.settle();
  const to = alice.address(0);
  const c = honestQClaim({ ledger, shares: miner.credits.splice(0, 8), addr: to.addr, fee: 10n });
  const coin = { keys: alice, note: { ...c.note, d: to.d }, index: send(c.tx).at[0].positions[0] };
  // Two locks made in the last block of a period: held in full from the next, though they were
  // not live when it began.
  const P = ledger.reserve.epochBlocks / RESERVE_PERIODS;
  const B = (Math.floor((ledger.height + 2) / P) + 1) * P;
  while (ledger.height < B - 2) miner.mine();
  const owner = fresh();
  const lockTx = honestQLockTx({ ledger, inputs: [coin], locks: 2, unit: 0, owner: owner.addr, changeAddr: fresh().addr, fee: 100n });
  const locked = send(lockTx.tx);
  assert.equal(locked.height, B, 'the locks are mined in the last block of a period');
  assert.equal(locked.r.lockTerms.next, BigInt(B / P));
  const held = honestLockStates({ built: lockTx, positions: locked.at[0].lockPositions, terms: locked.r.lockTerms, keys: alice, d: owner.d });
  // Both claim the period they held: every lock that could, so the claims fill its room.
  while (ledger.height < B + P) miner.mine();
  const claims = held.map((lock) => honestQReserve({ ledger, mode: 'claim', lock, addr: fresh().addr, fee: 100n }));
  assert.deepEqual(claims.map((x) => x.tx.num), [BigInt(B / P), BigInt(B / P)]);
  const claimed = send(...claims.map((x) => x.tx));
  const honestTop = node.height;
  // Two more periods pass unclaimed: room the old bound, summed over every period, still had.
  while (ledger.height < B + 3 * P) miner.mine();
  const again = { ...claims[0].next, index: claimed.at[0].lockPositions[0] };
  const forgedClaim = honestQReserve({ ledger, mode: 'claim', lock: again, addr: fresh().addr, fee: 100n, num: BigInt(B / P) });
  forged.add(forgedClaim.tx.lockNf.toString('hex'));
  const over = send(forgedClaim.tx);
  lockChain = { node, honestTop, overHeight: over.height, mint: claims[0].mint };
  return lockChain;
}

test('locks made in the last block of a period are held for the next: an honest claim by every lock that could is verified', async () => {
  const { node, honestTop, mint } = boundChain();
  const r = replaySupply({ network: node.network, fetch: served(node), height: honestTop });
  assert.equal(r.status, 'verified', `${r.check} at ${r.at}`);
  assert.equal(r.fields.lockedReturnMinted, 2n * mint);
  assert.ok(r.fields.lockedReturnAccrued >= r.fields.lockedReturnMinted);
});

test('attack: a claim the proofs let through for a period whose locks have all claimed is a mismatch, though periods since left room', async () => {
  const { node, overHeight } = boundChain();
  const r = replaySupply({ network: node.network, fetch: served(node), height: node.height });
  assert.deepEqual([r.status, r.at, r.check], ['mismatch', overHeight, 'locked_return']);
  assert.ok(r.fields.lockedReturnAccrued > r.fields.lockedReturnMinted, 'the over-mint is inside the room of the periods since');
});

test('the claims of an epoch are held to its periods: those naming a period or one before it, never more than the locks those periods held', async () => {
  // A lock behind names the last period that ended, once for each it held: several claims
  // naming one period are honest while the periods up to it held as many.
  assert.equal(claimsBeyondHeld([0n, 0n, 2n, 2n, 2n], [0n, 0n, 0n, 0n, 6n]), -1);
  assert.equal(claimsBeyondHeld([0n, 0n, 2n, 2n, 2n], [0n, 0n, 2n, 0n, 4n]), -1);
  assert.equal(claimsBeyondHeld([0n, 0n, 2n, 2n, 2n], [0n, 0n, 3n]), 2);
  assert.equal(claimsBeyondHeld([0n, 0n, 2n, 2n, 2n], [0n, 0n, 0n, 0n, 7n]), 4);
  assert.equal(claimsBeyondHeld([0n, 1n], [1n]), 0);
  // A claim on a period the replay has not seen end is beyond any room.
  assert.equal(claimsBeyondHeld([2n, 2n], [0n, 0n, 1n]), 2);
  assert.equal(claimsBeyondHeld([], []), -1);
});

test('attack: one share credit one rho off is a mismatch at the block that made it: credit pending and credit matured are every rho the blocks paid', async () => {
  const { node } = built();
  const pub = await node.supplyAudit();
  // The replay's own payout keeps one share's pending credit a rho high from block 20 on: what a
  // bookkeeping fault in the payout would look like, before that share ever matures.
  const accrued = QPayout.prototype.accrued;
  let skewed = null;
  QPayout.prototype.accrued = function (commitment) {
    const v = accrued.call(this, commitment);
    if (skewed === null && this.ledger.height === 20) {
      skewed = 20;
      return v + 1n;
    }
    return v;
  };
  try {
    const r = replaySupply({ network: node.network, fetch: served(node), height: node.height });
    assert.equal(skewed, 20);
    assert.deepEqual([r.status, r.at, r.check], ['mismatch', 20, 'credit']);
    // The block broke a rule: the result is of the chain to the block before it, height, tip and
    // figures alike, with the block that broke it in `at` (replaySupply's contract).
    const clean = replaySupply({ network: node.network, fetch: served(node), height: 19 });
    assert.deepEqual([clean.status, r.height, r.tip], ['verified', 19, clean.tip]);
    for (const k of SUPPLY_FIELDS) assert.equal(r.fields[k], clean.fields[k], k);
    // The tool finds the same block. Its figures are of block 19 and those shown of the tip, so no
    // like-for-like difference can be worked: difference is null on a block-rule mismatch.
    skewed = null;
    const t = auditSupply({ network: node.network, fetch: served(node), published: pub });
    assert.deepEqual([t.status, t.at, t.check, t.height, t.tip, t.circulating, t.difference], ['mismatch', 20, 'credit', 19, clean.tip, clean.fields.circulating, null]);
  } finally {
    QPayout.prototype.accrued = accrued;
  }
  // Unskewed, the same replay verifies.
  assert.equal(replaySupply({ network: node.network, fetch: served(node), height: node.height }).status, 'verified');
});

test('attack: a levy the payout counts one rho off the levies the block shows is a mismatch at that block, though its total adds up', async () => {
  const { node, batchHeight } = built();
  // The replay's own ledger reads the second spend of the batch one rho high: what a fault in
  // reading a levy would look like. The payout pays that rho as credit and its total adds up
  // (pot + hash bonus + levy - penalty + released); only the levies the block's transactions
  // show, counted by the replay itself, tell it apart.
  const checkBlock = QLedger.prototype.checkBlock;
  let skewed = null;
  QLedger.prototype.checkBlock = function (...args) {
    const r = checkBlock.apply(this, args);
    if (r.ok && skewed === null && this.height === batchHeight - 1) {
      assert.deepEqual(r.items.map((item) => item.pubs.map((pub) => pub.fee)), [[100n, 100n]], 'the batch of two spends, 100 rho each');
      skewed = this.height + 1;
      return { ...r, items: r.items.map((item) => ({ ...item, pubs: item.pubs.map((pub, j) => (j === 1 ? { ...pub, fee: pub.fee + 1n } : pub)) })) };
    }
    return r;
  };
  try {
    const r = replaySupply({ network: node.network, fetch: served(node), height: node.height });
    assert.equal(skewed, batchHeight);
    assert.deepEqual([r.status, r.at, r.check, r.height], ['mismatch', batchHeight, 'levy', batchHeight - 1]);
    // The figures are those of the chain to the block before, not partly after it.
    const clean = replaySupply({ network: node.network, fetch: served(node), height: batchHeight - 1 });
    assert.deepEqual([clean.status, r.tip], ['verified', clean.tip]);
    for (const k of SUPPLY_FIELDS) assert.equal(r.fields[k], clean.fields[k], k);
  } finally {
    QLedger.prototype.checkBlock = checkBlock;
  }
  // Unskewed, the same replay verifies.
  assert.equal(replaySupply({ network: node.network, fetch: served(node), height: node.height }).status, 'verified');
});

test('attack: new work the share DAG states one unit high is a mismatch at its block: the replay finds the new work of each block from its own shares', async () => {
  const { node } = built();
  // The replay's own DAG says block 30 commits one unit more than its shares hold: the payout
  // pays the hash bonus on it, and the replay, counting the work itself, does not.
  const checkShares = ShareDag.prototype.checkShares;
  let skewed = null;
  ShareDag.prototype.checkShares = function (...args) {
    const r = checkShares.apply(this, args);
    if (r.ok && skewed === null && this.tip.height === 29) {
      skewed = 30;
      return { ...r, newWork: r.newWork + 1n };
    }
    return r;
  };
  try {
    const r = replaySupply({ network: node.network, fetch: served(node), height: node.height });
    assert.equal(skewed, 30);
    assert.deepEqual([r.status, r.at, r.check], ['mismatch', 30, 'hash_bonus']);
  } finally {
    ShareDag.prototype.checkShares = checkShares;
  }
});

test('attack: a share committed a second time is a mismatch at that block, even when the DAG lets it through', async () => {
  const { node } = built();
  // Block 45 carries, as a share, the header of block 38: a share block 39 already committed
  // (each block commits the header share of the block before it). Its parent, block 37, is
  // still one of the 8 a share may name, so 45 is the last block that could take it again: the
  // replay still knows it there.
  const x = 45;
  const old = node.block(38);
  const again = { header: old.header, coinbase: old.coinbase, template: old.template };
  const fetch = (h) => {
    const b = served(node)(h);
    return b && (h === x ? { ...b, shares: [...b.shares, again] } : b);
  };
  // A DAG that drops any share it has already committed, so the replay's own count is all
  // that stands.
  const checkShares = ShareDag.prototype.checkShares;
  ShareDag.prototype.checkShares = function (shares, ...rest) {
    return checkShares.call(this, shares.filter((sh) => !this.ids.has(headerId(sh.header).toString('hex'))), ...rest);
  };
  try {
    const r = replaySupply({ network: node.network, fetch, height: node.height });
    assert.deepEqual([r.status, r.at, r.check], ['mismatch', x, 'share_repeat']);
    assert.equal(replaySupply({ network: node.network, fetch: served(node), height: node.height }).status, 'verified');
  } finally {
    ShareDag.prototype.checkShares = checkShares;
  }
});

test('the audit figures follow the whitepaper: fixed vectors for the pot, the hash bonus step, the size penalty and its release', async () => {
  // Pot (whitepaper section 6): 1 SHE a block, 0.01 SHE less each epoch, 0.20 SHE from 80 steps.
  // 1 SHE is 10^11 rho.
  assert.deepEqual([0, 1, 2, 79, 80, 81, 1000].map(potRho), [100_000_000_000n, 99_000_000_000n, 98_000_000_000n, 21_000_000_000n, 20_000_000_000n, 20_000_000_000n, 20_000_000_000n]);
  // The replay's pot on the audit chain, the rule written out: 480 regtest blocks an epoch
  // from genesis, 1 SHE less 0.01 SHE an epoch, never under 0.20 SHE.
  const { node } = built();
  assert.equal(node.ledger.reserve.epochBlocks, 480);
  assert.ok(node.height > 960, 'the chain is in its third epoch of the pot');
  let emitted = 0n;
  for (let h = 1; h <= node.height; h++) {
    const step = 100_000_000_000n - 1_000_000_000n * BigInt(Math.floor((h - 1) / 480));
    emitted += step > 20_000_000_000n ? step : 20_000_000_000n;
  }
  assert.equal((await node.supplyAudit()).potEmitted, emitted);
  // Hash bonus (section 10): 1 rho at launch, one rho a step, never below 1.
  assert.deepEqual([[1n, 'up'], [2n, 'up'], [2n, 'down'], [1n, 'down'], [7n, 'hold']].map(([r, x]) => stepHashBonus(r, x)), [2n, 3n, 1n, 1n, 7n]);
  // Size penalty (C-829): pot x (excess / median)^2 in whole rho, 0 to the median, no block over
  // twice it. Median 6 MiB, pot 1 SHE.
  const M = 6 * 1024 * 1024;
  const pot = 100_000_000_000n;
  assert.equal(sizePenalty({ bytes: M, median: M, pot }), 0n);
  assert.equal(sizePenalty({ bytes: M + M / 4, median: M, pot }), 6_250_000_000n);
  assert.equal(sizePenalty({ bytes: M + M / 2, median: M, pot }), 25_000_000_000n);
  assert.equal(sizePenalty({ bytes: 2 * M, median: M, pot }), 100_000_000_000n);
  assert.equal(sizePenalty({ bytes: M + 1, median: M, pot }), 0n);
  assert.equal(sizePenalty({ bytes: 2 * M + 1, median: M, pot }), null);
  // Release (C-829): 100 equal whole-rho parts over the next 100 blocks, the remainder last.
  const parts = releaseParts(6_250_000_099n);
  assert.equal(parts.length, 100);
  assert.deepEqual([parts[0], parts[50], parts[98], parts[99]], [62_500_000n, 62_500_000n, 62_500_000n, 62_500_099n]);
  assert.equal(parts.reduce((a, b) => a + b, 0n), 6_250_000_099n);
});

test('the audit chain holds a block over the size median and a batch: the penalty is carried until the next 100 blocks release it, and a batch pays the levies of its spends', async () => {
  const { node, bigHeight, batchHeight } = built();
  const M = 6 * 1024 * 1024;
  const bytes = Number(node.block(bigHeight).template.bytes);
  assert.ok(bytes > M && bytes < 2 * M, `${bytes}`);
  // The penalty written out (C-829): 1 SHE x (excess / median)^2, whole rho; the pot of epoch 0.
  const excess = BigInt(bytes - M);
  const penalty = (100_000_000_000n * excess * excess) / (BigInt(M) * BigInt(M));
  assert.ok(penalty > 0n);
  const part = penalty / 100n;
  const at = (h) => {
    const r = replaySupply({ network: node.network, fetch: served(node), height: h });
    assert.equal(r.status, 'verified', `${r.check} at ${r.at}`);
    return r.fields;
  };
  const carried = (f) => f.potEmitted + f.hashBonusEmitted + f.lockedReturnMinted - f.burned - f.circulating;
  assert.equal(carried(at(bigHeight - 1)), 0n);
  assert.equal(carried(at(bigHeight)), penalty);
  assert.equal(carried(at(bigHeight + 1)), penalty - part);
  assert.equal(carried(at(bigHeight + 99)), penalty - 99n * part);
  assert.equal(carried(at(bigHeight + 100)), 0n, 'the last part carries the remainder');
  // The batch: one item, and the replay holds the block's levy to the levies of its two spends
  // (100 rho each), the batch counted spend by spend.
  const shown = prunedTxs(pruneProofs(node.block(batchHeight).body));
  assert.deepEqual(shown.map((tx) => [tx.kind, tx.txs.length]), [[QBATCH_KIND, 2]]);
  at(batchHeight);
});

test('the published figures are bound to the tip block: figures of another block at that height, or of none named, are unverifiable, never verified', async () => {
  const { node } = built();
  const id = (h) => (h === 0 ? node.network.genesis.id : headerId(node.block(h).header)).toString('hex');
  const pub = (await node.supplyAudit());
  assert.equal(pub.tip, id(node.height));
  const out = auditSupply({ network: node.network, fetch: served(node), published: pub });
  assert.deepEqual([out.status, out.tip], ['verified', pub.tip]);
  // Figures that name another block at that height: another branch than the one replayed.
  const other = auditSupply({ network: node.network, fetch: served(node), published: { ...pub, tip: id(node.height - 1) } });
  assert.deepEqual([other.status, other.reason, other.tip, other.difference], ['unverifiable', 'tip', pub.tip, null]);
  // Figures that name no block are bound to none.
  const { tip: _, ...unbound } = pub;
  const none = auditSupply({ network: node.network, fetch: served(node), published: unbound });
  assert.deepEqual([none.status, none.reason], ['unverifiable', 'tip']);
  // The replay names the block it reached, genesis before any.
  assert.equal(replaySupply({ network: node.network, fetch: served(node), height: 5 }).tip, id(5));
  assert.equal(replaySupply({ network: node.network, fetch: served(node), height: 0 }).tip, id(0));
  // A replay stopped at a block names the last one it took whole.
  const short = replaySupply({ network: node.network, fetch: (h) => (h <= 5 ? node.block(h) : null), height: node.height });
  assert.deepEqual([short.status, short.height, short.tip], ['pending', 5, id(5)]);
});

// A short chain of its own for the audit's slices, budgets and kept replay (C-952 item 7).
function sliceChain(blocks) {
  const { node, clock } = devNode();
  const miner = honestNodeMiner({ node, keys: walletKeys(), clock });
  for (let i = 0; i < blocks; i++) miner.mine();
  return { node, miner };
}

test('the node audits in slices: its other work goes on while the replay runs', async () => {
  const { node } = sliceChain(40);
  let turns = 0;
  const ticker = setInterval(() => {
    turns += 1;
  }, 0);
  const pub = await node.supplyAudit({ sliceMs: 0 });
  clearInterval(ticker);
  assert.deepEqual([pub.status, pub.height], ['verified', 40]);
  assert.ok(turns > 0, 'timers ran while the audit replayed');
});

test('an audit over its time or memory budget stops as pending, and the next goes on from there to the same figures', async () => {
  const { node } = sliceChain(30);
  const slow = await node.supplyAudit({ sliceMs: 0, budgetMs: 0 });
  assert.deepEqual([slow.status, slow.reason, slow.height], ['pending', 'time_budget', 1]);
  let heap = 0;
  const full = await node.supplyAudit({ sliceMs: 0, memoryBytes: 0, memory: () => (heap += 1) });
  assert.deepEqual([full.status, full.reason, full.height], ['pending', 'memory_budget', 2]);
  const done = await node.supplyAudit();
  assert.deepEqual([done.status, done.height], ['verified', 30]);
  const fresh = replaySupply({ network: node.network, fetch: (h) => node.block(h), height: 30 });
  for (const k of SUPPLY_FIELDS) assert.equal(done[k], fresh.fields[k], k);
  assert.equal(done.tip, fresh.tip);
});

test('the result is kept per tip and the replay only while it is stopped short of it: the same tip reads no block, a new tip is replayed, and a kept replay whose block the chain left starts again', async () => {
  const { node, miner } = sliceChain(30);
  assert.equal((await node.supplyAudit()).status, 'verified');
  const real = node.block.bind(node);
  let reads = 0;
  let swap = null;
  node.block = (h) => {
    reads += 1;
    const b = real(h);
    return swap && h === swap.height ? swap.block() : b;
  };
  try {
    const again = await node.supplyAudit();
    assert.deepEqual([again.status, again.height, reads], ['verified', 30, 0]);
    // A new tip: the replay was let go, so it is replayed from genesis (C-1005 item 8).
    miner.mine();
    reads = 0;
    // (One slice, no yield: every block read once.)
    const next = await node.supplyAudit({ sliceMs: 60_000 });
    assert.deepEqual([next.status, next.height, reads], ['verified', 31, 31]);
    // A replay stopped on its budget at block 1 is kept; then the block at 1 is no longer the one
    // replayed (as after a reorg): the replay starts again from genesis and finds what is there now.
    miner.mine();
    const stopped = await node.supplyAudit({ sliceMs: 0, budgetMs: 0 });
    assert.deepEqual([stopped.status, stopped.height, node.supplyReplayKept], ['pending', 1, true]);
    // The other block 1 is an honest block of a second chain, mined by other keys: whole and
    // valid on its own, so the new replay takes it, and the chain's block 2 does not build on it.
    // The kept replay, gone on, would have found nothing: it holds the real block 1.
    const other = sliceChain(1).node;
    assert.notEqual(headerId(other.block(1).header).toString('hex'), headerId(real(1).header).toString('hex'));
    swap = { height: 1, block: () => other.block(1) };
    const moved = await node.supplyAudit();
    assert.deepEqual([moved.status, moved.at, moved.height, moved.check, node.supplyReplayKept], ['mismatch', 2, 1, 'block:block_prev', false]);
    assert.equal(moved.tip, headerId(other.block(1).header).toString('hex'));
    // Back to the chain it holds, at the same tip: the result is kept for that tip, no block read.
    swap = null;
    reads = 0;
    const same = await node.supplyAudit();
    assert.deepEqual([same.status, same.at, same.check, reads], ['mismatch', 2, 'block:block_prev', 0]);
    // A new tip is replayed again.
    miner.mine();
    reads = 0;
    const back = await node.supplyAudit({ sliceMs: 60_000 });
    assert.deepEqual([back.status, back.height, reads], ['verified', 33, 33]);
  } finally {
    delete node.block;
  }
});

test('the audit is for the node operator and tools alone: no peer message asks for it and the peer code never runs it', () => {
  assert.deepEqual(Object.keys(PEER_MSG).filter((k) => /supply|audit/i.test(k)), []);
  const peer = readFileSync(new URL('./qr/peer.js', import.meta.url), 'utf8');
  assert.equal(/supply/i.test(peer), false);
});

test('a replay a block at a time waits on a block it cannot have, and once a rule is broken gives that result for good', () => {
  const { node } = sliceChain(12);
  const replay = supplyReplay(node.network);
  const have = (upTo) => (h) => (h <= upTo ? node.block(h) : null);
  for (let h = 1; h <= 5; h++) assert.equal(replay.step(have(5)), null);
  const waiting = replay.step(have(5));
  assert.deepEqual([waiting.status, waiting.height, waiting.reason, replay.height, replay.broken], ['pending', 5, 'no_block', 5, false]);
  assert.deepEqual([replay.pending('time_budget').status, replay.pending('time_budget').reason], ['pending', 'time_budget']);
  // Block 6 comes with another header: a broken rule ends the replay there.
  const header = Buffer.from(node.block(6).header);
  // (A byte of the body root: no coinbase is under that header. A byte of the nonce gives
  // another header that can show the work too, where the work asked is small.)
  header[52] ^= 1;
  const bad = (h) => (h === 6 ? { ...node.block(6), header } : node.block(h));
  const stopped = replay.step(bad);
  assert.deepEqual([stopped.status, stopped.at, replay.height, replay.broken], ['mismatch', 6, 5, true]);
  // Nothing after moves it: the same result, whatever is asked.
  assert.deepEqual(replay.step((h) => node.block(h)), stopped);
  assert.deepEqual(replay.result(), stopped);
  assert.deepEqual(replay.pending('time_budget'), stopped);
  assert.equal(replay.height, 5);
});

test('attack: a served header whose time is ahead of the replay clock, even 2^64 - 1 ms, is no verdict: pending no_verdict, never a mismatch', async () => {
  // Owner ruling (N5): a block from the future cannot be judged on this clock, and a server could
  // withhold the block to the same effect. An honest block with exactly its header time broken.
  const { node } = sliceChain(3);
  const pub = await node.supplyAudit();
  const ahead = (h) => (h === 2 ? { ...node.block(2), header: attackHeader(node.block(2).header, 'timeMs', () => 2n ** 64n - 1n) } : served(node)(h));
  const r = replaySupply({ network: node.network, fetch: ahead, height: 3 });
  assert.deepEqual([r.status, r.reason, r.refused, r.height], ['pending', 'no_verdict', 'block_time_ahead', 1]);
  const t = auditSupply({ network: node.network, fetch: ahead, published: pub });
  assert.deepEqual([t.status, t.reason, t.height, 'refused' in t, 'at' in t], ['pending', 'no_verdict', 1, false, false]);
});

test('figures published as JSON, big numbers as plain decimal strings, are compared as numbers; any other form is a mismatch', async () => {
  const { node } = built();
  const pub = await node.supplyAudit();
  const json = JSON.parse(JSON.stringify(pub, (k, v) => (typeof v === 'bigint' ? v.toString() : v)));
  assert.equal(typeof json.circulating, 'string');
  const out = auditSupply({ network: node.network, fetch: served(node), published: json });
  assert.deepEqual([out.status, out.difference], ['verified', 0n]);
  const off = auditSupply({ network: node.network, fetch: served(node), published: { ...json, circulating: (BigInt(json.circulating) + 1n).toString() } });
  assert.deepEqual([off.status, off.check, off.difference], ['mismatch', 'published:circulating', 1n]);
  // Only digits, no sign, no leading zero: a JSON number (which cannot hold every figure), a
  // padded, signed or fractional string, or an empty one is no figure.
  for (const bad of [`0${json.potEmitted}`, `${json.potEmitted}.0`, ` ${json.potEmitted}`, `+${json.potEmitted}`, Number(json.potEmitted), '-0', '', null]) {
    const r = auditSupply({ network: node.network, fetch: served(node), published: { ...json, potEmitted: bad } });
    assert.deepEqual([r.status, r.check], ['mismatch', 'published:potEmitted'], String(bad));
  }
  const notCirculating = auditSupply({ network: node.network, fetch: served(node), published: { ...json, circulating: Number(json.circulating) } });
  assert.deepEqual([notCirculating.status, notCirculating.check, notCirculating.difference], ['mismatch', 'published:circulating', null]);
});
