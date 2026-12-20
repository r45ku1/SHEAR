// The Privacy VPN vortice's pay-per-use billing (C-1241): consent, re-consent when the rate
// rises, the monthly cap, the top-up trigger, the month rollover, and that nothing is paid
// without consent. The vortice pays from Spendable to the node's pay code and hands the
// payment's opening to the app; the app never spends.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart' as c;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_privacy_vpn.dart';
import 'package:shear_wallet/qr/qr_privacy_vpn_billing.dart';
import 'package:shear_wallet/qr/qr_privacy_vpn_panel.dart';
import 'package:shear_wallet/qr/qr_suite.dart' show QrError;
import 'package:shear_wallet/shear_session.dart';

const _code = 'ABCDEFGHJKLMNPQRSTUVWXYZ';
final _rate = BigInt.from(1000000000); // 0.01 SHE per GiB
final _gib = BigInt.one << 30;
final _levy = BigInt.from(1000);
final _july = DateTime(2027, 7, 15, 12);

QrVpnBill _bill({BigInt? rate, String state = 'none', BigInt? left, bool credit = true}) =>
    QrVpnBill(rate: rate ?? _rate, payCode: 'she1test', minConf: 9, state: state, bytesLeft: left ?? BigInt.zero, credit: credit);

QrVpnPlan _plan({BigInt? consented, BigInt? cap, BigInt? spent, String month = '2027-07', Map<String, Object?>? pending, String payCode = 'she1test', int? lastTopUp, bool awaitingUse = false, int? pendingAt}) =>
    QrVpnPlan(
      secret: 'ab' * 32,
      consentedRate: consented,
      payee: consented == null ? null : qrVpnPayee(payCode),
      cap: cap ?? BigInt.from(50000000000), // 0.50 SHE a month
      month: month,
      spent: spent ?? BigInt.zero,
      pending: pending,
      pendingAt: pendingAt ?? (pending == null ? null : _july.millisecondsSinceEpoch),
      lastTopUp: lastTopUp,
      awaitingUse: awaitingUse,
    );

QrVpnStep _next(QrVpnPlan p, QrVpnBill? b, {BigInt? spendable}) =>
    qrVpnNextStep(plan: p, bill: b, spendable: spendable ?? BigInt.from(10).pow(12), levy: _levy, now: _july);

