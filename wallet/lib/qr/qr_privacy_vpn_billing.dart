// The Privacy VPN vortice's pay-per-use billing (ShearPrivacyVPN docs/BILLING.md).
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
//   - when the app's status, proved with the pairing code, says the node has answered for this
//     wallet's own credit (its id), and that credit is low;
//   - once the last payment's receipt was counted and the app shows that credit in use, and
//     at least ten minutes after the last top-up, so nothing is ever paid twice; a top-up the
//     node refused still counts against the cap (only the node says it was refused);
//   - in the one process that holds the wallet file's Privacy VPN lock (a second window on
//     the same wallet pays nothing and changes nothing).
// One QrVpnBiller per wallet does all of it, one round at a time. The credit goes to the app
// only once the user agreed, or once it holds something paid for: until then the node sees no
// credit at all, so it can link nothing.
// Nothing here dials anything: the loopback calls are qr_privacy_vpn.dart's.
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart' as c;
import 'package:flutter/foundation.dart';

import 'qr_keys.dart' show qrNoteCommit, qrSheAsset;
import 'qr_spend.dart' show QrBuiltSpend;
import 'qr_suite.dart' show QrError;

final BigInt kQrVpnGib = BigInt.one << 30;
final BigInt kQrVpnTopUpGib = BigInt.from(10);
final BigInt kQrVpnLowBytes = BigInt.two << 30;
final BigInt kQrVpnRhoPerShe = BigInt.from(10).pow(11);
// Until the user sets one: 0.50 SHE a month, 50 GiB at the launch rate.
final BigInt kQrVpnDefaultCap = BigInt.from(50000000000);
// The highest cap that can be set: 1,000,000 SHE a month (far inside the 64-bit range).
final BigInt kQrVpnMaxCap = BigInt.from(1000000) * BigInt.from(10).pow(11);
const int kQrVpnHistoryMax = 8;

const String kQrVpnCapReached = 'This month\'s cap is reached. Auto-pay waits for the next month, or a higher cap.';
const String kQrVpnShort = 'Spendable does not cover the next top-up and its levy. Auto-pay waits.';
const String kQrVpnChoiceNotSaved = 'That change could not be saved to this wallet, so nothing changed. Try again.';
const String kQrVpnSpendableUnknown = 'Spendable is not known yet: the wallet is catching up with the chain. Auto-pay waits.';
const String kQrVpnWaitReceipt = 'The last top-up is on its way: the Finland node counts it once it has enough confirmations.';
const String kQrVpnPaying = 'Topping up 10 GiB from Spendable…';
const String kQrVpnNeedConsent = 'Auto-pay is off. Nothing is paid until you agree to the rate, the payee and the cap.';
const String kQrVpnNewPayee = 'The Finland node asks to be paid at a new pay code. Auto-pay waits until you agree to it.';
const String kQrVpnWaitUse = 'The last top-up was counted. Auto-pay waits until the app shows that credit in use.';
const String kQrVpnWaitNode = 'Waiting for the Finland node to confirm this wallet\'s credit.';
const String kQrVpnSoonLine = 'Top-ups are at least ten minutes apart. Auto-pay waits a little.';
const String kQrVpnOtherPayer = 'Another window on this wallet does the paying. Changes to auto-pay are made there.';
const String kQrVpnCreditRefused = 'The app did not take this wallet\'s credit. Auto-pay waits and tries again.';
const String kQrVpnNothingPaid = 'The top-up could not be made. Nothing was paid; auto-pay tries again in a few minutes.';
const String kQrVpnRefusedKept =
    'The wallet\'s node refused the top-up. In case it went through anyway, it counts against this month\'s cap, '
    'and its opening is kept in this wallet\'s Privacy VPN history.';
const String kQrVpnCannotSave = 'The wallet could not save its Privacy VPN plan. Auto-pay waits and tries again.';
const String kQrVpnMaybePaid =
    'The top-up may have gone through. The wallet keeps asking the Finland node to count it, and buys nothing more until it answers.';
