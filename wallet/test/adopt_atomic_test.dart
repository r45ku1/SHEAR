// C-513 / C-514 (Spendable hard lock): no screen and no save may read a
// partly adopted wallet.
//
// A worker follow hands its book back to the UI ledger
// (ShearLedger.adoptCreditFollow). With more than 24 notes the adopt yields
// to the event loop between batches of rows, and the shell reads the ledger
// live at every build (Spendable, Unconfirmed, Pending) while the save hook
// copies it live (the merge and send hook: ledger.durablePersist). So the
// new tip, the new cursor and the new notes must go in in ONE synchronous
// step: at every event-loop turn of an adopt the ledger is the old book or
// the new one, never a part of the new one under the new tip and cursor.
//
// The real shell (ShearWalletApp) on a sealed session file with 120 real
// sealed notes (and again with 400 and merge records pending), the real
// follow worker, a loopback node:
//   adopt 1: login with the saved book (the first follow after unlock);
//   adopt 2: a catch-up follow of an open wallet (more new blocks than the
//            in-place follow takes), with the hand-off rows;
//   adopt 3: the same with the hand-off off (the full way, as the retry
//            after a failed hand-off runs).
// At every step of each adopt (its start, each yielded turn, its end) the
// test reads what a painter and a save read: ledger.spendableOwned,
// plannerSelectableNanos, the Unconfirmed and Pending sums, the number of
// notes a save would copy. Each must be the value at the start of that adopt
// or the value at its end. A frame is pumped at every event-loop turn and
// the painted Spendable, Unconfirmed and Pending texts are read: each is the
// cover, the old figure or the new figure. On the second turn of every adopt
// the wired save hook runs (as a merge about to post runs it) and the file
// it wrote is kept: every kept file must hold the whole book, and a wallet
// opened on it and followed must show the same Spendable as the wallet that
// was never interrupted.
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

const _pw = 'adopt-atomic-pass-1';
const _nanos = 200000000;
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
    const lanes = 6;
    final step = (n - have + lanes - 1) ~/ lanes;
    final parts = await Future.wait([
      for (var from = have; from < n; from += step) lane(from, from + step > n ? n : from + step),
    ]);
    for (final part in parts) {
      _notes.addAll(part);
    }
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

/// What a painter and a save read from the ledger at one step of an adopt.
class _Read {
  _Read(this.adopt, this.step, this.owned, this.planner, this.unconfirmed, this.change, this.saved, this.ready, this.inUs, this.outUs);
  final bool ready;
  final int inUs;
  final int outUs;
  final int adopt;
  final String step;
  final BigInt owned;
  final BigInt planner;
  final BigInt unconfirmed;
  final BigInt change;
  final int saved;
  @override
  String toString() => '$step owned=$owned planner=$planner unconfirmed=$unconfirmed change=$change saved=$saved ready=$ready';
}

/// One pumped frame: the texts on the screen.
class _Frame {
  _Frame(this.open, this.spend, this.unconfirmed, this.change);

  /// The adopts in flight when the frame was pumped.
  final List<int> open;
  final String? spend;
  final String? unconfirmed;
  final String? change;
}

String? _textOf(String key) {
  final found = find.byKey(Key(key), skipOffstage: false).evaluate();
  if (found.isEmpty) return null;
  final w = found.first.widget;
  return w is Text ? w.data : null;
}

