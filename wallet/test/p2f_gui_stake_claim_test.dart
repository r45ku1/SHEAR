// P2-F (FUX r9, combined-1120 round 11): a GUI wallet offers the Reserve
// stake claim the chain lets it make. The claim is due when the planner the
// CLI `reserve claim` posts from (vaultClaimPlan) names a period: a mined pi
// lock whose period has started, sealed past the wallet's slot. No node or
// pool answer carries a 'claimable' figure (/api/vault/reserve sends accrued,
// projected, staked, idle and the rates), so a gate on that figure never
// opened and a GUI-only owner lost every period's claim to the window.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/shear_ctf.dart' show vaultDest;
import 'package:shear_wallet/shear_eip712.dart';
import 'package:shear_wallet/shear_fs1.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_reserve.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_vault_reward.dart' show consensusUnlockPeriod, vaultLockBlindBytes, vaultLockLeafBytes, vaultLockOwnerBytes;

import 'support/scanned_book.dart';
import 'support/sealed_book.dart';

String _hex(List<int> b) => b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();

Future<void> _until(WidgetTester tester, bool Function() ok, String why, {int tries = 160}) async {
  for (var i = 0; i < tries && !ok(); i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump();
  }
  expect(ok(), isTrue, reason: why);
}

/// One mined pi lock (the claim_mark shape: the real leaf, mined at 38), the
/// chain sealed at [tip], the Reserve figures as a node read gives them (no
/// 'claimable' key), the wallet open on the Vortex tab. [consent]: the user
/// already chose the public node and answered its warning; without it the
/// choice is made but no consent is remembered. [epochOver]: the node reads
/// the epoch as over.
Future<
    ({
      SealedNotePool pool,
      ShearLedger ledger,
      ShearReserve reserve,
      VaultClaimPlan? plan,
      bool epochOverBefore,
    })> _openReserve(
  WidgetTester tester, {
  bool consent = true,
  bool epochOver = false,
  int tip = kVaultPeriodBlocks + 40,
  int bodyScanTo = 0,
}) async {
  tester.view.physicalSize = const Size(900, 2600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final dir = Directory.systemTemp.createTempSync('p2f-gui-claim-');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  final session = ShearSession(store: File('${dir.path}/session.json'));
  await tester.runAsync(() async {
    await session.loadOrCreate();
    await session.setPassword('test-pass-1');
    if (consent) {
      // The user already chose the public node and answered its warning.
      session.answerPublicNode();
    } else {
      // The public node is chosen and its warning seen; no consent is remembered.
      session.publicNodeChoiceMade = true;
      session.remoteWarningAck = true;
      session.publicNodeConsent = false;
    }
    await session.persist();
  });
  final id = session.identity!;
  final seed = hexToBytes(id.seedHex);
  final pool = SealedNotePool();
  final ledger = ShearLedger(pool: pool)..bindIdentity(id);
  pool.follow = ledger;
  ledger.spendSeed = seed;
  // Period 1 started at 240; the default tip is 40 blocks past it.
  final owner = vaultLockOwnerBytes(seed, 0);
  final blind = vaultLockBlindBytes(seed, 0, kPiSheNanos, kReserveEpochMs);
  final unlock = consensusUnlockPeriod(0);
  final leaf = vaultLockLeafBytes(kPiSheNanos, owner, blind, unlock);
  ledger.rememberNodeChain(bodies: [
    {'height': 38, 'txs': [{'kind': 'lock', 'vaultLockNote': _hex(leaf)}]},
  ]);
  ledger.rememberNote(<String, dynamic>{
    'kind': 'lock',
    'note': leaf,
    'scalar': owner,
    'blind': blind,
    'commit': Uint8List.fromList(List<int>.generate(32, (i) => 150 - i)),
    'height': 38,
    'unlock': unlock,
    'amount': kPiSheNanos,
    'epochs': <int>[0],
  });
  ledger.noteLiveHeight(tip);
  ledger.settleTo(tip);
  if (bodyScanTo > 0) ledger.restoreBodyScan(required: false, scanTo: bodyScanTo);
  final dest = vaultDest(id.address, viewKey: id.viewKey)!;
  final plan = vaultClaimPlan(ledger, seed: seed, dest: dest);

  final now = DateTime.now().millisecondsSinceEpoch;
  final reserve = ShearReserve();
  reserve.applyRemotePortal(dest, {
    'chainEpoch': 1,
    'chainEpochStartMs': epochOver ? now - kReserveEpochMs - 60000 : now - 60000,
    'accrued': 0,
    'projected': 0,
    'staked': 0,
    'idle': 0,
    'elapsedMs': 60000,
  });
  ownPortalFigures(reserve, ledger, dest);
  final overBefore = reserve.epochIsOver(now);

  await tester.pumpWidget(ShearWalletApp(
    session: session,
    ledger: ledger,
    reserve: reserve,
    startUnlocked: true,
    skipPoolSync: false,
  ));
  await tester.pump();
  await _until(tester, () => find.byType(NavigationBar).evaluate().isNotEmpty, 'no wallet');
  await tester.tap(find.text('Vortex'));
  await tester.pump();
  await tester.pump();
  return (
    pool: pool,
    ledger: ledger,
    reserve: reserve,
    plan: plan,
    epochOverBefore: overBefore,
  );
}

Future<void> _close(WidgetTester tester, ShearLedger ledger) async {
  ledger.pool?.close();
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 9));
}

