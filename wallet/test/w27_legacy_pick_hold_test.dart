// W27 (Supply P3-2) and W35 (CA P2-2): the legacy one-note pick of
// ShearLedger.send (a send with no planned note) reads the Spendable pool and
// holds the note it picked while it proves and posts, as the planner's sends
// do: Spendable and the planner leave it out, no other spender can take it,
// and a refusal or a failure frees it.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_fs1.dart' show kFs1AnchorQuantum;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_levy.dart' show levyNanos;

import 'support/sealed_book.dart';
import 'support/scanned_book.dart';
import 'support/she.dart';

/// Records every Flow send and accepts it. Nothing reaches the network.
class _GapPool extends SealedNotePool {
  final List<Map<String, dynamic>> sends = [];

  /// The node's answer to the nth send (1-based); null accepts it.
  Map<String, dynamic>? Function(int nth)? answer;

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
    final body = walletSendBody(
      from: from, to: to, memoCt: memoCt, open: open, sig: sig, portalOpen: portalOpen, kind: kind,
      programId: programId, choice: choice, currentEpoch: currentEpoch, epochStartMs: epochStartMs, change: change,
      spendPub: spendPub, ephPub: ephPub, vin: vin, vout: vout, excess: excess, admitProof: admitProof,
      admitProofs: admitProofs, spendTag: spendTag, fee: fee, paintedOwedNanos: paintedOwedNanos, nanosWire: nanosWire,
      id: id, withdrawNonce: withdrawNonce, portalId: portalId, payoutPortalId: payoutPortalId, fs1: fs1, anchor: anchor,
      lockAuth: lockAuth, ownerPub: ownerPub, vaultLockNote: vaultLockNote,
    );
    lastSendBase = null;
    lastSendWalkThrew = false;
    sends.add(body);
    final refused = answer?.call(sends.length);
    if (refused != null) return refused;
    lastSendBase = baseUrl;
    return {'ok': true, 'tx': {'id': 'tx-${sends.length}', 'from': from, 'to': to, 'nanos': nanosWire, 'kind': kind ?? 'send'}};
  }
}

typedef _Book = ({ShearLedger ledger, ShearIdentity id, Uint8List seed, _GapPool pool, String dest});