Future<void> _run(WidgetTester tester, int count, {required bool reload, int mergeRounds = 0}) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(stopFollowService);
    addTearDown(() => debugAdoptStepSink = null);

    HttpOverrides.global = null;
    final dir = Directory.systemTemp.createTempSync('shear-adopt-atomic-');
    final session = ShearSession(store: File('${dir.path}/session.json'));
    final chain = BodyChain(tip: _tip0);
    final server = (await tester.runAsync(() => _serve(chain)))!;
    late final ShearLedger gui;
    ShearSession? session2;
    addTearDown(() async {
      await tester.runAsync(() async {
        await _persistLanded(session);
        if (session2 != null) await _persistLanded(session2);
        await server.close(force: true);
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
    });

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
      final notes = await _notesUpTo(count);
      for (final note in notes) {
        a.rememberNote(Map<String, dynamic>.from(note));
        sealedPool.addLive(note, note['height'] as int);
      }
      a.pinTestBook();
      sealedPool.bodyChain = chain;
      chain.bindClock(a);
      a.bindHeaderStore(verifiedHeaderStorePath(session.store.path));
      expect(await a.catchUpVerifiedChain(_tip0, fetch: chain.fetch), _tip0, reason: a.headerSyncError);
      a.noteLiveHeight(_tip0);
      a.settleTo(_tip0);
      a.scanToTip();
      a.recheckRestFrameSpendableNanos(_id.address, paymentCode: _id.paymentCode);
      if (mergeRounds > 0) {
        // Merge records pending, as a wallet of this size holds them (a real
        // round each, posted to the note-set double).
        final merges = await a.consolidateSpendableNotes(
          restFrame: _id.address,
          paymentCode: _id.paymentCode,
          spendSeed: _seed,
          allowPublicHttp: true,
          publicNode: false,
          maxRounds: mergeRounds,
        );
        expect(merges, greaterThan(0), reason: 'a merge round was made');
        expect(a.pendingMerges.length, merges, reason: 'merge records pending');
      }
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
        ..rememberedTxs = [for (final t in a.transactions) if (t.kind != 'sample') t.toJson()]
        ..answerPublicNode()
        ..closureSendMode = kClosureModeBare;
      await session.persist();
      await _persistLanded(session);
      final http = HttpClient()..idleTimeout = const Duration(milliseconds: 50);
      final pool = ShearPoolClient(baseUrl: 'http://127.0.0.1:${server.port}', http: http);
      gui = ShearLedger(pool: pool)..bindIdentity(_id);
      gui.autoConsolidate = false;
      gui.pinTestBook();
      chain.bindClock(gui);
      gui.bindHeaderStore(verifiedHeaderStorePath(session.store.path));
    });
    addTearDown(() => gui.pool?.close());

    // The reads at every step of every adopt, and the files a save wrote
    // on the second turn of each.
    var watched = gui;
    var watchedSession = session;
    final reads = <_Read>[];
    final frames = <_Frame>[];
    final midFiles = <int, Directory>{};
    final midCopied = <int, int>{};
    final saves = <Future<void>>[];
    // Adopts can overlap (a second follow comes back while the first is
    // reviving its rows): each is named by the ledger's own count.
    var adopt = 0;
    final open = <int>{};
    final turnOf = <int, int>{};
    Element? app;
    // A frame at every event-loop turn of an adopt: the loop starts in the
    // adopt's first step, so its first turn is queued before the adopt's own.
    Future<void> sampleFrames(Element shell) async {
      while (open.isNotEmpty) {
        await Future<void>.delayed(Duration.zero);
        if (open.isEmpty) break;
        shell.markNeedsBuild();
        await tester.pump();
        frames.add(_Frame(
          open.toList(),
          _textOf('continuum-spendable'),
          _textOf('continuum-unconfirmed'),
          _textOf('continuum-pending-change'),
        ));
      }
    }

    final samplers = <Future<void>>[];
    final firstAdopt = debugAdoptCount;
    debugAdoptStepSink = (step, seq) {
      final inUs = DateTime.now().microsecondsSinceEpoch;
      final n = seq - firstAdopt;
      if (step == 'start') {
        if (n > adopt) adopt = n;
        turnOf[n] = 0;
        final shell = app;
        if (open.isEmpty && shell != null && shell.mounted) {
          open.add(n);
          samplers.add(sampleFrames(shell));
        }
        open.add(n);
      }
      final turn = step == 'turn' ? turnOf[n] = (turnOf[n] ?? 0) + 1 : 0;
      if (step == 'swapped') {
        // Inside the one synchronous step (no frame, save or send runs
        // here): its time only, nothing read.
        reads.add(_Read(n, step, BigInt.zero, BigInt.zero, BigInt.zero, BigInt.zero, 0, false, inUs, DateTime.now().microsecondsSinceEpoch));
        return;
      }
      reads.add(_Read(
        n,
        step,
        watched.spendableOwnedNanos(_id.address, paymentCode: _id.paymentCode),
        watched.plannerSelectableNanos(_id.address, paymentCode: _id.paymentCode),
        watched.unconfirmedIncomingNanos(_id.address, paymentCode: _id.paymentCode),
        watched.unminedChangeNanos(_id.address, paymentCode: _id.paymentCode),
        watched.exportNotesForSession().length,
        watched.spendableFigureReady(_id.address, paymentCode: _id.paymentCode),
        inUs,
        DateTime.now().microsecondsSinceEpoch,
      ));
      if (step == 'turn' && turn == 2 && identical(watched, gui)) {
        // The save hook the app wired (a merge about to post, a send's change
        // key, a settled fork point all run it): copy now, write, keep the file.
        final persist = watched.durablePersist;
        if (persist != null) {
          final s = watchedSession;
          final done = persist();
          midCopied[n] = s.rememberedNotes.length;
          saves.add(done.then((_) {
            final to = Directory('${dir.path}/mid-$n')..createSync();
            s.store.copySync('${to.path}/session.json');
            final headers = File(verifiedHeaderStorePath(s.store.path));
            if (headers.existsSync()) headers.copySync(verifiedHeaderStorePath('${to.path}/session.json'));
            midFiles[n] = to;
          }));
        }
      }
      if (step == 'end') open.remove(n);
    };

    Future<void> atTip(ShearLedger l, int h) async {
      final until = DateTime.now().add(const Duration(minutes: 10));
      while (l.bookTip < h || l.bodyScanTo < h || open.isNotEmpty) {
        if (DateTime.now().isAfter(until)) break;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }

    await tester.pumpWidget(ShearWalletApp(key: const ValueKey('first'), session: session, ledger: gui, skipPoolSync: false));
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, _pw);
    final state = tester.state<ShearWalletAppState>(find.byType(ShearWalletApp));
    app = tester.element(find.byType(ShearWalletApp));

    // Adopt 1: login with the saved book.
    await tester.runAsync(() async {
      await state.unlockNow().timeout(const Duration(minutes: 10));
      await atTip(gui, _tip0);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await Future.wait(samplers);
      await Future.wait(saves);
      await _persistLanded(session);
    });
    expect(gui.bookTip, _tip0, reason: 'unlock follows to the tip: ${gui.headerSyncError} ${gui.bodyScanError}');
    expect(gui.bodyScanTo, _tip0, reason: gui.bodyScanError);
    expect(gui.notes.length, greaterThanOrEqualTo(count - 2 * mergeRounds - 2), reason: 'the saved notes are back');
    final loginAdopts = adopt;
    expect(loginAdopts, greaterThanOrEqualTo(1), reason: 'the login follow adopted a worker book');

    // Adopt 2: a catch-up follow of the open wallet (hand-off rows), then
    // adopt 3: the same the full way.
    var h = _tip0;
    for (final wireOff in [false, true]) {
      h += ShearLedger.kInPlaceMaxGap + 2;
      chain.extendTo(h);
      final before = adopt;
      await tester.runAsync(() async {
        chain.bindClock(gui);
        gui.followWireOff = wireOff;
        await state.onNodeTipNow(h).timeout(const Duration(minutes: 10));
        await atTip(gui, h);
        await Future<void>.delayed(const Duration(milliseconds: 200));
        await Future.wait(samplers);
        await Future.wait(saves);
        await _persistLanded(session);
      });
      expect(gui.bookTip, h, reason: 'catch-up to $h: ${gui.headerSyncError} ${gui.bodyScanError}');
      expect(gui.bodyScanTo, h, reason: gui.bodyScanError);
      expect(adopt, greaterThan(before), reason: 'the catch-up to $h (hand-off off: $wireOff) went the worker way ($debugLastFollowPath)');
    }
    debugAdoptStepSink = null;
    app = null;
    final truth = gui.spendableOwnedNanos(_id.address, paymentCode: _id.paymentCode);
    final truthPlanner = gui.plannerSelectableNanos(_id.address, paymentCode: _id.paymentCode);
    if (mergeRounds == 0) {
      expect(truth, BigInt.from(count) * BigInt.from(_nanos), reason: 'every note is Spendable at the tip');
      expect(truthPlanner, BigInt.from(count) * BigInt.from(_nanos), reason: 'a send can use every note');
    }

    // Every adopt: each read is the old or the new value; each frame paints
    // the cover, the old or the new figure.
    final violations = <String>[];
    var batched = 0, uncoveredFrames = 0, worstSliceUs = 0, worstSwapUs = 0;
    final firstOf = <int, _Read>{}, lastOf = <int, _Read>{};
    final fromIdx = <int, int>{}, toIdx = <int, int>{};
    for (var i = 0; i < reads.length; i++) {
      final r = reads[i];
      if (r.step == 'start') {
        firstOf[r.adopt] = r;
        fromIdx[r.adopt] = i;
      }
      if (r.step == 'end') {
        lastOf[r.adopt] = r;
        toIdx[r.adopt] = i;
      }
    }
    for (var n = 1; n <= adopt; n++) {
      expect(firstOf.containsKey(n) && lastOf.containsKey(n), isTrue, reason: 'adopt $n ran from its start to its end');
    }
    // What a reader may see while the adopts [of] are in flight: each one's
    // old book or its new one.
    List<_Read> edges(Iterable<int> of) => [
          for (final m in of) ...[firstOf[m]!, lastOf[m]!],
        ];
    List<int> openAt(int i) => [
          for (final m in fromIdx.keys)
            if (fromIdx[m]! <= i && i <= toIdx[m]!) m,
        ];
    for (var n = 1; n <= adopt; n++) {
      final all = [for (final r in reads) if (r.adopt == n) r];
      final mine = [for (final r in all) if (r.step != 'swapped') r];
      final first = firstOf[n]!, last = lastOf[n]!;
      final turns = mine.where((r) => r.step == 'turn').length;
      if (turns > 0) batched += 1;
      final swapAt = mine.where((r) => r.step == 'swap').toList();
      expect(swapAt.length, 1, reason: 'adopt $n has one swap step');
      final swapped = all.where((r) => r.step == 'swapped').toList();
      expect(swapped.length, 1, reason: 'adopt $n installed its book once');
      // The swap: the new tip, cursor and notes go in (the head installed,
      // the book cleared and filled). The rest of the step: the kept rows,
      // the merge records and the full Spendable function, as before.
      final swapUs = swapped.single.inUs - swapAt.single.outUs;
      final sliceUs = swapUs + (last.inUs - swapped.single.outUs);
      if (turns > 0 && swapUs > worstSwapUs) worstSwapUs = swapUs;
      if (turns > 0 && sliceUs > worstSliceUs) worstSliceUs = sliceUs;
      // ignore: avoid_print
      print('ADOPT_SLICE notes=$count adopt=$n turns=$turns swapMs=${(swapUs / 1000).toStringAsFixed(1)} '
          'wholeStepMs=${(sliceUs / 1000).toStringAsFixed(1)}');
      final inFrames = [for (final f in frames) if (f.open.contains(n)) f];
      // ignore: avoid_print
      print('ADOPT_ATOMIC adopt=$n turns=$turns frames=${inFrames.length} start[$first] end[$last] '
          'midCopied=${midCopied[n]} painted=${<String?>{for (final f in inFrames) f.spend}.toList()}');
      for (var i = 0; i < reads.length; i++) {
        final r = reads[i];
        if (r.adopt != n || r.step == 'swapped') continue;
        final ok = edges(openAt(i));
        if (!ok.any((e) => e.owned == r.owned)) violations.add('adopt $n ${r.step}: spendableOwned ${r.owned} (old ${first.owned}, new ${last.owned})');
        // The planner names 0 while the figure is not ready (the cover is on
        // the screen then); a figure it names is the old or the new one, and
        // while the figure is ready it is the painted one to the nano.
        final gated = !r.ready && r.planner == BigInt.zero;
        if (!gated && !ok.any((e) => e.planner == r.planner)) {
          violations.add('adopt $n ${r.step}: planner ${r.planner} (old ${first.planner}, new ${last.planner})');
        }
        if (r.ready && r.planner != r.owned) {
          violations.add('adopt $n ${r.step}: planner ${r.planner} is not the Spendable figure ${r.owned}');
        }
        if (!ok.any((e) => e.unconfirmed == r.unconfirmed)) violations.add('adopt $n ${r.step}: Unconfirmed ${r.unconfirmed}');
        if (!ok.any((e) => e.change == r.change)) violations.add('adopt $n ${r.step}: Pending ${r.change}');
        if (!ok.any((e) => e.saved == r.saved)) violations.add('adopt $n ${r.step}: a save would copy ${r.saved} notes (old ${first.saved}, new ${last.saved})');
      }
      final copied = midCopied[n];
      if (copied != null && !edges(fromIdx.keys).any((e) => e.saved == copied)) {
        violations.add('adopt $n: the save hook copied $copied notes (old ${first.saved}, new ${last.saved})');
      }
      if (turns > 0 && inFrames.length < turns) violations.add('adopt $n: ${inFrames.length} frames over $turns turns (a frame at every turn)');
      for (final f in inFrames) {
        final ok = edges(f.open);
        final spendOk = <String?>{
          kSpendableSyncing,
          for (final e in ok) spendableFigureText(sourceBlocked: false, ready: true, spendNanos: e.owned),
        };
        final unconfirmedOk = <String?>{
          null,
          for (final e in ok) 'Unconfirmed  ${sheText(e.unconfirmed)} SHE',
        };
        final changeOk = <String?>{
          null,
          for (final e in ok) 'Pending  ${sheText(e.change)} SHE',
        };
        if (f.spend != kSpendableSyncing && f.spend != null) uncoveredFrames += 1;
        if (!spendOk.contains(f.spend)) violations.add('adopt $n: a frame painted Spendable "${f.spend}" (allowed $spendOk)');
        if (!unconfirmedOk.contains(f.unconfirmed)) violations.add('adopt $n: a frame painted "${f.unconfirmed}"');
        if (!changeOk.contains(f.change)) violations.add('adopt $n: a frame painted "${f.change}"');
      }
    }
    // ignore: avoid_print
    print('ADOPT_ATOMIC adopts=$adopt batched=$batched loginAdopts=$loginAdopts uncoveredFramesInAdopts=$uncoveredFrames '
        'frames=${frames.length} midFiles=${midFiles.keys.toList()} violations=${violations.length} '
        'notes=$count worstSwapMs=${(worstSwapUs / 1000).toStringAsFixed(1)} worstWholeStepMs=${(worstSliceUs / 1000).toStringAsFixed(1)}');

    // Every file a save wrote during an adopt: the whole book, and a wallet
    // opened on it and followed shows the same Spendable.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 1)));
    await tester.pump(const Duration(seconds: 12));
    for (final n in midFiles.keys.toList()..sort()) {
      final store = File('${midFiles[n]!.path}/session.json');
      final probe = ShearSession(store: File('${midFiles[n]!.path}/probe.json'));
      store.copySync(probe.store.path);
      var onFile = -1;
      await tester.runAsync(() async {
        await probe.loadOrCreate();
        await probe.unlock(_pw);
        onFile = probe.rememberedNotes.length;
      });
      // ignore: avoid_print
      print('ADOPT_ATOMIC_FILE adopt=$n notesOnFile=$onFile bodyScanToOnFile=${probe.rememberedBodyScanTo}');
      // The whole book: the notes a save copies before the adopt or after it.
      final whole = <int>{firstOf[n]!.saved, lastOf[n]!.saved};
      if (!whole.contains(onFile)) violations.add('adopt $n: the file written during the adopt holds $onFile notes (the book holds $whole)');
    }
    expect(batched, greaterThanOrEqualTo(2), reason: 'adopts that yield were seen (login and a catch-up)');
    expect(midFiles, isNotEmpty, reason: 'a save ran during an adopt');
    if (!reload) {
      expect(violations, isEmpty, reason: violations.take(12).join('; '));
      return;
    }

    // The first such file, reloaded in the real shell and followed to the tip.
    final firstMid = (midFiles.keys.toList()..sort()).first;
    final s2 = ShearSession(store: File('${midFiles[firstMid]!.path}/session.json'));
    session2 = s2;
    late final ShearLedger gui2;
    await tester.runAsync(() async {
      final http = HttpClient()..idleTimeout = const Duration(milliseconds: 50);
      final pool = ShearPoolClient(baseUrl: 'http://127.0.0.1:${server.port}', http: http);
      gui2 = ShearLedger(pool: pool)..bindIdentity(_id);
      gui2.autoConsolidate = false;
      gui2.pinTestBook();
      chain.bindClock(gui2);
      gui2.bindHeaderStore(verifiedHeaderStorePath(s2.store.path));
    });
    addTearDown(() => gui2.pool?.close());
    watched = gui2;
    watchedSession = s2;
    await tester.pumpWidget(ShearWalletApp(key: const ValueKey('second'), session: s2, ledger: gui2, skipPoolSync: false));
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, _pw);
    final state2 = tester.state<ShearWalletAppState>(find.byType(ShearWalletApp));
    var atOpen = BigInt.from(-1);
    await tester.runAsync(() async {
      await state2.unlockNow().timeout(const Duration(minutes: 10));
      atOpen = gui2.spendableOwnedNanos(_id.address, paymentCode: _id.paymentCode);
      await atTip(gui2, h);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      // One more follow, as the next block brings.
      h += 1;
      chain.extendTo(h);
      chain.bindClock(gui2);
      await state2.onNodeTipNow(h).timeout(const Duration(minutes: 10));
      await atTip(gui2, h);
      await _persistLanded(s2);
    });
    final reloaded = gui2.spendableOwnedNanos(_id.address, paymentCode: _id.paymentCode);
    final reloadedPlanner = gui2.plannerSelectableNanos(_id.address, paymentCode: _id.paymentCode);
    // ignore: avoid_print
    print('ADOPT_ATOMIC_RELOAD file=mid-$firstMid notes=${gui2.notes.length} spendableAtOpen=$atOpen spendableAfterFollows=$reloaded '
        'planner=$reloadedPlanner truth=$truth tip=${gui2.bookTip} scanTo=${gui2.bodyScanTo}');
    if (reloaded != truth) violations.add('the wallet reloaded from the mid-adopt file shows $reloaded SHE after two follows; the uninterrupted wallet shows $truth');
    if (reloadedPlanner != truthPlanner) violations.add('the reloaded wallet can send $reloadedPlanner nanos; the uninterrupted wallet $truthPlanner');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 1)));
    await tester.pump(const Duration(seconds: 12));
    expect(violations, isEmpty, reason: violations.take(12).join('; '));
}

void main() {
  const long = Timeout(Duration(minutes: 60));
  testWidgets('an adopt is one step for every painter and every save, and a file saved during it reloads whole (real shell, 120 notes)',
      (t) => _run(t, 120, reload: true), timeout: long);
  testWidgets('the same at 400 notes with merge records', (t) => _run(t, 400, reload: false, mergeRounds: 3), timeout: long);
}
