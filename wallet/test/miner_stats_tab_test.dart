// N5 (owner ruling, 21 Nov 2026): the miner stats tab (label "Flux").
//
// The tab sits between Vortex and Shearview on every GUI platform (one
// NavigationBar on phone and desktop). Opening it is the one tap: the signed
// session and the first read run with no further input; it holds Copy
// certificate, Copy stats key and Revoke links; leaving it stops every read.
// The Continuum stays the first screen with Spendable first. Run at a phone
// size and a desktop size.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/mine_view_key.dart';
import 'package:shear_wallet/miner_stats.dart';
import 'package:shear_wallet/miner_stats_tab.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_request_guard.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_view_key.dart';

const _gatePassword = 'correct-horse';
const _phone = Size(390, 844);
const _desktop = Size(1280, 800);
const _poolBase = 'https://pool.shear.digital';
const _poolHost = 'pool.shear.digital';

String _hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
Uint8List _unhex(String s) {
  final out = Uint8List(s.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(s.substring(2 * i, 2 * i + 2), radix: 16);
  }
  return out;
}

/// A pool that answers the tab, checking each wallet answer and the guard.
class _Pool {
  _Pool(this.tag, {this.host = _poolHost});
  final String tag;

  /// C-820 item 5: the host this pool names in its challenge and checks answers against.
  final String host;
  final calls = <String>[];

  /// Thrown by the next stats reads (a refusal on the device, a dead pool).
  Object? failRead;

  /// W48: the miner left the pool, it is not connected now, a revoke is refused.
  bool minerGone = false;
  bool connected = true;
  bool revokeOk = true;
  final _ch = <String>{};
  final _sessions = <String>{};
  final _rng = Random.secure();
  String _rand() => _hex(List<int>.generate(32, (_) => _rng.nextInt(256)));

  Future<Map<String, dynamic>> post(MinerStatsConsent consent, String route, Map<String, dynamic> body,
      {String? session}) async {
    final refused = requestRefusal(
      method: 'POST',
      uri: Uri.parse('https://pool.shear.digital$route'),
      host: HostClass.poolHost,
      identifiers: const [],
      remoteWarningSeen: false,
      body: jsonEncode(body),
      headers: session == null ? null : {kMinerStatsSessionHeader: session},
      minerStats: consent,
    );
    expect(refused, isNull, reason: route);
    calls.add(route);
    if (route == kMinerStatsChallengeRoute) {
      final c = _rand();
      _ch.add(c);
      return {'ok': true, 'challenge': c, 'poolFeeDest': 'ssa1fee', 'poolHost': host};
    }
    if (route == kMinerStatsReadRoute) {
      final f = failRead;
      if (f != null) throw f;
      if (minerGone) return {'ok': false, 'reason': 'private'};
      if (!_sessions.contains(session) || body['tag'] != tag) return {'ok': false, 'reason': 'private'};
      return {
        'ok': true,
        'tag': tag,
        'connected': connected,
        'hashrate': 1234.0,
        'accepted': 42,
        'stale': 1,
        'roundHashes': 9000,
        'blocksSession': 2,
        'threads': 6,
        // P5/W30: the pool sends no miner money figure; it never knew one.
        'workers': [
          {'worker': 'rigphone', 'name': 'ShearK-Miner', 'version': '1.2', 'hashrate': 1234.0, 'accepted': 42},
        ],
      };
    }
    final ch = body['challenge'] as String;
    if (!_ch.remove(ch)) return {'ok': false, 'reason': 'private'};
    final d = verifyMineViewDelegation(_unhex(body['deleg'] as String), kBookMagic);
    final action = route == kMinerStatsSessionRoute ? kMineViewActionSession : kMineViewActionRevoke;
    if (d == null ||
        !verifyMineViewWallet(d.viewPub, _unhex(body['sig'] as String), action, kBookMagic, 'ssa1fee', tag, _unhex(ch),
            origin: host)) {
      return {'ok': false, 'reason': 'private'};
    }
    if (action == kMineViewActionRevoke) return revokeOk ? {'ok': true, 'revoked': 3} : {'ok': false, 'reason': 'private'};
    final s = _rand();
    _sessions.add(s);
    return {'ok': true, 'session': s, 'expiresInMs': 900000};
  }
}

