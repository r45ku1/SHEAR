// R130 inter-batch gap, seen through real multi-batch sends and merges:
// what the screen is told during the gap, Cancel in the gap, no gap after
// the last batch, and the later batches' notes held from plan time so
// Spendable and every other spender (a vault lock) leave them alone.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart' show flowPhaseLabel;
import 'package:shear_wallet/shear_fs1.dart' show kFs1AnchorQuantum;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_vault_reward.dart' show kPiSheNanos;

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
  // R01c: this book stands for a wallet whose scan reached the tip.
  ledger.scanToTip();
  ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
  return (ledger: ledger, id: id, seed: seed, pool: pool, dest: dest);
}

String _payee() {
  final payee = createIdentity();
  return (ShearLedger()..bindIdentity(payee)).allocateReceiveDest(payee.address, paymentCode: payee.paymentCode);
}

Future<ShearTx> _send(_Book b, BigInt nanos, SendProgress p) => b.ledger.sendSpendableSum(
      from: b.dest,
      to: _payee(),
      nanos: nanos,
      restFrame: b.id.address,
      paymentCode: b.id.paymentCode,
      spendSeed: b.seed,
      allowPublicHttp: true,
      progress: p,
    );

int _nanosOf(Map<String, dynamic> n) => (n['nanos'] as num).toInt();

final int _sheN = kUnitsPerShe;

