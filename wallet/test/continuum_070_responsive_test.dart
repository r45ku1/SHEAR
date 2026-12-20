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
import 'package:shear_wallet/shear_fs1.dart' show fs1ReadyHeight;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_note.dart';
import 'package:shear_wallet/shear_read_open.dart';
import 'package:shear_wallet/shear_read_sync.dart';
import 'package:shear_wallet/shear_ristretto.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_theme.dart';
import 'package:shear_wallet/shear_admit_ffi.dart' show AdmitNative;

import 'support/scanned_book.dart';

void main() {
  test('blockInfo returns the node block body off the UI isolate', () async {
    final ui = identityHashCode(Isolate.current).toString();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode(_blockBody));
      await req.response.close();
    });
    final sync = ShearReadSync(
      seeds: ['http://127.0.0.1:${server.port}'],
      http: _RealHttpOverrides().createHttpClient(null)
        ..connectionTimeout = const Duration(seconds: 2),
      jitter: Duration.zero,
    );
    sync.liveBase = 'http://127.0.0.1:${server.port}';
    final got = await sync.blockInfo(7);
    expect(got, isNotNull);
    expect(got!['height'], 7);
    expect(got['header'], _blockBody['header']);
    expect(got['txs'], isA<List>());
    expect((got['txs'] as List), isNotEmpty);
    expect(debugNodeJsonOffIsolateStamp, isNotEmpty);
    expect(debugNodeJsonOffIsolateStamp, isNot(ui));
  });

  test('applyReadPageOffUi opens a block off the UI isolate', () async {
    final ui = identityHashCode(Isolate.current).toString();
    final sync = ShearReadSync(
      seeds: const ['http://127.0.0.1:9'],
      jitter: Duration.zero,
    );
    final opened = await sync.applyReadPageOffUi(
      pageBlocks: [_blockBody],
      liveTip: 7,
    );
    expect(opened.liveTip, 7);
    expect(debugReadProofOffIsolateStamp, isNotEmpty);
    expect(debugReadProofOffIsolateStamp, isNot(ui));
  });

  testWidgets(
    'load, node log, block populate, and block info leave a frame free',
    (tester) async {
      final ui = identityHashCode(Isolate.current).toString();
      final dir = Directory.systemTemp.createTempSync('c070-ui-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      await tester.pumpWidget(const SizedBox());
      final store = File('${dir.path}/session.json');
      store.writeAsStringSync('   ');
      final session = ShearSession(store: store);
      var loadFrame = false;
      final load = tester.runAsync(() => session.loadOrCreate());
      tester.binding.addPostFrameCallback((_) => loadFrame = true);
      tester.binding.scheduleFrame();
      await tester.pump();
      expect(loadFrame, isTrue);
      await load.timeout(const Duration(seconds: 20));
      expect(debugSessionLoadStamp, isNotEmpty);
      expect(debugSessionLoadStamp, isNot(ui));
      expect(tester.takeException(), isNull);

      final live = ShearSession(store: File('${dir.path}/live.json'));
      await tester
          .runAsync(() async {
            await live.loadOrCreate();
            await live.setPassword('test-pass-1');
          })
          .timeout(const Duration(seconds: 40));
      final ledger = ShearLedger()..bindIdentity(live.identity!);
      await tester.pumpWidget(
        ShearWalletApp(
          session: live,
          ledger: ledger,
          startUnlocked: true,
          skipPoolSync: true,
          hostAndroid: true,
        ),
      );
      await tester.pump();
      final state = tester.state<ShearWalletAppState>(
        find.byType(ShearWalletApp),
      );
      final lines = <String>[
        'status height=6 peers=1 ibd=false magic=shear-testnet-v11',
        'status height=7 peers=0 ibd=false magic=shear-testnet-v11',
      ];
      var logFrame = false;
      final follow = tester.runAsync(() => state.followNodeLog(lines));
      tester.binding.addPostFrameCallback((_) => logFrame = true);
      tester.binding.scheduleFrame();
      await tester.pump();
      expect(logFrame, isTrue);
      await follow.timeout(const Duration(seconds: 20));
      expect(state.sidecar.reportedHeight, 7);
      expect(state.sidecar.reportedIbd, isFalse);
      expect(state.sidecar.log.join('\n'), contains('height=7'));
      expect(debugNodeLogOffIsolateStamp, isNotEmpty);
      expect(debugNodeLogOffIsolateStamp, isNot(ui));
      expect(tester.takeException(), isNull);

      final sync = ShearReadSync(
        seeds: const ['http://127.0.0.1:9'],
        http: _BlockClient(jsonEncode(_blockBody)),
        jitter: Duration.zero,
      );
      sync.liveBase = 'http://127.0.0.1:9';
      var infoFrame = false;
      final info = tester.runAsync(() => sync.blockInfo(7));
      tester.binding.addPostFrameCallback((_) => infoFrame = true);
      tester.binding.scheduleFrame();
      await tester.pump();
      expect(infoFrame, isTrue);
      final got = await info;
      expect(got, isNotNull);
      expect(got!['height'], 7);
      expect(got['header'], _blockBody['header']);
      expect(got['txs'], isA<List>());
      expect((got['txs'] as List), isNotEmpty);
      expect(debugNodeJsonOffIsolateStamp, isNotEmpty);
      expect(debugNodeJsonOffIsolateStamp, isNot(ui));
      expect(tester.takeException(), isNull);

      var popFrame = false;
      final pop = tester.runAsync(
        () => sync.applyReadPageOffUi(pageBlocks: [got], liveTip: 7),
      );
      tester.binding.addPostFrameCallback((_) => popFrame = true);
      tester.binding.scheduleFrame();
      await tester.pump();
      expect(popFrame, isTrue);
      final opened = await pop;
      expect(opened, isNotNull);
      expect(opened!.liveTip, 7);
      expect(debugReadProofOffIsolateStamp, isNotEmpty);
      expect(debugReadProofOffIsolateStamp, isNot(ui));
      expect(tester.takeException(), isNull);
    },
    timeout: const Timeout(Duration(seconds: 40)),
  );

  testWidgets(
    'unlock paints a responding shell before the credit read finishes',
    (tester) async {
      final gate = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      // Bind in the real zone. A listen() from the test body parks the notes
      // handler on a fake timer, so the credit await never finishes.
      final server = await tester.runAsync(() async {
        final bound = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        bound.listen((req) async {
          if (req.uri.path.contains('notes')) {
            try {
              await gate.future.timeout(const Duration(seconds: 20));
            } catch (_) {}
          }
          req.response.headers.contentType = ContentType.json;
          final path = req.uri.path;
          if (path.contains('notes')) {
            req.response.write('{"ok":true,"notes":[]}');
          } else if (path.contains('balance')) {
            req.response.write('{"ok":true,"balance":0}');
          } else {
            req.response.write(
              '{"ok":true,"height":4,"magic":"shear-testnet-v11","network":"shear-testnet-v11"}',
            );
          }
          await req.response.close();
        });
        return bound;
      });
      expect(server, isNotNull);
      addTearDown(() => server!.close(force: true));
      final dir = Directory.systemTemp.createTempSync('c070-respond-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final session = ShearSession(store: File('${dir.path}/session.json'));
      await tester.runAsync(() async {
        await session.loadOrCreate();
        // Connect bare reads a public node only after the IP choice (22 Oct).
        // R01c (docs/R01c-DESIGN.md 5.7): "an upgrade that carries the old public
        // consent: the same dialog, once". The warning is its own answer.
        session.answerPublicNode();
        await session.setPassword('test-pass-1');
      });
      final ledger = ShearLedger(
        pool: ShearPoolClient(baseUrl: 'http://127.0.0.1:${server!.port}'),
      );
      await tester.pumpWidget(
        ShearWalletApp(
          session: session,
          ledger: ledger,
          skipPoolSync: false,
          hostAndroid: true,
        ),
      );
      await tester.pump();
      await tester.enterText(find.byType(TextField).first, 'test-pass-1');
      final state = tester.state<ShearWalletAppState>(
        find.byType(ShearWalletApp),
      );
      // One runAsync. A second call is denied, and a fake timer never elapses
      // while this follow is still waiting on the notes gate.
      await tester.runAsync(() async {
        final unlock = state.unlockNow();
        final deadline = DateTime.now().add(const Duration(seconds: 20));
        while (!state.unlocked && DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(state.unlocked, isTrue);
        final binding = tester.binding;
        if (binding.hasScheduledFrame) {
          binding.handleBeginFrame(Duration.zero);
          binding.handleDrawFrame();
        }
        expect(find.byKey(const Key('continuum-loading')), findsOneWidget);
        expect(find.text('Loading'), findsOneWidget);
        expect(find.byKey(const Key('continuum-spendable')), findsNothing);
        expect(find.byKey(const Key('wallet-block-height')), findsNothing);
        expect(find.byKey(const Key('continuum-empty-honesty')), findsNothing);
        expect(find.text('p2P Node'), findsNothing);
        expect(find.text('Full Node'), findsNothing);
        expect(find.byKey(const Key('android-banner-theme')), findsNothing);
        expect(debugCreditFollowRuns, 0);
        if (!gate.isCompleted) gate.complete();
        try {
          await unlock.timeout(const Duration(seconds: 15));
        } catch (_) {
          // A notes handler that missed the gate must not keep the follow open.
          await server!.close(force: true);
          await unlock.timeout(const Duration(seconds: 15));
        }
      });
      // Dispose before the post-frame accrual timer. A pump while the shell is
      // still mounted schedules that timer and the test ends with it pending.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );

  // R01c (docs/R01c-DESIGN.md 5.1): the notes route is removed; "Notes,
  // balances and history then have one source, the proven-body scan". The
  // fee notes are mined in proven bodies above the book's pin (a mature one
  // at pin + 1, a young one at the tip, inside the confirmation floor, with a
  // `{v}`-only row beside it), and the read the test holds is R01c's first
  // chain read of the unlock follow (`/stats`), as the notes read was.
  testWidgets(
    'a frame pumps during the fee note read and the ready fee is that coin',
    (tester) async {
      final ui = identityHashCode(Isolate.current).toString();
      final feeNanos =
          kBlockPotUnits.toInt() * kPoolFeeBps ~/ 10000;
      final feeUnits = BigInt.from(feeNanos);
      // The credit worker blocks on this request until this test answers it.
      // A Completer completed from the listen callback does not wake runAsync.
      HttpRequest? heldRead;
      final dir = Directory.systemTemp.createTempSync('c070-fee-frame-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final session = ShearSession(store: File('${dir.path}/session.json'));
      final hits = <String>[];
      final minedAt = kTestBookPinHeight + 1;
      final tip = _readyTip(minedAt);
      late final BodyChain chain;
      await tester.runAsync(() async {
        await session.loadOrCreate();
        // Connect bare reads a public node only after the IP choice (22 Oct).
        // R01c (docs/R01c-DESIGN.md 5.7): "an upgrade that carries the old public
        // consent: the same dialog, once". The warning is its own answer.
        session.answerPublicNode();
        await session.setPassword('test-pass-1');
        final bound = ShearLedger()..bindIdentity(session.identity!);
        final dest = bound
            .syncDests(
              session.identity!.address,
              paymentCode: session.identity!.paymentCode,
            )
            .first;
        // The tip row is inside the confirmation floor. The older fee is the
        // coin a send can draw.
        chain = BodyChain(tip: tip)
          ..addRow(minedAt, {
            'coinbase': true,
            'vout': [_poolFeeRow(dest, bound.spendSeed!)],
          })
          ..addRow(tip, {
            'coinbase': true,
            'vout': [
              _poolFeeRow(dest, bound.spendSeed!),
              {
                'kind': 'pool-fee',
                'valueProof': {'v': 50 * kUnitsPerShe},
              },
            ],
          });
      });
      final server = await tester.runAsync(() async {
        final bound = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        bound.listen((req) async {
          hits.add(req.uri.path);
          try {
            final path = req.uri.path;
            // Leave the first chain read open. Awaiting a completer inside
            // this callback parks the write on a fake-async microtask, which
            // does not run while runAsync is waiting on the credit worker. The
            // test answers it from that real zone after it has drawn a frame.
            if (heldRead == null && (path == '/stats' || path == '/api/stats')) {
              heldRead = req;
              return;
            }
            if (await answerChainRead(chain, req)) return;
            req.response.headers.contentType = ContentType.json;
            if (path.contains('balance')) {
              req.response.write('{"ok":true,"balance":40}');
            } else {
              req.response.statusCode = 404;
              req.response.write('{"ok":false}');
            }
            await req.response.close();
          } catch (e) {
            hits.add('err:$e');
          }
        });
        return bound;
      });
      expect(server, isNotNull);
      addTearDown(() => server!.close(force: true));
      debugScanIsolateStamp = '';
      final ledger = ShearLedger(
        pool: ShearPoolClient(baseUrl: 'http://127.0.0.1:${server!.port}'),
      );
      // Spendable counts depth from the verified tip (#125): the book is
      // pinned and verifies the served headers above the pin itself.
      ledger.pinTestBook();
      chain.bindClock(ledger);
      await tester.pumpWidget(
        ShearWalletApp(
          session: session,
          ledger: ledger,
          skipPoolSync: false,
          hostAndroid: true,
        ),
      );
      await tester.pump();
      await tester.enterText(find.byType(TextField).first, 'test-pass-1');
      final state = tester.state<ShearWalletAppState>(
        find.byType(ShearWalletApp),
      );
      String? spendText;
      var timedOut = false;
      await tester.runAsync(() async {
        final unlock = state.unlockNow();
        final deadline = DateTime.now().add(const Duration(seconds: 20));
        while (heldRead == null && DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        final readReq = heldRead;
        if (readReq == null) {
          hits.add('no-chain-read');
          return;
        }
        expect(state.unlocked, isTrue);
        final binding = tester.binding;
        var frameDuringRead = false;
        binding.addPostFrameCallback((_) => frameDuringRead = true);
        binding.scheduleFrame();
        if (binding.hasScheduledFrame) {
          binding.handleBeginFrame(Duration.zero);
          binding.handleDrawFrame();
        }
        expect(frameDuringRead, isTrue);
        expect(find.byKey(const Key('continuum-loading')), findsOneWidget);
        expect(find.text('0 SHE'), findsNothing);
        await answerChainRead(chain, readReq);
        hits.add('read-closed');
        try {
          await unlock.timeout(const Duration(seconds: 60));
        } catch (_) {
          timedOut = true;
        }
        binding.scheduleFrame();
        if (binding.hasScheduledFrame) {
          binding.handleBeginFrame(const Duration(milliseconds: 16));
          binding.handleDrawFrame();
        }
        final painted = find.byKey(const Key('continuum-spendable'));
        if (painted.evaluate().isNotEmpty) {
          spendText = tester.widget<Text>(painted).data;
        } else {
          hits.add('no-spendable-widget');
        }
      });
      final who = session.identity!;
      expect(
        spendText,
        '${sheText(feeUnits)} SHE',
        reason:
            'timedOut=$timedOut sealed=${ledger.sealedHeight} '
            'ready=${ledger.spendableFigureReady(who.address, paymentCode: who.paymentCode)} '
            'fail=${ledger.spendableReadFailed} err=$debugCollateError '
            'scanErr=${ledger.bodyScanError} scanTo=${ledger.bodyScanTo} '
            'kind=$debugCreditFollowKind scan=$debugScanIsolateStamp '
            'follow=$debugCreditFollowStamp owned=${ledger.spendableOwnedNanos(who.address, paymentCode: who.paymentCode)} '
            'notes=${ledger.notes.length} hits=$hits',
      );
      expect(spendText, isNot('0 SHE'));
      expect(spendText, isNot('${sheText(feeUnits * BigInt.two)} SHE'));
      expect(feeUnits, isNot(BigInt.zero));
      expect(ledger.sealedHeight, tip);
      expect(
        ledger.spendableOwnedNanos(
          session.identity!.address,
          paymentCode: session.identity!.paymentCode,
        ),
        feeUnits,
      );
      expect(
        ledger.unconfirmedIncomingNanos(
          session.identity!.address,
          paymentCode: session.identity!.paymentCode,
        ),
        feeUnits,
      );
      expect(debugScanIsolateStamp, isNotEmpty);
      expect(debugScanIsolateStamp, isNot(ui));
      expect(debugCreditFollowStamp, isNot(ui));
      // The follow's own save may still be in flight: it lands before this
      // test removes the wallet folder.
      await tester.runAsync(() => sessionSavesLanded(session));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
    timeout: const Timeout(Duration(seconds: 240)),
  );

  // R01c 5.1, as above: the restored book holds the mature fee from an
  // earlier scan (its body at or below the pin, proven then); the chain the
  // node serves runs above the pin to the tip, with the `{v}`-only row in the
  // tip block. The held read is R01c's first chain read of the follow.
  testWidgets(
    'a restored fee wallet stays on Syncing until the first chain read returns',
    (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final ui = identityHashCode(Isolate.current).toString();
      final feeNanos =
          kBlockPotUnits.toInt() * kPoolFeeBps ~/ 10000;
      final feeUnits = BigInt.from(feeNanos);
      HttpRequest? heldRead;
      final dir = Directory.systemTemp.createTempSync('c070-restored-frame-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final session = ShearSession(store: File('${dir.path}/session.json'));
      final hits = <String>[];
      final minedAt = kTestBookPinHeight + 1;
      final tip = _readyTip(minedAt);
      late final BodyChain chain;
      await tester.runAsync(() async {
        await session.loadOrCreate();
        // Connect bare reads a public node only after the IP choice (22 Oct).
        // R01c (docs/R01c-DESIGN.md 5.7): "an upgrade that carries the old public
        // consent: the same dialog, once". The warning is its own answer.
        session.answerPublicNode();
        await session.setPassword('test-pass-1');
        final who = session.identity!;
        final bound = ShearLedger()..bindIdentity(who);
        final dest = bound.homeDest(who.address, paymentCode: who.paymentCode);
        final seed = bound.spendSeed!;
        // The spendable fee is this chain row. The file copy below is unstamped.
        // A reread starts at block 1, so the host must serve headers that
        // link up to this chain's own checkpoint. The fee rows stay above it.
        chain = BodyChain.fromGenesis(pinHeight: kTestBookPinHeight, tip: tip)
          ..addRow(minedAt, {
            'coinbase': true,
            'vout': [_poolFeeRow(dest, seed)],
          })
          ..addRow(tip, {
            'coinbase': true,
            'vout': [
              _poolFeeRow(dest, seed),
              {
                'kind': 'pool-fee',
                'valueProof': {'v': 50 * kUnitsPerShe},
              },
            ],
          });
        final mature = _poolFeeWire(dest, seed, height: 1);
        final opened = scanSealedWire({
          'vouts': [mature],
          'dests': [dest],
          'dest': dest,
          'spendSeed': seed,
        });
        final rows = (opened['notes'] as List).whereType<Map>();
        expect(rows, isNotEmpty);
        for (final row in rows) {
          // At or below the pin: proven by the earlier scan that found it.
          bound.rememberNote(Map<String, dynamic>.from(row)..['bodyProven'] = true);
        }
        bound.restoreSealedTip(tip);
        session.rememberedSealedHeight = tip;
        session.rememberedNotesCovered = tip;
        session.rememberedNotes = bound.exportNotesForSession();
        session.rememberedOpenedProofs = bound.exportOpenedProofs();
        session.rememberedDests = [dest];
        expect(session.rememberedNotes, isNotEmpty);
        await session.persist();
      });
      final server = await tester.runAsync(() async {
        final bound = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        bound.listen((req) async {
          hits.add(req.uri.path);
          try {
            final path = req.uri.path;
            if (heldRead == null && (path == '/stats' || path == '/api/stats')) {
              heldRead = req;
              return;
            }
            if (await answerChainRead(chain, req)) return;
            req.response.headers.contentType = ContentType.json;
            if (path.contains('balance')) {
              req.response.write('{"ok":true,"balance":40}');
            } else {
              req.response.statusCode = 404;
              req.response.write('{"ok":false}');
            }
            await req.response.close();
          } catch (e) {
            hits.add('err:$e');
          }
        });
        return bound;
      });
      expect(server, isNotNull);
      addTearDown(() => server!.close(force: true));
      debugScanIsolateStamp = '';
      final ledger = ShearLedger(
        pool: ShearPoolClient(baseUrl: 'http://127.0.0.1:${server!.port}'),
      );
      // Spendable counts depth from the verified tip (#125): the book is
      // pinned and verifies the served headers above the pin itself.
      // This chain's checkpoint, not the shared test pin: the headers below
      // it hash to this pin. A reread proves those links from block 1.
      ledger.installCheckpoint(chain.pin, storePath: verifiedHeaderStorePath(dir.path));
      chain.bindClock(ledger);
      await tester.pumpWidget(
        ShearWalletApp(
          session: session,
          ledger: ledger,
          skipPoolSync: false,
          hostAndroid: true,
        ),
      );
      await tester.pump();
      await tester.enterText(find.byType(TextField).first, 'test-pass-1');
      final state = tester.state<ShearWalletAppState>(
        find.byType(ShearWalletApp),
      );
      String? spendDuring;
      String? spendAfter;
      var timedOut = false;
      await tester.runAsync(() async {
        final unlock = state.unlockNow();
        final deadline = DateTime.now().add(const Duration(seconds: 25));
        while (heldRead == null && DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        final readReq = heldRead;
        if (readReq == null) {
          hits.add('no-chain-read');
          return;
        }
        expect(state.unlocked, isTrue);
        final binding = tester.binding;
        var frameDuringRead = false;
        binding.addPostFrameCallback((_) => frameDuringRead = true);
        binding.scheduleFrame();
        if (binding.hasScheduledFrame) {
          binding.handleBeginFrame(Duration.zero);
          binding.handleDrawFrame();
        }
        expect(frameDuringRead, isTrue);
        expect(find.text('not connected'), findsOneWidget);
        // W46 (FUX P3-3, follows the W46 fix): not connected, so the saved tip
        // is not shown as a live height.
        expect(find.text('height $tip'), findsNothing);
        expect(find.byKey(const Key('android-banner-theme')), findsNothing);
        expect(find.byKey(const Key('wallet-block-height')), findsNothing);
        expect(find.byKey(const Key('continuum-loading')), findsNothing);
        expect(find.text('0 SHE'), findsNothing);
        expect(find.text('p2P Node'), findsNothing);
        expect(find.text('Full Node'), findsNothing);
        final during = find.byKey(const Key('continuum-spendable'));
        expect(during, findsOneWidget);
        spendDuring = tester.widget<Text>(during).data;
        await answerChainRead(chain, readReq);
        hits.add('read-closed');
        try {
          await unlock.timeout(const Duration(seconds: 60));
        } catch (_) {
          timedOut = true;
        }
        binding.scheduleFrame();
        if (binding.hasScheduledFrame) {
          binding.handleBeginFrame(const Duration(milliseconds: 16));
          binding.handleDrawFrame();
        }
        final painted = find.byKey(const Key('continuum-spendable'));
        if (painted.evaluate().isNotEmpty) {
          spendAfter = tester.widget<Text>(painted).data;
        } else {
          hits.add('no-spendable-widget');
        }
      });
      final who = session.identity!;
      final reason =
          'timedOut=$timedOut sealed=${ledger.sealedHeight} '
          'restored=${ledger.restoredBook} '
          'ready=${ledger.spendableFigureReady(who.address, paymentCode: who.paymentCode)} '
          'fail=${ledger.spendableReadFailed} err=$debugCollateError '
          'scanErr=${ledger.bodyScanError} scanTo=${ledger.bodyScanTo} '
          'kind=$debugCreditFollowKind scan=$debugScanIsolateStamp '
          'follow=$debugCreditFollowStamp owned=${ledger.spendableOwnedNanos(who.address, paymentCode: who.paymentCode)} '
          'notes=${ledger.notes.length} hits=$hits';
      expect(spendDuring, kSpendableSyncing, reason: reason);
      expect(spendDuring, isNot('${sheText(feeUnits)} SHE'), reason: reason);
      expect(spendDuring, isNot('0 SHE'));
      expect(spendAfter, '${sheText(feeUnits)} SHE', reason: reason);
      expect(spendAfter, isNot('0 SHE'));
      expect(spendAfter, isNot('${sheText(feeUnits * BigInt.two)} SHE'));
      expect(feeUnits, isNot(BigInt.zero));
      expect(ledger.sealedHeight, tip);
      expect(
        ledger.spendableOwnedNanos(who.address, paymentCode: who.paymentCode),
        feeUnits,
      );
      expect(debugCreditFollowStamp, isNotEmpty);
      expect(debugCreditFollowStamp, isNot(ui));
      expect(debugScanIsolateStamp, isNotEmpty);
      expect(debugScanIsolateStamp, isNot(ui));
      // The follow's own save may still be in flight: it lands before this
      // test removes the wallet folder.
      await tester.runAsync(() => sessionSavesLanded(session));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
    timeout: const Timeout(Duration(seconds: 240)),
  );

  testWidgets(
    'Android banner is dark and light, and the bar stays logo, link, height',
    (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final dir = Directory.systemTemp.createTempSync('c070-banner-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final session = ShearSession(store: File('${dir.path}/session.json'));
      await tester.runAsync(() async {
        await session.loadOrCreate();
        await session.setPassword('test-pass-1');
      });
      final ledger = ShearLedger()..bindIdentity(session.identity!);
      ledger.restoreSealedTip(12);
      await tester.pumpWidget(
        ShearWalletApp(
          session: session,
          ledger: ledger,
          startUnlocked: true,
          skipPoolSync: true,
          hostAndroid: true,
        ),
      );
      await tester.pump();

      Color bannerOf() {
        final bar = tester.widget<AppBar>(
          find.byKey(const Key('android-top-banner')),
        );
        return bar.backgroundColor!;
      }

      expect(find.byKey(const Key('wallet-connected')), findsOneWidget);
      // W46 (FUX P3-3, follows the W46 fix): no node answered, so the saved
      // height 12 is not shown as a live one.
      expect(find.byKey(const Key('wallet-block-height')), findsNothing);
      expect(find.text('height 12'), findsNothing);
      expect(find.text('p2P Node'), findsNothing);
      expect(find.text('Full Node'), findsNothing);
      expect(bannerOf(), shearBar);

      // Dark mode is set in Closure only (owner ruling 21 Nov).
      expect(find.byKey(const Key('android-banner-theme')), findsNothing);
      await tester.tap(find.byType(NavigationDestination).at(kTabs.indexOf('Closure')));
      await tester.pump();
      tester
          .widget<SwitchListTile>(find.byKey(const Key('settings-dark-mode'), skipOffstage: false))
          .onChanged!(true);
      await tester.pump();
      await tester.tap(find.byType(NavigationDestination).at(kTabs.indexOf('Continuum')));
      await tester.pump();
      expect(
        tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
        ThemeMode.dark,
      );
      expect(bannerOf(), shearDarkBar);
      expect(find.byKey(const Key('wallet-connected')), findsOneWidget);
      expect(find.text('height 12'), findsNothing, reason: 'W46: a saved height is not live');
      expect(find.text('p2P Node'), findsNothing);
      expect(find.text('Full Node'), findsNothing);

      await tester.tap(find.byType(NavigationDestination).at(kTabs.indexOf('Closure')));
      await tester.pump();
      tester
          .widget<SwitchListTile>(find.byKey(const Key('settings-dark-mode'), skipOffstage: false))
          .onChanged!(false);
      await tester.pump();
      expect(
        tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
        ThemeMode.light,
      );
      expect(bannerOf(), shearBar);
      expect(tester.takeException(), isNull);
    },
  );
}

String _hex(Object? v) {
  if (v is! Uint8List) return '';
  final out = StringBuffer();
  for (final b in v) {
    out.write(b.toRadixString(16).padLeft(2, '0'));
  }
  return out.toString();
}

/// Pool-fee compact the login worker opens. v is stripped. A `{v}`-only row
/// is not this note and must not raise the painted sum.
Map<String, dynamic> _poolFeeWire(
  String dest,
  Uint8List seed, {
  int height = 1,
}) {
  final d20 = hash20FromAddress(dest)!;
  final feeNanos = kBlockPotUnits.toInt() * kPoolFeeBps ~/ 10000;
  final r = randomScalar();
  final value = proveValue(feeNanos, r);
  var note = <String, dynamic>{
    'kind': 'pool-fee',
    'noteCommit': noteCommitOfDest20(d20),
    'commit': value['C'],
    'valueProof': {'R': value['R'], 'z': value['z'], 'v': feeNanos},
    'r': scalarBytes(r),
    'dest20': d20,
  };
  // As mined: the node range proof (inbox 030) and this seed's admit key
  // (an FS-1 leaf, N-1, 14 Oct).
  note['rangeProof'] = AdmitNative.tryLoad()!.proveRange(BigInt.from(feeNanos), scalarBytes(r));
  note = attachAdmitPub(note, spendSeed: seed);
  note = wrapNoteBlind(note, pointFrom(admitBaseBytes(seed)));
  note = compactSealedVout(note);
  final vp = Map<String, dynamic>.from(note['valueProof'] as Map)..remove('v');
  return {
    'kind': 'pool-fee',
    'height': height,
    'noteCommit': _hex(note['noteCommit']),
    'commit': _hex(note['commit']),
    'valueProof': {'R': _hex(vp['R']), 'z': _hex(vp['z'])},
    'rEph': _hex(note['rEph']),
    'rCt': _hex(note['rCt']),
    'rangeProof': _hex(note['rangeProof']),
    'admitPub': _hex(note['admitPub']),
  };
}

const _blockBody = <String, dynamic>{
  'ok': true,
  'height': 7,
  'hash': 'abc123',
  'header': '00112233445566778899aabbccddeeff',
  'txs': [
    {
      'vin': <Map<String, dynamic>>[],
      'vout': [
        {'kind': 'coinbase', 'commit': 'aa'},
      ],
    },
  ],
};

/// Widget tests install an [HttpClient] that answers 400 and never dials.
/// [createHttpClient] on a plain [HttpOverrides] is the real dart:io client,
/// which is what [ShearReadSync.blockInfo] uses on a device.
class _RealHttpOverrides extends HttpOverrides {}

/// Serves one block body through the [HttpClient] seam [ShearReadSync] already
/// takes. [getUrl] waits on a real timer so a frame can run during [blockInfo].
class _BlockClient implements HttpClient {
  _BlockClient(this.body);

  final String body;

  @override
  bool autoUncompress = true;
  @override
  Duration? connectionTimeout;
  @override
  Duration idleTimeout = const Duration(seconds: 15);
  @override
  int? maxConnectionsPerHost;
  @override
  String? userAgent;
  @override
  void addCredentials(
    Uri url,
    String realm,
    HttpClientCredentials credentials,
  ) {}
  @override
  void addProxyCredentials(
    String host,
    int port,
    String realm,
    HttpClientCredentials credentials,
  ) {}
  @override
  Future<ConnectionTask<Socket>> Function(
    Uri url,
    String? proxyHost,
    int? proxyPort,
  )?
  connectionFactory;
  @override
  Future<bool> Function(Uri url, String scheme, String realm)? authenticate;
  @override
  Future<bool> Function(String host, int port, String scheme, String realm)?
  authenticateProxy;
  @override
  bool Function(X509Certificate cert, String host, int port)?
  badCertificateCallback;
  @override
  void Function(String line)? keyLog;
  @override
  void close({bool force = false}) {}
  @override
  String Function(Uri url)? findProxy;

  Future<HttpClientRequest> _req() {
    return Future<void>.delayed(
      const Duration(milliseconds: 80),
    ).then((_) => _BlockRequest(body));
  }

  @override
  Future<HttpClientRequest> delete(String host, int port, String path) =>
      _req();
  @override
  Future<HttpClientRequest> deleteUrl(Uri url) => _req();
  @override
  Future<HttpClientRequest> get(String host, int port, String path) => _req();
  @override
  Future<HttpClientRequest> getUrl(Uri url) => _req();
  @override
  Future<HttpClientRequest> head(String host, int port, String path) => _req();
  @override
  Future<HttpClientRequest> headUrl(Uri url) => _req();
  @override
  Future<HttpClientRequest> open(
    String method,
    String host,
    int port,
    String path,
  ) => _req();
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) => _req();
  @override
  Future<HttpClientRequest> patch(String host, int port, String path) => _req();
  @override
  Future<HttpClientRequest> patchUrl(Uri url) => _req();
  @override
  Future<HttpClientRequest> post(String host, int port, String path) => _req();
  @override
  Future<HttpClientRequest> postUrl(Uri url) => _req();
  @override
  Future<HttpClientRequest> put(String host, int port, String path) => _req();
  @override
  Future<HttpClientRequest> putUrl(Uri url) => _req();
}

class _BlockRequest implements HttpClientRequest {
  _BlockRequest(this.body);

  final String body;

  @override
  bool bufferOutput = true;
  @override
  int contentLength = -1;
  @override
  late Encoding encoding;
  @override
  bool followRedirects = true;
  @override
  final HttpHeaders headers = _BlockHeaders();
  @override
  void add(List<int> data) {}
  @override
  void addError(Object error, [StackTrace? stackTrace]) {}
  @override
  Future<void> addStream(Stream<List<int>> stream) async {}
  @override
  Future<HttpClientResponse> close() async => _BlockResponse(body);
  @override
  void abort([Object? exception, StackTrace? stackTrace]) {}
  @override
  HttpConnectionInfo? get connectionInfo => null;
  @override
  List<Cookie> get cookies => const [];
  @override
  Future<HttpClientResponse> get done async => _BlockResponse(body);
  @override
  Future<void> flush() async {}
  @override
  int maxRedirects = 5;
  @override
  String get method => 'GET';
  @override
  bool persistentConnection = true;
  @override
  Uri get uri => Uri();
  @override
  void write(Object? obj) {}
  @override
  void writeAll(Iterable<dynamic> objects, [String separator = '']) {}
  @override
  void writeCharCode(int charCode) {}
  @override
  void writeln([Object? obj = '']) {}
}

class _BlockResponse extends Stream<List<int>> implements HttpClientResponse {
  _BlockResponse(String body) : _bytes = utf8.encode(body);

  final List<int> _bytes;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.value(_bytes).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  final HttpHeaders headers = _BlockHeaders()..contentType = ContentType.json;
  @override
  int get statusCode => 200;
  @override
  int get contentLength => _bytes.length;
  @override
  X509Certificate? get certificate => null;
  @override
  HttpConnectionInfo? get connectionInfo => null;
  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;
  @override
  List<Cookie> get cookies => const [];
  @override
  Future<Socket> detachSocket() =>
      Future<Socket>.error(UnsupportedError('block'));
  @override
  bool get isRedirect => false;
  @override
  bool get persistentConnection => false;
  @override
  String get reasonPhrase => 'OK';
  @override
  Future<HttpClientResponse> redirect([
    String? method,
    Uri? url,
    bool? followLoops,
  ]) => Future<HttpClientResponse>.error(UnsupportedError('block'));
  @override
  List<RedirectInfo> get redirects => const [];
}

class _BlockHeaders implements HttpHeaders {
  @override
  List<String>? operator [](String name) => const [];
  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {}
  @override
  late bool chunkedTransferEncoding;
  @override
  void clear() {}
  @override
  int contentLength = -1;
  @override
  ContentType? contentType;
  @override
  DateTime? date;
  @override
  DateTime? expires;
  @override
  void forEach(void Function(String name, List<String> values) f) {}
  @override
  String? host;
  @override
  DateTime? ifModifiedSince;
  @override
  void noFolding(String name) {}
  @override
  late bool persistentConnection;
  @override
  int? port;
  @override
  void remove(String name, Object value) {}
  @override
  void removeAll(String name) {}
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}
  @override
  String? value(String name) => null;
}

/// The tip at which a note mined at [h] is Spendable: its confirmation
/// floor and its anchor-ready depth (admit_v3 readyHeight; C-013).
int _readyTip(int h) {
  final deep = h + ShearLedger.spendableConfirmations - 1;
  final ready = fs1ReadyHeight(h)! - 1;
  return deep > ready ? deep : ready;
}

/// R01c: the same pool fee as [_poolFeeWire], as a mined block body holds it
/// (byte fields; the node serves them as `{"$hex"}`). v is stripped.
Map<String, dynamic> _poolFeeRow(String dest, Uint8List seed) {
  final wire = _poolFeeWire(dest, seed);
  Uint8List bytes(Object? hex) {
    final s = hex as String;
    return Uint8List.fromList([
      for (var i = 0; i + 1 < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16),
    ]);
  }

  final vp = wire['valueProof'] as Map;
  return {
    'kind': 'pool-fee',
    for (final k in const ['noteCommit', 'commit', 'rEph', 'rCt', 'rangeProof', 'admitPub']) k: bytes(wire[k]),
    'valueProof': {'R': bytes(vp['R']), 'z': bytes(vp['z'])},
  };
}
