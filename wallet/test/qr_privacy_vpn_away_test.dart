// The Privacy VPN's billing goes on while another tab is open (Owner directive: "this needs to be
// working even when a user navigates away from the tab"): the open wallet drives the rounds, not
// the tab. And the line that says where the last top-up stands, from the wallet's own chain.
//
// The app tests run the real ShearWalletApp over the real controller, with a chain made for the
// test, a stand-in node that keeps what it is handed, and a stand-in for the VPN app's loopback
// link. They need the wallet's native library, as qr_pending_change_test.dart does.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/qr/qr_claim_build.dart';
import 'package:shear_wallet/qr/qr_hold.dart' show qrHandInRefused;
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_networks.dart';
import 'package:shear_wallet/qr/qr_open_wallet.dart' show qrOpenWallet;
import 'package:shear_wallet/qr/qr_pay_code.dart';
import 'package:shear_wallet/qr/qr_privacy_vpn.dart';
import 'package:shear_wallet/qr/qr_privacy_vpn_billing.dart';
import 'package:shear_wallet/qr/qr_privacy_vpn_code.dart';
import 'package:shear_wallet/qr/qr_privacy_vpn_panel.dart';
import 'package:shear_wallet/qr/qr_privacy_vpn_pay.dart' show qrVpnPay;
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_send_panel.dart' show kQrSendLevy;
import 'package:shear_wallet/qr/qr_spend.dart' show qrBuildSpend;
import 'package:shear_wallet/qr/qr_suite.dart' show QrError;
import 'package:shear_wallet/qr/qr_wallet_client.dart' show QrSubmitAnswer;
import 'package:shear_wallet/qr/qr_wallet_controller.dart' show QrWalletController, QrWalletPhase;
import 'package:shear_wallet/qr/qr_wallet_ffi.dart' show qrWalletOpenLibrary;
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart' show QrNodeAddress;
import 'package:shear_wallet/qr/qr_wire.dart' show qrWireDecode;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_vortex.dart';

import 'support/qr_memory_outbox.dart';
import 'support/qr_test_chain.dart' show TestChain, TestNode, testSealed, testShares, testShe, testStrangerItem;
import 'support/vpn_host.dart';

const _pw = 'test-pass-1';
const _code = 'ABCDEFGHJKLMNPQRSTUVWXYZ';
const _otherCode = 'ZYXWVUTSRQPNMLKJHGFEDCBA';
final _rate = BigInt.from(1000000000); // 0.01 SHE per GiB: a top-up is 0.10 SHE
final _topUp = _rate * BigInt.from(10);
final _gib = BigInt.one << 30;
final _secret = 'ab' * 32;
final _tx = '5a' * 48;

QrVpnPlan _plan({bool agreed = true, String payCode = 'she1test', Map<String, Object?>? pending, String? pendingTx, BigInt? counted}) => QrVpnPlan(
      secret: _secret,
      consentedRate: agreed ? _rate : null,
      payee: agreed ? qrVpnPayee(payCode) : null,
      cap: BigInt.from(50000000000),
      // The clock of a widget test starts in January 2015.
      month: '2015-01',
      spent: pending == null ? BigInt.zero : _topUp,
      pending: pending,
      pendingAt: pending == null ? null : 0,
      pendingTx: pendingTx,
      pendingPayee: pending == null ? null : qrVpnPayee(payCode),
      counted: counted,
    );

final _mine = _plan().creditId;
Map<String, Object?> get _receipt => {'creditId': _mine, 'value': 10000000000, 'rho': 'cd' * 48, 'r': 'ef' * 32};

/// The VPN app's loopback link in memory. Every call is kept.
class FakeVpn extends QrPrivacyVpnLink {
  FakeVpn({this.payCode = 'she1test'});
  String payCode;
  BigInt rate = _rate;
  int minConf = 3; // never 9 here: the number needed is the exit's word
  String billState = 'ok';
  BigInt left = _gib * BigInt.from(5);
  String? held = _mine;

  /// What the exit answers to a receipt: 'pending', 'ok' or 'rejected'.
  String answer = 'pending';

  /// Why it is pending: 'unseen' (in no block the exit has) or 'confirming'.
  String? why;
  final calls = <String>[];
  final receipts = <Map<String, Object?>>[];

  /// When set, the whole answer to the receipt with this number (from 0) instead of the above; null is none.
  Map<String, Object?>? Function(int n)? tell;

  /// When set, a status waits for it.
  Completer<void>? gate;

  int count(String call) => calls.where((x) => x == call).length;

  void runLow() {
    billState = 'empty';
    left = BigInt.zero;
  }

  @override
  Future<bool> present() async {
    calls.add('present');
    return true;
  }

  @override
  Future<QrVpnStatus> status(String code) async {
    calls.add('status');
    await gate?.future;
    return QrVpnStatus(
      state: 'on',
      dns: 'tunnel only',
      ipv6: 'blocked',
      bill: QrVpnBill(rate: rate, payCode: payCode, minConf: minConf, state: billState, bytesLeft: left, credit: held != null, creditId: held, known: held != null),
    );
  }

  @override
  Future<bool> credit(String code, String secret, BigInt? consentedRate) async {
    calls.add('credit');
    held = _mine;
    return true;
  }

  @override
  Future<Map<String, Object?>?> receipt(String code, Map<String, Object?> body) async {
    calls.add('receipt');
    receipts.add(body);
    if (tell case final said?) {
      final ans = said(receipts.length - 1);
      if (ans?['state'] == 'ok') {
        billState = 'ok';
        left = _gib * BigInt.from(10);
      }
      return ans;
    }
    if (answer == 'ok') {
      billState = 'ok';
      left = _gib * BigInt.from(10);
    }
    return {'state': answer, 'bytesLeft': 0, 'reason': answer == 'rejected' ? 'small' : why};
  }
}

/// A node whose chain can be changed for another branch.
class BranchNode extends TestNode {
  BranchNode(super.chain) : now = chain;
  TestChain now;
  @override
  TestChain get chain => now;
}

/// A node whose answer to the first hand-in never gets back, and that does not keep that one.
class LostNode extends TestNode {
  LostNode(super.chain);

  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) async {
    if (asked.isNotEmpty) return super.submit(item);
    asked.add(item);
    throw QrError('qr_wallet_timeout');
  }
}

final Uint8List _seed = Uint8List.fromList(List<int>.filled(32, 7));

QrNetwork _net() => qrDefaultNetwork(regtestGenesisTimeMs: BigInt.zero);
final int _pinned = _net().checkpoint?.height ?? 224;

QrWalletLedger _reader() {
  final net = _net();
  return QrWalletLedger(keys: QrWalletKeys.fromSeed(_seed), codes: QrPrivateCodes.fresh(birth: 0), reserve: net.reserve, book: net.book);
}

/// The app's chain at block 25, on which the wallet holds 5 SHE and 2 SHE, both Spendable.
TestChain _funded() {
  final net = _net();
  final notes = [testShe * BigInt.from(5), testShe * BigInt.two];
  final file = testShares(QrWalletKeys.fromSeed(_seed), notes.length, 0x61);
  final maker = _reader()..importMinedShares(file.text);
  final chain = TestChain([maker], net.genesis, quiet: true)..empty(9);
  chain.add(credits: [
    for (var i = 0; i < notes.length; i++) {'amount': notes[i] + kQrSendLevy, 'commitment': file.cms[i]},
  ]);
  chain.add(items: [
    for (var i = 0; i < notes.length; i++) qrBuildClaim(ledger: maker, fee: kQrSendLevy, book: net.book, positions: [i]).wireItem(Uint8List(0)),
  ]);
  chain.empty(25);
  return chain;
}

/// Another branch: the first [upTo] blocks of [from], then empty blocks to [height].
TestChain _branch(TestChain from, int upTo, int height) {
  final maker = _reader();
  final chain = TestChain([maker], _net().genesis, quiet: true);
  for (var h = 1; h <= upTo; h++) {
    final b = from.blocks[h - 1];
    expect(maker.addBlock(h, b.header, b.served).ok, isTrue);
    chain.blocks.add(b);
  }
  return chain..empty(height);
}

String _payeeCode() => qrEncodePayCode(qrMainPayCode(QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x33), addressIndex: 0));

/// A top-up as an older wallet built it on [chain]: the item a node was handed, and the receipt the plan kept.
({Map<String, Object?> item, Map<String, Object?> receipt, String tx}) _olderTopUp(TestChain chain, {BigInt? amount}) {
  final to = qrDecodePayCode(_payeeCode());
  final made = qrBuildSpend(ledger: chain.maker, to: to, amount: amount ?? _topUp, fee: kQrSendLevy, book: _net().book);
  final o = qrVpnOpeningOf(made, to.addr);
  return (item: made.wireItem(Uint8List(0)), receipt: {'creditId': _mine, 'value': o.value.toInt(), 'rho': o.rho, 'r': o.r}, tx: o.tx!);
}

Future<ShearSession> _session(WidgetTester t, {required QrVpnPlan plan, bool added = true, String code = _code, String bundle = kQrPrivacyVpnCodeHash}) async {
  final dir = Directory.systemTemp.createTempSync('qr-vpn-away-');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  final session = ShearSession(store: File('${dir.path}/session.json'));
  await t.runAsync(() async {
    await session.loadOrCreate();
    session.identity = createIdentity(_seed);
    session.qrNodes = const ['devnode.example:30604'];
    if (added) session.deployedVortices = [Vortice(id: kQrPrivacyVpnProgram, name: kQrPrivacyVpnName, bundle: bundle)];
    session.privacyVpnCode = code;
    await session.setPassword(_pw);
    await session.persist();
    // Only the plan's owner writes it (shear_session.dart).
    expect(await session.claimPrivacyVpn(), isTrue);
    await session.savePrivacyVpnPlan(plan.toJson());
    session.releasePrivacyVpn();
  });
  return session;
}

Future<ShearSession> _read(WidgetTester t, File store) async {
  final again = ShearSession(store: store);
  await t.runAsync(() async {
    await again.loadOrCreate();
    await again.unlock(_pw);
  });
  return again;
}

Future<void> _pumpApp(WidgetTester t, ShearSession session, FakeVpn vpn, TestNode node) async {
  await t.binding.setSurfaceSize(const Size(1200, 2800));
  addTearDown(() => t.binding.setSurfaceSize(null));
  final now = _net().genesis.timeMs + BigInt.from(86400000);
  await t.pumpWidget(ShearWalletApp(
    session: session,
    ledger: ShearLedger()..bindIdentity(session.identity!),
    startUnlocked: true,
    skipPoolSync: true,
    hostAndroid: true,
    newChain: true,
    qrConnect: (_) async => node,
    // A hash that meets any work: the stand-in node made no real work.
    qrHash: (_) => Uint8List(32)..[31] = 1,
    qrNowMs: () => now,
    qrProve: (_) async => Uint8List(0),
    privacyVpnLink: vpn,
    privacyVpnNow: () => t.binding.clock.now(),
  ));
  expect(await _until(t, () => t.any(find.byType(NavigationBar))), isTrue, reason: 'the shell is drawn');
}

Future<void> _step(WidgetTester t, Duration by, {Duration real = const Duration(milliseconds: 10)}) async {
  await t.pump(by);
  await t.runAsync(() => Future<void>.delayed(real));
  expect(t.takeException(), isNull);
}

