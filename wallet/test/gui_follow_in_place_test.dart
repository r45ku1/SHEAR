// LAG-6 in place (coordinator decision 26 Nov, owner rulings 24 Nov: an
// open, online wallet is at the tip on every client; its own per-block work
// is milliseconds and flat). At the tip the GUI follows each new block on the
// UI ledger itself, the header hash on the long-lived hash isolate beside the
// body (nothing of a block is applied before its header passes), as the e2e
// driver and the CLI already follow. The follow worker stays for unlock,
// restore, a branch switch below the checked window and any catch-up of more
// than [ShearLedger.kInPlaceMaxGap] blocks.
//
// The GUI's own path for a new tip: ShearWalletApp unlocked on a sealed
// session file, then _onNodeTip -> _kickNotesForTip for each block. Short
// lane, no mining: real sealed notes, real merge rounds and real checked
// headers over each new body, served over loopback HTTP as a node serves
// them (support/scanned_book.dart BodyChain).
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

const _pw = 'gui-in-place-pass-1';
const _nanos = 200000000;

/// The served chain the saved wallet walked: notes sit at heights 1..8
/// (below the pin at 11, under one FS-1 anchor), so this is past their
/// confirmations.
const _tip0 = 30;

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
      final note = hiddenChangeNote(_nanos, d20, spendSeed: seed, admitBase: base);
      if (note == null) throw StateError('admit library not loaded');
      out.add({
        ...note,
        'address': dest,
        'dest': dest,
        'kind': 'send',
        'nanos': _nanos,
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
  int merges = 0;

  /// A merge record another device on this seed posted after the session
  /// was saved (the GUI holds no record of it), when [_open] made one.
  Map<String, dynamic>? foreign;

  /// Worker follows the last [tip] ran (the in-place path runs none).
  int workerRuns = 0;

  /// One new tip through the GUI's handler. The UI ledger's clock moves
  /// with the served chain, as the wall clock does with a live one.
  Future<void> tip(WidgetTester tester, int h) async {
    final runs0 = debugCreditFollowRuns;
    await tester.runAsync(() async {
      chain.bindClock(gui);
      await state.onNodeTipNow(h);
      final until = DateTime.now().add(const Duration(minutes: 2));
      while ((gui.bookTip < h || gui.bodyScanTo < h) && DateTime.now().isBefore(until)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await _persistLanded(session);
    });
    workerRuns = debugCreditFollowRuns - runs0;
  }

  String line(int h) =>
      'h=$h path=$debugLastFollowPath workerRuns=$workerRuns '
      'inPlace=$debugInPlaceFollows handovers=$debugInPlaceHandovers check=$debugInPlaceCheckError '
      'bookTip=${gui.bookTip} scan=${gui.bodyScanTo} window=${_windowSpan(gui)} '
      'book=${gui.notes.length}/${gui.notes.where((n) => n['spent'] == true).length} '
      'spendable=${gui.spendableOwnedNanos(_id.address, paymentCode: _id.paymentCode)} merges=${gui.pendingMerges.length} '
      'hdrErr=${gui.headerSyncError} bodyErr=${gui.bodyScanError}';
}

String _windowSpan(ShearLedger l) {
  final w = l.debugCheckedWindow;
  return w.isEmpty ? '-' : '${w.first.height}..${w.last.height}';
}

/// The saved wallet (built on its own ledger, with [mergeRounds] posted
/// merge rounds), then the GUI unlocked on it with the served chain at
/// [unlockTip] (the worker walks from the saved window to it).
Future<_Wallet> _open(WidgetTester tester, int count, int mergeRounds, {int unlockTip = _tip0, bool foreign = false}) async {
  // The UI ledger reads the node itself now: real sockets, as the worker has.
  HttpOverrides.global = null;
  tester.view.physicalSize = const Size(800, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(stopFollowService);
  final w = _Wallet();
  final dir = Directory.systemTemp.createTempSync('shear-gui-in-place-');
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
    if (mergeRounds > 0) {
      w.merges = await a.consolidateSpendableNotes(restFrame: _id.address, paymentCode: _id.paymentCode, spendSeed: _seed, allowPublicHttp: true, publicNode: false, maxRounds: mergeRounds);
      expect(w.merges, greaterThan(0), reason: 'a merge round was made');
    }
    expect(a.pendingMerges.length, w.merges, reason: 'merge records pending');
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
    if (foreign) {
      // Another device on the same seed (or a restored copy of this wallet)
      // posts one more merge round after the session was saved: the GUI
      // holds no record of it and its inputs are free there.
      final keys = {for (final m in a.pendingMerges) m['key']};
      final more = await a.consolidateSpendableNotes(restFrame: _id.address, paymentCode: _id.paymentCode, spendSeed: _seed, allowPublicHttp: true, publicNode: false, maxRounds: 1);
      expect(more, greaterThan(0), reason: 'the other device made a merge round');
      w.foreign = Map<String, dynamic>.from(a.pendingMerges.firstWhere((m) => !keys.contains(m['key']) && m['body'] is Map));
    }
    final http = HttpClient()..idleTimeout = const Duration(milliseconds: 50);
    final pool = ShearPoolClient(baseUrl: 'http://127.0.0.1:${server.port}', http: http);
    w.gui = ShearLedger(pool: pool)..bindIdentity(_id);
    w.gui.pinTestBook();
    w.chain.bindClock(w.gui);
    w.gui.bindHeaderStore(verifiedHeaderStorePath(session.store.path));
    // Blocks that landed while the wallet was closed: the unlock walks them.
    w.chain.extendTo(unlockTip);
    w.chain.bindClock(w.gui);
  });
  addTearDown(() => w.gui.pool?.close());
  await tester.pumpWidget(ShearWalletApp(session: session, ledger: w.gui, skipPoolSync: false));
  await tester.pump();
  await tester.enterText(find.byType(TextField).first, _pw);
  w.state = tester.state<ShearWalletAppState>(find.byType(ShearWalletApp));
  await tester.runAsync(() async {
    await w.state.unlockNow().timeout(const Duration(minutes: 10));
    final until = DateTime.now().add(const Duration(minutes: 10));
    while (w.gui.bookTip < unlockTip || w.gui.bodyScanTo < unlockTip) {
      if (DateTime.now().isAfter(until)) break;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await _persistLanded(session);
  });
  expect(w.gui.bookTip, unlockTip, reason: 'unlock follows to the tip: ${w.gui.headerSyncError} ${w.gui.bodyScanError}');
  expect(w.gui.bodyScanTo, unlockTip, reason: w.gui.bodyScanError);
  return w;
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 1)));
  await tester.pump(const Duration(seconds: 12));
}

