// LAG-6 task B (owner rulings 24-25 Nov: an open, online wallet is at the tip
// on every client, the desktop and phone GUI included; 3 s is a hard fail cap,
// the target is instant; the wallet's own per-block processing is single-digit
// milliseconds and flat as notes, merges and height grow; the header check the
// owner kept is reported as its own line).
//
// The GUI's own path for a new tip, block by block: ShearWalletApp unlocked on
// a sealed session file (the follow worker walks and reads to the tip), then
// for each new block the tip handler the stream and the poll call
// (_onNodeTip -> _kickNotesForTip; at the tip the UI ledger follows the block
// itself, the header hash on the hash isolate beside the body). Short lane,
// no mining: real sealed notes (support/sealed_book.dart) and real checked
// headers over each new body (support/scanned_book.dart BodyChain), served
// over loopback HTTP as a node serves them. 16, 100, 400 and 1000 notes, each
// with merge records pending.
//
// Per block: reach = the new tip handed to the GUI -> checked tip and body
// scan on it; header = the header check of the block (headerCheck step: the
// hash on the hash isolate, the body read beside it); own = reach - header
// (the wallet's own processing, with the loopback reads). Asserted: reach
// within 3000 ms; the block followed in place (no worker follow); no wallet
// file key derivation; own p50 under [_ownP50Ms] at every size and its growth
// from 16 to 1000 notes under [_ownFlatMs]. Reported, flagged when over 16 ms:
// the longest single synchronous slice on the UI isolate while the block is
// followed (a 1 ms timer's longest late tick), to the tip and to the end of
// the GUI's follow step (which also copies the ledger for the save).
// One GUI_AT_TIP line per block and one GUI_AT_TIP_SIZE line per size.
//
// The header check is measured cold, as a wallet meets every new header: the
// fixture mines a new header in this process by trying nonces, and the hash
// library's key leaves the nonce out (shear_key, header bytes 4..112), so
// after mining its process-wide cache is still built for the header the
// wallet checks next and the check skips the cache build (about 100 ms
// instead of about 220 ms on two cores; the 16-note case, the first to mine,
// read 99 ms for that reason). One hash of an unrelated header moves the
// cache off that key before the block is handed to the GUI.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_closure.dart';
import 'package:shear_wallet/shear_hash.dart' show shearHashV3;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_vault_reward.dart' show hiddenChangeNote;

import 'support/sealed_book.dart';
import 'support/scanned_book.dart';

const _pw = 'gui-at-tip-pass-1';
const _nanos = 200000000;
const _capMs = 3000;
const _blocks = 8;
/// Owner target 2: the wallet's own per-block processing, single-digit ms.
const _ownP50Ms = 10;
/// Flat as notes grow: own p50 at any size within this of the 16-note one.
const _ownFlatMs = 4;
/// A frame at 60 Hz: a longer synchronous slice on the UI isolate is flagged.
const _sliceFlagMs = 16;
/// The served chain at unlock: notes sit at heights 1..8 (below the pin at
/// 11, under one FS-1 anchor), so this is past their confirmations.
const _tip0 = 30;

final ShearIdentity _id = createIdentity();
final Uint8List _seed = seedOf(_id);
String? _dest;
final List<Map<String, dynamic>> _notes = [];
final Map<int, int> _medianOwn = {};

/// Real sealed notes for [_dest], made in two isolates (each ~1 s of native
/// range proof and admit wrap), cached across sizes.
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

int _median(List<int> xs) => (List<int>.from(xs)..sort())[xs.length ~/ 2];

int _nanosOf(Map<String, dynamic> n) {
  final v = n['nanos'];
  if (v is int) return v;
  if (v is String) return int.tryParse(v) ?? 0;
  return 0;
}

int _intOf(Object? v) {
  if (v is int) return v;
  if (v is String) return int.tryParse(v) ?? 0;
  return 0;
}

