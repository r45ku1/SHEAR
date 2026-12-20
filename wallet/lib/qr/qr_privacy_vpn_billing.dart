// The Privacy VPN vortice's pay-per-use billing (C-1241; ShearPrivacyVPN docs/BILLING.md).
//
// The Finland node advertises its rate (rho per GiB) and its pay code. This vortice, once the
// user has agreed to that rate and set a monthly cap, buys traffic in 10 GiB top-ups from
// Spendable when the credit runs low, and hands the payment's opening (value, rho, r of the
// payee's note) to the Shear Privacy VPN app, which passes it to the node over the tunnel. The
// node checks it on chain and credits a bearer credit whose secret only this wallet (and the
// app, in memory) holds. The app never spends; only this vortice does, and only:
//   - after the user agreed to the rate shown; a higher rate stops auto-pay until they agree
//     again (a lower one needs no new consent);
//   - while this calendar month's payments plus the next one stay within the cap;
//   - when Spendable covers the payment and the levy;
//   - once the last payment's receipt was counted, so nothing is ever paid twice.
// Nothing here dials anything: the loopback calls are qr_privacy_vpn.dart's.
import 'dart:math';

import 'package:crypto/crypto.dart' as c;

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
  QrVpnPlan({required this.secret, required this.cap, required this.month, required this.spent, this.consentedRate, this.pending});

  /// The bearer credit's secret, 32 bytes hex. The node only ever sees its SHA-384.
  final String secret;

  /// The rate the user agreed to; null: no consent, nothing is paid.
  final BigInt? consentedRate;
  final BigInt cap;

  /// The calendar month (local time) [spent] counts.
  final String month;
  final BigInt spent;

  /// The receipt of the last payment until the node counted it (or refused it).
  final Map<String, Object?>? pending;

  static QrVpnPlan fresh(Random rng, DateTime now) => QrVpnPlan(
        secret: List.generate(32, (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0')).join(),
        cap: kQrVpnDefaultCap,
        month: qrVpnMonth(now),
        spent: BigInt.zero,
      );

  String get creditId =>
      c.sha384.convert([for (var i = 0; i < 32; i++) int.parse(secret.substring(2 * i, 2 * i + 2), radix: 16)]).toString();

  QrVpnPlan copy({BigInt? consentedRate, bool clearConsent = false, BigInt? cap, String? month, BigInt? spent, Map<String, Object?>? pending, bool clearPending = false}) =>
      QrVpnPlan(
        secret: secret,
        consentedRate: clearConsent ? null : (consentedRate ?? this.consentedRate),
        cap: cap ?? this.cap,
        month: month ?? this.month,
        spent: spent ?? this.spent,
        pending: clearPending ? null : (pending ?? this.pending),
      );

  Map<String, Object?> toJson() => {
        'secret': secret,
        if (consentedRate != null) 'consentedRate': consentedRate.toString(),
        'cap': cap.toString(),
        'month': month,
        'spent': spent.toString(),
        if (pending != null) 'pending': pending,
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

    final s = m['secret'];
    // A plan whose credit is damaged is a fresh plan: its consent and counts go with it.
    if (s is! String || !_hex64.hasMatch(s)) return base;
    final rate = num(m['consentedRate']);
    final month = m['month'];
    final p = m['pending'];
    return QrVpnPlan(
      secret: s,
      consentedRate: rate != null && rate > BigInt.zero ? rate : null,
      cap: num(m['cap']) ?? base.cap,
      month: month is String && RegExp(r'^\d{4}-\d{2}$').hasMatch(month) ? month : base.month,
      spent: num(m['spent']) ?? BigInt.zero,
      pending: p is Map ? Map<String, Object?>.from(p) : null,
    );
  }
}

/// The plan for the month of [now]: a new month starts its count again.
QrVpnPlan qrVpnRolled(QrVpnPlan p, DateTime now) {
  final m = qrVpnMonth(now);
  return m == p.month ? p : p.copy(month: m, spent: BigInt.zero);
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

class QrVpnWaitReceipt extends QrVpnStep {
  const QrVpnWaitReceipt();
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
  if (agreed == null) return const QrVpnNeedConsent();
  if (bill.rate > agreed) return QrVpnReconsent(bill.rate);
  if (p.pending != null) return const QrVpnWaitReceipt();
  final low = bill.state == 'none' || bill.state == 'empty' || bill.bytesLeft < kQrVpnLowBytes;
  if (!low) return const QrVpnIdle();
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