const String kQrVpnStopped =
    'Auto-pay, the cap or the month changed while the top-up was being made, so it was not sent. Nothing was paid.';
final Duration kQrVpnTopUpGap = const Duration(minutes: 10);
final Duration kQrVpnReceiptEvery = const Duration(seconds: 30);
final Duration kQrVpnForgetAfter = const Duration(hours: 1);
// After a top-up that could not be made, the next try waits this long (no proof every poll).
final Duration kQrVpnRetryAfter = const Duration(minutes: 2);

/// Why the node refused a top-up, in this wallet's own words: the node never chooses the text.
String qrVpnRejectedLine(Object? reason) {
  final why = switch (reason) {
    'small' => 'it was below the node\'s rate',
    'old' => 'it was in a block too old for the node to check',
    'malformed' => 'the node could not read it',
    _ => 'for a reason this wallet does not know',
  };
  return 'The Finland node refused the last top-up: $why. Auto-pay is off until you agree again. '
      'The payment is kept in this wallet\'s Privacy VPN history.';
}

/// The payee a consent is for: SHA-256 of the pay code as the node shows it, trimmed and lower case.
String qrVpnPayee(String payCode) => c.sha256.convert(utf8.encode(payCode.trim().toLowerCase())).toString();

/// The pay code as the consent shows it: its start and end, enough to tell two apart.
String qrVpnPayCodeShort(String payCode) {
  final t = payCode.trim().toLowerCase();
  return t.length <= 24 ? t : '${t.substring(0, 12)}…${t.substring(t.length - 8)}';
}

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _hex96 = RegExp(r'^[0-9a-f]{96}$');

/// The node's bill, as the app reports it.
class QrVpnBill {
  const QrVpnBill({
    required this.rate,
    required this.payCode,
    required this.minConf,
    required this.state,
    required this.bytesLeft,
    required this.credit,
    this.creditId,
    this.known = false,
    this.rateChanged = false,
  });

  final BigInt rate;
  final String payCode;
  final int minConf;
  final String state;
  final BigInt bytesLeft;

  /// Whether the app holds a credit (any credit: [creditId] says whose).
  final bool credit;

  /// The id (SHA-384, never the secret) of the credit the app holds, and whether this
  /// session's node has answered for it. Until it has, [state] and [bytesLeft] mean nothing.
  final String? creditId;
  final bool known;
  final bool rateChanged;

  /// Whether the state is the node's word on this wallet's own credit.
  bool isOf(String planCreditId) => known && creditId == planCreditId;

