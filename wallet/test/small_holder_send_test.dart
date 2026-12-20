// C-706 / C-706a (owner, 6 Dec 2026, 23:49 and 23:53 GMT): "Even small
// holders of Shear must be able to participate." "The only floor should be
// if a user does not have enough SHE to pay the levy."
//
// - A wallet holding exactly amount + levy sends, and send-all works, for a
//   0.01 SHE wallet and for wallets below it (0.001 SHE, 1000 rho, the levy
//   plus one rho).
// - One rho more than Spendable minus the levy is refused before anything is
//   built: nothing posted, no note held or spent, Spendable unchanged, and
//   one plain line that says the levy can't be paid and how much is needed.
// - Spendable is the true figure before and after.
//
// Every case goes through submitContinuumSend (what the Send button and
// wallet/bin/e2e_wallet.dart call). The refusal line is spelled out here,
// not built by the product, so the red is real on the code before the fix.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_fs1.dart' show kFs1AnchorQuantum;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_levy.dart' show kLevyFloorUnits;

import 'support/sealed_book.dart';
import 'support/scanned_book.dart';

/// The levy line (C-706a), spelled out: what this send needs (amount plus
/// levy), the levy, and the most this wallet can send.
String _levyShort(BigInt amount, BigInt levy, BigInt most) =>
    'Not enough Spendable to pay the levy. This send needs ${sheText(amount + levy)} SHE '
    '(levy ${sheText(levy)} SHE). The most you can send is ${sheText(most)} SHE.';

/// Accepts every Flow send and records its pay and levy. Nothing reaches a network.
class _SendPool extends SealedNotePool {
  final paid = <BigInt>[];
  final fees = <int?>[];

  @override
  Future<Map<String, dynamic>> fluxset({String? since}) async => servedFluxset();

  @override
  Future<Map<String, dynamic>> send({
    required String from,
    required String to,
    Map<String, dynamic>? memoCt,
    String? open,
    String? sig,
    String? portalOpen,
    String? kind,
    String? programId,
    String? choice,
    int? currentEpoch,
    int? epochStartMs,
    String? change,
    String? spendPub,
    String? ephPub,
    List<dynamic>? vin,
    List<dynamic>? vout,
    dynamic excess,
    Map<String, dynamic>? admitProof,
    List<Map<String, dynamic>>? admitProofs,
    String? spendTag,
    int? fee,
    int paintedOwedNanos = 0,
    bool legacyPoolSend = false,
    bool publicConsent = false,
    required String nanosWire,
    String? id,
    String? withdrawNonce,
    String? portalId,
    String? payoutPortalId,
    String? lockAuth,
    String? ownerPub,
    String? vaultLockNote,
    String? fs1,
    int? anchor,
  }) async {
    paid.add(BigInt.parse(nanosWire));
    fees.add(fee);
    return {'ok': true, 'tx': {'id': 'tx-${paid.length}', 'from': from, 'to': to, 'nanos': nanosWire, 'kind': kind ?? 'send'}};
  }
}

typedef _Book = ({ShearLedger ledger, ShearIdentity id, Uint8List seed, _SendPool pool, String dest});

/// A wallet whose only coins are [nanosEach] (real sealed notes), all
/// Spendable at the tip.
_Book _book(List<int> nanosEach) {
  final id = createIdentity();
  final seed = seedOf(id);
  final pool = _SendPool();
  final ledger = ShearLedger(pool: pool)..bindIdentity(id);
  pool.follow = ledger;
  ledger.spendSeed = seed;
  ledger.autoConsolidate = false;
  final dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
  for (var i = 0; i < nanosEach.length; i++) {
    final note = sealedNoteOn(dest, seed, nanosEach[i], height: 1);
    ledger.rememberNote(note);
    pool.addLive(note, 1);
  }
  final tip = kFs1AnchorQuantum + ShearLedger.spendableConfirmations;
  ledger.noteLiveHeight(tip);
  ledger.settleTo(tip);
  ledger.scanToTip();
  ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
  return (ledger: ledger, id: id, seed: seed, pool: pool, dest: dest);
}

String _payee() {
  final payee = createIdentity();
  return (ShearLedger()..bindIdentity(payee)).allocateReceiveDest(payee.address, paymentCode: payee.paymentCode);
}

Future<ContinuumSendResult> _submit(_Book b, BigInt nanos) => submitContinuumSend(
      ledger: b.ledger,
      restFrame: b.id.address,
      paymentCode: b.id.paymentCode,
      startTo: '',
      enteredTo: _payee(),
      nanos: nanos,
      spendSeed: b.seed,
      local: false,
      allowPublicHttp: true,
      publicNode: false,
      publicIpConsent: true,
    );

BigInt _spendable(_Book b) => b.ledger.displayedSpendableNanos(b.id.address, paymentCode: b.id.paymentCode);

bool _ready(_Book b) => b.ledger.spendableFigureReady(b.id.address, paymentCode: b.id.paymentCode);

/// Spendable is shown, true (every coin, nothing else) and what a send can use.
void _trueFigure(_Book b, BigInt want, String at) {
  expect(_ready(b), isTrue, reason: '$at: Spendable is shown');
  expect(_spendable(b), want, reason: '$at: Spendable is the coins held');
  expect(b.ledger.plannerSelectableNanos(b.id.address, paymentCode: b.id.paymentCode), want,
      reason: '$at: Spendable is what a send can use');
}

