// Send re-pick bounds (round 46, WH46-3): a send plans its coins, proves, and
// reads the node's spent set while it proves. The last check before the post
// refuses a planned coin that read names spent (the funds refusal), and the
// send plans again on the book as it now is. These cases bound that re-pick:
//  - it stops after two re-plans (three plans in all);
//  - a cancelled send is never planned again;
//  - a send that already posted a batch is never planned again (a partial
//    send, never a second payment);
//  - a refusal left by an earlier send never re-plans a later one: only the
//    refusal a send's own check threw, for a note of that very plan, can make
//    it plan again. A later send that fails for any other reason (here a post
//    that failed after the body left) is rethrown after one post, never
//    posted twice.
//
// Short lane, no mining: real sealed notes (support/sealed_book.dart) and
// real checked headers over each new body (support/scanned_book.dart), the
// harness of spendable_incremental_cases_test.dart (copied, it is private).
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';

import 'support/sealed_book.dart';
import 'support/scanned_book.dart';
import 'support/she.dart';

/// Notes the Spendable step may evaluate on a block that is not the first.
const _flatEvals = 16;

class _Pool extends SealedNotePool {
  final List<Map<String, dynamic>> sends = [];

  /// The spent set this node serves, and whether its read fails.
  List<Object> tags = const <Object>[];
  bool failSet = false;

  /// Called at every spent-set read, before the answer is built: a case
  /// makes the node learn a spend here (it adds to [tags]). The wallet's read
  /// swallows a throw, so this only records; the case asserts afterwards.
  void Function()? onRead;

  /// When set, every post throws after the body was recorded: the body left
  /// the wallet and the reply was lost.
  bool failSend = false;

  @override
  Future<Map<String, dynamic>> fluxset({String? since}) async {
    if (failSet) throw const SocketException('the spent-set read failed');
    onRead?.call();
    return servedFluxset(spendTags: tags);
  }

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
    sends.add(body);
    if (failSend) throw const SocketException('the post failed after the body left');
    return {'ok': true, 'tx': {'id': 'tx-${sends.length}', 'from': from, 'to': to, 'nanos': nanosWire, 'kind': kind ?? 'send'}};
  }
}

String _payee() {
  final payee = createIdentity();
  return (ShearLedger()..bindIdentity(payee)).allocateReceiveDest(payee.address, paymentCode: payee.paymentCode);
}

String _hex(Object? bytes) => (bytes as List).cast<int>().map((x) => x.toRadixString(16).padLeft(2, '0')).join();

class _Book {
  late final ShearIdentity id;
  late final Uint8List seed;
  late final _Pool pool;
  late final ShearLedger ledger;
  late final BodyChain chain;
  late final String dest;
  late String rest;
  String? code;
  int h = 0;
  final List<String> lines = [];
  final List<String> violations = [];

  /// A wallet of 24 one-SHE notes whose worker-way follow reached the tip
  /// + 1, as after an unlock.
  static Future<_Book> open() async {
    final b = _Book();
    final dir = Directory.systemTemp.createTempSync('shear-send-repick-');
    addTearDown(() => dir.deleteSync(recursive: true));
    b.id = createIdentity();
    b.seed = seedOf(b.id);
    b.pool = _Pool();
    b.rest = b.id.address;
    b.ledger = ShearLedger(pool: b.pool)..bindIdentity(b.id);
    b.ledger.spendSeed = b.seed;
    b.code = b.id.paymentCode;
    b.dest = b.ledger.allocateReceiveDest(b.id.address, paymentCode: b.id.paymentCode);
    b.pool.follow = b.ledger;
    b.ledger.autoConsolidate = false;
    // Below the test book's pin (height 11), under one FS-1 anchor.
    const count = 24;
    for (var i = 0; i < count; i++) {
      final at = 1 + (i % 8);
      final note = sealedNoteOn(b.dest, b.seed, kUnitsPerShe, height: at)..['bodyProven'] = true;
      b.ledger.rememberNote(note);
      b.pool.addLive(note, at);
    }
    b.ledger.pinTestBook();
    b.ledger.bindHeaderStore('${dir.path}/verified-headers.json');
    final start = count + ShearLedger.spendableConfirmations;
    b.ledger.noteLiveHeight(start);
    b.ledger.settleTo(start);
    b.ledger.scanToTip();
    b.ledger.recheckRestFrameSpendableNanos(b.rest, paymentCode: b.code);
    b.chain = BodyChain(tip: b.ledger.bookTip);
    b.pool.bodyChain = b.chain;
    debugHeaderHashServiceInTests = true;
    b.h = b.chain.tip + 1;
    b.chain.extendTo(b.h);
    b.chain.bindClock(b.ledger);
    b.ledger.noteLiveHeight(b.h);
    for (var i = 0; i < 4 && (b.ledger.bookTip < b.h || b.ledger.bodyScanTo < b.h); i++) {
      await b.ledger.populateSpendableFromNodeNanos(b.rest, paymentCode: b.code);
    }
    expect(b.ledger.bookTip, b.h, reason: b.ledger.headerSyncError);
    expect(b.ledger.bodyScanTo, b.h, reason: b.ledger.bodyScanError);
    return b;
  }