void _size(WidgetTester tester, Size s) {
  tester.view.physicalSize = s;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

/// Scrolls the tab until [label] is built (a phone shows less of it).
Future<void> _seeLabel(WidgetTester tester, String label) async {
  await tester.scrollUntilVisible(
    find.text(label),
    120,
    scrollable: find.descendant(of: find.byKey(const Key('miner-stats-tab')), matching: find.byType(Scrollable)).first,
  );
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 10));
  }
}

void main() {
  for (final (name, size) in [('phone', _phone), ('desktop', _desktop)]) {
    testWidgets('the tab alone ($name): opening it reads the stats with no input; four items; leaving stops the reads',
        (tester) async {
      _size(tester, size);
      final id = createIdentity();
      final ledger = ShearLedger()..bindIdentity(id);
      final tag = minerTagOfDest(ledger.miningDest(id.address, paymentCode: id.paymentCode)!);
      final pool = _Pool(tag);
      String? clip;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (MethodCall call) async {
        if (call.method == 'Clipboard.setData') clip = (call.arguments as Map?)?['text'] as String?;
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: MinerStatsTab(
            ledger: ledger,
            ident: id,
            certificateHex: 'c0ffee',
            // W31: this wallet accepted the remote-node warning before.
            remoteConsent: true,
            // The pool this wallet remembers (set under My pool).
            poolAddress: _poolBase,
            sessionFor: (c) => MinerStatsSession(
              consent: c,
              statsKey: ledger.miningViewKey(kBookMagic, id.address, paymentCode: id.paymentCode)!,
              book: kBookMagic,
              post: pool.post,
              poolBase: _poolBase,
            ),
          ),
        ),
      ));
      await _settle(tester);
      expect(pool.calls, [kMinerStatsChallengeRoute, kMinerStatsSessionRoute, kMinerStatsReadRoute],
          reason: 'opening the tab is the only input');
      expect(find.text(kMinerStatsPrivacyLine), findsOneWidget);
      expect(find.text('Live'), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const Key('miner-stats-Hashrate'))).data, '1.23 kR/s');
      expect(tester.widget<Text>(find.byKey(const Key('miner-stats-Accepted shares'))).data, '42');
      expect(tester.widget<Text>(find.byKey(const Key('miner-stats-Hashes this round'))).data, '9000');
      expect(tester.widget<Text>(find.byKey(const Key('miner-stats-Blocks found this session'))).data, '2');
      expect(find.text('Blocks found this session'), findsOneWidget);
      expect(find.text('Blocks found'), findsNothing);
      // W30: the pool keeps no miner money: no money row, never a painted 0.
      for (final money in ['Pending', 'Unconfirmed', 'Confirmed sent']) {
        expect(find.byKey(Key('miner-stats-$money')), findsNothing, reason: money);
      }
      expect(find.byKey(const Key('miner-stats-worker-rigphone')), findsOneWidget);
      for (final label in ['Copy certificate', 'Copy stats key', 'Revoke links']) {
        await _seeLabel(tester, label);
        expect(find.text(label), findsOneWidget, reason: label);
      }
      await tester.ensureVisible(find.byKey(const Key('copy-mine-base')));
      await tester.tap(find.byKey(const Key('copy-mine-base')));
      await tester.pump();
      expect(clip, 'c0ffee');
      await tester.ensureVisible(find.byKey(const Key('copy-view-key')));
      await tester.tap(find.byKey(const Key('copy-view-key')));
      await tester.pump();
      expect(clip, miningViewKeyHex(ledger, kBookMagic, id.address, paymentCode: id.paymentCode));
      expect(find.textContaining(clip!.substring(256)), findsNothing, reason: 'the view seed is never painted');
      await tester.ensureVisible(find.byKey(const Key('miner-stats-revoke')));
      await tester.tap(find.byKey(const Key('miner-stats-revoke')));
      await _settle(tester);
      expect(find.textContaining('Links revoked: 3'), findsOneWidget);
      expect(tester.takeException(), isNull);
      final before = pool.calls.length;
      await tester.pump(kMinerStatsRefresh);
      await _settle(tester);
      expect(pool.calls.length, before + 1, reason: 'the open tab reads again on its cadence');
      await tester.pumpWidget(const SizedBox());
      final after = pool.calls.length;
      await tester.pump(const Duration(minutes: 20));
      expect(pool.calls.length, after, reason: 'nothing runs once the tab is left');
    });

    testWidgets('the wallet ($name): Continuum first with Spendable; the tab sits between Vortex and Shearview; '
        'opening it fetches with no further input', (tester) async {
      _size(tester, size);
      final dir = Directory.systemTemp.createTempSync('shear-miner-stats-tab-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final session = ShearSession(store: File('${dir.path}/session.json'));
      await tester.runAsync(() async {
        await session.loadOrCreate();
        await session.setPassword(_gatePassword);
      });
      // W31: this wallet accepted the remote-node warning before.
      session.remoteWarningAck = true;
      // The pool this wallet remembers (set under My pool).
      session.poolAddress = _poolBase;
      final ledger = ShearLedger();
      _Pool? pool;
      debugMinerStatsPost = (c, route, body, {session}) {
        pool ??= _Pool(c.tag, host: mineViewOrigin(debugMinerStatsPoolBase ?? ''));
        return pool!.post(c, route, body, session: session);
      };
      addTearDown(() => debugMinerStatsPost = null);
      await tester.pumpWidget(ShearWalletApp(session: session, ledger: ledger, startUnlocked: true, skipPoolSync: true));
      await tester.pump();
      await tester.pump();

      expect(kTabs.indexOf(kMinerStatsTabLabel), kTabs.indexOf('Vortex') + 1);
      expect(kTabs.indexOf('Shearview'), kTabs.indexOf(kMinerStatsTabLabel) + 1);
      expect(kTabs.first, 'Continuum');
      expect(find.byKey(const Key('continuum-spendable')), findsOneWidget, reason: 'the Continuum is the first screen');
      expect(find.text('Spendable'), findsWidgets);
      expect(find.byType(MinerStatsTab), findsNothing);
      expect(find.byKey(const Key('copy-mine-base')), findsNothing, reason: 'Copy certificate moved to the tab');
      expect(pool, isNull, reason: 'nothing asks the pool before the tab is opened');
      final dest = find.byType(NavigationDestination).at(kTabs.indexOf(kMinerStatsTabLabel));
      expect(find.descendant(of: dest, matching: find.text(kMinerStatsTabLabel)), findsOneWidget);

      await tester.tap(dest);
      await _settle(tester);
      expect(find.byType(MinerStatsTab), findsOneWidget);
      expect(pool?.calls, [kMinerStatsChallengeRoute, kMinerStatsSessionRoute, kMinerStatsReadRoute]);
      final ident = session.identity!;
      final tag = minerTagOfDest(ledger.miningDest(ident.address, paymentCode: ident.paymentCode)!);
      expect(pool!.tag, tag);
      expect(tester.widget<Text>(find.byKey(const Key('miner-stats-Miner tag'))).data, tag);
      for (final label in ['Copy certificate', 'Copy stats key', 'Revoke links']) {
        await _seeLabel(tester, label);
        expect(find.text(label), findsOneWidget, reason: label);
      }

      await tester.tap(find.byType(NavigationDestination).at(kTabs.indexOf('Continuum')));
      await _settle(tester);
      expect(find.byType(MinerStatsTab), findsNothing);
      final after = pool!.calls.length;
      await tester.pump(const Duration(minutes: 20));
      expect(pool!.calls.length, after, reason: 'nothing runs while the tab is not open');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('W31 ($name): with no remote-node consent the tab sends nothing; both Copy buttons work locally; '
        'the warning is shown and accepted once, then the read runs', (tester) async {
      _size(tester, size);
      final id = createIdentity();
      final ledger = ShearLedger()..bindIdentity(id);
      final tag = minerTagOfDest(ledger.miningDest(id.address, paymentCode: id.paymentCode)!);
      final pool = _Pool(tag);
      String? clip;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (MethodCall call) async {
        if (call.method == 'Clipboard.setData') clip = (call.arguments as Map?)?['text'] as String?;
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      var asks = 0;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: MinerStatsTab(
            ledger: ledger,
            ident: id,
            certificateHex: 'c0ffee',
            remoteConsent: false,
            askRemoteConsent: () async {
              asks += 1;
              return true;
            },
            // The pool this wallet remembers (set under My pool).
            poolAddress: _poolBase,
            sessionFor: (c) => MinerStatsSession(
              consent: c,
              statsKey: ledger.miningViewKey(kBookMagic, id.address, paymentCode: id.paymentCode)!,
              book: kBookMagic,
              post: pool.post,
              poolBase: _poolBase,
            ),
          ),
        ),
      ));
      await _settle(tester);
      expect(pool.calls, isEmpty, reason: 'no miner stats request before the remote-node warning is accepted');
      await tester.pump(kMinerStatsRefresh);
      await _settle(tester);
      expect(pool.calls, isEmpty, reason: 'nor on the refresh cadence');
      expect(find.text(kRemoteNodeWarning), findsOneWidget, reason: 'the same R01c warning');
      await tester.ensureVisible(find.byKey(const Key('copy-mine-base')));
      await tester.tap(find.byKey(const Key('copy-mine-base')));
      await tester.pump();
      expect(clip, 'c0ffee');
      await tester.ensureVisible(find.byKey(const Key('copy-view-key')));
      await tester.tap(find.byKey(const Key('copy-view-key')));
      await tester.pump();
      expect(clip, miningViewKeyHex(ledger, kBookMagic, id.address, paymentCode: id.paymentCode));
      expect(pool.calls, isEmpty, reason: 'copying needs no request');
      await tester.ensureVisible(find.byKey(const Key('miner-stats-consent')));
      await tester.tap(find.byKey(const Key('miner-stats-consent')));
      await _settle(tester);
      expect(asks, 1);
      expect(pool.calls, [kMinerStatsChallengeRoute, kMinerStatsSessionRoute, kMinerStatsReadRoute]);
      // The phone shows the state line above the buttons it scrolled to.
      await tester.scrollUntilVisible(
        find.text('Live'),
        -120,
        scrollable: find.descendant(of: find.byKey(const Key('miner-stats-tab')), matching: find.byType(Scrollable)).first,
      );
      expect(find.text('Live'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('W31 ($name): the wallet asks the remote-node warning before the first Flux read, once', (tester) async {
      _size(tester, size);
      final dir = Directory.systemTemp.createTempSync('shear-miner-stats-w31-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final session = ShearSession(store: File('${dir.path}/session.json'));
      await tester.runAsync(() async {
        await session.loadOrCreate();
        await session.setPassword(_gatePassword);
      });
      expect(session.remoteWarningAck, isFalse);
      // The pool this wallet remembers (set under My pool).
      session.poolAddress = _poolBase;
      final ledger = ShearLedger();
      _Pool? pool;
      debugMinerStatsPost = (c, route, body, {session}) {
        pool ??= _Pool(c.tag, host: mineViewOrigin(debugMinerStatsPoolBase ?? ''));
        return pool!.post(c, route, body, session: session);
      };
      addTearDown(() => debugMinerStatsPost = null);
      await tester.pumpWidget(ShearWalletApp(session: session, ledger: ledger, startUnlocked: true, skipPoolSync: true));
      await tester.pump();
      await tester.pump();
      final flux = find.byType(NavigationDestination).at(kTabs.indexOf(kMinerStatsTabLabel));
      await tester.tap(flux);
      await _settle(tester);
      expect(find.byType(MinerStatsTab), findsOneWidget);
      expect(pool, isNull, reason: 'no request before the warning is accepted');
      await tester.ensureVisible(find.byKey(const Key('miner-stats-consent')));
      await tester.tap(find.byKey(const Key('miner-stats-consent')));
      await _settle(tester);
      expect(find.byKey(const Key('remote-node-warning')), findsOneWidget, reason: 'the R01c warning dialog');
      expect(pool, isNull);
      await tester.tap(find.byKey(const Key('reserve-unprivate-accept')));
      await _settle(tester);
      expect(session.remoteWarningAck, isTrue, reason: 'accepted once, remembered');
      expect(pool?.calls, [kMinerStatsChallengeRoute, kMinerStatsSessionRoute, kMinerStatsReadRoute]);
      await tester.tap(find.byType(NavigationDestination).at(kTabs.indexOf('Continuum')));
      await _settle(tester);
      final before = pool!.calls.length;
      await tester.tap(flux);
      await _settle(tester);
      expect(find.byKey(const Key('remote-node-warning')), findsNothing, reason: 'asked once');
      expect(pool!.calls.length, greaterThan(before), reason: 'after consent opening the tab is the one tap');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('W30 ($name): a failed read after a good one shows no stale figures', (tester) async {
      _size(tester, size);
      final id = createIdentity();
      final ledger = ShearLedger()..bindIdentity(id);
      final tag = minerTagOfDest(ledger.miningDest(id.address, paymentCode: id.paymentCode)!);
      final pool = _Pool(tag);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: MinerStatsTab(
            ledger: ledger,
            ident: id,
            certificateHex: 'c0ffee',
            remoteConsent: true,
            // The pool this wallet remembers (set under My pool).
            poolAddress: _poolBase,
            sessionFor: (c) => MinerStatsSession(
              consent: c,
              statsKey: ledger.miningViewKey(kBookMagic, id.address, paymentCode: id.paymentCode)!,
              book: kBookMagic,
              post: pool.post,
              poolBase: _poolBase,
            ),
          ),
        ),
      ));
      await _settle(tester);
      expect(find.text('Live'), findsOneWidget);
      expect(find.byKey(const Key('miner-stats-Hashrate')), findsOneWidget);
      for (final (fail, line) in [
        (RequestRefused('route'), 'Refused on this device.'),
        (const SocketException('down'), 'Could not reach the pool.'),
      ]) {
        pool.failRead = fail;
        await tester.pump(kMinerStatsRefresh);
        await _settle(tester);
        expect(find.text(line), findsOneWidget);
        expect(find.byKey(const Key('miner-stats-Hashrate')), findsNothing, reason: '$line: no figure from the last read');
        expect(find.text('Workers'), findsNothing, reason: line);
        pool.failRead = null;
        await tester.pump(kMinerStatsRefresh);
        await _settle(tester);
        expect(find.byKey(const Key('miner-stats-Hashrate')), findsOneWidget, reason: 'a good read shows them again');
      }
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('W48 ($name): each failure names itself', (tester) async {
      _size(tester, size);
      final id = createIdentity();
      final ledger = ShearLedger()..bindIdentity(id);
      final tag = minerTagOfDest(ledger.miningDest(id.address, paymentCode: id.paymentCode)!);
      final pool = _Pool(tag);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: MinerStatsTab(
            ledger: ledger,
            ident: id,
            certificateHex: 'c0ffee',
            remoteConsent: true,
            // The pool this wallet remembers (set under My pool).
            poolAddress: _poolBase,
            sessionFor: (c) => MinerStatsSession(
              consent: c,
              statsKey: ledger.miningViewKey(kBookMagic, id.address, paymentCode: id.paymentCode)!,
              book: kBookMagic,
              post: pool.post,
              poolBase: _poolBase,
            ),
          ),
        ),
      ));
      await _settle(tester);
      String state() => tester.widget<Text>(find.byKey(const Key('miner-stats-state'))).data!;
      expect(state(), 'Live');
      Future<void> next() async {
        await tester.pump(kMinerStatsRefresh);
        await _settle(tester);
      }

      pool.connected = false;
      await next();
      expect(state(), 'Not connected now');
      pool.connected = true;
      pool.minerGone = true;
      await next();
      expect(state(), 'No miner on this address at the pool right now.');
      pool.minerGone = false;
      pool.failRead = RequestRefused('route');
      await next();
      expect(state(), 'Refused on this device.');
      pool.failRead = const SocketException('down');
      await next();
      expect(state(), 'Could not reach the pool.');
      pool.failRead = null;
      await next();
      expect(state(), 'Live');
      pool.revokeOk = false;
      await tester.ensureVisible(find.byKey(const Key('miner-stats-revoke')));
      await tester.tap(find.byKey(const Key('miner-stats-revoke')));
      await _settle(tester);
      expect(find.text('Links not revoked. Try again with the miner connected.'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('W47 ($name): a watch-only wallet says so and copies nothing', (tester) async {
      _size(tester, size);
      final id = createIdentity();
      final ledger = ShearLedger()..bindViewOnly(importViewKey(exportViewKey(id, acknowledgeWarning: true)!));
      expect(ledger.viewOnly, isTrue);
      var copies = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (MethodCall call) async {
        if (call.method == 'Clipboard.setData') copies += 1;
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: MinerStatsTab(ledger: ledger, ident: id, certificateHex: '', remoteConsent: true),
        ),
      ));
      await _settle(tester);
      expect(tester.widget<Text>(find.byKey(const Key('miner-stats-state'))).data,
          'Watch-only wallet: miner stats, the certificate and the stats key need the spend key.');
      for (final k in ['copy-mine-base', 'copy-view-key']) {
        await tester.ensureVisible(find.byKey(Key(k)));
        await tester.tap(find.byKey(Key(k)));
        await tester.pump();
      }
      expect(copies, 0, reason: 'no empty value is copied over the clipboard');
      await tester.pumpWidget(const SizedBox());
    });
  }
}
