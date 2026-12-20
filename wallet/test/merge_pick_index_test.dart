// Step 3. A background merge picks its notes from the Spendable index.
// The index supplies the candidate set. The same sorts then run over that
// set in book order, so the notes taken, and their order, match the full
// plan: at 1,000 notes, with a hold, an opened lock, a foreign note, this
// wallet's own outputs, a dirty book, a tip the index has not seen, and a
// reorg. The button path is not this pick.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_fs1.dart' show fs1ReadyHeight;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';

import 'support/sealed_book.dart';
import 'support/scanned_book.dart';

class _Book {
  late final ShearIdentity id;
  late final Uint8List seed;
  late final SealedNotePool pool;
  late final ShearLedger ledger;
  late final String dest;
  late final String rest;
  String? code;
  final List<Map<String, dynamic>> notes = [];

  static _Book open(int count, {void Function(_Book b)? more}) {
    final b = _Book();
    final dir = Directory.systemTemp.createTempSync('shear-merge-pick-');
    addTearDown(() => dir.deleteSync(recursive: true));
    b.id = createIdentity();
    b.seed = seedOf(b.id);
    b.pool = SealedNotePool();
    b.rest = b.id.address;
    b.code = b.id.paymentCode;
    b.ledger = ShearLedger(pool: b.pool)..bindIdentity(b.id);
    b.pool.follow = b.ledger;
    b.ledger.spendSeed = b.seed;
    b.ledger.autoConsolidate = false;
    b.dest = b.ledger.allocateReceiveDest(b.id.address, paymentCode: b.id.paymentCode);
    for (var i = 0; i < count; i++) {
      final note = sealedNoteOn(b.dest, b.seed, kUnitsPerShe, height: 1)..['bodyProven'] = true;
      b.notes.add(note);
      b.ledger.rememberNote(note);
      b.pool.addLive(note, 1);
    }
    if (more != null) more(b);
    b.ledger.pinTestBook();
    b.ledger.bindHeaderStore('${dir.path}/verified-headers.json');
    const height = 1;
    final deep = height + ShearLedger.spendableConfirmations;
    final ready = fs1ReadyHeight(height)! - 1;
    final tip = deep > ready ? deep : ready;
    b.ledger.noteLiveHeight(tip);
    b.ledger.settleTo(tip);
    b.ledger.scanToTip();
    b.ledger.recheckRestFrameSpendableNanos(b.rest, paymentCode: b.code);
    debugHeaderHashServiceInTests = true;
    final chain = BodyChain(tip: b.ledger.bookTip);
    b.pool.bodyChain = chain;
    b.ledger.applyTipHeader(chain.headerAt(chain.tip), sealedHeight: chain.tip);
    return b;
  }

  Map<String, dynamic> add(int nanos, void Function(Map<String, dynamic> n) edit) {
    final note = sealedNoteOn(dest, seed, nanos, height: 1)..['bodyProven'] = true;
    edit(note);
    notes.add(note);
    ledger.rememberNote(note);
    pool.addLive(note, 1);
    return note;
  }

  String commitOf(Map<String, dynamic> note) {
    final want = (note['commit'] as List).cast<int>();
    for (final n in ledger.notes) {
      final got = n['commit'];
      if (got is! List || got.length != want.length) continue;
      var same = true;
      for (var i = 0; i < want.length; i++) {
        if ((got[i] as int) != want[i]) {
          same = false;
          break;
        }
      }
      if (same) {
        return ledger.debugCommitHexOf(n);
      }
    }
    fail('the note is not on the book');
  }

  void follow() {
    ledger.debugFollowSpendable(rest, paymentCode: code);
    expect(ledger.debugSpendableIndexValid, isTrue, reason: 'the follow built the index');
  }

  ({List<String> commits, bool fromIndex, int evals}) pick({bool forceFull = false}) =>
      ledger.debugMergePickOnce(rest, paymentCode: code, forceFull: forceFull);

  void expectIndexPick(String what) {
    final got = pick();
    final block = debugMergeIndexBlockReason;
    final full = pick(forceFull: true);
    // ignore: avoid_print
    print('MERGE_PICK $what fromIndex=${got.fromIndex} evals=${got.evals} block=$block '
        'n=${got.commits.length} full=${full.commits.length} '
        'same=${_listSame(got.commits, full.commits)}');
    expect(got.fromIndex, isTrue, reason: '$what reads the index');
    expect(got.evals, 0, reason: '$what does not re-read each note');
    expect(got.commits, isNotEmpty, reason: '$what takes notes');
    expect(got.commits, full.commits, reason: '$what matches the full plan, in order');
  }
}

