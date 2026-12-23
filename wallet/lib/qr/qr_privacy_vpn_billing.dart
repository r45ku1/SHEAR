// The Privacy VPN vortice's pay-per-use billing (ShearPrivacyVPN docs/BILLING.md).
//
// The ShearVPN node advertises its rate (rho per GiB) and its pay code. This vortice, once the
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
//     at least ten minutes after the last top-up, so nothing is ever paid twice; a top-up that
//     has left the wallet is waited for until the chain settles it;
//   - in the one process that holds the wallet file's Privacy VPN lock (a second window on
//     the same wallet pays nothing and changes nothing).
// One QrVpnBiller per wallet does all of it, one round at a time. The credit goes to the app
// only once the user agreed, or once it holds something paid for: until then the node sees no
// credit at all, so it can link nothing.
// The rounds are run by one QrVpnDriver for as long as the wallet is open, whatever tab is
// showing; the tab only shows what it holds. Nothing here dials anything: the loopback calls are
// qr_privacy_vpn.dart's.
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart' as c;
import 'package:flutter/foundation.dart';

import 'qr_hold.dart' show qrHandInRefused;
import 'qr_keys.dart' show qrNoteCommit, qrSheAsset;
import 'qr_opening_coins.dart' show QrOpeningFate;
import 'qr_privacy_vpn.dart' show QrPrivacyVpnLink, QrVpnStatus;
import 'qr_spend.dart' show QrBuiltSpend;
import 'qr_suite.dart' show QrError;
import 'qr_wallet_ledger.dart' show qrAnchorMinDepth;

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
const String kQrVpnWaitReceipt = 'The last top-up is on its way: the ShearVPN node counts it once it has enough confirmations.';
// What a phone does to an open wallet, said beside the words of the agreement.
const String kQrVpnOnAPhone =
    'On a phone, Android can pause the wallet while it is in the background; it carries on when you come back.';
const String kQrVpnPaying = 'Topping up 10 GiB from Spendable…';
const String kQrVpnNeedConsent = 'Auto-pay is off. Nothing is paid until you agree to the rate, the payee and the cap.';
const String kQrVpnNewPayee = 'The ShearVPN node asks to be paid at a new pay code. Auto-pay waits until you agree to it.';
const String kQrVpnWaitUse = 'The last top-up was counted. Auto-pay waits until the app shows that credit in use.';
const String kQrVpnWaitNode = 'Waiting for the ShearVPN node to confirm this wallet\'s credit.';
const String kQrVpnSoonLine = 'Top-ups are at least ten minutes apart. Auto-pay waits a little.';
const String kQrVpnOtherPayer = 'Another window on this wallet does the paying. Changes to auto-pay are made there.';
const String kQrVpnCreditRefused = 'The app did not take this wallet\'s credit. Auto-pay waits and tries again.';
const String kQrVpnNothingPaid = 'The top-up could not be made. Nothing was paid; auto-pay tries again in a few minutes.';
const String kQrVpnRefusedHeld =
    'A node refused the top-up, but it has left this wallet and may still land. Auto-pay buys nothing more until a block has it, or none can take it any more.';
const String kQrVpnEarlierOpen =
    'An earlier top-up may still land. Auto-pay buys nothing more until a block has it, or none can take it any more.';
const String kQrVpnNoRecord =
    'The wallet can not read its own record of an earlier transaction, which may have been a top-up. Auto-pay buys nothing until that is settled.';
const String kQrVpnEarlierPast = 'An earlier top-up can land no more. Auto-pay goes on after some more blocks.';
const String kQrVpnEarlierForgotten = 'The coins of an earlier top-up that you forgot are spent in a block. Auto-pay goes on after some more blocks.';
const String kQrVpnEarlierDeclined =
    'The ShearVPN node does not count an earlier top-up. Auto-pay goes on once the wallet has caught up with the chain.';
const String kQrVpnEarlierUnread =
    'The wallet is catching up with the chain and does not know yet whether an earlier top-up landed. Auto-pay waits.';
const String kQrVpnEarlierElsewhere =
    'An earlier top-up went to another pay code, so this ShearVPN node is not asked about it. Auto-pay buys nothing more meanwhile. '
    'Pair with the app of the node it was paid to, and that node is asked to count it.';
const String kQrVpnEarlierUnmatched =
    'The coins of an earlier top-up are spent in a block, but the wallet cannot tell that it was paid to this ShearVPN node, so the node is not asked about it. '
    'Auto-pay buys nothing more meanwhile.';
const String kQrVpnEarlierSpent =
    'The coins of an earlier top-up are spent in a block, but the ShearVPN node has not counted that top-up yet. Auto-pay buys nothing more until it does.';
const String kQrVpnEarlierUnknown =
    'The wallet cannot tell from the chain whether an earlier top-up landed. Auto-pay buys nothing more meanwhile.';
const String kQrVpnWaitOther =
    'The last top-up was for another pay code, so this ShearVPN node is not asked about it. Auto-pay buys nothing more meanwhile. '
    'Pair with the app of the node it was for, and that node is asked to count it; or forget it here, from an hour after it was made.';
const String kQrVpnForgetLine =
    'The ShearVPN node has not counted the last top-up for an hour. If it never left this wallet, you can forget it here; '
    'if it did, forgetting it loses that credit.';
const String kQrVpnForgetOther =
    'The last top-up, for another pay code, is not counted after an hour. If it never left this wallet, you can forget it here; '
    'if it did, forgetting it loses that credit.';
const String kQrVpnAnywayWarning =
    'An earlier top-up may still be counted; topping up now may pay twice. If you go on, auto-pay buys again when credit runs low, '
    'and the wallet no longer asks the ShearVPN node to count the earlier one.';
const String kQrVpnCannotSave = 'The wallet could not save its Privacy VPN plan. Auto-pay waits and tries again.';
const String kQrVpnMaybePaid =
    'The top-up may have gone through. The wallet keeps asking the ShearVPN node to count it, and buys nothing more until it answers.';
const String kQrVpnStopped =
    'Auto-pay, the pairing, the cap or the month changed while the top-up was being made, so it was not sent. Nothing was paid.';
final Duration kQrVpnTopUpGap = const Duration(minutes: 10);
final Duration kQrVpnReceiptEvery = const Duration(seconds: 30);
final Duration kQrVpnForgetAfter = const Duration(hours: 1);
// After a top-up that could not be made, the next try waits this long (no proof every poll).
final Duration kQrVpnRetryAfter = const Duration(minutes: 2);

