// A vote is a spend (its fee). While the coins are read again from the chain
// no spend is planned, and the tap is told why: the line shown under
// Spendable during the re-read, in a SnackBar, at both places the vote stops.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/shear_ctf.dart' show vaultDest;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_reserve.dart';
import 'package:shear_wallet/shear_session.dart';

import 'support/scanned_book.dart';
import 'support/sealed_book.dart';
import 'support/spend_chain.dart';

typedef _Shell = ({ShearSession session, ShearLedger ledger, ShearIdentity id, ShearReserve reserve, String portal});

/// A wallet with one real 1 SHE note at spend depth and a pi stake in its
/// portal, on the Vortex tab with a vote choice ticked.
Future<_Shell> _stakedShell(WidgetTester tester) async {
  tester.view.physicalSize = const Size(900, 2600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final dir = Directory.systemTemp.createTempSync('shear-vote-reread-');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  final session = ShearSession(store: File('${dir.path}/session.json'));
  final ledger = ShearLedger();
  bindTestSpendChain(ledger);
  late ShearIdentity id;
  await tester.runAsync(() async {
    await session.loadOrCreate();
    await session.setPassword('test-pass-1');
    id = session.identity!;
    ledger.spendSeed = seedOf(id);
    ledger.bindIdentity(id);
    final dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    ledger.rememberNote(sealedNoteOn(dest, seedOf(id), kUnitsPerShe, height: 1));
    ledger.noteLiveHeight(16);
    ledger.settleTo(16);
    ledger.scanToTip();
    ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
  });
  final portal = vaultDest(id.address, viewKey: id.viewKey)!;
  final reserve = ShearReserve()
    ..applyRemotePortal(portal, {
      'staked': kPiSheNanos,
      'idle': 0,
      'epochStartMs': DateTime.now().millisecondsSinceEpoch,
      'currentEpoch': 1,
    });
  await tester.pumpWidget(ShearWalletApp(
    session: session,
    ledger: ledger,
    reserve: reserve,
    startUnlocked: true,
    skipPoolSync: true,
  ));
  await tester.pump();
  await tester.pump();
  await tester.tap(find.text('Vortex'));
  await tester.pump();
  await tester.pump();
  expect(reserveVoteGate(ledger, reserve, portal), isNull, reason: 'the stake can vote');
  await tester.ensureVisible(find.byKey(Key('reserve-vote-$kVoteIncrease')));
  await tester.tap(find.byKey(Key('reserve-vote-$kVoteIncrease')));
  await tester.pump();
  await tester.ensureVisible(find.byKey(const Key('reserve-vote-submit')));
  expect(tester.widget<FilledButton>(find.byKey(const Key('reserve-vote-submit'))).onPressed, isNotNull);
  return (session: session, ledger: ledger, id: id, reserve: reserve, portal: portal);
}

String _commitHex(Object? c) {
  if (c is String) return c.toLowerCase();
  return [for (final x in c as List) (x as int).toRadixString(16).padLeft(2, '0')].join();
}

Future<void> _repaint(WidgetTester tester) async {
  tester.element(find.byType(ShearWalletApp)).markNeedsBuild();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Finder _rereadSnack() => find.descendant(of: find.byType(SnackBar), matching: find.text(kChainRereadLine));

String _snacks(WidgetTester tester) => tester.widgetList<SnackBar>(find.byType(SnackBar)).map((s) {
      final c = s.content;
      return c is Text ? (c.data ?? '') : c.toString();
    }).join(' | ');

Future<void> _dropShell(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 1)));
  await tester.pump(const Duration(seconds: 12));
}