void main() {
  const long = Timeout(Duration(minutes: 30));
  tearDown(() {
    debugInPlaceCheck = false;
    debugHeaderHashServiceInTests = false;
  });

  testWidgets('LAG-6 in place: after the unlock follow the UI ledger holds the checked window the worker walked', (tester) async {
    final w = await _open(tester, 24, 1, unlockTip: _tip0 + 4);
    final window = w.gui.debugCheckedWindow;
    // ignore: avoid_print
    print('GUI_IN_PLACE_WINDOW ${w.line(w.gui.bookTip)}');
    expect(window, isNotEmpty);
    expect(window.last.height, w.gui.bookTip, reason: 'the window ends on the checked tip the worker reached');
    for (final r in window) {
      if (r.height <= w.chain.pinHeight) continue;
      expect(r.headerHex, w.chain.hexAt(r.height), reason: 'window row ${r.height} is the served header');
    }
    await _close(tester);
  }, timeout: long);

  testWidgets('LAG-6 in place: at the tip each new block follows on the UI ledger, no worker follow', (tester) async {
    final w = await _open(tester, 24, 1);
    debugHeaderHashServiceInTests = true;
    final violations = <String>[];
    for (var k = 1; k <= 4; k++) {
      final h = _tip0 + k;
      w.chain.extendTo(h);
      await w.tip(tester, h);
      // ignore: avoid_print
      print('GUI_IN_PLACE ${w.line(h)}');
      if (debugLastFollowPath != 'inPlace') violations.add('h=$h path $debugLastFollowPath');
      if (w.workerRuns != 0) violations.add('h=$h worker follows ${w.workerRuns}');
      if (w.gui.bookTip != h || w.gui.bodyScanTo != h) violations.add('h=$h tip ${w.gui.bookTip}/${w.gui.bodyScanTo}');
    }
    await _close(tester);
    expect(violations, isEmpty, reason: violations.join('; '));
  }, timeout: long);

  testWidgets('LAG-6 in place: the switch rule (gap, reorg in and below the window, back after a long gap)', (tester) async {
    final w = await _open(tester, 24, 1);
    debugHeaderHashServiceInTests = true;
    const k = ShearLedger.kInPlaceMaxGap;
    final lines = <String>[];
    var h = _tip0;
    Future<void> step(String what, String wantPath, void Function() serve, {int handovers = 0}) async {
      final hand0 = debugInPlaceHandovers;
      serve();
      h = w.chain.tip;
      await w.tip(tester, h);
      lines.add('$what ${w.line(h)}');
      // ignore: avoid_print
      print('GUI_IN_PLACE_SWITCH ${lines.last}');
      expect(w.gui.bookTip, h, reason: lines.last);
      expect(w.gui.bodyScanTo, h, reason: lines.last);
      expect(debugLastFollowPath, wantPath, reason: lines.last);
      expect(debugInPlaceHandovers - hand0, handovers, reason: lines.last);
    }

    await step('one block', 'inPlace', () => w.chain.extendTo(h + 1));
    await step('gap of K', 'inPlace', () => w.chain.extendTo(h + k));
    await step('gap above K', 'worker', () => w.chain.extendTo(h + k + 1));
    await step('next block', 'inPlace', () => w.chain.extendTo(h + 1));
    // A longer branch from two blocks back: the fork point is in the window.
    await step('reorg in the window', 'inPlace', () => w.chain.reorgFrom(h - 1, newTip: h + 1));
    await step('after the reorg', 'inPlace', () => w.chain.extendTo(h + 1));
    // A longer branch from below the window's lowest row: the in-place pass
    // hands the block to the worker, which walks it from the pin.
    final floor = w.gui.debugCheckedWindow.firstWhere((r) => r.height > w.chain.pinHeight).height;
    expect(floor, greaterThan(w.chain.pinHeight + 2), reason: 'the window was pruned above the pin');
    await step('reorg below the window', 'worker', () => w.chain.reorgFrom(floor - 1, newTip: h + 2), handovers: 1);
    await step('after the deep reorg', 'inPlace', () => w.chain.extendTo(h + 1));
    // Back online after a long gap (resume): the worker, then in place.
    await step('back after a long gap', 'worker', () => w.chain.extendTo(h + 12));
    await step('then the tip', 'inPlace', () => w.chain.extendTo(h + 1));
    await _close(tester);
  }, timeout: long);

  testWidgets('LAG-6 in place: equal to the worker way at every block, through mined merge rounds and a reorg', (tester) async {
    final w = await _open(tester, 40, 2);
    expect(w.posted.length, greaterThanOrEqualTo(2), reason: 'two merge rounds were posted');
    debugHeaderHashServiceInTests = true;
    debugInPlaceCheck = true;
    final lines = <String>[];
    Future<void> block(int k, void Function(int h) serve) async {
      final h = _tip0 + k;
      serve(h);
      await w.tip(tester, h);
      lines.add(w.line(h));
      // ignore: avoid_print
      print('GUI_IN_PLACE_CHECK ${lines.last}');
      expect(debugLastFollowPath, 'inPlace', reason: lines.last);
      expect(debugInPlaceCheckError, isEmpty, reason: lines.last);
      expect(w.gui.spendableReadFailed, isFalse, reason: lines.last);
      final painted = w.gui.spendableOwnedNanos(_id.address, paymentCode: _id.paymentCode);
      expect(painted, w.gui.plannerSelectableNanos(_id.address, paymentCode: _id.paymentCode), reason: 'Spendable is what a send can use: ${lines.last}');
    }

    final notes0 = w.gui.notes.length;
    await block(1, w.chain.extendTo);
    await block(2, (h) => w.chain.mineSpend(h, w.posted[0]));
    await block(3, w.chain.extendTo);
    await block(4, (h) => w.chain.reorgFrom(h - 2, newTip: h));
    await block(5, (h) => w.chain.mineSpend(h, w.posted[0]));
    await block(6, (h) => w.chain.mineSpend(h, w.posted[1]));
    await block(7, w.chain.extendTo);
    expect(lines.map((l) => l.split(' book=').last.split(' hdrErr').first).toSet().length, greaterThan(2), reason: 'the book changed over the run (was $notes0 notes): $lines');
    await _close(tester);
  }, timeout: long);

  // The spent-tag step of the in-place pass (the /fluxset read, the stamp,
  // the mark by tag and the merge settle). The scan only collects a block's
  // spend tags; marking an own note spent by its tag and deciding a merge
  // from a fresh chain set happen in this step alone.
  testWidgets('LAG-6 in place: a spend this GUI did not post (another device, a restored copy) marks its notes spent at its block', (tester) async {
    final w = await _open(tester, 40, 1, foreign: true);
    final other = w.foreign!;
    final inputs = {for (final c in other['inputCommits'] as List) c.toString().toLowerCase()};
    expect(inputs, isNotEmpty);
    debugHeaderHashServiceInTests = true;
    debugInPlaceCheck = true;
    List<Map<String, dynamic>> held() => [
          for (final n in w.gui.notes)
            if (inputs.contains(_commitHex(n['commit']))) n,
        ];
    BigInt planner() => w.gui.plannerSelectableNanos(_id.address, paymentCode: _id.paymentCode);
    Future<String> block(int k, void Function(int h) serve) async {
      final h = _tip0 + k;
      serve(h);
      await w.tip(tester, h);
      final line = '${w.line(h)} inputsSpent=${held().where((n) => n['spent'] == true).length}/${inputs.length}';
      // ignore: avoid_print
      print('GUI_IN_PLACE_FOREIGN $line');
      expect(debugLastFollowPath, 'inPlace', reason: line);
      expect(debugInPlaceCheckError, isEmpty, reason: line);
      expect(w.gui.spendableReadFailed, isFalse, reason: line);
      final painted = w.gui.spendableOwnedNanos(_id.address, paymentCode: _id.paymentCode);
      expect(painted, planner(), reason: 'Spendable is what a send can use: $line');
      return line;
    }

    expect(held(), hasLength(inputs.length), reason: 'the GUI book holds the notes the other device spends');
    expect(held().where((n) => n['spent'] == true || n['reservedBy'] != null), isEmpty, reason: 'free on this GUI before the spend is mined');
    await block(1, w.chain.extendTo);
    final before = planner();
    final at = await block(2, (h) => w.chain.mineSpend(h, Map<String, dynamic>.from(other['body'] as Map)));
    expect(held().where((n) => n['spent'] != true), isEmpty, reason: 'every input of the mined spend is spent at its block: $at');
    expect(before - planner(), BigInt.from(inputs.length * _nanos), reason: 'Spendable drops by the spent inputs at the block: $at');
    final after = planner();
    final next = await block(3, w.chain.extendTo);
    expect(held().where((n) => n['spent'] != true), isEmpty, reason: next);
    expect(planner(), after, reason: next);
    await _close(tester);
  }, timeout: long);

  testWidgets('LAG-6 in place: a posted merge that never mines is dropped at its expiry while the GUI follows in place', (tester) async {
    final w = await _open(tester, 24, 1);
    // This case watches one record: a new round on the freed notes is not
    // what it measures.
    w.gui.autoConsolidate = false;
    debugHeaderHashServiceInTests = true;
    final m0 = w.gui.pendingMerges.firstWhere((m) => m['state'] == 'posted' || m['state'] == 'posting');
    final key = m0['key'];
    final state0 = m0['state'];
    final expiry = ShearLedger.mergeExpiryTip((m0['anchor'] as num).toInt());
    final inputs = {for (final c in m0['inputCommits'] as List) c.toString().toLowerCase()};
    expect(expiry, greaterThan(_tip0 + 1), reason: 'the expiry is ahead of the saved tip');
    List<Map<String, dynamic>> held() => [
          for (final n in w.gui.notes)
            if (inputs.contains(_commitHex(n['commit']))) n,
        ];
    BigInt planner() => w.gui.plannerSelectableNanos(_id.address, paymentCode: _id.paymentCode);
    String? state() => w.gui.pendingMerges.where((m) => m['key'] == key).map((m) => m['state']?.toString()).firstOrNull;
    expect(held(), hasLength(inputs.length));
    expect(held().where((n) => n['reservedBy'] != key), isEmpty, reason: 'the merge holds its inputs');
    final before = planner();
    var h = _tip0;
    Future<String> to(int next, {int? reorgFrom}) async {
      if (reorgFrom == null) {
        w.chain.extendTo(next);
      } else {
        w.chain.reorgFrom(reorgFrom, newTip: next);
      }
      h = next;
      await w.tip(tester, h);
      final line = '${w.line(h)} expiry=$expiry state=${state()}';
      // ignore: avoid_print
      print('GUI_IN_PLACE_EXPIRY $line');
      expect(debugLastFollowPath, 'inPlace', reason: line);
      expect(w.gui.bookTip, h, reason: line);
      expect(w.gui.bodyScanTo, h, reason: line);
      final painted = w.gui.spendableOwnedNanos(_id.address, paymentCode: _id.paymentCode);
      expect(painted, planner(), reason: 'Spendable is what a send can use: $line');
      return line;
    }

    while (h < expiry - 1) {
      final next = h + ShearLedger.kInPlaceMaxGap;
      final short = await to(next > expiry - 1 ? expiry - 1 : next);
      expect(state(), state0, reason: 'before the expiry the record stays as it was: $short');
      expect(planner(), before, reason: short);
    }
    // The expiry block arrives on a longer branch from inside the checked
    // window: the rewind clears the fresh mark, so the scan's own settle
    // cannot decide the drop; the spent-tag step's fresh read then does, at
    // this block.
    final at = await to(expiry, reorgFrom: expiry - 1);
    expect(state(), 'dropped', reason: 'dropped at A + K + W + M: $at');
    expect(held().where((n) => n['reservedBy'] != null || n['spent'] == true), isEmpty, reason: 'its inputs are free again: $at');
    expect(planner() - before, BigInt.from(inputs.length * _nanos), reason: 'the inputs are back in Spendable at the expiry block: $at');
    await _close(tester);
  }, timeout: long);
}

String _commitHex(Object? c) {
  if (c is String) return c.toLowerCase();
  if (c is Map && c[r'$hex'] is String) return (c[r'$hex'] as String).toLowerCase();
  if (c is List) return [for (final b in c) (b as int).toRadixString(16).padLeft(2, '0')].join();
  return '';
}