  static QrVpnBill? fromJson(Object? j) {
    if (j is! Map) return null;
    final rate = j['rate'];
    final code = j['payCode'];
    final left = j['bytesLeft'];
    final minConf = j['minConf'];
    final state = j['state'];
    final cid = j['creditId'];
    if (rate is! int || rate <= 0 || code is! String || !code.startsWith('she1') || left is! int || left < 0 || minConf is! int) return null;
    const states = {'none', 'pending', 'ok', 'empty', 'rejected'};
    return QrVpnBill(
      rate: BigInt.from(rate),
      payCode: code,
      minConf: minConf,
      state: state is String && states.contains(state) ? state : 'none',
      bytesLeft: BigInt.from(left),
      credit: j['credit'] == true,
      creditId: cid is String && _hex96.hasMatch(cid) ? cid : null,
      known: j['known'] == true,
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

String _hexOf(Object? bytes) => (bytes! as List).map((b) => (b as int).toRadixString(16).padLeft(2, '0')).join();

Uint8List _bytesOf(String hex) => Uint8List.fromList([for (var i = 0; i < hex.length; i += 2) int.parse(hex.substring(i, i + 2), radix: 16)]);

/// The opening of a built send's first output, which pays the receiver (qr_spend.dart), read
/// from what was built and checked: it must be the payee's note, and recompute the send's
/// first commitment, or nothing is handed in (a receipt the node could never match is a
/// payment lost).
QrVpnOpening qrVpnOpeningOf(QrBuiltSpend made, Uint8List payeeAddr) {
  final out = (made.circuit['outputs']! as List).first as Map;
  final value = BigInt.parse(out['value']! as String);
  final rho = _hexOf((made.circuit['rhos']! as List).first);
  final r = _hexOf(out['r']);
  final addr = _hexOf(out['addr']);
  final cm = qrNoteCommit(value: value, asset: qrSheAsset, addr: payeeAddr, rho: _bytesOf(rho), r: _bytesOf(r));
  if (addr != _hexOf(payeeAddr) || made.cms.isEmpty || _hexOf(cm) != _hexOf(made.cms.first)) throw QrError('qr_vpn_opening');
  return QrVpnOpening(value: value, rho: rho, r: r);
}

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
    this.history = const [],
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

  /// Receipts of payments the node refused or the user forgot, newest last (at most
  /// [kQrVpnHistoryMax]): {receipt, why, at}. Kept so a paid opening is never lost unseen.
  final List<Map<String, Object?>> history;

  static QrVpnPlan fresh(Random rng, DateTime now) => QrVpnPlan(
        secret: _newSecret(rng),
        cap: kQrVpnDefaultCap,
        month: qrVpnMonth(now),
        spent: BigInt.zero,
      );

  static String _newSecret(Random rng) => List.generate(32, (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0')).join();

  String get creditId => c.sha384.convert(_bytesOf(secret)).toString();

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
    List<Map<String, Object?>>? history,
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
        history: history ?? this.history,
      );

  /// The pending receipt moved to the history with [why], and cleared.
  QrVpnPlan discarding(String why, int at) {
    final p = pending;
    if (p == null) return this;
    final h = [...history, {'receipt': p, 'why': why, 'at': at}];
    return copy(clearPending: true, history: h.length > kQrVpnHistoryMax ? h.sublist(h.length - kQrVpnHistoryMax) : h);
  }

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
        if (history.isNotEmpty) 'history': history,
      };

  /// A plan read back from the wallet file. It fails closed: a consent that does not read is
  /// no consent, a spend that does not read is the whole cap (nothing more this month), and a
  /// damaged credit secret is a new credit with the plan's counts and pending payment kept.
  static QrVpnPlan fromJson(Object? j, {Random? rng, DateTime? now}) {
    if (j is! Map) return fresh(rng ?? Random.secure(), now ?? DateTime.now());
    final m = j;
    final at = now ?? DateTime.now();
    BigInt? num(Object? v) {
      if (v is! String || !RegExp(r'^[0-9]{1,30}$').hasMatch(v)) return null;
      return BigInt.parse(v);
    }

    int? ms(Object? v) => v is int && v >= 0 ? v : null;

    final s = m['secret'];
    final secretOk = s is String && _hex64.hasMatch(s);
    final rate = num(m['consentedRate']);
    final payee = m['payee'];
    final month = m['month'];
    final p = m['pending'];
    var pending = p is Map ? Map<String, Object?>.from(p) : null;
    final capRead = num(m['cap']);
    final cap = capRead == null || capRead > kQrVpnMaxCap ? kQrVpnDefaultCap : capRead;
    final h = m['history'];
    final secret = secretOk ? s : _newSecret(rng ?? Random.secure());
    if (!secretOk && pending != null) {
      // The pending payment is told to the node for the credit this wallet now holds, so what
      // it buys is not lost to a secret nobody has.
      pending = {...pending, 'creditId': c.sha384.convert(_bytesOf(secret)).toString()};
    }
    return QrVpnPlan(
      secret: secret,
      // A new credit is agreed to again: its consent does not carry over.
      consentedRate: secretOk && rate != null && rate > BigInt.zero ? rate : null,
      payee: secretOk && payee is String && _hex64.hasMatch(payee) ? payee : null,
      cap: cap,
      month: month is String && RegExp(r'^\d{4}-\d{2}$').hasMatch(month) ? month : qrVpnMonth(at),
      spent: num(m['spent']) ?? cap,
      pending: pending,
      // A receipt read back without its time counts from now: it can be forgotten an hour later.
      pendingAt: pending == null ? null : (ms(m['pendingAt']) ?? at.millisecondsSinceEpoch),
      lastTopUp: ms(m['lastTopUp']),
      awaitingUse: m['awaitingUse'] == true,
      history: h is List ? _newest([for (final e in h) if (e is Map) Map<String, Object?>.from(e)]) : const [],
    );
  }
}

List<Map<String, Object?>> _newest(List<Map<String, Object?>> h) => h.length > kQrVpnHistoryMax ? h.sublist(h.length - kQrVpnHistoryMax) : h;

/// The plan for the month of [now]: a new month starts its count again.
/// The month only moves forward: a clock set back never opens a month's cap again.
QrVpnPlan qrVpnRolled(QrVpnPlan p, DateTime now) {
  final m = qrVpnMonth(now);
  return m.compareTo(p.month) > 0 ? p.copy(month: m, spent: BigInt.zero) : p;
}

/// The plan with its times no later than [now] (a clock that was ahead must not stop auto-pay).
QrVpnPlan qrVpnClamped(QrVpnPlan p, DateTime now) {
  final t = now.millisecondsSinceEpoch;
  final last = p.lastTopUp;
  final at = p.pendingAt;
  if ((last == null || last <= t) && (at == null || at <= t)) return p;
  return p.copy(lastTopUp: last != null && last > t ? t : null, pendingAt: at != null && at > t ? t : null);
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

/// The node has not yet answered for this wallet's credit in this session.
class QrVpnWaitNode extends QrVpnStep {
  const QrVpnWaitNode();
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

/// Spendable is not known (the wallet is not at the tip): nothing is paid, and nothing is said
/// about whether it would cover the top-up.
class QrVpnSpendableUnknown extends QrVpnStep {
  const QrVpnSpendableUnknown();
}

/// Another window on this wallet holds the billing.
class QrVpnOtherPayer extends QrVpnStep {
  const QrVpnOtherPayer();
}

class QrVpnPay extends QrVpnStep {
  const QrVpnPay(this.amount, this.payCode);
  final BigInt amount;
  final String payCode;
}

/// What auto-pay does next. Pure: the biller does it.
QrVpnStep qrVpnNextStep({required QrVpnPlan plan, required QrVpnBill? bill, required BigInt? spendable, required BigInt levy, required DateTime now}) {
  if (bill == null) return const QrVpnIdle();
  final p = qrVpnRolled(plan, now);
  final agreed = p.consentedRate;
  if (agreed == null || p.payee == null) return const QrVpnNeedConsent();
  if (p.payee != qrVpnPayee(bill.payCode)) return const QrVpnNewPayee();
  if (bill.rate > agreed) return QrVpnReconsent(bill.rate);
  if (p.pending != null) return const QrVpnWaitReceipt();
  // Only the node's word on this wallet's own credit counts: an app that restarted, a new
  // session, or another wallet's credit says nothing about whether this one is low.
  if (!bill.isOf(p.creditId)) return const QrVpnWaitNode();
  if (p.awaitingUse) return const QrVpnWaitUse();
  final low = bill.state == 'none' || bill.state == 'empty' || bill.bytesLeft < kQrVpnLowBytes;
  if (!low) return const QrVpnIdle();
  final last = p.lastTopUp;
  final t = now.millisecondsSinceEpoch;
  if (last != null && t - last < kQrVpnTopUpGap.inMilliseconds && last <= t) return const QrVpnSoon();
  final amount = bill.rate * kQrVpnTopUpGib;
  if (p.spent + amount > p.cap) return const QrVpnCapReached();
  if (spendable == null) return const QrVpnSpendableUnknown();
  if (spendable < amount + levy) return const QrVpnShort();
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

/// A SHE amount typed by the user, in rho; null when it is not one or is above [kQrVpnMaxCap].
BigInt? qrParseVpnShe(String text) {
  final m = RegExp(r'^\s*(\d{1,9})(?:\.(\d{1,11}))?\s*$').firstMatch(text);
  if (m == null) return null;
  final v = BigInt.parse(m.group(1)!) * kQrVpnRhoPerShe + BigInt.parse((m.group(2) ?? '').padRight(11, '0'));
  return v > kQrVpnMaxCap ? null : v;
}

/// Pays [amount] rho from Spendable to [payCode]. [beforeHandIn] is called with the payee
/// note's opening once the payment is built and proved, before it is handed to a node; if it
/// throws, nothing is handed in and the error comes back. Returns once the node took it.
typedef QrVpnPayFn = Future<void> Function(String payCode, BigInt amount, Future<void> Function(QrVpnOpening opening) beforeHandIn);

/// Takes the billing for this process: the plan on disk when it is now the payer, null when
/// another window on the wallet holds it.
typedef QrVpnClaimFn = Future<QrVpnPlan?> Function();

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
    QrVpnClaimFn? claim,
    this.release,
    this.onDisk,
    DateTime Function()? now,
  })  : _plan = plan,
        _claim = claim,
        _owner = claim == null,
        _now = now ?? DateTime.now;

  final Future<void> Function(QrVpnPlan plan) save;
  final QrVpnPayFn pay;
  final BigInt? Function() spendable;
  final BigInt levy;
  final QrVpnClaimFn? _claim;

  /// Lets the wallet file's billing lock go (another window may pay from then on).
  final void Function()? release;

  /// The plan on disk, read now: what a window that does not pay shows.
  final Future<QrVpnPlan?> Function()? onDisk;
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

  /// When a counted top-up set awaitingUse in this process (null: read from the file).
  DateTime? _awaitSince;

  /// No new top-up before this, after one that could not be made.
  DateTime? _notBefore;

  /// Whether this process does the paying for the wallet.
  bool get isPayer => _owner;
  bool _owner;

  bool get canForget {
    final at = _plan.pendingAt;
    return _owner && _plan.pending != null && at != null && _now().millisecondsSinceEpoch - at >= kQrVpnForgetAfter.inMilliseconds;
  }

  /// Takes the billing when no other window holds it; the plan then is the one on disk.
  Future<bool> _ensureOwner() async {
    if (_owner) return true;
    final claim = _claim;
    if (claim == null) return false;
    final QrVpnPlan? got;
    try {
      got = await claim();
    } catch (_) {
      _tell(kQrVpnCannotSave);
      rethrow;
    }
    if (got == null) return false;
    if (_note == kQrVpnCannotSave) _note = null;
    await _saves;
    _plan = got;
    _owner = true;
    notifyListeners();
    return true;
  }

  int _tabs = 0;

  /// A tab showing this biller opened.
  void attach() => _tabs++;

  /// A tab showing this biller closed: the last one to close lets the billing go.
  void detach() {
    if (_tabs > 0) _tabs--;
    if (_tabs == 0) unawaited(letGo());
  }

  /// The tab closed: once no round and no save is running, the billing is let go, so another
  /// window on this wallet pays and hands in a kept receipt from then on, instead of being
  /// told forever that this one does. The next round here claims it again if it is free.
  Future<void> letGo() async {
    while (_inRound || _paying) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    await _saves;
    final free = release;
    if (_tabs > 0 || !_owner || _claim == null || free == null) return; // a tab opened meanwhile
    _owner = false;
    free();
    notifyListeners();
  }

  /// Applies [change] to the plan as it is when its turn comes, saves it, and only then keeps it.
  Future<void> _update(QrVpnPlan Function(QrVpnPlan now) change) {
    final run = _saves.then((_) async {
      // A window that does not pay changes nothing; it is told so, never a silent "saved".
      if (!_owner) throw StateError('privacy_vpn_not_payer');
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

  /// A choice of the user (agree, stop, a cap) that could not be saved is said, never lost
  /// silently: the plan stays as it was, and the note asks to try again.
  /// True when the change was saved.
  Future<bool> _choose(void Function() first, QrVpnPlan Function(QrVpnPlan now) change) async {
    try {
      if (!await _ensureOwner()) return false;
      first();
      await _update(change);
      return true;
    } catch (_) {
      _tell(kQrVpnChoiceNotSaved);
      return false;
    }
  }

  Future<bool> consent(QrVpnBill bill) => _choose(() {
        _tell(null);
        _awaitSince = null;
      }, (p) => p.copy(consentedRate: bill.rate, payee: qrVpnPayee(bill.payCode), awaitingUse: false));

  Future<bool> stop() => _choose(() {
        _tell(null);
        _awaitSince = null;
      }, (p) => p.copy(clearConsent: true, awaitingUse: false));

  /// True when the new cap was saved.
  Future<bool> setCap(BigInt cap) async {
    if (cap > kQrVpnMaxCap) return false;
    return _choose(() => _tell(null), (p) => p.copy(cap: cap));
  }

  /// Forgets a receipt the node has not counted for an hour; it goes to the history. What it
  /// paid stays counted.
  Future<bool> forgetPending() async {
    if (!canForget) return false;
    return _choose(() => _tell(null), (p) => p.discarding('forgotten', _now().millisecondsSinceEpoch));
  }

  Future<void> _answered(Map<String, Object?>? ans) async {
    final state = ans?['state'];
    if (state == 'ok') {
      await _update((p) => p.copy(clearPending: true, awaitingUse: true));
      _awaitSince = _now();
      _tell(null);
    } else if (state == 'rejected') {
      // A refusal is not tried again: auto-pay stays off until the user agrees again, and the
      // opening is kept in the history.
      final why = ans?['reason'];
      await _update((p) => p.discarding('rejected ${why is String && RegExp(r'^[a-z]{1,16}$').hasMatch(why) ? why : '?'}', _now().millisecondsSinceEpoch).copy(clearConsent: true));
      _tell(qrVpnRejectedLine(why));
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
      if (!_paying && _note == kQrVpnPaying) _tell(null);
    }
  }

  void _show(QrVpnStep s) {
    _step = s;
    notifyListeners();
  }

  Future<void> _round(
    QrVpnBill? bill,
    Future<bool> Function(String secret, BigInt? consentedRate) credit,
    Future<Map<String, Object?>?> Function(Map<String, Object?> receipt) receipt,
  ) async {
    if (bill == null) return _show(const QrVpnIdle());
    if (!await _ensureOwner()) {
      // Another window pays: its figures, as on disk, not this window's stale copy.
      final seen = await onDisk?.call();
      if (seen != null) _plan = seen;
      return _show(const QrVpnOtherPayer());
    }
    final now = _now();
    await _update((p) => qrVpnClamped(qrVpnRolled(p, now), now));
    if (bill.creditId != _plan.creditId) {
      // The app holds no credit, or another one (it restarted, or another wallet is paired
      // with it): it is handed this wallet's, and nothing more happens until a status proves
      // the node answered for it. Not before the user agreed or something was paid for: until
      // then the node is shown no credit, so it links no sessions.
      if (_plan.consentedRate != null || _plan.lastTopUp != null || _plan.pending != null) {
        final took = await credit(_plan.secret, _plan.consentedRate);
        if (!took) _tell(kQrVpnCreditRefused);
      }
      return _show(qrVpnNextStep(plan: _plan, bill: bill, spendable: spendable(), levy: levy, now: _now()));
    }
    if (_note == kQrVpnCreditRefused) _tell(null);
    if (_plan.awaitingUse && bill.isOf(_plan.creditId)) {
      // The node's word on this credit after the counted top-up: its balance as it is now,
      // whatever it is (it may be used up already). A status could still predate the answer
      // that set the flag within this process, so that one waits a receipt interval.
      final since = _awaitSince;
      final fresh = bill.state == 'ok' && bill.bytesLeft > BigInt.zero;
      if (fresh || since == null || !_now().isBefore(since.add(kQrVpnReceiptEvery))) {
        await _update((p) => p.copy(awaitingUse: false));
        _awaitSince = null;
      }
    }
    final pending = _plan.pending;
    final last = _lastReceipt;
    final t = _now();
    // A clock set back sends again at once rather than waiting for it to catch up.
    if (pending != null && (last == null || t.isBefore(last) || t.difference(last) >= kQrVpnReceiptEvery)) {
      _lastReceipt = t;
      await _answered(await receipt(pending));
    }
    var step = qrVpnNextStep(plan: _plan, bill: bill, spendable: spendable(), levy: levy, now: _now());
    final wait = _notBefore;
    if (step is QrVpnPay && wait != null && _now().isBefore(wait)) step = const QrVpnSoon();
    _show(step);
    if (step is QrVpnPay) await _topUp(step, bill, receipt);
  }

  Future<void> _topUp(QrVpnPay step, QrVpnBill bill, Future<Map<String, Object?>?> Function(Map<String, Object?> receipt) receipt) async {
    _paying = true;
    _tell(kQrVpnPaying);
    var kept = false;
    try {
      await pay(step.payCode, step.amount, (o) async {
        await _update((p) {
          // Checked again on the plan as it is now, in the month it is now: the user may have
          // stopped auto-pay or lowered the cap while the payment was proved, and the month
          // may have turned.
          final now = _now();
          final r = qrVpnRolled(p, now);
          final again = qrVpnNextStep(plan: r, bill: bill, spendable: o.value + levy, levy: levy, now: now);
          if (again is! QrVpnPay || again.amount != step.amount || again.payCode != step.payCode || o.value != step.amount) {
            throw const _QrVpnNotNow();
          }
          final at = now.millisecondsSinceEpoch;
          return r.copy(
            spent: r.spent + step.amount,
            pending: {'creditId': r.creditId, 'value': o.value.toInt(), 'rho': o.rho, 'r': o.r}, // within 64 bits: kQrVpnMaxCap
            pendingAt: at,
            lastTopUp: at,
          );
        });
        kept = true;
      });
    } catch (e) {
      _paying = false;
      try {
        if (!kept) {
          _notBefore = _now().add(kQrVpnRetryAfter);
          _tell(e is _QrVpnNotNow ? kQrVpnStopped : kQrVpnNothingPaid);
        } else if (e is QrError && e.reason == 'qr_send_no_node') {
          // There was no node to hand it to: nothing left the wallet, so the spend is taken back.
          _notBefore = _now().add(kQrVpnRetryAfter);
          _tell(kQrVpnNothingPaid);
          await _update((p) => p.copy(clearPending: true, spent: p.spent >= step.amount ? p.spent - step.amount : BigInt.zero));
        } else if (e is QrError && e.reason.startsWith('qr_send_refused')) {
          // Only the node says it was refused. In case it went through anyway, it stays counted
          // against the cap, and its opening goes to the history rather than away.
          _notBefore = _now().add(kQrVpnRetryAfter);
          _tell(kQrVpnRefusedKept);
          await _update((p) => p.discarding('refused', _now().millisecondsSinceEpoch));
        } else {
          _tell(kQrVpnMaybePaid);
        }
      } catch (_) {
        // The take-back could not be saved: the payment stays kept, and is asked about again.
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
