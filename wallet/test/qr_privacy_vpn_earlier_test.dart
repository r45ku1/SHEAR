// What is said of a top-up an older wallet kept, and to whom it is told, state by state: the cases a user can come
// to. All of them together are in qr_privacy_vpn_says_test.dart.
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_opening_coins.dart' show QrOpeningFate;
import 'package:shear_wallet/qr/qr_privacy_vpn_billing.dart';

final _rate = BigInt.from(1000000000);
final _start = DateTime(2027, 7, 15, 12);

Map<String, Object?> _receipt(int n, [String r = 'ef']) => {'creditId': 'x', 'value': 10000000000, 'rho': '0$n' * 48, 'r': r * 32};
Map<String, Object?> _kept(String why, int n, [String r = 'ef']) => {'receipt': _receipt(n, r), 'why': why, 'at': 1000 * n};

class _Exit {
  _Exit({List<Map<String, Object?>> history = const [], Map<String, Object?>? pending, bool agreed = true, String payCode = 'she1test'}) {
    final plan = QrVpnPlan(
        secret: 'ab' * 32,
        consentedRate: agreed ? _rate : null,
        payee: agreed ? qrVpnPayee(payCode) : null,
        cap: BigInt.from(50000000000),
        month: '2027-07',
        spent: BigInt.zero);
    b = QrVpnBiller(
        plan: QrVpnPlan.fromJson({...plan.toJson(), 'history': history, if (pending != null) ...{'pending': pending, 'pendingAt': 5}}, now: _start),
        save: (_) async {},
        pay: (_, __, ___) async => bought++,
        spendable: () => BigInt.from(10).pow(13),
        levy: BigInt.zero,
        now: () => _clock);
  }
  late final QrVpnBiller b;
  DateTime _clock = _start;
  int bought = 0;
  bool tip = true, over = false, past = false;

  /// Whether the app holds this wallet's credit, and how often it was handed it.
  bool credited = true;
  int handed = 0;
  final fates = <int, QrOpeningFate?>{};

  /// Whom the note a block has was paid to, and its blind.
  String payTo = 'she1test', blind = 'ef';
  Map<String, Object?>? answer = {'state': 'pending', 'reason': 'confirming'};
  final told = <Object?>[];

  Future<void> round({String payCode = 'she1test'}) {
    _clock = _clock.add(const Duration(seconds: 31));
    int n(Object? r) => int.parse(((r! as Map)['rho'] as String)[1]);
    return b.round(
        bill: QrVpnBill(rate: _rate, payCode: payCode, minConf: 9, state: 'none', bytesLeft: BigInt.zero, credit: true, creditId: credited ? b.plan.creditId : 'other', known: true),
        credit: (_, __) async {
          handed += 1;
          return true;
        },
        receipt: (r) async {
          told.add('${n(r)}${(r['r']! as String).substring(0, 2)}');
          return answer;
        },
        holds: () => !tip
            ? null
            : (
                now: {'at': 7},
                over: (hold, more) => hold is! Map ? null : (hold['at'] == 7 ? over || (past && more == 0) : false),
                fate: (r) => fates[n(r)],
                paid: (r, code) => fates[n(r)] == QrOpeningFate.landed && code == payTo && ((r! as Map)['r'] as String).startsWith(blind),
              ));
  }

  QrVpnEarlier? get waits => switch (b.step) { QrVpnWaitEarlier(:final what) => what, _ => null };
}

