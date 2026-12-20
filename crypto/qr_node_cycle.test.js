// The whole cycle through a node on the developer network (C-843 item 4b), with the developer
// test kit: mine shares, claim the credit, spend, lock in the Reserve, claim the locked return,
// vote, withdraw, and spend what came back. Every transaction goes in by the mempool and every
// block by QNode.acceptBlock. Item 4c runs the same cycle with the real prover.
import test from 'node:test';
import assert from 'node:assert/strict';
import { RHO_PER_SHE, RESERVE_LOCK_UNITS } from './qr/params.js';
import { RESERVE_REGTEST as NET, periodReturnRho } from './qr/reserve.js';
import { POOL_FEE_RATES_BPS } from './qr/share_dag.js';
import {
  walletKeys, devNode, honestNodeMiner, honestDagShare, honestQClaim, honestQTx, honestQLockTx, honestLockStates, honestQReserve,
} from './qr/dev_kit.js';

const SHE = RHO_PER_SHE;

test('the cycle on a developer node: shares, claim, spend, Reserve lock, stake claim, vote, withdraw', () => {
  const { node, clock } = devNode();
  const { ledger } = node;
  const alice = walletKeys();
  const bob = walletKeys();
  const pool = walletKeys();
  const miner = honestNodeMiner({ node, keys: alice, clock });
  const coinOf = (note, addressIndex, index) => ({ keys: alice, note: { ...note, d: alice.address(addressIndex).d }, index });
  // Into the mempool, into a block, and anchored. (R163: the next block names them, the block
  // after it holds them.)
  const send = (...txs) => {
    for (const tx of txs) assert.deepEqual(node.submitTx(tx), { ok: true });
    const mined = miner.mineIn(txs, { limit: ledger.blockBytesLimit() });
    assert.equal(mined.txs.length, txs.length);
    miner.settle();
    return { r: mined.r, at: txs.map((tx) => miner.placed(mined, tx)) };
  };
  const audit = () => assert.equal(ledger.credited + [...node.payout.pending.values()].reduce((a, b) => a + b, 0n), node.payout.paid);

  // 1. Mine. Alice finds the blocks; bob's shares, one in three through a pool, ride in them:
  // each is seated by the block mined after it and committed by the block after that (R163).
  for (let i = 0; miner.credits.length < 24; i++) {
    const template = node.height > 0 ? { ...node.block(node.height).template } : null;
    const seats = template && i % 2 === 0 ? [honestDagShare({ dag: node.dag, keys: bob, tier: i % 5, template, ...(i % 6 === 0 ? { feeBps: POOL_FEE_RATES_BPS[i % 4], poolKeys: pool } : {}) })] : [];
    miner.mine({ seats });
    audit();
  }
  assert.ok(ledger.claimTree.size > 24, 'bob and the pool were credited too');
  miner.settle();

  // 2. Claim: three claims of eight final shares each, three notes.
  const credits = miner.credits.splice(0, 24);
  const claims = [0, 1, 2].map((i) => honestQClaim({ ledger, shares: credits.slice(8 * i, 8 * i + 8), addr: alice.address(0).addr, fee: 10n }));
  const claimed = send(...claims.map((c) => c.tx));
  const coins = claims.map((c, i) => coinOf(c.note, 0, claimed.at[i].positions[0]));
  for (const c of coins) assert.ok(c.note.value > RESERVE_LOCK_UNITS[0] + SHE);
  assert.equal(coins.reduce((sum, c) => sum + c.note.value, 0n), credits.reduce((sum, c) => sum + c.share.amount, 0n) - 30n);

  // 3. Spend: 2 SHE to bob, the change back.
  const pay = honestQTx({ ledger, inputs: [coins[0]], fee: 100n, outputs: [{ addr: bob.address(1).addr, value: 2n * SHE }, { addr: alice.address(2).addr, value: coins[0].note.value - 2n * SHE - 100n }] });
  const paid = send(pay.tx);
  const change = coinOf(pay.notes[1], 2, paid.at[0].positions[1]);

  // 4. Reserve lock: one lock of pi SHE, in epoch 0.
  const owner = alice.address(5);
  const lockTx = honestQLockTx({ ledger, inputs: [coins[1]], locks: 1, unit: 0, owner: owner.addr, changeAddr: alice.address(6).addr, fee: 100n });
  const locked = send(lockTx.tx);
  const [first] = honestLockStates({ built: lockTx, positions: locked.at[0].lockPositions, terms: locked.r.lockTerms, keys: alice, d: owner.d });
  assert.deepEqual(ledger.liveByUnit, [1n, 0n]);
  assert.equal(first.lock.unlock, 1n);

  // 5. Stake claim: once the lock's first period has ended, its locked return comes as a note.
  while ((ledger.lastEndedPeriod(0) ?? -1n) < first.lock.next) miner.mine();
  const stake = honestQReserve({ ledger, mode: 'claim', lock: first, addr: alice.address(7).addr, fee: 100n });
  assert.equal(stake.mint, periodReturnRho(RESERVE_LOCK_UNITS[0], NET.initialRateBps));
  const staked = send(stake.tx);
  assert.equal(ledger.reserveMinted, stake.mint);
  assert.equal(stake.note.value, stake.mint - 100n);
  const afterClaim = { ...stake.next, index: staked.at[0].lockPositions[0] };

  // 6. Epoch 0 ends. The next lock deposit starts epoch 1, whose ballot counts both locks.
  while (!ledger.reserveEpoch().waiting) miner.mine();
  const second = honestQLockTx({ ledger, inputs: [coins[2]], locks: 1, unit: 1, owner: owner.addr, changeAddr: alice.address(6).addr, fee: 100n });
  const opened = send(second.tx);
  const [opener] = honestLockStates({ built: second, positions: opened.at[0].lockPositions, terms: opened.r.lockTerms, keys: alice, d: owner.d });
  assert.deepEqual(ledger.reserveEpoch().epoch, 1);
  assert.equal(ledger.reserveEpoch().waiting, false);
  assert.deepEqual(ledger.liveByUnit, [1n, 1n]);

  // 7. Vote: the lock that opened the epoch votes up; the change note pays the levy.
  const vote = honestQReserve({ ledger, mode: 'vote', lock: opener, choice: 'up', input: change, addr: alice.address(8).addr, fee: 100n });
  const voted = send(vote.tx);
  // The one lock live when epoch 0's cutoff began, and the deposit that opened epoch 1 (1 + 1).
  // Three votes can be cast: one of the lock of pi SHE, two of the lock of 5.17 SHE (C-1125).
  assert.deepEqual(ledger.ballotCount(), { epoch: 1, live: 3n, up: 1, hold: 0, down: 0 });
  // A lock that has voted cannot be withdrawn until its ballot has closed (C-1223 P2).
  const afterVote = { ...vote.next, index: voted.at[0].lockPositions[0] };
  assert.equal(afterVote.lock.unlock, 2n);
  assert.deepEqual(node.submitTx(honestQReserve({ ledger, mode: 'withdraw', lock: afterVote, addr: alice.address(9).addr, fee: 100n }).tx), { ok: false, reason: 'reserve_proof:lock_locked' });

  // 8. Withdraw: the first lock, which has not voted, comes back as a note of pi SHE less the
  // levy, and it spends.
  const out = honestQReserve({ ledger, mode: 'withdraw', lock: afterClaim, addr: alice.address(9).addr, fee: 100n });
  const withdrawn = send(out.tx);
  assert.deepEqual(ledger.liveByUnit, [0n, 1n]);
  assert.equal(out.note.value, RESERVE_LOCK_UNITS[0] - 100n);
  const back = coinOf(out.note, 9, withdrawn.at[0].positions[0]);
  const last = honestQTx({ ledger, inputs: [back], fee: 100n, outputs: [{ addr: bob.address(2).addr, value: SHE }, { addr: alice.address(3).addr, value: back.note.value - SHE - 100n }] });
  send(last.tx);

  audit();
  assert.equal(node.mempool.size, 0);
  assert.equal(node.height, ledger.height);
  assert.ok(node.height > NET.epochBlocks);
});