String _rejectedWhy(Object? reason) => switch (reason) {
      'small' => 'it was below the node\'s rate',
      'old' => 'it was in a block too old for the node to check',
      'malformed' => 'the node could not read it',
      _ => 'for a reason this wallet does not know',
    };

/// How every [qrVpnRejectedLine] begins.
const String kQrVpnRejectedStart = 'The ShearVPN node refused ';

/// Why the node refused a top-up, in this wallet's own words: the node never chooses the text.
/// `earlier`: it is not the last one, but one an older wallet kept.
String qrVpnRejectedLine(Object? reason, {bool earlier = false}) =>
    '$kQrVpnRejectedStart${earlier ? 'an earlier' : 'the last'} top-up: ${_rejectedWhy(reason)}. Auto-pay is off until you agree again. '
    'The payment is kept in this wallet\'s Privacy VPN history.';

/// The payee a consent is for: SHA-256 of the pay code as the node shows it, trimmed and lower case.
String qrVpnPayee(String payCode) => c.sha256.convert(utf8.encode(payCode.trim().toLowerCase())).toString();

/// The pairing a top-up is made for, as the plan keeps it: SHA-256 of the pairing code.
String qrVpnPairing(String code) => c.sha256.convert(utf8.encode(code)).toString();

/// Whether the top-up `tx`, which no node was given yet, may still go: it is the one the plan waits for, the
/// user still agrees to auto-pay, and the vortice (`added`) is still paired (`code`) with the app it was made
/// for. Asked when the wallet was closed before it was handed in (QrWalletController.payable).
bool qrVpnStillPays({required QrVpnPlan plan, required bool added, required String code, required String tx}) =>
    added && code.isNotEmpty && plan.consentedRate != null && plan.pendingTx == tx && (plan.pendingFor ?? qrVpnPairing(code)) == qrVpnPairing(code);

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
  const QrVpnOpening({required this.value, required this.rho, required this.r, this.tx});
  final BigInt value;
  final String rho; // 48 bytes, hex
  final String r; // 32 bytes, hex

  /// The digest that names the payment's transaction on the chain (48 bytes, hex). For this
  /// wallet's own count of its confirmations; it is never part of what the exit is told.
  final String? tx;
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
  return QrVpnOpening(value: value, rho: rho, r: r, tx: _hexOf(made.digest));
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
    this.pendingTx,
    this.pendingFor,
    this.pendingPayee,
    this.counted,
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

  /// The transaction [pending] is about (its digest, hex); null when an older wallet kept it.
  final String? pendingTx;

  /// The pairing it was made for ([qrVpnPairing]); null when an older wallet kept it.
  final String? pendingFor;

  /// Whom it was paid to ([qrVpnPayee]): its receipt goes to no other exit. Null when a wallet file does not say.
  final String? pendingPayee;

  /// What the last top-up paid, once the node said it counted it, until the next one is made.
  final BigInt? counted;

  /// When the last top-up was made (ms since the epoch).
  final int? lastTopUp;

  /// A top-up was counted and the app has not yet shown that credit in use.
  final bool awaitingUse;

  /// Receipts of payments the node refused, no block took or the user forgot, newest last (at most
  /// [kQrVpnHistoryMax]): {receipt, why, at}. Kept so a paid opening is never lost unseen. One no block
  /// took ('lapsed') has its transaction and its time beside it: another branch may hold it after all.
  /// One refused or forgotten with no transaction beside it is one an older wallet set aside, and one 'waiting'
  /// is the receipt an older wallet still waited for: see [unsettled].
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
    String? pendingTx,
    String? pendingFor,
    String? pendingPayee,
    BigInt? counted,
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
        // A new receipt never keeps the last one's transaction or its count.
        pendingTx: clearPending ? null : (pending != null ? pendingTx : this.pendingTx),
        pendingFor: clearPending ? null : (pending != null ? pendingFor : this.pendingFor),
        pendingPayee: clearPending ? null : (pending != null ? pendingPayee : this.pendingPayee),
        counted: pending != null ? null : (counted ?? this.counted),
        lastTopUp: lastTopUp ?? this.lastTopUp,
        awaitingUse: awaitingUse ?? this.awaitingUse,
        history: history ?? this.history,
      );

  /// The pending receipt moved to the history with [why], and cleared.
  QrVpnPlan discarding(String why, int at) {
    final p = pending;
    if (p == null) return this;
    return copy(
      clearPending: true,
      history: _newest([
        ...history,
        {'receipt': p, 'why': why, 'at': at, if (pendingTx != null) 'tx': pendingTx},
      ]),
    );
  }

  // A top-up an older wallet kept: its history entry has the opening and not the transaction. It is settled before
  // auto-pay buys again.
  static bool _unsettled(Map<String, Object?> e) => const {'refused', 'forgotten', 'waiting'}.contains(e['why']) && e['tx'] == null && e['settled'] != 1;

  /// Whether one of them is not settled, as far as is known: auto-pay waits.
  bool get unsettled => history.any(_unsettled);

  /// Whether an exit may still be told of one of them ([offers]).
  bool get mayOffer => history.any(_open);
  static bool _open(Map<String, Object?> e) => _unsettled(e) && e['why'] != 'forgotten' && e['told'] == null;

  static Object? _of(Map<String, Object?> e, String k) => switch (e['receipt']) { final Map r => r[k], _ => null };

  // Does a block have that very payment, to a pay code the wallet was paired with? Then no other that spends the
  // same coins (its note has the same rho) has landed.
  static bool _matched(Map<String, Object?> e) => switch (e['seen']) { final Map x => x['fate'] == QrOpeningFate.landed.name && x['to'] is String, _ => false };

  /// What is known of those auto-pay waits for, for the exit `to` ([qrVpnPayee]), as the wallet read it last at
  /// the tip: of the one that keeps auto-pay waiting longest. Null when there is none.
  QrVpnEarlier? earlierFor(String to) {
    final all = history.where(_unsettled).toList();
    QrVpnEarlier? first;
    for (final e in all) {
      if (!_matched(e) && all.any((x) => _matched(x) && _of(x, 'rho') == _of(e, 'rho'))) continue;
      final what = _whatOf(e, to);
      if (first == null || what.index < first.index) first = what;
    }
    return first;
  }

  static QrVpnEarlier _whatOf(Map<String, Object?> e, String to) {
    final seen = e['seen'];
    if (seen is! Map) return QrVpnEarlier.unread;
    final past = seen['past'] == true, paidTo = seen['to'];
    return switch (seen['fate']) {
      'landed' when e['why'] == 'forgotten' => QrVpnEarlier.forgotten,
      'landed' when e['told'] != null => QrVpnEarlier.declined,
      'landed' => paidTo == to ? QrVpnEarlier.spent : (paidTo == null ? QrVpnEarlier.unmatched : QrVpnEarlier.elsewhere),
      'other' => QrVpnEarlier.past,
      'unspent' => past ? QrVpnEarlier.past : QrVpnEarlier.open,
      _ => QrVpnEarlier.unknown,
    };
  }

  /// Each of them under a hold ([QrVpnHolds]), from the first time the wallet is at the tip with it, with what the
  /// blocks say of it beside it ('seen'), and settled by the wallet's own blocks alone. One the user forgot: once
  /// that hold is over. Any other: once it is over, `more` blocks ago, and no block read has it; or, once the exit
  /// has told its last word on it ([telling]), when a block has it. The exit's word that it sees none settles
  /// nothing: it may not have read that far. `more` is never less than the confirmations the wallet itself waits
  /// for ([qrAnchorMinDepth]). With one that a block has as it was paid ([_matched]) those of the same coins are
  /// settled too, and not before it is: another branch may still have one of them instead.
  QrVpnPlan holding(QrVpnHeld h, int more, String payCode) {
    if (!unsettled) return this;
    final read = [for (final e in history) _unsettled(e) ? _read(e, h, more, payCode) : e];
    final over = {for (final e in read) if (!_unsettled(e) && _matched(e)) _of(e, 'rho')};
    final next = [for (final e in read) _unsettled(e) && over.contains(_of(e, 'rho')) ? {...e, 'settled': 1} : e];
    return next.indexed.every((x) => identical(x.$2, history[x.$1])) ? this : copy(history: next);
  }

  static Map<String, Object?> _read(Map<String, Object?> e, QrVpnHeld h, int more, String payCode) {
    final r = e['receipt'], told = e['told'], was = e['seen'], to = qrVpnPayee(payCode);
    final fresh = h.over(e['hold'], 0) == null, hold = fresh ? h.now : e['hold'];
    final past = !fresh && h.over(hold, 0) == true, fate = h.fate(r), landed = fate == QrOpeningFate.landed;
    // The wallet's tip when it first saw that the hold is over. The wallet has the trees of its newest anchors
    // only, so the last block of an old hold is read too late once the anchor that ended it is one of them no more.
    final after = max(qrAnchorMinDepth, more), tip = h.now['at'], since = was is Map ? was['since'] : null, at = hold is Map ? hold['at'] : null;
    final from = !past || tip is! int ? null : (since is int && since <= tip && at is int && since > at ? since : tip);
    // Whom a block says it was paid to: known only of a pay code the wallet was paired with.
    final before = landed && was is Map && was['fate'] == 'landed' ? was['to'] : null;
    final paidTo = landed && h.paid(r, payCode) ? to : (before == to ? null : before);
    final settled = !fresh &&
        (e['why'] == 'forgotten'
            ? past
            : switch (fate) {
                null => false,
                QrOpeningFate.landed => told != null,
                _ => h.over(hold, after) == true || (from != null && (tip as int) - from >= after),
              });
    final seen = {'fate': fate?.name, 'past': past, if (from != null) 'since': from, if (paidTo != null) 'to': paidTo};
    if (!fresh && !settled && jsonEncode(was) == jsonEncode(seen)) return e;
    return {...e, 'hold': hold, 'seen': seen, if (settled) 'settled': 1, if (settled && landed && told != null) 'why': 'rejected $told'};
  }

  /// Those whose receipt goes to the exit asked: the ones that `paid` says a block has, paid to it. It counts them.
  /// They count in [spent] all along. One no block has, one paid to another, one the wallet can not tell of and
  /// one the user forgot are told to nobody.
  List<Map<String, Object?>> offers(bool Function(Object? receipt) paid) => [
        for (final e in history)
          if (_open(e) && _of(e, 'value') is int && _of(e, 'rho') is String && _of(e, 'r') is String && paid(e['receipt'])) e,
      ];

  // The place of `e`, or of what the plan has made of it since.
  int _placeOf(Map<String, Object?> e) => history.indexWhere((x) => _of(x, 'rho') == _of(e, 'rho') && _of(x, 'r') == _of(e, 'r') && x['tx'] == null);

  /// The exit will not count `e` ([why]): it is asked no more, and [holding] settles it.
  QrVpnPlan telling(Map<String, Object?> e, String why) {
    final i = _placeOf(e);
    if (i < 0 || !_unsettled(history[i])) return this;
    return copy(history: [...history.take(i), ...history.skip(i + 1), {...history[i], 'told': why}]);
  }

  /// The user has read [kQrVpnAnywayWarning] and lets auto-pay go on: none of them is waited for any more.
  QrVpnPlan freeing() => copy(history: [for (final e in history) _unsettled(e) ? {...e, 'settled': 1} : e]);

  /// The exit counted the pending payment, or `e` of the [offers]. One that spends the same coins (its note has the
  /// same rho) can land no more.
  QrVpnPlan counting([Map<String, Object?>? e]) {
    final receipt = e == null ? pending : e['receipt']! as Map, value = receipt?['value'], rho = receipt?['rho'];
    final gone = e == null ? -1 : _placeOf(e);
    return copy(
      clearPending: e == null,
      awaitingUse: true,
      counted: value is int ? BigInt.from(value) : null,
      history: [
        for (final (i, x) in history.indexed)
          if (i != gone) _unsettled(x) && rho != null && _of(x, 'rho') == rho ? {...x, 'settled': 1} : x,
      ],
    );
  }

  // What [receipt], paid at `paidAt`, counts in [month]: nothing when it was paid in another one.
  BigInt _countedHere(Map<Object?, Object?> receipt, int? paidAt, DateTime now) {
    final value = receipt['value'];
    if (value is! int || paidAt == null) return BigInt.zero;
    return qrVpnMonth(DateTime.fromMillisecondsSinceEpoch(paidAt, isUtc: now.isUtc)) == month ? BigInt.from(value) : BigInt.zero;
  }

  /// The pending payment is one no block can take any more: its receipt is waited for no longer and it counts
  /// toward no cap. [lastTopUp] stands.
  QrVpnPlan lapsing(DateTime now) {
    final p = pending;
    if (p == null) return this;
    final left = spent - _countedHere(p, pendingAt, now);
    return copy(
      clearPending: true,
      spent: left.isNegative ? BigInt.zero : left,
      history: _newest([
        ...history,
        {'receipt': p, 'why': 'lapsed', 'at': now.millisecondsSinceEpoch, 'tx': pendingTx, 'paidAt': pendingAt, if (pendingPayee != null) 'payee': pendingPayee},
      ]),
    );
  }

  /// A lapsed payment that `landed` says a block holds after all (another branch): it is pending again,
  /// and counted as before. One at a time.
  QrVpnPlan returning(bool Function(String tx) landed, DateTime now) {
    if (pending != null) return this;
    for (final e in history) {
      final tx = e['tx'], r = e['receipt'], paidAt = e['paidAt'];
      if (e['why'] != 'lapsed' || tx is! String || r is! Map || !landed(tx)) continue;
      final at = paidAt is int ? paidAt : now.millisecondsSinceEpoch;
      return copy(
        pending: Map<String, Object?>.from(r),
        pendingAt: at,
        pendingTx: tx,
        pendingPayee: switch (e['payee']) { final String v => v, _ => null },
        spent: spent + _countedHere(r, at, now),
        history: [for (final x in history) if (!identical(x, e)) x],
      );
    }
    return this;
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
        if (pendingTx != null) 'pendingTx': pendingTx,
        if (pendingFor != null) 'pendingFor': pendingFor,
        if (pendingPayee != null) 'pendingPayee': pendingPayee,
        if (counted != null) 'counted': counted.toString(),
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
    final to = m['pendingPayee'];
    final tx = m['pendingTx'], paidFor = m['pendingFor'];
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
    final paidTx = tx is String && _hex96.hasMatch(tx) ? tx : null, paidTo = to is String && _hex64.hasMatch(to) ? to : null;
    // A receipt read back without its time counts from now: it can be forgotten an hour later.
    final paidAt = pending == null ? null : (ms(m['pendingAt']) ?? at.millisecondsSinceEpoch);
    // One an older wallet waited for has neither its transaction nor its payee beside it: it is one of [unsettled].
    final older = pending != null && paidTx == null && paidTo == null ? {'receipt': pending, 'why': 'waiting', 'at': paidAt} : null;
    if (older != null) pending = null;
    return QrVpnPlan(
      secret: secret,
      // A new credit is agreed to again: its consent does not carry over.
      consentedRate: secretOk && rate != null && rate > BigInt.zero ? rate : null,
      payee: secretOk && payee is String && _hex64.hasMatch(payee) ? payee : null,
      cap: cap,
      month: month is String && RegExp(r'^\d{4}-\d{2}$').hasMatch(month) ? month : qrVpnMonth(at),
      spent: num(m['spent']) ?? cap,
      pending: pending,
      pendingAt: pending == null ? null : paidAt,
      pendingTx: pending == null ? null : paidTx,
      pendingFor: pending != null && paidFor is String && _hex64.hasMatch(paidFor) ? paidFor : null,
      pendingPayee: pending == null ? null : paidTo,
      counted: pending == null ? num(m['counted']) : null,
      lastTopUp: ms(m['lastTopUp']),
      awaitingUse: m['awaitingUse'] == true,
      history: _newest([
        if (h is List)
          for (final e in h)
            if (e is Map) Map<String, Object?>.from(e),
        ?older,
      ]),
    );
  }
}

