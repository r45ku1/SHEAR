import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/shear_ctf.dart';
import 'package:shear_wallet/shear_eip712.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_reserve.dart';
import 'package:shear_wallet/shear_session.dart';

import 'support/scanned_book.dart';
import 'support/sealed_book.dart';
import 'support/she.dart';
import 'support/spend_chain.dart';

void main() {
  test('spendable is the opened notes, and a smaller reserve deposit can use it', () async {
    final id = createIdentity();
    final seed = seedOf(id);
    final ledger = ShearLedger()..bindIdentity(id);
    // The chain its spends sign for: header 1 of the test chain (R07).
    bindTestSpendChain(ledger);
    ledger.spendSeed = seed;
    final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    // One real opened note (commit, note commit, blind, range proof, admit
    // key) of 4 SHE. A lock is exactly one π leaf (4e1ea9bc, 26 Oct), so the
    // smaller deposit is π, and 4 SHE covers π plus its levy.
    ledger.rememberNote(sealedNoteOn(home, seed, _noteNanos, height: 1));
    ledger.restoreSealedTip(20);
    ledger.rememberDest(home);
    ledger.rememberNodeChain(history: [
      {
        'kind': 'coinbase',
        'dest': home,
        'amount': 5.0,
        'height': 1,
      },
    ]);
    ledger.creditKnownNodeLands();
    ledger.settleTo(20);
    // W20: a deposit plans only from a book read in this process at the tip
    // (the send gate); this book stands for one.
    ledger.scanToTip();
    ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);

    final noteUnits = BigInt.from(_noteNanos);
    final owned = ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode);
    expect(owned, noteUnits);
    expect(ledger.spendableNanos(home), noteUnits);
    expect(ledger.usableSpendableNanos(home), noteUnits);

    final cover = planLockFunding(
      ledger,
      restFrame: id.address,
      paymentCode: id.paymentCode,
      needNanos: BigInt.from(kPiSheNanos),
    );
    expect(cover.haveNanos, noteUnits);
    expect(lockFundingShortfall(cover), isEmpty);

    final over = planLockFunding(
      ledger,
      restFrame: id.address,
      paymentCode: id.paymentCode,
      needNanos: she('5'),
    );
    expect(over.haveNanos, noteUnits);
    expect(lockFundingShortfall(over), contains('Not enough Continuum spendable'));

    final dest = vaultDest(id.address, viewKey: id.viewKey)!;
    // The chain is in its first epoch: the node's read names epoch 0 with its
    // clock (owner ruling 16 Nov 2026; R26/R02 refuse a lock with no read).
    final reserve = ShearReserve()
      ..applyRemotePortal(dest, {'dest': dest, 'currentEpoch': 0, 'epochStartMs': DateTime.now().millisecondsSinceEpoch});
    final posted = await postReserveDeposit(
      ledger: ledger,
      reserve: reserve,
      restFrame: id.address,
      paymentCode: id.paymentCode,
      dest: dest,
      nanos: BigInt.from(kPiSheNanos),
      depth: 0,
      spendSeed: hexToBytes(id.seedHex),
      local: true,
    );
    expect(posted.remark, isNot(contains('Not enough Continuum spendable')));
    expect(posted.posted, isTrue, reason: posted.remark);
    expect(ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode), lessThan(noteUnits));
  });

  // WH round 10 P2-1: consensus checks a lock against the chain epoch
  // (lockUnlockOf), and an opened vault can lag it by one epoch. Since C-820
  // the node counts that epoch from the block the lock is mined in, not from
  // a clock: the posted lock names the epoch of the next block (tip 20 is in
  // epoch 0) and its end on the genesis grid, not the vault's epoch and not
  // the epoch the read's clock runs on to.
  test('a lock posted from a lagging vault read names the epoch of its block and that epoch\'s end', () async {
    final id = createIdentity();
    final seed = seedOf(id);
    final ledger = ShearLedger()..bindIdentity(id);
    bindTestSpendChain(ledger);
    ledger.spendSeed = seed;
    final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    ledger.rememberNote(sealedNoteOn(home, seed, _noteNanos, height: 1));
    ledger.restoreSealedTip(20);
    ledger.rememberDest(home);
    ledger.rememberNodeChain(history: [
      {'kind': 'coinbase', 'dest': home, 'amount': 5.0, 'height': 1},
    ]);
    ledger.creditKnownNodeLands();
    ledger.settleTo(20);
    // W20: a deposit plans only from a book read in this process at the tip
    // (the send gate); this book stands for one.
    ledger.scanToTip();
    ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);

    final dest = vaultDest(id.address, viewKey: id.viewKey)!;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    // The read is from more than one epoch ago (WH r11 P2-2): the posted lock
    // names the epoch at the lock's own time, chain epoch 2.
    final chainStart = nowMs - kReserveEpochMs - 60_000;
    final reserve = ShearReserve()
      ..applyRemotePortal(dest, {
        'dest': dest,
        'currentEpoch': 0,
        'epochStartMs': chainStart - kReserveEpochMs,
        'chainEpoch': 1,
        'chainEpochStartMs': chainStart,
      });
    expect(reserve.currentEpoch, 0, reason: 'control: the vault lags at epoch 0');
    final posted = await postReserveDeposit(
      ledger: ledger,
      reserve: reserve,
      restFrame: id.address,
      paymentCode: id.paymentCode,
      dest: dest,
      nanos: BigInt.from(kPiSheNanos),
      depth: 0,
      spendSeed: hexToBytes(id.seedHex),
      local: true,
    );
    expect(posted.posted, isTrue, reason: posted.remark);
    final lock = ledger.notes.lastWhere((n) => n['kind'] == 'lock');
    expect(ledger.tipHeight, 21, reason: 'control: the lock is mined in block 21, epoch 0');
    expect(lock['lockEpoch'], 0, reason: 'the epoch of the block, not the clock\'s 2');
    final genesisMs = headerTimestampMs(testGenesisHeader())!;
    expect(lock['unlockAtMs'], genesisMs + kReserveEpochMs, reason: 'the end of epoch 0 on the genesis grid');
  });

  test('unopened node rows and pool figures are not spendable', () async {
    final id = createIdentity();
    final payee = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    final to = (ShearLedger()..bindIdentity(payee))
        .homeDest(payee.address, paymentCode: payee.paymentCode);
    expect(to, isNot(home));
    ledger.rememberDest(home);
    ledger.rememberNodeChain(
      notes: [
        {
          'dest': home,
          'kind': 'coinbase',
          'height': 1,
          'valueProof': {'v': 5 * kUnitsPerShe},
        },
      ],
      history: [
        {
          'kind': 'coinbase',
          'dest': home,
          'amount': 4.0,
          'height': 2,
        },
      ],
    );
    ledger.restoreSealedTip(20);
    ledger.creditKnownNodeLands();
    ledger.settleTo(20);
    // R01c (docs/R01c-DESIGN.md 5.1): the pool snapshot reader is gone; no pool balance, pending, incoming or owed figure reaches the book.
    expect(ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode), BigInt.zero);
    expect(ledger.usableSpendableNanos(home), BigInt.zero);
    // No note opened, so there is nothing to spend yet: the send waits for a
    // sealed note (kErrNoSealedNote) and never draws on the rows or the pool
    // figure. It is not a balance shortfall either.
    await expectLater(
      ledger.send(from: home, to: to, nanos: she('0.01'), local: true),
      throwsA(
        isA<StateError>().having((e) => e.message, 'message', kErrNoSealedNote),
      ),
    );
    expect(ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode), BigInt.zero);
  });

  test('Verifying follow reads the session in the worker and does not encode notes on the caller', () async {
    final dir = Directory.systemTemp.createTempSync('shear-follow-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final session = ShearSession(store: File('${dir.path}/session.json'));
    await session.loadOrCreate();
    await session.setPassword('test-pass-1');
    final id = session.identity!;
    final ledger = ShearLedger()..bindIdentity(id);
    final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    ledger.rememberNote({
      'address': home,
      'dest': home,
      'verified': true,
      'height': 1,
      'nanos': 3 * kUnitsPerShe,
      'commit': Uint8List(32)..[0] = 9,
      'r': Uint8List(32)..[0] = 8,
    });
    final caller = identityHashCode(Isolate.current).toString();
    await ledger.followOffUiNanos(
      restFrame: id.address,
      paymentCode: id.paymentCode,
      full: false,
      sessionPath: session.store.path,
      sessionPassword: session.password,
    );
    expect(debugLastFollowSpecKeys, contains('sessionPath'));
    expect(debugLastFollowSpecKeys, isNot(contains('notes')));
    expect(debugLastFollowSpecKeys, isNot(contains('txs')));
    expect(debugCreditFollowStamp, isNot(caller));
    expect(debugCreditFollowKind, 'balances');
    final main = File('lib/main.dart').readAsStringSync();
    expect(main, contains('sessionPath: session.store.path'));
    expect(main, isNot(contains(
      'ledger.recheckRestFrameSpendableNanos(id!.address, paymentCode: id!.paymentCode)',
    )));
    expect(kWalletVersion, '11.3.3');
  });
}

const int _noteNanos = 4 * kUnitsPerShe;
