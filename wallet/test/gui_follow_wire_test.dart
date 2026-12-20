// LAG-6 hand-off on the GUI's own path for a new tip (ShearWalletApp
// unlocked on a sealed session file; for each new block the tip handler the
// stream and the poll call: _onNodeTip -> _kickNotesForTip -> _followCredits
// with the session path, the follow worker, the UI adopt, the ledger copy
// and the session save). Short lane, no mining: real sealed notes, real
// merge rounds and real checked headers over each new body, served over
// loopback HTTP as a node serves them (support/scanned_book.dart BodyChain).
//
// After unlock the follow worker does not open the wallet file again and
// derives no identity again, and the answer names the note rows the UI
// already holds instead of carrying the book.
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

const _pw = 'gui-wire-pass-1';
const _nanos = 200000000;
/// Note rows an answer may carry in full: an empty block changes none; a
/// mined merge round changes its inputs and adds its output.
const _carryBound = 12;
/// The served chain at unlock: notes sit at heights 1..8 (below the pin at
/// 11, under one FS-1 anchor), so this is past their confirmations.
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
  /// The merge rounds the saved wallet posted (their bodies as posted).
  final List<Map<String, dynamic>> posted = [];
  int merges = 0;

  /// One new tip through the GUI's handler; returns once the follow, the
  /// ledger copy and the session save are through.
  Future<void> tip(WidgetTester tester, int h) async {
    await tester.runAsync(() async {
      await state.onNodeTipNow(h);
      final until = DateTime.now().add(const Duration(minutes: 2));
      while ((gui.bookTip < h || gui.bodyScanTo < h) && DateTime.now().isBefore(until)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await _persistLanded(session);
    });
    expect(gui.bookTip, greaterThanOrEqualTo(h), reason: 'checked tip on the block: ${gui.headerSyncError} $debugLastFollowError');
    expect(gui.bodyScanTo, greaterThanOrEqualTo(h), reason: 'body scan on the block: ${gui.bodyScanError}');
  }

  String line(int h) => 'h=$h wire=$debugLastFollowWire resync=$debugLastFollowResync '
      'workerSessionOpens=$debugLastFollowSessionOpens workerIdentityBinds=$debugLastFollowIdentityBinds '
      'carried=$debugLastAdoptNotes named=$debugLastAdoptNamed error=$debugLastFollowError '
      'book=${gui.notes.length}/${gui.notes.where((n) => n['spent'] == true).length} '
      'spendable=${gui.spendableOwnedNanos(_id.address, paymentCode: _id.paymentCode)} merges=${gui.pendingMerges.length}';
}

Future<_Wallet> _open(WidgetTester tester, int count, int mergeRounds) async {
  tester.view.physicalSize = const Size(800, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(stopFollowService);
  final w = _Wallet();
  final dir = Directory.systemTemp.createTempSync('shear-gui-wire-');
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
    w.merges = await a.consolidateSpendableNotes(
      restFrame: _id.address,
      paymentCode: _id.paymentCode,
      spendSeed: _seed,
      allowPublicHttp: true,
      publicNode: false,
      maxRounds: mergeRounds,
    );
    expect(w.merges, greaterThan(0), reason: 'a merge round was made');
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
      ..rememberedTxs = [for (final t in a.transactions) if (t.kind != 'sample') t.toJson()]
      ..answerPublicNode()
      ..closureSendMode = kClosureModeBare;
    await session.persist();
    await _persistLanded(session);
    final http = HttpClient()..idleTimeout = const Duration(milliseconds: 50);
    final pool = ShearPoolClient(baseUrl: 'http://127.0.0.1:${server.port}', http: http);
    w.gui = ShearLedger(pool: pool)..bindIdentity(_id);
    w.gui.pinTestBook();
    w.chain.bindClock(w.gui);
    w.gui.bindHeaderStore(verifiedHeaderStorePath(session.store.path));
  });
  addTearDown(() => w.gui.pool?.close());
  await tester.pumpWidget(ShearWalletApp(session: session, ledger: w.gui, skipPoolSync: false));
  await tester.pump();
  await tester.enterText(find.byType(TextField).first, _pw);
  w.state = tester.state<ShearWalletAppState>(find.byType(ShearWalletApp));
  await tester.runAsync(() async {
    await w.state.unlockNow().timeout(const Duration(minutes: 10));
    final until = DateTime.now().add(const Duration(minutes: 10));
    while (w.gui.bookTip < _tip0 || w.gui.bodyScanTo < _tip0) {
      if (DateTime.now().isAfter(until)) break;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await _persistLanded(session);
  });
  expect(w.gui.bookTip, _tip0, reason: 'unlock follows to the tip: ${w.gui.headerSyncError} ${w.gui.bodyScanError}');
  expect(w.gui.bodyScanTo, _tip0, reason: w.gui.bodyScanError);
  return w;
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 1)));
  await tester.pump(const Duration(seconds: 12));
}

