import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ctf.dart';
import 'package:shear_wallet/shear_pack.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_levy.dart';
import 'package:shear_wallet/shear_reserve.dart';
import 'package:shear_wallet/shear_session.dart';

import 'support/sealed_book.dart';
import 'support/she.dart';
import 'support/spend_chain.dart';

void main() {
  test('epoch day is 1-based and never 0', () {
    const start = 1_700_000_000_000;
    expect(reserveDayOfEpoch(epochStartMs: 0, nowMs: start), isNull);
    expect(
      reserveDayOfEpoch(epochStartMs: start, nowMs: start + 86400000 - 1),
      1,
    );
    expect(
      reserveDayOfEpoch(epochStartMs: start, nowMs: start + (86400000 * 1.4).floor()),
      2,
    );
    expect(
      reserveDayOfEpoch(epochStartMs: start, nowMs: start + 86400000 * 9),
      kReserveEpochDays,
    );
    expect(
      reserveDayOfEpoch(epochStartMs: start, nowMs: start),
      inInclusiveRange(1, kReserveEpochDays),
    );
  });

  test('avg block reward is gross sealed pot over height with no 1.0 clamp', () {
    final half = sealedAvgBlockRewardNanos(
      potEmittedNanos: 50 * kUnitsPerShe,
      hashBonusEmittedNanos: 0,
      height: 100,
    );
    expect(half, she('0.5'));
    final gross = sealedAvgBlockRewardNanos(
      potEmittedNanos: 100 * kUnitsPerShe,
      hashBonusEmittedNanos: 0,
      height: 100,
    );
    expect(gross, she('1'));
    expect(gross, isNot(she('0.99')));
    expect(
      sealedAvgBlockRewardNanos(potEmittedNanos: 0, hashBonusEmittedNanos: 0, height: 0),
      isNull,
    );
    final fat = sealedAvgBlockRewardNanos(
      potEmittedNanos: 150 * kUnitsPerShe,
      hashBonusEmittedNanos: 50 * kUnitsPerShe,
      height: 100,
    );
    expect(fat, she('2'));
    final dust = sealedAvgBlockRewardNanos(
      potEmittedNanos: 179600000000000,
      hashBonusEmittedNanos: 10477056,
      height: 1796,
    );
    expect(dust, isNotNull);
    expect(dust, isNot(she('1')));
    expect(
      dust,
      BigInt.from(179600000000000 + 10477056) ~/ BigInt.from(1796),
    );
    expect(
      avgBlockRewardLabel(
        potEmittedNanos: 150 * kUnitsPerShe,
        hashBonusEmittedNanos: 50 * kUnitsPerShe,
        height: 100,
      ),
      isNot('1.000000000 SHE'),
    );
  });

  test('archive unlock does not invent spendable and a zero supply does not wipe Q', () {
    final id = createIdentity();
    final ledger = ShearLedger()..viewSecret = id.viewKey;
    final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    applyUserArchive(ledger, {
      'dests': [dest],
      'sealedHeight': 4,
      'txs': [
        {
          'id': 'land',
          'from': 'coinbase',
          'to': dest,
          'units': '4000000000000',
          'kind': 'coinbase',
          'height': 2,
          'confirmed': true,
        },
      ],
    });
    expect(ledger.spendableNanos(dest), BigInt.zero);
    expect(ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode), BigInt.zero);
    // An advisory 0.25 is not a coin. The archive left no opened note, so
    // rememberSpendable must not raise what a send can use.
    ledger.rememberSpendable(dest, she('0.25'));
    expect(ledger.spendableNanos(dest), BigInt.zero);
    expect(ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode), BigInt.zero);
    ledger.applyCirculatingNanos(100 * kUnitsPerShe);
    ledger.applyCirculatingNanos(0);
    expect(ledger.circulatingNanos, 100 * kUnitsPerShe);
    expect(integralQCirculationLabel(null), '—');
    expect(integralQCirculationLabel(0), '—');
    expect(integralQCirculationLabel(ledger.circulatingNanos), contains('(circulation)'));
    expect(
      spendableExceedsCirculating(
        spendableNanos: she('0.25'),
        circulatingNanos: ledger.circulatingNanos,
      ),
      isFalse,
    );
    expect(
      spendableExceedsCirculating(spendableNanos: she('101'), circulatingNanos: 100 * kUnitsPerShe),
      isTrue,
    );
    expect(
      fundsNotCorrectlyShown(spendableNanos: she('101'), circulatingNanos: 100 * kUnitsPerShe),
      isTrue,
    );
    expect(
      fundsNotCorrectlyShown(spendableNanos: she('0.25'), circulatingNanos: ledger.circulatingNanos),
      isFalse,
    );
    expect(kFundsNotCorrectlyShown, 'Your funds are not correctly shown.');
  });

  test('withdraw sign does not credit Continuum spendable', () async {
    // A real sealed 10 SHE note mined 9 deep: a bare round credit is never Spendable.
    final book = SealedBook.fund([10 * kUnitsPerShe]);
    final alice = book.id;
    final ledger = book.ledger;
    final continuum = book.from;
    expect(book.spendableUnits, 10 * kUnitsPerShe);
    final vault = vaultDest(alice.address, viewKey: alice.viewKey)!;
    const t0 = 1700000000000;
    final reserve = ShearReserve();
    reserve.applyRemotePortal(vault, {'epochStartMs': t0, 'currentEpoch': 1});
    expect(reserve.deposit(dest: vault, nanos: kPiSheNanos, nowMs: t0, payout: continuum), isNull);
    await ledger.send(
      from: continuum,
      to: vault,
      nanos: BigInt.from(kPiSheNanos),
      local: true,
      kind: 'lock',
      programId: kReserveProgram,
      restFrame: alice.address,
      paymentCode: alice.paymentCode,
      spendSeed: book.seed,
      // The lock names the synced epoch, as the CLI and UI pass it (R26).
      currentEpoch: reserve.currentEpoch,
    );
    final afterLock = ledger.spendableNanos(continuum);
    expect(afterLock, lessThan(she('10')));
    // r9 T8: the posted-withdraw settle.
    reserve.settlePostedWithdraw(dest: vault, nowMs: t0 + kReserveEpochMs);
    expect(reserve.totalLockedNanos, 0);
    expect(ledger.spendableNanos(continuum), afterLock);
    expect(ledger.spendableOwnedNanos(alice.address, paymentCode: alice.paymentCode), afterLock);
    expect(reserve.portal(vault).nanos, 0);
    final painted = ledger.creditReserve(to: continuum, nanos: BigInt.from(kPiSheNanos) + she('1'));
    expect(painted.confirmed, isFalse);
    expect(ledger.spendableNanos(continuum), afterLock);
    expect(ledger.spendableOwnedNanos(alice.address, paymentCode: alice.paymentCode), afterLock);
    expect(ledger.transactions.where((t) => t.kind == 'reserve' || t.id == painted.id), isEmpty);
  });

  test('confirmed lock lowers spendableOwned by lock plus levy once', () async {
    // A Vault lock is exactly one π leaf (4e1ea9bc, 26 Oct), funded from a
    // real sealed 5 SHE note mined 9 deep.
    final book = SealedBook.fund([5 * kUnitsPerShe]);
    final alice = book.id;
    final ledger = book.ledger;
    final continuum = book.from;
    final before = ledger.spendableOwnedNanos(alice.address, paymentCode: alice.paymentCode);
    expect(before, she('5'));
    final lockNanos = kPiSheNanos;
    final lockUnits = BigInt.from(lockNanos);
    final levy = levyNanos(lockNanos);
    final vault = vaultDest(alice.address, viewKey: alice.viewKey)!;
    const t0 = 1700000000000;
    final reserve = ShearReserve();
    // A synced reserve clock: a lock names its epoch (R26).
    reserve.applyRemotePortal(vault, {'epochStartMs': t0, 'currentEpoch': 1});
    expect(reserve.deposit(dest: vault, nanos: lockNanos, nowMs: t0, payout: continuum), isNull);
    final tx = await ledger.send(
      from: continuum,
      to: vault,
      nanos: lockUnits,
      local: true,
      kind: 'lock',
      programId: kReserveProgram,
      restFrame: alice.address,
      paymentCode: alice.paymentCode,
      spendSeed: book.seed,
      currentEpoch: reserve.currentEpoch,
    );
    expect(tx.kind, 'lock');
    final after = ledger.spendableOwnedNanos(alice.address, paymentCode: alice.paymentCode);
    final levyUnits = BigInt.from(levy);
    expect(after, before - lockUnits - levyUnits);
    expect(reserve.totalLockedNanos, lockNanos);
    expect(reserve.portal(vault).nanos, lockNanos);
    expect(ledger.spendableNanos(vault), BigInt.zero);
    expect(after + lockUnits, before - levyUnits);
    ledger.settleTo(1 + ShearLedger.spendableConfirmations);
    expect(
      ledger.spendableOwnedNanos(alice.address, paymentCode: alice.paymentCode),
      after,
    );
    expect(reserve.totalLockedNanos, lockNanos);
  });

  test('withdraw spend message signs the id and nonce, and a lock does not', () {
    final commit = Uint8List(32)..fillRange(0, 32, 3);
    final noteCommit = Uint8List(32)..fillRange(0, 32, 4);
    final portal = 'aa' * 32;
    final payout = 'bb' * 32;
    // The vector names its chain: both languages read the book and the
    // genesis hash from the file.
    final vector = readSpendVector('withdraw_spend_msg.txt');
    Uint8List message(String kind, String id, int nonceByte, {String? book, Uint8List? genesis}) {
      return reserveSpendMessage(
        bookName: book ?? vector.book,
        genesis: genesis ?? vector.genesis,
        from: 'ssa1q',
        vout: [
          {'kind': kind, 'commit': commit, 'noteCommit': noteCommit, 'valueProof': {'v': 1000}},
        ],
        vin: [
          {'dest20': Uint8List(20), 'noteCommit': noteCommit},
        ],
        kind: kind,
        portalId: portal,
        payoutPortalId: payout,
        programId: 'shear-reserve-v1',
        choice: '',
        fee: 0,
        suffixNanos: 1000,
        commit: commit,
        id: id,
        withdrawNonce: Uint8List(32)..fillRange(0, 32, nonceByte),
      );
    }

    String hex(Uint8List b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
    expect(hex(message('withdraw', 'wd-1', 1)), vector.message);
    // The same body for another book, or another genesis, is another message.
    expect(
      message('withdraw', 'wd-1', 1, book: 'shear-regtest'),
      isNot(equals(message('withdraw', 'wd-1', 1))),
    );
    final otherGenesis = Uint8List.fromList(vector.genesis)..[0] ^= 1;
    expect(
      message('withdraw', 'wd-1', 1, genesis: otherGenesis),
      isNot(equals(message('withdraw', 'wd-1', 1))),
    );
    expect(message('withdraw', 'wd-1', 1), isNot(equals(message('withdraw', 'wd-2', 1))));
    expect(message('withdraw', 'wd-1', 1), isNot(equals(message('withdraw', 'wd-1', 2))));
    expect(message('lock', 'lock-a', 1), equals(message('lock', 'lock-b', 9)));
  });
}
