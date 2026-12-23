// The new chain's Shearview History builds the rows on the screen, not every row the wallet has:
// with hundreds of landings each draw built hundreds of rows. The rows, their keys, their order
// and the scroll to the last one are as before. On the real app (lib/main.dart).
//
// The landings are put in the open wallet's ledger as it keeps them (QrLanding): hundreds of
// mined and proved transactions are not made for a test of the list.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/qr/qr_block.dart';
import 'package:shear_wallet/qr/qr_incoming_poll.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_networks.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_spend.dart';
import 'package:shear_wallet/qr/qr_waiting_table.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_units.dart';

import 'support/qr_test_chain.dart';

const _count = 400;

BigInt get _genesisMs => qrDefaultNetwork(regtestGenesisTimeMs: BigInt.zero).genesis.timeMs;

class _Tip0 implements QrWalletSource {
  @override
  Future<QrWalletStatus> hello() async => QrWalletStatus(0, 64, _genesisMs);

  @override
  Future<List<Uint8List>> headers(int from) async => [];

  @override
  Future<List<QrWalletBlock>> scan(int from) async => [];

  @override
  void close([String reason = 'done']) {}
}

/// A node's open mempool with one transaction in it.
class _Waiting implements QrWaitingSource {
  _Waiting(this.item);
  final Map<String, Object?> item;
  @override
  Future<QrWaitingAnswer> waiting() async => QrWaitingAnswer(0, [item]);
}

// The real app, open and at the tip of a chain that is at its start.
Future<QrWalletController> _open(WidgetTester tester) async {
  await tester.binding.setSurfaceSize(const Size(900, 900));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final dir = Directory.systemTemp.createTempSync('qr-lazy-');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  final session = ShearSession(store: File('${dir.path}/session.json'));
  await tester.runAsync(() async {
    await session.loadOrCreate();
    session.identity = createIdentity(Uint8List.fromList(List<int>.filled(32, 7)));
    session.qrNodes = const ['devnode.example:30604'];
    await session.setPassword('test-pass-1');
    await session.persist();
  });
  await tester.pumpWidget(ShearWalletApp(
    session: session,
    ledger: ShearLedger()..bindIdentity(session.identity!),
    startUnlocked: true,
    skipPoolSync: true,
    hostAndroid: true,
    newChain: true,
    qrConnect: (_) async => _Tip0(),
    qrHash: (_) => Uint8List(32),
    qrNowMs: () => _genesisMs + BigInt.from(86400000),
  ));
  await _waitFor(tester, () => tester.any(find.byType(QrWaitingTable)));
  final c = tester.widget<QrWaitingTable>(find.byType(QrWaitingTable)).controller;
  await _waitFor(tester, () => c.phase == QrWalletPhase.atTip);
  return c;
}

// One claim a block up to block `count`, each with a levy of its own: the row of block h says levy h.
void _land(QrWalletLedger ledger, int count) {
  for (var h = 1; h <= count; h++) {
    ledger.landings.add(QrLanding(
      height: h,
      item: 0,
      kind: qrKindClaim,
      digest: null,
      fee: BigInt.from(h),
      timeMs: _genesisMs + BigInt.from(90000 * h),
      made: const [],
      spent: const [],
    ));
  }
  ledger.revision++;
}

Future<void> _waitFor(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 600 && !done(); i++) {
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    final blown = tester.takeException();
    expect(blown, isNull, reason: 'a frame threw: $blown');
  }
  expect(done(), isTrue, reason: 'waited for in vain');
}

final Finder _rows = find.byWidgetPredicate((w) {
  final key = w.key;
  return key is ValueKey<String> && key.value.startsWith('shearview-history-row-');
}, skipOffstage: false);

String _rowText(WidgetTester tester, int n) => [
      for (final t in tester.widgetList<Text>(find.descendant(of: find.byKey(Key('shearview-history-row-$n')), matching: find.byWidgetPredicate((w) => w is Text))))
        t.data ?? '',
    ].join(' | ');

void main() {
  testWidgets('with $_count landings only the rows on the screen are built, and the last row is reached by scrolling, under its own key', (tester) async {
    final c = await _open(tester);
    _land(c.sync.ledger, _count);
    await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.byType(NavigationDestination)).at(4));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // The head of the page and the newest row, as before.
    expect(find.byKey(const Key('shearview-mode-history')), findsOneWidget);
    expect(find.byKey(const Key('shearview-search')), findsOneWidget);
    expect(find.byKey(const Key('shearview-empty')), findsNothing);
    expect(_rowText(tester, 0), allOf(contains('h=$_count  '), contains('Mined claim'), contains('levy ${sheText(BigInt.from(_count))} SHE')));
    expect(_rowText(tester, 1), contains('h=${_count - 1}  '));
    final built = _rows.evaluate().length;
    expect(built, greaterThan(3), reason: 'control: the screen is full of rows');
    expect(built, lessThan(60), reason: '$built rows built for a screen of 900 px');

    // To the end: the height of rows not built yet is an estimate, so more than one jump.
    final list = find.descendant(of: find.byKey(const PageStorageKey<String>('tab-4')), matching: find.byType(Scrollable)).first;
    final position = tester.state<ScrollableState>(list).position;
    const last = Key('shearview-history-row-${_count - 1}');
    for (var i = 0; i < 400 && find.byKey(last).evaluate().isEmpty; i++) {
      position.jumpTo(position.maxScrollExtent);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byKey(last), findsOneWidget);
    expect(_rowText(tester, _count - 1), allOf(contains('h=1  '), contains('Mined claim'), contains('levy ${sheText(BigInt.one)} SHE')));
    expect(find.byKey(const Key('shearview-history-row-$_count'), skipOffstage: false), findsNothing);
    expect(_rows.evaluate().length, lessThan(60));

    // A row far down the list still opens its raw detail.
    await tester.tap(find.byKey(last));
    await tester.pump();
    expect(find.byKey(const Key('resistance-cli')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  // A guard: it fails when a landed row is taken by its place in the whole list (landedRow(n)): the
  // newest landing is then left out, and the list ends in a RangeError.
  testWidgets('FUX-r6-P3-2: with a payment in waiting for its block, every landed row is under it, the newest first', (tester) async {
    final c = await _open(tester);
    _land(c.sync.ledger, 3);
    // A payment of 1 SHE to this wallet, from another wallet's coin, in the node's open mempool.
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final sender = testChainWith(QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x71), [testShe * BigInt.two]);
      final book = c.sync.ledger.book!;
      final made = qrBuildSpend(ledger: sender.maker, to: qrMainPayCode(c.sync.ledger.keys, addressIndex: 0), amount: testShe, fee: testLevy, book: book);
      final tick = await c.incoming.tick(c.sync.ledger, _Waiting({'kind': qrSpendKind, 'core': made.core, 'cts': made.cts}));
      expect(tick.changed, isTrue, reason: 'control: ${c.incoming.fault}');
    });
    expect(c.incomingWaiting, hasLength(1), reason: 'control: it waits for its block');
    await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.byType(NavigationDestination)).at(4));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull);
    final incoming = find.byKey(const Key('shearview-incoming-row-0'));
    expect(incoming, findsOneWidget);
    expect(_rowText(tester, 0), allOf(contains('h=3  '), contains('levy ${sheText(BigInt.from(3))} SHE')));
    expect(tester.getTopLeft(incoming).dy, lessThan(tester.getTopLeft(find.byKey(const Key('shearview-history-row-0'))).dy));
    expect(_rowText(tester, 2), contains('h=1  '));
    expect(find.byKey(const Key('shearview-history-row-3'), skipOffstage: false), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
