// Spendable incremental (owner card answer, 25 Nov ~14:40Z): the cases the
// GUI run (spendable_incremental_test.dart) does not reach, each at the
// in-place follow ([ShearLedger.followInPlace], as the GUI calls it) and
// each compared at every block: the figure the follow ended with equals the
// full function (recheckRestFrameSpendable) to the nano and equals what a
// send can use (plannerSelectableNanos), and the full function itself runs
// only on the first in-place block (the index is built there).
//
// Each case is the only test of one part of the index:
//  - a legacy stuck note the settle walk frees (the spent writer tells the
//    book; no lookup, no other change on that row);
//  - a spend another device made, learnt by a send's own read of the spent
//    set, then a block whose spent-set read fails (the spent mark does not
//    run: the index reads the set's own changes);
//  - a held note with no height whose commit a proven body carries in an
//    output the scan cannot open (proven in place on the row a lookup gave);
//  - a time lock that opens when the tip time passes it;
//  - a lock-debit hold, and its release when the lock's inputs land;
//  - a note on the rest frame (no owner dest), bound as the full function
//    binds it;
//  - a row replaced by a new row of the same note (the old row leaves the
//    index).
//
// The doubts (HAND-OVER 9): each is the full function on that block, and the
// figure equals it:
//  - another key (no payment code; another rest frame), and a rest frame
//    with no own dest, whose dest list is empty at every block;
//  - the index ahead of the tip or of the tip time; the spent-tag set or the
//    note book cleared under a valid index (test-only entries: every real
//    way there already drops the index);
//  - a pending fork point applied again by the reorg entry (rows above it
//    lose their height in place) and a read page that fails proofs of notes
//    on the book (verified goes in place): both leave no valid index.
//
// Short lane, no mining: real sealed notes (support/sealed_book.dart) and
// real checked headers over each new body (support/scanned_book.dart).
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_read_open.dart';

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

  /// When set, this server has a cursor. A repeat of that cursor is a delta,
  /// so the follow can keep the Spendable index. The first read is the base.
  bool speakCursor = false;
  final String _cursor = 'cases-cursor';

  @override
  Future<Map<String, dynamic>> fluxset({String? since}) async {
    if (failSet) throw const SocketException('the spent-set read failed');
    final body = servedFluxset(spendTags: tags);
    if (!speakCursor) return body;
    if (since == _cursor) {
      return <String, dynamic>{
        'ok': true,
        'spendTags': const <Object>[],
        'cursor': _cursor,
        'epoch': 1,
      };
    }
    return <String, dynamic>{
      ...body,
      'cursor': _cursor,
      'epoch': 1,
      'full': true,
    };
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

  /// A wallet of 24 one-SHE notes (and [more]) whose worker-way follow
  /// reached [tip0] + 1, as after an unlock.
  static Future<_Book> open({
    int? tip0,
    void Function(_Book b)? more,
  }) async {
    final b = _Book();
    final dir = Directory.systemTemp.createTempSync('shear-spendable-cases-');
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
    if (more != null) more(b);
    b.ledger.pinTestBook();
    b.ledger.bindHeaderStore('${dir.path}/verified-headers.json');
    final start = tip0 ?? count + ShearLedger.spendableConfirmations;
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

  /// The worker way (the same ledger, as [open] follows): a branch switch,
  /// or a body cursor below the tip, is not followed in place.
  Future<void> workerWay(String what) async {
    chain.bindClock(ledger);
    ledger.noteLiveHeight(h);
    expect(await ledger.followInPlace(restFrame: rest, paymentCode: code), isFalse, reason: '$what goes the worker way');
    for (var i = 0; i < 4 && (ledger.bookTip < h || ledger.bodyScanTo < h); i++) {
      await ledger.populateSpendableFromNodeNanos(rest, paymentCode: code);
    }
    expect(ledger.bookTip, h, reason: ledger.headerSyncError);
    expect(ledger.bodyScanTo, h, reason: ledger.bodyScanError);
  }

  /// One new block, followed in place, and the three figures compared.
  /// Returns the figure the follow ended with.
  Future<BigInt> block(String what, {void Function(int next)? serve, bool fullRun = false, void Function()? before, int flat = _flatEvals}) async {
    final evals0 = debugSpendableFollowNoteEvals;
    final fulls0 = debugSpendableFullRuns;
    (serve ?? chain.extendTo)(h + 1);
    h = chain.tip;
    chain.bindClock(ledger);
    ledger.noteLiveHeight(h);
    final inPlace = await ledger.followInPlace(restFrame: rest, paymentCode: code);
    final evals = debugSpendableFollowNoteEvals - evals0;
    final fulls = debugSpendableFullRuns - fulls0;
    // What the follow ended with, before anything else reads the book.
    final painted = ledger.debugFollowSpendableNanos;
    if (before != null) before();
    ledger.recheckRestFrameSpendableNanos(rest, paymentCode: code);
    final full = ledger.displayedSpendableNanos(rest, paymentCode: code);
    final can = planner;
    final line = '$what h=$h inPlace=$inPlace evals=$evals fullRuns=$fulls painted=$painted full=$full planner=$can '
        'book=${ledger.notes.length}/${ledger.notes.where((n) => n['spent'] == true).length}';
    lines.add(line);
    // ignore: avoid_print
    print('SPENDABLE_CASE $line');
    expect(inPlace, isTrue, reason: line);
    expect(ledger.bookTip, h, reason: '$line ${ledger.headerSyncError}');
    expect(ledger.bodyScanTo, h, reason: '$line ${ledger.bodyScanError}');
    if (painted != full) violations.add('painted != full: $line');
    if (can != full) violations.add('planner != full: $line');
    if (fulls != (fullRun ? 1 : 0)) violations.add('full function runs $fulls: $line');
    if (!fullRun && evals > flat) violations.add('evals $evals > $flat: $line');
    return painted;
  }

  void done() => expect(violations, isEmpty, reason: '${violations.join('\n')}\nall blocks:\n${lines.join('\n')}');
}

final BigInt _she = BigInt.from(kUnitsPerShe);

void main() {
  const long = Timeout(Duration(minutes: 20));
  tearDown(() => debugHeaderHashServiceInTests = false);

  test('Spendable incremental: each doubt alone is the full function, and no doubt is the index', () {
    String d({
      bool valid = true,
      bool sameKey = true,
      int tip = 40,
      int seenTip = 40,
      int? tipMs = 9000,
      int? seenTipMs = 9000,
      bool tagsCleared = false,
      bool bookCleared = false,
      bool boundIsDest = true,
    }) =>
        spendableIndexDoubt(
          valid: valid,
          sameKey: sameKey,
          tip: tip,
          seenTip: seenTip,
          tipMs: tipMs,
          seenTipMs: seenTipMs,
          tagsCleared: tagsCleared,
          bookCleared: bookCleared,
          boundIsDest: boundIsDest,
        );
    expect(d(), '', reason: 'the same tip again');
    expect(d(tip: 41, tipMs: 9500), '', reason: 'the next block');
    expect(d(tipMs: 9000, seenTipMs: null), '', reason: 'the first tip time');
    expect(d(valid: false), 'index');
    expect(d(sameKey: false), 'key');
    expect(d(tip: 39), 'tip');
    expect(d(tipMs: 8999), 'time');
    expect(d(tipMs: null), 'time', reason: 'a tip time lost');
    expect(d(tagsCleared: true), 'tags');
    expect(d(bookCleared: true), 'book');
    expect(d(boundIsDest: false), 'dest');
  });

  test('Spendable incremental: another key is the full function once, a rest frame with no own dest is the full function at every block', () async {
    final b = await _Book.open();
    final own = b.rest;
    final a = await b.block('first in place', fullRun: true);
    expect(debugSpendableLastDoubt, 'index');
    expect(a, _she * BigInt.from(24));
    await b.block('the index answers');
    expect(debugSpendableLastDoubt, '');
    // No payment code in the call: another key.
    b.code = null;
    await b.block('no payment code', fullRun: true);
    expect(debugSpendableLastDoubt, 'key');
    await b.block('the same key again');
    expect(debugSpendableLastDoubt, '');
    b.code = b.id.paymentCode;
    await b.block('the payment code is back', fullRun: true);
    expect(debugSpendableLastDoubt, 'key');
    // A rest frame that is another wallet's dest: this wallet has no money
    // dest under it, so the spend plan's dest list is empty.
    b.rest = _payee();
    await b.block('a rest frame that is not this wallet', fullRun: true);
    expect(debugSpendableLastDoubt, 'key');
    await b.block('the index answers under it');
    expect(debugSpendableLastDoubt, '');
    b.rest = own;
    final back = await b.block('the own rest frame is back', fullRun: true);
    expect(debugSpendableLastDoubt, 'key');
    expect(back, a);
    await b.block('the index answers again');
    expect(debugSpendableLastDoubt, '');
    b.done();
    // A rest frame that is not this wallet's, no dest remembered and no
    // stealth dest (a test-only entry): the wallet has no money dest, so the
    // spend plan's dest list is empty, and an empty list is every note on
    // the book. The index sums by owner dest and cannot answer that: the
    // full function. (With no money dest the follow reads no body, so the
    // tip stays; the Spendable step still runs.)
    b.rest = _payee();
    await b.block('the other rest frame again', fullRun: true);
    expect(debugSpendableLastDoubt, 'key');
    b.done();
    b.ledger.debugSpendableClear(dests: true);
    expect(b.ledger.moneyDests(b.rest, paymentCode: b.code), isEmpty);
    for (final what in const ['the dest list is empty', 'the dest list is still empty']) {
      final fulls0 = debugSpendableFullRuns;
      debugSpendableLastDoubt = '';
      b.chain.extendTo(b.h + 1);
      b.h = b.chain.tip;
      b.chain.bindClock(b.ledger);
      b.ledger.noteLiveHeight(b.h);
      expect(await b.ledger.followInPlace(restFrame: b.rest, paymentCode: b.code), isTrue, reason: what);
      final painted = b.ledger.debugFollowSpendableNanos;
      final fulls = debugSpendableFullRuns - fulls0;
      final doubt = debugSpendableLastDoubt;
      b.ledger.recheckRestFrameSpendableNanos(b.rest, paymentCode: b.code);
      final full = b.ledger.displayedSpendableNanos(b.rest, paymentCode: b.code);
      // ignore: avoid_print
      print('SPENDABLE_CASE $what h=${b.h} doubt=$doubt fullRuns=$fulls painted=$painted full=$full sync=${b.ledger.headerSyncError}');
      expect(doubt, 'dests', reason: what);
      expect(fulls, 1, reason: '$what: the full function ran');
      expect(full, a, reason: '$what: an empty dest list is every note on the book');
      expect(painted, full, reason: '$what: the figure is the full function to the nano');
    }
  }, timeout: long);

  test('Spendable incremental: an index ahead of the tip or of the tip time, and a cleared book, are the full function', () async {
    final b = await _Book.open();
    final a = await b.block('first in place', fullRun: true);
    await b.block('the index answers');
    expect(debugSpendableLastDoubt, '');
    expect(b.ledger.debugSpendableIndexValid, isTrue);
    b.ledger.debugSpendableIndexSeen(tip: b.h + 3);
    expect(await b.block('the tip is behind the index', fullRun: true), a);
    expect(debugSpendableLastDoubt, 'tip');
    await b.block('the index answers');
    expect(debugSpendableLastDoubt, '');
    b.ledger.debugSpendableIndexSeen(tipMs: bodyChainTimeAt(b.h + 3));
    expect(await b.block('the tip time is behind the index', fullRun: true), a);
    expect(debugSpendableLastDoubt, 'time');
    await b.block('the index answers');
    expect(debugSpendableLastDoubt, '');
    b.ledger.debugSpendableClear(book: true);
    expect(b.ledger.notes, isEmpty);
    final none = await b.block('the book was cleared', fullRun: true);
    expect(debugSpendableLastDoubt, 'book');
    expect(none, BigInt.zero, reason: 'no note, no figure');
    await b.block('after');
    b.done();
  }, timeout: long);

  test('Spendable incremental: a pending fork point applied again takes the rows above it out of the figure on that block', () async {
    final b = await _Book.open();
    final a = await b.block('first in place', fullRun: true);
    expect(a, _she * BigInt.from(24));
    // A reorg in the window. Its fork point stays pending (nothing here makes
    // it durable), as between a switch and the session write after it.
    final at = b.h - 1;
    b.chain.reorgFrom(at + 1, newTip: b.h + 1);
    b.h = b.chain.tip;
    await b.workerWay('a branch switch');
    await b.block('first in place after the reorg', fullRun: true);
    // A note mined on the new branch, above the fork point.
    final mined = sealedNoteOn(b.dest, b.seed, 3 * kUnitsPerShe, height: at + 1)..['bodyProven'] = true;
    b.ledger.rememberNote(mined);
    b.pool.addLive(mined, at + 1);
    final row = b.ledger.notes.firstWhere((n) => _hex(n['commit']) == _hex(mined['commit']));
    var joined = false;
    for (var k = 0; k < 40 && !joined; k++) {
      joined = await b.block('maturing $k') == _she * BigInt.from(27);
    }
    expect(joined, isTrue, reason: 'the note mined at ${at + 1} joined the figure: ${b.lines.last}');
    expect(b.ledger.debugSpendableIndexValid, isTrue);
    // The reorg entry again, at the tip: no row is above the tip and the
    // body cursor is not above it (the rewind does nothing), but the pending
    // fork point is applied again, and the rows above it lose their height.
    // Here the cursor goes down with them, so the next follow goes the
    // worker way (the full function); a row whose height came from a read
    // page above the cursor loses it with no such hand-over, so the walk
    // itself must leave no valid index.
    b.ledger.rollBackChainForTest(b.h);
    expect(row['height'], isNull, reason: 'the row above the pending fork point lost its block');
    if (b.ledger.debugSpendableIndexValid) b.violations.add('rows lost their height in place and the index is still valid');
    await b.workerWay('a body cursor below the tip');
    final after = await b.block('first in place after the fork point', fullRun: true);
    await b.block('after');
    b.done();
    expect(after, a, reason: 'the note with no block is out of the figure');
  }, timeout: long);

  test('Spendable incremental: a read page that fails the proofs of notes on the book takes them out of the figure on the next block', () async {
    final b = await _Book.open();
    final a = await b.block('first in place', fullRun: true);
    expect(a, _she * BigInt.from(24));
    await b.block('the index answers');
    expect(b.ledger.debugSpendableIndexValid, isTrue);
    b.ledger.ingestReadOpen(
      ReadBlockOpen(
        order: const [8],
        opened: const [],
        unspendable: const [UnspendableReadNote(height: 8, reason: 'proof')],
        catchingUp: false,
        deferredUntilSync: false,
        spendableNanos: 0,
        ibd: false,
        liveTip: b.h,
      ),
      blocks: const [],
      dest: b.dest,
    );
    final failed = b.ledger.notes.where((n) => n['verified'] == false).length;
    expect(failed, 3, reason: 'the three notes at height 8');
    if (b.ledger.debugSpendableIndexValid) b.violations.add('rows lost verified in place and the index is still valid');
    final after = await b.block('a read page failed three proofs', fullRun: true);
    await b.block('after');
    b.done();
    expect(after, _she * BigInt.from(21), reason: 'the three notes are out of the figure');
  }, timeout: long);

  test('Spendable incremental: a legacy stuck note the settle walk frees is back in the figure on that block', () async {
    // Design Q3: a note spent with no merge record at the upgrade (tip 2) is
    // freed once no block can carry a post from before it (tip 2 + 74) and
    // the spent set, read fresh, does not hold its tag.
    late Map<String, dynamic> stuck;
    final b = await _Book.open(
      tip0: 73,
      more: (b) {
        // The first answer is still a full replace. Later blocks are deltas,
        // which is what lets the index keep the figure the settle walk frees.
        b.pool.speakCursor = true;
        stuck = b.ledger.notes.last;
        b.ledger.markSpentLive(Map<String, dynamic>.from(stuck));
        b.ledger.noteLegacyMergeUpgrade(2);
      },
    );
    expect(b.h, 74);
    final a = await b.block('first in place', fullRun: true);
    expect(a, _she * BigInt.from(23), reason: 'the stuck note is out');
    expect(b.ledger.legacyFreedCount, 0);
    final freed = await b.block('the stuck note is freed');
    expect(b.h, 76);
    expect(b.ledger.legacyFreedCount, 1, reason: 'the settle walk freed it on this block');
    expect(freed, _she * BigInt.from(24), reason: 'and the figure of this block holds it');
    await b.block('after');
    b.done();
  }, timeout: long);

  test('Spendable incremental: a spend learnt by a send\'s own read of the spent set leaves the figure on a block whose set read fails', () async {
    late Map<String, dynamic> other;
    late Map<String, dynamic> held;
    final b = await _Book.open(more: (b) {
      // A note another device of this seed will spend.
      other = sealedNoteOn(b.dest, b.seed, kUnitsPerShe, height: 8)..['bodyProven'] = true;
      b.ledger.rememberNote(other);
      b.pool.addLive(other, 8);
    });
    final a = await b.block('first in place', fullRun: true);
    expect(a, _she * BigInt.from(25));
    final live = b.ledger.notes.firstWhere((n) => _hex(n['commit']) == _hex(other['commit']));
    final tag = (live['spendTag'] ?? '').toString();
    expect(tag, hasLength(64), reason: 'the follow stamped the note');
    // The node's spent set now holds the other device's spend. This wallet
    // reads it for a send (the send's own set read), not at a follow.
    b.pool.tags = [tag];
    final tx = await b.ledger.sendSpendableSum(
      from: b.dest,
      to: _payee(),
      nanos: she('2.5'),
      restFrame: b.rest,
      paymentCode: b.code,
      spendSeed: b.seed,
      allowPublicHttp: true,
    );
    expect(b.pool.sends, hasLength(1), reason: 'the send posted: ${tx.kind}');
    expect(live['spent'], isNot(true), reason: 'no spent mark ran: the note is out by its tag alone');
    final can = b.planner;
    final inputs = b.ledger.notes.where((n) => n['spent'] == true || n['reservedBy'] != null).length;
    expect(inputs, greaterThanOrEqualTo(3));
    expect(can, _she * BigInt.from(25 - inputs - 1), reason: 'a send can use 25 less its $inputs inputs and the note the other device spent');
    // The next block's set read fails and no body has carried a spend yet:
    // the follow's spent mark does not run.
    b.pool.failSet = true;
    final c = await b.block('the set read fails');
    expect(c, can, reason: 'the figure leaves out the note the set names');
    expect(live['spent'], isNot(true), reason: 'still no spent mark');
    // HAND-OVER 9 (c): the working spent-tag set cleared under a valid
    // index, while the set read still fails. C-548: the node named the note
    // (the send's own read), and no wallet state may raise the figure: the
    // guard puts the working set back to the node's, the mark runs, the
    // drift is logged, and this block and the next run the full function.
    b.ledger.debugSpendableClear(tags: true);
    final cleared = await b.block('the tag set was cleared', fullRun: true);
    expect(debugSpendableLastDoubt, 'index', reason: 'the drift dropped the index');
    expect(cleared, can, reason: 'the node-proven figure: a cleared working set does not bring the note back');
    final drift = b.ledger.spendableDrifts.last;
    expect(drift.path, 'tags');
    expect(drift.cached, can + _she, reason: 'the figure the cleared set alone named');
    expect(drift.node, can);
    expect(live['spent'], isTrue, reason: 'the mark ran with the guard');
    b.pool.failSet = false;
    await b.block('the set read is back', fullRun: true);
    expect(debugSpendableLastDoubt, 'drift', reason: 'the block after a drift runs the full function');
    expect(live['spent'], isTrue);
    // A proven body carries the held note's commit in an output this
    // wallet's scan cannot open (no sealed fields on the wire row): the row
    // is proven in place, and joins the figure when it matures.
    // (A note this wallet built and holds, not mined yet: no height.)
    held = sealedNoteOn(b.dest, b.seed, 2 * kUnitsPerShe);
    b.ledger.rememberNote(held);
    final heldLive = b.ledger.notes.firstWhere((n) => _hex(n['commit']) == _hex(held['commit']));
    expect(heldLive['height'], isNull);
    // One block with the note on the book and no height: the index has read
    // the row, so only the proof can bring it back.
    await b.block('the held note waits');
    await b.block('the held note is proven by its commit', serve: (n) => b.chain.addRow(n, {
          'kind': 'send',
          'vout': [
            {'commit': Uint8List.fromList((held['commit'] as List).cast<int>())},
          ],
        }));
    final at = b.h;
    expect(identical(b.ledger.notes.firstWhere((n) => _hex(n['commit']) == _hex(held['commit'])), heldLive), isTrue,
        reason: 'the row was not replaced: the scan did not open it');
    expect(heldLive['height'], at);
    expect(heldLive['bodyProven'], isTrue);
    var joined = false;
    for (var k = 0; k < 20 && !joined; k++) {
      final f = await b.block('maturing $k');
      joined = f == can + _she * BigInt.from(2);
    }
    expect(joined, isTrue, reason: 'the note proven at $at joined the figure: ${b.lines.last}');
    b.done();
  }, timeout: long);

  // Found in the 1120 green sweep (7 Dec 2026): the send above went red when its plan happened
  // to take the note the other device spent: the send learnt that spend only
  // from its own read of the spent set, then refused the whole payment
  // ('insufficient') though the rest of the book covered it. Here that note
  // is the one the plan must take first (the least-change pair), so the case
  // does not hang on which of equal notes the picker meets first.
  test("Spendable incremental: a planned note the send's own set read names spent is swapped out, and the send goes through", () async {
    late Map<String, dynamic> other;
    final b = await _Book.open(more: (b) {
      other = sealedNoteOn(b.dest, b.seed, 3 * kUnitsPerShe, height: 8)..['bodyProven'] = true;
      b.ledger.rememberNote(other);
      b.pool.addLive(other, 8);
    });
    final a = await b.block('first in place', fullRun: true);
    expect(a, _she * BigInt.from(27));
    final live = b.ledger.notes.firstWhere((n) => _hex(n['commit']) == _hex(other['commit']));
    final tag = (live['spendTag'] ?? '').toString();
    expect(tag, hasLength(64), reason: 'the follow stamped the note');
    b.pool.tags = [tag];
    final tx = await b.ledger.sendSpendableSum(
      from: b.dest,
      to: _payee(),
      nanos: she('3.5'),
      restFrame: b.rest,
      paymentCode: b.code,
      spendSeed: b.seed,
      allowPublicHttp: true,
    );
    expect(b.pool.sends, hasLength(1), reason: 'the send posted: ${tx.kind}');
    expect(live['reservedBy'], isNull, reason: 'the spent note is not an input');
    final inputs = b.ledger.notes.where((n) => n['spent'] == true || n['reservedBy'] != null).toList();
    expect(inputs.any((n) => _hex(n['commit']) == _hex(other['commit'])), isFalse);
    expect(inputs, hasLength(4), reason: 'four 1 SHE notes cover 3.5 SHE and its levy');
    expect(b.planner, _she * BigInt.from(24 - 4), reason: 'the book less the inputs and the note the other device spent');
    b.done();
  }, timeout: long);

  test('Spendable incremental: a time lock joins the figure when the tip time passes it, a lock-debit hold comes off and goes back, '
      'a note on the rest frame is bound', () async {
    late Map<String, dynamic> lock;
    late int opensAt;
    final b = await _Book.open(more: (b) {
      opensAt = 24 + ShearLedger.spendableConfirmations + 4;
      lock = sealedNoteOn(b.dest, b.seed, 5 * kUnitsPerShe, height: 1)
        ..['bodyProven'] = true
        ..['kind'] = 'lock'
        ..['unlockAtMs'] = bodyChainTimeAt(opensAt);
      b.ledger.rememberNote(lock);
      b.pool.addLive(lock, 1);
    });
    final a = await b.block('first in place', fullRun: true);
    expect(a, _she * BigInt.from(24), reason: 'the lock is closed');
    while (b.h < opensAt - 1) {
      expect(await b.block('the lock is closed'), _she * BigInt.from(24));
    }
    final opened = await b.block('the lock opens');
    expect(b.h, opensAt);
    expect(opened, _she * BigInt.from(29), reason: 'the opened lock is in the figure of the block whose time passed it');
    // A lock this wallet posted holds 2.5 SHE until its inputs land (the
    // session's lock-debit row).
    final lockTag = 'ab' * 32;
    b.ledger.restoreSessionLockDebits([
      {'pk': b.dest, 'nanos': '${5 * kUnitsPerShe ~/ 2}', 'tags': [lockTag], 'commits': const <String>[]},
    ]);
    final under = await b.block('under the lock-debit hold');
    expect(under, opened - _she * BigInt.from(5) ~/ BigInt.from(2), reason: 'the hold is off the plain notes');
    await b.block('still under the hold');
    b.pool.tags = [lockTag];
    final back = await b.block('the lock\'s inputs landed');
    expect(back, opened, reason: 'the hold is gone');
    // A note on the rest frame (no owner dest): the full function binds it to
    // the wallet's dest, and so does the follow.
    final bound = b.ledger.currentDest(b.rest, paymentCode: b.code);
    final loose = sealedNoteOn(b.dest, b.seed, 7 * kUnitsPerShe ~/ 4, height: 2)
      ..['bodyProven'] = true
      ..['address'] = b.rest
      ..['dest'] = b.rest;
    b.ledger.rememberNote(loose);
    final looseLive = b.ledger.notes.last;
    expect(looseLive['address'], b.rest);
    final withLoose = await b.block('a note on the rest frame',
        before: () => expect(looseLive['address'], bound, reason: 'the follow bound the note as the full function does'));
    expect(withLoose, opened + _she * BigInt.from(7) ~/ BigInt.from(4));
    // A read names a note the book holds: a new row takes the old row's
    // place, and the old row leaves the figure with it.
    final old = b.ledger.notes.first;
    b.ledger.rememberNote(Map<String, dynamic>.from(old));
    expect(identical(b.ledger.notes.first, old), isFalse, reason: 'the row was replaced');
    expect(await b.block('a row replaced'), withLoose, reason: 'counted once');
    await b.block('after');
    b.done();
  }, timeout: long);

  test('Spendable incremental: an index credit with no note is not the figure', () async {
    final b = await _Book.open(more: (b) => b.pool.speakCursor = true);
    final a = await b.block('the index is built', fullRun: true);
    expect(b.ledger.debugSpendableIndexValid, isTrue);
    expect(await b.block('the index matches'), a);
    b.ledger.debugSpendableIndexCredit(b.dest, _she);
    final next = await b.block('a credit with no note', fullRun: true);
    expect(next, a, reason: 'the credit is not a coin');
    b.done();
  }, timeout: long);
}