void main() {
  const long = Timeout(Duration(minutes: 30));

  testWidgets('LAG-6 hand-off: after unlock a follow opens no wallet file, derives no identity and names the rows the UI holds', (tester) async {
    final w = await _open(tester, 60, 2);
    final violations = <String>[];
    for (var k = 1; k <= 5; k++) {
      final h = _tip0 + k;
      w.chain.extendTo(h);
      await w.tip(tester, h);
      // ignore: avoid_print
      print('GUI_WIRE ${w.line(h)}');
      if (debugLastFollowSessionOpens != 0) violations.add('h=$h worker session opens $debugLastFollowSessionOpens');
      if (debugLastFollowIdentityBinds != 0) violations.add('h=$h worker identity binds $debugLastFollowIdentityBinds');
      // The first follow after unlock carries each row once more, in the
      // form the worker's ledger holds it; from then on only changes travel.
      if (k > 1 && debugLastAdoptNotes > _carryBound) violations.add('h=$h the answer carried $debugLastAdoptNotes note rows');
    }
    await _close(tester);
    expect(violations, isEmpty, reason: violations.join('; '));
  }, timeout: long);

  // --- hand-off checks
  testWidgets('LAG-6 hand-off: named rows equal the full hand-off at every block, through mined merge rounds and a reorg', (tester) async {
    addTearDown(() => debugFollowWireCheck = false);
    final w = await _open(tester, 60, 2);
    expect(w.posted.length, greaterThanOrEqualTo(2), reason: 'two merge rounds were posted');
    // Check mode: the worker also opens the wallet file and fails the follow
    // unless the book the request carried is the book it reads there, and
    // the UI fails it unless the rows the answer named are the whole book
    // the answer also carried.
    debugFollowWireCheck = true;
    final resyncs0 = debugFollowResyncs;
    final lines = <String>[];
    Future<void> block(int k, void Function(int h) serve) async {
      final h = _tip0 + k;
      serve(h);
      await w.tip(tester, h);
      lines.add(w.line(h));
      // ignore: avoid_print
      print('GUI_WIRE_CHECK ${lines.last}');
      expect(w.gui.spendableReadFailed, isFalse, reason: 'the follow came back: ${lines.last}');
      expect(debugLastFollowWire, isTrue, reason: 'the follow named rows: ${lines.last}');
      expect(debugLastFollowResync, isFalse, reason: lines.last);
    }

    final notes0 = w.gui.notes.length;
    await block(1, w.chain.extendTo);
    // A merge round is mined: its inputs are spent, its output is a new note.
    await block(2, (h) => w.chain.mineSpend(h, w.posted[0]));
    await block(3, w.chain.extendTo);
    // The block with the round is replaced by a longer empty branch.
    await block(4, (h) => w.chain.reorgFrom(h - 2, newTip: h));
    await block(5, (h) => w.chain.mineSpend(h, w.posted[0]));
    await block(6, (h) => w.chain.mineSpend(h, w.posted[1]));
    await block(7, w.chain.extendTo);
    expect(debugFollowResyncs, resyncs0, reason: 'no follow fell back');
    expect(lines.map((l) => l.split(' book=').last).toSet().length, greaterThan(2), reason: 'the book changed over the run (was $notes0 notes): $lines');
    await _close(tester);
  }, timeout: long);

  testWidgets('LAG-6 hand-off: a worker without the rows, and kept rows that differ, make the follow run the full way once and reach the same tip', (tester) async {
    final w = await _open(tester, 30, 1);
    Future<void> block(int k) async {
      final h = _tip0 + k;
      w.chain.extendTo(h);
      await w.tip(tester, h);
      // ignore: avoid_print
      print('GUI_WIRE_FALLBACK ${w.line(h)}');
    }

    await block(1);
    await block(2);
    expect(debugLastFollowWire, isTrue);
    expect(debugLastFollowResync, isFalse);
    final spendable = w.gui.spendableOwnedNanos(_id.address, paymentCode: _id.paymentCode);
    final count = w.gui.notes.length;

    // The worker holds no rows of this ledger (as a new worker would not).
    debugDropFollowWorkerKept();
    var resyncs = debugFollowResyncs;
    await block(3);
    expect(debugFollowResyncs, resyncs + 1, reason: 'the follow ran again the full way');
    expect(debugLastFollowSessionOpens, 1, reason: 'the full way opens the wallet file');
    expect(w.gui.notes.length, count);
    expect(w.gui.spendableOwnedNanos(_id.address, paymentCode: _id.paymentCode), spendable);
    await block(4);
    expect(debugLastFollowWire, isTrue, reason: 'the hand-off names rows again');
    expect(debugLastFollowResync, isFalse);
    expect(debugLastFollowSessionOpens, 0);

    // This ledger comes to hold another row under a kept key: the digest of
    // the worker's rows is not this side's, and nothing of them is adopted.
    expect(w.gui.debugFollowWire!.debugCorruptFirst('verified', false), isTrue);
    resyncs = debugFollowResyncs;
    await block(5);
    expect(debugFollowResyncs, resyncs + 1, reason: 'a digest that differs falls back');
    expect(w.gui.notes.length, count);
    expect(w.gui.notes.where((n) => n['verified'] != true), isEmpty, reason: 'the row that differed was not adopted');
    expect(w.gui.spendableOwnedNanos(_id.address, paymentCode: _id.paymentCode), spendable);
    await block(6);
    expect(debugLastFollowWire, isTrue);
    expect(debugLastFollowResync, isFalse);
    await _close(tester);
  }, timeout: long);
}
