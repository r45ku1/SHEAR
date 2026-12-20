// Spendable incremental (owner card answer, 25 Nov ~14:40Z): the GUI keeps
// the Spendable figure up to date from each block's changes. The existing
// full function (recheckRestFrameSpendable, the spend plan over the whole
// book) stays the reference: this test runs it at every block and the figure
// the follow painted must equal it to the nano, and equal what a send can use
// (plannerSelectableNanos). The app runs the full function on login, restore
// and reorg.
//
// The GUI's own path for a new tip (ShearWalletApp unlocked on a sealed
// session file, then the in-place follow for each block), with 1000+ notes,
// merge rounds saved in the session, a merge round another device posted
// (a foreign spend), a note the UI holds and lets go and a note it spends
// between blocks, the outputs of mined rounds maturing, and a reorg that
// takes a mined round off the chain and back. Per block the follow's
// Spendable step evaluates only the notes the block changed: the count is
// flat from 64 to 1040 notes (the first block after the unlock and the
// reorg block run the full function and are not counted).
//
// Short lane, no mining: real sealed notes, real merge rounds and real
// checked headers over each new body, served over loopback HTTP
// (support/scanned_book.dart BodyChain).
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_closure.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_vault_reward.dart' show hiddenChangeNote;

import 'support/sealed_book.dart';
import 'support/scanned_book.dart';

const _pw = 'spendable-incremental-pass-1';
const _nanos = 200000000;

/// Notes sit at heights 1..8 (below the pin at 11, under one FS-1 anchor);
/// the saved wallet walked the served chain to here.
const _tip0 = 30;

/// Notes the follow's Spendable step may evaluate for one block: the block's
/// own notes and the notes it changed (a mined round: 8 inputs, 2 outputs;
/// rows whose maturity or tag the block crossed), whatever the book holds.
const _flatEvals = 64;

final ShearIdentity _id = createIdentity();
final Uint8List _seed = seedOf(_id);
String? _dest;
final List<Map<String, dynamic>> _notes = [];

Future<List<Map<String, dynamic>>> _notesUpTo(int n) async {
  final dest = _dest!;
  final seed = _seed;
  Future<List<Map<String, dynamic>>> lane(int from, int to) => Isolate.run(() {
        final d20 = hash20FromAddress(dest)!;
        final base = admitPub(admitBaseScalar(seed));
        final out = <Map<String, dynamic>>[];
        for (var i = from; i < to; i++) {
          final note = hiddenChangeNote(_nanos + i, d20, spendSeed: seed, admitBase: base);
          if (note == null) throw StateError('admit library not loaded');
          out.add({
            ...note,
            'address': dest,
            'dest': dest,
            'kind': 'send',
            'nanos': _nanos + i,
            'spendSeed': seed,
            'verified': true,
            'height': 1 + (i % 8),
            'bodyProven': true,
          });
        }
        return out;
      });
  final have = _notes.length;
  if (n > have) {
    final mid = have + (n - have) ~/ 2;
    final parts = await Future.wait([lane(have, mid), lane(mid, n)]);
    _notes
      ..addAll(parts[0])
      ..addAll(parts[1]);
  }
  return _notes.sublist(0, n);
}

Future<HttpServer> _serve(BodyChain chain) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) async {
    try {
      if (await answerChainRead(chain, req)) return;
      req.response.headers.contentType = ContentType.json;
      if (req.uri.path.contains('fluxset')) {
        req.response.write(jsonEncode({'ok': true, 'spendTags': const <String>[]}));
      } else {
        req.response.write(jsonEncode({'ok': true, 'balance': 0, 'height': chain.tip}));
      }
      await req.response.close();
    } catch (_) {}
  });
  return server;
}