void main() {
  group('when the vortice pays', () {
    test('nothing is paid without consent', () {
      expect(_next(_plan(), _bill()), isA<QrVpnNeedConsent>());
    });

    test('with consent and no credit it buys 10 GiB at the advertised rate', () {
      final s = _next(_plan(consented: _rate), _bill());
      expect(s, isA<QrVpnPay>());
      expect((s as QrVpnPay).amount, _rate * BigInt.from(10));
      expect(s.payCode, 'she1test');
    });

    test('it tops up once less than 2 GiB is left, or the credit ran out', () {
      expect(_next(_plan(consented: _rate), _bill(state: 'ok', left: _gib * BigInt.two)), isA<QrVpnIdle>());
      expect(_next(_plan(consented: _rate), _bill(state: 'ok', left: _gib * BigInt.two - BigInt.one)), isA<QrVpnPay>());
      expect(_next(_plan(consented: _rate), _bill(state: 'empty')), isA<QrVpnPay>());
    });

    test('a higher rate stops auto-pay until the user agrees again; a lower one needs no consent', () {
      final up = _next(_plan(consented: _rate), _bill(rate: _rate + BigInt.one));
      expect(up, isA<QrVpnReconsent>());
      expect((up as QrVpnReconsent).rate, _rate + BigInt.one);
      final down = _next(_plan(consented: _rate), _bill(rate: _rate ~/ BigInt.two));
      expect((down as QrVpnPay).amount, _rate ~/ BigInt.two * BigInt.from(10));
    });

    test('the month never goes past the cap', () {
      final cap = BigInt.from(50000000000);
      expect(_next(_plan(consented: _rate, cap: cap, spent: cap - _rate * BigInt.from(10)), _bill()), isA<QrVpnPay>());
      expect(_next(_plan(consented: _rate, cap: cap, spent: cap - _rate * BigInt.from(10) + BigInt.one), _bill()), isA<QrVpnCapReached>());
      expect(_next(_plan(consented: _rate, cap: BigInt.zero), _bill()), isA<QrVpnCapReached>());
    });

    test('a new calendar month starts the count again', () {
      final june = _plan(consented: _rate, spent: BigInt.from(50000000000), month: '2027-06');
      final rolled = qrVpnRolled(june, _july);
      expect(rolled.month, '2027-07');
      expect(rolled.spent, BigInt.zero);
      expect(qrVpnRolled(rolled, _july), same(rolled));
      expect(_next(june, _bill()), isA<QrVpnPay>());
      expect(qrVpnMonth(DateTime(2027, 12, 31, 23, 59)), '2027-12');
    });

    test('a payment whose receipt is not counted yet is waited for, never paid twice', () {
      expect(_next(_plan(consented: _rate, pending: {'value': 1}), _bill()), isA<QrVpnWaitReceipt>());
    });

    test('Spendable must cover the payment and the levy; unknown Spendable pays nothing', () {
      final amount = _rate * BigInt.from(10);
      expect(_next(_plan(consented: _rate), _bill(), spendable: amount + _levy), isA<QrVpnPay>());
      expect(_next(_plan(consented: _rate), _bill(), spendable: amount + _levy - BigInt.one), isA<QrVpnShort>());
      expect(qrVpnNextStep(plan: _plan(consented: _rate), bill: _bill(), spendable: null, levy: _levy, now: _july), isA<QrVpnShort>());
    });

    test('a node that does not bill is never paid', () {
      expect(_next(_plan(consented: _rate), null), isA<QrVpnIdle>());
    });

    test('consent is to one payee: another pay code asks again and pays nothing', () {
      expect(_next(_plan(consented: _rate, payCode: 'she1other'), _bill()), isA<QrVpnNewPayee>());
      expect(qrVpnPayee('she1test'), qrVpnPayee(' SHE1TEST '));
      final noPayee = QrVpnPlan(secret: 'ab' * 32, consentedRate: _rate, cap: BigInt.from(50000000000), month: '2027-07', spent: BigInt.zero);
      expect(_next(noPayee, _bill()), isA<QrVpnNeedConsent>());
    });

    test('after a counted top-up nothing more is bought until the app shows the credit in use', () {
      expect(_next(_plan(consented: _rate, awaitingUse: true), _bill(state: 'empty')), isA<QrVpnWaitUse>());
    });

    test('top-ups are at least ten minutes apart', () {
      final at = _july.millisecondsSinceEpoch;
      expect(_next(_plan(consented: _rate, lastTopUp: at - 9 * 60000), _bill()), isA<QrVpnSoon>());
      expect(_next(_plan(consented: _rate, lastTopUp: at - 10 * 60000), _bill()), isA<QrVpnPay>());
    });

    test('a clock set back never starts a month again', () {
      final aug = _plan(consented: _rate, spent: BigInt.from(7), month: '2027-08');
      expect(qrVpnRolled(aug, _july), same(aug));
    });
  });

  group('the plan and its words', () {
    test('the plan keeps its fields, and a fresh one has a new 32-byte credit secret', () {
      final p = _plan(consented: _rate, spent: BigInt.from(7), pending: {'value': 5});
      final back = QrVpnPlan.fromJson(jsonDecode(jsonEncode(p.toJson())));
      expect(back.toJson(), p.toJson());
      final a = QrVpnPlan.fresh(Random(1), _july);
      final b = QrVpnPlan.fresh(Random(2), _july);
      expect(a.secret, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(a.secret, isNot(b.secret));
      expect(a.consentedRate, isNull);
      expect(a.creditId, c.sha384.convert(List<int>.generate(32, (i) => int.parse(a.secret.substring(2 * i, 2 * i + 2), radix: 16))).toString());
    });

    test('a damaged plan reads as a fresh one, never as consent', () {
      final p = QrVpnPlan.fromJson({'secret': 'zz', 'consentedRate': '5'});
      expect(p.consentedRate, isNull);
      expect(p.secret, matches(RegExp(r'^[0-9a-f]{64}$')));
    });

    test('amounts are shown in SHE', () {
      expect(qrVpnRateLine(_rate), '0.01 SHE per GiB');
      expect(qrVpnShe(_rate * BigInt.from(10)), '0.10 SHE');
      expect(qrVpnShe(BigInt.from(150000000000)), '1.50 SHE');
      expect(qrVpnShe(BigInt.from(123)), '0.00000000123 SHE');
      expect(qrVpnGib(_gib * BigInt.from(9) + _gib ~/ BigInt.two), '9.5 GiB');
      expect(qrParseVpnShe('0.5'), BigInt.from(50000000000));
      expect(qrParseVpnShe('abc'), isNull);
      expect(qrParseVpnShe('-1'), isNull);
    });
  });

  group('the wallet file', () {
    test('keeps the plan sealed with the wallet', () async {
      final dir = Directory.systemTemp.createTempSync('qr-vpn-plan-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final a = ShearSession(store: File('${dir.path}/session.json'));
      await a.loadOrCreate();
      await a.setPassword('correct-horse');
      final plan = _plan(consented: _rate, spent: BigInt.from(7), pending: {'creditId': 'x', 'value': 5});
      a.privacyVpnPlan = plan.toJson();
      await a.persist();
      expect(File('${dir.path}/session.json').readAsStringSync(), isNot(contains(plan.secret)), reason: 'sealed, not in clear');
      final b = ShearSession(store: a.store);
      await b.unlock('correct-horse');
      expect(QrVpnPlan.fromJson(b.privacyVpnPlan).toJson(), plan.toJson());
    });
  });

  group('the biller', () {
    QrVpnBiller biller({QrVpnPlan? plan, List<QrVpnPlan>? saved, required QrVpnPayFn pay, Future<void> Function(QrVpnPlan)? save, DateTime Function()? now}) => QrVpnBiller(
          plan: plan ?? _plan(consented: _rate),
          save: save ?? (p) async => saved?.add(p),
          pay: pay,
          spendable: () => BigInt.from(10).pow(12),
          levy: _levy,
          now: now ?? () => _july,
        );
    Future<bool> credit(String s, BigInt? r) async => true;
    Future<Map<String, Object?>?> okReceipt(Map<String, Object?> body) async => {'state': 'ok', 'bytesLeft': 1, 'reason': null};
    Future<Map<String, Object?>?> pendingReceipt(Map<String, Object?> body) async => {'state': 'pending', 'bytesLeft': 0, 'reason': 'confirming'};
    QrVpnOpening opening(BigInt amount) => QrVpnOpening(value: amount, rho: 'cd' * 48, r: 'ef' * 32);

    test('two rounds at once pay once', () async {
      var pays = 0;
      final slow = Completer<bool>();
      final b = biller(pay: (code, amount, before) async {
        pays++;
        await before(opening(amount));
      });
      final a = b.round(bill: _bill(credit: false), credit: (s, r) => slow.future, receipt: okReceipt);
      final c = b.round(bill: _bill(credit: false), credit: (s, r) => slow.future, receipt: okReceipt);
      slow.complete(true);
      await Future.wait([a, c]);
      await b.round(bill: _bill(), credit: credit, receipt: okReceipt);
      expect(pays, 1);
      expect(b.plan.spent, _rate * BigInt.from(10));
    });

    test('the payment is saved before it is handed in; no save, no hand-in', () async {
      final b = biller(
        save: (p) async => throw StateError('disk full'),
        pay: (code, amount, before) async => before(opening(amount)),
      );
      await b.round(bill: _bill(), credit: credit, receipt: okReceipt);
      expect(b.plan.pending, isNull);
      expect(b.plan.spent, BigInt.zero);
      expect(b.note, contains('Nothing was paid'));
    });

    test('a hand-in that times out may have paid: it is kept, the receipt resent, nothing more bought', () async {
      var pays = 0;
      final receipts = <String>[];
      var t = _july;
      final b = biller(
        now: () => t,
        pay: (code, amount, before) async {
          pays++;
          await before(opening(amount));
          throw TimeoutException('node');
        },
      );
      await b.round(bill: _bill(), credit: credit, receipt: okReceipt);
      expect(b.plan.pending, isNotNull);
      expect(b.plan.spent, _rate * BigInt.from(10));
      expect(b.note, contains('may have gone through'));
      t = t.add(const Duration(hours: 2));
      await b.round(bill: _bill(), credit: credit, receipt: (r) async {
        receipts.add(jsonEncode(r));
        return pendingReceipt(r);
      });
      expect(pays, 1);
      expect(receipts.single, contains('"value":10000000000'));
    });

    test('a hand-in the node refused paid nothing: the spend is taken back', () async {
      final b = biller(pay: (code, amount, before) async {
        await before(opening(amount));
        throw QrError('qr_send_refused:fee');
      });
      await b.round(bill: _bill(), credit: credit, receipt: okReceipt);
      expect(b.plan.pending, isNull);
      expect(b.plan.spent, BigInt.zero);
      expect(b.note, contains('Nothing was paid'));
    });

    test('Stop auto-pay or a lower cap while a top-up is proved stops it before it is handed in', () async {
      for (final act in <Future<void> Function(QrVpnBiller)>[(b) => b.stop(), (b) => b.setCap(BigInt.one)]) {
        final proved = Completer<void>();
        Object? refused;
        final b = biller(pay: (code, amount, before) async {
          await proved.future;
          try {
            await before(opening(amount));
          } catch (e) {
            refused = e;
            rethrow;
          }
        });
        final r = b.round(bill: _bill(), credit: credit, receipt: okReceipt);
        await Future<void>.delayed(Duration.zero);
        await act(b);
        proved.complete();
        await r;
        expect(refused, isNotNull);
        expect(b.plan.pending, isNull);
        expect(b.plan.spent, BigInt.zero);
      }
      final b = biller(pay: (code, amount, before) async => before(opening(amount)));
      await b.stop();
      expect(b.plan.consentedRate, isNull);
    });

    test('a counted top-up waits for the credit in use; a refused one turns auto-pay off', () async {
      var pays = 0;
      var t = _july;
      final b = biller(
        now: () => t,
        pay: (code, amount, before) async {
          pays++;
          await before(opening(amount));
        },
      );
      await b.round(bill: _bill(state: 'empty'), credit: credit, receipt: okReceipt);
      expect(pays, 1);
      expect(b.plan.awaitingUse, isTrue);
      t = t.add(const Duration(hours: 1));
      await b.round(bill: _bill(state: 'empty'), credit: credit, receipt: okReceipt);
      expect(pays, 1, reason: 'the app has not shown the credit in use');
      await b.round(bill: _bill(state: 'ok', left: _gib * BigInt.from(9)), credit: credit, receipt: okReceipt);
      expect(b.plan.awaitingUse, isFalse, reason: 'the app shows the credit in use');
      expect(pays, 1);
      await b.round(bill: _bill(state: 'ok', left: _gib), credit: credit, receipt: okReceipt);
      expect(pays, 2, reason: 'in use and low: the next top-up');

      final r = biller(plan: _plan(consented: _rate, pending: {'creditId': 'x', 'value': 5}), pay: (c, a, before) async => pays++);
      await r.round(bill: _bill(), credit: credit, receipt: (body) async => {'state': 'rejected', 'bytesLeft': 0, 'reason': 'small'});
      expect(r.plan.pending, isNull);
      expect(r.plan.consentedRate, isNull);
      expect(r.note, contains('small'));
      expect(pays, 2);
    });

    test('a top-up the node never sees can be forgotten after an hour, not before', () async {
      var t = _july;
      final b = biller(plan: _plan(consented: _rate, pending: {'creditId': 'x', 'value': 5}), now: () => t, pay: (c, a, before) async {});
      expect(b.canForget, isFalse);
      t = t.add(const Duration(hours: 1));
      expect(b.canForget, isTrue);
      await b.forgetPending();
      expect(b.plan.pending, isNull);
      expect(b.plan.spent, BigInt.zero, reason: 'what may have been paid stays counted');
    });
  });

  group('the app link', () {
    test('the status carries the bill', () {
      final s = QrVpnStatus.fromJson({
        'state': 'on',
        'billing': {'rate': 1000000000, 'payCode': 'she1x', 'minConf': 9, 'grace': 1, 'state': 'ok', 'bytesLeft': 5, 'credit': true, 'rateChanged': false},
      });
      expect(s.bill!.rate, _rate);
      expect(s.bill!.bytesLeft, BigInt.from(5));
      expect(s.bill!.credit, isTrue);
      expect(QrVpnStatus.fromJson({'state': 'on'}).bill, isNull);
      expect(QrVpnStatus.fromJson({'state': 'on', 'billing': {'rate': 'x'}}).bill, isNull);
    });
  });

  group('the tab', () {
    Future<QrVpnBiller> show(WidgetTester t, BillingLink link, QrVpnPlan plan, List<QrVpnPlan> saved, {List<String>? paid, int panels = 1}) async {
      final biller = QrVpnBiller(
        plan: plan,
        save: (p) async => saved.add(p),
        spendable: () => BigInt.from(10).pow(12),
        levy: _levy,
        now: () => _july,
        pay: (payCode, amount, before) async {
          paid?.add('$payCode $amount');
          await before(QrVpnOpening(value: amount, rho: 'cd' * 48, r: 'ef' * 32));
        },
      );
      await t.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Column(children: [
              for (var i = 0; i < panels; i++)
                QrPrivacyVpnPanel(code: _code, saveCode: (_) async {}, link: link, poll: const Duration(hours: 1), biller: biller),
            ]),
          ),
        ),
      ));
      for (var i = 0; i < 6; i++) {
        await t.pump();
      }
      return biller;
    }

    testWidgets('without consent it shows the rate and pays nothing; agreeing turns auto-pay on', (t) async {
      final link = BillingLink();
      final saved = <QrVpnPlan>[];
      final paid = <String>[];
      await show(t, link, _plan(), saved, paid: paid);
      expect(find.text('Rate: 0.01 SHE per GiB, set by the Finland node'), findsOneWidget);
      expect(find.textContaining('while this tab is open'), findsOneWidget);
      expect(paid, isEmpty);
      // The app is handed the credit secret over loopback, and nothing else of the wallet.
      expect(link.calls.where((x) => x.startsWith('credit ')).single, 'credit ${'ab' * 32} null');
      await t.ensureVisible(find.byKey(const Key('vpn-consent')));
      await t.tap(find.byKey(const Key('vpn-consent')));
      await t.pump();
      await t.pump();
      expect(saved.last.consentedRate, _rate);
      expect(saved.last.payee, qrVpnPayee('she1test'));
    });

    testWidgets('with consent and no credit two tabs pay 10 GiB once and hand over the receipt', (t) async {
      final link = BillingLink();
      final saved = <QrVpnPlan>[];
      final paid = <String>[];
      await show(t, link, _plan(consented: _rate), saved, paid: paid, panels: 2);
      expect(paid, ['she1test ${_rate * BigInt.from(10)}']);
      final receipt = link.calls.where((x) => x.startsWith('receipt ')).single;
      expect(receipt, contains('"value":10000000000'));
      expect(receipt, contains('"creditId":"${_plan().creditId}"'));
      // Recorded as paid before it was handed in, and cleared once the node counted it.
      expect(saved.any((p) => p.pending != null && p.spent == _rate * BigInt.from(10)), isTrue);
      expect(saved.last.pending, isNull);
      expect(saved.last.spent, _rate * BigInt.from(10));
    });

    testWidgets('a rate rise asks again and pays nothing', (t) async {
      final link = BillingLink()..rate = _rate * BigInt.two;
      final paid = <String>[];
      await show(t, link, _plan(consented: _rate), [], paid: paid);
      expect(find.byKey(const Key('vpn-reconsent')), findsOneWidget);
      expect(paid, isEmpty);
    });

    testWidgets('at the cap it says so and pays nothing', (t) async {
      final link = BillingLink();
      final paid = <String>[];
      await show(t, link, _plan(consented: _rate, cap: BigInt.from(5)), [], paid: paid);
      expect(find.text(kQrVpnCapReached), findsOneWidget);
      expect(paid, isEmpty);
    });
  });
}

/// The app's control API in memory, with a bill.
class BillingLink extends QrPrivacyVpnLink {
  BigInt rate = BigInt.from(1000000000);
  String billState = 'none';
  BigInt left = BigInt.zero;
  bool hasCredit = false;
  final calls = <String>[];

  QrVpnStatus _now() => QrVpnStatus(
        state: 'on',
        dns: 'tunnel only',
        ipv6: 'blocked',
        bill: QrVpnBill(rate: rate, payCode: 'she1test', minConf: 9, state: billState, bytesLeft: left, credit: hasCredit),
      );

  @override
  Future<bool> present() async => true;
  @override
  Future<QrVpnStatus> status(String code) async => _now();
  @override
  Future<bool> credit(String code, String secret, BigInt? consentedRate) async {
    calls.add('credit $secret $consentedRate');
    hasCredit = true;
    return true;
  }

  @override
  Future<Map<String, Object?>?> receipt(String code, Map<String, Object?> body) async {
    calls.add('receipt ${jsonEncode(body)}');
    billState = 'ok';
    left = BigInt.parse('${body['value']}') * (BigInt.one << 30) ~/ rate;
    return {'state': 'ok', 'bytesLeft': left.toInt(), 'reason': null};
  }
}