  BigInt get planner => ledger.plannerSelectableNanos(rest, paymentCode: code);

  BigInt get shown {
    ledger.recheckRestFrameSpendableNanos(rest, paymentCode: code);
    return ledger.displayedSpendableNanos(rest, paymentCode: code);
  }

  /// One new block, followed in place, and the three figures compared.
  /// Returns the figure the follow ended with.
  Future<BigInt> block(String what, {bool fullRun = false, int flat = _flatEvals}) async {
    final evals0 = debugSpendableFollowNoteEvals;
    final fulls0 = debugSpendableFullRuns;
    chain.extendTo(h + 1);
    h = chain.tip;
    chain.bindClock(ledger);
    ledger.noteLiveHeight(h);
    final inPlace = await ledger.followInPlace(restFrame: rest, paymentCode: code);
    final evals = debugSpendableFollowNoteEvals - evals0;
    final fulls = debugSpendableFullRuns - fulls0;
    final painted = ledger.debugFollowSpendableNanos;
    ledger.recheckRestFrameSpendableNanos(rest, paymentCode: code);
    final full = ledger.displayedSpendableNanos(rest, paymentCode: code);
    final can = planner;
    final line = '$what h=$h inPlace=$inPlace evals=$evals fullRuns=$fulls painted=$painted full=$full planner=$can '
        'book=${ledger.notes.length}/${ledger.notes.where((n) => n['spent'] == true).length}';
    lines.add(line);
    // ignore: avoid_print
    print('SEND_REPICK $line');
    expect(inPlace, isTrue, reason: line);
    expect(ledger.bookTip, h, reason: '$line ${ledger.headerSyncError}');
    expect(ledger.bodyScanTo, h, reason: '$line ${ledger.bodyScanError}');
    if (painted != full) violations.add('painted != full: $line');
    if (can != full) violations.add('planner != full: $line');
    if (fulls != (fullRun ? 1 : 0)) violations.add('full function runs $fulls: $line');
    if (!fullRun && evals > flat) violations.add('evals $evals > $flat: $line');
    return painted;
  }

  /// One new block whose follow re-reads the node's spent set (a whole
  /// answer: a tag the node no longer names, and no proven body carries,
  /// leaves the working set), in place or else the worker way. Only the tips
  /// are asserted: the case asserts what it needs of the book.
  Future<void> follow(String what) async {
    chain.extendTo(h + 1);
    h = chain.tip;
    chain.bindClock(ledger);
    ledger.noteLiveHeight(h);
    if (!await ledger.followInPlace(restFrame: rest, paymentCode: code)) {
      for (var i = 0; i < 4 && (ledger.bookTip < h || ledger.bodyScanTo < h); i++) {
        await ledger.populateSpendableFromNodeNanos(rest, paymentCode: code);
      }
    }
    expect(ledger.bookTip, h, reason: '$what ${ledger.headerSyncError}');
    expect(ledger.bodyScanTo, h, reason: '$what ${ledger.bodyScanError}');
    ledger.recheckRestFrameSpendableNanos(rest, paymentCode: code);
  }