/// Lets the wallet's clock go until [done]. What the wallet does in between (its file, its blocks) takes the time the
/// machine takes for it, so no number of steps stands for it: only the limit of the test ends a wait in vain.
Future<bool> _until(WidgetTester t, bool Function() done, {Duration by = const Duration(milliseconds: 200)}) async {
  final from = StackTrace.current;
  for (var i = 0; !done(); i++) {
    if (i == 800) printOnFailure('a long wait at\n$from');
    await _step(t, by);
  }
  return true;
}

/// Lets [time] go by on the wallet's clock.
Future<void> _run(WidgetTester t, Duration time) async {
  for (var gone = Duration.zero; gone < time; gone += kQrVpnEvery) {
    await _step(t, kQrVpnEvery);
  }
}

/// Lets [time] go by with as many rounds of the billing as belong to it: a round asks the app for its state first, and
/// none begins before the one before is over.
Future<void> _rounds(WidgetTester t, FakeVpn vpn, Duration time) async {
  final asked = vpn.count('status');
  // The wait for the rounds is below: no real time is needed here.
  for (var gone = Duration.zero; gone < time; gone += kQrVpnEvery) {
    await _step(t, kQrVpnEvery, real: Duration.zero);
  }
  await _until(t, () => vpn.count('status') > asked + time.inSeconds ~/ kQrVpnEvery.inSeconds, by: kQrVpnEvery);
}

/// The wallet has read the chain of [node] to its end, as the billing of the open tab sees it.
Future<void> _atTip(WidgetTester t, TestNode node) =>
    _until(t, () => t.widget<QrPrivacyVpnPanel>(find.byType(QrPrivacyVpnPanel)).driver.chain!(_tx)?.tip == node.chain.height, by: const Duration(seconds: 1));

Future<void> _tab(WidgetTester t, int i) async {
  await t.tap(find.descendant(of: find.byType(NavigationBar), matching: find.byType(NavigationDestination)).at(i));
  await t.pump();
}

Future<void> _vpnTab(WidgetTester t) async {
  await _tab(t, 3);
  final chip = find.widgetWithText(ChoiceChip, kQrPrivacyVpnName);
  expect(await _until(t, () => t.any(chip)), isTrue);
  await t.tap(chip);
  await t.pump();
  expect(await _until(t, () => t.any(find.byKey(const Key('qr-privacy-vpn-panel')))), isTrue);
}

String _line(WidgetTester t) {
  final f = find.byKey(const Key('vpn-top-up'));
  return t.any(f) ? t.widget<Text>(f).data ?? '' : '';
}

Future<void> _expectLine(WidgetTester t, String want) async {
  await _until(t, () => _line(t) == want);
  expect(_line(t), want);
}

QrVpnBiller _biller(QrVpnPlan plan, {QrVpnPayFn? pay, DateTime Function()? now}) => QrVpnBiller(
      plan: plan,
      save: (_) async {},
      pay: pay ?? (_, amount, before) => before(QrVpnOpening(value: amount, rho: 'cd' * 48, r: 'ef' * 32, tx: _tx)),
      spendable: () => BigInt.from(10).pow(12),
      levy: BigInt.from(1000),
      now: now,
    );

