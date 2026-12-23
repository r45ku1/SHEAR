// R136 (the Reserve rate is set automatically for each epoch; the locked return is paid per full
// period), on the QUILL rules (C-927), checked where a wallet's transactions and a peer's blocks
// arrive: QNode.submitTx and QNode.acceptBlock on a developer node. The rate of an epoch is fixed
// by the network's rule as the last block of the epoch before is applied; no transaction, vote
// or block field sets it; a claim mints exactly a sixteenth of its epoch's rate for one full
// period, and a claim that mints more is refused (whitepaper section 10).
import test from 'node:test';
import assert from 'node:assert/strict';
import { RESERVE_LOCK_UNITS } from './qr/params.js';
import { RESERVE_PERIODS, periodReturnRho } from './qr/reserve.js';
import {
  walletKeys, devNode, honestNodeMiner, honestNodeBlock, honestQClaim, honestQLockTx, honestLockStates, honestQReserve,
  attackDagWire, attackNodeBlock, referenceProofWire,
} from './qr/dev_kit.js';
import { shareTopTier } from './qr/share_dag.js';
import { blockBody, tierRoots } from './qr/block.js';

const PI = RESERVE_LOCK_UNITS[0];
const RATE = 281;

function scene() {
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
    miner.settle();
    return { r: mined.r, at: txs.map((tx) => miner.placed(mined, tx)) };
  };
  while (miner.credits.length < 32) miner.mine();
  miner.settle();
  const to = alice.address(0);
  const claims = Array.from({ length: 4 }, () => honestQClaim({ ledger, shares: miner.credits.splice(0, 8), addr: to.addr, fee: 10n }));
  const claimed = send(...claims.map((c) => c.tx));
  const coins = claims.map((c, i) => coinOf(c.note, to, claimed.at[i].positions[0]));
  const owner = fresh();
  const lockTx = honestQLockTx({ ledger, inputs: coins.splice(0, 1), locks: 2, unit: 0, owner: owner.addr, changeAddr: fresh().addr, fee: 100n });
  const locked = send(lockTx.tx);
  const held = honestLockStates({ built: lockTx, positions: locked.at[0].lockPositions, terms: locked.r.lockTerms, keys: alice, d: owner.d });
  const period = ledger.reserve.epochBlocks / RESERVE_PERIODS;
  // Up to the last block of the first period the locks are held for in full.
  while (ledger.height < (Number(held[0].lock.next) + 1) * period) miner.mine();
  miner.settle();
  return { node, clock, ledger, alice, miner, fresh, send, held, coins, period };
}

const nodeState = (node) => ({ height: node.height, pool: node.mempool.size, state: node.ledger.state(), minted: node.ledger.reserveMinted });

test('the rate is fixed by the rule before its epoch and a claim mints one sixteenth of it for one full period', () => {
  const s = scene();
  const { node, ledger } = s;
  assert.equal(ledger.rateOf(0), RATE, 'epoch 0 at the network figure');
  assert.equal(ledger.rateOf(1), undefined, 'the next epoch has no rate yet: unknown is not 0');
  const before = ledger.reserveMinted;
  const c = honestQReserve({ ledger, mode: 'claim', lock: s.held[0], addr: s.fresh().addr, fee: 100n });
  assert.equal(c.mint, periodReturnRho(PI, RATE));
  assert.equal(c.mint, (PI * BigInt(RATE)) / (10_000n * 16n), 'a sixteenth of the epoch rate, rounded down to a whole rho');
  s.send(c.tx);
  assert.equal(ledger.reserveMinted - before, c.mint);
  // The rate holds for the whole epoch: as the last block of epoch 0 goes in, epoch 1's rate is
  // fixed once, by the rule, and nothing that came before moves it.
  while (!ledger.reserveEpoch().waiting) {
    assert.equal(ledger.rateOf(1), undefined);
    s.miner.mine();
  }
  assert.equal(ledger.rateOf(1), RATE);
  assert.equal(ledger.rateOf(0), RATE);
  assert.equal(typeof ledger.setRate, 'undefined', 'there is nothing to set');
  assert.equal(typeof node.setRate, 'undefined');
});