// The newest [kQrVpnHistoryMax]; one that is not settled is kept beside them.
List<Map<String, Object?>> _newest(List<Map<String, Object?>> h) {
  final old = h.length - kQrVpnHistoryMax;
  return old <= 0 ? h : [for (final (i, e) in h.indexed) if (i >= old || QrVpnPlan._unsettled(e)) e];
}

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

/// The last top-up was paid to another exit than the one of the bill: only that one can count it.
class QrVpnWaitOther extends QrVpnStep {
  const QrVpnWaitOther();
}

/// A top-up an older wallet kept is not settled ([QrVpnPlan.unsettled]).
class QrVpnWaitEarlier extends QrVpnStep {
  const QrVpnWaitEarlier(this.what);
  final QrVpnEarlier what;
}

/// What the wallet's own blocks say of it, the one that keeps auto-pay waiting longest first: a block has it, paid
/// to another exit than the one of the bill; its coins are spent as it would have spent them, and to whom is not
/// known; nothing is known of its coins; a block has it, paid to the exit of the bill, which has not counted it;
/// it was not read at the tip yet; it may still land; a block has it, and the exit will not count it; it can land
/// no more, and some more blocks are waited for; the same of one the user forgot, whose coins are spent.
enum QrVpnEarlier { elsewhere, unmatched, unknown, spent, unread, open, declined, past, forgotten }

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
  if (p.pending != null) return p.pendingPayee == p.payee ? const QrVpnWaitReceipt() : const QrVpnWaitOther();
  if (p.earlierFor(p.payee!) case final what?) return QrVpnWaitEarlier(what);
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

