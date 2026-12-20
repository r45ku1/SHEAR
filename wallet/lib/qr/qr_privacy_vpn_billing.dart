// The Privacy VPN vortice's pay-per-use billing (C-1241; ShearPrivacyVPN docs/BILLING.md).
//
// The Finland node advertises its rate (rho per GiB) and its pay code. This vortice, once the
// user has agreed to that rate, that payee and a monthly cap, buys traffic in 10 GiB top-ups
// from Spendable when the credit runs low, and hands the payment's opening (value, rho, r of
// the payee's note) to the Shear Privacy VPN app, which passes it to the node over the tunnel.
// The node checks it on chain and credits a bearer credit. Its 32-byte secret is held by this
// wallet and, in memory, by the app, which shows it to the node inside the encrypted session;
// the node keeps only its SHA-384. Sessions that show one credit can be linked by the node.
// The app never spends; only this vortice does, and only:
//   - after the user agreed to the rate and payee shown; a higher rate or another payee stops
//     auto-pay until they agree again (a lower rate needs no new consent);
//   - while this calendar month's payments plus the next one stay within the cap;
//   - when Spendable covers the payment and the levy;
//   - once the last payment's receipt was counted and the app shows that credit in use, and
//     at least ten minutes after the last top-up, so nothing is ever paid twice.
// One QrVpnBiller per wallet does all of it, one round at a time.
// Nothing here dials anything: the loopback calls are qr_privacy_vpn.dart's.
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart' as c;
import 'package:flutter/foundation.dart';

import 'qr_suite.dart' show QrError;

final BigInt kQrVpnGib = BigInt.one << 30;
final BigInt kQrVpnTopUpGib = BigInt.from(10);
final BigInt kQrVpnLowBytes = BigInt.two << 30;
final BigInt kQrVpnRhoPerShe = BigInt.from(10).pow(11);
// Until the user sets one: 0.50 SHE a month, 50 GiB at the launch rate.
final BigInt kQrVpnDefaultCap = BigInt.from(50000000000);

const String kQrVpnCapReached = 'This month\'s cap is reached. Auto-pay waits for the next month, or a higher cap.';
const String kQrVpnShort = 'Spendable does not cover the next top-up and its levy. Auto-pay waits.';
const String kQrVpnWaitReceipt = 'The last top-up is on its way: the Finland node counts it once it has enough confirmations.';
const String kQrVpnPaying = 'Topping up 10 GiB from Spendable…';
const String kQrVpnNeedConsent = 'Auto-pay is off. Nothing is paid until you agree to the rate and the cap.';
const String kQrVpnNewPayee = 'The Finland node asks to be paid at a new pay code. Auto-pay waits until you agree to it.';
const String kQrVpnWaitUse = 'The last top-up was counted. Auto-pay waits until the app shows that credit in use.';
const String kQrVpnNothingPaid = 'The top-up could not be made. Nothing was paid; auto-pay tries again later.';
const String kQrVpnMaybePaid =
    'The top-up may have gone through. The wallet keeps asking the Finland node to count it, and buys nothing more until it answers.';
const String kQrVpnStopped = 'Auto-pay changed while the top-up was being made, so it was not sent. Nothing was paid.';
final Duration kQrVpnTopUpGap = const Duration(minutes: 10);
final Duration kQrVpnReceiptEvery = const Duration(seconds: 30);
final Duration kQrVpnForgetAfter = const Duration(hours: 1);

/// The payee a consent is for: SHA-256 of the pay code as the node shows it, trimmed and lower case.
String qrVpnPayee(String payCode) => c.sha256.convert(utf8.encode(payCode.trim().toLowerCase())).toString();

/// The node's bill, as the app reports it.
class QrVpnBill {
  const QrVpnBill({
    required this.rate,
    required this.payCode,
    required this.minConf,
    required this.state,
    required this.bytesLeft,
    required this.credit,
    this.rateChanged = false,
  });

  final BigInt rate;
  final String payCode;
  final int minConf;
  final String state;
  final BigInt bytesLeft;

  /// Whether the app holds this wallet's credit.
  final bool credit;
  final bool rateChanged;

