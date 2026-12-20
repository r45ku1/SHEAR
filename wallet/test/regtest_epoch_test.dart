// C-881 (Owner, 14 Dec 2026): "regtest gets a 64-block epoch (16 periods of
// 4 blocks, cutoff the last quarter, 16 blocks). Testnet and mainnet do not
// change."
//
// The wallet counts the regtest book as the node does (crypto/pot_sched.js
// epochBlocks, crypto/vault_accrual.js, crypto/leaf_vote.js voteCloseHeight):
// a regtest wallet signs a lock's term, plans its claims, keeps its vote
// window and places its withdraw on 64-block epochs. A testnet or mainnet
// wallet keeps its widths.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_reserve.dart';
import 'package:shear_wallet/shear_vault_reward.dart';

const _reg = kRegtestBookMagic;
const _test = kBookMagic;
const _blockMs = 90000;

void main() {
  test('epoch, period and cutoff widths per book', () {
    expect(vaultEpochBlocksFor(_reg), 64);
    expect(vaultPeriodBlocksFor(_reg), 4);
    expect(stakeCutoffBlocksFor(_reg), 16);
    expect(vaultEpochMsFor(_reg), 64 * _blockMs);
    expect(vaultEpochBlocksFor(_test), 3840);
    expect(vaultPeriodBlocksFor(_test), 240);
    expect(stakeCutoffBlocksFor(_test), 960);
    expect(vaultEpochMsFor(_test), kReserveEpochMs);
    expect(vaultEpochBlocksFor(kMagicMainnet), 144000);
    expect(stakeCutoffBlocksFor(kMagicMainnet), 28 * 960);
  });

  test('a regtest lock in the last 16 blocks belongs to the next epoch, full term', () {
    final early = lockTermOf(47, _reg);
    expect(early.lockEpoch, 0);
    expect(early.late, false);
    expect(early.unlock, 16);
    final late = lockTermOf(48, _reg);
    expect(late.lockEpoch, 0);
    expect(late.late, true);
    expect(late.earnEpoch, 1);
    expect(late.unlock, 32);
    expect(late.activateHeight, 64);
    final next = lockTermOf(64, _reg);
    expect(next.lockEpoch, 1);
    expect(next.late, false);
    expect(next.unlock, 32);
    // The same height on testnet is early in epoch 0.
    final testnet = lockTermOf(48, _test);
    expect(testnet.late, false);
    expect(testnet.unlock, 16);
  });

  test('the claim window counts regtest epochs of 64 blocks', () {
    // Period 0 is epoch 0; the chain admits it through epoch 2.
    expect(vaultClaimWindowOpen(2 * 64, 0, book: _reg), true);
    expect(vaultClaimWindowOpen(3 * 64, 0, book: _reg), false);
    // The same heights are still epoch 0 on testnet.
    expect(vaultClaimWindowOpen(3 * 64, 0, book: _test), true);
    expect(vaultClaimWindowOpen(3 * 64, 0), true);
  });

  test('the claim slot sits inside the first vault day of its period', () {
    final seed = Uint8List.fromList(List<int>.generate(32, (i) => i + 1));
    const dest = 'regtest-claim-slot-dest';
    for (var period = 1; period < 40; period += 1) {
      final reg = vaultClaimSlotHeight(seed, dest, period, book: _reg);
      expect(reg >= period * 4 && reg < period * 4 + 2, true, reason: 'regtest period $period slot $reg');
      final testnet = vaultClaimSlotHeight(seed, dest, period, book: _test);
      expect(testnet >= period * 240 && testnet < period * 240 + 24, true, reason: 'testnet period $period slot $testnet');
      expect(vaultClaimSlotHeight(seed, dest, period), testnet);
    }
  });

  test('the ballot closes one regtest epoch after the census opens', () {
    expect(voteCloseHeightOf(64, book: _reg), 128);
    expect(voteCloseHeightOf(64, book: _test), 64 + 3840);
    expect(voteCloseHeightOf(64), 64 + 3840);
    // Mainnet keeps the ballot open through day 122 (leaf_vote.js voteCloseDay).
    expect(voteCloseHeightOf(0, book: kMagicMainnet), 122 * 960);
  });

  test('a regtest reserve keeps 64-block epochs on its clock', () {
    const t0 = 1700000000000;
    final reg = ShearReserve()
      ..book = _reg
      ..currentEpoch = 0
      ..epochStartMs = t0
      ..epochRead = true;
    expect(reg.epochMs, 64 * _blockMs);
    expect(reg.joinCutoffMs, 16 * _blockMs);
    final rolled = reg.lockClockAt(t0 + 64 * _blockMs + 1);
    expect(rolled, isNotNull);
    expect(rolled!.epoch, 1);
    expect(rolled.startMs, t0 + 64 * _blockMs);
    expect(rolled.unlockAtMs, t0 + 128 * _blockMs);
    expect(reg.canJoin(t0 + 47 * _blockMs), true);
    expect(reg.canJoin(t0 + 48 * _blockMs + 1), false);
    expect(reg.epochIsOver(t0 + 64 * _blockMs), true);
    final testnet = ShearReserve()
      ..currentEpoch = 0
      ..epochStartMs = t0
      ..epochRead = true;
    expect(testnet.book, kBookMagic);
    expect(testnet.epochMs, kReserveEpochMs);
    expect(testnet.joinCutoffMs, kReserveJoinCutoffMs);
    expect(testnet.lockClockAt(t0 + 64 * _blockMs + 1)!.epoch, 0);
    expect(testnet.epochIsOver(t0 + 64 * _blockMs), false);
  });

  test('a regtest withdraw slot sits in the two regtest epochs after its close', () {
    const t0 = 1700000000000;
    final portal = 'ab' * 32;
    final reg = ShearReserve()
      ..book = _reg
      ..currentEpoch = 1
      ..epochStartMs = t0 + 64 * _blockMs
      ..epochRead = true;
    final close = t0 + 64 * _blockMs;
    final slot = vaultWithdrawSlotMs(reg, 0, portal);
    expect(slot >= close && slot < close + 2 * 64 * _blockMs, true, reason: 'slot $slot');
    expect((slot - close) % _blockMs, 0);
  });

  test('a node read binds the reserve to the wallet book', () {
    final reserve = ShearReserve();
    reserve.applyRemotePortal('dest', <String, dynamic>{}, book: _reg);
    expect(reserve.book, _reg);
    expect(reserve.epochMs, 64 * _blockMs);
    reserve.applyRemotePortal('dest', <String, dynamic>{});
    expect(reserve.book, _reg);
  });
}