  void done() => expect(violations, isEmpty, reason: '${violations.join('\n')}\nall blocks:\n${lines.join('\n')}');
}

final BigInt _she = BigInt.from(kUnitsPerShe);

String _tagOf(Map<String, dynamic> n) => (n['spendTag'] ?? '').toString().toLowerCase();

Map<String, dynamic> _rowOf(_Book b, Map<String, dynamic> n) =>
    b.ledger.notes.firstWhere((x) => _hex(x['commit']) == _hex(n['commit']));

/// A note a send holds now (from its plan to its post), not yet spent.
bool _sendHeld(Map<String, dynamic> n) =>
    n['spent'] != true && (n['reservedBy'] ?? '').toString().startsWith('send-hold:');

/// The node's spent set learns the spend of one note a send holds now
/// (another device of this seed spent it). Returns that row, or null when no
/// send holds a note the set does not name yet.
Map<String, dynamic>? _revealHeld(_Book b) {
  for (final n in b.ledger.notes) {
    if (!_sendHeld(n)) continue;
    final tag = _tagOf(n);
    if (tag.length != 64 || b.pool.tags.contains(tag)) continue;
    b.pool.tags = <Object>[...b.pool.tags, tag];
    return n;
  }
  return null;
}

Future<ShearTx> _send(_Book b, BigInt nanos, {SendProgress? progress}) => b.ledger.sendSpendableSum(
      from: b.dest,
      to: _payee(),
      nanos: nanos,
      restFrame: b.rest,
      paymentCode: b.code,
      spendSeed: b.seed,
      allowPublicHttp: true,
      progress: progress,
    );

/// A book of 24 one-SHE notes followed in place once, every note stamped.
Future<_Book> _ready() async {
  final b = await _Book.open();
  final a = await b.block('first in place', fullRun: true);
  expect(a, _she * BigInt.from(24));
  for (final n in b.ledger.notes) {
    expect(_tagOf(n), hasLength(64), reason: 'the follow stamped every note');
  }
  b.done();
  return b;
}

void _noHolds(_Book b, String what) => expect(b.ledger.notes.where((n) => n['reservedBy'] != null), isEmpty,
    reason: '$what: the send freed every note it held');

typedef _Partial = ({Object? err, Map<String, dynamic>? refused, int heldAtReveal, int heldReads, int plans});

/// A payment that needs two batches (more inputs than [kMaxInputsPerSend]).
/// Batch 1 posts; at batch 2's own read of the spent set the node names one
/// of batch 2's notes spent, and the last check before its post refuses it.
Future<_Partial> _partialSend(_Book b) async {
  var plans = 0;
  var heldReads = 0;
  var heldAtReveal = 0;
  Map<String, dynamic>? refused;
  debugAfterSpendPlan = () => plans++;
  b.pool.onRead = () {
    final held = b.ledger.notes.where(_sendHeld).toList();
    if (held.isEmpty) return;
    heldReads++;
    // Read 1 is batch 1's (batches 1 and 2 held); read 2 is batch 2's, after
    // batch 1 posted (only batch 2 held).
    if (heldReads != 2) return;
    heldAtReveal = held.length;
    refused = _revealHeld(b);
  };
  Object? err;
  try {
    await _send(b, _she * BigInt.from(kMaxInputsPerSend + 2));
  } catch (e) {
    err = e;
  }
  b.pool.onRead = null;
  debugAfterSpendPlan = null;
  return (err: err, refused: refused, heldAtReveal: heldAtReveal, heldReads: heldReads, plans: plans);
}