/// What the wallet's own chain says of a transaction: the tip it has read and the block that holds
/// the transaction (null: none does). Null altogether while the wallet is not at the tip.
typedef QrVpnChain = ({int tip, int? block})? Function(String tx);

/// What the wallet's own blocks say of a top-up the plan has no hold of: what one built `now` is held
/// under, whether a hold is `over`, with so many blocks more (null: it does not read), and by its receipt the
/// `fate` of its coins (null: not known) and whether a block has it, `paid` to a pay code.
typedef QrVpnHeld = ({Map<String, Object?> now, bool? Function(Object? hold, int more) over, QrOpeningFate? Function(Object? receipt) fate, bool Function(Object? receipt, String payCode) paid});

/// Null while the wallet is not at the tip.
typedef QrVpnHolds = QrVpnHeld? Function();

/// All the tab says of the payments: what auto-pay does next, its line ('' for none), where the last top-up stands,
/// the note of what last happened to money, how many the history holds, and the words beside "Top up anyway" (null:
/// it is not offered) and "Forget this top-up".
typedef QrVpnSays = ({QrVpnStep step, String pay, String? card, String? note, String? history, String? anyway, String forget});

/// The one place these come from. Pure: made anew from the plan, which has the last the wallet's blocks said of each
/// top-up, and the exit of `bill`. `payer`: this window does the paying. `notBefore`: when the next top-up may be
/// made, after one that could not.
QrVpnSays qrVpnSays({
  required QrVpnPlan plan,
  required QrVpnBill bill,
  required BigInt? spendable,
  required BigInt levy,
  required DateTime now,
  required QrVpnChain? chain,
  bool payer = true,
  String? note,
  DateTime? notBefore,
}) {
  var step = payer ? qrVpnNextStep(plan: plan, bill: bill, spendable: spendable, levy: levy, now: now) : const QrVpnOtherPayer();
  if (step is QrVpnPay && notBefore != null && now.isBefore(notBefore)) step = const QrVpnSoon();
  final to = qrVpnPayee(bill.payCode), other = plan.pending != null && plan.pendingPayee != to;
  final earlier = plan.pending == null && step is! QrVpnWaitEarlier ? plan.earlierFor(to) : null;
  final last = qrVpnTopUpLine(plan: plan, need: bill.minConf, chain: chain, payee: to);
  // Of an earlier one the first sentence, where the line of auto-pay is of something else.
  final card = earlier == null ? last : _earlierLine(earlier).split(' Auto-pay ').first;
  final pay = _stepLine(step);
  final said = note == null ||
      note.isEmpty ||
      note == pay ||
      (note == kQrVpnWaitReceipt && card != null) ||
      // Of the last top-up, while this exit is asked about it; or while it is waited for.
      ((other || plan.pending == null) && const {kQrVpnWaitReceipt, kQrVpnMaybePaid}.contains(note)) ||
      (plan.pending == null && note == kQrVpnRefusedHeld) ||
      (note.startsWith(kQrVpnRejectedStart) && last != null && earlier == null);
  return (
    step: step,
    pay: step is QrVpnWaitReceipt && card != null ? '' : pay,
    card: card,
    note: said ? null : note,
    history: qrVpnHistoryLine(plan),
    anyway: switch (step) {
      // These end by themselves, some blocks on.
      QrVpnWaitEarlier(what: QrVpnEarlier.past || QrVpnEarlier.forgotten || QrVpnEarlier.declined) => null,
      QrVpnWaitEarlier() => kQrVpnAnywayWarning,
      _ => null,
    },
    forget: other ? kQrVpnForgetOther : kQrVpnForgetLine,
  );
}