Future<void> _persistLanded(ShearSession session) async {
  final until = DateTime.now().add(const Duration(minutes: 5));
  while (!ShearSession.debugPersistIdle(session.store)) {
    if (DateTime.now().isAfter(until)) fail('the session write did not land');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

class _Wallet {
  late final ShearSession session;
  late final BodyChain chain;
  late final ShearLedger gui;
  late final ShearWalletAppState state;
  final List<Map<String, dynamic>> posted = [];
  Map<String, dynamic>? foreign;

  Future<void> tip(WidgetTester tester, int h) async {
    await tester.runAsync(() async {
      chain.bindClock(gui);
      await state.onNodeTipNow(h);
      final until = DateTime.now().add(const Duration(minutes: 2));
      while ((gui.bookTip < h || gui.bodyScanTo < h) && DateTime.now().isBefore(until)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await _persistLanded(session);
    });
  }
}

Future<_Wallet> _open(WidgetTester tester, int count, int mergeRounds) async {
  HttpOverrides.global = null;
  tester.view.physicalSize = const Size(800, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(stopFollowService);
  final w = _Wallet();
  final dir = Directory.systemTemp.createTempSync('shear-spendable-incremental-');
  w.session = ShearSession(store: File('${dir.path}/session.json'));
  w.chain = BodyChain(tip: _tip0);
  final server = (await tester.runAsync(() => _serve(w.chain)))!;
  addTearDown(() async {
    await tester.runAsync(() async {
      await _persistLanded(w.session);
      await server.close(force: true);
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
  });
  final session = w.session;
  await tester.runAsync(() async {
    await session.loadOrCreate();
    session.identity = _id;
    await session.setPassword(_pw);
    final sealedPool = SealedNotePool();
    final a = ShearLedger(pool: sealedPool)..bindIdentity(_id);
    sealedPool.follow = a;
    a.spendSeed = _seed;
    a.autoConsolidate = false;
    final dest = a.allocateReceiveDest(_id.address, paymentCode: _id.paymentCode);
    _dest ??= dest;
    expect(dest, _dest, reason: 'the cached notes are on this dest');
    for (final note in await _notesUpTo(count)) {
      a.rememberNote(Map<String, dynamic>.from(note));
      sealedPool.addLive(note, note['height'] as int);
    }
    a.pinTestBook();
    sealedPool.bodyChain = w.chain;
    w.chain.bindClock(a);
    a.bindHeaderStore(verifiedHeaderStorePath(session.store.path));
    expect(await a.catchUpVerifiedChain(_tip0, fetch: w.chain.fetch), _tip0, reason: a.headerSyncError);
    a.noteLiveHeight(_tip0);
    a.settleTo(_tip0);
    a.scanToTip();
    a.recheckRestFrameSpendableNanos(_id.address, paymentCode: _id.paymentCode);
    final merges = await a.consolidateSpendableNotes(
        restFrame: _id.address, paymentCode: _id.paymentCode, spendSeed: _seed, allowPublicHttp: true, publicNode: false, maxRounds: mergeRounds);
    expect(merges, mergeRounds, reason: 'the saved merge rounds were made');
    w.posted.addAll([
      for (final m in a.pendingMerges)
        if (m['body'] is Map) Map<String, dynamic>.from(m['body'] as Map),
    ]);
    session
      ..rememberedDests = a.exportedDests()
      ..rememberedStealth = a.exportStealthDests()
      ..rememberedDestCount = a.destCount
      ..rememberedDestIndex = a.destIndex
      ..rememberedSealedHeight = a.savedRestoreTip
      ..rememberedOpenedProofs = a.exportOpenedProofs()
      ..rememberedNotes = a.exportNotesForSession()
      ..rememberedLockDebitRows = a.exportLockDebitRows()
      ..rememberedMerges = a.exportMergesForSession()
      ..rememberedNotesCovered = a.notesCovered
      ..rememberedBodyProof = a.bodyProofRequired
      ..rememberedBodyScanTo = a.bodyScanTo
      ..rememberedBodyLeaves = a.exportProvenLeaves()
      ..rememberedChainGenesis = a.chainGenesis
      ..rememberedTxs = [
        for (final t in a.transactions)
          if (t.kind != 'sample') t.toJson(),
      ]
      ..answerPublicNode()
      ..closureSendMode = kClosureModeBare;
    await session.persist();
    await _persistLanded(session);
    // Another device on this seed posts one more round after the save: the
    // GUI holds no record of it and its inputs are free there.
    final keys = {for (final m in a.pendingMerges) m['key']};
    final more = await a.consolidateSpendableNotes(
        restFrame: _id.address, paymentCode: _id.paymentCode, spendSeed: _seed, allowPublicHttp: true, publicNode: false, maxRounds: 1);
    expect(more, 1, reason: 'the other device made a merge round');
    w.foreign = Map<String, dynamic>.from(a.pendingMerges.firstWhere((m) => !keys.contains(m['key']) && m['body'] is Map));
    final http = HttpClient()..idleTimeout = const Duration(milliseconds: 50);
    final pool = ShearPoolClient(baseUrl: 'http://127.0.0.1:${server.port}', http: http);
    w.gui = ShearLedger(pool: pool)..bindIdentity(_id);
    w.gui.pinTestBook();
    w.chain.bindClock(w.gui);
    w.gui.bindHeaderStore(verifiedHeaderStorePath(session.store.path));
    w.chain.bindClock(w.gui);
  });
  addTearDown(() => w.gui.pool?.close());
  await tester.pumpWidget(ShearWalletApp(session: session, ledger: w.gui, skipPoolSync: false));
  await tester.pump();
  await tester.enterText(find.byType(TextField).first, _pw);
  w.state = tester.state<ShearWalletAppState>(find.byType(ShearWalletApp));
  await tester.runAsync(() async {
    // The unlock itself (the replay, another branch's work) takes about ten
    // minutes at 1000 notes under flutter test; this test measures the
    // follow after it.
    await w.state.unlockNow().timeout(const Duration(minutes: 30));
    final until = DateTime.now().add(const Duration(minutes: 10));
    while (w.gui.bookTip < _tip0 || w.gui.bodyScanTo < _tip0) {
      if (DateTime.now().isAfter(until)) break;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await _persistLanded(session);
  });
  expect(w.gui.bookTip, _tip0, reason: 'unlock follows to the tip: ${w.gui.headerSyncError} ${w.gui.bodyScanError}');
  // The rounds the GUI posts between blocks are the test's, one at a time.
  w.gui.autoConsolidate = false;
  return w;
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 1)));
  await tester.pump(const Duration(seconds: 12));
}

void main() {
  const long = Timeout(Duration(minutes: 75));
  tearDown(() => debugHeaderHashServiceInTests = false);

  final maxEvals = <int, int>{};
  for (final count in const [64, 1040]) {
    testWidgets('Spendable incremental: at every block the follow figure equals the full function and what a send can use, '
        'and the per-block Spendable step is flat ($count notes, merges, a foreign spend, a reorg)', (tester) async {
      final w = await _open(tester, count, 6);
      debugHeaderHashServiceInTests = true;
      final rest = _id.address;
      final code = _id.paymentCode;
      final lines = <String>[];
      final violations = <String>[];
      var evalsMax = 0;
      var mined = 0;
      var h = _tip0;

      Future<void> block(String what, void Function(int next) serve, {bool fullRun = false}) async {
        final evals0 = debugSpendableFollowNoteEvals;
        final fulls0 = debugSpendableFullRuns;
        serve(h + 1);
        h = w.chain.tip;
        await w.tip(tester, h);
        final evals = debugSpendableFollowNoteEvals - evals0;
        final fulls = debugSpendableFullRuns - fulls0;
        final path = debugLastFollowPath;
        // The figure this follow painted, to the nano, before anything else
        // reads the book.
        final painted = w.gui.debugFollowSpendableNanos;
        final full = w.gui.recheckRestFrameSpendableNanos(rest, paymentCode: code);
        final fullExact = w.gui.displayedSpendableNanos(rest, paymentCode: code);
        final planner = w.gui.plannerSelectableNanos(rest, paymentCode: code);
        final line = '$what h=$h path=$path evals=$evals fullRuns=$fulls painted=$painted full=$fullExact planner=$planner '
            'book=${w.gui.notes.length}/${w.gui.notes.where((n) => n['spent'] == true).length} merges=${w.gui.pendingMerges.length}';
        lines.add(line);
        // ignore: avoid_print
        print('SPENDABLE_INCREMENTAL notes=$count $line');
        expect(w.gui.bookTip, h, reason: line);
        expect(w.gui.bodyScanTo, h, reason: line);
        expect(path, 'inPlace', reason: line);
        expect(w.gui.spendableReadFailed, isFalse, reason: line);
        if (painted != fullExact) violations.add('painted != full: $line');
        if (fullExact != full) violations.add('full figure double: $line');
        if (planner != fullExact) violations.add('planner != full: $line');
        // The full function runs on the first follow after the unlock and on
        // a reorg (owner terms), on no other block.
        if (fulls != (fullRun ? 1 : 0)) violations.add('full function runs $fulls: $line');
        if (!fullRun) {
          if (evals > evalsMax) evalsMax = evals;
          if (evals > _flatEvals) violations.add('evals $evals > $_flatEvals: $line');
        }
      }

      await block('first after the unlock', w.chain.extendTo, fullRun: true);
      await block('round 0 mined', (n) => w.chain.mineSpend(n, w.posted[mined++]));
      await block('foreign spend mined', (n) => w.chain.mineSpend(n, Map<String, dynamic>.from(w.foreign!['body'] as Map)));
      // Between blocks the UI holds a note for a vote fee (as a send holds
      // its inputs): Spendable leaves it out from the next block on.
      final pick = w.gui.spendPoolNotes();
      expect(pick.length, greaterThan(2), reason: 'free notes to hold');
      final holdKey = w.gui.holdSpendNote(pick.first, 'vote');
      expect(holdKey, isNotNull);
      await block('a note held by the UI', w.chain.extendTo);
      await block('round 1 mined', (n) => w.chain.mineSpend(n, w.posted[mined++]));
      // A longer branch from the block that mined round 1: the round is off
      // the chain, its inputs held again; then it is mined again.
      await block('reorg drops round 1', (n) => w.chain.reorgFrom(h, newTip: n), fullRun: true);
      await block('round 1 mined again', (n) => w.chain.mineSpend(n, w.posted[mined - 1]));
      await block('round 2 mined', (n) => w.chain.mineSpend(n, w.posted[mined++]));
      // The UI lets the held note go, and posts another note's spend (a
      // withdraw host): one back in Spendable, the other out.
      w.gui.releaseSpendNote(holdKey!);
      w.gui.markSpentLive(Map<String, dynamic>.from(pick[1]));
      // A Reserve stake read holds part of the free notes (peeled off the
      // smallest), then the hold goes.
      w.gui.setReserveHeldNanos(_dest!, 3 * _nanos + 7);
      await block('hold released, a UI spend, a stake hold', w.chain.extendTo);
      await block('under the stake hold', w.chain.extendTo);
      w.gui.setReserveHeldNanos(_dest!, 0);
      await block('round 3 mined', (n) => w.chain.mineSpend(n, w.posted[mined++]));
      // The mined rounds' outputs reach their confirmations and anchor.
      for (var k = 0; k < 18; k++) {
        await block('maturing $k', w.chain.extendTo);
      }
      await block('round 4 mined', (n) => w.chain.mineSpend(n, w.posted[mined++]));
      await block('round 5 mined', (n) => w.chain.mineSpend(n, w.posted[mined++]));
      await block('after', w.chain.extendTo);
      maxEvals[count] = evalsMax;
      // ignore: avoid_print
      print('SPENDABLE_INCREMENTAL_MAX notes=$count evalsMax=$evalsMax');
      await _close(tester);
      expect(violations, isEmpty, reason: violations.join('\n'));
    }, timeout: long);
  }
}
