// Reserve integration (whitepaper section 10): the epoch clock, which periods a lock is held
// for, the ballot count and its tally, and the step it makes in the hash bonus that the block
// total pays (section 6). Votes themselves, and the ballot they drive: qr_reserve_vote.test.js.
import test from 'node:test';
import assert from 'node:assert/strict';
import { QLedger } from './qr/ledger.js';
import {
  BLOCKS_PER_DAY, RESERVE_PERIODS, RESERVE_TESTNET, RESERVE_MAINNET, RESERVE_REGTEST, reserveSettings,
  reserveClock, firstPeriodHeld,
} from './qr/reserve.js';
import { QR_REGTEST_BOOK as BOOK, QR_NETWORKS, QR_REGTEST_NAME, RHO_PER_SHE, RESERVE_LOCK_RHO } from './qr/params.js';
import {
  walletKeys, honestFunding, honestQLockTx,
  referenceVerifySpend, referenceVerifyLock, referenceVerifyClaim, referenceProofBytes,
} from './qr/dev_kit.js';

test('the Reserve clock of each network is the ruled one (C-832): epoch, periods, grace, cutoff and vote window', () => {
  assert.equal(BLOCKS_PER_DAY, 960);
  assert.equal(RESERVE_PERIODS, 16);
  // Testnet: 4-day epochs (3,840 blocks), 16 periods of 240 blocks, 80 blocks of grace, the last
  // 480 blocks are the cutoff, votes are open for the first 3,360 blocks.
  assert.deepEqual(RESERVE_TESTNET, { epochBlocks: 3_840, graceBlocks: 80, cutoffBlocks: 480, voteBlocks: 3_360, initialRateBps: 281 });
  assert.equal(RESERVE_TESTNET.epochBlocks / RESERVE_PERIODS, 240);
  // Mainnet: 150-day epochs (144,000 blocks), 16 periods of 9,000 blocks, 1,920 blocks of grace,
  // the last 28 days (26,880 blocks) are the cutoff, votes are open for the first 122 days.
  assert.deepEqual(RESERVE_MAINNET, { epochBlocks: 144_000, graceBlocks: 1_920, cutoffBlocks: 26_880, voteBlocks: 117_120, initialRateBps: 281 });
  assert.equal(RESERVE_MAINNET.epochBlocks / RESERVE_PERIODS, 9_000);
  // Counted from genesis: block 1 opens epoch 0, period 1.
  assert.deepEqual(reserveClock(1, RESERVE_TESTNET), { epoch: 0, period: 1, grace: true, cutoff: false, voteOpen: true });
  assert.deepEqual(reserveClock(80, RESERVE_TESTNET), { epoch: 0, period: 1, grace: true, cutoff: false, voteOpen: true });
  assert.deepEqual(reserveClock(81, RESERVE_TESTNET), { epoch: 0, period: 1, grace: false, cutoff: false, voteOpen: true });
  assert.deepEqual(reserveClock(241, RESERVE_TESTNET), { epoch: 0, period: 2, grace: false, cutoff: false, voteOpen: true });
  assert.deepEqual(reserveClock(2_881, RESERVE_TESTNET), { epoch: 0, period: 13, grace: false, cutoff: false, voteOpen: true }, 'the last day is not the cutoff');
  assert.deepEqual(reserveClock(3_360, RESERVE_TESTNET), { epoch: 0, period: 14, grace: false, cutoff: false, voteOpen: true });
  assert.deepEqual(reserveClock(3_361, RESERVE_TESTNET), { epoch: 0, period: 15, grace: false, cutoff: true, voteOpen: false });
  assert.deepEqual(reserveClock(3_840, RESERVE_TESTNET), { epoch: 0, period: 16, grace: false, cutoff: true, voteOpen: false });
  assert.deepEqual(reserveClock(3_841, RESERVE_TESTNET), { epoch: 1, period: 1, grace: true, cutoff: false, voteOpen: true });
  assert.deepEqual(reserveClock(9_001, RESERVE_MAINNET), { epoch: 0, period: 2, grace: false, cutoff: false, voteOpen: true });
  assert.deepEqual(reserveClock(144_000 + 1_920, RESERVE_MAINNET), { epoch: 1, period: 1, grace: true, cutoff: false, voteOpen: true });
  assert.deepEqual(reserveClock(144_000 + 1_921, RESERVE_MAINNET), { epoch: 1, period: 1, grace: false, cutoff: false, voteOpen: true });
  assert.deepEqual(reserveClock(144_000 + 117_120, RESERVE_MAINNET), { epoch: 1, period: 14, grace: false, cutoff: false, voteOpen: true });
  assert.deepEqual(reserveClock(144_000 + 117_121, RESERVE_MAINNET), { epoch: 1, period: 14, grace: false, cutoff: true, voteOpen: false });
  assert.throws(() => reserveClock(0, RESERVE_TESTNET), /qr_reserve_height/);
  assert.throws(() => reserveClock(5, { ...RESERVE_TESTNET, epochBlocks: 3_841 }), /qr_reserve_net/);
});

