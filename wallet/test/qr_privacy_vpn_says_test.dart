// Every line the Privacy VPN tab has of its payments ([qrVpnSays]), in every state: one or two top-ups an older wallet
// kept, each with what the wallet's blocks said of it last; the wallet's own last top-up, whom it was paid to and what
// the chain says of it; the exit agreed to; the exit paired; the note of what last happened. For each, what may and
// what may not be said is worked out here from the state alone.
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_privacy_vpn_billing.dart';

final _rate = BigInt.from(1000000000), _much = BigInt.from(10).pow(13);
final _now = DateTime(2027, 7, 15, 12);
const _codes = ['she1first', 'she1second'];
final _payees = [for (final c in _codes) qrVpnPayee(c)];

/// One kept by an older wallet. `fate`: unread, none (its coins are not found), unspent, other, landed. `to`: whom a
/// block says it was paid to (0 or 1), null when that is not known.
typedef _Kept = ({String why, String fate, bool past, int? to, String? told});

final _all = <_Kept>[
  for (final why in ['refused', 'waiting', 'forgotten'])
    for (final told in why == 'forgotten' ? [null] : [null, 'old', 'small'])
      for (final (fate, past, to) in [
        ('unread', false, null),
        for (final past in [false, true]) ...[
          for (final fate in ['none', 'unspent', 'other']) (fate, past, null),
          for (final to in [null, 0, 1]) ('landed', past, to),
        ],
      ])
        (why: why, fate: fate, past: past, to: to, told: told),
];

Map<String, Object?> _entry(_Kept k, int coins, int n) => {
      'receipt': {'creditId': 'x', 'value': 10000000000, 'rho': '0$coins' * 48, 'r': '0$n' * 32},
      'why': k.why,
      'at': n,
      'hold': {'at': 7},
      if (k.told != null) 'told': k.told,
      if (k.fate != 'unread') 'seen': {'fate': k.fate == 'none' ? null : k.fate, 'past': k.past, if (k.to != null) 'to': _payees[k.to!]},
    };

/// The wallet's own last top-up: paid to `to`, and what the chain says ('away', 'none', or its confirmations).
typedef _Own = ({int to, String at});

