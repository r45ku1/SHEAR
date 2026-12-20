// C-820 item 2: a lock mined in the cutoff is a lock of the next epoch
// (crypto/vault_accrual.js lockTermOf). It is in no period snapshot of the
// epoch it was mined in, joins the lock set at the top of the first block of
// the next epoch (before that block's own locks, cutoff locks in mined
// order), has that epoch's sixteen claims, and unlocks when that epoch ends.
// Its leaf carries unlock (earnEpoch + 1) * 16, so the withdraw leaf search
// finds it. The old arrival-period unlock (13 on mainnet) was found by no
// search and the principal could never leave.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ctf.dart' show vaultDest;
import 'package:shear_wallet/shear_identity.dart' show createIdentity, kBookMagic, kMagicMainnet, kRegtestBookMagic;
import 'package:shear_wallet/shear_ledger.dart' show ShearLedger, headerTimestampMs, kUnitsPerShe, sealSignReserveWire;
import 'package:shear_wallet/shear_pack.dart' show reserveLockAuth, reservePortalSpendSeed;
import 'package:shear_wallet/shear_reserve.dart'
    show
        ShearReserve,
        kReserveEpochMs,
        kVaultPeriodBlocks,
        leavesVotingIn,
        lockedReturnForEpochNanos,
        postReserveDeposit,
        reserveLeafEpochEnded,
        reserveLockLeaves,
        reserveWithdrawOpen,
        stakeClaimNanos,
        vaultClaimPlan,
        vaultClaimProveInput;
import 'package:shear_wallet/shear_vault_reward.dart'
    show kPiSheNanos, lockTermOf, lockUnlockPeriod, vaultEpochBlocksFor, vaultLockBlindBytes, vaultLockOwnerBytes;
import 'package:shear_wallet/shear_withdraw.dart' show vaultLeafEpochOf, vaultLeafNote;

import 'support/scanned_book.dart' show ScannedBook;
import 'support/sealed_book.dart' show sealedNoteOn, seedOf;
import 'support/spend_chain.dart' show bindTestSpendChain, kTestSpendGenesis, testGenesisHeader;

String _hex(List<int> b) => b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();

