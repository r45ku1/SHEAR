import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_levy.dart';
import 'package:shear_wallet/shear_vault_reward.dart' show kPiSheNanos;

/// Session lock debit (R105). One π lock from a smaller note, with a second
/// free note beside it. Spendable is the shipped figure and the send selector.
///
/// R01c (docs/R01c-DESIGN.md 5.8): "A note is Spendable only when the proven
/// scan has reached the verified tip". Every book here settles a tip by hand
/// and stands for a wallet whose scan has reached it, so it moves the scan
/// cursor to that tip (restoreBodyScan) beside each settleTo.
void main() {
  test('a spent lock input drops its session debit without a restart', () async {
    final id = createIdentity();
    final live = ShearLedger()..bindIdentity(id);
    final frame = id.address;
    final code = id.paymentCode;
    final dest = live.homeDest(frame, paymentCode: code);
    const tip = 100;
    live.noteLiveHeight(tip);
    live.settleTo(tip);
    live.restoreBodyScan(required: false, scanTo: tip);
    live.markSpendableReadForTest();

    final inputNanos = 5 * kUnitsPerShe;
    final freeNanos = 10 * kUnitsPerShe;
    final input = _coin(dest, nanos: inputNanos, height: 1, salt: 5, tag: 'aa' * 32);
    final free = _coin(dest, nanos: freeNanos, height: 1, salt: 10, tag: 'bb' * 32);
    live.rememberNote(input);
    live.rememberNote(free);
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);

    final piNanos = BigInt.from(kPiSheNanos);
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );

    BigInt shown() => live.displayedSpendableNanos(frame, paymentCode: code);
    BigInt planned() => live.plannerSelectableNanos(frame, paymentCode: code);

    final openOracle = _oracle(id, dest, [input, free], const []);
    final openShown = openOracle.displayedSpendableNanos(frame, paymentCode: code);
    final openPlanned = openOracle.plannerSelectableNanos(frame, paymentCode: code);
    expect(openPlanned, openShown, reason: 'oracle send matches its figure');
    expect(planned(), shown(), reason: 'before confirm, send matches the figure');
    final debit = openShown - shown();
    expect(
      debit,
      BigInt.from(kPiSheNanos) + BigInt.from(levyNanos(kPiSheNanos)),
      reason: 'unspent lock inputs withhold the lock amount and the levy',
    );

    final unspentSpec = live.exportCreditFollow(
      restFrame: frame,
      paymentCode: code,
      full: true,
    );

    _adoptTags(live, [input['spendTag'] as String]);
    final spentOracle = _oracle(id, dest, [input, free], [input['spendTag'] as String]);
    final spentShown = spentOracle.displayedSpendableNanos(frame, paymentCode: code);
    final spentPlanned = spentOracle.plannerSelectableNanos(frame, paymentCode: code);
    expect(spentPlanned, spentShown, reason: 'spent oracle send matches its figure');
    expect(shown(), spentShown, reason: 'confirmed spend clears the debit from the figure');
    expect(planned(), spentPlanned, reason: 'confirmed spend clears the debit a send uses');
    expect(shown(), planned(), reason: 'after confirm, the figure is what a send can use');

    final spentSpec = live.exportCreditFollow(
      restFrame: frame,
      paymentCode: code,
      full: true,
    );

    _adoptTags(live, const []);
    expect(shown(), openShown - debit, reason: 'a reorg that unspends the inputs restores the debit');
    expect(planned(), openPlanned - debit, reason: 'the restored debit is what a send withholds');

    _adoptTags(live, [input['spendTag'] as String]);
    expect(shown(), spentShown, reason: 'a reorg that leaves the inputs spent keeps the debit clear');
    expect(planned(), spentPlanned, reason: 'a send stays clear when the reorg leaves the inputs spent');

    final reloadedSpent = _reload(id, spentSpec, tip);
    expect(
      reloadedSpent.displayedSpendableNanos(frame, paymentCode: code),
      spentShown,
      reason: 'reload does not bring a cleared debit back',
    );
    expect(
      reloadedSpent.plannerSelectableNanos(frame, paymentCode: code),
      spentPlanned,
      reason: 'reload does not bring the debit back onto a send',
    );

    final reloadedOpen = _reload(id, unspentSpec, tip);
    expect(
      reloadedOpen.displayedSpendableNanos(frame, paymentCode: code),
      openShown - debit,
      reason: 'reload keeps the debit while the inputs are unspent',
    );
    expect(
      reloadedOpen.plannerSelectableNanos(frame, paymentCode: code),
      openPlanned - debit,
      reason: 'reload keeps the send debit while the inputs are unspent',
    );
  });

  test('an opened time lock is not the note the session debit peels', () async {
    final id = createIdentity();
    final live = ShearLedger()..bindIdentity(id);
    final frame = id.address;
    final code = id.paymentCode;
    final dest = live.homeDest(frame, paymentCode: code);
    const tip = 100;
    const unlockAt = 1700000000000;
    live.noteLiveHeight(tip);
    live.settleTo(tip);
    live.restoreBodyScan(required: false, scanTo: tip);
    live.markSpendableReadForTest();
    final opened = _coin(
      dest,
      nanos: 4 * kUnitsPerShe,
      height: 1,
      salt: 7,
      tag: 'cc' * 32,
    );
    opened['kind'] = 'lock';
    opened['unlockAtMs'] = unlockAt;
    final input = _coin(
      dest,
      nanos: 5 * kUnitsPerShe,
      height: 1,
      salt: 5,
      tag: 'aa' * 32,
    );
    final free = _coin(
      dest,
      nanos: 10 * kUnitsPerShe,
      height: 1,
      salt: 10,
      tag: 'bb' * 32,
    );
    live.rememberNote(opened);
    live.rememberNote(input);
    live.rememberNote(free);
    _openTip(live, unlockAt + 1000);
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    final piNanos = BigInt.from(kPiSheNanos);
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    BigInt shown() => live.displayedSpendableNanos(frame, paymentCode: code);
    BigInt planned() => live.plannerSelectableNanos(frame, paymentCode: code);
    final openedTag = opened['spendTag'] as String;
    final inputTag = input['spendTag'] as String;
    _adoptTags(live, [openedTag]);
    final still = await _debitOracle(
      id,
      dest,
      [opened, input, free],
      [openedTag],
      unlockAt + 1000,
    );
    expect(planned(), shown(), reason: 'a spent time lock does not split the figure from a send');
    expect(
      shown(),
      still.displayedSpendableNanos(frame, paymentCode: code),
      reason: 'spending an opened time lock leaves the pot debit in place',
    );
    expect(
      planned(),
      still.plannerSelectableNanos(frame, paymentCode: code),
      reason: 'a send still withholds the pot the debit peels',
    );
    _adoptTags(live, [openedTag, inputTag]);
    final cleared = _oracle(id, dest, [opened, input, free], [openedTag, inputTag]);
    _openTip(cleared, unlockAt + 1000);
    expect(
      shown(),
      cleared.displayedSpendableNanos(frame, paymentCode: code),
      reason: 'spending the peeled pot clears the debit',
    );
    expect(
      planned(),
      cleared.plannerSelectableNanos(frame, paymentCode: code),
      reason: 'a send matches once the peeled pot is spent',
    );
  });

  test('a second lock peels past the pots the first hold already has', () async {
    final id = createIdentity();
    final live = ShearLedger()..bindIdentity(id);
    final frame = id.address;
    final code = id.paymentCode;
    final dest = live.homeDest(frame, paymentCode: code);
    const tip = 100;
    live.noteLiveHeight(tip);
    live.settleTo(tip);
    live.restoreBodyScan(required: false, scanTo: tip);
    live.markSpendableReadForTest();
    final small = _coin(
      dest,
      nanos: 4 * kUnitsPerShe,
      height: 1,
      salt: 4,
      tag: 'aa' * 32,
    );
    final free = _coin(
      dest,
      nanos: 10 * kUnitsPerShe,
      height: 1,
      salt: 10,
      tag: 'bb' * 32,
    );
    live.rememberNote(small);
    live.rememberNote(free);
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    final piNanos = BigInt.from(kPiSheNanos);
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    final smallTag = small['spendTag'] as String;
    _adoptTags(live, [smallTag]);
    final still = _oracle(id, dest, [small, free], [smallTag]);
    await still.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    expect(
      live.displayedSpendableNanos(frame, paymentCode: code),
      still.displayedSpendableNanos(frame, paymentCode: code),
      reason: 'spending the first pot leaves the second debit on the next pot',
    );
    expect(
      live.plannerSelectableNanos(frame, paymentCode: code),
      still.plannerSelectableNanos(frame, paymentCode: code),
      reason: 'a send still withholds the second lock',
    );
    expect(
      live.displayedSpendableNanos(frame, paymentCode: code),
      live.plannerSelectableNanos(frame, paymentCode: code),
      reason: 'the second debit is what a send withholds',
    );
  });

  test('spending only the later pot clears that lock', () async {
    final id = createIdentity();
    final live = ShearLedger()..bindIdentity(id);
    final frame = id.address;
    final code = id.paymentCode;
    final dest = live.homeDest(frame, paymentCode: code);
    const tip = 100;
    live.noteLiveHeight(tip);
    live.settleTo(tip);
    live.restoreBodyScan(required: false, scanTo: tip);
    live.markSpendableReadForTest();
    final small = _coin(
      dest,
      nanos: 4 * kUnitsPerShe,
      height: 1,
      salt: 4,
      tag: 'aa' * 32,
    );
    final free = _coin(
      dest,
      nanos: 10 * kUnitsPerShe,
      height: 1,
      salt: 10,
      tag: 'bb' * 32,
    );
    live.rememberNote(small);
    live.rememberNote(free);
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    final piNanos = BigInt.from(kPiSheNanos);
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    final laterTag = free['spendTag'] as String;
    _adoptTags(live, [laterTag]);
    final still = _oracle(id, dest, [small, free], [laterTag]);
    await still.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    expect(
      live.displayedSpendableNanos(frame, paymentCode: code),
      still.displayedSpendableNanos(frame, paymentCode: code),
      reason: 'spending the later pot leaves the first lock',
    );
    expect(
      live.plannerSelectableNanos(frame, paymentCode: code),
      still.plannerSelectableNanos(frame, paymentCode: code),
      reason: 'a send leaves the first lock after the later pot is spent',
    );
  });

  test('a later small pot clears its own lock', () async {
    final id = createIdentity();
    final live = ShearLedger()..bindIdentity(id);
    final frame = id.address;
    final code = id.paymentCode;
    final dest = live.homeDest(frame, paymentCode: code);
    const tip = 100;
    live.noteLiveHeight(tip);
    live.settleTo(tip);
    live.restoreBodyScan(required: false, scanTo: tip);
    live.markSpendableReadForTest();
    final big = _coin(
      dest,
      nanos: 10 * kUnitsPerShe,
      height: 1,
      salt: 10,
      tag: 'bb' * 32,
    );
    live.rememberNote(big);
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    final piNanos = BigInt.from(kPiSheNanos);
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    final small = _coin(
      dest,
      nanos: 4 * kUnitsPerShe,
      height: 1,
      salt: 4,
      tag: 'aa' * 32,
    );
    live.rememberNote(small);
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    final smallTag = small['spendTag'] as String;
    _adoptTags(live, [smallTag]);
    final still = _oracle(id, dest, [big, small], [smallTag]);
    await still.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    expect(
      live.displayedSpendableNanos(frame, paymentCode: code),
      still.displayedSpendableNanos(frame, paymentCode: code),
      reason: 'spending the pot that arrived later leaves the first lock',
    );
    expect(
      live.plannerSelectableNanos(frame, paymentCode: code),
      still.plannerSelectableNanos(frame, paymentCode: code),
      reason: 'a send leaves the first lock after that later pot is spent',
    );
  });

  test('two locks clear once both of a short pot and a large pot are spent', () async {
    final id = createIdentity();
    final live = ShearLedger()..bindIdentity(id);
    final frame = id.address;
    final code = id.paymentCode;
    final dest = live.homeDest(frame, paymentCode: code);
    const tip = 100;
    live.noteLiveHeight(tip);
    live.settleTo(tip);
    live.restoreBodyScan(required: false, scanTo: tip);
    live.markSpendableReadForTest();
    final small = _coin(
      dest,
      nanos: 2 * kUnitsPerShe,
      height: 1,
      salt: 2,
      tag: 'aa' * 32,
    );
    final big = _coin(
      dest,
      nanos: 10 * kUnitsPerShe,
      height: 1,
      salt: 10,
      tag: 'bb' * 32,
    );
    live.rememberNote(small);
    live.rememberNote(big);
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    final piNanos = BigInt.from(kPiSheNanos);
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    final fresh = _coin(
      dest,
      nanos: 10 * kUnitsPerShe,
      height: 1,
      salt: 11,
      tag: 'cc' * 32,
    );
    _adoptTags(live, [small['spendTag'] as String, big['spendTag'] as String]);
    live.rememberNote(fresh);
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    final open = _oracle(
      id,
      dest,
      [small, big, fresh],
      [small['spendTag'] as String, big['spendTag'] as String],
    );
    expect(
      live.displayedSpendableNanos(frame, paymentCode: code),
      open.displayedSpendableNanos(frame, paymentCode: code),
      reason: 'both locks clear once the short pot and the large pot are spent',
    );
    expect(
      live.plannerSelectableNanos(frame, paymentCode: code),
      open.plannerSelectableNanos(frame, paymentCode: code),
      reason: 'a send can use the new pot once both locks are spent',
    );
  });

  test('a nameless dust note does not keep the next lock', () async {
    final id = createIdentity();
    final live = ShearLedger()..bindIdentity(id);
    final frame = id.address;
    final code = id.paymentCode;
    final dest = live.homeDest(frame, paymentCode: code);
    const tip = 100;
    live.noteLiveHeight(tip);
    live.settleTo(tip);
    live.restoreBodyScan(required: false, scanTo: tip);
    live.markSpendableReadForTest();
    final big = _coin(
      dest,
      nanos: 10 * kUnitsPerShe,
      height: 1,
      salt: 10,
      tag: 'bb' * 32,
    );
    live.rememberNote(big);
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    final piNanos = BigInt.from(kPiSheNanos);
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    final dust = _coin(
      dest,
      nanos: 3 * kUnitsPerShe,
      height: 1,
      salt: 3,
      tag: '',
    );
    final named = _coin(
      dest,
      nanos: 4 * kUnitsPerShe,
      height: 1,
      salt: 4,
      tag: 'aa' * 32,
    );
    live.rememberNote(dust);
    live.rememberNote(named);
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    final namedTag = named['spendTag'] as String;
    _adoptTags(live, [namedTag]);
    final still = _oracle(id, dest, [big, dust, named], [namedTag]);
    await still.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    expect(
      live.displayedSpendableNanos(frame, paymentCode: code),
      still.displayedSpendableNanos(frame, paymentCode: code),
      reason: 'spending the named pot leaves the first lock',
    );
    expect(
      live.plannerSelectableNanos(frame, paymentCode: code),
      still.plannerSelectableNanos(frame, paymentCode: code),
      reason: 'a send leaves the first lock after that named pot is spent',
    );
  });

  test('a nameless note that covers the hold is not swapped for a later pot', () async {
    final id = createIdentity();
    final live = ShearLedger()..bindIdentity(id);
    final frame = id.address;
    final code = id.paymentCode;
    final dest = live.homeDest(frame, paymentCode: code);
    const tip = 100;
    live.noteLiveHeight(tip);
    live.settleTo(tip);
    live.restoreBodyScan(required: false, scanTo: tip);
    live.markSpendableReadForTest();
    final quiet = _coin(
      dest,
      nanos: 4 * kUnitsPerShe,
      height: 1,
      salt: 4,
      tag: '',
    );
    final later = _coin(
      dest,
      nanos: 10 * kUnitsPerShe,
      height: 1,
      salt: 10,
      tag: 'bb' * 32,
    );
    live.rememberNote(quiet);
    live.rememberNote(later);
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    final piNanos = BigInt.from(kPiSheNanos);
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    final laterTag = later['spendTag'] as String;
    _adoptTags(live, [laterTag]);
    final still = _oracle(id, dest, [quiet, later], [laterTag]);
    await still.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    expect(
      live.displayedSpendableNanos(frame, paymentCode: code),
      still.displayedSpendableNanos(frame, paymentCode: code),
      reason: 'spending the later pot leaves the lock whose note has no tag',
    );
    expect(
      live.plannerSelectableNanos(frame, paymentCode: code),
      still.plannerSelectableNanos(frame, paymentCode: code),
      reason: 'a send still withholds that lock after the later pot is spent',
    );
  });

  test('a nameless gap does not clear the next lock', () async {
    final id = createIdentity();
    final live = ShearLedger()..bindIdentity(id);
    final frame = id.address;
    final code = id.paymentCode;
    final dest = live.homeDest(frame, paymentCode: code);
    const tip = 100;
    live.noteLiveHeight(tip);
    live.settleTo(tip);
    live.restoreBodyScan(required: false, scanTo: tip);
    live.markSpendableReadForTest();
    final pot = _coin(
      dest,
      nanos: 6 * kUnitsPerShe,
      height: 1,
      salt: 6,
      tag: 'bb' * 32,
    );
    live.rememberNote(pot);
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    final piNanos = BigInt.from(kPiSheNanos);
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    final gap = _coin(
      dest,
      nanos: kUnitsPerShe,
      height: 1,
      salt: 1,
      tag: '',
    );
    live.rememberNote(gap);
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    final potTag = pot['spendTag'] as String;
    _adoptTags(live, [potTag]);
    final still = _oracle(id, dest, [pot, gap], const []);
    await still.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    _adoptTags(still, [potTag]);
    expect(
      live.displayedSpendableNanos(frame, paymentCode: code),
      still.displayedSpendableNanos(frame, paymentCode: code),
      reason: 'spending the prior pot leaves the next lock',
    );
    expect(
      live.plannerSelectableNanos(frame, paymentCode: code),
      still.plannerSelectableNanos(frame, paymentCode: code),
      reason: 'a send still withholds the next lock after that pot is spent',
    );
  });

  test('a pot that covers both locks still clears them', () async {
    final id = createIdentity();
    final live = ShearLedger()..bindIdentity(id);
    final frame = id.address;
    final code = id.paymentCode;
    final dest = live.homeDest(frame, paymentCode: code);
    const tip = 100;
    live.noteLiveHeight(tip);
    live.settleTo(tip);
    live.restoreBodyScan(required: false, scanTo: tip);
    live.markSpendableReadForTest();
    final pot = _coin(
      dest,
      nanos: 10 * kUnitsPerShe,
      height: 1,
      salt: 10,
      tag: 'bb' * 32,
    );
    live.rememberNote(pot);
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    final piNanos = BigInt.from(kPiSheNanos);
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    final gap = _coin(
      dest,
      nanos: kUnitsPerShe,
      height: 1,
      salt: 1,
      tag: '',
    );
    live.rememberNote(gap);
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    final potTag = pot['spendTag'] as String;
    _adoptTags(live, [potTag]);
    final open = _oracle(id, dest, [pot, gap], [potTag]);
    expect(
      live.displayedSpendableNanos(frame, paymentCode: code),
      open.displayedSpendableNanos(frame, paymentCode: code),
      reason: 'a pot that covered both locks leaves the nameless note',
    );
    expect(
      live.plannerSelectableNanos(frame, paymentCode: code),
      open.plannerSelectableNanos(frame, paymentCode: code),
      reason: 'a send can use the nameless note once both locks are spent',
    );
  });

  test('a tagged gap does not clear the next lock', () async {
    final id = createIdentity();
    final live = ShearLedger()..bindIdentity(id);
    final frame = id.address;
    final code = id.paymentCode;
    final dest = live.homeDest(frame, paymentCode: code);
    const tip = 100;
    live.noteLiveHeight(tip);
    live.settleTo(tip);
    live.restoreBodyScan(required: false, scanTo: tip);
    live.markSpendableReadForTest();
    final pot = _coin(
      dest,
      nanos: 6 * kUnitsPerShe,
      height: 1,
      salt: 6,
      tag: 'bb' * 32,
    );
    live.rememberNote(pot);
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    final piNanos = BigInt.from(kPiSheNanos);
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    final gap = _coin(
      dest,
      nanos: kUnitsPerShe,
      height: 1,
      salt: 1,
      tag: 'cc' * 32,
    );
    live.rememberNote(gap);
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    final potTag = pot['spendTag'] as String;
    _adoptTags(live, [potTag]);
    final still = _oracle(id, dest, [pot, gap], const []);
    await still.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    _adoptTags(still, [potTag]);
    expect(
      live.displayedSpendableNanos(frame, paymentCode: code),
      still.displayedSpendableNanos(frame, paymentCode: code),
      reason: 'spending the prior pot leaves the next lock',
    );
    expect(
      live.plannerSelectableNanos(frame, paymentCode: code),
      still.plannerSelectableNanos(frame, paymentCode: code),
      reason: 'a send still withholds the next lock after that pot is spent',
    );
  });

  test('a later lock stays when another pot is still unspent', () async {
    final id = createIdentity();
    final live = ShearLedger()..bindIdentity(id);
    final frame = id.address;
    final code = id.paymentCode;
    final dest = live.homeDest(frame, paymentCode: code);
    const tip = 100;
    live.noteLiveHeight(tip);
    live.settleTo(tip);
    live.restoreBodyScan(required: false, scanTo: tip);
    live.markSpendableReadForTest();
    final first = _coin(
      dest,
      nanos: 5 * kUnitsPerShe,
      height: 1,
      salt: 5,
      tag: 'aa' * 32,
    );
    final second = _coin(
      dest,
      nanos: 6 * kUnitsPerShe,
      height: 1,
      salt: 6,
      tag: 'bb' * 32,
    );
    final gap = _coin(
      dest,
      nanos: kUnitsPerShe,
      height: 1,
      salt: 1,
      tag: '',
    );
    live.rememberNote(first);
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    final piNanos = BigInt.from(kPiSheNanos);
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    live.rememberNote(second);
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    live.rememberNote(gap);
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    _adoptTags(live, [second['spendTag'] as String]);
    final fundNote = _coin(
      dest,
      nanos: 10 * kUnitsPerShe,
      height: 1,
      salt: 9,
      tag: 'ff' * 32,
    );
    final fund = _oracle(id, dest, [fundNote, first, gap], const []);
    await fund.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    await fund.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    final still = _oracle(id, dest, [first, gap], const []);
    still.restoreSessionLockDebits(fund.exportLockDebitRows());
    expect(
      live.displayedSpendableNanos(frame, paymentCode: code),
      still.displayedSpendableNanos(frame, paymentCode: code),
      reason: 'spending the later pot leaves the lock the nameless note fed',
    );
    expect(
      live.plannerSelectableNanos(frame, paymentCode: code),
      still.plannerSelectableNanos(frame, paymentCode: code),
      reason: 'a send still withholds that lock',
    );
  });

  test('a split pot does not clear the next lock', () async {
    final id = createIdentity();
    final live = ShearLedger()..bindIdentity(id);
    final frame = id.address;
    final code = id.paymentCode;
    final dest = live.homeDest(frame, paymentCode: code);
    const tip = 100;
    live.noteLiveHeight(tip);
    live.settleTo(tip);
    live.restoreBodyScan(required: false, scanTo: tip);
    live.markSpendableReadForTest();
    final small = _coin(
      dest,
      nanos: 2 * kUnitsPerShe,
      height: 1,
      salt: 2,
      tag: 'aa' * 32,
    );
    final mid = _coin(
      dest,
      nanos: 4 * kUnitsPerShe,
      height: 1,
      salt: 4,
      tag: 'bb' * 32,
    );
    live.rememberNote(small);
    live.rememberNote(mid);
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    final piNanos = BigInt.from(kPiSheNanos);
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    final gap = _coin(
      dest,
      nanos: kUnitsPerShe,
      height: 1,
      salt: 1,
      tag: '',
    );
    live.rememberNote(gap);
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    _adoptTags(live, [small['spendTag'] as String, mid['spendTag'] as String]);
    final still = _oracle(id, dest, [small, mid, gap], const []);
    await still.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    _adoptTags(still, [small['spendTag'] as String, mid['spendTag'] as String]);
    expect(
      live.displayedSpendableNanos(frame, paymentCode: code),
      still.displayedSpendableNanos(frame, paymentCode: code),
      reason: 'spending both sides of the split leaves the next lock',
    );
    expect(
      live.plannerSelectableNanos(frame, paymentCode: code),
      still.plannerSelectableNanos(frame, paymentCode: code),
      reason: 'a send still withholds the next lock after the split is spent',
    );
  });

  test('spending one side of a split pot leaves the next lock', () async {
    final id = createIdentity();
    final live = ShearLedger()..bindIdentity(id);
    final frame = id.address;
    final code = id.paymentCode;
    final dest = live.homeDest(frame, paymentCode: code);
    const tip = 100;
    live.noteLiveHeight(tip);
    live.settleTo(tip);
    live.restoreBodyScan(required: false, scanTo: tip);
    live.markSpendableReadForTest();
    final small = _coin(
      dest,
      nanos: 2 * kUnitsPerShe,
      height: 1,
      salt: 2,
      tag: 'aa' * 32,
    );
    final mid = _coin(
      dest,
      nanos: 4 * kUnitsPerShe,
      height: 1,
      salt: 4,
      tag: 'bb' * 32,
    );
    final large = _coin(
      dest,
      nanos: 10 * kUnitsPerShe,
      height: 1,
      salt: 10,
      tag: 'dd' * 32,
    );
    live.rememberNote(small);
    live.rememberNote(mid);
    live.rememberNote(large);
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    final piNanos = BigInt.from(kPiSheNanos);
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    final gap = _coin(
      dest,
      nanos: kUnitsPerShe,
      height: 1,
      salt: 1,
      tag: '',
    );
    live.rememberNote(gap);
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    _adoptTags(live, [mid['spendTag'] as String]);
    final still = _oracle(id, dest, [small, large, gap], const []);
    await still.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    await still.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    expect(
      live.displayedSpendableNanos(frame, paymentCode: code),
      still.displayedSpendableNanos(frame, paymentCode: code),
      reason: 'spending the mid pot leaves the lock the split did not cover',
    );
    expect(
      live.plannerSelectableNanos(frame, paymentCode: code),
      still.plannerSelectableNanos(frame, paymentCode: code),
      reason: 'a send still withholds that lock',
    );
  });

  test('an untagged lock does not stick a later lock the pot covers', () async {
    final id = createIdentity();
    final live = ShearLedger()..bindIdentity(id);
    final frame = id.address;
    final code = id.paymentCode;
    final dest = live.homeDest(frame, paymentCode: code);
    const tip = 100;
    live.noteLiveHeight(tip);
    live.settleTo(tip);
    live.restoreBodyScan(required: false, scanTo: tip);
    live.markSpendableReadForTest();
    final nameless = _coin(
      dest,
      nanos: 10 * kUnitsPerShe,
      height: 1,
      salt: 10,
      tag: '',
    );
    live.rememberNote(nameless);
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    final piNanos = BigInt.from(kPiSheNanos);
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    final pot = _coin(
      dest,
      nanos: 9 * kUnitsPerShe,
      height: 1,
      salt: 9,
      tag: 'bb' * 32,
    );
    live.rememberNote(pot);
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    final dust = _coin(
      dest,
      nanos: kUnitsPerShe,
      height: 1,
      salt: 1,
      tag: '',
    );
    live.rememberNote(dust);
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    _adoptTags(live, [pot['spendTag'] as String]);
    final still = _oracle(id, dest, [nameless, dust], const []);
    await still.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    expect(
      live.displayedSpendableNanos(frame, paymentCode: code),
      still.displayedSpendableNanos(frame, paymentCode: code),
      reason: 'spending the pot clears the lock it covered',
    );
    expect(
      live.plannerSelectableNanos(frame, paymentCode: code),
      still.plannerSelectableNanos(frame, paymentCode: code),
      reason: 'a send can use what that pot covered',
    );
  });

  test('a free pot covers the next lock when the split does not', () async {
    final id = createIdentity();
    final live = ShearLedger()..bindIdentity(id);
    final frame = id.address;
    final code = id.paymentCode;
    final dest = live.homeDest(frame, paymentCode: code);
    const tip = 100;
    live.noteLiveHeight(tip);
    live.settleTo(tip);
    live.restoreBodyScan(required: false, scanTo: tip);
    live.markSpendableReadForTest();
    final small = _coin(
      dest,
      nanos: 2 * kUnitsPerShe,
      height: 1,
      salt: 2,
      tag: 'aa' * 32,
    );
    final mid = _coin(
      dest,
      nanos: 4 * kUnitsPerShe,
      height: 1,
      salt: 4,
      tag: 'bb' * 32,
    );
    final large = _coin(
      dest,
      nanos: 10 * kUnitsPerShe,
      height: 1,
      salt: 10,
      tag: 'dd' * 32,
    );
    live.rememberNote(small);
    live.rememberNote(mid);
    live.rememberNote(large);
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    final piNanos = BigInt.from(kPiSheNanos);
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    final gap = _coin(
      dest,
      nanos: kUnitsPerShe,
      height: 1,
      salt: 1,
      tag: '',
    );
    live.rememberNote(gap);
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    _adoptTags(live, [large['spendTag'] as String]);
    final still = _oracle(id, dest, [small, mid, gap], const []);
    await still.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    expect(
      live.displayedSpendableNanos(frame, paymentCode: code),
      still.displayedSpendableNanos(frame, paymentCode: code),
      reason: 'spending the free pot clears the lock it covered',
    );
    expect(
      live.plannerSelectableNanos(frame, paymentCode: code),
      still.plannerSelectableNanos(frame, paymentCode: code),
      reason: 'a send can use what that pot covered',
    );
  });

  test('a session follow keeps the debit and still clears it when the pot is spent', () async {
    final id = createIdentity();
    final live = ShearLedger()..bindIdentity(id);
    final frame = id.address;
    final code = id.paymentCode;
    final dest = live.homeDest(frame, paymentCode: code);
    const tip = 100;
    live.noteLiveHeight(tip);
    live.settleTo(tip);
    live.restoreBodyScan(required: false, scanTo: tip);
    live.markSpendableReadForTest();
    final input = _coin(
      dest,
      nanos: 5 * kUnitsPerShe,
      height: 1,
      salt: 5,
      tag: 'aa' * 32,
    );
    final free = _coin(
      dest,
      nanos: 10 * kUnitsPerShe,
      height: 1,
      salt: 10,
      tag: 'bb' * 32,
    );
    live.rememberNote(input);
    live.rememberNote(free);
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    final piNanos = BigInt.from(kPiSheNanos);
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    final openOracle = _oracle(id, dest, [input, free], const []);
    final openShown = openOracle.displayedSpendableNanos(frame, paymentCode: code);
    final openPlanned = openOracle.plannerSelectableNanos(frame, paymentCode: code);
    final debit = openShown - live.displayedSpendableNanos(frame, paymentCode: code);
    final spec = live.creditFollowSpec(
      restFrame: frame,
      paymentCode: code,
      full: false,
    );
    final worker = ShearLedger()..followWorker = true;
    worker.installCreditFollow(spec);
    final out = worker.exportCreditFollow(
      restFrame: frame,
      paymentCode: code,
      full: false,
    );
    out.remove('notes');
    out.remove('txs');
    live.installCreditFollow(out);
    expect(
      live.displayedSpendableNanos(frame, paymentCode: code),
      openShown - debit,
      reason: 'a session follow must not drop the live hold',
    );
    expect(
      live.plannerSelectableNanos(frame, paymentCode: code),
      openPlanned - debit,
      reason: 'a session follow must not drop the send hold',
    );
    _adoptTags(live, [input['spendTag'] as String]);
    final spentOracle = _oracle(id, dest, [input, free], [input['spendTag'] as String]);
    expect(
      live.displayedSpendableNanos(frame, paymentCode: code),
      spentOracle.displayedSpendableNanos(frame, paymentCode: code),
      reason: 'spent peeled tag still clears after a session follow',
    );
    expect(
      live.plannerSelectableNanos(frame, paymentCode: code),
      spentOracle.plannerSelectableNanos(frame, paymentCode: code),
      reason: 'a send clears after a session follow',
    );
  });

  test('a thin balance follow keeps a cleared lock debit', () async {
    final id = createIdentity();
    final live = ShearLedger()..bindIdentity(id);
    final frame = id.address;
    final code = id.paymentCode;
    final dest = live.homeDest(frame, paymentCode: code);
    const tip = 100;
    live.noteLiveHeight(tip);
    live.settleTo(tip);
    live.restoreBodyScan(required: false, scanTo: tip);
    live.markSpendableReadForTest();
    final input = _coin(
      dest,
      nanos: 5 * kUnitsPerShe,
      height: 1,
      salt: 5,
      tag: 'aa' * 32,
    );
    final free = _coin(
      dest,
      nanos: 10 * kUnitsPerShe,
      height: 1,
      salt: 10,
      tag: 'bb' * 32,
    );
    live.rememberNote(input);
    live.rememberNote(free);
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    final piNanos = BigInt.from(kPiSheNanos);
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    final spentOracle = _oracle(id, dest, [input, free], [input['spendTag'] as String]);
    _adoptTags(live, [input['spendTag'] as String]);
    final spentShown = spentOracle.displayedSpendableNanos(frame, paymentCode: code);
    final spentPlanned = spentOracle.plannerSelectableNanos(frame, paymentCode: code);
    expect(
      live.displayedSpendableNanos(frame, paymentCode: code),
      spentShown,
      reason: 'the peeled pot clears before the balance follow',
    );
    final spec = live.creditFollowSpec(
      restFrame: frame,
      paymentCode: code,
      full: false,
    );
    final worker = ShearLedger()..followWorker = true;
    worker.installCreditFollow(spec);
    final out = worker.exportCreditFollow(
      restFrame: frame,
      paymentCode: code,
      full: false,
    );
    out.remove('notes');
    out.remove('txs');
    live.installCreditFollow(out);
    expect(
      live.displayedSpendableNanos(frame, paymentCode: code),
      spentShown,
      reason: 'a thin balance follow must not put a cleared debit back',
    );
    expect(
      live.plannerSelectableNanos(frame, paymentCode: code),
      spentPlanned,
      reason: 'a send must stay clear after a thin balance follow',
    );
  });

  test('login restore keeps an unspent lock debit', () async {
    final id = createIdentity();
    final live = ShearLedger()..bindIdentity(id);
    final frame = id.address;
    final code = id.paymentCode;
    final dest = live.homeDest(frame, paymentCode: code);
    const tip = 100;
    live.noteLiveHeight(tip);
    live.settleTo(tip);
    live.restoreBodyScan(required: false, scanTo: tip);
    live.markSpendableReadForTest();
    final input = _coin(
      dest,
      nanos: 5 * kUnitsPerShe,
      height: 1,
      salt: 5,
      tag: 'aa' * 32,
    );
    final free = _coin(
      dest,
      nanos: 10 * kUnitsPerShe,
      height: 1,
      salt: 10,
      tag: 'bb' * 32,
    );
    live.rememberNote(input);
    live.rememberNote(free);
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    final piNanos = BigInt.from(kPiSheNanos);
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    final openOracle = _oracle(id, dest, [input, free], const []);
    final openShown = openOracle.displayedSpendableNanos(frame, paymentCode: code);
    final openPlanned = openOracle.plannerSelectableNanos(frame, paymentCode: code);
    final debit = openShown - live.displayedSpendableNanos(frame, paymentCode: code);
    final next = ShearLedger()..bindIdentity(id);
    next.noteLiveHeight(tip);
    next.settleTo(tip);
    next.restoreBodyScan(required: false, scanTo: tip);
    next.markSpendableReadForTest();
    next.restoreSessionNotes(
      live.exportNotesForSession(),
      covered: tip,
      paymentCode: code,
    );
    next.restoreSessionLockDebits(live.exportLockDebitRows());
    expect(
      next.displayedSpendableNanos(frame, paymentCode: code),
      openShown - debit,
      reason: 'login keeps the debit while the inputs are unspent',
    );
    expect(
      next.plannerSelectableNanos(frame, paymentCode: code),
      openPlanned - debit,
      reason: 'login keeps the send debit while the inputs are unspent',
    );
  });

  test('a stale session file keeps a later lock on Spendable', () async {
    final id = createIdentity();
    final live = ShearLedger()..bindIdentity(id);
    final frame = id.address;
    final code = id.paymentCode;
    final dest = live.homeDest(frame, paymentCode: code);
    const tip = 100;
    live.noteLiveHeight(tip);
    live.settleTo(tip);
    live.restoreBodyScan(required: false, scanTo: tip);
    live.markSpendableReadForTest();
    final small = _coin(
      dest,
      nanos: 4 * kUnitsPerShe,
      height: 1,
      salt: 4,
      tag: 'aa' * 32,
    );
    final free = _coin(
      dest,
      nanos: 10 * kUnitsPerShe,
      height: 1,
      salt: 10,
      tag: 'bb' * 32,
    );
    live.rememberNote(small);
    live.rememberNote(free);
    live.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    final piNanos = BigInt.from(kPiSheNanos);
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    final dir = Directory.systemTemp.createTempSync('r105-stale-session-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final session = ShearSession(store: File('${dir.path}/session.json'));
    await session.loadOrCreate();
    session.identity = id;
    await session.setPassword('test-pass-1');
    session.rememberedNotes = live.exportNotesForSession();
    session.rememberedLockDebitRows = live.exportLockDebitRows();
    await session.persistDurable();
    await live.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    final two = _oracle(id, dest, [small, free], const []);
    await two.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    await two.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    final spec = live.creditFollowSpec(
      restFrame: frame,
      paymentCode: code,
      full: false,
    )
      ..['sessionPath'] = session.store.path
      ..['sessionPassword'] = 'test-pass-1';
    final book = await bookFromSessionForTest(spec);
    final worker = ShearLedger()..followWorker = true;
    worker.installCreditFollow(book);
    final out = worker.exportCreditFollow(
      restFrame: frame,
      paymentCode: code,
      full: false,
    );
    live.installCreditFollow(out);
    expect(
      live.displayedSpendableNanos(frame, paymentCode: code),
      two.displayedSpendableNanos(frame, paymentCode: code),
      reason: 'a session file from the first lock must not drop the second',
    );
    expect(
      live.plannerSelectableNanos(frame, paymentCode: code),
      two.plannerSelectableNanos(frame, paymentCode: code),
      reason: 'a send must still withhold the second lock',
    );
    _adoptTags(live, [small['spendTag'] as String]);
    final still = _oracle(id, dest, [small, free], [small['spendTag'] as String]);
    await still.send(
      from: dest,
      to: dest,
      nanos: piNanos,
      kind: 'lock',
      local: true,
      restFrame: frame,
      paymentCode: code,
    );
    expect(
      live.displayedSpendableNanos(frame, paymentCode: code),
      still.displayedSpendableNanos(frame, paymentCode: code),
      reason: 'spending the first pot leaves the later lock',
    );
    expect(
      live.plannerSelectableNanos(frame, paymentCode: code),
      still.plannerSelectableNanos(frame, paymentCode: code),
      reason: 'a send leaves the later lock after the first pot is spent',
    );
  });
}