void _check(List<_Kept> kept, bool sameCoins, _Own? own, int? agreed, int exit, {String? note, bool payer = true}) {
  final tx = 'ab' * 48;
  final plan = QrVpnPlan(
    secret: 'ab' * 32,
    consentedRate: agreed == null ? null : _rate,
    payee: agreed == null ? null : _payees[agreed],
    cap: _much,
    month: '2027-07',
    spent: BigInt.zero,
    pending: own == null ? null : const {'creditId': 'x', 'value': 10000000000, 'rho': '99', 'r': '99'},
    pendingAt: own == null ? null : 1,
    pendingTx: own == null ? null : tx,
    pendingPayee: own == null ? null : _payees[own.to],
    history: [for (final (i, k) in kept.indexed) _entry(k, sameCoins ? 1 : i + 1, i + 1)],
  );
  final says = qrVpnSays(
      plan: plan,
      bill: QrVpnBill(rate: _rate, payCode: _codes[exit], minConf: 9, state: 'none', bytesLeft: BigInt.zero, credit: true, creditId: plan.creditId, known: true),
      spendable: _much,
      levy: BigInt.zero,
      now: _now,
      chain: own == null || own.at == 'away' ? null : (_) => (tip: 100, block: own.at == 'none' ? null : 101 - int.parse(own.at)),
      payer: payer,
      note: note);
  final step = says.step, pay = says.pay, card = says.card ?? '', said = says.note ?? '', anyway = says.anyway ?? '';
  final lines = '$pay\n$card\n$said\n$anyway';
  String state() => 'kept $kept same $sameCoins own $own agreed $agreed exit $exit note $note payer $payer\n$says';
  void only(String words, bool when, [String? where]) {
    if ((where ?? lines).contains(words) && !when) fail('"$words" is not so: ${state()}');
  }

  void must(bool ok, String what) {
    if (!ok) fail('$what: ${state()}');
  }

  // Those that count: not one whose coins went to another of them, as a block has it.
  bool matched(_Kept k) => k.fate == 'landed' && k.to != null;
  final live = [for (final k in kept) if (matched(k) || !sameCoins || !kept.any(matched)) k];
  bool canLand(_Kept k) => k.fate == 'unspent' && !k.past;
  bool cannot(_Kept k) => k.fate == 'other' || (k.fate == 'unspent' && k.past);
  // Some more blocks, or a look at them, and it is over, whatever anyone does.
  bool ends(_Kept k) => cannot(k) || (k.fate == 'landed' && (k.why == 'forgotten' || k.told != null));
  final ownHere = own != null && own.to == exit;

  // The step.
  must(
      switch (step) {
        QrVpnOtherPayer() => !payer,
        QrVpnNeedConsent() => payer && agreed == null,
        QrVpnNewPayee() => payer && agreed != null && agreed != exit,
        QrVpnWaitReceipt() => payer && agreed == exit && ownHere,
        QrVpnWaitOther() => payer && agreed == exit && own != null && !ownHere,
        QrVpnWaitEarlier() => payer && agreed == exit && own == null && kept.isNotEmpty,
        QrVpnPay() => payer && agreed == exit && own == null && kept.isEmpty,
        _ => false,
      },
      'the step');
  must(pay.isNotEmpty || step is QrVpnPay || (step is QrVpnWaitReceipt && card.isNotEmpty), 'auto-pay stands still, and nothing says why');

  // The wallet's own last top-up.
  for (final words in ['waiting for the VPN to count it', 'the ShearVPN node counts it', 'keeps asking the ShearVPN node', 'of 9 confirmations']) {
    only(words, ownHere);
  }
  only('waiting for a block', own?.at == 'none');
  only('catching up', own?.at == 'away' || live.any((k) => k.fate == 'unread' || (k.fate == 'landed' && k.told != null)));
  only('The last top-up', own != null, '$pay\n$card');
  only('in a block, paid to another pay code', own != null && !ownHere && int.tryParse(own.at) != null);
  if (own != null && !ownHere) {
    must(step is! QrVpnWaitOther || (pay.contains('for another pay code') && pay.contains('Pair with the app')), 'where it went, and what to do, is said');
    must(int.tryParse(own.at) == null || card.contains('another pay code'), 'where it went is said');
    must(says.forget.contains('another pay code'), 'also beside Forget');
  } else {
    must(!says.forget.contains('another pay code'), 'not beside Forget');
  }

  // Those an older wallet kept.
  final noteOpen = note == kQrVpnEarlierOpen;
  only('may still land', live.any(canLand), '$pay\n$card\n$anyway');
  if (!noteOpen) only('may still land', live.any(canLand) || (note == kQrVpnRefusedHeld && own != null));
  only('can land no more', live.any(cannot));
  only('An earlier top-up went to another pay code', live.any((k) => matched(k) && k.to != exit && k.why != 'forgotten' && k.told == null));
  only('cannot tell that it was paid to this', live.any((k) => k.fate == 'landed' && k.to == null && k.why != 'forgotten' && k.told == null));
  only('cannot tell from the chain', live.any((k) => k.fate == 'none'));
  only('has not counted that top-up yet', live.any((k) => matched(k) && k.to == exit && k.why != 'forgotten' && k.told == null));
  only('does not count an earlier', live.any((k) => k.fate == 'landed' && k.told != null));
  only('that you forgot', live.any((k) => k.fate == 'landed' && k.why == 'forgotten'));
  only('are spent in a block', live.any((k) => k.fate == 'landed'));
  // That auto-pay goes on by itself is said only when nothing else keeps it.
  only('Auto-pay goes on', live.isNotEmpty && live.every(ends));
  only('may still be counted', live.any((k) => !ends(k)));
  must(!card.contains('Auto-pay '), 'what auto-pay does is said in one place');
  must((says.anyway != null) == (step is QrVpnWaitEarlier && live.any((k) => !ends(k))), '"Top up anyway"');
  if (live.isNotEmpty && own == null) must(pay.contains('earlier top-up') || card.contains('earlier top-up'), 'that one is open is said');

  // The history: nobody refused one that was only waited for.
  final n = kept.where((k) => k.why != 'waiting').length;
  must(n == 0 ? says.history == null : says.history!.startsWith('History: $n top-up${n == 1 ? '' : 's'} the node refused'), 'the count of the history');

  // The note.
  must(says.note != pay || pay.isEmpty, 'a line is said once');
}

void main() {
  final owns = <_Own?>[
    null,
    for (final to in [0, 1])
      for (final at in ['away', 'none', '2', '12']) (to: to, at: at),
  ];

  test('no top-up an older wallet kept, or one: with every note', () {
    var n = 0;
    for (final kept in [<_Kept>[], for (final k in _all) [k]]) {
      for (final own in owns) {
        for (final agreed in [null, 0, 1]) {
          for (final exit in [0, 1]) {
            for (final payer in [true, false]) {
              for (final note in [null, kQrVpnWaitReceipt, kQrVpnMaybePaid, kQrVpnRefusedHeld, kQrVpnEarlierOpen, qrVpnRejectedLine('small', earlier: true)]) {
                _check(kept, false, own, agreed, exit, note: note, payer: payer);
                n++;
              }
            }
          }
        }
      }
    }
    expect(n, (1 + _all.length) * 9 * 3 * 2 * 2 * 6);
  });

  test('every two of them, of the same coins and of others', () {
    var n = 0;
    for (final a in _all) {
      for (final b in _all) {
        for (final same in [true, false]) {
          // Of the same coins a block has one at most as it was paid.
          if (same && a.to != null && b.to != null) continue;
          for (final own in const <_Own?>[null, (to: 0, at: '12'), (to: 1, at: '12')]) {
            for (final agreed in [null, 0, 1]) {
              for (final exit in [0, 1]) {
                _check([a, b], same, own, agreed, exit);
                n++;
              }
            }
          }
        }
      }
    }
    printOnFailure('$n states');
    final paid = _all.where((k) => k.to != null).length;
    expect(n, (2 * _all.length * _all.length - paid * paid) * 3 * 3 * 2);
    // ignore: avoid_print
    print('states: ${(1 + _all.length) * 9 * 3 * 2 * 2 * 6} and $n');
  }, timeout: const Timeout(Duration(minutes: 5)));
}