test('a vote is counted and moves no rate: the ballot of an epoch carries up, and the next epoch\'s rate is the rule\'s all the same (SY-2 A, C-937)', () => {
  const s = scene();
  const { ledger } = s;
  // Epoch 0 ends; a deposit starts epoch 1, whose ballot counts the locks live then.
  while (!ledger.reserveEpoch().waiting) s.miner.mine();
  s.miner.settle();
  const opener = honestQLockTx({ ledger, inputs: s.coins.splice(0, 1), locks: 1, unit: 0, owner: s.fresh().addr, changeAddr: s.fresh().addr, fee: 100n });
  s.send(opener.tx);
  assert.equal(ledger.rateOf(1), RATE);
  // A lock votes up, through the node.
  const vote = honestQReserve({ ledger, mode: 'vote', lock: s.held[0], choice: 'up', input: s.coins[0], addr: s.fresh().addr, fee: 100n });
  s.send(vote.tx);
  assert.equal(ledger.ballotCount().up, 1);
  // Epoch 1 runs to its end: its ballot is up, and epoch 2's rate is the rule's figure.
  while (!ledger.reserveEpoch().waiting) {
    assert.equal(ledger.rateOf(2), undefined);
    s.miner.mine();
  }
  assert.equal(ledger.ballotResult(1), 'up', 'the vote was counted');
  assert.equal(ledger.rateOf(2), RATE, 'and it moved no rate');
  assert.equal(ledger.rateOf(1), RATE);
});

test('attack: a claim that mints more than the fixed rate gives is refused at the mempool and in a block', () => {
  const s = scene();
  const { node, ledger } = s;
  const fair = periodReturnRho(PI, RATE);
  const addr = s.fresh().addr;
  // The wallet works from a rate of its own, or names the bigger unit's return.
  const own = honestQReserve({ ledger, mode: 'claim', lock: s.held[0], addr, fee: 100n, mint: periodReturnRho(PI, 10_000) });
  assert.deepEqual(node.submitTx(own.tx), { ok: false, reason: 'reserve_proof:balance' });
  // A note out one rho over the return less the levy.
  const over = honestQReserve({ ledger, mode: 'claim', lock: s.held[0], addr, fee: 100n, noteValue: fair - 99n });
  assert.deepEqual(node.submitTx(over.tx), { ok: false, reason: 'reserve_proof:balance' });
  const big = honestQReserve({ ledger, mode: 'claim', lock: s.held[0], addr, fee: 100n, unit: 1 });
  assert.deepEqual(node.submitTx(big.tx), { ok: false, reason: 'reserve_proof:lock_unit' });
  assert.equal(node.mempool.size, 0);
  // In a block: the honest claim's slot carries the raised one.
  const honest = honestQReserve({ ledger, mode: 'claim', lock: s.held[0], addr, fee: 100n });
  assert.equal(honest.mint, fair);
  assert.deepEqual(node.submitTx(honest.tx), { ok: true });
  // R163: the next block names the claim, and the block after it, built here, holds it.
  assert.equal(s.miner.mine({ limit: ledger.blockBytesLimit() }).next.length, 1);
  const timeMs = node.tip.timeMs + 90_000n;
  s.clock.ms = timeMs;
  const made = honestNodeBlock({ node, keys: s.alice, timeMs, tier: shareTopTier(node.dag.bitsRule(node.tip, timeMs)), limit: ledger.blockBytesLimit() });
  const at = made.txs.indexOf(honest.tx);
  assert.ok(at >= 0);
  const before = nodeState(node);
  const block = attackDagWire(made.block, 'txs', (list) => list.map((tx, i) => (i === at ? own.tx : tx)));
  // (Under the honest header it is not the header's: refused before a proof is checked.)
  assert.deepEqual(node.acceptBlock(block), { ok: false, reason: 'block_template', index: -1 });
  // And in a block really mined over that body, so that its header names it: the ledger says why.
  const roots = tierRoots(blockBody(block.txs, referenceProofWire));
  const mined = attackNodeBlock({ node, keys: s.alice, timeMs, tier: shareTopTier(node.dag.bitsRule(node.tip, timeMs)), limit: ledger.blockBytesLimit() }, 'template', (t) => ({ ...t, coreRoot: roots.core, deliveryRoot: roots.delivery, proofRoot: roots.proof })).block;
  assert.deepEqual(node.acceptBlock(attackDagWire(mined, 'txs', () => block.txs)), { ok: false, reason: 'reserve_proof:balance', index: at });
  assert.deepEqual(nodeState(node), before, 'a refused block changes nothing');
  assert.equal(node.acceptBlock(made.block).ok, true);
  assert.equal(ledger.reserveMinted - before.minted, fair);
});