test('a lock is held for full periods only: period 1 inside the grace window, else the next period, none from the cutoff', () => {
  const at = (h) => firstPeriodHeld(h, RESERVE_TESTNET);
  assert.deepEqual(at(1), { epoch: 0, period: 1 });
  assert.deepEqual(at(80), { epoch: 0, period: 1 });
  assert.deepEqual(at(81), { epoch: 0, period: 2 }, 'after the grace window period 1 is not a full period');
  assert.deepEqual(at(241), { epoch: 0, period: 3 }, 'periods 2 to 16 have no grace window');
  assert.deepEqual(at(2_881), { epoch: 0, period: 14 });
  assert.deepEqual(at(3_360), { epoch: 0, period: 15 });
  assert.deepEqual(at(3_361), { epoch: 1, period: 1 }, 'a lock made in the cutoff accrues nothing that epoch');
  assert.deepEqual(at(3_840), { epoch: 1, period: 1 });
  assert.deepEqual(at(3_841), { epoch: 1, period: 1 });
});

test('a ledger is told its network\'s Reserve settings: none is assumed, and each network name has exactly its own', () => {
  // Left out, the settings are an error, never the developer network's: a testnet or mainnet
  // node that forgot them would otherwise run 480-block epochs and split from the chain.
  assert.throws(() => new QLedger({ verifySpend: referenceVerifySpend, book: BOOK }), /qr_reserve_net/);
  assert.throws(() => new QLedger({ verifySpend: referenceVerifySpend, book: BOOK, reserve: undefined }), /qr_reserve_net/);
  assert.throws(() => new QLedger({ verifySpend: referenceVerifySpend, book: BOOK, reserve: null }), /qr_reserve_net/);
  assert.equal(new QLedger({ verifySpend: referenceVerifySpend, book: BOOK, reserve: RESERVE_REGTEST }).reserve, RESERVE_REGTEST);
  // One table from network name to settings.
  assert.equal(reserveSettings(QR_NETWORKS.testnet.name), RESERVE_TESTNET);
  assert.equal(reserveSettings(QR_NETWORKS.mainnet.name), RESERVE_MAINNET);
  assert.equal(reserveSettings(QR_REGTEST_NAME), RESERVE_REGTEST);
  assert.equal(QR_REGTEST_NAME, 'shear-regtest-q1');
  for (const bad of ['shear-testnet', 'regtest', '', undefined, null, 'constructor', '__proto__']) assert.throws(() => reserveSettings(bad), /qr_reserve_net/, String(bad));
});

test('the ledger counts the SHE held in locks', () => {
  const ledger = new QLedger({ verifySpend: referenceVerifySpend, verifyLock: referenceVerifyLock, verifyClaim: referenceVerifyClaim, proofBytes: referenceProofBytes, book: BOOK, reserve: RESERVE_REGTEST });
  const alice = walletKeys();
  const [coin] = honestFunding({ ledger, keys: alice, values: [60n * RHO_PER_SHE] });
  const { tx } = honestQLockTx({ ledger, inputs: [coin], locks: 10, owner: alice.address(5).addr, changeAddr: alice.address(6).addr, fee: 10n });
  assert.equal(ledger.applyBlock([tx]).ok, true);
  assert.equal(ledger.liveLocks, 10n);
  assert.equal(ledger.lockedRho(), 10n * RESERVE_LOCK_RHO);
});