Uint8List _seedOf(String seedHex) {
  final seed = Uint8List(32);
  for (var i = 0; i < 32; i++) {
    seed[i] = int.parse(seedHex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return seed;
}

Uint8List _leaf(int tag) => Uint8List.fromList(List<int>.generate(64, (i) => (tag * 31 + i * 7) & 0xff));

/// A well-formed π lock row of this wallet, mined at [height] with [unlock].
Map<String, dynamic> _lockRow({
  required Uint8List note,
  required Uint8List scalar,
  required Uint8List blind,
  required int height,
  required int unlock,
  required int epoch,
  int salt = 0,
  List<int>? claimed,
}) =>
    <String, dynamic>{
      'kind': 'lock',
      'note': note,
      'scalar': scalar,
      'blind': blind,
      'commit': Uint8List.fromList(List<int>.generate(32, (i) => (200 - i + salt) & 0xff)),
      'height': height,
      'unlock': unlock,
      'amount': kPiSheNanos,
      'epochs': <int>[epoch],
      if (claimed != null) 'claimedPeriods': claimed,
    };

/// One testnet lock sealed by [sealSignReserveWire]: [clockEpoch] is the epoch
/// a wall clock names, [lockHeight] the block the lock is mined in.
Map<String, dynamic> _sealAt({
  required Uint8List spendSeed,
  required int clockEpoch,
  required int lockHeight,
  int? genesisMs,
  int? unlockAtMs,
}) {
  final id = createIdentity();
  return sealSignReserveWire(<String, dynamic>{
    'to': id.address,
    'from': id.address,
    'kind': 'lock',
    'nanos': kPiSheNanos,
    'spendSeed': spendSeed,
    'lockIndex': 0,
    'lockEpoch': clockEpoch,
    'lockHeight': lockHeight,
    if (genesisMs != null) 'genesisMs': genesisMs,
    if (unlockAtMs != null) 'unlockAtMs': unlockAtMs,
    'magic': kBookMagic,
    'genesis': kTestSpendGenesis,
    'vouts': <Map<String, dynamic>>[
      {'address': id.address, 'nanos': kPiSheNanos, 'kind': 'lock'},
    ],
  });
}

Map _lockVoutOf(Map<String, dynamic> built) =>
    (built['vouts'] as List).cast<Map>().firstWhere((o) => (o['kind'] ?? '').toString() == 'lock');

/// The owner signature a lock of [epoch] carries, for the leaf [built] holds.
String _authFor(Map<String, dynamic> built, Uint8List spendSeed, int epoch) {
  final hex = built['vaultLockNote'] as String;
  final note = Uint8List.fromList([for (var i = 0; i < hex.length; i += 2) int.parse(hex.substring(i, i + 2), radix: 16)]);
  final auth = reserveLockAuth(
    ownerSeed: reservePortalSpendSeed(spendSeed, 0)!,
    bookName: kBookMagic,
    genesis: kTestSpendGenesis,
    portalId: built['portalId'] as String,
    note: note,
    lockEpoch: epoch,
  )!;
  return _hex(auth);
}

/// A wallet holding one 4 SHE note mined at height 1, read and scanned to
/// [tip], on the test chain (header 1 named).
({ShearLedger ledger, String dest, Uint8List spendSeed, String address, String? paymentCode}) _walletAt(int tip) {
  final id = createIdentity();
  final seed = seedOf(id);
  final ledger = ShearLedger()..bindIdentity(id);
  bindTestSpendChain(ledger);
  ledger.spendSeed = seed;
  final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
  ledger.rememberNote(sealedNoteOn(home, seed, 4 * kUnitsPerShe, height: 1));
  ledger.restoreSealedTip(tip);
  ledger.rememberDest(home);
  ledger.rememberNodeChain(history: [
    {'kind': 'coinbase', 'dest': home, 'amount': 5.0, 'height': 1},
  ]);
  ledger.creditKnownNodeLands();
  ledger.settleTo(tip);
  ledger.scanToTip();
  ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
  return (
    ledger: ledger,
    dest: vaultDest(id.address, viewKey: id.viewKey)!,
    spendSeed: _seedOf(id.seedHex),
    address: id.address,
    paymentCode: id.paymentCode,
  );
}

void main() {
  const mainWidth = 144000;
  const mainOpen = mainWidth - 28 * 960;
  const testWidth = 4 * 960;
  const testOpen = testWidth - testWidth ~/ 4;

  test('lockTermOf: the mainnet cutoff boundaries', () {
    expect(vaultEpochBlocksFor(kMagicMainnet), mainWidth);
    expect(mainOpen, 117120);
    expect(lockTermOf(mainOpen - 1, kMagicMainnet),
        (lockEpoch: 0, earnEpoch: 0, unlock: 16, late: false, activateHeight: mainOpen - 1));
    expect(lockTermOf(mainOpen, kMagicMainnet),
        (lockEpoch: 0, earnEpoch: 1, unlock: 32, late: true, activateHeight: mainWidth));
    expect(lockTermOf(mainWidth - 1, kMagicMainnet),
        (lockEpoch: 0, earnEpoch: 1, unlock: 32, late: true, activateHeight: mainWidth));
    expect(lockTermOf(mainWidth, kMagicMainnet),
        (lockEpoch: 1, earnEpoch: 1, unlock: 32, late: false, activateHeight: mainWidth));
    expect(lockTermOf(2 * mainWidth - 1, kMagicMainnet),
        (lockEpoch: 1, earnEpoch: 2, unlock: 48, late: true, activateHeight: 2 * mainWidth));
    expect(lockUnlockPeriod(mainOpen - 1, kMagicMainnet), 16);
    expect(lockUnlockPeriod(mainOpen, kMagicMainnet), 32);
  });

  test('lockTermOf: the testnet and regtest cutoff boundaries (the last quarter)', () {
    // C-881: the regtest epoch is 64 blocks (16 periods of 4), its cutoff
    // the last quarter, 16 blocks. Testnet keeps 3840.
    for (final (book, width) in [(kBookMagic, testWidth), (kRegtestBookMagic, 64)]) {
      final open = width - width ~/ 4;
      expect(vaultEpochBlocksFor(book), width, reason: book);
      expect(lockTermOf(open - 1, book),
          (lockEpoch: 0, earnEpoch: 0, unlock: 16, late: false, activateHeight: open - 1), reason: book);
      expect(lockTermOf(open, book),
          (lockEpoch: 0, earnEpoch: 1, unlock: 32, late: true, activateHeight: width), reason: book);
      expect(lockTermOf(width - 1, book),
          (lockEpoch: 0, earnEpoch: 1, unlock: 32, late: true, activateHeight: width), reason: book);
      expect(lockTermOf(width, book),
          (lockEpoch: 1, earnEpoch: 1, unlock: 32, late: false, activateHeight: width), reason: book);
      expect(lockTermOf(0, book), (lockEpoch: 0, earnEpoch: 0, unlock: 16, late: false, activateHeight: 0), reason: book);
    }
    expect(testOpen, 2880);
  });

  test('lockTermOf: no book and a negative height are refused', () {
    expect(() => lockTermOf(1, ''), throwsA(isA<StateError>().having((e) => e.message, 'message', 'book_required')));
    expect(() => lockUnlockPeriod(1, ''), throwsA(isA<StateError>().having((e) => e.message, 'message', 'book_required')));
    expect(() => lockTermOf(-1, kBookMagic), throwsA(isA<StateError>().having((e) => e.message, 'message', 'lock_height')));
  });

  test('vaultLeavesBefore: a cutoff leaf joins at its earn epoch\'s first block, before that block\'s own locks', () {
    final a = _leaf(1);
    final l1 = _leaf(2);
    final l2 = _leaf(3);
    final l3 = _leaf(4);
    final d = _leaf(5);
    final e = _leaf(6);
    final ledger = ShearLedger()..bindIdentity(createIdentity());
    expect(ledger.bookMagic, kBookMagic);
    ledger.rememberNodeChain(bodies: [
      {'height': 100, 'txs': [{'kind': 'lock', 'vaultLockNote': _hex(a)}]},
      // The cutoff opens at 2880, a period-start block: a lock of this epoch
      // mined there would be in period 12's set. A cutoff lock is not.
      {'height': testOpen, 'txs': [{'kind': 'lock', 'vaultLockNote': _hex(l1)}]},
      {'height': 3000, 'txs': [
        {'kind': 'lock', 'vaultLockNote': _hex(l2)},
        {'kind': 'lock', 'vaultLockNote': _hex(l3)},
      ]},
      {'height': testWidth, 'txs': [{'kind': 'lock', 'vaultLockNote': _hex(d)}]},
      {'height': testWidth + 1, 'txs': [{'kind': 'lock', 'vaultLockNote': _hex(e)}]},
    ]);
    List<String> set(int height) => [for (final l in ledger.vaultLeavesBefore(height)) _hex(l)];
    final p = kVaultPeriodBlocks;
    expect(set(12 * p + 1), [_hex(a)], reason: 'period 12 froze without the cutoff lock mined in its first block');
    for (var period = 13; period < 16; period++) {
      expect(set(period * p + 1), [_hex(a)], reason: 'period $period froze without the cutoff locks');
    }
    expect(set(testWidth), [_hex(a)], reason: 'the last block of epoch 0 still holds no cutoff lock');
    expect(set(16 * p + 1), [_hex(a), _hex(l1), _hex(l2), _hex(l3), _hex(d)],
        reason: 'period 16: the cutoff locks in mined order, then block 3840\'s own lock');
    expect(set(testWidth + 2), [_hex(a), _hex(l1), _hex(l2), _hex(l3), _hex(d), _hex(e)]);
  });

  test('the claim planner: no claim in the epoch a cutoff lock was mined in, sixteen in the next', () {
    final id = createIdentity();
    final seed = _seedOf(id.seedHex);
    final scalar = vaultLockOwnerBytes(seed, 0);
    final blind = vaultLockBlindBytes(seed, 0, kPiSheNanos, 0);
    final leaf = _leaf(7);
    final other = _leaf(8);
    final unlock = lockUnlockPeriod(testOpen, kBookMagic);
    expect(unlock, 32);
    ShearLedger book(int tip, {List<int>? claimed}) {
      final ledger = ShearLedger()..bindIdentity(id);
      ledger.rememberNodeChain(bodies: [
        {'height': 38, 'txs': [{'kind': 'lock', 'vaultLockNote': _hex(other)}]},
        {'height': testOpen, 'txs': [{'kind': 'lock', 'vaultLockNote': _hex(leaf)}]},
      ]);
      ledger.rememberNote(_lockRow(
        note: leaf, scalar: scalar, blind: blind, height: testOpen, unlock: unlock, epoch: 1, claimed: claimed));
      ledger.noteLiveHeight(tip);
      ledger.settleTo(tip);
      return ledger;
    }

    final p = kVaultPeriodBlocks;
    final inCutoff = book(testWidth - 1);
    final dest = inCutoff.homeDest(id.address, paymentCode: id.paymentCode);
    expect(vaultClaimPlan(inCutoff, seed: seed, dest: dest), isNull,
        reason: 'periods 12 to 15 do not hold the cutoff lock: no claim before period 16');
    final next = book(testWidth + 40);
    final plan = vaultClaimPlan(next, seed: seed, dest: dest);
    expect(plan, isNotNull);
    expect(plan!.period, 16, reason: 'the first claim is the first period of the earn epoch');
    final input = vaultClaimProveInput(next, plan, seed: seed, bps: ShearReserve().epochBps, magic: next.bookMagic);
    final leaves = (input['leaves'] as List).cast<Uint8List>().map(_hex).toList();
    expect(leaves, [_hex(other), _hex(leaf)], reason: 'period 16\'s frozen set holds the cutoff leaf');
    expect(input['which'], 1);
    expect((input['locks'] as List).single['unlockEpoch'], 32);
    // All sixteen periods of epoch 1 are claimable, and none after.
    final last = book(31 * p + 10, claimed: [for (var q = 16; q < 31; q++) q]);
    expect(vaultClaimPlan(last, seed: seed, dest: dest)?.period, 31);
    final done = book(32 * p + 10, claimed: [for (var q = 16; q < 32; q++) q]);
    expect(vaultClaimPlan(done, seed: seed, dest: dest), isNull, reason: 'period 32 is the unlock: no claim');
    // A lock one block before the cutoff claims from period 12 in its own epoch.
    final early = ShearLedger()..bindIdentity(id);
    early.rememberNodeChain(bodies: [
      {'height': testOpen - 1, 'txs': [{'kind': 'lock', 'vaultLockNote': _hex(leaf)}]},
    ]);
    early.rememberNote(_lockRow(
        note: leaf, scalar: scalar, blind: blind, height: testOpen - 1, unlock: lockUnlockPeriod(testOpen - 1, kBookMagic), epoch: 0));
    early.noteLiveHeight(testWidth - 1);
    early.settleTo(testWidth - 1);
    expect(vaultClaimPlan(early, seed: seed, dest: dest)?.period, 12);
  });

  test('lockedReturnForEpochNanos: a cutoff lock earns nothing in its own epoch and sixteen claims in the next', () {
    for (final (book, open) in [(kMagicMainnet, mainOpen), (kBookMagic, testOpen)]) {
      const bps = 281;
      final claim = stakeClaimNanos(bps: bps, magic: book)!;
      final late = (height: open, unlock: lockUnlockPeriod(open, book));
      final early = (height: open - 1, unlock: lockUnlockPeriod(open - 1, book));
      expect(late.unlock, 32, reason: book);
      expect(lockedReturnForEpochNanos(epoch: 0, bps: bps, magic: book, locks: [late]), 0, reason: book);
      expect(lockedReturnForEpochNanos(epoch: 1, bps: bps, magic: book, locks: [late]), 16 * claim, reason: book);
      expect(lockedReturnForEpochNanos(epoch: 1, bps: bps, magic: book, locks: [late], completedPeriods: 20), 4 * claim,
          reason: book);
      expect(lockedReturnForEpochNanos(epoch: 2, bps: bps, magic: book, locks: [late]), 0, reason: book);
      expect(lockedReturnForEpochNanos(epoch: 0, bps: bps, magic: book, locks: [early])!, greaterThan(2 * claim),
          reason: book);
      expect(lockedReturnForEpochNanos(epoch: 1, bps: bps, magic: book, locks: [early]), 0, reason: book);
    }
  });

  test('the withdraw leaf search finds a cutoff lock at its earn epoch', () {
    final seed = _seedOf(createIdentity().seedHex);
    final scalar = vaultLockOwnerBytes(seed, 0);
    final blind = vaultLockBlindBytes(seed, 0, kPiSheNanos, 0);
    for (final (book, open) in [(kMagicMainnet, mainOpen), (kBookMagic, testOpen)]) {
      final leaf = vaultLeafNote(amount: kPiSheNanos, scalar: scalar, blind: blind, unlock: lockUnlockPeriod(open, book));
      expect(
        vaultLeafEpochOf(leaf: leaf, amount: kPiSheNanos, scalar: scalar, blind: blind, epochEnd: 1024),
        1,
        reason: '$book: the leaf is found at its earn epoch',
      );
    }
    // The old arrival-period unlock is on no epoch's grid: no search found it.
    final old = vaultLeafNote(amount: kPiSheNanos, scalar: scalar, blind: blind, unlock: 13);
    expect(vaultLeafEpochOf(leaf: old, amount: kPiSheNanos, scalar: scalar, blind: blind, epochEnd: 1024), isNull);
  });

  test('a cutoff lock is not offered as matured at the end of the epoch it was mined in', () {
    final seed = _seedOf(createIdentity().seedHex);
    final late = _lockRow(
      note: _leaf(9),
      scalar: vaultLockOwnerBytes(seed, 0),
      blind: vaultLockBlindBytes(seed, 0, kPiSheNanos, 0),
      height: testOpen,
      unlock: 32,
      epoch: 1,
    );
    final early = _lockRow(
      note: _leaf(10),
      scalar: vaultLockOwnerBytes(seed, 1),
      blind: vaultLockBlindBytes(seed, 1, kPiSheNanos, 0),
      height: testOpen - 1,
      unlock: 16,
      epoch: 0,
      salt: 1,
    );
    const t0 = 1700000000000;
    final reserve = ShearReserve()
      ..epochRead = true
      ..currentEpoch = 0
      ..epochStartMs = t0;
    final over = t0 + kReserveEpochMs;
    expect(reserveWithdrawOpen(reserve, [late], nowMs: over), isFalse, reason: 'epoch 0 is over, the lock is of epoch 1');
    expect(reserveWithdrawOpen(reserve, [early], nowMs: over), isTrue);
    expect(reserveLeafEpochEnded([late], 1), isFalse, reason: 'still open through epoch 1');
    expect(reserveLeafEpochEnded([late], 2), isTrue, reason: 'out once epoch 1 has ended');
    reserve
      ..currentEpoch = 1
      ..epochStartMs = t0 + kReserveEpochMs;
    expect(reserveWithdrawOpen(reserve, [late], nowMs: reserve.epochStartMs + 1), isFalse);
    expect(reserveWithdrawOpen(reserve, [late], nowMs: reserve.epochStartMs + kReserveEpochMs), isTrue);
  });

  test('a cutoff lock does not vote in the epoch it was mined in, and votes in the next', () {
    final seed = _seedOf(createIdentity().seedHex);
    final rows = <Map<String, dynamic>>[
      _lockRow(
        note: _leaf(11),
        scalar: vaultLockOwnerBytes(seed, 0),
        blind: vaultLockBlindBytes(seed, 0, kPiSheNanos, 0),
        height: 100,
        unlock: 16,
        epoch: 0,
      ),
      _lockRow(
        note: _leaf(12),
        scalar: vaultLockOwnerBytes(seed, 1),
        blind: vaultLockBlindBytes(seed, 1, kPiSheNanos, 0),
        height: testOpen,
        unlock: 32,
        epoch: 1,
        salt: 1,
      ),
    ];
    final leaves = reserveLockLeaves(rows)!;
    expect(leaves.length, 2);
    expect(leavesVotingIn(leaves, 0).map((l) => l['unlock']).toList(), [16]);
    expect(leavesVotingIn(leaves, 1).map((l) => l['unlock']).toList(), [16, 32]);
  });

  // The node takes a lock's term from the block it is mined in (tip + 1):
  // the owner signature and the stamp must name that block's epoch, and the
  // stamp the end of the epoch the lock belongs to on the genesis grid
  // (reserve_vault.js lockUnlockOf, lockStampRejected). A wall-clock epoch
  // that disagrees is a lock the node refuses.
  group('the signed epoch is the epoch of the block the lock is mined in', () {
    const genesisMs = 1599904780000;
    final spanMs = vaultEpochBlocksFor(kBookMagic) * 90000;

    test('sealSignReserveWire: the clock says epoch 0, the block is in epoch 1', () {
      final seed = _seedOf(createIdentity().seedHex);
      final built = _sealAt(spendSeed: seed, clockEpoch: 0, lockHeight: testWidth + 1, genesisMs: genesisMs, unlockAtMs: 1);
      expect(built['lockUnlock'], 32);
      expect(built['lockAuth'], _authFor(built, seed, 1), reason: 'the owner signature names epoch 1');
      expect(built['lockAuth'], isNot(_authFor(built, seed, 0)));
      final out = _lockVoutOf(built);
      expect(out['lockEpoch'], 1);
      expect(out['unlockAtMs'], genesisMs + 2 * spanMs, reason: 'the end of epoch 1 on the genesis grid');
    });

    test('sealSignReserveWire: the clock says epoch 1, the block is in epoch 0', () {
      final seed = _seedOf(createIdentity().seedHex);
      final built = _sealAt(spendSeed: seed, clockEpoch: 1, lockHeight: 100, genesisMs: genesisMs, unlockAtMs: 1);
      expect(built['lockUnlock'], 16);
      expect(built['lockAuth'], _authFor(built, seed, 0), reason: 'the owner signature names epoch 0');
      final out = _lockVoutOf(built);
      expect(out['lockEpoch'], 0);
      expect(out['unlockAtMs'], genesisMs + spanMs);
    });

    test('sealSignReserveWire: a cutoff block signs its own epoch and stamps the end of the next', () {
      final seed = _seedOf(createIdentity().seedHex);
      final built = _sealAt(spendSeed: seed, clockEpoch: 1, lockHeight: testOpen, genesisMs: genesisMs, unlockAtMs: 1);
      expect(built['lockUnlock'], 32);
      expect(built['lockAuth'], _authFor(built, seed, 0));
      final out = _lockVoutOf(built);
      expect(out['lockEpoch'], 0, reason: 'the node checks the block epoch (lockStampRejected)');
      expect(out['unlockAtMs'], genesisMs + 2 * spanMs, reason: 'and the end of the earn epoch');
    });

    test('sealSignReserveWire: a stamp with no genesis time is refused, never a clock guess', () {
      final seed = _seedOf(createIdentity().seedHex);
      expect(() => _sealAt(spendSeed: seed, clockEpoch: 0, lockHeight: 100, unlockAtMs: genesisMs + spanMs), throwsA(isA<StateError>()));
      // No stamp asked: the lock is sealed with the height's term.
      final built = _sealAt(spendSeed: seed, clockEpoch: 0, lockHeight: testWidth + 1);
      expect(built['lockAuth'], _authFor(built, seed, 1));
      expect(_lockVoutOf(built).containsKey('unlockAtMs'), isFalse);
    });

    Future<Map<String, dynamic>> lockPosted(int tip, {required int clockEpoch}) async {
      final w = _walletAt(tip);
      expect(w.ledger.tipHeight, tip + 1, reason: 'control: the lock is mined in the next block');
      expect(headerTimestampMs(testGenesisHeader()), genesisMs, reason: 'control: header 1 time');
      final now = DateTime.now().millisecondsSinceEpoch;
      final reserve = ShearReserve()
        ..applyRemotePortal(w.dest, {
          'dest': w.dest,
          'chainEpoch': clockEpoch,
          'chainEpochStartMs': now - 60000,
        });
      expect(reserve.lockClockAt(now)?.epoch, clockEpoch, reason: 'control: the clock names epoch $clockEpoch');
      final posted = await postReserveDeposit(
        ledger: w.ledger,
        reserve: reserve,
        restFrame: w.address,
        paymentCode: w.paymentCode,
        dest: w.dest,
        nanos: BigInt.from(kPiSheNanos),
        depth: 0,
        spendSeed: w.spendSeed,
        local: true,
      );
      expect(posted.posted, isTrue, reason: posted.remark);
      return w.ledger.notes.lastWhere((n) => n['kind'] == 'lock');
    }

    test('a posted lock: the clock says epoch 2, the next block is in epoch 0', () async {
      final lock = await lockPosted(20, clockEpoch: 2);
      expect(lock['lockEpoch'], 0);
      expect(lock['unlockAtMs'], genesisMs + spanMs);
    });

    test('a posted lock: the clock says epoch 0, the next block is in epoch 1', () async {
      final lock = await lockPosted(testWidth + 60, clockEpoch: 0);
      expect(lock['lockEpoch'], 1);
      expect(lock['unlockAtMs'], genesisMs + 2 * spanMs);
    });

    test('a posted lock: the next block is in the cutoff', () async {
      final lock = await lockPosted(testOpen + 10, clockEpoch: 0);
      expect(lock['lockEpoch'], 0);
      expect(lock['unlockAtMs'], genesisMs + 2 * spanMs);
    });
  });
}
