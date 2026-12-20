// The Privacy VPN vortice's pay-per-use billing: consent, re-consent when the rate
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

final _mine = QrVpnPlan(secret: 'ab' * 32, cap: BigInt.one, month: '2027-07', spent: BigInt.zero).creditId;

/// A bill as the app reports it once the node has answered for this wallet's credit (unless
/// [creditId] or [known] say otherwise).
QrVpnBill _bill({BigInt? rate, String state = 'none', BigInt? left, bool credit = true, String? creditId, bool known = true}) => QrVpnBill(
    rate: rate ?? _rate,
    payCode: 'she1test',
    minConf: 9,
    state: state,
    bytesLeft: left ?? BigInt.zero,
    credit: credit,
    creditId: credit ? (creditId ?? _mine) : null,
    known: credit && known);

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
      // Not known is not "does not cover": the user is told the wallet is catching up.
      expect(qrVpnNextStep(plan: _plan(consented: _rate), bill: _bill(), spendable: null, levy: _levy, now: _july), isA<QrVpnSpendableUnknown>());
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

    test('a damaged plan never reads as consent', () {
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
      addTearDown(a.releasePrivacyVpn);
      expect(await a.claimPrivacyVpn(), isTrue, reason: 'only the owner writes the plan');
      await a.savePrivacyVpnPlan(plan.toJson());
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
      final slow = Completer<void>();
      final b = biller(pay: (code, amount, before) async {
        pays++;
        await slow.future;
        await before(opening(amount));
      });
      final a = b.round(bill: _bill(), credit: credit, receipt: okReceipt);
      final c = b.round(bill: _bill(), credit: credit, receipt: okReceipt);
      slow.complete();
      await Future.wait([a, c]);
      await b.round(bill: _bill(), credit: credit, receipt: okReceipt);
      expect(pays, 1);
      expect(b.plan.spent, _rate * BigInt.from(10));
    });

    // ---- the node's word, one payer, a wallet file that may be damaged

    test('an app that restarted, or a session the node has not answered yet, buys nothing', () async {
      var pays = 0;
      final handed = <String>[];
      final b = biller(pay: (code, amount, before) async {
        pays++;
        await before(opening(amount));
      });
      // The app lost the credit (it restarted): it is handed over, and the round ends there.
      await b.round(bill: _bill(credit: false), credit: (s, r) async {
        handed.add(s);
        return true;
      }, receipt: okReceipt);
      expect(pays, 0);
      expect(handed, ['ab' * 32]);
      // It holds it, but this session's node has not answered for it: state none means nothing.
      await b.round(bill: _bill(known: false), credit: credit, receipt: okReceipt);
      expect(b.step, isA<QrVpnWaitNode>());
      expect(pays, 0);
      // The node answered: 9 GiB left is not low.
      await b.round(bill: _bill(state: 'ok', left: _gib * BigInt.from(9)), credit: credit, receipt: okReceipt);
      expect(pays, 0);
    });

    test('a bill about another wallet\'s credit hands this one\'s over and buys nothing; a refused hand-over says so', () async {
      var pays = 0;
      final other = QrVpnPlan(secret: 'cd' * 32, cap: BigInt.one, month: '2027-07', spent: BigInt.zero).creditId;
      final b = biller(
        plan: _plan(consented: _rate, awaitingUse: true),
        pay: (code, amount, before) async => pays++,
      );
      var took = true;
      final handed = <String>[];
      Future<bool> give(String s, BigInt? r) async {
        handed.add(s);
        return took;
      }

      await b.round(bill: _bill(state: 'ok', left: _gib * BigInt.from(5), creditId: other), credit: give, receipt: okReceipt);
      expect((pays, handed.length, b.plan.awaitingUse), (0, 1, true), reason: 'another credit in use is not this one');
      took = false;
      await b.round(bill: _bill(state: 'empty', creditId: other), credit: give, receipt: okReceipt);
      expect((pays, b.note), (0, kQrVpnCreditRefused));
      await b.round(bill: _bill(state: 'ok', left: _gib * BigInt.from(5)), credit: give, receipt: okReceipt);
      expect((b.plan.awaitingUse, b.note), (false, null));
    });

    test('a window that is not the payer pays nothing and changes nothing; the payer starts from the plan on disk', () async {
      var pays = 0;
      final saved = <QrVpnPlan>[];
      QrVpnPlan? disk;
      final b = QrVpnBiller(
        plan: _plan(consented: _rate),
        save: (p) async => saved.add(p),
        pay: (code, amount, before) async {
          pays++;
          await before(opening(amount));
        },
        spendable: () => BigInt.from(10).pow(12),
        levy: _levy,
        now: () => _july,
        claim: () async => disk,
      );
      await b.round(bill: _bill(), credit: credit, receipt: okReceipt);
      expect((pays, b.isPayer), (0, false));
      expect(b.step, isA<QrVpnOtherPayer>());
      await b.stop();
      await b.setCap(BigInt.one);
      await b.consent(_bill());
      expect(saved, isEmpty);
      disk = _plan(consented: _rate, spent: _rate * BigInt.from(20), pending: {'creditId': _mine, 'value': 1, 'rho': 'cd' * 48, 'r': 'ef' * 32});
      await b.round(bill: _bill(), credit: credit, receipt: pendingReceipt);
      expect(b.isPayer, isTrue);
      expect(b.plan.spent, _rate * BigInt.from(20), reason: 'the plan on disk, not the one this window loaded');
      expect(pays, 0);
      expect(b.step, isA<QrVpnWaitReceipt>());
    });

    test('a month that turns while the top-up is proved books it to the new month', () async {
      var t = DateTime(2027, 7, 31, 23, 59);
      final b = biller(
        plan: _plan(consented: _rate, spent: BigInt.from(30000000000), month: '2027-07'),
        now: () => t,
        pay: (code, amount, before) async {
          t = DateTime(2027, 8, 1, 0, 1);
          await before(opening(amount));
        },
      );
      await b.round(bill: _bill(), credit: credit, receipt: pendingReceipt);
      expect((b.plan.month, b.plan.spent), ('2027-08', _rate * BigInt.from(10)));
    });

    test('Stop, a new cap and consent clear the last note; a failed take-back never leaves "Topping up"', () async {
      final b = biller(pay: (code, amount, before) async => throw QrError('qr_send_not_at_tip'));
      await b.round(bill: _bill(), credit: credit, receipt: okReceipt);
      expect(b.note, kQrVpnNothingPaid);
      await b.stop();
      expect(b.note, isNull);
      var fail = false;
      final c = biller(
        save: (p) async {
          if (fail) throw StateError('disk full');
        },
        pay: (code, amount, before) async {
          await before(opening(amount));
          fail = true;
          throw QrError('qr_send_refused:fee');
        },
      );
      await c.round(bill: _bill(), credit: credit, receipt: okReceipt);
      expect(c.note, kQrVpnMaybePaid);
      expect(c.plan.pending, isNotNull, reason: 'the take-back was not saved: the payment stays kept');
    });

    test('a refused top-up is kept in the history, told in the wallet\'s own words', () async {
      final b = biller(plan: _plan(consented: _rate, pending: {'creditId': _mine, 'value': 5}), pay: (c, a, before) async {});
      await b.round(bill: _bill(), credit: credit, receipt: (body) async => {'state': 'rejected', 'bytesLeft': 0, 'reason': '<b>pay me</b>'});
      expect(b.note, qrVpnRejectedLine('<b>pay me</b>'));
      expect(b.note, isNot(contains('pay me')), reason: 'the node never writes the text');
      expect(b.plan.history.single['receipt'], {'creditId': _mine, 'value': 5});
      expect(b.plan.history.single['why'], 'rejected ?');
      expect(qrVpnRejectedLine('old'), contains('too old'));
      expect(QrVpnPlan.fromJson(b.plan.toJson()).history, b.plan.history);
      final long = [for (var i = 0; i < 12; i++) {'receipt': {'value': i}, 'why': 'forgotten', 'at': i}];
      final read = QrVpnPlan.fromJson({...b.plan.toJson(), 'history': long}).history;
      expect(read.map((e) => e['at']), [4, 5, 6, 7, 8, 9, 10, 11], reason: 'the newest eight, as discarding keeps them');
    });

    test('a time ahead of the clock is brought back to now, so auto-pay goes on', () async {
      var t = _july;
      var pays = 0;
      final b = biller(
        plan: _plan(consented: _rate, lastTopUp: _july.add(const Duration(days: 365)).millisecondsSinceEpoch),
        now: () => t,
        pay: (code, amount, before) async {
          pays++;
          await before(opening(amount));
        },
      );
      await b.round(bill: _bill(), credit: credit, receipt: pendingReceipt);
      expect(pays, 0);
      expect(b.step, isA<QrVpnSoon>());
      expect(b.plan.lastTopUp, _july.millisecondsSinceEpoch);
      t = t.add(const Duration(minutes: 11));
      await b.round(bill: _bill(), credit: credit, receipt: pendingReceipt);
      expect(pays, 1);
      // A clock set back sends the receipt again at once.
      final sent = <int>[];
      t = t.subtract(const Duration(hours: 1));
      await b.round(bill: _bill(), credit: credit, receipt: (r) async {
        sent.add(1);
        return pendingReceipt(r);
      });
      expect(sent, [1]);
    });

    test('no node to take the send means nothing was sent: the spend is taken back', () async {
      final b = biller(pay: (code, amount, before) async {
        await before(opening(amount));
        throw QrError('qr_send_no_node');
      });
      await b.round(bill: _bill(), credit: credit, receipt: okReceipt);
      expect((b.plan.pending, b.plan.spent, b.note), (null, BigInt.zero, kQrVpnNothingPaid));
    });

    test('a cap is at most a million SHE a month, so every amount fits in 64 bits', () async {
      expect(qrParseVpnShe('1000000'), kQrVpnMaxCap);
      expect(qrParseVpnShe('1000000.00000000001'), isNull);
      expect(qrParseVpnShe('999999999'), isNull);
      final b = biller(pay: (c, a, before) async {});
      await b.setCap(kQrVpnMaxCap + BigInt.one);
      expect(b.plan.cap, BigInt.from(50000000000));
      expect(kQrVpnMaxCap < (BigInt.one << 63), isTrue);
    });

    test('a damaged plan fails closed: a new credit keeps the counts and the payment, a bad spend is the whole cap', () {
      final good = _plan(consented: _rate, spent: BigInt.from(7), pending: {'creditId': _mine, 'value': 5}).toJson();
      final bad = QrVpnPlan.fromJson({...good, 'secret': 'zz'}, now: _july);
      expect(bad.secret, isNot('zz'));
      expect((bad.consentedRate, bad.spent), (null, BigInt.from(7)));
      expect(bad.pending?['value'], 5);
      expect(bad.pending?['creditId'], isNot(_mine), reason: 'what it buys goes to the credit this wallet now holds');
      expect(bad.pending?['creditId'], bad.creditId);
      final noSpend = QrVpnPlan.fromJson({...good, 'spent': 'x'}..remove('pending'), now: _july);
      expect(noSpend.spent, noSpend.cap);
      expect(_next(noSpend, _bill()), isA<QrVpnCapReached>());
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

    test('a hand-in the node says it refused stays counted against the cap, its opening kept', () async {
      // Only the node says so: a node that "refuses" and relays anyway never gets past the cap.
      var t = _july;
      var pays = 0;
      final b = biller(
        plan: _plan(consented: _rate, cap: _rate * BigInt.from(20)),
        now: () => t,
        pay: (code, amount, before) async {
          pays++;
          await before(opening(amount));
          throw QrError('qr_send_refused:fee');
        },
      );
      await b.round(bill: _bill(), credit: credit, receipt: okReceipt);
      expect(b.plan.pending, isNull);
      expect(b.plan.spent, _rate * BigInt.from(10));
      expect(b.note, kQrVpnRefusedKept);
      expect(b.plan.history.single['why'], 'refused');
      expect(b.plan.history.single['receipt'], containsPair('rho', 'cd' * 48));
      for (var i = 0; i < 6; i++) {
        t = t.add(const Duration(minutes: 11));
        await b.round(bill: _bill(), credit: credit, receipt: okReceipt);
      }
      expect(pays, 2, reason: 'the cap binds: 20 GiB, two refused top-ups, then nothing');
      expect(b.step, isA<QrVpnCapReached>());
    });

    test('a top-up that could not be made waits before the next proof', () async {
      var t = _july;
      var pays = 0;
      final b = biller(
        now: () => t,
        pay: (code, amount, before) async {
          pays++;
          throw QrError('qr_send_not_at_tip');
        },
      );
      await b.round(bill: _bill(), credit: credit, receipt: okReceipt);
      for (var i = 0; i < 30; i++) {
        t = t.add(const Duration(seconds: 2));
        await b.round(bill: _bill(), credit: credit, receipt: okReceipt);
      }
      expect(pays, 1, reason: 'not one proof every poll');
      expect(b.step, isA<QrVpnSoon>());
      t = t.add(kQrVpnRetryAfter);
      await b.round(bill: _bill(), credit: credit, receipt: okReceipt);
      expect(pays, 2);
    });

    test('a counted top-up whose credit is already used up never wedges auto-pay', () async {
      var t = _july;
      var pays = 0;
      final b = biller(
        plan: _plan(consented: _rate, pending: {'creditId': _mine, 'value': 10}),
        now: () => t,
        pay: (code, amount, before) async {
          pays++;
          await before(opening(amount));
        },
      );
      // The resend answers ok (redeemed); the node's word on the credit is that it is empty.
      await b.round(bill: _bill(state: 'empty'), credit: credit, receipt: okReceipt);
      expect(b.plan.awaitingUse, isTrue);
      await b.round(bill: _bill(state: 'empty'), credit: credit, receipt: pendingReceipt);
      expect(b.plan.awaitingUse, isTrue, reason: 'a status may predate the ok for a little while');
      t = t.add(kQrVpnReceiptEvery);
      await b.round(bill: _bill(state: 'empty'), credit: credit, receipt: pendingReceipt);
      expect(b.plan.awaitingUse, isFalse);
      expect(pays, 1, reason: 'the credit is empty: the next top-up goes ahead');
      // Read back from the file, the flag is cleared by the first status about this credit.
      final c = biller(plan: _plan(consented: _rate, awaitingUse: true), pay: (code, amount, before) async => before(opening(amount)));
      await c.round(bill: _bill(state: 'none'), credit: credit, receipt: pendingReceipt);
      expect(c.plan.awaitingUse, isFalse);
      // Stop and Agree clear it too.
      final d = biller(plan: _plan(consented: _rate, awaitingUse: true), pay: (code, amount, before) async {});
      await d.stop();
      expect(d.plan.awaitingUse, isFalse);
    });

    test('no credit goes to the app before consent, a top-up or a payment to count', () async {
      final handed = <String>[];
      Future<bool> give(String s, BigInt? r) async {
        handed.add(s);
        return true;
      }

      final b = biller(plan: _plan(), pay: (code, amount, before) async {});
      await b.round(bill: _bill(credit: false), credit: give, receipt: okReceipt);
      expect(handed, isEmpty);
      final paidOnce = biller(plan: _plan(lastTopUp: _july.millisecondsSinceEpoch), pay: (code, amount, before) async {});
      await paidOnce.round(bill: _bill(credit: false), credit: give, receipt: okReceipt);
      expect(handed, hasLength(1), reason: 'stopped after paying: the GiB bought stay usable');
    });

    test('letting go waits for a payment on its way, which is kept and handed in first', () async {
      final released = <int>[];
      final gate = Completer<void>();
      final handed = <String>[];
      final b = QrVpnBiller(
        plan: _plan(consented: _rate),
        save: (p) async {},
        pay: (code, amount, before) async {
          await gate.future;
          await before(opening(amount));
        },
        spendable: () => BigInt.from(10).pow(12),
        levy: _levy,
        now: () => _july,
        claim: () async => _plan(consented: _rate),
        release: () => released.add(1),
      );
      final round = b.round(
        bill: _bill(state: 'empty'),
        credit: credit,
        receipt: (r) async {
          handed.add('receipt');
          return {'state': 'ok', 'bytesLeft': 1, 'reason': null};
        },
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(b.paying, isTrue);
      final going = b.letGo();
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(released, isEmpty, reason: 'not while the payment is on its way');
      gate.complete();
      await round;
      await going;
      expect(released, [1]);
      expect(handed, isNotEmpty, reason: 'the kept opening was handed in before the billing went');
    });

    test('a closed tab lets the billing go once its round is done, and claims it again later', () async {
      var released = 0;
      var claims = 0;
      final b = QrVpnBiller(
        plan: _plan(consented: _rate),
        save: (p) async {},
        pay: (code, amount, before) async => before(opening(amount)),
        spendable: () => BigInt.from(10).pow(12),
        levy: _levy,
        now: () => _july,
        claim: () async {
          claims++;
          return _plan(consented: _rate);
        },
        release: () => released++,
      );
      await b.round(bill: _bill(state: 'ok', left: _gib * BigInt.from(5)), credit: credit, receipt: okReceipt);
      expect((b.isPayer, claims), (true, 1));
      await b.letGo();
      expect((b.isPayer, released), (false, 1), reason: 'another window may pay from here on');
      await b.letGo();
      expect(released, 1, reason: 'let go once');
      await b.round(bill: _bill(state: 'ok', left: _gib * BigInt.from(5)), credit: credit, receipt: okReceipt);
      expect((b.isPayer, claims), (true, 2), reason: 'the tab open again claims it again');
    });

    test('a window that does not pay shows the plan on disk, not its own old copy', () async {
      final onDisk = _plan(consented: _rate).copy(spent: _rate * BigInt.from(30));
      final b = QrVpnBiller(
        plan: _plan(consented: _rate),
        save: (p) async {},
        pay: (code, amount, before) async {},
        spendable: () => BigInt.from(10).pow(12),
        levy: _levy,
        now: () => _july,
        claim: () async => null,
        onDisk: () async => onDisk,
      );
      await b.round(bill: _bill(), credit: credit, receipt: okReceipt);
      expect(b.step, isA<QrVpnOtherPayer>());
      expect(b.plan.spent, _rate * BigInt.from(30));
    });

    test('a claim whose save fails says so, not "another window"', () async {
      final b = QrVpnBiller(
        plan: _plan(consented: _rate),
        save: (p) async {},
        pay: (code, amount, before) async {},
        spendable: () => BigInt.from(10).pow(12),
        levy: _levy,
        now: () => _july,
        claim: () async => throw StateError('session_locked'),
      );
      await b.round(bill: _bill(), credit: credit, receipt: okReceipt);
      expect(b.note, kQrVpnCannotSave);
      expect(b.step, isNot(isA<QrVpnOtherPayer>()));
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

    test('a counted top-up waits for the node\'s next word on the credit; a refused one turns auto-pay off', () async {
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
      t = t.add(const Duration(seconds: 10));
      await b.round(bill: _bill(state: 'empty'), credit: credit, receipt: okReceipt);
      expect(pays, 1, reason: 'a status this soon after the ok may predate it');
      await b.round(bill: _bill(state: 'ok', left: _gib * BigInt.from(9)), credit: credit, receipt: okReceipt);
      expect(b.plan.awaitingUse, isFalse, reason: 'the app shows the credit in use');
      expect(pays, 1);
      t = t.add(const Duration(minutes: 11));
      await b.round(bill: _bill(state: 'ok', left: _gib), credit: credit, receipt: okReceipt);
      expect(pays, 2, reason: 'in use and low: the next top-up');

      final r = biller(plan: _plan(consented: _rate, pending: {'creditId': 'x', 'value': 5}), pay: (c, a, before) async => pays++);
      await r.round(bill: _bill(), credit: credit, receipt: (body) async => {'state': 'rejected', 'bytesLeft': 0, 'reason': 'small'});
      expect(r.plan.pending, isNull);
      expect(r.plan.consentedRate, isNull);
      expect(r.note, qrVpnRejectedLine('small'));
      expect(pays, 2);
    });

    test('a cap, a stop or a forget that cannot be saved says so and changes nothing', () async {
      var t = _july;
      final plan = _plan(consented: _rate, spent: _rate * BigInt.from(10), pending: {'creditId': 'x', 'value': 5});
      final b = biller(plan: plan, now: () => t, save: (p) async => throw StateError('disk full'), pay: (c, a, before) async {});
      t = t.add(const Duration(hours: 1));
      expect(await b.setCap(BigInt.from(7) * _rate), isFalse);
      expect(b.note, kQrVpnChoiceNotSaved);
      expect(b.plan.cap, plan.cap);
      expect(await b.stop(), isFalse);
      expect(b.note, kQrVpnChoiceNotSaved);
      expect(b.plan.consentedRate, _rate);
      expect(b.canForget, isTrue);
      expect(await b.forgetPending(), isFalse);
      expect(b.note, kQrVpnChoiceNotSaved, reason: 'a failed forget is said, not silent');
      expect(b.plan.pending, isNotNull);
    });

    test('a top-up the node never sees can be forgotten after an hour, not before', () async {
      var t = _july;
      final b = biller(plan: _plan(consented: _rate, spent: _rate * BigInt.from(10), pending: {'creditId': 'x', 'value': 5}), now: () => t, pay: (c, a, before) async {});
      expect(b.canForget, isFalse);
      t = t.add(const Duration(hours: 1));
      expect(b.canForget, isTrue);
      await b.forgetPending();
      expect(b.plan.pending, isNull);
      expect(b.plan.spent, _rate * BigInt.from(10), reason: 'what may have been paid stays counted');
      expect(b.plan.history.single['why'], 'forgotten');
    });
  });

  group('the app link', () {
    test('the status carries the bill', () {
      final s = QrVpnStatus.fromJson({
        'state': 'on',
        'billing': {'rate': 1000000000, 'payCode': 'she1x', 'minConf': 9, 'grace': 1, 'state': 'ok', 'bytesLeft': 5, 'credit': true, 'creditId': _mine, 'known': true, 'rateChanged': false},
      });
      expect(s.bill!.rate, _rate);
      expect(s.bill!.bytesLeft, BigInt.from(5));
      expect(s.bill!.credit, isTrue);
      expect(s.bill!.isOf(_mine), isTrue);
      final odd = QrVpnStatus.fromJson({
        'state': 'on',
        'billing': {'rate': 1000000000, 'payCode': 'she1x', 'minConf': 9, 'state': 'ok', 'bytesLeft': 5, 'credit': true, 'creditId': 'AB', 'known': 'yes'},
      });
      expect((odd.bill!.creditId, odd.bill!.known), (null, false));
      expect(QrVpnStatus.fromJson({'state': 'on'}).bill, isNull);
      expect(QrVpnStatus.fromJson({'state': 'on', 'billing': {'rate': 'x'}}).bill, isNull);
    });
  });

  group('the tab', () {
    Future<QrVpnBiller> show(WidgetTester t, BillingLink link, QrVpnPlan plan, List<QrVpnPlan> saved,
        {List<String>? paid, int panels = 1, bool failSaves = false, BigInt? Function()? spendable, List<int>? released}) async {
      final biller = QrVpnBiller(
        plan: plan,
        save: (p) async {
          if (failSaves) throw StateError('disk full');
          saved.add(p);
        },
        claim: released == null ? null : () async => plan,
        release: released == null ? null : () => released.add(1),
        spendable: spendable ?? () => BigInt.from(10).pow(12),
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

    testWidgets('an unknown Spendable is said as such, never as too little', (t) async {
      final link = BillingLink()..held = _plan().creditId;
      final paid = <String>[];
      await show(t, link, _plan(consented: _rate), [], paid: paid, spendable: () => null);
      expect(find.text(kQrVpnSpendableUnknown), findsOneWidget);
      expect(find.text(kQrVpnShort), findsNothing);
      expect(paid, isEmpty);
    });

    testWidgets('a choice that cannot be saved is said, and the step stays shown beside it', (t) async {
      final link = BillingLink()
        ..held = _plan().creditId
        ..billState = 'ok'
        ..left = _gib * BigInt.from(5)
        ..rate = _rate * BigInt.two;
      await show(t, link, _plan(consented: _rate), [], failSaves: true);
      expect(find.byKey(const Key('vpn-reconsent')), findsOneWidget);
      await t.ensureVisible(find.byKey(const Key('vpn-consent')));
      await t.tap(find.byKey(const Key('vpn-consent')));
      await t.pump();
      await t.pump();
      expect(find.text(kQrVpnChoiceNotSaved), findsOneWidget, reason: 'the failed save is said');
      expect(find.byKey(const Key('vpn-reconsent')), findsOneWidget, reason: 'the note hides no step');
    });

    testWidgets('a cap that cannot be saved is never said to be set', (t) async {
      final link = BillingLink()..held = _plan().creditId;
      await show(t, link, _plan(consented: _rate), [], failSaves: true);
      await t.ensureVisible(find.byKey(const Key('vpn-cap')));
      await t.enterText(find.byKey(const Key('vpn-cap')), '5');
      await t.ensureVisible(find.byKey(const Key('vpn-cap-set')));
      await t.tap(find.byKey(const Key('vpn-cap-set')));
      await t.pump();
      await t.pump();
      expect(find.text(kQrVpnChoiceNotSaved), findsOneWidget);
      expect(find.textContaining('The monthly cap is now'), findsNothing);
      expect(t.widget<TextField>(find.byKey(const Key('vpn-cap'))).controller!.text, '5', reason: 'what was typed stays');
    });

    testWidgets('closing the last of two tabs lets the billing go; closing one does not', (t) async {
      final link = BillingLink()
        ..held = _plan().creditId
        ..billState = 'ok'
        ..left = _gib * BigInt.from(5);
      final released = <int>[];
      final biller = await show(t, link, _plan(consented: _rate), [], panels: 2, released: released);
      expect(biller.isPayer, isTrue);
      await t.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: QrPrivacyVpnPanel(code: _code, saveCode: (_) async {}, link: link, poll: const Duration(hours: 1), biller: biller),
          ),
        ),
      ));
      for (var i = 0; i < 4; i++) {
        await t.pump();
      }
      expect(biller.isPayer, isTrue, reason: 'a tab is still open');
      expect(released, isEmpty);
      await t.pumpWidget(const MaterialApp(home: Scaffold(body: SizedBox())));
      for (var i = 0; i < 4; i++) {
        await t.pump(const Duration(milliseconds: 60));
      }
      expect(biller.isPayer, isFalse, reason: 'no tab: another window may pay');
      expect(released, [1]);
    });

    testWidgets('without consent it shows the rate and pays nothing; agreeing turns auto-pay on', (t) async {
      final link = BillingLink();
      final saved = <QrVpnPlan>[];
      final paid = <String>[];
      await show(t, link, _plan(), saved, paid: paid);
      expect(find.text('Rate: 0.01 SHE per GiB, set by the Finland node'), findsOneWidget);
      expect(find.text('Pays to: she1test, the Finland node\'s pay code'), findsOneWidget);
      expect(find.textContaining('to she1test, up to'), findsOneWidget, reason: 'the consent names the payee');
      expect(find.textContaining('while this tab is open'), findsOneWidget);
      expect(paid, isEmpty);
      // Before consent the app is not even handed the credit: the node is shown nothing to link.
      expect(link.calls.where((x) => x.startsWith('credit ')), isEmpty);
      expect(find.textContaining('sees this device\'s IP address'), findsOneWidget, reason: 'the node sees the IP: said plainly');
      expect(find.textContaining('never who you are'), findsNothing);
      await t.ensureVisible(find.byKey(const Key('vpn-consent')));
      await t.tap(find.byKey(const Key('vpn-consent')));
      await t.pump();
      await t.pump();
      expect(saved.last.consentedRate, _rate);
      expect(saved.last.payee, qrVpnPayee('she1test'));
      await t.pump(const Duration(seconds: 3));
      // Once agreed, the app is handed the credit secret over loopback, and nothing else of the wallet.
      expect(link.calls.where((x) => x.startsWith('credit ')).first, 'credit ${'ab' * 32} $_rate');
    });

    testWidgets('an app without this wallet\'s credit is handed it, and nothing is paid on that status', (t) async {
      final link = BillingLink();
      final paid = <String>[];
      await show(t, link, _plan(consented: _rate), [], paid: paid);
      expect(link.calls.where((x) => x.startsWith('credit ')), hasLength(1));
      expect(paid, isEmpty);
      expect(find.text('Credit left: asking the Finland node'), findsOneWidget);
    });

    testWidgets('with consent and the credit held but empty, two tabs pay 10 GiB once and hand over the receipt', (t) async {
      final link = BillingLink()..held = _plan().creditId;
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
      final link = BillingLink()
        ..rate = _rate * BigInt.two
        ..held = _plan().creditId;
      final paid = <String>[];
      await show(t, link, _plan(consented: _rate), [], paid: paid);
      expect(find.byKey(const Key('vpn-reconsent')), findsOneWidget);
      expect(paid, isEmpty);
    });

    testWidgets('at the cap it says so and pays nothing', (t) async {
      final link = BillingLink()..held = _plan().creditId;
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
  String? held; // the id of the credit the app holds; the node has answered for it
  final calls = <String>[];

  QrVpnStatus _now() => QrVpnStatus(
        state: 'on',
        dns: 'tunnel only',
        ipv6: 'blocked',
        bill: QrVpnBill(rate: rate, payCode: 'she1test', minConf: 9, state: billState, bytesLeft: left, credit: held != null, creditId: held, known: held != null),
      );

  @override
  Future<bool> present() async => true;
  @override
  Future<QrVpnStatus> status(String code) async => _now();
  @override
  Future<bool> credit(String code, String secret, BigInt? consentedRate) async {
    calls.add('credit $secret $consentedRate');
    held = QrVpnPlan(secret: secret, cap: BigInt.one, month: '2027-07', spent: BigInt.zero).creditId;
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