  static QrVpnBill? fromJson(Object? j) {
    if (j is! Map) return null;
    final rate = j['rate'];
    final code = j['payCode'];
    final left = j['bytesLeft'];
    final minConf = j['minConf'];
    final state = j['state'];
    if (rate is! int || rate <= 0 || code is! String || !code.startsWith('she1') || left is! int || left < 0 || minConf is! int) return null;
    const states = {'none', 'pending', 'ok', 'empty', 'rejected'};
    return QrVpnBill(
      rate: BigInt.from(rate),
      payCode: code,
      minConf: minConf,
      state: state is String && states.contains(state) ? state : 'none',
      bytesLeft: BigInt.from(left),
      credit: j['credit'] == true,
      rateChanged: j['rateChanged'] == true,
    );
  }
}

/// The opening of a payment's note to the node: what the node checks on chain.
class QrVpnOpening {
  const QrVpnOpening({required this.value, required this.rho, required this.r});
  final BigInt value;
  final String rho; // 48 bytes, hex
  final String r; // 32 bytes, hex
}

final _hex64 = RegExp(r'^[0-9a-f]{64}$');

String qrVpnMonth(DateTime local) => '${local.year.toString().padLeft(4, '0')}-${local.month.toString().padLeft(2, '0')}';

/// What the vortice keeps in the wallet file (sealed with it).
class QrVpnPlan {
  QrVpnPlan({
    required this.secret,
    required this.cap,
    required this.month,
    required this.spent,
    this.consentedRate,
    this.payee,
    this.pending,
    this.pendingAt,
    this.lastTopUp,
    this.awaitingUse = false,
  });

  /// The bearer credit's secret, 32 bytes hex. The node keeps only its SHA-384.
  final String secret;

  /// The rate and payee the user agreed to; null: no consent, nothing is paid.
  final BigInt? consentedRate;
  final String? payee;
  final BigInt cap;

  /// The calendar month (local time) [spent] counts.
  final String month;
  final BigInt spent;

  /// The receipt of the last payment until the node counted it (or refused it), and when it was made.
  final Map<String, Object?>? pending;
  final int? pendingAt;

  /// When the last top-up was made (ms since the epoch).
  final int? lastTopUp;

  /// A top-up was counted and the app has not yet shown that credit in use.
  final bool awaitingUse;

