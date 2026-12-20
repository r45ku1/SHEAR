// Round 46 (VS46-2, pre-existing; R136): a lock's withdraw slot is "the close
// of its epoch plus a pick hashed from the portal id". vaultWithdrawSlotMs
// counted that close from the CURRENT epoch's start, so the slot moved one
// epoch later every epoch: "Withdraw after <time>" receded and the withdraw
// PE-81 offers never posted (the node takes it from the next epoch on).
//
// The slot of one lock must not depend on which epoch the chain is in now.
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ctf.dart' show vaultDest;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_reserve.dart';

/// The portal's own pick in blocks, computed here as the JS mirror does
/// (node/tests/test_dart_withdraw_queue_v12.js withdrawSlotMs).
int _pickOf(String portalId) {
  final span = (2 * kReserveEpochMs) ~/ kVaultBatchBlockMs;
  final d = sha256.convert(<int>[
    ...utf8.encode('shear-withdraw-slot-v1'),
    ...utf8.encode(portalId.toLowerCase()),
  ]).bytes;
  return (d[0] | (d[1] << 8) | (d[2] << 16) | (d[3] << 24)) % span;
}

void main() {
  const t0 = 1700000000000;
  final portal = 'ab' * 32;

  ShearReserve at(int current) => ShearReserve()
    ..currentEpoch = current
    ..epochStartMs = t0 + current * kReserveEpochMs;

  // r46b VS46b-3: the 'ab' portal's pick (6149 blocks, about 6.4 days) is
  // longer than one 4-day epoch, so a close one epoch early (`epoch` for
  // `epoch + 1`) still passed the window cases. The slot is pinned exactly,
  // and a portal whose pick is inside one epoch must still wait for the lock
  // epoch to close.
  test('the slot is the lock epoch\'s close plus the portal\'s own pick', () {
    final perEpoch = kReserveEpochMs ~/ kVaultBatchBlockMs;
    expect(_pickOf(portal), greaterThan(perEpoch), reason: 'control: the ab pick is past one epoch');
    String? short;
    for (var i = 0; i < 256 && short == null; i++) {
      final id = i.toRadixString(16).padLeft(2, '0') * 32;
      if (_pickOf(id) < perEpoch) short = id;
    }
    expect(short, isNotNull, reason: 'setup: a portal whose pick is inside one epoch');
    final inside = short!;
    for (final id in [portal, inside]) {
      final pick = _pickOf(id) * kVaultBatchBlockMs;
      for (final current in [1, 2, 7]) {
        expect(vaultWithdrawSlotMs(at(current), 0, id), t0 + kReserveEpochMs + pick,
            reason: 'portal ${id.substring(0, 2)}, epoch $current: the close of lock epoch 0 is t0 + one epoch');
      }
      expect(vaultWithdrawSlotMs(at(7), 3, id), t0 + 4 * kReserveEpochMs + pick,
          reason: 'portal ${id.substring(0, 2)}: the close of lock epoch 3 is t0 + four epochs');
    }
    final slot = vaultWithdrawSlotMs(at(2), 0, inside);
    expect(slot, greaterThanOrEqualTo(t0 + kReserveEpochMs),
        reason: 'a short pick posted while its lock epoch was open (the node refuses it epoch_open)');
  });

  // r46b VS46b-2: a local join moves the vault clock to the local time, off
  // the genesis grid. The chain clock a node read named is never moved, so
  // the slot counts from it: a join does not delay the withdraw.
  test('a vault clock moved by a local join does not move the slot', () {
    final id = createIdentity();
    final dest = vaultDest(id.address, viewKey: id.viewKey)!;
    final reserve = ShearReserve()
      ..applyRemotePortal(dest, {
        'dest': dest,
        'currentEpoch': 1,
        'epochStartMs': t0 + kReserveEpochMs,
        'bonusEnacted': true,
        'chainEpoch': 1,
        'chainEpochStartMs': t0 + kReserveEpochMs,
      });
    final before = vaultWithdrawSlotMs(reserve, 0, portal);
    expect(before, vaultWithdrawSlotMs(at(1), 0, portal), reason: 'control: the read clock');
    expect(reserve.deposit(dest: dest, nanos: kPiSheNanos, nowMs: t0 + 2 * kReserveEpochMs + 3600000), isNull,
        reason: 'control: the local join runs');
    expect(reserve.clockMovedLocally, isTrue, reason: 'control: the join moved the vault clock');
    expect(vaultWithdrawSlotMs(reserve, 0, portal), before,
        reason: 'the slot moved ${vaultWithdrawSlotMs(reserve, 0, portal) - before} ms with the local clock');
  });

  test('a lock\'s withdraw slot does not move as the chain epoch advances', () {
    final inEpoch1 = vaultWithdrawSlotMs(at(1), 0, portal);
    for (final current in [2, 3, 7]) {
      expect(vaultWithdrawSlotMs(at(current), 0, portal), inEpoch1,
          reason: 'epoch $current: the slot of an epoch-0 lock moved '
              '${(vaultWithdrawSlotMs(at(current), 0, portal) - inEpoch1) ~/ kReserveEpochMs} epochs later');
    }
  });

  test('the slot lies in the two epochs after the lock\'s epoch closes, so it is reached', () {
    for (final current in [1, 2, 5]) {
      final slot = vaultWithdrawSlotMs(at(current), 0, portal);
      final close = t0 + kReserveEpochMs; // the end of epoch 0
      expect(slot, greaterThanOrEqualTo(close), reason: 'epoch $current');
      expect(slot, lessThan(close + 2 * kReserveEpochMs), reason: 'epoch $current: the slot is past its window');
    }
  });
}