String _earlierLine(QrVpnEarlier what) => switch (what) {
      QrVpnEarlier.elsewhere => kQrVpnEarlierElsewhere,
      QrVpnEarlier.unmatched => kQrVpnEarlierUnmatched,
      QrVpnEarlier.unknown => kQrVpnEarlierUnknown,
      QrVpnEarlier.spent => kQrVpnEarlierSpent,
      QrVpnEarlier.declined => kQrVpnEarlierDeclined,
      QrVpnEarlier.unread => kQrVpnEarlierUnread,
      QrVpnEarlier.open => kQrVpnEarlierOpen,
      QrVpnEarlier.past => kQrVpnEarlierPast,
      QrVpnEarlier.forgotten => kQrVpnEarlierForgotten,
    };

String _stepLine(QrVpnStep s) => switch (s) {
      QrVpnNeedConsent() => kQrVpnNeedConsent,
      QrVpnReconsent(:final rate) => 'The rate rose to ${qrVpnRateLine(rate)}. Auto-pay waits until you agree to it.',
      QrVpnNewPayee() => kQrVpnNewPayee,
      QrVpnWaitNode() => kQrVpnWaitNode,
      QrVpnSoon() => kQrVpnSoonLine,
      QrVpnOtherPayer() => kQrVpnOtherPayer,
      QrVpnWaitReceipt() => kQrVpnWaitReceipt,
      QrVpnWaitOther() => kQrVpnWaitOther,
      QrVpnWaitEarlier(:final what) => _earlierLine(what),
      QrVpnWaitUse() => kQrVpnWaitUse,
      QrVpnCapReached() => kQrVpnCapReached,
      QrVpnShort() => kQrVpnShort,
      QrVpnSpendableUnknown() => kQrVpnSpendableUnknown,
      QrVpnIdle() || QrVpnPay() => '',
    };

/// What is said with no app paired, where there is no bill: a receipt an exit is still to be told. Null for none.
String? qrVpnUnpairedLine(QrVpnPlan plan) {
  final e = plan.pending != null ? null : plan.history.where((e) => QrVpnPlan._open(e) && QrVpnPlan._matched(e)).firstOrNull;
  final value = switch (e) { null => plan.pending?['value'], final e => QrVpnPlan._of(e, 'value') };
  if (value is! int) return null;
  return '${e == null ? 'The last' : 'An earlier'} top-up, ${qrVpnShe(BigInt.from(value))}, is not counted yet. '
      'Its receipt is kept in this wallet and goes to the ShearVPN node it was paid to once you pair with that app again.';
}

/// Where the last top-up stands, in one line; null when there is nothing to say. Made anew at each call from the
/// plan and the wallet's chain, so a reorg takes a count back and a restart changes nothing. [need] is the
/// number of confirmations the exit's bill asks for, and [payee] that exit ([qrVpnPayee]): one paid to another is
/// not counted there. "counted" is only ever the exit's own answer.
String? qrVpnTopUpLine({required QrVpnPlan plan, required int need, required QrVpnChain? chain, required String payee}) {
  String head(BigInt rho) => 'Top-up ${qrVpnShe(rho)}';
  final pending = plan.pending;
  if (pending != null) {
    final value = pending['value'];
    final tx = plan.pendingTx;
    if (value is! int || tx == null) return null;
    final top = head(BigInt.from(value));
    final at = chain?.call(tx);
    if (at == null) return '$top: the wallet is catching up';
    final block = at.block;
    if (block == null) return '$top: waiting for a block';
    if (plan.pendingPayee != payee) return '$top: in a block, paid to another pay code';
    // The payment's own block is the first, as the exit counts (its spv_node/billing.py:
    // confirming while tip - height + 1 < minConf).
    final count = at.tip - block + 1;
    if (count >= need) return '$top: confirmed, waiting for the VPN to count it';
    return '$top: $count of $need confirmations';
  }
  final counted = plan.counted;
  // How much it added is the exit's to say, at its rate of then, and its answer does not name it.
  if (counted != null) return '${head(counted)}: counted';
  if (plan.history.isEmpty) return null;
  final last = plan.history.last;
  final why = last['why'];
  final receipt = last['receipt'];
  final value = receipt is Map ? receipt['value'] : null;
  if (why == 'lapsed' && value is int) {
    return '${head(BigInt.from(value))}: not sent, and no block can take it now. It does not count toward this month\'s cap.';
  }
  if (plan.consentedRate != null || why is! String || !why.startsWith('rejected ') || value is! int) return null;
  return '${head(BigInt.from(value))}: not counted, ${_rejectedWhy(why.substring('rejected '.length))}. '
      'Agree again to turn auto-pay back on. The payment is kept in this wallet\'s Privacy VPN history.';
}