Map<String, dynamic> _coin(
  String dest, {
  required int nanos,
  required int height,
  required int salt,
  required String tag,
}) {
  return {
    'address': dest,
    'dest': dest,
    'kind': 'pot',
    'commit': Uint8List.fromList(List<int>.filled(32, salt)),
    'noteCommit': Uint8List.fromList(List<int>.filled(32, salt + 1)),
    'r': Uint8List.fromList(List<int>.filled(32, salt + 2)),
    'nanos': nanos,
    'height': height,
    'verified': true,
    'spent': false,
    'spendTag': tag,
  };
}

void _openTip(ShearLedger ledger, int timestampMs) {
  final header = Uint8List(128);
  header[0] = 1;
  var ts = timestampMs;
  for (var i = 0; i < 8; i++) {
    header[100 + i] = ts & 0xff;
    ts >>= 8;
  }
  ledger.applyTipHeader(header, sealedHeight: 100);
}

/// Same notes and a fresh lock debit, after [tags] are already spent.
Future<ShearLedger> _debitOracle(
  ShearIdentity id,
  String dest,
  List<Map<String, dynamic>> notes,
  List<String> tags,
  int timestampMs,
) async {
  final ledger = _oracle(id, dest, notes, tags);
  _openTip(ledger, timestampMs);
  final piNanos = BigInt.from(kPiSheNanos);
  await ledger.send(
    from: dest,
    to: dest,
    nanos: piNanos,
    kind: 'lock',
    local: true,
    restFrame: id.address,
    paymentCode: id.paymentCode,
  );
  return ledger;
}

void _adoptTags(ShearLedger ledger, List<String> tags) {
  ledger.installCreditFollow(<String, dynamic>{
    'spentTags': tags,
    'spentTagsFresh': true,
  });
}

ShearLedger _oracle(
  ShearIdentity id,
  String dest,
  List<Map<String, dynamic>> notes,
  List<String> tags,
) {
  final ledger = ShearLedger()..bindIdentity(id);
  ledger.noteLiveHeight(100);
  ledger.settleTo(100);
  ledger.restoreBodyScan(required: false, scanTo: 100);
  ledger.markSpendableReadForTest();
  for (final note in notes) {
    ledger.rememberNote(Map<String, dynamic>.from(note));
  }
  ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
  if (tags.isNotEmpty) _adoptTags(ledger, tags);
  return ledger;
}

ShearLedger _reload(ShearIdentity id, Map<String, dynamic> spec, int tip) {
  final ledger = ShearLedger()..bindIdentity(id);
  ledger.installCreditFollow(spec);
  ledger.noteLiveHeight(tip);
  ledger.settleTo(tip);
  ledger.restoreBodyScan(required: false, scanTo: tip);
  ledger.markSpendableReadForTest();
  return ledger;
}
