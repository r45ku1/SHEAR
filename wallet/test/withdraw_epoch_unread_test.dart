// r46b VS46b-2 (owner ruling 16 Nov: an unknown epoch is not read as 0). A
// withdraw's slot is the close of its lock epoch, counted from the genesis
// clock a node read names. A reserve that has not read its epoch (a clock
// alone, an index alone, or neither) has no slot: the withdraw posts nothing
// and says Waiting for sync. Before, a clock alone was timed as epoch 0 (the
// slot came epochs late, the receding slot of VS46-2 again) and no clock at
// all gave slot 0 (the withdraw went on at once, off its hashed slot). The
// CLI snapshot saved a clock without its index, which made that state on
// reload.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_cli.dart' show cliPortalSnapshot;
import 'package:shear_wallet/shear_ctf.dart' show vaultDest;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_pack.dart'
    show reservePortalIdFromSeed, reservePortalSpendSeed;
import 'package:shear_wallet/shear_reserve.dart';
import 'package:shear_wallet/shear_vault_reward.dart'
    show consensusUnlockPeriod, vaultLockBlindBytes, vaultLockOwnerBytes;
import 'package:shear_wallet/shear_withdraw.dart' show vaultLeafNote;

import 'support/scanned_book.dart';
import 'support/spend_chain.dart';

void main() {
  const t0 = 1700000000000;
  const hour = 3600000;

  // The harness reaches the slot: a read epoch whose lock epoch is still
  // open waits for the slot time, so a Waiting for sync below is the
  // epoch rule, not an earlier refusal.
  test('control: a read epoch waits for the slot time', () async {
    final leaf = _leaf();
    final reserve = ShearReserve()
      ..currentEpoch = 0
      ..epochStartMs = t0
      ..epochRead = true;
    expect(reserve.epochKnown, isTrue, reason: 'control: epoch 0 read');
    final run = await _withdraw(leaf, reserve, nowMs: t0 + hour);
    expect(run.error, isNull, reason: '${run.error}');
    expect(run.posts, isEmpty);
    expect(run.waitMs, isNotNull, reason: 'the slot after the epoch-0 close is ahead: remark ${run.remark}');
    expect(run.waitMs!, greaterThanOrEqualTo(t0 + kReserveEpochMs));
  });

  test('VS46b-2: an unread epoch index (a clock alone) posts no withdraw and says Waiting for sync', () async {
    final leaf = _leaf();
    final reserve = ShearReserve()..epochStartMs = t0 + 2 * kReserveEpochMs;
    expect(reserve.epochKnown, isFalse, reason: 'control: a clock alone is not a read epoch');
    final run = await _withdraw(leaf, reserve, nowMs: t0 + 2 * kReserveEpochMs + hour);
    expect(run.remark, kReserveWaitingForSync,
        reason: 'the unread index was taken as epoch 0 (wait until ${run.waitMs})');
    expect(run.waitMs, isNull, reason: 'no slot time is shown for an unread epoch');
    expect(run.posts, isEmpty);
    expect(run.error, isNull, reason: '${run.error}');
  });

  test('VS46b-2: no epoch clock (an index alone, or nothing read) posts no withdraw and says Waiting for sync', () async {
    for (final (why, reserve) in [
      ('an index alone', ShearReserve()..currentEpoch = 2),
      ('nothing read', ShearReserve()),
    ]) {
      expect(reserve.epochKnown, isFalse, reason: 'control: $why is not a read epoch');
      final leaf = _leaf();
      final run = await _withdraw(leaf, reserve, nowMs: t0 + 10 * kReserveEpochMs);
      expect(run.remark, kReserveWaitingForSync,
          reason: '$why: a clock of 0 gave slot 0 and the withdraw went on to the post');
      expect(run.waitMs, isNull, reason: '$why: no slot time');
      expect(run.posts, isEmpty, reason: '$why: nothing posted');
      expect(run.error, isNull, reason: '$why: ${run.error}');
    }
  });

  test('VS46b-2: vaultWithdrawSlotMs gives no slot for an unread epoch', () {
    final portal = 'ab' * 32;
    for (final (why, reserve) in [
      ('a clock alone', ShearReserve()..epochStartMs = t0 + 2 * kReserveEpochMs),
      ('an index alone', ShearReserve()..currentEpoch = 2),
      ('nothing read', ShearReserve()),
    ]) {
      expect(() => vaultWithdrawSlotMs(reserve, 0, portal), throwsStateError, reason: '$why: a slot was guessed');
    }
  });

  // The CLI snapshot: a clock is saved only with its index. After a local
  // join (the clock moved off the grid, so not saved as a read) or a partial
  // read (a clock alone) the saved copy held the clock without its index, and
  // a reload timed the withdraw from it as epoch 0.
  test('VS46b-2: the CLI snapshot saves the epoch clock only with its index', () async {
    final leaf = _leaf();
    final dest = vaultDest(leaf.id.address, viewKey: leaf.id.viewKey)!;
    final moved = ShearReserve()
      ..applyRemotePortal(dest, {
        'dest': dest,
        'currentEpoch': 1,
        'epochStartMs': t0 + kReserveEpochMs,
        'bonusEnacted': true,
      });
    expect(moved.deposit(dest: dest, nanos: kPiSheNanos, nowMs: t0 + 2 * kReserveEpochMs + hour), isNull,
        reason: 'control: the local join runs');
    expect(moved.clockMovedLocally, isTrue, reason: 'control: the join moved the clock');
    final partial = ShearReserve()..applyRemotePortal(dest, {'dest': dest, 'epochStartMs': t0 + 2 * kReserveEpochMs});
    expect(partial.epochKnown, isFalse, reason: 'control: a clock alone');
    final read = ShearReserve()
      ..applyRemotePortal(dest, {'dest': dest, 'currentEpoch': 2, 'epochStartMs': t0 + 2 * kReserveEpochMs});
    expect(read.epochKnown, isTrue, reason: 'control: a read epoch');
    for (final (why, reserve) in [('a local join', moved), ('a clock alone', partial), ('a read epoch', read)]) {
      final snap = cliPortalSnapshot(reserve, dest, t0 + 2 * kReserveEpochMs + hour, claimDue: null);
      expect(snap.containsKey('epochStartMs'), snap.containsKey('currentEpoch'),
          reason: '$why: the snapshot saved the clock without its index: $snap');
      final back = ShearReserve()..applyLocalSnapshot(snap);
      expect(back.epochKnown || back.epochStartMs == 0, isTrue,
          reason: '$why: the reload is a clock with no index (${back.epochStartMs}, ${back.currentEpoch})');
    }
    final read2 = ShearReserve()..applyLocalSnapshot(cliPortalSnapshot(read, dest, t0, claimDue: null));
    expect(read2.epochKnown, isTrue, reason: 'a read epoch is saved and comes back read');
    expect(read2.currentEpoch, 2);
    expect(read2.epochStartMs, t0 + 2 * kReserveEpochMs);
    // The reloaded local-join snapshot (the VS46b-2 CLI path): the withdraw
    // waits for a read, never for a slot timed from the moved clock.
    final back = ShearReserve()
      ..applyLocalSnapshot(cliPortalSnapshot(moved, dest, t0 + 2 * kReserveEpochMs + hour, claimDue: null));
    final run = await _withdraw(leaf, back, nowMs: t0 + 2 * kReserveEpochMs + 2 * hour);
    expect(run.remark, kReserveWaitingForSync, reason: 'the reloaded clock was timed as epoch 0 (wait until ${run.waitMs})');
    expect(run.waitMs, isNull);
    expect(run.posts, isEmpty);
    expect(run.error, isNull, reason: '${run.error}');
  });
}