void _expectPartial(_Book b, _Partial p) {
  expect(p.heldReads, 2, reason: 'batch 1 and batch 2 each read the spent set while held');
  expect(p.heldAtReveal, greaterThanOrEqualTo(2),
      reason: 'batch 2 is a many-note batch, whose last check comes after its own read of the set');
  expect(p.refused, isNotNull, reason: 'the node named a batch-2 note spent at batch 2\'s read');
  expect(p.err, isA<PartialSendError>(), reason: 'batch 1 was accepted: a partial send, never "not sent": ${p.err}');
  final partial = p.err as PartialSendError;
  expect(partial.txs, 1, reason: 'one batch was accepted');
  expect(partial.cause, isA<StateError>(), reason: 'batch 2 ended on the funds refusal: ${partial.cause}');
  expect(p.plans, 1, reason: 'a send that already posted a batch is never planned again');
  expect(b.pool.sends, hasLength(1), reason: 'only batch 1 left the wallet: a re-plan would post the payment again');
  _noHolds(b, 'the partial send');
  expect(p.refused!['spent'], isNot(true), reason: 'no spent mark ran: the refused note is out by the node\'s tag alone');
}

void main() {
  const long = Timeout(Duration(minutes: 20));
  tearDown(() {
    debugHeaderHashServiceInTests = false;
    resetMultiBatchGapProbe();
  });

  test('r46c FUX N-2: the re-pick phase has its own progress line', () {
    final p = SendProgress()..bump(phase: 'repick', done: 0, total: 1);
    expect(sendPhaseLabel(p), 'A coin was spent elsewhere. Picking again…');
    expect(sendPhaseLabel(SendProgress()), 'Selecting notes…');
  });

  test('Send re-pick: the re-pick stops after two', () async {
    final b = await _ready();
    final before = b.planner;
    expect(before, _she * BigInt.from(24));
    var plans = 0;
    final revealed = <Map<String, dynamic>>[];
    debugAfterSpendPlan = () => plans++;
    // At each read of the set while the send holds its plan, the node names
    // one more planned note spent: every plan loses a note at its own read.
    b.pool.onRead = () {
      final r = _revealHeld(b);
      if (r != null) revealed.add(r);
    };
    // r46c FUX N-2: the progress line says why the send starts over.
    final p = SendProgress();
    final picks = <String>[];
    final lines = <String>[];
    p.onChange = () {
      if (p.phase != 'select' && p.phase != 'repick') return;
      picks.add(p.phase);
      lines.add(sendPhaseLabel(p));
    };
    Object? err;
    try {
      await _send(b, she('2.5'), progress: p);
    } catch (e) {
      err = e;
    }
    b.pool.onRead = null;
    expect(err, isA<StateError>().having((e) => e.message, 'message', 'insufficient'),
        reason: 'the third refusal before the post is rethrown as the funds refusal: $err');
    expect(picks, ['select', 'repick', 'repick'],
        reason: 'a re-plan went back to the first pick\'s phase, with nothing saying why: $picks');
    expect(lines, ['Selecting notes…', 'A coin was spent elsewhere. Picking again…', 'A coin was spent elsewhere. Picking again…']);
    expect(plans, 3, reason: 'the first plan and two re-plans, never a fourth');
    expect(revealed, hasLength(3), reason: 'each plan reached its own read of the set');
    expect(b.pool.sends, isEmpty, reason: 'no post reached the node');
    _noHolds(b, 'the refused send');
    for (final r in revealed) {
      expect(r['spent'], isNot(true), reason: 'no spent mark ran');
      expect(b.ledger.usableNote(r), isFalse, reason: 'the node named it spent');
    }
    expect(b.planner, before - _she * BigInt.from(3), reason: 'Spendable less the three notes the node named, nothing else');
    expect(b.shown, b.planner, reason: 'Spendable equals what a send can use');
  }, timeout: long);

  test('Send re-pick: a cancelled send is never planned again', () async {
    final b = await _ready();
    final before = b.planner;
    var plans = 0;
    final revealed = <Map<String, dynamic>>[];
    final p = SendProgress();
    debugAfterSpendPlan = () => plans++;
    // At the send's own read of the set the user cancels, and the same read
    // names a planned note spent: the cancel must end the send there, not a
    // refusal that plans again.
    b.pool.onRead = () {
      if (p.cancelRequested) return;
      final r = _revealHeld(b);
      if (r == null) return;
      revealed.add(r);
      p.cancel();
    };
    Object? err;
    try {
      await _send(b, she('2.5'), progress: p);
    } catch (e) {
      err = e;
    }
    b.pool.onRead = null;
    expect(revealed, hasLength(1), reason: 'the cancel came at the send\'s own read of the set');
    expect(err, isA<StateError>().having((e) => e.message, 'message', 'send_cancelled'),
        reason: 'the cancel is rethrown: $err');
    expect(plans, 1, reason: 'a cancelled send is never planned again');
    expect(b.pool.sends, isEmpty, reason: 'no post reached the node');
    _noHolds(b, 'the cancelled send');
    expect(b.planner, before - _she, reason: 'Spendable less the one note the node named, nothing else');
  }, timeout: long);

  test('Send re-pick: a send that already posted a batch is never planned again', () async {
    final b = await _ready();
    final before = b.planner;
    final p = await _partialSend(b);
    _expectPartial(b, p);
    final spent = b.ledger.notes.where((n) => n['spent'] == true).length;
    expect(spent, greaterThanOrEqualTo(2), reason: 'batch 1\'s inputs are spent');
    expect(b.planner, before - _she * BigInt.from(spent + 1),
        reason: 'Spendable less batch 1\'s inputs and the note the node named, nothing else');
  }, timeout: long);

  // RED at 2f47d0ec, which keeps a ledger-wide identity Set of refused notes,
  // filled at the refusal and taken out only when a send that is still
  // allowed to plan again asks about it. The partial send above never asks
  // (it throws PartialSendError), so its mark stays; a later send that holds
  // that note and fails for any other reason then plans again and posts the
  // payment twice.
  test('Send re-pick: a refusal left by an earlier send never re-plans a later one', () async {
    final b = await _ready();
    final originals = [...b.ledger.notes];
    // 1. The partial send: batch 2's note R is refused before its post.
    final p = await _partialSend(b);
    _expectPartial(b, p);
    final refused = p.refused!;
    // 2. R is spendable again: the node's set no longer names it (it was
    //    only ever the node's tag, never a proven body's, so the C-548 guard
    //    does not keep it), and a follow re-reads the whole set. The node
    //    names every other free note spent except two, so the next payment
    //    must take R.
    final free = [
      for (final n in originals)
        if (_rowOf(b, n)['spent'] != true && _hex(n['commit']) != _hex(refused['commit'])) _rowOf(b, n),
    ];
    expect(free.length, greaterThanOrEqualTo(2), reason: 'two free notes besides R');
    b.pool.tags = <Object>[for (final n in free.skip(2)) _tagOf(n)];
    await b.follow('the node no longer names R');
    final row = _rowOf(b, refused);
    expect(identical(row, refused), isTrue,
        reason: 'the row the earlier refusal named is the row the next send plans');
    expect(row['spent'], isNot(true));
    expect(b.ledger.usableNote(row), isTrue, reason: 'R is Spendable again');
    expect(b.planner, _she * BigInt.from(3), reason: 'R and the two notes the node does not name');
    // 3. A new send takes R and its post fails after the body left.
    var plans = 0;
    final heldAtPost = <bool>[];
    debugAfterSpendPlan = () => plans++;
    debugBeforeSendPost = () async => heldAtPost.add(row['reservedBy'] != null);
    b.pool.failSend = true;
    final sends0 = b.pool.sends.length;
    Object? err;
    try {
      await _send(b, she('2.5'));
    } catch (e) {
      err = e;
    }
    expect(heldAtPost, isNotEmpty, reason: 'the new send reached its post');
    expect(heldAtPost.first, isTrue, reason: 'the new send planned R');
    expect(err, isA<SocketException>(), reason: 'the failed post is rethrown: $err');
    expect(plans, 1, reason: 'a post that may have reached the node is never planned again, '
        'whatever an earlier send refused');
    expect(b.pool.sends.length - sends0, 1, reason: 'one post: a re-plan would post again and could pay twice');
    _noHolds(b, 'the failed send');
  }, timeout: long);
}