bool _listSame(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

void main() {
  tearDown(() => debugHeaderHashServiceInTests = false);

  test('background merge pick matches the full plan at 1000 notes, with a hold, an opened lock and a foreign note', () {
    late Map<String, dynamic> lock;
    late Map<String, dynamic> foreign;
    final b = _Book.open(0, more: (b) {
      lock = b.add(kUnitsPerShe ~/ 2, (n) {
        n['kind'] = 'lock';
        n['unlockAtMs'] = 1;
      });
      final other = createIdentity();
      final otherDest = (ShearLedger()..bindIdentity(other)).allocateReceiveDest(other.address, paymentCode: other.paymentCode);
      foreign = b.add(kUnitsPerShe ~/ 2, (n) {
        n['address'] = otherDest;
        n['dest'] = otherDest;
      });
      for (var i = 0; i < 40; i++) {
        b.add(kUnitsPerShe, (_) {});
      }
      for (var i = 0; i < 958; i++) {
        b.add(3 * kUnitsPerShe, (_) {});
      }
    });
    expect(b.ledger.notes.length, 1000);
    b.ledger.restoreSessionLockDebits([
      {
        'pk': b.dest,
        'nanos': '${5 * kUnitsPerShe ~/ 2}',
        'tags': <String>['cd' * 32],
        'commits': <String>[],
      },
    ]);
    b.follow();
    final lockCommit = b.commitOf(lock);
    final foreignCommit = b.commitOf(foreign);
    b.expectIndexPick('1000');
    final got = b.pick();
    expect(got.commits, contains(lockCommit), reason: 'the opened lock is taken whole');
    expect(got.commits, isNot(contains(foreignCommit)), reason: 'a foreign note is not this wallet');
    expect(got.commits.first, lockCommit, reason: 'the opened lock is the smallest note');
  }, timeout: const Timeout(Duration(minutes: 20)));

  test('background merge pick keeps own outputs last, and falls back while the book or the tip disagrees', () {
    final big = <Map<String, dynamic>>[];
    // Jacob's Ladder (C-708): the background round takes the coins over the
    // ladder's line (its count + 2). Six over it make a 7-coin round: the 4
    // non-own coins first, then 3 own outputs.
    final line = ladderMergeAbove(BigInt.from(40 * kUnitsPerShe));
    final b = _Book.open(0, more: (b) {
      for (var i = 0; i < 4; i++) {
        big.add(b.add(5 * kUnitsPerShe, (_) {}));
      }
      for (var i = 0; i < line + 2; i++) {
        b.add(kUnitsPerShe, (n) => n['ownChange'] = true);
      }
    });
    expect(big, hasLength(4));
    b.follow();
    final got = b.pick();
    final block = debugMergeIndexBlockReason;
    final full = b.pick(forceFull: true);
    // ignore: avoid_print
    print('MERGE_PICK own fromIndex=${got.fromIndex} evals=${got.evals} block=$block n=${got.commits.length} same=${_listSame(got.commits, full.commits)}');
    expect(got.fromIndex, isTrue);
    expect(got.evals, 0);
    expect(got.commits, full.commits);
    for (final n in big) {
      expect(got.commits, contains(b.commitOf(n)), reason: 'a non-own note is taken before an own output');
    }
    expect(got.commits.length, lessThan(8), reason: 'the background round stops at the cap, so own outputs fill only the rest');

    final extra = b.add(kUnitsPerShe ~/ 4, (_) {});
    final extraCommit = b.commitOf(extra);
    final dirty = b.pick();
    final dirtyBlock = debugMergeIndexBlockReason;
    final dirtyFull = b.pick(forceFull: true);
    // ignore: avoid_print
    print('MERGE_PICK dirty fromIndex=${dirty.fromIndex} block=$dirtyBlock same=${_listSame(dirty.commits, dirtyFull.commits)} has=${dirty.commits.contains(extraCommit)}');
    expect(dirty.fromIndex, isFalse, reason: 'a note the index has not read is the full plan');
    expect(dirty.commits, dirtyFull.commits);
    expect(dirty.commits.first, extraCommit, reason: 'the new note is the smallest');

    b.follow();
    b.ledger.debugSpendableIndexSeen(tip: b.ledger.bookTip + 1);
    final tipped = b.pick();
    final tipBlock = debugMergeIndexBlockReason;
    final tippedFull = b.pick(forceFull: true);
    // ignore: avoid_print
    print('MERGE_PICK tip fromIndex=${tipped.fromIndex} block=$tipBlock same=${_listSame(tipped.commits, tippedFull.commits)}');
    expect(tipped.fromIndex, isFalse, reason: 'a tip the index has not seen is the full plan');
    expect(tipped.commits, tippedFull.commits);

    b.follow();
    b.ledger.rollBackChainForTest(b.ledger.bookTip);
    final reorg = b.pick();
    final reorgBlock = debugMergeIndexBlockReason;
    final reorgFull = b.pick(forceFull: true);
    // ignore: avoid_print
    print('MERGE_PICK reorg fromIndex=${reorg.fromIndex} block=$reorgBlock valid=${b.ledger.debugSpendableIndexValid} same=${_listSame(reorg.commits, reorgFull.commits)}');
    expect(b.ledger.debugSpendableIndexValid, isFalse, reason: 'the reorg entry drops the index');
    expect(reorg.fromIndex, isFalse);
    expect(reorg.commits, reorgFull.commits);
    b.follow();
    b.expectIndexPick('after the reorg');
  }, timeout: const Timeout(Duration(minutes: 10)));
}