void main() {
  tearDown(resetMultiBatchGapProbe);

  // Eight large notes make batch 1, two middle notes make batch 2, and six
  // small notes stay free. The batch-2 notes sit before the free ones in the
  // book, so a picker that walks the book meets them first.
  final big = she('1.2').toInt();
  final mid = she('1.1').toInt();
  final small = _sheN;
  // A one-batch payment from [big, big, big, small x 6] whose plan is the
  // three big notes (and one small): least change (owner, 6 Dec 2026) keeps
  // a wallet_pad count of 4, and only 3 x 1.2 + 1.0 = 4.6 SHE reaches 4.5
  // SHE (two of each make 4.4). At 3.3 SHE the plan was four small notes,
  // which never touched the notes these cases watch.
  final bigsPay = BigInt.from(3 * big + small) - she('0.1');
  List<int> twoBatchBook() => [
        for (var i = 0; i < kMaxInputsPerSend; i++) big,
        mid,
        mid,
        for (var i = 0; i < 6; i++) small,
      ];
  final twoBatchAmount = BigInt.from(kMaxInputsPerSend * big + 2 * mid) - she('0.3');

  test('a 2-batch send: the gap names batch 1 of 2, waits once, and holds the batch-2 notes out of Spendable',
      () async {
    final b = _book(twoBatchBook());
    final batch2 = [for (final n in b.ledger.notes) if (_nanosOf(n) == mid) n];
    expect(batch2, hasLength(2));
    final p = SendProgress();
    final at = <String>[];
    BigInt? shown, planner;
    BigInt? total;
    final batch2Usable = <bool>[];
    debugProbeMultiBatchGaps = true;
    debugOnMultiBatchGap = (got, ms) async {
      at.add('${p.phase} ${p.done}/${p.total} ${flowPhaseLabel(p)}');
      shown = b.ledger.displayedSpendableNanos(b.id.address, paymentCode: b.id.paymentCode);
      planner = b.ledger.plannerSelectableNanos(b.id.address, paymentCode: b.id.paymentCode);
      total = b.ledger.spendableOwnedNanos(b.id.address, paymentCode: b.id.paymentCode) +
          b.ledger.pendingNanos(b.id.address, paymentCode: b.id.paymentCode);
      for (final n in batch2) {
        batch2Usable.add(b.ledger.usableNote(b.ledger.notes.firstWhere((x) => _same(x['commit'], n['commit']))));
      }
    };
    await _send(b, twoBatchAmount, p);
    expect(b.pool.sends, hasLength(2), reason: 'two batches posted');
    expect(debugMultiBatchGapsMs, hasLength(1), reason: 'N batches wait N-1 gaps; none after the last');
    expect(at, hasLength(1));
    expect(at.single, startsWith('wait 1/2 Sent batch 1 of 2. Next batch in about '),
        reason: 'the gap showed: ${at.single}');
    expect(batch2Usable, [false, false], reason: 'a later batch\'s notes are held while it waits');
    expect(shown, BigInt.from(6 * small), reason: 'Spendable is the six free notes, not the batch-2 notes');
    expect(planner, shown, reason: 'Spendable equals what a send can use');
    expect(total, greaterThanOrEqualTo(BigInt.from(6 * small + 2 * mid)),
        reason: 'the held notes are this wallet\'s coins in flight: Pending, so the total does not dip');
    expect(b.ledger.notes.where((n) => n['reservedBy'] != null), isEmpty, reason: 'nothing stays held after the send');
  }, timeout: const Timeout(Duration(minutes: 8)));

  test('a 3-batch send waits exactly 2 gaps, each naming the batches sent', () async {
    final b = _book([
      for (var i = 0; i < 2 * kMaxInputsPerSend; i++) big,
      mid,
      mid,
      for (var i = 0; i < 6; i++) small,
    ]);
    final p = SendProgress();
    final at = <String>[];
    debugProbeMultiBatchGaps = true;
    debugOnMultiBatchGap = (got, ms) async => at.add('${p.phase} ${p.done}/${p.total}');
    await _send(b, BigInt.from(2 * kMaxInputsPerSend * big) + she('0.3'), p);
    expect(b.pool.sends, hasLength(3));
    expect(debugMultiBatchGapsMs, hasLength(2), reason: 'gaps were $debugMultiBatchGapsMs');
    expect(at, ['wait 1/3', 'wait 2/3']);
  }, timeout: const Timeout(Duration(minutes: 8)));

  test('a vault lock started in the gap does not take a batch-2 note, and the send ends whole', () async {
    final b = _book(twoBatchBook());
    final batch2Commits = [for (final n in b.ledger.notes) if (_nanosOf(n) == mid) n['commit']];
    final p = SendProgress();
    final lockTook = <bool>[];
    var gaps = 0;
    debugOnMultiBatchGap = (got, ms) async {
      gaps++;
      if (gaps > 1) return;
      await b.ledger.send(
        from: b.dest,
        to: b.dest,
        nanos: BigInt.from(kPiSheNanos),
        kind: 'lock',
        lockEpoch: 0,
        restFrame: b.id.address,
        paymentCode: b.id.paymentCode,
        spendSeed: b.seed,
        allowPublicHttp: true,
      );
      for (final c in batch2Commits) {
        final row = b.ledger.notes.firstWhere((x) => _same(x['commit'], c));
        lockTook.add(row['spent'] == true);
      }
    };
    await _send(b, twoBatchAmount, p);
    expect(b.pool.posts, hasLength(1), reason: 'the lock posted');
    expect(lockTook, [false, false], reason: 'the lock funded from free notes, not the batch-2 notes');
    expect(b.pool.sends, hasLength(2), reason: 'both batches posted');
  }, timeout: const Timeout(Duration(minutes: 8)));

  test('Cancel in the gap ends the send as a partial send within one second and frees the held notes', () async {
    final b = _book(twoBatchBook());
    final p = SendProgress();
    final sw = Stopwatch();
    debugMultiBatchGapRealWait = true;
    debugOnMultiBatchGap = (got, ms) async {
      Future<void>.delayed(const Duration(milliseconds: 200), () {
        sw.start();
        p.cancel();
      });
    };
    Object? err;
    final send = _send(b, twoBatchAmount, p).then<Object?>((_) => 'sent', onError: (Object e) => err = e);
    // Proving batch 1 takes a while; the clock starts at Cancel.
    while (!sw.isRunning) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    final first = await Future.any<Object?>([
      send,
      Future<Object?>.delayed(const Duration(seconds: 2), () => 'still waiting'),
    ]);
    expect(first, isNot('still waiting'), reason: 'Cancel did not end the gap');
    expect(sw.elapsedMilliseconds, lessThan(1000));
    expect(err, isA<PartialSendError>());
    expect((err as PartialSendError).txs, 1);
    expect(b.pool.sends, hasLength(1));
    expect(b.ledger.notes.where((n) => n['reservedBy'] != null), isEmpty, reason: 'a cancelled send frees its held notes');
    for (final n in b.ledger.notes.where((x) => _nanosOf(x) == mid)) {
      expect(b.ledger.usableNote(n), isTrue, reason: 'the batch-2 notes are Spendable again');
    }
  }, timeout: const Timeout(Duration(minutes: 8)));

  test('a follow adopted in the gap keeps the batch-2 notes held', () async {
    final b = _book(twoBatchBook());
    final batch2Commits = [for (final n in b.ledger.notes) if (_nanosOf(n) == mid) n['commit']];
    final p = SendProgress();
    final heldAfterAdopt = <bool>[];
    BigInt? shown;
    debugOnMultiBatchGap = (got, ms) async {
      await b.ledger.adoptCreditFollow(
          b.ledger.exportCreditFollow(restFrame: b.id.address, paymentCode: b.id.paymentCode, full: true));
      for (final c in batch2Commits) {
        final row = b.ledger.notes.firstWhere((x) => _same(x['commit'], c));
        heldAfterAdopt.add(!b.ledger.usableNote(row));
      }
      shown = b.ledger.displayedSpendableNanos(b.id.address, paymentCode: b.id.paymentCode);
    };
    await _send(b, twoBatchAmount, p);
    expect(heldAfterAdopt, [true, true], reason: 'an adopt frees only reservations nothing live names');
    expect(shown, BigInt.from(6 * small));
    expect(b.pool.sends, hasLength(2));
    expect(b.ledger.notes.where((n) => n['reservedBy'] != null), isEmpty);
  }, timeout: const Timeout(Duration(minutes: 8)));

  // A vault lock run while the send waits to post: it walks the book in
  // order, so it meets the send's notes first unless they are held.
  Future<void> lockNow(_Book b) => b.ledger.send(
        from: b.dest,
        to: b.dest,
        nanos: BigInt.from(kPiSheNanos),
        kind: 'lock',
        lockEpoch: 0,
        restFrame: b.id.address,
        paymentCode: b.id.paymentCode,
        spendSeed: b.seed,
        allowPublicHttp: true,
      );

  Map<String, dynamic> rowOf(_Book b, Object? commit) =>
      b.ledger.notes.firstWhere((x) => _same(x['commit'], commit));

  test('a one-batch send: a vault lock started while it posts cannot take its notes', () async {
    final b = _book([big, big, big, for (var i = 0; i < 6; i++) small]);
    final planned = [for (final n in b.ledger.notes) if (_nanosOf(n) == big) n['commit']];
    final took = <bool>[];
    final usable = <bool>[];
    var fired = false;
    debugBeforeSendPost = () async {
      if (fired) return;
      fired = true;
      for (final c in planned) {
        usable.add(b.ledger.usableNote(rowOf(b, c)));
      }
      await lockNow(b);
      for (final c in planned) {
        took.add(rowOf(b, c)['spent'] == true);
      }
    };
    await _send(b, bigsPay, SendProgress());
    expect(usable, [false, false, false], reason: 'the batch notes are held while it builds and posts');
    expect(took, [false, false, false], reason: 'the lock funded from free notes');
    expect(b.pool.posts, hasLength(1));
    expect(b.pool.sends, hasLength(1));
    expect(b.ledger.notes.where((n) => n['reservedBy'] != null), isEmpty);
  }, timeout: const Timeout(Duration(minutes: 8)));

  test('a one-note send: held while it posts, and its own balance checks still pass', () async {
    final whole = 5 * _sheN;
    final b = _book([whole, for (var i = 0; i < 7; i++) small]);
    final planned = b.ledger.notes.firstWhere((n) => _nanosOf(n) == whole)['commit'];
    bool? usable, took;
    var fired = false;
    debugBeforeSendPost = () async {
      if (fired) return;
      fired = true;
      usable = b.ledger.usableNote(rowOf(b, planned));
      await lockNow(b);
      took = rowOf(b, planned)['spent'] == true;
    };
    await _send(b, she('4'), SendProgress());
    expect(usable, isFalse, reason: 'the one planned note is held while it posts');
    expect(took, isFalse, reason: 'the lock funded from free notes');
    expect(b.pool.sends, hasLength(1));
    expect(rowOf(b, planned)['spent'], isTrue, reason: 'the send spent its own note');
    expect(b.ledger.notes.where((n) => n['reservedBy'] != null), isEmpty);
  }, timeout: const Timeout(Duration(minutes: 8)));

  test('a one-note send still asks the note law of its own held note', () async {
    final whole = 5 * _sheN;
    final b = _book([whole, for (var i = 0; i < 7; i++) small]);
    final planned = b.ledger.notes.firstWhere((n) => _nanosOf(n) == whole)['commit'];
    // R100 pads a send with any free spare note, so a one-note send happens
    // only when no other note is free: another spender holds the spares.
    const other = 'merge:other-spender';
    for (final n in b.ledger.notes) {
      if (_nanosOf(n) == small) n['reservedBy'] = other;
    }
    final p = SendProgress();
    p.onChange = () {
      // Held already; a reorg drops the note before send() looks at it.
      if (p.phase == 'broadcast' && p.done == 0) rowOf(b, planned)['reorged'] = true;
    };
    Object? err;
    try {
      await _send(b, she('4'), p);
    } catch (e) {
      err = e;
    }
    expect(err, isNotNull, reason: 'a held note the note law refuses is not spent');
    expect(b.pool.sends, isEmpty);
    expect(b.ledger.notes.where((n) => n['reservedBy'] != null && n['reservedBy'] != other), isEmpty,
        reason: 'the send freed its own hold');
  }, timeout: const Timeout(Duration(minutes: 8)));

  test('S5 (R100 x R130): a padded send asks the note law of every held input before it posts', () async {
    final whole = 5 * _sheN;
    final b = _book([whole, for (var i = 0; i < 7; i++) small]);
    final planned = b.ledger.notes.firstWhere((n) => _nanosOf(n) == whole)['commit'];
    final p = SendProgress();
    final dropped = <Object?>[];
    p.onChange = () {
      // Held and proving: a reorg drops a planned input before the body leaves.
      if (p.phase == 'prove' && dropped.isEmpty) {
        rowOf(b, planned)['reorged'] = true;
        dropped.add(planned);
      }
    };
    // Round 46: since the send plans again when its last check before the post refuses a coin
    // (1b856962, at most twice, nothing having left the wallet), the refused input is still never
    // posted, and the send that does post is planned on the book as it now is: the seven spare
    // notes cover it. At each post, the reorged note must not be one this send holds.
    final heldAtPost = <bool>[];
    debugBeforeSendPost = () async {
      heldAtPost.add(rowOf(b, planned)['reservedBy'] != null);
    };
    Object? err;
    try {
      await _send(b, she('4'), p);
    } catch (e) {
      err = e;
    } finally {
      debugBeforeSendPost = null;
    }
    expect(dropped, hasLength(1), reason: 'the send proved its batch');
    expect(err, isNull, reason: 'the book still covers the send without the refused input: $err');
    expect(heldAtPost, [false], reason: 'one post, and the reorged input was not in it');
    expect(b.pool.sends, hasLength(1), reason: 'the body with the reorged input never left; the replanned one did');
    expect(b.ledger.notes.where((n) => n['reservedBy'] != null), isEmpty, reason: 'the hold was not freed');
    expect(rowOf(b, planned)['spent'], isNot(true), reason: 'the reorged input is never spent');
    expect(b.ledger.notes.where((n) => n['spent'] == true && n['reorged'] == true), isEmpty,
        reason: 'no input the note law refuses is spent');
    final frame = b.id.address;
    final code = b.id.paymentCode;
    expect(
      b.ledger.plannerSelectableNanos(frame, paymentCode: code),
      b.ledger.displayedSpendableNanos(frame, paymentCode: code),
      reason: 'Spendable and a send disagree after the refusal',
    );
  }, timeout: const Timeout(Duration(minutes: 8)));

  test('a one-note send of nearly the whole balance does not refuse itself while its note is held', () async {
    final whole = 5 * _sheN;
    final dust = she('0.01').toInt();
    final b = _book([whole, for (var i = 0; i < 7; i++) dust]);
    final planned = b.ledger.notes.firstWhere((n) => _nanosOf(n) == whole)['commit'];
    bool? heldAtPost;
    debugBeforeSendPost = () async {
      heldAtPost = rowOf(b, planned)['reservedBy'] != null;
    };
    await _send(b, she('4'), SendProgress());
    expect(heldAtPost, isTrue, reason: 'the note was held while it posted');
    expect(b.pool.sends, hasLength(1), reason: 'the free figures leave the held note out; the send still went');
    expect(rowOf(b, planned)['spent'], isTrue);
    expect(b.ledger.notes.where((n) => n['reservedBy'] != null), isEmpty);
  }, timeout: const Timeout(Duration(minutes: 8)));

  test('a multi-batch send: the batch posting now is held too', () async {
    final b = _book(twoBatchBook());
    final batch1 = [for (final n in b.ledger.notes) if (_nanosOf(n) == big) n['commit']];
    final took = <bool>[];
    final usable = <bool>[];
    var fired = false;
    debugBeforeSendPost = () async {
      if (fired) return;
      fired = true;
      for (final c in batch1) {
        usable.add(b.ledger.usableNote(rowOf(b, c)));
      }
      await lockNow(b);
      for (final c in batch1) {
        took.add(rowOf(b, c)['spent'] == true);
      }
    };
    await _send(b, twoBatchAmount, SendProgress());
    expect(usable, everyElement(isFalse), reason: 'batch 1 is held while it posts');
    expect(took, everyElement(isFalse), reason: 'the lock funded from free notes');
    expect(b.pool.sends, hasLength(2));
    expect(b.ledger.notes.where((n) => n['reservedBy'] != null), isEmpty);
  }, timeout: const Timeout(Duration(minutes: 8)));

  test('a refused post frees its notes', () async {
    final b = _book([big, big, big, for (var i = 0; i < 6; i++) small]);
    final planned = [for (final n in b.ledger.notes) if (_nanosOf(n) == big) n['commit']];
    final heldAtPost = <bool>[];
    b.pool.answer = (nth) => {'ok': false, 'reason': 'full'};
    debugBeforeSendPost = () async {
      for (final c in planned) {
        heldAtPost.add(rowOf(b, c)['reservedBy'] != null);
      }
    };
    Object? err;
    try {
      await _send(b, bigsPay, SendProgress());
    } catch (e) {
      err = e;
    }
    expect(err, isNotNull, reason: 'the node refused the send');
    expect(heldAtPost, [true, true, true]);
    expect(b.ledger.notes.where((n) => n['reservedBy'] != null), isEmpty, reason: 'a refusal frees the hold');
    for (final c in planned) {
      expect(b.ledger.usableNote(rowOf(b, c)), isTrue);
      expect(rowOf(b, c)['spent'], isNot(true));
    }
  }, timeout: const Timeout(Duration(minutes: 8)));

  test('a note another spender took while the plan ran is planned out, never spent twice', () async {
    final b = _book([big, big, big, for (var i = 0; i < 6; i++) small]);
    final taken = b.ledger.notes.first['commit'];
    var fired = false;
    debugAfterSpendPlan = () {
      if (fired) return;
      fired = true;
      // A merge reserved this note while the plan was off the isolate.
      rowOf(b, taken)['reservedBy'] = 'building:other';
    };
    await _send(b, bigsPay, SendProgress());
    expect(fired, isTrue);
    expect(rowOf(b, taken)['spent'], isNot(true), reason: 'the send planned again and left the taken note alone');
    expect(rowOf(b, taken)['reservedBy'], 'building:other');
    expect(b.pool.sends, isNotEmpty);
  }, timeout: const Timeout(Duration(minutes: 8)));

  test('a 2-round merge waits one gap, none after the last round, and names it', () async {
    final n = she('0.2').toInt();
    final b = _book([for (var i = 0; i < 2 * kMaxInputsPerSend + 2; i++) n]);
    final p = SendProgress();
    final at = <String>[];
    var busyDuring = false;
    var secondStart = -1;
    debugProbeMultiBatchGaps = true;
    debugOnMultiBatchGap = (got, ms) async {
      at.add('${p.phase} ${p.done} ${flowPhaseLabel(p)}');
      busyDuring = b.ledger.mergeBusy;
      secondStart = await b.ledger.consolidateSpendableNotes(
          restFrame: b.id.address, paymentCode: b.id.paymentCode, spendSeed: b.seed, allowPublicHttp: true, publicNode: false);
    };
    final rounds = await b.ledger.consolidateSpendableNotes(
        restFrame: b.id.address, paymentCode: b.id.paymentCode, spendSeed: b.seed, progress: p, allowPublicHttp: true, publicNode: false);
    expect(rounds, 2);
    expect(debugMultiBatchGapsMs, hasLength(1), reason: 'N rounds wait N-1 gaps');
    expect(at.single, startsWith('merge-wait 1 Merged round 1. Next round in about '));
    expect(busyDuring, isTrue, reason: 'the gap holds the merge gate');
    expect(secondStart, 0, reason: 'a second merge in the gap merges nothing');
    expect(b.ledger.mergeBusy, isFalse);
  }, timeout: const Timeout(Duration(minutes: 8)));
}

bool _same(Object? a, Object? b) {
  if (a is! List || b is! List || a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