class _Leaf {
  _Leaf(this.id, this.portal, this.commitHex);
  final ShearIdentity id;
  final String portal;
  final String commitHex;
}

/// This seed's first pi lock, made in epoch 0 (its tranche row names epoch 0).
_Leaf _leaf() {
  final id = createIdentity();
  final ledger = ShearLedger()..bindIdentity(id);
  final seed = ledger.spendSeed!;
  final portal = reservePortalIdFromSeed('', seed, 0);
  final owner = reservePortalSpendSeed(seed, 0);
  expect(portal, isNotNull, reason: 'control: the seed has a portal');
  expect(owner, isNotNull, reason: 'control: the seed has a lock key');
  final scalar = vaultLockOwnerBytes(owner!, 0);
  final blind = vaultLockBlindBytes(owner, 0, kPiSheNanos, 0);
  final note = vaultLeafNote(
    amount: kPiSheNanos,
    scalar: scalar,
    blind: blind,
    unlock: consensusUnlockPeriod(0),
  );
  return _Leaf(id, portal!, _hex(note.sublist(32, 64)));
}

/// The withdraw as the app and the CLI call it, against a node whose tranche
/// book holds the lock's epoch-0 row. The book stands for a wallet whose read
/// and scan reached its tip (the send gate passes).
Future<({List<Map<String, dynamic>> posts, String remark, int? waitMs, Object? error})> _withdraw(
  _Leaf leaf,
  ShearReserve reserve, {
  required int nowMs,
}) async {
  final posts = <Map<String, dynamic>>[];
  final pool = _BookPool([
    {'commit': leaf.commitHex, 'portalId': leaf.portal, 'epoch': 0, 'remainMs': 0},
  ], posts);
  addTearDown(pool.close);
  final ledger = ShearLedger(pool: pool)..bindIdentity(leaf.id);
  ledger.noteLiveHeight(16);
  ledger.settleTo(16);
  ledger.scanToTip();
  final home = ledger.homeDest(leaf.id.address, paymentCode: leaf.id.paymentCode);
  Object? error;
  try {
    await postMaturedWithdraws(
      ledger,
      reserve: reserve,
      dest: home,
      payout: home,
      nowMs: nowMs,
      spendSeed: ledger.spendSeed,
      publicIpConsent: true,
    );
  } catch (e) {
    error = e;
  }
  return (posts: posts, remark: ledger.reserveRemark, waitMs: ledger.reserveWaitMs, error: error);
}

class _BookPool extends ShearPoolClient with ServesGenesisHeader {
  _BookPool(this.tranches, this.posts)
      : super(
          baseUrl: 'http://127.0.0.1:9',
          http: HttpClient()..connectionTimeout = const Duration(milliseconds: 50),
        );

  final List<Map<String, Object?>> tranches;
  final List<Map<String, dynamic>> posts;

  @override
  Future<Map<String, dynamic>> reserveTrancheBook() async => {
        'ok': true,
        'tranches': tranches,
      };

  @override
  Future<Map<String, dynamic>> postRaw(Map<String, dynamic> body) async {
    posts.add(body);
    return {'ok': true};
  }
}

String _hex(List<int> raw) => raw.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