void main() {
  testWidgets('P2-F: a due stake claim is offered in the GUI from the chain plan, and posts a reward claim to the node', (tester) async {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'the FS-1 prover must load');
    final w = await _openReserve(tester);
    final pool = w.pool;
    final ledger = w.ledger;
    final plan = w.plan;
    expect(plan, isNotNull, reason: 'control: the chain plan names a due claim');
    expect(plan!.period, 1);
    expect(ledger.sealedHeight, greaterThanOrEqualTo(plan.slot), reason: 'control: sealed past the slot');
    expect(w.epochOverBefore, isFalse, reason: 'control: the epoch is open, so this is a claim, never a withdraw');

    final claim = find.byKey(const Key('reserve-claim'));
    expect(claim, findsOneWidget, reason: 'the due stake claim is offered');
    // Y5 layout (owner card 24 Nov): the claim has its own control whenever
    // one is due; with the epoch open Withdraw stays as before (not offered).
    expect(find.byKey(const Key('reserve-withdraw')), findsNothing, reason: 'epoch open: no Withdraw, as before');
    await tester.ensureVisible(claim);
    expect(find.byKey(const Key('reserve-claim-fee')), findsOneWidget, reason: 'the claim fee is named beside it');
    // W3 texts (owner card): the view names a stake claim, never withdrawable
    // money, and shows no amount before the chain pays it.
    expect(find.text('Stake claim  period 1 due'), findsOneWidget, reason: 'the card line names the due claim');
    expect(find.textContaining('withdrawable'), findsNothing, reason: 'no money is called withdrawable');
    expect(find.textContaining('Previous-epoch rewards'), findsNothing);
    expect((tester.widget<FilledButton>(claim).child as Text).data, 'Post stake claim');
    expect(find.text('Stake claim: post the claim for the period that is due, to your balance. A network levy applies.'), findsOneWidget);
    expect(find.text('Withdraw: move your funds back to your balance. A network levy applies.'), findsNothing,
        reason: 'the control is a claim, not a withdraw');
    await _until(tester, () => tester.widget<FilledButton>(claim).onPressed != null, 'the claim control is not ready');
    await tester.tap(claim);
    await tester.pump();
    expect(find.text('Sign stake claim'), findsOneWidget, reason: 'the dialog names a claim');
    expect(find.text('Sign Reserve withdraw'), findsNothing);
    expect(
      find.text('Post the stake claim for the period that is due, to your balance.\nYour locked stake stays locked.\nPosts a claim transaction. Not full custody.'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('reserve-withdraw-sign-accept')));
    await tester.pump();
    final consent = find.byKey(const Key('reserve-unprivate-accept'));
    if (consent.evaluate().isNotEmpty) {
      await tester.tap(consent);
      await tester.pump();
    }
    final snack = find.descendant(of: find.byType(SnackBar), matching: find.bySubtype<Text>());
    await _until(tester, () => snack.evaluate().isNotEmpty, 'no claim snack bar', tries: 1200);
    final shown = tester.widgetList<Text>(snack).map((t) => t.data ?? '').join(' | ');
    // ignore: avoid_print
    print('P2F snack=$shown posts=${pool.posts.map((p) => p['kind']).toList()}');
    expect(pool.posts, hasLength(1), reason: 'one post went to the node: $shown');
    expect(shown, startsWith('Stake claim submitted — tx '), reason: 'the snack names a stake claim');
    expect(pool.posts.single['kind'], 'reward-claim', reason: 'the post is the stake claim, never a withdraw');
    expect(pool.posts.single['earnEpoch'], plan.period, reason: 'the claim is for the planned period');
    expect(
      ledger.notes.where((n) => '${n['kind']}' == 'reward-claim' && n['claimPeriod'] == plan.period),
      hasLength(1),
      reason: 'the claimed reward is remembered as this wallet\'s note',
    );
    await _close(tester, ledger);
  }, timeout: const Timeout(Duration(minutes: 8)));

  // Y3 (PA10-P3-1): with no remembered consent the claim asks before it
  // posts; Cancel posts nothing and keeps no claim note.
  testWidgets('Y3: a due stake claim with no remembered consent asks first, and Cancel posts nothing', (tester) async {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'the FS-1 prover must load');
    final w = await _openReserve(tester, consent: false);
    expect(w.plan?.period, 1, reason: 'control: a claim is due');
    final claim = find.byKey(const Key('reserve-claim'));
    await tester.ensureVisible(claim);
    expect((tester.widget<FilledButton>(claim).child as Text).data, 'Post stake claim');
    await _until(tester, () => tester.widget<FilledButton>(claim).onPressed != null, 'the claim control is not ready');
    await tester.tap(claim);
    await tester.pump();
    await tester.tap(find.byKey(const Key('reserve-withdraw-sign-accept')));
    await tester.pump();
    expect(find.byKey(const Key('reserve-unprivate-confirm')), findsOneWidget, reason: 'the public-node consent is asked');
    await tester.tap(find.byKey(const Key('reserve-unprivate-cancel')));
    await tester.pump();
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }
    expect(find.byKey(const Key('reserve-unprivate-confirm')), findsNothing);
    expect(w.pool.posts, isEmpty, reason: 'Cancel: nothing reached the public node');
    expect(w.ledger.notes.where((n) => '${n['kind']}' == 'reward-claim'), isEmpty, reason: 'Cancel: no claim note');
    await _close(tester, w.ledger);
  }, timeout: const Timeout(Duration(minutes: 8)));

  // Y5 (FUX P3-1, WH C2): when the epoch reads over and a claim is due, the
  // claim is offered as a claim (the chain still admits it after the epoch
  // and after a withdraw); Withdraw stays beside it.
  testWidgets('Y5: a due claim is offered as a claim when the epoch reads over, and posts a reward claim', (tester) async {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'the FS-1 prover must load');
    final w = await _openReserve(tester, epochOver: true);
    expect(w.plan?.period, 1, reason: 'control: a claim is due');
    expect(w.epochOverBefore, isTrue, reason: 'control: the node reads the epoch as over');
    final claim = find.byKey(const Key('reserve-claim'));
    expect(claim, findsOneWidget, reason: 'the due claim is offered while the epoch reads over');
    await tester.ensureVisible(claim);
    expect((tester.widget<FilledButton>(claim).child as Text).data, 'Post stake claim');
    expect(find.byKey(const Key('reserve-claim-fee')), findsOneWidget);
    final withdraw = find.byKey(const Key('reserve-withdraw'));
    expect(withdraw, findsOneWidget, reason: 'Withdraw stays');
    expect((tester.widget<FilledButton>(withdraw).child as Text).data, 'Withdraw');
    // Y5 layout (owner card 24 Nov): the claim comes first, above Withdraw.
    expect(tester.getTopLeft(claim).dy, lessThan(tester.getTopLeft(withdraw).dy), reason: 'Post stake claim sits above Withdraw');
    expect(tester.getTopLeft(find.byKey(const Key('reserve-claim-copy'))).dy, lessThan(tester.getTopLeft(find.byKey(const Key('reserve-withdraw-copy'))).dy),
        reason: 'the claim line sits above the withdraw line');
    await _until(tester, () => tester.widget<FilledButton>(claim).onPressed != null, 'the claim control is not ready');
    await tester.tap(claim);
    await tester.pump();
    expect(find.text('Sign stake claim'), findsOneWidget, reason: 'the dialog names a claim');
    expect(find.text('Sign Reserve withdraw'), findsNothing);
    await tester.tap(find.byKey(const Key('reserve-withdraw-sign-accept')));
    await tester.pump();
    final snack = find.descendant(of: find.byType(SnackBar), matching: find.bySubtype<Text>());
    await _until(tester, () => snack.evaluate().isNotEmpty, 'no claim snack bar', tries: 1200);
    final shown = tester.widgetList<Text>(snack).map((t) => t.data ?? '').join(' | ');
    expect(w.pool.posts, hasLength(1), reason: 'one post went to the node: $shown');
    expect(w.pool.posts.single['kind'], 'reward-claim', reason: 'the post is the stake claim, never a withdraw');
    expect(w.pool.posts.single['earnEpoch'], w.plan!.period);
    expect(shown, startsWith('Stake claim submitted — tx '), reason: shown);
    await _close(tester, w.ledger);
  }, timeout: const Timeout(Duration(minutes: 8)));

  // Y6 (FUX P3-2): the "only when due" side of the gate. Sealed below the
  // period-1 start nothing can be due: the line says so and no claim control
  // or claim fee is shown.
  testWidgets('Y6: no stake claim control while no period is due', (tester) async {
    final w = await _openReserve(tester, tip: kVaultPeriodBlocks - 40);
    expect(w.plan, isNull, reason: 'control: period 1 has not started');
    expect(w.epochOverBefore, isFalse);
    await tester.pump();
    expect(find.text('Stake claim  none due'), findsOneWidget);
    expect(find.byKey(const Key('reserve-claim-fee')), findsNothing, reason: 'no claim fee line');
    expect(find.byKey(const Key('reserve-claim')), findsNothing);
    expect(find.widgetWithText(FilledButton, 'Post stake claim'), findsNothing, reason: 'no stake claim control');
    expect(find.text('Stake claim: post the claim for the period that is due, to your balance. A network levy applies.'), findsNothing);
    await _close(tester, w.ledger);
  }, timeout: const Timeout(Duration(minutes: 8)));

  // Y8 texts (owner card 24 Nov): while the body scan is behind the period
  // start the wallet cannot know whether a claim is due, and says so.
  testWidgets('Y8 texts: the claim line says Waiting for sync. while the chain is unread', (tester) async {
    final w = await _openReserve(tester, bodyScanTo: kVaultPeriodBlocks - 1);
    expect(w.plan, isNull, reason: 'control: the frozen set is not read');
    await tester.pump();
    expect(find.text('Stake claim  Waiting for sync.'), findsOneWidget);
    expect(find.text('Stake claim  none due'), findsNothing, reason: 'unread is not none due');
    expect(find.byKey(const Key('reserve-claim')), findsNothing);
    await _close(tester, w.ledger);
  }, timeout: const Timeout(Duration(minutes: 8)));

  // Y9 texts (owner card 24 Nov): since T1 nothing is paid at epoch end;
  // each period's locked return is claimed with its stake claim (PE-72, words
  // per the 21 Nov ruling). The line names that and not how the rate is set.
  testWidgets('Y9 texts: the locked return line says it is claimed per period with a stake claim', (tester) async {
    final w = await _openReserve(tester);
    expect(w.reserve.epochKnown, isTrue, reason: 'control: the epoch is read');
    await tester.pump();
    final line = find.textContaining('Locked return this epoch  ');
    expect(line, findsOneWidget);
    final text = tester.widget<Text>(line).data!;
    expect(text, matches(RegExp(r'^Locked return this epoch  [0-9.]+ SHE  ·  claimed per period with a stake claim; the first part-period with the withdraw$')), reason: text);
    expect(text.toLowerCase(), isNot(contains('reward')), reason: text);
    expect(text, isNot(contains('issuance')), reason: text);
    expect(text, isNot(contains('epoch end')), reason: text);
    expect(text.toLowerCase(), isNot(contains('rate')), reason: text);
    await _close(tester, w.ledger);
  }, timeout: const Timeout(Duration(minutes: 8)));

  // W3 texts (owner card): a withdraw pays the principal only (r9 T1,
  // crypto/reserve_vault.js withdrawPaysInterest), so its dialog does not
  // promise a reward; the stake claim posts on its own.
  test('W3 texts: the withdraw dialog returns the principal and promises no reward', () {
    final copy = reserveWithdrawDialogCopy();
    expect(copy, 'Return the locked principal for this $kReserveEpochDays-day epoch to Continuum.\n'
        'This settles the finished epoch. Stake claims post on their own.\n'
        'Posts a withdraw transaction. Not full custody.');
    expect(copy.toLowerCase(), isNot(contains('reward')));
  });
}