  static QrVpnPlan fresh(Random rng, DateTime now) => QrVpnPlan(
        secret: List.generate(32, (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0')).join(),
        cap: kQrVpnDefaultCap,
        month: qrVpnMonth(now),
        spent: BigInt.zero,
      );

  String get creditId =>
      c.sha384.convert([for (var i = 0; i < 32; i++) int.parse(secret.substring(2 * i, 2 * i + 2), radix: 16)]).toString();

  QrVpnPlan copy({
    BigInt? consentedRate,
    String? payee,
    bool clearConsent = false,
    BigInt? cap,
    String? month,
    BigInt? spent,
    Map<String, Object?>? pending,
    int? pendingAt,
    bool clearPending = false,
    int? lastTopUp,
    bool? awaitingUse,
  }) =>
      QrVpnPlan(
        secret: secret,
        consentedRate: clearConsent ? null : (consentedRate ?? this.consentedRate),
        payee: clearConsent ? null : (payee ?? this.payee),
        cap: cap ?? this.cap,
        month: month ?? this.month,
        spent: spent ?? this.spent,
        pending: clearPending ? null : (pending ?? this.pending),
        pendingAt: clearPending ? null : (pendingAt ?? this.pendingAt),
        lastTopUp: lastTopUp ?? this.lastTopUp,
        awaitingUse: awaitingUse ?? this.awaitingUse,
      );

  Map<String, Object?> toJson() => {
        'secret': secret,
        if (consentedRate != null) 'consentedRate': consentedRate.toString(),
        if (payee != null) 'payee': payee,
        'cap': cap.toString(),
        'month': month,
        'spent': spent.toString(),
        if (pending != null) 'pending': pending,
        if (pendingAt != null) 'pendingAt': pendingAt,
        if (lastTopUp != null) 'lastTopUp': lastTopUp,
        if (awaitingUse) 'awaitingUse': true,
      };

  /// A plan read back from the wallet file. Anything damaged reads as a fresh plan's field;
  /// a consent that does not read is no consent.
  static QrVpnPlan fromJson(Object? j, {Random? rng, DateTime? now}) {
    final m = j is Map ? j : const {};
    final base = fresh(rng ?? Random.secure(), now ?? DateTime.now());
    BigInt? num(Object? v) {
      if (v is! String || !RegExp(r'^[0-9]{1,30}$').hasMatch(v)) return null;
      return BigInt.parse(v);
    }

    int? ms(Object? v) => v is int && v >= 0 ? v : null;

    final s = m['secret'];
    // A plan whose credit is damaged is a fresh plan: its consent and counts go with it.
    if (s is! String || !_hex64.hasMatch(s)) return base;
    final rate = num(m['consentedRate']);
    final payee = m['payee'];
    final month = m['month'];
    final p = m['pending'];
    final pending = p is Map ? Map<String, Object?>.from(p) : null;
    return QrVpnPlan(
      secret: s,
      consentedRate: rate != null && rate > BigInt.zero ? rate : null,
      payee: payee is String && _hex64.hasMatch(payee) ? payee : null,
      cap: num(m['cap']) ?? base.cap,
      month: month is String && RegExp(r'^\d{4}-\d{2}$').hasMatch(month) ? month : base.month,
      spent: num(m['spent']) ?? BigInt.zero,
      pending: pending,
      // A receipt read back without its time counts from now: it can be forgotten an hour later.
      pendingAt: pending == null ? null : (ms(m['pendingAt']) ?? (now ?? DateTime.now()).millisecondsSinceEpoch),
      lastTopUp: ms(m['lastTopUp']),
      awaitingUse: m['awaitingUse'] == true,
    );
  }
}

/// The plan for the month of [now]: a new month starts its count again.
/// The month only moves forward: a clock set back never opens a month's cap again.
QrVpnPlan qrVpnRolled(QrVpnPlan p, DateTime now) {
  final m = qrVpnMonth(now);
  return m.compareTo(p.month) > 0 ? p.copy(month: m, spent: BigInt.zero) : p;
}

sealed class QrVpnStep {
  const QrVpnStep();
}

class QrVpnIdle extends QrVpnStep {
  const QrVpnIdle();
}

class QrVpnNeedConsent extends QrVpnStep {
  const QrVpnNeedConsent();
}

class QrVpnReconsent extends QrVpnStep {
  const QrVpnReconsent(this.rate);
  final BigInt rate;
}

class QrVpnNewPayee extends QrVpnStep {
  const QrVpnNewPayee();
}

class QrVpnWaitReceipt extends QrVpnStep {
  const QrVpnWaitReceipt();
}

class QrVpnWaitUse extends QrVpnStep {
  const QrVpnWaitUse();
}

class QrVpnSoon extends QrVpnStep {
  const QrVpnSoon();
}

class QrVpnCapReached extends QrVpnStep {
  const QrVpnCapReached();
}

class QrVpnShort extends QrVpnStep {
  const QrVpnShort();
}

class QrVpnPay extends QrVpnStep {
  const QrVpnPay(this.amount, this.payCode);
  final BigInt amount;
  final String payCode;
}

/// What auto-pay does next. Pure: the panel does it.
QrVpnStep qrVpnNextStep({required QrVpnPlan plan, required QrVpnBill? bill, required BigInt? spendable, required BigInt levy, required DateTime now}) {
  if (bill == null) return const QrVpnIdle();
  final p = qrVpnRolled(plan, now);
  final agreed = p.consentedRate;
  if (agreed == null || p.payee == null) return const QrVpnNeedConsent();
  if (p.payee != qrVpnPayee(bill.payCode)) return const QrVpnNewPayee();
  if (bill.rate > agreed) return QrVpnReconsent(bill.rate);
  if (p.pending != null) return const QrVpnWaitReceipt();
  if (p.awaitingUse) return const QrVpnWaitUse();
  final low = bill.state == 'none' || bill.state == 'empty' || bill.bytesLeft < kQrVpnLowBytes;
  if (!low) return const QrVpnIdle();
  final last = p.lastTopUp;
  if (last != null && now.millisecondsSinceEpoch - last < kQrVpnTopUpGap.inMilliseconds) return const QrVpnSoon();
  final amount = bill.rate * kQrVpnTopUpGib;
  if (p.spent + amount > p.cap) return const QrVpnCapReached();
  if (spendable == null || spendable < amount + levy) return const QrVpnShort();
  return QrVpnPay(amount, bill.payCode);
}

/// An amount in SHE: at least two decimals, more only when they are not zero.
String qrVpnShe(BigInt rho) {
  final whole = rho ~/ kQrVpnRhoPerShe;
  var frac = (rho % kQrVpnRhoPerShe).toString().padLeft(11, '0');
  while (frac.length > 2 && frac.endsWith('0')) {
    frac = frac.substring(0, frac.length - 1);
  }
  return '$whole.$frac SHE';
}

String qrVpnRateLine(BigInt rate) => '${qrVpnShe(rate)} per GiB';

String qrVpnGib(BigInt bytes) {
  final tenths = bytes * BigInt.from(10) ~/ kQrVpnGib;
  return '${tenths ~/ BigInt.from(10)}.${tenths % BigInt.from(10)} GiB';
}

/// A SHE amount typed by the user, in rho; null when it is not one.
BigInt? qrParseVpnShe(String text) {
  final m = RegExp(r'^\s*(\d{1,9})(?:\.(\d{1,11}))?\s*$').firstMatch(text);
  if (m == null) return null;
  return BigInt.parse(m.group(1)!) * kQrVpnRhoPerShe + BigInt.parse((m.group(2) ?? '').padRight(11, '0'));
}

/// Pays [amount] rho from Spendable to [payCode]. [beforeHandIn] is called with the payee
/// note's opening once the payment is built and proved, before it is handed to a node; if it
/// throws, nothing is handed in and the error comes back. Returns once the node took it.
typedef QrVpnPayFn = Future<void> Function(String payCode, BigInt amount, Future<void> Function(QrVpnOpening opening) beforeHandIn);

class _QrVpnNotNow implements Exception {
  const _QrVpnNotNow();
}

/// The one owner of the plan for this wallet: every change is made to the plan as it is now and
/// saved before it counts, one at a time, and only one round of auto-pay runs at once.
class QrVpnBiller extends ChangeNotifier {
  QrVpnBiller({
    required QrVpnPlan plan,
    required this.save,
    required this.pay,
    required this.spendable,
    required this.levy,
    DateTime Function()? now,
  })  : _plan = plan,
        _now = now ?? DateTime.now;

  final Future<void> Function(QrVpnPlan plan) save;
  final QrVpnPayFn pay;
  final BigInt? Function() spendable;
  final BigInt levy;
  final DateTime Function() _now;

  QrVpnPlan _plan;
  QrVpnPlan get plan => _plan;
  QrVpnStep _step = const QrVpnIdle();
  QrVpnStep get step => _step;
  String? _note;

  /// The last thing that happened to money, when there is one to tell.
  String? get note => _note;
  bool _paying = false;
  bool get paying => _paying;
  bool _inRound = false;
  DateTime? _lastReceipt;
  Future<void> _saves = Future.value();

  bool get canForget {
    final at = _plan.pendingAt;
    return _plan.pending != null && at != null && _now().millisecondsSinceEpoch - at >= kQrVpnForgetAfter.inMilliseconds;
  }

  /// Applies [change] to the plan as it is when its turn comes, saves it, and only then keeps it.
  Future<void> _update(QrVpnPlan Function(QrVpnPlan now) change) {
    final run = _saves.then((_) async {
      final next = change(_plan);
      if (identical(next, _plan)) return;
      await save(next);
      _plan = next;
      notifyListeners();
    });
    _saves = run.then((_) {}, onError: (_) {});
    return run;
  }

  void _tell(String? note) {
    _note = note;
    notifyListeners();
  }

  Future<void> consent(QrVpnBill bill) async {
    await _update((p) => p.copy(consentedRate: bill.rate, payee: qrVpnPayee(bill.payCode)));
    _tell(null);
  }

  Future<void> stop() => _update((p) => p.copy(clearConsent: true));

  Future<void> setCap(BigInt cap) => _update((p) => p.copy(cap: cap));

  /// Forgets a receipt the node has not counted for an hour. What it paid stays counted.
  Future<void> forgetPending() async {
    if (!canForget) return;
    await _update((p) => p.copy(clearPending: true));
    _tell(null);
  }

  Future<void> _answered(Map<String, Object?>? ans) async {
    final state = ans?['state'];
    if (state == 'ok') {
      await _update((p) => p.copy(clearPending: true, awaitingUse: true));
      _tell(null);
    } else if (state == 'rejected') {
      // A refusal is not tried again: auto-pay stays off until the user agrees again.
      await _update((p) => p.copy(clearPending: true, clearConsent: true));
      _tell('The Finland node refused the last top-up (${ans?['reason'] ?? 'no reason'}). Auto-pay is off until you agree again.');
    }
  }

  /// One round: the credit to the app, the last receipt again until it is counted, then the
  /// next top-up if the rules allow it. A round asked for while one runs does nothing.
  Future<void> round({
    required QrVpnBill? bill,
    required Future<bool> Function(String secret, BigInt? consentedRate) credit,
    required Future<Map<String, Object?>?> Function(Map<String, Object?> receipt) receipt,
  }) async {
    if (_inRound) return;
    _inRound = true;
    try {
      await _round(bill, credit, receipt);
    } catch (_) {
      // A round that failed (a save, the app) changes nothing; the next one starts afresh.
    } finally {
      _inRound = false;
    }
  }

  Future<void> _round(
    QrVpnBill? bill,
    Future<bool> Function(String secret, BigInt? consentedRate) credit,
    Future<Map<String, Object?>?> Function(Map<String, Object?> receipt) receipt,
  ) async {
    if (bill == null) {
      _step = const QrVpnIdle();
      notifyListeners();
      return;
    }
    await _update((p) => qrVpnRolled(p, _now()));
    if (!bill.credit) await credit(_plan.secret, _plan.consentedRate);
    if (_plan.awaitingUse && bill.credit && bill.state == 'ok' && bill.bytesLeft > BigInt.zero) {
      await _update((p) => p.copy(awaitingUse: false));
    }
    final pending = _plan.pending;
    final last = _lastReceipt;
    if (pending != null && (last == null || _now().difference(last) >= kQrVpnReceiptEvery)) {
      _lastReceipt = _now();
      await _answered(await receipt(pending));
    }
    _step = qrVpnNextStep(plan: _plan, bill: bill, spendable: spendable(), levy: levy, now: _now());
    notifyListeners();
    final step = _step;
    if (step is QrVpnPay) await _topUp(step, bill, receipt);
  }

  Future<void> _topUp(QrVpnPay step, QrVpnBill bill, Future<Map<String, Object?>?> Function(Map<String, Object?> receipt) receipt) async {
    _paying = true;
    _tell(kQrVpnPaying);
    var kept = false;
    try {
      await pay(step.payCode, step.amount, (o) async {
        await _update((p) {
          // Checked again on the plan as it is now: the user may have stopped auto-pay or
          // lowered the cap while the payment was proved.
          final again = qrVpnNextStep(plan: p, bill: bill, spendable: o.value + levy, levy: levy, now: _now());
          if (again is! QrVpnPay || again.amount != step.amount || again.payCode != step.payCode || o.value != step.amount) {
            throw const _QrVpnNotNow();
          }
          final at = _now().millisecondsSinceEpoch;
          return p.copy(
            spent: p.spent + step.amount,
            pending: {'creditId': p.creditId, 'value': o.value.toInt(), 'rho': o.rho, 'r': o.r},
            pendingAt: at,
            lastTopUp: at,
          );
        });
        kept = true;
      });
    } catch (e) {
      _paying = false;
      if (!kept) {
        _tell(e is _QrVpnNotNow ? kQrVpnStopped : kQrVpnNothingPaid);
      } else if (e is QrError && e.reason.startsWith('qr_send_refused')) {
        // The node refused it: nothing left the wallet, so the spend is taken back.
        await _update((p) => p.copy(clearPending: true, spent: p.spent >= step.amount ? p.spent - step.amount : BigInt.zero));
        _tell(kQrVpnNothingPaid);
      } else {
        _tell(kQrVpnMaybePaid);
      }
      return;
    }
    _paying = false;
    _tell(kQrVpnWaitReceipt);
    _lastReceipt = _now();
    await _answered(await receipt(_plan.pending!));
  }
}