void main() {
  testWidgets('Cast vote during a chain re-read says why nothing happened', (tester) async {
    final shell = await _stakedShell(tester);
    shell.ledger.dropChainFiguresForReread();
    expect(shell.ledger.chainRereadActive, isTrue, reason: 'the re-read is running');
    await tester.tap(find.byKey(const Key('reserve-vote-submit')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('reserve-vote-confirm')), findsNothing, reason: 'no vote is planned during the re-read');
    expect(_rereadSnack(), findsOneWidget, reason: 'the tap is answered with the re-read line: ${_snacks(tester)}');
    await _dropShell(tester);
  });

  testWidgets('a chain re-read that starts while the vote is being sealed says why the vote stopped', (tester) async {
    final shell = await _stakedShell(tester);
    expect(shell.ledger.chainRereadActive, isFalse);
    await tester.tap(find.byKey(const Key('reserve-vote-submit')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const Key('reserve-vote-confirm')), findsOneWidget, reason: _snacks(tester));
    // The re-read starts while the seal dialog is open.
    shell.ledger.dropChainFiguresForReread();
    expect(shell.ledger.chainRereadActive, isTrue, reason: 'the re-read is running');
    await tester.enterText(find.byKey(const Key('reserve-vote-confirm-field')), 'CONFIRM');
    await tester.pump();
    await tester.tap(find.byKey(const Key('reserve-vote-confirm-accept')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('reserve-vote-sign')), findsNothing, reason: 'no vote is signed during the re-read');
    expect(_rereadSnack(), findsOneWidget, reason: 'the seal is answered with the re-read line: ${_snacks(tester)}');
    await _dropShell(tester);
  });

  // Round 13 (CA-R13-6, C-519): while the book is read again from the chain
  // it is partial, so the Vortex Flow line names no figure: never a 0 the
  // chain did not give. It shows the syncing state, as Spendable does.
  testWidgets('the Vortex Flow line names no figure while the coins are read again', (tester) async {
    final shell = await _stakedShell(tester);
    String flow() => tester.widget<Text>(find.byKey(const Key('vortex-flow-continuum'))).data ?? '';
    expect(shell.ledger.spendableFigureReady(shell.id.address, paymentCode: shell.id.paymentCode), isTrue);
    expect(shell.ledger.continuumFlowNanos(shell.id.address, paymentCode: shell.id.paymentCode), kUnitsPerShe,
        reason: 'the read book names its Flow figure');
    // Owner card 30 Nov: the three Vortex sums lines show SHE text like every
    // other figure, never a raw unit count.
    expect(flow(), 'Flow continuum 1 SHE');
    String line(String key) => tester.widget<Text>(find.byKey(Key(key))).data ?? '';
    expect(line('vortex-your-portal'), 'portal ${sheText(BigInt.from(kPiSheNanos))} SHE');
    expect(line('vortex-overall-program'), 'program ${sheText(BigInt.from(shell.reserve.totalLockedNanos))} SHE');
    shell.ledger.dropChainFiguresForReread();
    expect(shell.ledger.chainRereadActive, isTrue, reason: 'the re-read is running');
    // The shell repaints, as the re-read's own setState makes it.
    tester.element(find.byType(ShearWalletApp)).markNeedsBuild();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(flow(), 'Flow continuum $kSpendableSyncing', reason: 'the Flow line paints a figure the chain did not give');
    expect(shell.ledger.continuumFlowNanos(shell.id.address, paymentCode: shell.id.paymentCode), isNull,
        reason: 'a partial book names a Flow figure');
    await _dropShell(tester);
  });

  // Round 15 (VS15-1 = CA-R15-1, C-552): the Reserve pane asks the ballot's
  // one lock check. A vote the chain proved dead is dropped there, with no
  // vault read at all (an own node has no pool vault route; this shell has
  // no pool, so the read that ran ownPortalFigures never runs): the pane
  // shows no vote and offers the Cast button again.
  testWidgets('a vote the chain proved dead leaves the pane with no vote and a Cast button, with no vault read',
      (tester) async {
    final shell = await _stakedShell(tester);
    final reserve = shell.reserve;
    // A live vote: its fee note is not back on the book. The pane shows it.
    noteOwnPostedVote(reserve, shell.portal, kVoteIncrease, ['ff' * 32]);
    await _repaint(tester);
    expect(find.byKey(const Key('reserve-your-vote')), findsOneWidget, reason: 'a live vote is shown');
    expect(find.byKey(const Key('reserve-vote-submit')), findsNothing, reason: 'a live vote offers no second one');
    // A dead vote: its fee note is back on the book, a coin the note law
    // lets a send use, with no hold (what the chain's proof leaves).
    final fee = shell.ledger.notes.single;
    expect(fee['postKey'], isNull);
    expect(shell.ledger.usableNote(fee), isTrue, reason: 'the fee note is back');
    noteOwnPostedVote(reserve, shell.portal, kVoteIncrease, [_commitHex(fee['commit'])]);
    await _repaint(tester);
    expect(find.byKey(const Key('reserve-your-vote')), findsNothing,
        reason: 'the pane shows a vote the chain proved dead');
    expect(find.byKey(const Key('reserve-vote-submit')), findsOneWidget,
        reason: 'the pane offers no Cast button after the chain proved the vote dead');
    expect(reserve.portal(shell.portal).vote, isNull, reason: 'the dead vote record stays');
    // The pane and the tap go through the one check, never a copy of it.
    final gui = File('lib/main.dart').readAsStringSync();
    expect(gui.contains('final voted = ownVoteLocks(reserve, ledger, dest);'), isTrue,
        reason: 'the pane has its own lock check');
    expect(RegExp(r'voteEpoch == reserve\.currentEpoch').hasMatch(gui), isFalse,
        reason: 'main.dart keeps a copy of the lock check');
    await _dropShell(tester);
  });

  // Round 15 (VS15-2): last epoch's vote does not lock this epoch.
  test('a vote of the epoch before does not lock a vote in this one', () {
    final reserve = ShearReserve()..currentEpoch = 1;
    final ledger = ShearLedger();
    const dest = 'dest-epoch';
    // The fee note is not on this book, so the vote is not dropped as dead.
    noteOwnPostedVote(reserve, dest, kVoteIncrease, ['ee' * 32]);
    expect(ownVoteLocks(reserve, ledger, dest), isTrue, reason: 'this epoch\'s vote locks');
    reserve.currentEpoch = 2;
    expect(ownVoteLocks(reserve, ledger, dest), isFalse, reason: 'last epoch\'s vote locked the new epoch');
  });

  // Round 15b: the pane asks the check before a Reserve dest exists. No dest
  // is no vote, and the book gets no portal for it.
  test('no dest is no vote and adds no portal', () {
    final reserve = ShearReserve();
    expect(ownVoteLocks(reserve, ShearLedger(), ''), isFalse);
    expect(reserve.portals, isEmpty, reason: 'the lock check added a portal for no dest');
  });
}