void main() {
  setUpAll(() {
    expect(Platform.environment['SHEAR_QR_WALLET_LIB'], isNotNull,
        reason: 'SHEAR_QR_WALLET_LIB is not set: point it at the wallet native library (libshear_qr_wallet, crypto/native/qr/wallet). These cases do not skip without it.');
    qrWalletOpenLibrary();
  });

  group('the open wallet', () {
    for (final answer in ['ok', 'rejected']) {
      testWidgets('a top-up made in the tab: on another tab its receipt is still sent until the exit answers $answer', (t) async {
        final payCode = _payeeCode();
        final session = await _session(t, plan: _plan(payCode: payCode));
        final vpn = FakeVpn(payCode: payCode);
        final node = TestNode(_funded());
        await _pumpApp(t, session, vpn, node);
        await _vpnTab(t);
        vpn.runLow();
        expect(await _until(t, () => vpn.receipts.isNotEmpty), isTrue, reason: 'control: the top-up is made and told in the tab');
        expect(node.handed, hasLength(1));
        await _tab(t, 0);
        expect(find.byKey(const Key('qr-privacy-vpn-panel')), findsNothing, reason: 'control: the tab is gone');
        final before = vpn.receipts.length;
        await _rounds(t, vpn, const Duration(seconds: 70));
        expect(vpn.receipts.length, greaterThanOrEqualTo(before + 2), reason: 'sent again about every 30 s');
        expect(vpn.receipts.toSet().map(jsonEncode).toSet(), hasLength(1), reason: 'the same receipt each time');
        vpn.answer = answer;
        expect(await _until(t, () => session.privacyVpnPlan?['pending'] == null), isTrue, reason: 'the answer is taken');
        final told = vpn.receipts.length;
        // Refused, auto-pay is off, and no round runs with the tab closed.
        await (answer == 'ok' ? _rounds(t, vpn, const Duration(seconds: 70)) : _run(t, const Duration(seconds: 70)));
        expect(vpn.receipts.length, told, reason: 'answered: not sent again');
        expect(node.handed, hasLength(1));
        await _vpnTab(t);
        await _expectLine(
            t,
            answer == 'ok'
                ? 'Top-up 0.10 SHE: counted'
                : 'Top-up 0.10 SHE: not counted, it was below the node\'s rate. Agree again to turn auto-pay back on. '
                    'The payment is kept in this wallet\'s Privacy VPN history.');
      }, timeout: const Timeout(Duration(minutes: 5)));
    }

    testWidgets('credit that runs low while another tab is open is topped up once, never twice', (t) async {
      final payCode = _payeeCode();
      final session = await _session(t, plan: _plan(payCode: payCode));
      final vpn = FakeVpn(payCode: payCode);
      final node = TestNode(_funded());
      await _pumpApp(t, session, vpn, node);
      await _rounds(t, vpn, const Duration(seconds: 15));
      expect(node.handed, isEmpty, reason: 'control: 5 GiB left is not low');
      vpn.left = _gib * BigInt.two - BigInt.one;
      expect(await _until(t, () => node.handed.isNotEmpty), isTrue, reason: 'less than 2 GiB left: topped up with the tab closed');
      await _rounds(t, vpn, const Duration(minutes: 2));
      expect(node.asked, hasLength(1), reason: 'one top-up, whatever the exit still says of the credit');
      expect(vpn.receipts.first.keys.toSet(), {'creditId', 'value', 'rho', 'r'}, reason: 'the exit is told nothing new');
      expect(vpn.receipts.first['value'], 10000000000);
      expect(session.privacyVpnPlan?['spent'], '$_topUp');
    }, timeout: const Timeout(Duration(minutes: 5)));

    testWidgets('a wallet opened again with a receipt not yet counted sends it again with no tab opened, and the line is right', (t) async {
      final payCode = _payeeCode();
      final session = await _session(t, plan: _plan(payCode: payCode));
      final vpn = FakeVpn(payCode: payCode)..runLow();
      final node = TestNode(_funded());
      await _pumpApp(t, session, vpn, node);
      expect(await _until(t, () => vpn.receipts.isNotEmpty), isTrue);
      final first = vpn.receipts.first;
      node.mine();
      await t.pumpWidget(const SizedBox.shrink());
      expect(await _until(t, () => ShearSession.debugPersistIdle(session.store)), isTrue);
      expect(session.ownsPrivacyVpnPlan, isFalse, reason: 'a closed wallet lets the billing go');

      final again = await _read(t, session.store);
      expect(again.privacyVpnPlan?['pending'], isNotNull, reason: 'control: the file holds the receipt');
      final next = FakeVpn(payCode: payCode)..runLow();
      await _pumpApp(t, again, next, node);
      expect(await _until(t, () => next.receipts.isNotEmpty), isTrue, reason: 'sent again with no Privacy VPN tab opened');
      expect(next.receipts.first, first);
      expect(node.asked, hasLength(1), reason: 'and nothing is paid again');
      await _vpnTab(t);
      await _expectLine(t, 'Top-up 0.10 SHE: 1 of 3 confirmations');
    }, timeout: const Timeout(Duration(minutes: 5)));

    testWidgets('the top-up line counts the wallet\'s own chain to the exit\'s number, is right when the tab is opened again, and goes back with a reorg', (t) async {
      final payCode = _payeeCode();
      final session = await _session(t, plan: _plan(payCode: payCode));
      final vpn = FakeVpn(payCode: payCode)..runLow();
      final node = BranchNode(_funded());
      await _pumpApp(t, session, vpn, node);
      expect(await _until(t, () => node.handed.isNotEmpty), isTrue);
      await _vpnTab(t);
      await _expectLine(t, 'Top-up 0.10 SHE: waiting for a block');
      expect(find.text(kQrVpnWaitReceipt), findsNothing, reason: 'in place of the general line');
      node.mine(); // block 26
      await _expectLine(t, 'Top-up 0.10 SHE: 1 of 3 confirmations');
      await _tab(t, 0);
      node.now.empty(27);
      await _run(t, const Duration(seconds: 25));
      await _vpnTab(t);
      await _expectLine(t, 'Top-up 0.10 SHE: 2 of 3 confirmations');
      // A heavier branch without the payment: the count is taken back.
      final main = node.now;
      node.now = _branch(main, 25, 30);
      await _expectLine(t, 'Top-up 0.10 SHE: waiting for a block');
      // And one that has it again.
      final last = _branch(main, 27, 32);
      node.now = last;
      await _expectLine(t, 'Top-up 0.10 SHE: confirmed, waiting for the VPN to count it');
      vpn.answer = 'ok';
      await _expectLine(t, 'Top-up 0.10 SHE: counted');
    }, timeout: const Timeout(Duration(minutes: 5)));

    for (final (what, added, code, agreed) in [
      ('without the vortice', false, _code, true),
      ('without a pairing code', true, '', true),
      ('that agreed to nothing', true, _code, false),
    ]) {
      testWidgets('a wallet $what makes no loopback call at all', (t) async {
        final session = await _session(t, plan: _plan(agreed: agreed), added: added, code: code);
        final vpn = FakeVpn()..runLow();
        await _pumpApp(t, session, vpn, TestNode(TestChain([_reader()], _net().genesis, quiet: true)));
        await _run(t, const Duration(seconds: 20));
        expect(vpn.calls, isEmpty);
        expect(session.ownsPrivacyVpnPlan, isFalse, reason: 'nor does it take the billing');
      }, timeout: const Timeout(Duration(minutes: 3)));
    }

    testWidgets('Stop auto-pay stops top-ups at once, on every tab', (t) async {
      final payCode = _payeeCode();
      final session = await _session(t, plan: _plan(payCode: payCode));
      final vpn = FakeVpn(payCode: payCode);
      final node = TestNode(_funded());
      await _pumpApp(t, session, vpn, node);
      await _vpnTab(t);
      final off = find.byKey(const Key('vpn-consent-off'));
      expect(await _until(t, () => t.any(off)), isTrue);
      await t.ensureVisible(off);
      await t.tap(off);
      expect(await _until(t, () => session.privacyVpnPlan?['consentedRate'] == null), isTrue);
      vpn.runLow();
      await _run(t, const Duration(seconds: 10));
      await _tab(t, 0);
      final asked = vpn.calls.length;
      await _run(t, const Duration(seconds: 30));
      expect(node.asked, isEmpty);
      expect(vpn.calls.length, asked, reason: 'nothing agreed to and nothing to tell: no call with the tab closed');
    }, timeout: const Timeout(Duration(minutes: 5)));

    testWidgets('the billing is held on every tab, and let go when the pairing code is forgotten', (t) async {
      final session = await _session(t, plan: _plan());
      final vpn = FakeVpn();
      await _pumpApp(t, session, vpn, TestNode(TestChain([_reader()], _net().genesis, quiet: true)));
      expect(await _until(t, () => session.ownsPrivacyVpnPlan), isTrue, reason: 'held from the first billing round');
      await _vpnTab(t);
      await _tab(t, 0);
      await _run(t, const Duration(seconds: 5));
      final other = await _read(t, session.store);
      addTearDown(other.releasePrivacyVpn);
      expect(await t.runAsync(other.claimPrivacyVpn), isFalse, reason: 'another window does not pay while this wallet is open');
      await _vpnTab(t);
      final forget = find.byKey(const Key('vpn-code-forget'));
      expect(await _until(t, () => t.any(forget)), isTrue);
      await t.ensureVisible(forget);
      await t.tap(forget);
      expect(await _until(t, () => !session.ownsPrivacyVpnPlan && ShearSession.debugPersistIdle(session.store)), isTrue);
      expect(await t.runAsync(other.claimPrivacyVpn), isTrue, reason: 'now it may');
      await _tab(t, 0);
      final asked = vpn.calls.length;
      await _run(t, const Duration(seconds: 10));
      expect(vpn.calls.length, asked, reason: 'no code: no call');
    }, timeout: const Timeout(Duration(minutes: 5)));

    // Fails when _aimVpn leaves a removed vortice as it is (`if (!added) return;`), and when the driver takes
    // a pairing code alone for paired (`_paired => _code.isNotEmpty`).
    testWidgets('CA-R15-F4 / WH-R15-4: the vortice removed from the open wallet ends the calls and the top-ups, and lets the billing go', (t) async {
      final payCode = _payeeCode();
      final session = await _session(t, plan: _plan(payCode: payCode));
      final vpn = FakeVpn(payCode: payCode);
      final node = TestNode(_funded());
      await _pumpApp(t, session, vpn, node);
      expect(await _until(t, () => session.ownsPrivacyVpnPlan), isTrue, reason: 'control');
      await _vpnTab(t);
      final remove = find.byKey(const Key('vortice-remove'));
      await t.ensureVisible(remove);
      await t.tap(remove);
      final yes = find.byKey(const Key('vortice-remove-confirm'));
      expect(await _until(t, () => t.any(yes)), isTrue, reason: 'control');
      await t.tap(yes);
      expect(await _until(t, () => !session.ownsPrivacyVpnPlan && ShearSession.debugPersistIdle(session.store)), isTrue);
      expect(session.privacyVpnCode, _code, reason: 'control: the pairing code is still there');
      final asked = vpn.calls.length;
      vpn.runLow();
      await _run(t, const Duration(seconds: 30));
      expect(vpn.calls.length, asked);
      expect(node.asked, isEmpty);
    }, timeout: const Timeout(Duration(minutes: 5)));

    testWidgets('WH-R15-2 / FUX-R15-5: a top-up that no block can take any more is not said to wait for one, and its receipt is not waited for', (t) async {
      final payCode = _payeeCode();
      final session = await _session(t, plan: _plan(payCode: payCode));
      final vpn = FakeVpn(payCode: payCode)..runLow();
      final node = LostNode(_funded());
      final built = node.chain.height;
      await _pumpApp(t, session, vpn, node);
      expect(await _until(t, () => node.asked.isNotEmpty), isTrue, reason: 'control');
      await _vpnTab(t);
      await _expectLine(t, 'Top-up 0.10 SHE: waiting for a block');
      expect(session.privacyVpnPlan?['spent'], '$_topUp', reason: 'control');
      // Somebody else uses the chain: with no new note the root stays, and a block could take the top-up for as
      // long. The last anchor before that block is the last with the root the top-up names.
      node.chain.add(items: [testStrangerItem(built + 1)]);
      node.chain.empty(qrLastMinable(built ~/ qrAnchorStep * qrAnchorStep) + 1);
      await _expectLine(t, 'Top-up 0.10 SHE: not sent, and no block can take it now. It does not count toward this month\'s cap.');
      expect(session.privacyVpnPlan?['pending'], isNull);
      expect(session.privacyVpnPlan?['spent'], '0');
      expect(node.asked, hasLength(1), reason: 'the ten minutes between top-ups still hold');
      // The Vortex tab's first page has the wallet's own word on it.
      await t.tap(find.byType(ChoiceChip).first);
      expect(await _until(t, () => t.any(find.textContaining('none can any more'))), isTrue, reason: 'control');
    }, timeout: const Timeout(Duration(minutes: 5)));

    testWidgets('FUX-R16-7: a top-up a node refused stays pending and counted, and none is bought beside it', (t) async {
      final payCode = _payeeCode();
      final session = await _session(t, plan: _plan(payCode: payCode));
      final vpn = FakeVpn(payCode: payCode)..runLow();
      final node = TestNode(_funded())..answerOf = (n) => QrSubmitAnswer(false, n == 0 ? 'mempool_full' : 'levy_floor');
      final built = node.chain.height;
      await _pumpApp(t, session, vpn, node);
      expect(await _until(t, () => node.asked.isNotEmpty), isTrue, reason: 'control');
      await _vpnTab(t);
      await _expectLine(t, 'Top-up 0.10 SHE: waiting for a block');
      node.chain.empty(built + 1);
      // The wallet leaves [qrAgainPace] between two hand-ins, by a real stopwatch.
      expect(await _until(t, () => node.asked.length == 2), isTrue, reason: 'control: handed in again');
      await _rounds(t, vpn, const Duration(seconds: 30));
      await _expectLine(t, 'Top-up 0.10 SHE: waiting for a block');
      expect(node.asked, hasLength(2));
      expect(node.chain.height, lessThan(qrLastMinable(built ~/ qrAnchorStep * qrAnchorStep)), reason: 'control: a block could still take it');
      expect(session.privacyVpnPlan?['pending'], isNotNull);
      expect(session.privacyVpnPlan?['spent'], '$_topUp');
    }, timeout: const Timeout(Duration(minutes: 5)));

    testWidgets('closing the wallet lets the billing go and nothing is asked after it', (t) async {
      final session = await _session(t, plan: _plan(pending: _receipt));
      final vpn = FakeVpn();
      await _pumpApp(t, session, vpn, TestNode(TestChain([_reader()], _net().genesis, quiet: true)));
      expect(await _until(t, () => session.ownsPrivacyVpnPlan && vpn.receipts.isNotEmpty), isTrue);
      await t.pumpWidget(const SizedBox.shrink());
      expect(session.ownsPrivacyVpnPlan, isFalse);
      final asked = vpn.calls.length;
      await _run(t, const Duration(seconds: 10));
      await t.pump(const Duration(minutes: 5));
      expect(vpn.calls.length, asked);
    }, timeout: const Timeout(Duration(minutes: 3)));

    testWidgets('coming back to the front runs a round at once', (t) async {
      final session = await _session(t, plan: _plan());
      final vpn = FakeVpn();
      await _pumpApp(t, session, vpn, TestNode(TestChain([_reader()], _net().genesis, quiet: true)));
      expect(await _until(t, () => session.ownsPrivacyVpnPlan), isTrue);
      await _run(t, const Duration(seconds: 3));
      final asked = vpn.count('status');
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await t.pump();
      expect(vpn.count('status'), asked, reason: 'control: no time has gone by');
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pump();
      expect(vpn.count('status'), asked + 1);
    }, timeout: const Timeout(Duration(minutes: 3)));
  });

  group('the driver', () {
    QrVpnDriver driver(FakeVpn vpn, QrVpnBiller b) => QrVpnDriver(biller: b, saveCode: (_) async {}, link: vpn);

    testWidgets('a round asked for while one runs never pays a second time', (t) async {
      final proved = Completer<void>();
      var pays = 0;
      final vpn = FakeVpn()..runLow();
      final d = driver(
          vpn,
          _biller(_plan(), now: () => t.binding.clock.now(), pay: (_, amount, before) async {
            pays++;
            await proved.future;
            await before(QrVpnOpening(value: amount, rho: 'cd' * 48, r: 'ef' * 32, tx: _tx));
          }));
      d.aim(added: true, code: _code);
      await t.pump();
      for (var i = 0; i < 3; i++) {
        unawaited(d.roundNow());
        await t.pump(const Duration(seconds: 2));
      }
      expect(pays, 1);
      proved.complete();
      await t.pump();
      await t.pump(const Duration(seconds: 40));
      expect(pays, 1);
      expect(vpn.receipts, isNotEmpty);
      expect(d.biller.plan.pendingTx, _tx, reason: 'the wallet keeps which transaction it is');
      expect(vpn.receipts.first.keys.toSet(), {'creditId', 'value', 'rho', 'r'}, reason: 'and does not tell the exit');
      d.dispose();
    });

    // One top-up at a time, each with an opening of its own; `cap` in top-ups.
    ({QrVpnDriver d, List<BigInt> paid}) topping(WidgetTester t, FakeVpn vpn, {required QrVpnChain chain, required bool Function(String tx) lapsed, int cap = 1}) {
      final paid = <BigInt>[];
      final d = QrVpnDriver(
          biller: _biller(_plan().copy(cap: _topUp * BigInt.from(cap)), now: () => t.binding.clock.now(), pay: (_, amount, before) async {
            final n = paid.length;
            await before(QrVpnOpening(value: amount, rho: 'c$n' * 48, r: 'ef' * 32, tx: '5$n' * 48));
            paid.add(amount);
          }),
          saveCode: (_) async {},
          link: vpn,
          chain: chain,
          lapsed: lapsed)
        ..aim(added: true, code: _code);
      return (d: d, paid: paid);
    }

    for (final (what, leave) in <(String, Future<void> Function(QrVpnDriver d))>[
      ('the pairing code is forgotten', (d) => d.forget()),
      ('the vortice is removed', (d) async => d.aim(added: false, code: _code)),
      ('the user stops auto-pay', (d) => d.biller.stop()),
      // PA-R16-2.
      ('the code is forgotten and another app is paired', (d) async {
        await d.forget();
        d.aim(added: true, code: _otherCode);
      }),
    ]) {
      testWidgets('CA-R15-F1 / WH-R15-1 / VS-R15-5: a top-up being proved when $what is not handed in, and nothing is kept for it', (t) async {
        final proved = Completer<void>();
        var handed = 0;
        final vpn = FakeVpn()..runLow();
        final d = driver(
            vpn,
            _biller(_plan(), now: () => t.binding.clock.now(), pay: (_, amount, before) async {
              await proved.future;
              await before(QrVpnOpening(value: amount, rho: 'cd' * 48, r: 'ef' * 32, tx: _tx));
              handed += 1;
            }));
        d.aim(added: true, code: _code);
        await t.pump();
        expect(d.biller.paying, isTrue, reason: 'control');
        await leave(d);
        proved.complete();
        await t.pump();
        await t.pump(const Duration(seconds: 5));
        expect(handed, 0);
        expect(d.biller.plan.pending, isNull);
        expect(d.biller.plan.spent, BigInt.zero);
        expect(d.biller.note, kQrVpnStopped);
        expect(vpn.receipts, isEmpty);
        d.dispose();
      });
    }

    for (final (what, leave) in <(String, Future<void> Function(QrVpnDriver d))>[
      ('the pairing code is forgotten', (d) => d.forget()),
      ('the vortice is removed', (d) async => d.aim(added: false, code: _code)),
      ('the user stops auto-pay', (d) => d.biller.stop()),
      ('another app is paired', (d) async => d.aim(added: true, code: _otherCode)),
    ]) {
      testWidgets('WH-R16-2 / CA-R16-F3 / PA-R16-2 / VS-R16-5: a top-up whose bytes are on disk and that waits for the link is not handed in when $what; nothing is held for it', (t) async {
        final payCode = _payeeCode(), net = _net(), box = MemoryOutbox();
        final node = TestNode(_funded());
        final now = net.genesis.timeMs + BigInt.from(86400000);
        final c = qrOpenWallet(
          seed: _seed,
          network: net,
          saved: null,
          nodes: () => const [QrNodeAddress('own', 30604, ownMachine: true)],
          connect: (_) async => node,
          save: (_) async {},
          hash: (_) => Uint8List(32)..[31] = 1,
          nowMs: () => now,
          outbox: box,
        ).controller;
        await t.runAsync(c.round);
        expect(c.phase, QrWalletPhase.atTip, reason: 'control');
        final all = c.spendable!;
        final proved = Completer<Uint8List>();
        final vpn = FakeVpn(payCode: payCode)..runLow();
        final d = driver(
            vpn,
            _biller(_plan(payCode: payCode),
                now: () => t.binding.clock.now(),
                pay: (code, amount, before) =>
                    qrVpnPay(controller: c, book: net.book, prove: (_) => proved.future, payCode: code, amount: amount, beforeHandIn: before)));
        d.aim(added: true, code: _code);
        await t.pump();
        expect(d.biller.paying, isTrue, reason: 'control');
        expect(c.spendable, lessThan(all), reason: 'control: its coins are held');
        // A new block, whose read holds the link.
        final gate = Completer<void>();
        node.scanGate = gate.future;
        node.chain.empty(node.chain.height + 1);
        unawaited(c.round());
        await t.pump(const Duration(milliseconds: 100));
        proved.complete(Uint8List(0));
        for (var i = 0; i < 100 && box.written.isEmpty; i++) {
          await t.pump(const Duration(milliseconds: 20));
        }
        await t.pump(const Duration(milliseconds: 100));
        expect(d.biller.plan.pending, isNotNull, reason: 'control: the receipt is kept');
        expect(box.files, hasLength(1), reason: 'control: the bytes are on disk');
        expect(node.asked, isEmpty, reason: 'control: the link is busy');
        await leave(d);
        gate.complete();
        await t.pump();
        await t.pump(const Duration(seconds: 5));
        expect(node.asked, isEmpty);
        expect(d.biller.plan.pending, isNull);
        expect(d.biller.plan.spent, BigInt.zero);
        expect(d.biller.note, kQrVpnStopped);
        expect(box.files, isEmpty);
        expect(c.handedTxs, isEmpty);
        expect(c.spendable, all);
        expect(c.unfinished, isEmpty, reason: 'it is no failure');
        d.dispose();
        c.dispose();
        await t.pump(const Duration(minutes: 1));
      });
    }

    for (final (what, leave, added, code) in <(String, Future<void> Function(QrVpnDriver d), bool, String)>[
      ('nothing changed', (d) async {}, true, _code),
      ('the pairing code was forgotten', (d) => d.forget(), true, ''),
      ('the vortice was removed', (d) async => d.aim(added: false, code: _code), false, _code),
      ('the user stopped auto-pay', (d) => d.biller.stop(), true, _code),
      ('another app was paired', (d) async => d.aim(added: true, code: _otherCode), true, _otherCode),
    ]) {
      testWidgets('WH-R17-1 / PA-R17-1: a top-up that waited for the link when $what, and the wallet was closed: the next open asks the same before it hands it in', (t) async {
        final payCode = _payeeCode(), net = _net(), box = MemoryOutbox();
        final chain = _funded();
        final now = net.genesis.timeMs + BigInt.from(86400000);
        final saves = <Map<String, dynamic>>[];
        QrWalletController open(TestNode node, Map<String, dynamic>? saved, {bool? Function(String tx)? payable}) => qrOpenWallet(
              seed: _seed,
              network: net,
              saved: saved,
              nodes: () => const [QrNodeAddress('own', 30604, ownMachine: true)],
              connect: (_) async => node,
              save: (s) async => saves.add(jsonDecode(jsonEncode(s)) as Map<String, dynamic>),
              hash: (_) => Uint8List(32)..[31] = 1,
              nowMs: () => now,
              outbox: box,
              payable: payable,
            ).controller;
        final node = TestNode(chain), c = open(node, null);
        await t.runAsync(c.round);
        expect(c.phase, QrWalletPhase.atTip, reason: 'control');
        final all = c.spendable!;
        final proved = Completer<Uint8List>();
        final d = driver(
            FakeVpn(payCode: payCode)..runLow(),
            _biller(_plan(payCode: payCode),
                now: () => t.binding.clock.now(),
                pay: (code, amount, before) =>
                    qrVpnPay(controller: c, book: net.book, prove: (_) => proved.future, payCode: code, amount: amount, beforeHandIn: before)));
        d.aim(added: true, code: _code);
        await t.pump();
        expect(d.biller.paying, isTrue, reason: 'control');
        final gate = Completer<void>();
        node.scanGate = gate.future;
        chain.empty(chain.height + 1);
        unawaited(c.round());
        await t.pump(const Duration(milliseconds: 100));
        proved.complete(Uint8List(0));
        for (var i = 0; i < 100 && box.written.isEmpty; i++) {
          await t.pump(const Duration(milliseconds: 20));
        }
        await t.pump(const Duration(milliseconds: 100));
        expect(box.files, hasLength(1), reason: 'control: the bytes are on disk');
        expect(node.asked, isEmpty, reason: 'control: the link is busy');
        await leave(d);
        // As the wallet file has it when the wallet is closed now.
        final plan = QrVpnPlan.fromJson(jsonDecode(jsonEncode(d.biller.plan.toJson())));
        final tx = plan.pendingTx!, file = saves.last;
        d.dispose();
        c.dispose();
        gate.complete();
        await t.pump(const Duration(minutes: 1));
        expect(node.asked, isEmpty, reason: 'control: closed before it was handed in');
        final goes = what == 'nothing changed';
        final next = TestNode(chain);
        final again = open(next, file, payable: (tx) => qrVpnStillPays(plan: plan, added: added, code: code, tx: tx));
        await t.runAsync(() async {
          await again.round();
          await again.round();
        });
        expect(again.phase, QrWalletPhase.atTip, reason: 'control');
        expect(next.asked, hasLength(goes ? 1 : 0));
        expect(again.paymentOver(tx), !goes);
        if (!goes) {
          expect(box.files, isEmpty);
          expect(again.handedTxs, isEmpty);
          expect(again.spendable, all);
          expect(again.unfinished, isEmpty, reason: 'it is no failure');
          // Paired again, the billing waits for its receipt no longer and counts nothing for it.
          final then = QrVpnDriver(
              biller: _biller(plan, now: () => t.binding.clock.now()), saveCode: (_) async {}, link: FakeVpn(payCode: payCode), lapsed: again.paymentOver)
            ..aim(added: true, code: _code);
          await t.pump();
          await t.pump(const Duration(seconds: 5));
          expect(then.biller.plan.pending, isNull);
          expect(then.biller.plan.spent, BigInt.zero);
          then.dispose();
        }
        again.dispose();
        await t.pump(const Duration(minutes: 1));
      });
    }

    // The wallet with a top-up whose bytes are on disk and that waits for the link.
    Future<
        ({
          TestChain chain,
          TestNode node,
          MemoryOutbox box,
          List<Map<String, dynamic>> saves,
          QrVpnDriver d,
          QrWalletController c,
          Completer<void> gate,
        })> waitsForLink(WidgetTester t, String payCode) async {
      final net = _net(), box = MemoryOutbox(), chain = _funded(), saves = <Map<String, dynamic>>[];
      final now = net.genesis.timeMs + BigInt.from(86400000);
      final node = TestNode(chain);
      final c = qrOpenWallet(
        seed: _seed,
        network: net,
        saved: null,
        nodes: () => const [QrNodeAddress('own', 30604, ownMachine: true)],
        connect: (_) async => node,
        save: (s) async => saves.add(jsonDecode(jsonEncode(s)) as Map<String, dynamic>),
        hash: (_) => Uint8List(32)..[31] = 1,
        nowMs: () => now,
        outbox: box,
      ).controller;
      await t.runAsync(c.round);
      expect(c.phase, QrWalletPhase.atTip, reason: 'control');
      final proved = Completer<Uint8List>();
      final d = driver(
          FakeVpn(payCode: payCode)..runLow(),
          _biller(_plan(payCode: payCode),
              now: () => t.binding.clock.now(),
              pay: (code, amount, before) =>
                  qrVpnPay(controller: c, book: net.book, prove: (_) => proved.future, payCode: code, amount: amount, beforeHandIn: before)));
      d.aim(added: true, code: _code);
      await t.pump();
      expect(d.biller.paying, isTrue, reason: 'control');
      final gate = Completer<void>();
      node.scanGate = gate.future;
      chain.empty(chain.height + 1);
      unawaited(c.round());
      await t.pump(const Duration(milliseconds: 100));
      proved.complete(Uint8List(0));
      for (var i = 0; i < 100 && box.written.isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 20));
      }
      await t.pump(const Duration(milliseconds: 100));
      expect(box.files, hasLength(1), reason: 'control: the bytes are on disk');
      expect(node.asked, isEmpty, reason: 'control: the link is busy');
      return (chain: chain, node: node, box: box, saves: saves, d: d, c: c, gate: gate);
    }

    for (final (what, leave) in <(String, Future<void> Function(QrVpnDriver d))>[
      ('the pairing code is forgotten', (d) => d.forget()),
      ('the vortice is removed', (d) async => d.aim(added: false, code: _code)),
      ('the user stops auto-pay', (d) => d.biller.stop()),
      ('another app is paired', (d) async => d.aim(added: true, code: _otherCode)),
    ]) {
      // Fails when the wallet file is told that a node may have it before `payable` is asked.
      testWidgets('WH-R18-2: when $what while a top-up waits for the link, the wallet file never says that a node may have it: closed at any moment, it does not go', (t) async {
        final k = await waitsForLink(t, _payeeCode());
        await leave(k.d);
        k.gate.complete();
        await t.pump();
        await t.pump(const Duration(seconds: 5));
        expect(k.node.asked, isEmpty);
        expect(k.box.files, isEmpty);
        for (final s in k.saves) {
          for (final h in s['handed'] as List? ?? const []) {
            if (h is Map && h['payment'] == 1 && h['bytes'] != null) expect(h['ungiven'], 1);
          }
        }
        k.d.dispose();
        k.c.dispose();
        await t.pump(const Duration(minutes: 1));
      });
    }

    for (final (what, added, code, bundle) in const [
      ('nothing changed', true, _code, kQrPrivacyVpnCodeHash),
      ('the pairing code was forgotten', true, '', kQrPrivacyVpnCodeHash),
      ('the vortice was removed', false, _code, kQrPrivacyVpnCodeHash),
      ('this build ships other code of the vortice', true, _code, 'other'),
    ]) {
      // Fail when main.dart does not pass `payable:` to qrOpenWallet, or counts the vortice as added by another
      // rule than the tab and the driver.
      testWidgets('CA-R18-3 / PA-R18-1: the app opened on a top-up no node was given, when $what', (t) async {
        final payCode = _payeeCode();
        final k = await waitsForLink(t, payCode);
        final plan = k.d.biller.plan, state = k.saves.last, bytes = k.box.files.entries.single;
        expect(plan.pending, isNotNull, reason: 'control');
        k.d.dispose();
        k.c.dispose();
        k.gate.complete();
        await t.pump(const Duration(minutes: 1));
        expect(k.node.asked, isEmpty, reason: 'control: closed before it was handed in');
        final session = await _session(t, plan: plan, added: added, code: code, bundle: bundle);
        await t.runAsync(() async {
          await session.qrOutbox.write(bytes.key, bytes.value);
          session.qrState = state;
          await session.persist();
        });
        final node = TestNode(k.chain), goes = what == 'nothing changed';
        await _pumpApp(t, session, FakeVpn(payCode: payCode), node);
        bool held() => (session.qrState?['handed'] as List? ?? const []).isNotEmpty;
        expect(await _until(t, () => goes ? node.asked.isNotEmpty : !held()), isTrue, reason: goes ? 'control: it goes' : 'nothing is kept of it');
        await _run(t, const Duration(seconds: 15));
        expect(node.asked, hasLength(goes ? 1 : 0));
        expect(session.privacyVpnPlan?['pending'], goes || !added || bundle == 'other' ? isNotNull : isNull);
        if (code.isEmpty) {
          // CA-R19-2: another window on this wallet may take over the paying. Fails when settle() keeps the billing.
          expect(await _until(t, () => !session.ownsPrivacyVpnPlan), isTrue);
          // FUX-R18-3: nothing waits for the pairing.
          await _vpnTab(t);
          expect(find.byKey(const Key('vpn-unpaired-receipt')), findsNothing);
          expect(session.privacyVpnPlan?['spent'].toString(), '0');
        }
      }, timeout: const Timeout(Duration(minutes: 5)));
    }

    // Fails when main.dart does not hand the driver whether a top-up may still land.
    testWidgets('CA10-3 / AC10-2: the app opened with a held top-up the user has forgotten: the tab says that one may still land, up to its block, and buys none', (t) async {
      final payCode = _payeeCode();
      final k = await waitsForLink(t, payCode);
      final state = k.saves.last, bytes = k.box.files.entries.single;
      k.d.dispose();
      k.c.dispose();
      k.gate.complete();
      await t.pump(const Duration(minutes: 1));
      final session = await _session(t, plan: _plan(payCode: payCode));
      await t.runAsync(() async {
        await session.qrOutbox.write(bytes.key, bytes.value);
        // As a wallet file has it once a node was given it and refused it.
        final handed = (state['handed'] as List).single as Map;
        handed
          ..remove('ungiven')
          ..['sent'] = 1
          ..['refused'] = 'levy_floor';
        session.qrState = testSealed(state);
        await session.persist();
      });
      final node = TestNode(k.chain), vpn = FakeVpn(payCode: payCode)..runLow();
      await _pumpApp(t, session, vpn, node);
      await _vpnTab(t);
      String note() => t.any(find.byKey(const Key('vpn-money-note'))) ? t.widget<Text>(find.byKey(const Key('vpn-money-note'))).data! : '';
      expect(await _until(t, () => note() == kQrVpnEarlierOpen), isTrue);
      await _rounds(t, vpn, const Duration(seconds: 10));
      expect(note(), kQrVpnEarlierOpen);
      expect(node.asked, isEmpty);
      k.chain.add(items: [qrWireDecode(bytes.value) as Map<String, Object?>]);
      expect(await _until(t, () => note() != kQrVpnEarlierOpen), isTrue, reason: 'a block has it');
    }, timeout: const Timeout(Duration(minutes: 5)));

    // The plan as an older wallet wrote it: a top-up in the history with its opening and not its transaction.
    group('a top-up an older wallet set aside is settled before auto-pay buys again', () {
      const spent = 'The coins of an earlier top-up are spent in a block, but the ShearVPN node has not counted that top-up yet. Auto-pay buys nothing more until it does.';
      const unknown = 'The wallet cannot tell from the chain whether an earlier top-up landed. Auto-pay buys nothing more meanwhile.';
      const elsewhere =
          'The coins of an earlier top-up are spent in a block, but the wallet cannot tell that it was paid to this ShearVPN node, so the node is not asked about it. Auto-pay buys nothing more meanwhile.';
      Map<String, Object?> pending(String why) => {'state': 'pending', 'bytesLeft': 0, 'reason': why};
      final at = DateTime(2015).subtract(const Duration(minutes: 11)).millisecondsSinceEpoch;
      String said(WidgetTester t) => t.any(find.byKey(const Key('vpn-pay-line'))) ? t.widget<Text>(find.byKey(const Key('vpn-pay-line'))).data! : '';

      Future<({ShearSession session, TestNode node, FakeVpn vpn})> opened(WidgetTester t, TestNode node, Map<String, Object?> receipt, Map<String, Object?>? Function(int n) tell, {bool landed = true, String? agreed, bool consented = true, String? first, String? never}) async {
        final session = await _session(
            t,
            plan: QrVpnPlan.fromJson({
              ..._plan(payCode: agreed ?? _payeeCode()).toJson(),
              if (!consented) ...{'consentedRate': null, 'payee': null},
              'spent': '10000000000',
              'lastTopUp': at,
              'history': [
                {'receipt': receipt, 'why': 'refused', 'at': at},
              ],
            }, now: DateTime(2015)));
        final vpn = FakeVpn(payCode: agreed ?? _payeeCode())
          ..tell = tell
          ..runLow();
        final read = Completer<void>();
        if (never != null) node.scanGate = read.future;
        await _pumpApp(t, session, vpn, node);
        await _vpnTab(t);
        if (never != null) {
          expect(await _until(t, () => said(t).isNotEmpty), isTrue);
          await _rounds(t, vpn, const Duration(seconds: 10));
          expect(said(t), isNot(never), reason: 'its blocks are not read yet');
          expect(t.widget<QrPrivacyVpnPanel>(find.byType(QrPrivacyVpnPanel)).driver.chain!(_tx), isNull, reason: 'control');
          read.complete();
        }
        if (landed && agreed == null) {
          expect(await _until(t, () => vpn.receipts.isNotEmpty), isTrue, reason: 'it is offered to the exit');
          expect(vpn.receipts.map(jsonEncode).toSet(), {jsonEncode(receipt)});
        } else {
          expect(await _until(t, () => !landed ? (first == null ? const {kQrVpnEarlierOpen, unknown} : {first}).contains(said(t)) : said(t) == elsewhere), isTrue);
          await _rounds(t, vpn, const Duration(seconds: 62));
          expect(vpn.receipts, isEmpty);
        }
        return (session: session, node: node, vpn: vpn);
      }

      // Whether the plan has another top-up: the wallet may merge coins of its own meanwhile.
      bool bought(ShearSession s) => s.privacyVpnPlan!['lastTopUp'] != at;

      // Some blocks, all of them read, and the time in which one more receipt is told.
      Future<void> goOn(WidgetTester t, ({ShearSession session, TestNode node, FakeVpn vpn}) k, {int blocks = 7}) async {
        k.node.mine();
        k.node.chain.empty(k.node.chain.height + blocks);
        // A build with a pinned block of this network follows no chain with another block there.
        expect(k.node.chain.height, lessThan(_pinned), reason: 'control: the made chain ends below the pinned block');
        await _atTip(t, k.node);
        await _rounds(t, k.vpn, const Duration(seconds: 31));
      }

      Future<void> buysOne(WidgetTester t, ({ShearSession session, TestNode node, FakeVpn vpn}) k) async {
        final s = k.session;
        expect(await _until(t, () => bought(s)), isTrue, reason: 'auto-pay is free again');
        final last = s.privacyVpnPlan!['lastTopUp'];
        await _rounds(t, k.vpn, const Duration(seconds: 62));
        expect(s.privacyVpnPlan!['lastTopUp'], last, reason: 'one, and no other beside it');
        // It is proved in real time, and the clock of the test may run ahead of that: then it is taken back, and
        // counts no more. The earlier one stays counted.
        expect(s.privacyVpnPlan!['spent'], anyOf('10000000000', '20000000000'));
      }

      // The exit's word that it sees none, once or for ever, settles nothing.
      for (final before in [true, false]) {
        testWidgets('it landed ${before ? 'before' : 'after'} the wallet was opened with this version, and the exit ${before ? 'says unseen' : 'answers unseen, chain, busy, store or nothing'} fifty times: none is bought by itself, and it is credited once the exit counts it', (t) async {
          final chain = _funded(), top = _olderTopUp(chain);
          if (before) {
            chain
              ..add(items: [top.item])
              ..empty(chain.height + 12);
          }
          final k = await opened(t, TestNode(chain), top.receipt,
              (n) => before ? pending('unseen') : [pending('unseen'), pending('chain'), pending('busy'), pending('store'), null][n % 5], landed: before);
          if (!before) chain.add(items: [top.item]);
          while (k.vpn.receipts.length < 50) {
            final told = k.vpn.receipts.length;
            chain.add(items: [testStrangerItem(chain.height + 1)]);
            await goOn(t, k, blocks: 1);
            expect(await _until(t, () => k.vpn.receipts.length > told), isTrue, reason: 'told again');
            expect(bought(k.session), isFalse);
          }
          expect(said(t), spent);
          // It is not the last top-up, and the way on is another: nothing of the hour, or of forgetting it.
          expect(find.textContaining('has not counted the last top-up'), findsNothing);
          expect(find.byKey(const Key('vpn-forget')), findsNothing);
          expect(k.session.privacyVpnPlan!['spent'], '10000000000');
          expect(k.vpn.receipts.map(jsonEncode).toSet(), {jsonEncode(top.receipt)});
          k.vpn.tell = (_) => {'state': 'ok', 'bytesLeft': 1, 'reason': before ? null : 'redeemed'};
          expect(await _until(t, () => k.session.privacyVpnPlan!['history'] == null), isTrue);
          await _rounds(t, k.vpn, const Duration(seconds: 48));
          expect(bought(k.session), isFalse, reason: 'it is credited');
          expect(k.session.privacyVpnPlan!['history'], isNull);
          expect(k.session.privacyVpnPlan!['spent'], '10000000000');
          k.vpn.tell = (_) => pending('confirming');
          // Used up, the next one is an ordinary top-up.
          k.vpn.runLow();
          await buysOne(t, k);
        }, timeout: const Timeout(Duration(minutes: 10)));
      }

      // The exit is not asked. However few confirmations it wants, the wallet waits for those it wants itself. With 20
      // the wait ends after the wallet has dropped the anchor that ended the hold.
      for (final minConf in [20, 0]) {
        testWidgets('no block takes it, and the exit wants $minConf confirmations: it is not told, and auto-pay is free once none can, by the wallet\'s own blocks', (t) async {
          final chain = _funded(), k = await opened(t, TestNode(chain), _olderTopUp(chain).receipt, (_) => null, landed: false);
          k.vpn.minConf = minConf;
          expect(await _until(t, () => said(t) == kQrVpnEarlierOpen), isTrue);
          // While the chain adds no note its old anchors stay good, though more blocks go by than an anchor is good for.
          await goOn(t, k, blocks: qrMinableMost + 1);
          expect(bought(k.session), isFalse);
          expect(said(t), kQrVpnEarlierOpen);
          chain.add(items: [testStrangerItem(chain.height + 1)]);
          final from = chain.height;
          int? settled;
          final told = <String>[];
          while (!bought(k.session) && chain.height < from + 200) {
            if (((k.session.privacyVpnPlan!['history'] as List).first as Map)['settled'] == 1) settled ??= chain.height;
            told.add(said(t));
            if (said(t) == kQrVpnEarlierPast) {
              expect(find.textContaining('may still be counted'), findsNothing);
              expect(find.byKey(const Key('vpn-anyway')), findsNothing, reason: 'it ends by itself');
            }
            await goOn(t, k, blocks: 3);
          }
          // From the last anchor with the old root up to the last block that can name it, and the exit's own count.
          expect(settled ?? chain.height, greaterThan(from + 50));
          expect(chain.height, lessThan(from + 110), reason: 'and no longer than that');
          // Once no block can take it the line says so.
          expect(told, containsAllInOrder([kQrVpnEarlierOpen, 'An earlier top-up can land no more. Auto-pay goes on after some more blocks.']));
          await buysOne(t, k);
          final h = (k.session.privacyVpnPlan!['history'] as List).first as Map;
          expect((h['why'], h['settled']), ('refused', 1));
          expect(k.vpn.receipts.map(jsonEncode), isNot(contains(jsonEncode(h['receipt']))));
        }, timeout: const Timeout(Duration(minutes: 10)));
      }

      testWidgets('CA11-1 / WH-U11-2: the exit says confirming, and another branch takes the block back: it is settled by the wallet\'s own blocks all the same', (t) async {
        final chain = _funded(), top = _olderTopUp(chain), node = BranchNode(chain), branch = _branch(chain, 25, 30);
        chain
          ..add(items: [top.item])
          ..empty(28);
        final k = await opened(t, node, top.receipt, (_) => pending('confirming'));
        expect(await _until(t, () => said(t) == spent), isTrue, reason: 'control');
        node.now = branch;
        k.vpn.tell = (_) => pending('unseen');
        expect(await _until(t, () => said(t) == kQrVpnEarlierOpen), isTrue);
        branch.add(items: [testStrangerItem(branch.height + 1)]);
        while (!bought(k.session) && branch.height < 230) {
          await goOn(t, k);
        }
        await buysOne(t, k);
      }, timeout: const Timeout(Duration(minutes: 10)));

      final other = qrEncodePayCode(qrMainPayCode(QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x34), addressIndex: 0));
      Future<void> agrees(WidgetTester t) async {
        await t.ensureVisible(find.byKey(const Key('vpn-consent')));
        await t.tap(find.byKey(const Key('vpn-consent')));
        await t.pump();
      }

      testWidgets('the plan agreed last to pay another exit than the one a block says was paid: that one is told nothing; paired with the other again, it is told, and counts it', (t) async {
        final chain = _funded(), top = _olderTopUp(chain);
        chain
          ..add(items: [top.item])
          ..empty(chain.height + 12);
        final k = await opened(t, TestNode(chain), top.receipt, (_) => {'state': 'ok', 'bytesLeft': 1, 'reason': null}, agreed: other);
        expect(said(t), elsewhere);
        expect(bought(k.session), isFalse);
        k.vpn.payCode = _payeeCode();
        expect(await _until(t, () => k.vpn.receipts.isNotEmpty), isTrue);
        expect(k.vpn.receipts.map(jsonEncode).toSet(), {jsonEncode(top.receipt)});
        expect(await _until(t, () => k.session.privacyVpnPlan!['history'] == null && k.session.privacyVpnPlan!['pending'] == null), isTrue, reason: 'counted');
        expect(bought(k.session), isFalse);
      });

      testWidgets('auto-pay was off when the wallet was updated: a top-up a block has is told to the exit it was paid to, and nothing is paid', (t) async {
        final chain = _funded(), top = _olderTopUp(chain);
        chain
          ..add(items: [top.item])
          ..empty(chain.height + 12);
        final k = await opened(t, TestNode(chain), top.receipt, (_) => pending('confirming'), consented: false);
        expect(said(t), kQrVpnNeedConsent);
        // That it is open is said all the same.
        expect(t.widget<Text>(find.byKey(const Key('vpn-top-up'))).data, spent.split(' Auto-pay ').first);
        k.vpn.tell = (_) => {'state': 'ok', 'bytesLeft': 1, 'reason': null};
        expect(await _until(t, () => k.session.privacyVpnPlan!['history'] == null), isTrue);
        expect(bought(k.session), isFalse);
      });

      testWidgets('paired with another exit than the one it was paid to, the receipt of the last top-up stays in the wallet, also once the user agrees to pay that one', (t) async {
        final chain = _funded(), top = _olderTopUp(chain);
        chain
          ..add(items: [top.item])
          ..empty(chain.height + 12);
        final session = await _session(t, plan: _plan(payCode: _payeeCode(), pending: top.receipt, pendingTx: top.tx));
        final vpn = FakeVpn(payCode: other)
          ..why = 'unseen'
          ..runLow();
        await _pumpApp(t, session, vpn, TestNode(chain));
        await _vpnTab(t);
        expect(await _until(t, () => said(t) == kQrVpnNewPayee), isTrue, reason: 'control');
        await _rounds(t, vpn, const Duration(seconds: 62));
        expect(vpn.receipts, isEmpty);
        await agrees(t);
        await _rounds(t, vpn, const Duration(seconds: 62));
        expect(session.privacyVpnPlan!['payee'], qrVpnPayee(other), reason: 'control');
        expect(vpn.receipts, isEmpty);
        // FUX-U12-1 / WH-U12-2 / VS-U12-3: and nothing says that this one counts it.
        expect(find.textContaining('waiting for the VPN to count it'), findsNothing);
        expect(find.textContaining('the ShearVPN node counts it once'), findsNothing);
        expect(said(t), contains('for another pay code, so this ShearVPN node is not asked about it'));
        expect(t.widget<Text>(find.byKey(const Key('vpn-forget-line'))).data, startsWith('The last top-up, for another pay code,'));
      });

      // One that was refused, and one made anew with the same coins, that landed and was counted before the update.
      testWidgets('CA12-2: a block has another payment of the same coins: it is not said that this one went to another pay code', (t) async {
        final chain = _funded(), top = _olderTopUp(chain), again = _olderTopUp(chain);
        expect(again.receipt['rho'], top.receipt['rho'], reason: 'control');
        expect(again.receipt['r'], isNot(top.receipt['r']), reason: 'control');
        chain
          ..add(items: [again.item])
          ..empty(chain.height + 12);
        final session = await _session(t,
            plan: QrVpnPlan.fromJson({
              ..._plan(payCode: _payeeCode()).toJson(),
              'lastTopUp': at,
              'history': [
                {'receipt': top.receipt, 'why': 'refused', 'at': at},
              ],
            }, now: DateTime(2015)));
        final vpn = FakeVpn(payCode: _payeeCode())..runLow();
        await _pumpApp(t, session, vpn, TestNode(chain));
        await _vpnTab(t);
        expect(await _until(t, () => said(t).startsWith('The coins of an earlier top-up are spent') || said(t).contains('another pay code')), isTrue);
        expect(said(t), isNot(contains('went to another pay code')));
        expect(vpn.receipts, isEmpty);
      });

      // With the tab never opened: the rounds go on while a receipt is open.
      testWidgets('CA12-1: auto-pay is stopped, and a receipt the older wallet waited for has landed: it is told, and counted', (t) async {
        final chain = _funded(), top = _olderTopUp(chain);
        chain
          ..add(items: [top.item])
          ..empty(chain.height + 12);
        final session = await _session(t,
            plan: QrVpnPlan.fromJson({..._plan(agreed: false).toJson(), 'spent': '10000000000', 'lastTopUp': at, 'pending': top.receipt, 'pendingAt': at}, now: DateTime(2015)));
        final vpn = FakeVpn(payCode: _payeeCode())
          ..tell = ((_) => {'state': 'ok', 'bytesLeft': 1, 'reason': null})
          ..runLow();
        await _pumpApp(t, session, vpn, TestNode(chain));
        expect(await _until(t, () => vpn.receipts.isNotEmpty), isTrue);
        expect(vpn.receipts.map(jsonEncode).toSet(), {jsonEncode(top.receipt)});
        expect(await _until(t, () => session.privacyVpnPlan!['history'] == null && session.privacyVpnPlan!['pending'] == null), isTrue, reason: 'counted');
        await _run(t, const Duration(seconds: 5));
        final asked = vpn.count('status');
        await _run(t, const Duration(seconds: 10));
        expect(vpn.count('status'), asked, reason: 'nothing is open any more');
      });

      testWidgets('FUX-U11-3: with the pairing code forgotten its receipt is said to be of an earlier top-up, not of the last', (t) async {
        final chain = _funded(), top = _olderTopUp(chain);
        chain.add(items: [top.item]);
        await opened(t, TestNode(chain), top.receipt, (_) => pending('unseen'));
        await t.ensureVisible(find.byKey(const Key('vpn-code-forget')));
        await t.tap(find.byKey(const Key('vpn-code-forget')));
        String line() => t.any(find.byKey(const Key('vpn-unpaired-receipt'))) ? t.widget<Text>(find.byKey(const Key('vpn-unpaired-receipt'))).data! : '';
        expect(await _until(t, () => line().isNotEmpty), isTrue);
        expect(line(), startsWith('An earlier top-up, 0.10 SHE, is not counted yet.'));
      });

      testWidgets('its coin went to another transaction, and auto-pay was off: it is free once no block can take it', (t) async {
        final chain = _funded(), top = _olderTopUp(chain);
        chain.add(items: [_olderTopUp(chain, amount: testShe).item]);
        final k = await opened(t, TestNode(chain), top.receipt, (_) => null, landed: false, consented: false, first: kQrVpnNeedConsent);
        await agrees(t);
        final from = chain.height;
        while (!bought(k.session) && chain.height < from + 200) {
          await goOn(t, k);
        }
        await buysOne(t, k);
      }, timeout: const Timeout(Duration(minutes: 10)));

      testWidgets('it landed, and the exit says that it is too old to count: the history says so, and auto-pay goes on', (t) async {
        final chain = _funded(), top = _olderTopUp(chain);
        chain
          ..add(items: [top.item])
          ..empty(chain.height + 12);
        final k = await opened(t, TestNode(chain), top.receipt, (_) => {'state': 'rejected', 'bytesLeft': 0, 'reason': 'old'});
        expect(await _until(t, () => ((k.session.privacyVpnPlan!['history'] as List).first as Map)['settled'] == 1), isTrue);
        k.vpn.tell = (_) => pending('confirming'); // of the next one
        await buysOne(t, k);
        expect(t.widget<Text>(find.byKey(const Key('vpn-history'))).data, endsWith('Landed but not credited, in a block too old for the node to check: 0.10 SHE.'));
        final h = (k.session.privacyVpnPlan!['history'] as List).first as Map;
        expect((h['why'], h['settled']), ('rejected old', 1));
      }, timeout: const Timeout(Duration(minutes: 5)));

      testWidgets('its coins are not among this wallet\'s: none is bought by itself, the tab says that it cannot tell, and the user may go on', (t) async {
        // Before its blocks are read nothing is known of it: then too it is not said that it may still land.
        final chain = _funded(), k = await opened(t, TestNode(chain), _receipt, (_) => pending('unseen'), landed: false, first: unknown, never: kQrVpnEarlierOpen);
        for (var i = 0; i < 20; i++) {
          if (i % 3 == 0) chain.add(items: [testStrangerItem(chain.height + 1)]);
          await goOn(t, k);
          expect(bought(k.session), isFalse);
        }
        expect(said(t), unknown);
        expect(t.widget<Text>(find.byKey(const Key('vpn-anyway-warning'))).data, startsWith('An earlier top-up may still be counted; topping up now may pay twice.'));
        await t.ensureVisible(find.byKey(const Key('vpn-anyway')));
        await t.tap(find.byKey(const Key('vpn-anyway')));
        await t.pump();
        await buysOne(t, k);
        expect(find.byKey(const Key('vpn-anyway')), findsNothing);
      }, timeout: const Timeout(Duration(minutes: 10)));
    });

    // Fails when the driver leaves a top-up the wallet has dropped to its next round with a bill.
    for (final code in ['', _code]) {
      testWidgets('FUX-R18-3: a top-up the wallet knows did not go is waited for no longer at once, ${code.isEmpty ? 'with no app paired' : 'though the paired app does not answer'}', (t) async {
        var over = false;
        final d = QrVpnDriver(
            biller: _biller(_plan(pending: _receipt, pendingTx: _tx), now: () => t.binding.clock.now()),
            saveCode: (_) async {},
            link: FakeVpn()..gate = Completer<void>(),
            lapsed: (tx) => over && tx == _tx)
          ..aim(added: true, code: code);
        await t.pump();
        expect(d.settle(), isFalse);
        expect(d.biller.plan.pending, isNotNull, reason: 'control');
        over = true;
        expect(d.settle(), isTrue);
        await t.pump();
        expect(d.biller.plan.pending, isNull);
        expect(d.settle(), isFalse);
        d.dispose();
      });
    }

    // What has left the wallet stays held until the chain settles it, and auto-pay waits for that.
    for (final (what, later) in const [('at its first hand-in', false), ('when it is handed in again', true)]) {
      testWidgets('R4: a top-up that has left this wallet (refused $what) stays held until the chain settles it, and auto-pay waits for that: past ten minutes, once it was forgotten, and after another start', (t) async {
        final payCode = _payeeCode(), net = _net(), box = MemoryOutbox(), chain = _funded(), saves = <Map<String, dynamic>>[];
        final now = net.genesis.timeMs + BigInt.from(86400000);
        final node = TestNode(chain)..answerOf = (n) => QrSubmitAnswer(false, later && n == 0 ? 'mempool_full' : 'levy_floor');
        Duration clock() => t.binding.clock.now().difference(DateTime(2015));
        QrWalletController open(Map<String, dynamic>? saved) => qrOpenWallet(
              seed: _seed,
              network: net,
              saved: saved,
              nodes: () => const [QrNodeAddress('own', 30604, ownMachine: true)],
              connect: (_) async => node,
              save: (s) async => saves.add(jsonDecode(jsonEncode(s)) as Map<String, dynamic>),
              hash: (_) => Uint8List(32)..[31] = 1,
              nowMs: () => now,
              outbox: box,
              clock: clock,
            ).controller;
        QrVpnDriver drive(QrWalletController c, QrVpnPlan plan) {
          final d = QrVpnDriver(
              biller: _biller(plan,
                  now: () => t.binding.clock.now(),
                  pay: (code, amount, before) =>
                      qrVpnPay(controller: c, book: net.book, prove: (_) async => Uint8List(0), payCode: code, amount: amount, beforeHandIn: before)),
              saveCode: (_) async {},
              link: FakeVpn(payCode: payCode)..runLow(),
              lapsed: (tx) => c.didNotGo(tx) || c.paymentOver(tx),
              open: () => c.paymentOpen);
          c.addListener(d.settle);
          return d..aim(added: true, code: _code);
        }

        var c = open(null);
        await t.runAsync(c.round);
        var d = drive(c, _plan(payCode: payCode));
        for (var i = 0; i < 200 && node.asked.isEmpty; i++) {
          await t.pump(const Duration(milliseconds: 50));
        }
        expect(node.asked, hasLength(1), reason: 'control');
        await t.pump(const Duration(seconds: 2));
        final tx = d.biller.plan.pendingTx;
        if (later) {
          chain.empty(chain.height + 1);
          await t.pump(const Duration(seconds: 11));
          await t.runAsync(c.round);
          expect(node.asked, hasLength(2), reason: 'control: handed in again');
        }
        final asked = node.asked.length;
        Future<void> waits(Duration time) async {
          for (var left = time; left > Duration.zero; left -= const Duration(minutes: 1)) {
            await t.pump(const Duration(minutes: 1));
          }
          await t.runAsync(c.round);
          await t.pump(const Duration(seconds: 3));
          expect(node.asked, hasLength(asked), reason: 'no second top-up');
          expect(c.handedTxs, hasLength(1));
        }

        await waits(const Duration(minutes: 25));
        expect(tx, isNotNull);
        expect(d.biller.plan.pendingTx, tx);
        expect(d.biller.plan.spent, _topUp);
        expect(c.paymentOver(tx!), isFalse);
        // Another start, on the plan and the wallet file as kept.
        final plan = QrVpnPlan.fromJson(jsonDecode(jsonEncode(d.biller.plan.toJson())), now: t.binding.clock.now());
        d.dispose();
        c.dispose();
        c = open(saves.last);
        await t.runAsync(c.round);
        d = drive(c, plan);
        await waits(const Duration(minutes: 45));
        expect(d.biller.plan.pendingTx, tx);
        // The user may forget one the exit has not counted for an hour: it may still land all the same.
        expect(await d.biller.forgetPending(), isTrue, reason: 'control');
        await waits(const Duration(minutes: 25));
        expect(d.biller.note, kQrVpnEarlierOpen);
        // Settled: the next one may go.
        chain.add(items: [node.asked.first]);
        node.answerOf = null;
        await t.runAsync(c.round);
        expect(c.handedTxs, isEmpty, reason: 'control: it landed');
        for (var i = 0; i < 200 && node.asked.length == asked; i++) {
          await t.pump(const Duration(seconds: 2));
        }
        expect(node.asked, hasLength(asked + 1));
        d.dispose();
        c.dispose();
        await t.pump(const Duration(minutes: 1));
      });
    }

    // Fails when settle() leaves the note.
    testWidgets('FUX-R19-2: once a top-up a node refused is settled its note goes', (t) async {
      var over = false;
      final d = QrVpnDriver(
          biller: _biller(_plan(), now: () => t.binding.clock.now(), pay: (_, amount, before) async {
            await before(QrVpnOpening(value: amount, rho: 'cd' * 48, r: 'ef' * 32, tx: _tx));
            throw QrError(qrHandInRefused);
          }),
          saveCode: (_) async {},
          link: FakeVpn()..runLow(),
          lapsed: (tx) => over && tx == _tx)
        ..aim(added: true, code: _code);
      for (var i = 0; i < 20 && d.biller.note != kQrVpnRefusedHeld; i++) {
        await t.pump();
      }
      expect(d.biller.note, kQrVpnRefusedHeld, reason: 'control');
      expect(d.biller.plan.pending, isNotNull, reason: 'control');
      over = true;
      expect(d.settle(), isTrue);
      await t.pump();
      expect(d.biller.plan.pending, isNull);
      expect(d.biller.note, isNull);
      expect(qrVpnTopUpLine(plan: d.biller.plan, need: 3, chain: null, payee: qrVpnPayee('she1test')), contains('no block can take it now'));
      d.dispose();
    });

    testWidgets('CA-R15-F1: nor one whose receipt is being saved when the pairing code is forgotten: it is taken back', (t) async {
      final saving = Completer<void>();
      var handed = 0;
      final vpn = FakeVpn()..runLow();
      final d = driver(
          vpn,
          QrVpnBiller(
            plan: _plan(),
            save: (p) async {
              if (p.pending != null) await saving.future;
            },
            pay: (_, amount, before) async {
              await before(QrVpnOpening(value: amount, rho: 'cd' * 48, r: 'ef' * 32, tx: _tx));
              handed += 1;
            },
            spendable: () => BigInt.from(10).pow(12),
            levy: BigInt.from(1000),
            now: () => t.binding.clock.now(),
          ));
      d.aim(added: true, code: _code);
      await t.pump();
      expect(d.biller.paying, isTrue, reason: 'control');
      await d.forget();
      saving.complete();
      await t.pump();
      await t.pump(const Duration(seconds: 5));
      expect(handed, 0);
      expect(d.biller.plan.pending, isNull);
      expect(d.biller.plan.spent, BigInt.zero);
      d.dispose();
    });

    testWidgets('CA-R15-F1: a top-up handed in before the code was forgotten keeps its receipt, the page says so, and it is sent once the wallet is paired again', (t) async {
      final vpn = FakeVpn();
      final d = driver(vpn, _biller(_plan(pending: _receipt, pendingTx: _tx), now: () => t.binding.clock.now()));
      d.aim(added: true, code: '');
      await t.pumpWidget(MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: VpnHost(driver: d, child: QrPrivacyVpnPanel(driver: d)))),
      ));
      await t.pump();
      await t.pump();
      final line = find.byKey(const Key('vpn-unpaired-receipt'));
      expect(t.widget<Text>(line).data, allOf(contains('0.10 SHE'), contains('pair')));
      expect(vpn.receipts, isEmpty);
      expect(d.biller.plan.pending, isNotNull);
      d.aim(added: true, code: _code);
      await t.pump();
      await t.pump(const Duration(seconds: 2));
      expect(vpn.receipts, isNotEmpty);
      expect(line, findsNothing);
    });

    testWidgets('WH-R15-2 / FUX-R15-5: after a top-up no block can take, the next is made once the ten minutes are over; the lapsed one leaves room under the cap', (t) async {
      final gone = <String>{};
      final vpn = FakeVpn()..runLow();
      final w = topping(t, vpn, chain: (_) => (tip: 100, block: null), lapsed: gone.contains);
      await t.pump();
      expect(w.paid, hasLength(1), reason: 'control');
      expect(w.d.biller.plan.spent, _topUp, reason: 'control: the cap is used up');
      gone.add('50' * 48);
      await t.pump(const Duration(seconds: 2));
      expect(w.d.biller.plan.pending, isNull);
      expect(w.d.biller.plan.spent, BigInt.zero);
      expect(w.d.biller.plan.history.single['why'], 'lapsed');
      final told = vpn.receipts.length;
      await t.pump(const Duration(minutes: 5));
      expect(w.paid, hasLength(1));
      expect(vpn.receipts, hasLength(told), reason: 'its receipt is not sent any more');
      await t.pump(const Duration(minutes: 6));
      expect(w.paid, hasLength(2));
      expect(w.d.biller.plan.spent, _topUp);
      expect(w.d.biller.plan.pendingTx, '51' * 48);
      w.d.dispose();
    });

    testWidgets('WH-R15-2: a change of branch whose block holds that top-up after all brings its receipt back, and nothing is paid twice for it', (t) async {
      final gone = <String>{};
      int? block;
      final vpn = FakeVpn()..runLow();
      final w = topping(t, vpn, chain: (_) => (tip: 100, block: block), lapsed: gone.contains);
      await t.pump();
      final receipt = w.d.biller.plan.pending;
      gone.add('50' * 48);
      await t.pump(const Duration(seconds: 2));
      expect(w.d.biller.plan.pending, isNull, reason: 'control');
      // The wallet file is read back in between.
      expect(QrVpnPlan.fromJson(jsonDecode(jsonEncode(w.d.biller.plan.toJson()))).history.single['tx'], '50' * 48);
      gone.clear();
      block = 99;
      await t.pump(const Duration(seconds: 2));
      final plan = w.d.biller.plan;
      expect(plan.pending, receipt);
      expect(plan.pendingTx, '50' * 48);
      expect(plan.spent, _topUp);
      expect(plan.history, isEmpty);
      expect(qrVpnTopUpLine(plan: plan, need: 3, chain: w.d.chain, payee: plan.pendingPayee!), 'Top-up 0.10 SHE: 2 of 3 confirmations');
      final told = vpn.receipts.length;
      await t.pump(const Duration(minutes: 11));
      expect(vpn.receipts.length, greaterThan(told));
      expect(w.paid, hasLength(1));
      w.d.dispose();
    });

    testWidgets('FUX-R15-6: counted names no amount: the exit credits at its rate of then, and its answer does not say how much', (t) async {
      final vpn = FakeVpn()
        ..rate = _rate * BigInt.two
        ..answer = 'ok';
      final d = driver(vpn, _biller(_plan(pending: _receipt, pendingTx: _tx), now: () => t.binding.clock.now()));
      d.aim(added: true, code: _code);
      await t.pump();
      expect(d.biller.plan.pending, isNull, reason: 'control');
      expect(qrVpnTopUpLine(plan: d.biller.plan, need: 3, chain: null, payee: qrVpnPayee('she1test')), 'Top-up 0.10 SHE: counted');
      d.dispose();
    });

    testWidgets('after Stop the proof of a payment already made is still sent, and then nothing more', (t) async {
      final vpn = FakeVpn()..runLow();
      var pays = 0;
      final d = driver(vpn, _biller(_plan(pending: _receipt), now: () => t.binding.clock.now(), pay: (_, _, _) async => pays++));
      await d.biller.stop();
      d.aim(added: true, code: _code);
      await t.pump();
      expect(vpn.receipts, hasLength(1));
      await t.pump(const Duration(seconds: 31));
      await t.pump(const Duration(seconds: 2));
      expect(vpn.receipts.length, greaterThan(1));
      vpn.answer = 'ok';
      await t.pump(const Duration(seconds: 31));
      await t.pump(const Duration(seconds: 2));
      expect(d.biller.plan.pending, isNull);
      final asked = vpn.calls.length;
      await t.pump(const Duration(minutes: 5));
      expect(vpn.calls.length, asked);
      expect(pays, 0);
      d.dispose();
    });

    testWidgets('a higher rate or a new payee is still asked for, with the tab closed', (t) async {
      for (final (vpn, step) in [
        (FakeVpn()..rate = _rate + BigInt.one, isA<QrVpnReconsent>()),
        (FakeVpn(payCode: 'she1other'), isA<QrVpnNewPayee>()),
      ]) {
        vpn.runLow();
        var pays = 0;
        final d = driver(vpn, _biller(_plan(), now: () => t.binding.clock.now(), pay: (_, _, _) async => pays++));
        d.aim(added: true, code: _code);
        await t.pump();
        await t.pump(const Duration(seconds: 10));
        expect(d.biller.step, step);
        expect(pays, 0);
        d.dispose();
      }
    });

    testWidgets('closed in the middle of a call, or of a payment, it calls nothing more', (t) async {
      final vpn = FakeVpn()..gate = Completer<void>();
      final d = driver(vpn, _biller(_plan(pending: _receipt), now: () => t.binding.clock.now()));
      d.aim(added: true, code: _code);
      await t.pump();
      expect(vpn.calls, ['status']);
      d.dispose();
      vpn.gate!.complete();
      await t.pump();
      expect(vpn.calls, ['status']);

      final low = FakeVpn()..runLow();
      final proved = Completer<void>();
      final e = driver(
          low,
          _biller(_plan(), now: () => t.binding.clock.now(), pay: (_, amount, before) async {
            await proved.future;
            await before(QrVpnOpening(value: amount, rho: 'cd' * 48, r: 'ef' * 32, tx: _tx));
          }));
      e.aim(added: true, code: _code);
      await t.pump();
      e.dispose();
      proved.complete();
      await t.pump();
      expect(low.receipts, isEmpty);
      expect(e.biller.plan.pending, isNotNull, reason: 'kept: it is sent when the wallet opens again');
    });

    test('a call to the VPN app in flight ends when the link is cancelled', () async {
      final silent = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(silent.close);
      final reached = Completer<void>();
      silent.listen((s) {
        s.listen((_) {
          if (!reached.isCompleted) reached.complete();
        }, onError: (_) {}, onDone: s.destroy);
      });
      // The program answers nothing, and the call has a day: only the cancel ends it.
      final link = QrPrivacyVpnLink(dial: () => Socket.connect(InternetAddress.loopbackIPv4, silent.port), callLimit: const Duration(days: 1));
      final asked = link.status(_code);
      await reached.future;
      link.cancel();
      expect((await asked).state, 'error');
    });
  });

  // Fails when a call does not look, once its dial is through, whether it was ended meanwhile
  // (QrPrivacyVpnLink._call without `cancels != _cancels`).
  test('WH-R15-5: a call still dialling when the wallet closes sends nothing once the dial is through', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final got = <int>[];
    final ended = Completer<void>();
    server.listen((s) {
      s.listen(got.addAll, onError: (_) {}, onDone: () {
        s.destroy();
        if (!ended.isCompleted) ended.complete();
      });
    });
    final dialled = Completer<Socket>();
    final link = QrPrivacyVpnLink(dial: () => dialled.future, callLimit: const Duration(days: 1));
    final asked = link.status(_code);
    link.cancel();
    dialled.complete(await Socket.connect(InternetAddress.loopbackIPv4, server.port));
    expect((await asked).state, 'noApp');
    await ended.future;
    expect(got, isEmpty);
  });

  group('the top-up line', () {
    String? line(QrVpnPlan plan, {({int tip, int? block})? at, int need = 3}) => qrVpnTopUpLine(plan: plan, need: need, payee: qrVpnPayee('she1test'), chain: (tx) {
          expect(tx, _tx);
          return at;
        });
    final pending = _plan(pending: _receipt, pendingTx: _tx);

    test('in no block: waiting for a block', () {
      expect(line(pending, at: (tip: 30, block: null)), 'Top-up 0.10 SHE: waiting for a block');
    });

    test('in a block: the count, of the number the exit needs', () {
      expect(line(pending, at: (tip: 30, block: 30)), 'Top-up 0.10 SHE: 1 of 3 confirmations');
      expect(line(pending, at: (tip: 32, block: 30), need: 9), 'Top-up 0.10 SHE: 3 of 9 confirmations');
      expect(line(pending, at: (tip: 32, block: 30), need: 20), 'Top-up 0.10 SHE: 3 of 20 confirmations');
    });

    test('the count is the exit\'s: the payment\'s block is the first, so 9 of 9 is the tip 8 blocks on', () {
      // shear-privacy-vpn spv_node/billing.py: "confirming" while tip - height + 1 < min_conf.
      expect(line(pending, at: (tip: 107, block: 100), need: 9), 'Top-up 0.10 SHE: 8 of 9 confirmations');
      expect(line(pending, at: (tip: 108, block: 100), need: 9), 'Top-up 0.10 SHE: confirmed, waiting for the VPN to count it');
    });

    test('with all of them: confirmed, and counted only on the exit\'s word', () {
      expect(line(pending, at: (tip: 32, block: 30)), 'Top-up 0.10 SHE: confirmed, waiting for the VPN to count it');
      expect(line(pending, at: (tip: 900, block: 30)), 'Top-up 0.10 SHE: confirmed, waiting for the VPN to count it');
    });

    test('not at the tip: catching up, no count', () {
      expect(line(pending), 'Top-up 0.10 SHE: the wallet is catching up');
      expect(qrVpnTopUpLine(plan: pending, need: 3, chain: null, payee: qrVpnPayee('she1test')), 'Top-up 0.10 SHE: the wallet is catching up');
    });

    test('counted: said from the plan as read back from the wallet file', () {
      final read = QrVpnPlan.fromJson(jsonDecode(jsonEncode(_plan(counted: _topUp).toJson())));
      expect(line(read), 'Top-up 0.10 SHE: counted');
    });

    test('refused by the exit: said from the plan as read back, until the user agrees again', () {
      final read = QrVpnPlan.fromJson(jsonDecode(jsonEncode(pending.discarding('rejected old', 1).copy(clearConsent: true).toJson())));
      expect(line(read),
          'Top-up 0.10 SHE: not counted, it was in a block too old for the node to check. Agree again to turn auto-pay back on. The payment is kept in this wallet\'s Privacy VPN history.');
      expect(line(read.copy(consentedRate: _rate, payee: qrVpnPayee('she1test'))), isNull);
    });

    test('nothing to say: no top-up, one the user forgot, or a receipt kept by an older wallet', () {
      expect(line(_plan()), isNull);
      expect(line(pending.discarding('forgotten', 1)), isNull);
      expect(line(_plan(pending: _receipt)), isNull, reason: 'the older wallet did not keep which transaction it is');
    });

    test('the plan keeps which transaction it is, and drops it with the receipt', () {
      final read = QrVpnPlan.fromJson(jsonDecode(jsonEncode(pending.toJson())));
      expect(read.pendingTx, _tx);
      expect(read.copy(clearPending: true).pendingTx, isNull);
      expect(QrVpnPlan.fromJson({...pending.toJson(), 'pendingTx': 'zz'}).pendingTx, isNull);
      final next = _plan(counted: _topUp).copy(pending: _receipt, pendingTx: _tx);
      expect(next.counted, isNull, reason: 'the line is about the newest top-up');
    });

    testWidgets('the card shows it in place of the general line, and the new words of the agreement', (t) async {
      ({int tip, int? block})? at;
      final d = QrVpnDriver(biller: _biller(pending, now: () => t.binding.clock.now()), saveCode: (_) async {}, link: FakeVpn(), chain: (_) => at)..aim(added: true, code: _code);
      await t.pumpWidget(MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: VpnHost(driver: d, child: QrPrivacyVpnPanel(driver: d)))),
      ));
      await t.pump();
      await t.pump();
      expect(_line(t), 'Top-up 0.10 SHE: the wallet is catching up');
      expect(find.text(kQrVpnWaitReceipt), findsNothing);
      at = (tip: 31, block: 30);
      await t.pump(const Duration(seconds: 2));
      await t.pump();
      expect(_line(t), 'Top-up 0.10 SHE: 2 of 3 confirmations');
      expect(find.textContaining('while the wallet is open'), findsOneWidget);
      expect(find.textContaining('On a phone, Android can pause the wallet while it is in the background; it carries on when you come back.'), findsOneWidget);
      expect(find.textContaining('while this tab is open'), findsNothing);
      expect(find.byKey(const Key('vpn-consent')), findsNothing, reason: 'a wallet that agreed is not asked again');
    });

    testWidgets('a receipt an older wallet kept still shows the general line', (t) async {
      final d = QrVpnDriver(biller: _biller(_plan(pending: _receipt), now: () => t.binding.clock.now()), saveCode: (_) async {}, link: FakeVpn(), chain: (_) => (tip: 5, block: null))
        ..aim(added: true, code: _code);
      await t.pumpWidget(MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: VpnHost(driver: d, child: QrPrivacyVpnPanel(driver: d)))),
      ));
      await t.pump();
      await t.pump();
      expect(_line(t), '');
      expect(find.text(kQrVpnWaitReceipt), findsOneWidget);
    });
  });
}