void main() {
  test('CA12-1: a receipt the older wallet waited for is told once a block has it, though auto-pay is stopped, and it is not called refused', () async {
    final x = _Exit(pending: _receipt(1), agreed: false)..fates[1] = QrOpeningFate.unspent;
    await x.round();
    expect(x.told, isEmpty);
    x.fates[1] = QrOpeningFate.landed;
    await x.round();
    await x.round();
    expect(x.told, ['1ef', '1ef']);
    expect(x.b.step, isA<QrVpnNeedConsent>());
    x.answer = {'state': 'ok'};
    await x.round();
    expect((x.b.plan.pending, x.b.plan.history.length, x.bought), (null, 0, 0));
    // An app that lacks this wallet's credit is handed it while a receipt is open, and not when none is.
    final y = _Exit(pending: _receipt(1), agreed: false)
      ..fates[1] = QrOpeningFate.unspent
      ..credited = false;
    x.credited = false;
    await y.round();
    await x.round();
    expect((y.handed, x.handed), (1, 0));
  });

  test('WH-U12-3: such a receipt is not counted among those refused, not taken or forgotten', () async {
    final x = _Exit(pending: _receipt(1), payCode: 'she1other')..fates[1] = QrOpeningFate.landed;
    for (var i = 0; i < 2; i++) {
      await x.round(payCode: 'she1other');
      expect(x.b.plan.unsettled, isTrue, reason: 'control');
      expect('${qrVpnHistoryLine(x.b.plan)}', isNot(contains('refused')));
    }
  });

  test('a height in the plan that can not be when the hold ended does not settle the entry early', () async {
    for (final since in const [-5, 0, 7]) {
      final x = _Exit(history: [
        {..._kept('refused', 1), 'hold': {'at': 7}, 'seen': {'fate': 'unspent', 'past': true, 'since': since}},
      ])
        ..fates[1] = QrOpeningFate.unspent
        ..past = true;
      await x.round();
      expect((x.b.plan.unsettled, x.bought), (true, 0), reason: '$since');
    }
  });

  for (final (fate, past) in const [(QrOpeningFate.landed, false), (QrOpeningFate.unspent, true), (QrOpeningFate.other, false)]) {
    test('WH-U12-1 / FUX-U12-2: away from the tip the last that was read stands (${fate.name})', () async {
      final x = _Exit(history: [_kept('refused', 1)])
        ..fates[1] = fate
        ..past = past;
      await x.round();
      await x.round();
      final what = x.waits;
      expect(what, isNot(QrVpnEarlier.open), reason: 'control');
      x.tip = false;
      await x.round();
      expect(x.waits, what);
      // And with the wallet opened again.
      expect(QrVpnPlan.fromJson(x.b.plan.toJson(), now: _start).unsettled, isTrue);
    });
  }

  test('VS-U12-2: of a forgotten one that landed it is not said that it may still land', () async {
    final x = _Exit(history: [_kept('forgotten', 3)])..fates[3] = QrOpeningFate.landed;
    await x.round();
    await x.round();
    expect(x.waits, isNotNull, reason: 'control');
    expect(x.waits, isNot(QrVpnEarlier.open));
    expect(x.told, isEmpty);
    x.over = true;
    await x.round();
    expect(x.b.plan.unsettled, isFalse);
  });

  for (final why in const ['old', 'small']) {
    test('VS-U12-1 / CA12-2: the exit\'s last word ($why) on one settles the others of the same coins', () async {
      final x = _Exit(history: [_kept('refused', 1), _kept('refused', 1, 'aa'), _kept('refused', 2)])
        ..fates.addAll({1: QrOpeningFate.landed, 2: QrOpeningFate.landed})
        ..blind = 'aa'
        ..answer = {'state': 'rejected', 'reason': why};
      await x.round();
      expect(x.told, ['1aa']);
      // At once, not a round later.
      expect([for (final e in x.b.plan.history) if ((e['receipt']! as Map)['rho'] == '01' * 48) e['settled']], [1, 1]);
      await x.round();
      expect(x.told, ['1aa']);
      const late = ' Landed but not credited, in a block too old for the node to check: 0.10 SHE.';
      expect(qrVpnHistoryLine(x.b.plan), why == 'old' ? endsWith(late) : isNot(contains('Landed')));
      expect(x.b.plan.unsettled, isTrue, reason: 'other coins');
      // With none a block is known to have as it was paid, nothing is settled.
      final y = _Exit(history: [_kept('refused', 1), _kept('refused', 1, 'aa')])
        ..fates[1] = QrOpeningFate.landed
        ..over = true
        ..blind = 'bb';
      await y.round();
      await y.round();
      expect((y.b.plan.history.any((e) => e['settled'] == 1), y.told.length, y.bought), (false, 0, 0));
    });
  }

  // Fails when one that was settled with no block that has it settles the others of its coins.
  test('VS-U12-1: one no block can take any more settles no other of the same coins, which one may still take', () async {
    final x = _Exit(history: [_kept('refused', 1), {..._kept('refused', 1, 'aa'), 'hold': {'at': 9}}])
      ..fates[1] = QrOpeningFate.unspent;
    await x.round();
    x.over = true;
    await x.round();
    await x.round();
    expect([for (final e in x.b.plan.history) e['settled']], [1, null]);
    expect((x.waits, x.bought), (QrVpnEarlier.open, 0));
  });

  // Fail when whom a block says it was paid to is forgotten with another pairing, or stays when that is so no more.
  test('FUX-U12-1: whom it went to is kept when another app is paired, for as long as a block has that very payment', () async {
    Future<_Exit> matched() async {
      final x = _Exit(history: [_kept('refused', 1)])..fates[1] = QrOpeningFate.landed;
      await x.round();
      await x.round();
      expect(x.waits, QrVpnEarlier.spent, reason: 'control');
      return x;
    }

    QrVpnEarlier? at(_Exit x, String payCode) => x.b.plan.earlierFor(qrVpnPayee(payCode));
    final x = await matched();
    await x.round(payCode: 'she1other');
    expect(at(x, 'she1other'), QrVpnEarlier.elsewhere);
    // A block has another payment of the same coins in its place.
    final y = await matched();
    y.blind = 'aa';
    await y.round();
    expect(at(y, 'she1test'), QrVpnEarlier.unmatched);
    final z = await matched();
    z.fates[1] = QrOpeningFate.unspent;
    await z.round(payCode: 'she1other');
    z
      ..fates[1] = QrOpeningFate.landed
      ..blind = 'aa';
    await z.round(payCode: 'she1other');
    expect(at(z, 'she1other'), QrVpnEarlier.unmatched);
  });

  test('FUX-U11-3: with no app paired: a receipt is said to go to the node it was paid to only when a block says which', () async {
    final x = _Exit(history: [_kept('refused', 1)])..fates[1] = QrOpeningFate.landed;
    await x.round(payCode: 'she1other');
    expect(qrVpnUnpairedLine(x.b.plan), isNull);
    await x.round();
    expect(qrVpnUnpairedLine(x.b.plan), startsWith('An earlier top-up, 0.10 SHE, is not counted yet.'));
  });

  // Fails when what the exit counts of an earlier one ends the wait for the last.
  test('CA12-1: the exit counts an earlier one while the last top-up is waited for: that one is waited for still', () {
    final own = _receipt(5), x = _Exit(history: [_kept('refused', 1)]);
    final plan = QrVpnPlan.fromJson({...x.b.plan.toJson(), 'pending': own, 'pendingAt': 5, 'pendingTx': 'ab' * 48, 'pendingPayee': qrVpnPayee('she1test')}, now: _start);
    final next = plan.counting(plan.history.single);
    expect((next.pending?['rho'], next.history.length), (own['rho'], 0));
  });

  test('FUX-U12-4: the line is of the one that keeps auto-pay waiting', () async {
    final x = _Exit(history: [_kept('refused', 1), _kept('refused', 2)])
      ..fates.addAll({1: QrOpeningFate.unspent, 2: null})
      ..past = true;
    await x.round();
    await x.round();
    expect(x.waits, QrVpnEarlier.unknown);
  });

  test('FUX-U12-5: a refusal of an earlier one is not said to be of the last', () async {
    for (final why in ['small', 'malformed']) {
      final x = _Exit(history: [_kept('refused', 1)])
        ..fates[1] = QrOpeningFate.landed
        ..answer = {'state': 'rejected', 'reason': why};
      await x.round();
      expect(x.b.note, startsWith('The ShearVPN node refused an earlier top-up: '));
    }
  });
}