/// What the plan's history holds, in one line: how many, and which landed with no credit for it. Not one an older
/// wallet waited for while it is not settled: nobody refused it, and a block may have it. Null for none.
String? qrVpnHistoryLine(QrVpnPlan plan) {
  final n = plan.history.where((e) => e['why'] != 'waiting' || !QrVpnPlan._unsettled(e)).length;
  if (n == 0) return null;
  final old = [
    for (final e in plan.history)
      if ((e['why'], e['receipt']) case ('rejected old', {'value': final int v})) qrVpnShe(BigInt.from(v)),
  ];
  return 'History: $n top-up${n == 1 ? '' : 's'} the node refused, no block took or you forgot, kept in this wallet.'
      '${old.isEmpty ? '' : ' Landed but not credited, in a block too old for the node to check: ${old.join(', ')}.'}';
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
/// throws, nothing is handed in and the error comes back. What it answers is called once more, when
/// nothing is waited for any more before the bytes leave the wallet; if that throws, the same. Returns
/// once the node took it.
typedef QrVpnPayFn = Future<void> Function(String payCode, BigInt amount, Future<void Function()?> Function(QrVpnOpening opening) beforeHandIn);

/// Takes the billing for this process: the plan on disk when it is now the payer, null when
/// another window on the wallet holds it.
typedef QrVpnClaimFn = Future<QrVpnPlan?> Function();

/// The reason of a [QrVpnPayFn] that makes no payment while an earlier one may still land.
const String kQrVpnPaymentOpen = 'qr_vpn_payment_open';

/// The same, when the wallet only knows that a record of its own does not read.
const String kQrVpnRecordUnread = 'qr_vpn_record_unread';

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

  /// The round that runs now; it completes when the round ends.
  Future<void>? _running;
  DateTime? _lastReceipt;

  /// The receipt told last, by its note: with several the next has its turn.
  String? _asked;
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

  /// The billing is held from the first round of an open wallet until the wallet is closed, or
  /// until this wallet does no billing any more (the pairing code forgotten, the vortice
  /// removed): then, once no round and no save is running, it is let go, so another window on
  /// this wallet pays and hands in a kept receipt from then on, instead of being told forever
  /// that this one does. [still] is asked last: false keeps it (paired again meanwhile). The
  /// next round here claims it again if it is free.
  Future<void> letGo({bool Function()? still}) async {
    do {
      await _running;
      await _saves;
    } while (_running != null);
    final free = release;
    if (!(still?.call() ?? true) || !_owner || _claim == null || free == null) return;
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

  bool _settling = false;

  /// The wallet knows that the top-up `tx` did not go, and that no block can take it: it is pending no more, at
  /// once, also while no round runs (not paired, or no app answers).
  /// Not while one is being paid: that one says itself what became of it.
  Future<void> settle(String tx) async {
    if (_paying || _settling) return;
    _settling = true;
    try {
      if (!await _ensureOwner()) {
        // Another window pays, and does this: its figures, as on disk.
        if (await onDisk?.call() case final seen?) _plan = seen;
        notifyListeners();
        return;
      }
      final now = _now();
      await _update((p) => p.pendingTx == tx ? qrVpnRolled(p, now).lapsing(now) : p);
      _dropOpenNote();
    } catch (_) {
      // It could not be saved: the wallet's next change, or the next round, does it.
    } finally {
      _settling = false;
    }
  }

  // What was said of a top-up that might still land is over.
  void _dropOpenNote() {
    if (const {kQrVpnMaybePaid, kQrVpnRefusedHeld, kQrVpnWaitReceipt}.contains(_note)) _tell(null);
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

  /// The user pays again though an earlier top-up may count ([kQrVpnAnywayWarning]): their act, never the wallet's.
  Future<bool> topUpAnyway() => _choose(() => _tell(null), (p) => p.unsettled ? p.freeing() : p);

  /// What the tab says now ([qrVpnSays]).
  QrVpnSays says(QrVpnBill bill, QrVpnChain? chain) => qrVpnSays(
      plan: _plan, bill: bill, spendable: spendable(), levy: levy, now: _now(), chain: chain, payer: _owner || _step is! QrVpnOtherPayer, note: _note, notBefore: _notBefore);

  static String _noteOf(Map<Object?, Object?>? receipt) => '${receipt?['rho']}:${receipt?['r']}';

  // The one way a receipt leaves the wallet: to the exit that was paid, and to no other. Of the wallet's last top-up
  // the plan has whom it paid; of one an older wallet kept a block says it. Whether the user agrees to pay more is
  // not asked: this pays nothing.
  Future<void> _tellExit(QrVpnBill bill, QrVpnHolds? holds, Future<Map<String, Object?>?> Function(Map<String, Object?> receipt) receipt) async {
    final p = _plan, h = holds?.call();
    // By its receipt, and the entry of the history it is from.
    final all = <String, (Map<String, Object?>, Map<String, Object?>?)>{};
    if (p.pending case final own? when p.pendingPayee == qrVpnPayee(bill.payCode)) all[_noteOf(own)] = (own, null);
    if (h != null) {
      for (final e in p.offers((r) => h.paid(r, bill.payCode))) {
        final r = Map<String, Object?>.from(e['receipt']! as Map);
        all.putIfAbsent(_noteOf(r), () => (r, e));
      }
    }
    if (all.isEmpty) return;
    _lastReceipt = _now();
    final names = all.keys.toList(), name = names[(names.indexOf(_asked ?? '') + 1) % names.length];
    final (body, e) = all[name]!;
    _asked = name;
    await _answered(await receipt(body), e, bill, holds);
  }

  Future<void> _answered(Map<String, Object?>? ans, Map<String, Object?>? e, QrVpnBill bill, QrVpnHolds? holds) async {
    final state = ans?['state'];
    if (state == 'ok') {
      await _update((p) => p.counting(e));
      _awaitSince = _now();
      _tell(null);
    } else if (state == 'rejected') {
      // A refusal is not tried again: auto-pay stays off until the user agrees again, and the
      // opening is kept in the history.
      final why = ans?['reason'], word = why is String && RegExp(r'^[a-z]{1,16}$').hasMatch(why) ? why : '?';
      if (e != null) {
        // Of one an older wallet kept 'old' says nothing of the rate or the payee agreed to.
        await _update((p) {
          final h = holds?.call(), told = p.telling(e, word), next = h == null ? told : told.holding(h, bill.minConf, bill.payCode);
          return why == 'old' ? next : next.copy(clearConsent: true);
        });
        return _tell(why == 'old' ? null : qrVpnRejectedLine(why, earlier: true));
      }
      await _update((p) => p.discarding('rejected $word', _now().millisecondsSinceEpoch).copy(clearConsent: true));
      _tell(qrVpnRejectedLine(why));
    }
  }

  /// One round: the credit to the app, the last receipt again until it is counted, then the
  /// next top-up if the rules allow it. A round asked for while one runs does nothing.
  /// `payable` is asked last before a hand-in: false hands nothing in (the pairing or the vortice is
  /// gone, or another app is paired). `chain` and `lapsed` are what the wallet's own chain and records say of a top-up
  /// ([QrVpnDriver]), and `open` whether any may still land: with none given that is not known, and what is said of one stands. `holds` is for a top-up an older wallet kept: with none given auto-pay waits while the plan has one. `code` is the pairing code a top-up of this round is made for.
  Future<void> round({
    required QrVpnBill? bill,
    required Future<bool> Function(String secret, BigInt? consentedRate) credit,
    required Future<Map<String, Object?>?> Function(Map<String, Object?> receipt) receipt,
    bool Function()? payable,
    QrVpnChain? chain,
    bool Function(String tx)? lapsed,
    bool Function()? open,
    QrVpnHolds? holds,
    String? code,
  }) async {
    if (_running != null) return;
    final done = Completer<void>();
    _running = done.future;
    try {
      await _round(bill, credit, receipt, payable ?? () => true, chain, lapsed, open, holds, code);
    } catch (_) {
      // A round that failed (a save, the app) changes nothing; the next one starts afresh.
    } finally {
      _running = null;
      done.complete();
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
    bool Function() payable,
    QrVpnChain? chain,
    bool Function(String tx)? lapsed,
    bool Function()? open,
    QrVpnHolds? holds,
    String? code,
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
    // A top-up no block can take any more was not paid; one said so that a block holds after all was.
    final tx = _plan.pendingTx;
    if (tx != null && (lapsed?.call(tx) ?? false)) {
      await _update((p) => p.pendingTx == tx ? p.lapsing(now) : p);
      _dropOpenNote();
    }
    if (chain != null) await _update((p) => p.returning((t) => chain(t)?.block != null, now));
    if (holds?.call() case final h?) await _update((p) => p.holding(h, bill.minConf, bill.payCode));
    // A block has it: that it may still land, or may have gone through, is no news.
    if (const {kQrVpnRefusedHeld, kQrVpnMaybePaid}.contains(_note) && _plan.pendingTx != null && chain?.call(_plan.pendingTx!)?.block != null) _tell(null);
    if ((_note == kQrVpnEarlierOpen || _note == kQrVpnNoRecord) && open?.call() == false) _tell(null);
    if (bill.creditId != _plan.creditId) {
      // The app holds no credit, or another one (it restarted, or another wallet is paired
      // with it): it is handed this wallet's, and nothing more happens until a status proves
      // the node answered for it. Not before the user agreed or something was paid for: until
      // then the node is shown no credit, so it links no sessions.
      if (_plan.consentedRate != null || _plan.lastTopUp != null || _plan.pending != null || _plan.mayOffer) {
        final took = await credit(_plan.secret, _plan.consentedRate);
        if (!took) _tell(kQrVpnCreditRefused);
      }
      return _show(says(bill, chain).step);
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
    final last = _lastReceipt;
    final t = _now();
    // A clock set back sends again at once rather than waiting for it to catch up.
    if (last == null || t.isBefore(last) || t.difference(last) >= kQrVpnReceiptEvery) await _tellExit(bill, holds, receipt);
    final step = says(bill, chain).step;
    _show(step);
    if (step is QrVpnPay) await _topUp(step, bill, holds, receipt, payable, code);
  }

  Future<void> _topUp(QrVpnPay step, QrVpnBill bill, QrVpnHolds? holds, Future<Map<String, Object?>?> Function(Map<String, Object?> receipt) receipt, bool Function() payable, String? code) async {
    _paying = true;
    _tell(kQrVpnPaying);
    var kept = false;
    try {
      await pay(step.payCode, step.amount, (o) async {
        await _update((p) {
          if (!payable()) throw const _QrVpnNotNow();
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
            pendingTx: o.tx, // beside the receipt, not in it: the exit is not told
            pendingFor: code == null ? null : qrVpnPairing(code),
            pendingPayee: qrVpnPayee(step.payCode),
            lastTopUp: at,
          );
        });
        kept = true;
        // And after the save, and once more when the bytes are about to leave: the pairing, the vortice or the
        // agreement may have gone while the wallet file was written or the link to the node was waited for.
        void still() {
          if (!payable()) throw const _QrVpnNotNow();
        }

        still();
        return still;
      });
    } catch (e) {
      _paying = false;
      try {
        if (!kept) {
          _notBefore = _now().add(kQrVpnRetryAfter);
          _tell(e is _QrVpnNotNow ? kQrVpnStopped : (e is QrError && e.reason == kQrVpnPaymentOpen ? kQrVpnEarlierOpen : (e is QrError && e.reason == kQrVpnRecordUnread ? kQrVpnNoRecord : kQrVpnNothingPaid)));
        } else if (e is _QrVpnNotNow || (e is QrError && e.reason == 'qr_send_no_node')) {
          // It was not handed in, or there was no node to hand it to: nothing left the wallet, so the
          // spend is taken back.
          _notBefore = _now().add(kQrVpnRetryAfter);
          _tell(e is _QrVpnNotNow ? kQrVpnStopped : kQrVpnNothingPaid);
          await _update((p) => p.copy(clearPending: true, spent: p.spent >= step.amount ? p.spent - step.amount : BigInt.zero));
        } else {
          // The payment has left the wallet: it is waited for up to the end the chain sets it ([settle]).
          _tell(e is QrError && e.reason == qrHandInRefused ? kQrVpnRefusedHeld : kQrVpnMaybePaid);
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
    _asked = null;
    await _tellExit(bill, holds, receipt);
  }
}

/// How often the driver asks the VPN app.
const Duration kQrVpnEvery = Duration(seconds: 2);

/// Runs the billing for as long as the wallet is open, whatever tab is showing: every [every] it
/// reads the VPN app's status over the loopback link and gives the biller one round. The open
/// wallet makes one and ends it with [dispose]; the tab only shows what it holds and asks for a
/// round after a change.
///
/// It calls the app only for a wallet that added the vortice, is paired, and agreed to auto-pay
/// or has a receipt still to be told; or while the tab is open ([watch]), which shows the app's
/// state to a user who has not paired or agreed yet.
class QrVpnDriver extends ChangeNotifier {
  QrVpnDriver({required this.biller, required this.saveCode, QrPrivacyVpnLink? link, this.every = kQrVpnEvery, this.chain, this.lapsed, this.open, this.holds}) : _link = link ?? QrPrivacyVpnLink() {
    biller.addListener(_onBiller);
  }

  final QrVpnBiller biller;

  /// Keeps the pairing code in the wallet file ('' forgets it).
  final Future<void> Function(String code) saveCode;
  final Duration every;

  /// What the wallet's own chain says of a top-up, for [qrVpnTopUpLine].
  final QrVpnChain? chain;

  /// Whether the wallet knows that a top-up (its transaction) did not go and that no block can take it
  /// any more.
  final bool Function(String tx)? lapsed;

  /// Whether a top-up of this wallet may still land, also one the plan waits for no more: the note that says so
  /// goes when none may. Not given, the note stays.
  final bool Function()? open;

  /// What the wallet's own blocks say of a top-up an older wallet set aside. Not given, it is waited for.
  final QrVpnHolds? holds;
  final QrPrivacyVpnLink _link;

  bool _added = false;
  String _code = '';
  int _watchers = 0;
  Timer? _timer;
  bool _asking = false, _again = false, _busy = false, _closed = false;
  QrVpnStatus _status = const QrVpnStatus(state: 'unknown');

  /// The app's last word.
  QrVpnStatus get status => _status;
  String get code => _code;

  /// The user's own command (pair, connect, disconnect) is on its way.
  bool get busy => _busy;

  bool get _paired => _added && _code.isNotEmpty;
  bool get _runs => !_closed && (_watchers > 0 || (_paired && (biller.plan.consentedRate != null || biller.plan.pending != null || biller.plan.mayOffer)));

  /// Tell the driver whether the wallet has the vortice, and its pairing code ('' when none).
  /// Safe to call on every build: nothing happens unless one of the two changed.
  void aim({required bool added, required String code}) {
    if (_closed || (added == _added && code == _code)) return;
    final fresh = code != _code, ran = _timer != null;
    _added = added;
    _code = code;
    if (fresh) _status = const QrVpnStatus(state: 'unknown');
    if (!settle() && !_paired) _letGo();
    _arm();
    if (fresh && ran) scheduleMicrotask(() => unawaited(roundNow()));
    scheduleMicrotask(_tell); // never during a build
  }

  void _letGo() => unawaited(biller.letGo(still: () => !_closed && !_paired));

  /// The wallet has changed: a top-up it knows did not go is waited for no longer ([QrVpnBiller.settle]), also
  /// when it is not paired and no round would find that out. Whether there is one.
  bool settle() {
    final tx = biller.plan.pendingTx;
    if (_closed || tx == null || !(lapsed?.call(tx) ?? false)) return false;
    unawaited(biller.settle(tx).then((_) {
      if (!_paired) _letGo();
    }));
    return true;
  }

  /// The tab opened, and closed: while one is open the app is asked for its state, whether or not
  /// there is anything to bill. It decides nothing about a payment.
  void watch() {
    if (_timer == null) _status = const QrVpnStatus(state: 'unknown');
    _watchers++;
    _arm();
  }

  void unwatch() {
    if (_watchers > 0) _watchers--;
    _arm();
  }

  void _arm() {
    if (!_runs) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    if (_timer != null) return;
    _timer = Timer.periodic(every, (_) {
      if (!_asking) unawaited(roundNow());
    });
    scheduleMicrotask(() => unawaited(roundNow()));
  }

  void _onBiller() {
    _arm();
    _tell();
  }

  void _tell() {
    if (!_closed) notifyListeners();
  }

  /// One round now. Asked for while one runs, one more follows it: never two at once.
  Future<void> roundNow() async {
    if (_busy || !_runs) return;
    if (_asking) {
      _again = true;
      return;
    }
    _asking = true;
    try {
      do {
        _again = false;
        await _round();
      } while (_again && _runs);
    } finally {
      _asking = false;
    }
  }

  Future<void> _round() async {
    final code = _code;
    bool live() => _runs && code == _code;
    void need() {
      if (!live()) throw StateError('privacy_vpn_closed');
    }

    final QrVpnStatus next;
    if (code.isEmpty) {
      next = await _link.present() ? const QrVpnStatus(state: 'pairing') : const QrVpnStatus(state: 'noApp');
    } else {
      next = await _link.status(code);
    }
    if (!live()) return;
    if (!_busy) {
      _status = next;
      _tell();
    }
    if (!_paired) return;
    await biller.round(
      bill: next.bill,
      credit: (secret, rate) async {
        need();
        return _link.credit(code, secret, rate);
      },
      receipt: (body) async {
        need();
        return _link.receipt(code, body);
      },
      // Not whether the wallet is closing: what is kept then is sent when it opens again. The code is the one
      // the top-up was asked for with: another app may have another exit.
      payable: () => _paired && _code == code && biller.plan.consentedRate != null,
      chain: chain,
      lapsed: lapsed,
      open: open,
      holds: holds,
      code: code,
    );
  }

  Future<void> consent(QrVpnBill bill) async {
    await biller.consent(bill);
    unawaited(roundNow()); // hands the app the credit if it lacks this one
  }

  /// Pairs with [code] when the app takes it; the app's answer, or null when nothing was asked.
  Future<QrVpnStatus?> pair(String code) async {
    if (_busy || _closed) return null;
    _busy = true;
    _tell();
    final QrVpnStatus said;
    try {
      said = await _link.status(code);
      if (_closed) return null;
      if (!const {'pairing', 'noApp', 'impostor'}.contains(said.state)) {
        await saveCode(code);
        aim(added: _added, code: code);
      }
      _status = said;
    } finally {
      _busy = false;
      _tell();
    }
    unawaited(roundNow());
    return said;
  }

  Future<void> forget() async {
    await saveCode('');
    aim(added: _added, code: '');
  }

  /// Connects the tunnel, or disconnects it when it is wanted now.
  Future<void> toggle({required bool killSwitch}) async {
    final code = _code;
    if (_busy || _closed || code.isEmpty) return;
    _busy = true;
    _tell();
    try {
      final next = _status.wanted ? await _link.disconnect(code) : await _link.connect(code, killSwitch: killSwitch);
      if (code == _code) _status = next;
    } finally {
      _busy = false;
      _tell();
    }
  }

  /// The wallet closed: no timer is left, a call in flight is ended, and none is made after it.
  @override
  void dispose() {
    _closed = true;
    _timer?.cancel();
    _timer = null;
    biller.removeListener(_onBiller);
    _link.cancel();
    super.dispose();
  }
}