/// Nothing was built: no post, no note held or spent, the figure unchanged.
void _nothingBuilt(_Book b, BigInt spendable, String at) {
  expect(b.pool.paid, isEmpty, reason: '$at: nothing posted');
  expect(b.ledger.notes.where((n) => n['spent'] == true || n['reservedBy'] != null), isEmpty,
      reason: '$at: no note held or spent');
  expect(b.ledger.transactions.where((t) => t.kind == 'send'), isEmpty, reason: '$at: no send row');
  _trueFigure(b, spendable, '$at, after the refusal');
}

const _timeout = Timeout(Duration(minutes: 10));

void main() {
  final cent = BigInt.from(kUnitsPerShe ~/ 100); // 0.01 SHE
  final levyFloor = BigInt.from(kLevyFloorUnits);
  // The levy a one-coin send posts (C-708: priced on the 3+1 body the chain
  // weighs; above the floor).
  final oneCoinLevy = estimateSendLevyUnits(inputs: 1);

  // Every holding: 0.01 SHE, one below it, 1000 rho, and the levy plus one rho.
  final holdings = <String, int>{
    '0.01 SHE': kUnitsPerShe ~/ 100,
    '0.001 SHE': kUnitsPerShe ~/ 1000,
    '1000 rho': 1000,
    'the levy plus one rho': oneCoinLevy + 1,
  };

  for (final h in holdings.entries) {
    test('${h.key}: send-all pays Spendable minus the levy, at the quoted levy, and leaves Spendable 0', () async {
      final b = _book([h.value]);
      final held = BigInt.from(h.value);
      _trueFigure(b, held, 'before');
      final q = await b.ledger.sendAllQuote(b.id.address, paymentCode: b.id.paymentCode);
      expect(q, isNotNull, reason: 'a holding above the levy has a send-all figure');
      expect(q!.payNanos + q.feeNanos, held, reason: 'amount + levy is the whole holding');
      expect(q.restNanos, BigInt.zero);
      expect(q.feeNanos >= levyFloor, isTrue, reason: 'the levy is at least its floor');
      final r = await _submit(b, q.payNanos);
      expect(r.remark, '', reason: 'no refusal');
      expect(r.posted, isTrue);
      expect(b.pool.paid, [q.payNanos], reason: 'one send paid the whole figure');
      expect(b.pool.fees, [q.feeNanos.toInt()], reason: 'the posted levy is the quoted levy');
      expect(_spendable(b), BigInt.zero, reason: 'nothing left');
      expect(_ready(b), isTrue, reason: 'Spendable is still shown after the send');
    }, timeout: _timeout);

    test('${h.key}: one rho more than send-all is refused before anything is built, with the levy line', () async {
      final b = _book([h.value]);
      final held = BigInt.from(h.value);
      final q = (await b.ledger.sendAllQuote(b.id.address, paymentCode: b.id.paymentCode))!;
      final over = q.payNanos + BigInt.one;
      expect(over <= held, isTrue, reason: 'within Spendable, short of the levy by one rho');
      final r = await _submit(b, over);
      expect(r.posted, isFalse);
      expect(r.tx, isNull);
      expect(r.remark, _levyShort(over, q.feeNanos, q.payNanos), reason: 'one plain line naming what is needed');
      _nothingBuilt(b, held, h.key);
    }, timeout: _timeout);
  }

  test('0.01 SHE: a part of it sends, the levy is quoted, and the change waits (not lost, not Spendable)', () async {
    final b = _book([cent.toInt()]);
    final amount = cent * BigInt.from(4) ~/ BigInt.from(10); // 0.004 SHE
    final r = await _submit(b, amount);
    expect(r.remark, '');
    expect(r.posted, isTrue);
    expect(b.pool.paid, [amount]);
    final levy = BigInt.from(b.pool.fees.single!);
    expect(levy >= levyFloor, isTrue);
    // The posted levy is the one-coin send's quote: priced on the 3+1 body,
    // not the floor (which the chain refuses for that body) and not the 0.001
    // SHE cap (which a coin that covers pay + cap used to be charged).
    expect(levy, BigInt.from(oneCoinLevy), reason: 'the levy a one-coin send posts');
    expect(_spendable(b), BigInt.zero, reason: 'the change is a new coin: it waits for its anchor');
    final change = b.ledger.unminedChangeNanos(b.id.address, paymentCode: b.id.paymentCode);
    expect(change, cent - amount - levy, reason: 'the change is the holding less the amount and the levy');
  }, timeout: _timeout);

  test('two small coins (0.006 + 0.004 SHE): send-all spends both in one send', () async {
    final b = _book([kUnitsPerShe * 6 ~/ 1000, kUnitsPerShe * 4 ~/ 1000]);
    _trueFigure(b, cent, 'before');
    final q = (await b.ledger.sendAllQuote(b.id.address, paymentCode: b.id.paymentCode))!;
    expect(q.payNanos + q.feeNanos, cent);
    final r = await _submit(b, q.payNanos);
    expect(r.posted, isTrue, reason: r.remark);
    expect(b.pool.paid, [q.payNanos]);
    expect(_spendable(b), BigInt.zero);
  }, timeout: _timeout);

  test('a holding of exactly the levy can send nothing: any amount is refused with the levy line', () async {
    final b = _book([oneCoinLevy]);
    _trueFigure(b, BigInt.from(oneCoinLevy), 'before');
    final r = await _submit(b, BigInt.one);
    expect(r.posted, isFalse);
    final levy = BigInt.from(estimateSendLevyUnits(inputs: 1));
    expect(r.remark, _levyShort(BigInt.one, levy, BigInt.zero), reason: 'needs 1 rho plus the levy; the most is 0');
    _nothingBuilt(b, BigInt.from(oneCoinLevy), 'levy only');
  }, timeout: _timeout);
}