/// A book of real sealed notes, in this order, all spendable at the tip.
_Book _book(List<int> nanosEach) {
  final id = createIdentity();
  final seed = seedOf(id);
  final pool = _GapPool();
  final ledger = ShearLedger(pool: pool)..bindIdentity(id);
  pool.follow = ledger;
  ledger.spendSeed = seed;
  ledger.autoConsolidate = false;
  final dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
  final count = nanosEach.length;
  final top = (count ~/ kFs1AnchorQuantum) * kFs1AnchorQuantum;
  expect(top, greaterThanOrEqualTo(1), reason: 'a book of at least one quantum');
  for (var i = 0; i < count; i++) {
    final at = 1 + i <= top ? 1 + i : top;
    final note = sealedNoteOn(dest, seed, nanosEach[i], height: at);
    ledger.rememberNote(note);
    pool.addLive(note, at);
  }
  final tip = count + ShearLedger.spendableConfirmations;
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

/// The legacy path: ShearLedger.send with no planned note, so it picks one.
Future<ShearTx> _legacySend(_Book b, BigInt nanos) => b.ledger.send(
      from: b.dest,
      to: _payee(),
      nanos: nanos,
      restFrame: b.id.address,
      paymentCode: b.id.paymentCode,
      spendSeed: b.seed,
      allowPublicHttp: true,
    );

bool _same(Object? a, Object? b) {
  if (a is! Uint8List || b is! Uint8List || a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

Map<String, dynamic> _rowOf(_Book b, Object? commit) => b.ledger.notes.firstWhere((x) => _same(x['commit'], commit));

int _nanosOf(Map<String, dynamic> n) => (n['nanos'] as num).toInt();

BigInt _shown(_Book b) => b.ledger.displayedSpendableNanos(b.id.address, paymentCode: b.id.paymentCode);
BigInt _planner(_Book b) => b.ledger.plannerSelectableNanos(b.id.address, paymentCode: b.id.paymentCode);

void main() {
  tearDown(resetMultiBatchGapProbe);

  const whole = 5 * kUnitsPerShe;
  const small = kUnitsPerShe ~/ 10;
  List<int> book() => [whole, for (var i = 0; i < 7; i++) small];
  const total = whole + 7 * small;

  test('W27: the legacy pick holds its note while it proves and posts; Spendable and the planner leave it out', () async {
    final b = _book(book());
    final picked = b.ledger.notes.firstWhere((n) => _nanosOf(n) == whole)['commit'];
    expect(_shown(b), BigInt.from(total));
    Object? heldAtPost;
    BigInt? shownAtPost;
    BigInt? plannerAtPost;
    debugBeforeSendPost = () async {
      heldAtPost = _rowOf(b, picked)['reservedBy'];
      shownAtPost = _shown(b);
      plannerAtPost = _planner(b);
    };
    await _legacySend(b, she('1'));
    expect(b.pool.sends, hasLength(1));
    expect(heldAtPost, isNotNull, reason: 'the picked note is held while its send proves and posts');
    expect(shownAtPost, BigInt.from(total - whole), reason: 'Spendable leaves the note in flight out');
    expect(plannerAtPost, BigInt.from(total - whole), reason: 'a send planned meanwhile cannot take the note in flight');
    expect(_rowOf(b, picked)['spent'], isTrue, reason: 'the accepted send spent its note');
    expect(b.ledger.notes.where((n) => n['reservedBy'] != null), isEmpty, reason: 'nothing stays held after the post');
  }, timeout: const Timeout(Duration(minutes: 8)));

  test('W27: a refused legacy post frees the note it held', () async {
    final b = _book(book());
    final picked = b.ledger.notes.firstWhere((n) => _nanosOf(n) == whole)['commit'];
    Object? heldAtPost;
    debugBeforeSendPost = () async {
      heldAtPost = _rowOf(b, picked)['reservedBy'];
    };
    b.pool.answer = (nth) => {'ok': false, 'reason': 'mempool_full'};
    await expectLater(_legacySend(b, she('1')), throwsA(anything));
    expect(heldAtPost, isNotNull, reason: 'held while it posted');
    expect(b.ledger.notes.where((n) => n['reservedBy'] != null), isEmpty, reason: 'a refusal frees the held note');
    expect(_rowOf(b, picked)['spent'], isNot(true));
    expect(_shown(b), BigInt.from(total), reason: 'the freed note is Spendable again');
  }, timeout: const Timeout(Duration(minutes: 8)));

  test('W35: the legacy pick reads the Spendable pool: a note the hold peels below the pay and levy is not picked', () async {
    // CA P2-2. The stake hold peels the smallest notes first, then part of
    // the large one: its free slice is the whole of Spendable, enough for the
    // pay but not the pay and its levy. No note of the pool covers the send;
    // a pick that walks the book by note size would take the held note.
    final b = _book(book());
    const pay = kUnitsPerShe;
    final free = pay + levyNanos(pay) ~/ 2;
    b.ledger.setReserveHeldUnits(b.dest, BigInt.from(total - free));
    expect(_shown(b), BigInt.from(free));
    await expectLater(
      _legacySend(b, BigInt.from(pay)),
      throwsA(isA<StateError>().having((e) => e.message, 'message', 'no_note')),
    );
    expect(b.pool.sends, isEmpty, reason: 'no note of the pool covers the pay and the levy');
    expect(b.ledger.notes.where((n) => n['spent'] == true), isEmpty);
    expect(_shown(b), BigInt.from(free));
  }, timeout: const Timeout(Duration(minutes: 8)));
}