/// Empty when the saved book matches a fresh export of the live ledger.
String _bookGap(List<Map<String, dynamic>> saved, List<Map<String, dynamic>> fresh) {
  if (saved.length != fresh.length) {
    return 'saved ${saved.length} notes vs ledger ${fresh.length}';
  }
  var nanosA = 0, nanosB = 0, spentA = 0, spentB = 0, heightA = 0, heightB = 0;
  for (final n in saved) {
    nanosA += _nanosOf(n);
    heightA += _intOf(n['height']);
    if (n['spent'] == true) spentA += 1;
  }
  for (final n in fresh) {
    nanosB += _nanosOf(n);
    heightB += _intOf(n['height']);
    if (n['spent'] == true) spentB += 1;
  }
  if (nanosA != nanosB) return 'saved nanos $nanosA vs ledger nanos $nanosB';
  if (spentA != spentB) return 'saved spent $spentA vs ledger spent $spentB';
  if (heightA != heightB) return 'saved heights $heightA vs ledger heights $heightB';
  return '';
}

Future<void> _atTip(WidgetTester tester, int count, int mergeRounds) async {
  tester.view.physicalSize = const Size(800, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(stopFollowService);

  // The UI ledger reads the node itself at the tip: real sockets.
  HttpOverrides.global = null;
  final dir = Directory.systemTemp.createTempSync('shear-gui-tip-');
  final session = ShearSession(store: File('${dir.path}/session.json'));
  final chain = BodyChain(tip: _tip0);
  final server = (await tester.runAsync(() => _serve(chain)))!;
  late final ShearLedger gui;
  addTearDown(() async {
    await tester.runAsync(() async {
      await _persistLanded(session);
      await server.close(force: true);
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
  });

  // The wallet as it was saved: the builder ledger holds the notes and makes
  // the merge records (a real round each, posted to the note-set double).
  var merges = 0;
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
    final setup = Stopwatch()..start();
    final notes = await _notesUpTo(count);
    final madeMs = setup.elapsedMilliseconds;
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
    final mergeSteps = <String, int>{};
    debugFollowStepSink = (s, us, more) => mergeSteps[s] = (mergeSteps[s] ?? 0) + us;
    if (mergeRounds > 0) {
      merges = await a.consolidateSpendableNotes(
        restFrame: _id.address,
        paymentCode: _id.paymentCode,
        spendSeed: _seed,
        allowPublicHttp: true,
        publicNode: false,
        maxRounds: mergeRounds,
      );
    }
    debugFollowStepSink = null;
    expect(a.pendingMerges.length, merges, reason: 'merge records pending');
    if (mergeRounds > 0) expect(merges, greaterThan(0), reason: 'a merge round was made');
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
    // ignore: avoid_print
    print('GUI_AT_TIP_SETUP notes=$count merges=$merges notesMadeMs=$madeMs setupMs=${setup.elapsedMilliseconds} '
        'fileBytes=${session.store.lengthSync()} '
        'selectPoolUs=${mergeSteps['merge.selectPool'] ?? 0} preSealUs=${mergeSteps['merge.preSeal'] ?? 0}');

    final http = HttpClient()..idleTimeout = const Duration(milliseconds: 50);
    final pool = ShearPoolClient(baseUrl: 'http://127.0.0.1:${server.port}', http: http);
    gui = ShearLedger(pool: pool)..bindIdentity(_id);
    gui.pinTestBook();
    chain.bindClock(gui);
    gui.bindHeaderStore(verifiedHeaderStorePath(session.store.path));
  });
  addTearDown(() => gui.pool?.close());

  await tester.pumpWidget(ShearWalletApp(session: session, ledger: gui, skipPoolSync: false));
  await tester.pump();
  await tester.enterText(find.byType(TextField).first, _pw);
  final state = tester.state<ShearWalletAppState>(find.byType(ShearWalletApp));
  await tester.runAsync(() async {
    await state.unlockNow().timeout(const Duration(minutes: 10));
    final until = DateTime.now().add(const Duration(minutes: 10));
    while (gui.bookTip < _tip0 || gui.bodyScanTo < _tip0) {
      if (DateTime.now().isAfter(until)) break;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await _persistLanded(session);
  });
  expect(gui.bookTip, _tip0, reason: 'unlock follows to the tip: ${gui.headerSyncError} ${gui.bodyScanError}');
  expect(gui.bodyScanTo, _tip0, reason: gui.bodyScanError);
  expect(gui.notes.length, greaterThanOrEqualTo(count - 2 * merges - 2), reason: 'the saved notes are back');

  final violations = <String>[];
  debugHeaderHashServiceInTests = true;
  addTearDown(() => debugHeaderHashServiceInTests = false);
  final reach = <int>[], own = <int>[], header = <int>[], arrival = <int>[], slice = <int>[], sliceAll = <int>[], settle = <int>[];
  final rememberPeaks = <int>[];
  for (var k = 1; k <= _blocks; k++) {
    final h = _tip0 + k;
    chain.extendTo(h);
    // Cold header check: the hash library's cache off the key of the header
    // the fixture may just have mined (see the top of this file).
    expect(shearHashV3(Uint8List(128)), isNotNull, reason: 'the hash library is loaded');
    final ui0 = ShearSession.debugKeyDerivations;
    final runs0 = debugCreditFollowRuns;
    final steps = <String, int>{};
    var reachMs = -1, followMs = -1, settleMs = -1, sliceToTip = 0, sliceToEnd = 0, callUs = 0;
    var rememberMax = 0, rememberCalls = 0;
    var bookGap = '';
    await tester.runAsync(() async {
      chain.bindClock(gui);
      debugFollowStepSink = (s, us, more) {
        steps[s] = (steps[s] ?? 0) + us;
        if (s == 'gui.rememberLedger') {
          rememberCalls += 1;
          if (us > rememberMax) rememberMax = us;
        }
      };
      // The UI isolate's longest synchronous slice: how late a 1 ms tick ran.
      var last = Stopwatch()..start();
      var worst = 0;
      final tick = Timer.periodic(const Duration(milliseconds: 1), (_) {
        final late = last.elapsedMicroseconds - 1000;
        if (late > worst) worst = late;
        last = Stopwatch()..start();
      });
      final sw = Stopwatch()..start();
      callUs = DateTime.now().microsecondsSinceEpoch;
      final tip = state.onNodeTipNow(h);
      while (sw.elapsedMilliseconds < 120000) {
        if (gui.bookTip >= h && gui.bodyScanTo >= h) {
          reachMs = sw.elapsedMilliseconds;
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      sliceToTip = worst;
      // The pass names the instant its checked tip and body scan were on the
      // block; the poll above sees it only once the isolate turns.
      if (debugInPlaceReachUs > callUs && reachMs >= 0) {
        reachMs = ((debugInPlaceReachUs - callUs) / 1000).round();
      }
      await tip;
      followMs = sw.elapsedMilliseconds;
      sliceToEnd = worst;
      tick.cancel();
      debugFollowStepSink = null;
      await _persistLanded(session);
      settleMs = sw.elapsedMilliseconds;
      bookGap = _bookGap(session.rememberedNotes, gui.exportNotesForSession());
    });
    final uiKeys = ShearSession.debugKeyDerivations - ui0;
    final workerRuns = debugCreditFollowRuns - runs0;
    final headerMs = ((steps['headerCheck'] ?? 0) / 1000).round();
    // Arrival (owner ruling 24 Nov 18:35Z, part a): the reads that bring the
    // block bytes in (the tip read with its header; a header read when the
    // tip did not carry it). The body read runs beside the header check.
    final arrivalMs = (((steps['statsRead'] ?? 0) + (steps['headerFetch'] ?? 0)) / 1000).round();
    final ownMs = reachMs < 0 ? 120000 : reachMs - headerMs - arrivalMs;
    steps['gui.toInPlace'] = debugInPlaceStartUs - callUs;
    final split = [for (final e in steps.entries) '${e.key}=${(e.value / 1000).toStringAsFixed(1)}'].join(' ');
    final row = 'notes=$count merges=$merges h=$h path=$debugLastFollowPath reachMs=$reachMs headerMs=$headerMs arrivalMs=$arrivalMs ownMs=$ownMs '
        'sliceToTipMs=${(sliceToTip / 1000).toStringAsFixed(1)} sliceToEndMs=${(sliceToEnd / 1000).toStringAsFixed(1)} '
        'followMs=$followMs settleMs=$settleMs workerRuns=$workerRuns uiKeyDerivations=$uiKeys '
        'fileBytes=${session.store.lengthSync()} rememberMaxUs=$rememberMax rememberCalls=$rememberCalls noteRev=${gui.sessionNoteRev} steps: $split'
        '${sliceToTip > _sliceFlagMs * 1000 || sliceToEnd > _sliceFlagMs * 1000 ? ' FLAG_SLICE_OVER_${_sliceFlagMs}MS' : ''}';
    // ignore: avoid_print
    print('GUI_AT_TIP $row');
    // The first block after unlock settles what the unlock left (the
    // worker's walk taken over, the merge records settled): reported, not
    // counted in the medians.
    if (k > 1) {
      reach.add(reachMs < 0 ? 120000 : reachMs);
      own.add(ownMs);
      header.add(headerMs);
      arrival.add(arrivalMs);
      slice.add(sliceToTip);
      sliceAll.add(sliceToEnd);
      settle.add(settleMs);
      rememberPeaks.add(rememberMax);
      if (bookGap.isNotEmpty) violations.add('h=$h $bookGap');
    }
    if (reachMs < 0 || reachMs > _capMs) violations.add('h=$h not at the tip within $_capMs ms ($reachMs)');
    if (uiKeys != 0) violations.add('h=$h UI key derivations $uiKeys');
    if (debugLastFollowPath != 'inPlace' || workerRuns != 0) violations.add('h=$h followed by $debugLastFollowPath ($workerRuns worker follows)');
  }
  int maxOf(List<int> xs) => xs.reduce((a, b) => a > b ? a : b);
  final ownMed = _median(own);
  _medianOwn[count] = ownMed;
  // ignore: avoid_print
  print('GUI_AT_TIP_SIZE notes=$count merges=$merges reachP50=${_median(reach)} reachMax=${maxOf(reach)} '
      'headerP50=${_median(header)} headerMax=${maxOf(header)} arrivalP50=${_median(arrival)} ownP50=$ownMed ownMax=${maxOf(own)} '
      'sliceToTipMaxMs=${(maxOf(slice) / 1000).toStringAsFixed(1)} sliceToEndMaxMs=${(maxOf(sliceAll) / 1000).toStringAsFixed(1)} '
      'rememberMaxUs=${rememberPeaks.isEmpty ? 0 : maxOf(rememberPeaks)} '
      'settleP50=${_median(settle)} settleMax=${maxOf(settle)}');
  if (ownMed >= _ownP50Ms) violations.add('own processing p50 $ownMed ms at $count notes (target under $_ownP50Ms)');
  final rememberPeak = rememberPeaks.isEmpty ? 0 : maxOf(rememberPeaks);
  if (rememberPeak >= 16000) {
    violations.add(
      'the session copy on the UI isolate peaked at $rememberPeak us at $count notes; a frame is 16000 us',
    );
  }
  final base = _medianOwn[16];
  if (count > 16 && base != null && ownMed > base + _ownFlatMs) {
    violations.add('own processing p50 $ownMed ms at $count notes vs $base ms at 16 (flat bound $_ownFlatMs ms)');
  }
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 1)));
  await tester.pump(const Duration(seconds: 12));
  expect(violations, isEmpty, reason: violations.join('; '));
}

void main() {
  const long = Timeout(Duration(minutes: 90));
  testWidgets('GUI path at the tip, 16 notes with merge records', (t) => _atTip(t, 16, 1), timeout: long);
  testWidgets('GUI path at the tip, 100 notes with merge records', (t) => _atTip(t, 100, 2), timeout: long);
  testWidgets('GUI path at the tip, 400 notes with merge records', (t) => _atTip(t, 400, 3), timeout: long);
  testWidgets('GUI path at the tip, 1000 notes with merge records', (t) => _atTip(t, 1000, 3), timeout: long);
}
