// Live Spendable bugs found in the send-merge review (PA P2-1/P2-3, WH F2/F3/F4).
// Raskul (3 Nov): Spendable must be what a send can actually use.
//  1. A merge raised the Spendable cache by its unmined output while Pending
//     showed the same output, so it was counted twice.
//  2. A read-page row ('spent': false) overwrote a note the wallet had spent.
//  3. Readers that pick fee inputs, withdraw hosts, a covering dest, the Flow
//     input or lock inputs checked only `spent`. They now share the note law
//     (ShearLedger.usableNote), and a guard keeps new readers on it.
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_vault_reward.dart' show kPiSheNanos;
import 'package:shear_wallet/shear_vote_plan.dart';

import 'support/scanned_book.dart';
import 'support/sealed_book.dart';
import 'support/she.dart';

Map<String, dynamic> _coin(
  String dest, {
  required int nanos,
  required int height,
  int salt = 1,
}) {
  return {
    'address': dest,
    'dest': dest,
    'kind': 'pot',
    'commit': Uint8List.fromList(List<int>.filled(32, salt)),
    'noteCommit': Uint8List.fromList(List<int>.filled(32, salt + 1)),
    'r': Uint8List.fromList(List<int>.filled(32, salt + 2)),
    'nanos': nanos,
    'height': height,
    'verified': true,
    'spent': false,
  };
}

String _hex(List<int> b) =>
    b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();

/// A bound book with two coins on its home dest: one usable (height 1, deep)
/// and one a send cannot use yet (mined at the tip, one confirmation).
({ShearLedger ledger, ShearIdentity id, String dest}) _twoCoinBook() {
  final id = createIdentity();
  final ledger = ShearLedger()..bindIdentity(id);
  final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
  ledger.noteLiveHeight(40);
  ledger.settleTo(40);
  ledger.rememberNote(_coin(dest, nanos: 3 * kUnitsPerShe, height: 1, salt: 40));
  ledger.rememberNote(_coin(dest, nanos: 5 * kUnitsPerShe, height: 40, salt: 50));
  ledger.rememberDest(dest);
  return (ledger: ledger, id: id, dest: dest);
}

void main() {
  // Bug 1 (the merge double count) is in shear_wallet_test.dart, next to the
  // consolidation test whose recording pool it needs.

  test('bug 2: a spent note stays spent after a page read re-opens it', () {
    final ledger = ShearLedger();
    const dest = 'ssa1spenttest';
    final note = _coin(dest, nanos: 2 * kUnitsPerShe, height: 3, salt: 9);
    ledger.rememberNote(note);
    ledger.notes.firstWhere((n) => n['height'] == 3)['spent'] = true;
    // The read-page row ingestReadOpen builds for the same coin.
    ledger.rememberNote({
      ...note,
      'height': 3,
      'nanos': 2 * kUnitsPerShe,
      'verified': true,
      'spent': false,
    });
    final rows = ledger.notes.where((n) => n['height'] == 3).toList();
    expect(rows.length, 1);
    expect(rows.single['spent'], isTrue, reason: 'a read row never un-spends a note');
  });

  group('bug 3: every spendability reader uses the note law', () {
    test('pickable notes (vote fee, leaf vote fee, withdraw host) hold only usable coins', () {
      final b = _twoCoinBook();
      final pickable = b.ledger.pickableNotes;
      final heights = [for (final n in pickable) n['height']];
      expect(heights, contains(1));
      expect(heights, isNot(contains(40)), reason: 'a one-confirmation coin is not a fee input');
      for (var i = 0; i < 20; i++) {
        final picked = pickVoteFeeNotes(pickable, 1, Random(i));
        expect(picked, isNotNull);
        expect(picked!.single, _hex(List<int>.filled(32, 40)));
      }
    });

    test('a covering dest is chosen from usable coins only', () {
      final b = _twoCoinBook();
      // A deep 6-SHE coin opened from a read page whose body is not proven yet
      // is Pending (ruling 6), not a coin a send can use.
      b.ledger.rememberNote(
        _coin(b.dest, nanos: 6 * kUnitsPerShe, height: 2, salt: 70)..['readOpen'] = true,
      );
      expect(
        b.ledger.destCoveringSpend(b.id.address, paymentCode: b.id.paymentCode, needNanos: she('4')),
        isNull,
        reason: 'the 5-SHE coin has one confirmation and the 6-SHE coin is unproven',
      );
      expect(
        b.ledger.destCoveringSpend(b.id.address, paymentCode: b.id.paymentCode, needNanos: she('2')),
        b.dest,
      );
    });

    test('the Vortex Flow input counts usable coins only (exact path above 2^53)', () {
      final id = createIdentity();
      final ledger = ShearLedger()..bindIdentity(id);
      final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
      ledger.noteLiveHeight(40);
      ledger.settleTo(40);
      const big = 10000000000000000; // 1e16 nanos: above 2^53, so the exact note sum is the figure
      ledger.rememberNote(_coin(dest, nanos: big, height: 1, salt: 80));
      ledger.rememberNote(_coin(dest, nanos: big, height: 40, salt: 90));
      ledger.rememberDest(dest);
      // C-519 (CA-R14-2): a Flow figure is named only from a book read to
      // the tip. Short of it (no re-read running), the line has no figure.
      expect(ledger.chainRereadActive, isFalse);
      expect(ledger.continuumFlowNanos(id.address, paymentCode: id.paymentCode), isNull,
          reason: 'a Flow figure painted from a book not read to the tip');
      ledger.scanToTip();
      expect(
        ledger.continuumFlowNanos(id.address, paymentCode: id.paymentCode),
        big,
        reason: 'the one-confirmation coin is not a Flow input',
      );
    });

    test('the lock funder takes usable coins only (body-off book, as debug and test builds run)', () async {
      // One deep 1-SHE coin, and a 5-SHE coin mined at the tip (one
      // confirmation). Both sit in the live note set, so only the wallet's
      // own note law can keep the young coin out of the lock.
      final book = SealedBook.fund([kUnitsPerShe]);
      addTearDown(() => book.pool.close());
      final tip = 1 + ShearLedger.spendableConfirmations;
      final young = sealedNoteOn(book.from, book.seed, 5 * kUnitsPerShe, height: tip);
      book.ledger.rememberNote(young);
      book.pool.addLive(young, tip);
      book.ledger.recheckRestFrameSpendableNanos(book.id.address, paymentCode: book.id.paymentCode);
      expect(book.ledger.spendableOwnedNanos(book.id.address, paymentCode: book.id.paymentCode),
          she('1'),
          reason: 'Spendable counts only the deep coin');
      Object? err;
      try {
        await book.ledger.send(
          from: book.from,
          to: book.from,
          nanos: BigInt.from(kPiSheNanos),
          kind: 'lock',
          restFrame: book.id.address,
          paymentCode: book.id.paymentCode,
          spendSeed: book.seed,
          allowPublicHttp: true,
          lockEpoch: 0,
        );
      } catch (e) {
        err = e;
      }
      expect(book.pool.posts, isEmpty,
          reason: 'a lock was funded from a coin Spendable does not count');
      expect('$err', contains('insufficient'));
    });

    test('no reader in wallet/lib decides spendability on `spent` alone', () {
      // Each line that reads `spent` is listed with how many times it may
      // appear and why it is not a spendability decision. A new reader (or a
      // second copy of a listed line) fails here until it uses
      // ShearLedger.usableNote (the note law) or is listed with a reason.
      const allowed = <String, (int, String)>{
        "shear_ledger.dart|if (note['spent'] == true || note['reorged'] == true) return false;":
            (1, 'the note law itself (spendableNote)'),
        "shear_ledger.dart|if (n['spent'] == true || n['reorged'] == true || n['verified'] != true) continue;":
            (1, 'Pending: unmined own notes'),
        "shear_ledger.dart|if (n['spent'] == true) continue;": (
          4,
          'bookkeeping: dest rebinding, rewards to the coin ledger, the owns-a-sealed-note '
              'lag check, and the sealed holdings sum (inventoriedNoteShe; it is also the '
              'advisory cap on an old session figure, which only lowers the cache: open item, '
              'no red path found without a test seam)',
        ),
        "shear_ledger.dart|if (note['spent'] == true) continue;":
            (2, 'lock principal figure, and the lock funder, which applies usableNote (the note law) a few lines on in every build'),
        "shear_ledger.dart|if (note['spent'] == true || note['reorged'] == true || note['verified'] != true) continue;":
            (
              2,
              'LAG-3 merge trigger: counts own outputs on their way; the note law (_noteIsSpendable) decides they are not usable yet. '
                  'Jacob\'s Ladder shape (_ladderCoinRows, C-708): the own coins that are the ladder\'s rungs, held or on their way; '
                  'a cut spends only rows of the Spendable pool (_matureMergeNotes over _spendPoolRows, the note law)',
            ),
        "shear_ledger.dart|if (n['spent'] == true || n['verified'] != true) continue;":
            (1, 'existence: an opened note at a height'),
        "shear_ledger.dart|if (note['spent'] == true || note['reorged'] == true) continue;":
            (1, 'Pending: unproven bodies (ruling 6)'),
        "shear_ledger.dart|'spent': n['spent'] == true,":
            (1, 'planner snapshot: the isolate applies the note law with the chain spent tags'),
        "shear_ledger.dart|if (row['spent'] == true) {": (1, 'chain spent marks onto the book'),
        "shear_ledger.dart|if (n['height'] != null || n['spent'] == true) continue;":
            (1, 'held change marking'),
        // Spendable incremental: the same line, its write through the one
        // spent writer (_setSpent), so the Spendable index reads the row again.
        "shear_ledger.dart|if (was['spent'] == true) _setSpent(merged, true);":
            (1, 'a read row never un-spends a note (bug 2)'),
        // Spendable incremental: the one spent writer reads the mark it is
        // about to replace, only to tell the note book the row changed.
        "shear_ledger.dart|final was = n['spent'] == true;":
            (1, 'the one spent writer (_setSpent): the old mark, to tell the book a row changed; decides nothing about spendability'),
        // Spendable incremental: the index binds one changed note as the full
        // function binds every note (the listed dest-rebinding skip, on one
        // row); the note law (_poolRowOf in _sxEval) then decides its place.
        "shear_ledger.dart|if (n['spent'] == true) return;":
            (1, 'bookkeeping: the Spendable index rebinds one note (_sxRebind) as recheckRestFrameSpendable rebinds each; the note law decides in _sxEval'),
        "shear_ledger.dart|if (n['spent'] == true && n['reservedBy'] == null && n['legacyFreed'] != true) {":
            (1, 'upgrade bookkeeping: marks the notes left spent with no record at the first merge-aware run (legacyStuck); decides nothing about spendability'),
        // R01c (docs/R01c-DESIGN.md 5.8): spent state comes from proven bodies;
        // a rewind clears the marks a removed body made. This line only undoes
        // such a mark; the note law (spendableNote) still decides.
        // (Spendable incremental: the write goes through _setSpent.)
        "shear_ledger.dart|if (!_spentTagHex.contains(tag) && n['spent'] == true) _setSpent(n, false);":
            (1, 'R01c 5.8 rewind: clears a scan mark a removed body made; decides nothing about spendability'),
        // Design 5.8 (tag-set repeat): a tag that left the node's spent set
        // un-marks only the notes that tag marked; the note law still decides.
        "shear_ledger.dart|if (n['spent'] == true) _setSpent(n, false);":
            (1, 'a tag that left the spent set clears the mark it made, through the one spent writer; decides nothing about spendability'),
        // LAG-6 in place: a kept row overlaid on an installed book row keeps
        // the book row's spent mark, as rememberNote's merge does (bug 2).
        "shear_ledger.dart|final spent = was['spent'] == true;":
            (1, 'a spent book row stays spent under a kept row (_overlayKeptInPlace, bug 2); decides nothing about spendability'),
        // Merge pick from the index: every row here already passed the note
        // law in _sxEval; the skip only narrows that set by a mark or a hold
        // written since.
        "shear_ledger.dart|if (n['spent'] == true || n['reservedBy'] != null) continue;":
            (1, 'the index rows the note law placed (_spendPoolRowsFromIndex), narrowed by a later mark or hold; never widens'),
        // R01c: the Reserve pane fills stake and vote from this wallet's own
        // lock notes (ownPortalFigures), never from a per-portal node read.
        "shear_reserve.dart|if (n['spent'] == true || n['reorged'] == true) continue;":
            (2, 'R01c ownPortalFigures: stake and vote from own unspent lock notes; not a coin a send draws'),
        // X1 (Supply round-4 P2-1): the restore hold counts this wallet's own
        // unspent lock notes against the saved stake, the same notes
        // ownPortalFigures counts. A lock note is never a coin a send draws
        // (the note law keeps it out of the pool); this decides the stake it
        // covers, not a note's spendability.
        "shear_ledger.dart|if (n['spent'] == true || n['reorged'] == true) continue;":
            (1, 'X1 bindSnapshotStakeHold: own unspent lock notes cover the saved stake; not a coin a send draws'),
        "shear_leaf_vote.dart|if (row['spent'] == true || row['locked'] == true) continue;":
            (1, 'vote fee rows come from spendPoolNotes (X2: the Spendable pool, note law, holds and the send gate)'),
        "shear_vote_plan.dart|if (row['spent'] == true || row['locked'] == true) continue;":
            (1, 'vote fee rows come from spendPoolNotes (X2: the Spendable pool, note law, holds and the send gate)'),
        "shear_reserve.dart|if (row['spent'] == true || row['locked'] == true) continue;":
            (1, 'withdraw host rows come from spendPoolNotes (X2: the Spendable pool, note law, holds and the send gate)'),
        "shear_reserve.dart|if ((n['kind'] ?? '').toString() != 'lock' || n['spent'] == true) continue;":
            (1, 'existence: a spent lock has no claim to plan (R01b vaultClaimLocks); not a coin a send draws'),
      };
      final lib = Directory('lib');
      final seen = <String, int>{};
      final unlisted = <String>[];
      for (final f in lib.listSync(recursive: true).whereType<File>()) {
        if (!f.path.endsWith('.dart')) continue;
        final name = f.uri.pathSegments.last;
        for (final line in f.readAsLinesSync()) {
          final t = line.trim();
          if (!RegExp(r"\[\s*'spent'\s*\]\s*==\s*true").hasMatch(t)) continue;
          final key = '$name|$t';
          if (!allowed.containsKey(key)) {
            unlisted.add(key);
          } else {
            seen[key] = (seen[key] ?? 0) + 1;
          }
        }
      }
      expect(unlisted, isEmpty, reason: 'readers deciding spendability on spent alone');
      for (final e in allowed.entries) {
        expect(seen[e.key] ?? 0, lessThanOrEqualTo(e.value.$1), reason: e.key);
      }
      // The selectors above stay safe only while their rows come from
      // pickableNotes, which applies the note law.
      final ledgerSrc = File('lib/shear_ledger.dart').readAsStringSync();
      final pick = ledgerSrc.indexOf('List<Map<String, dynamic>> get pickableNotes');
      expect(pick, greaterThan(0));
      final body = ledgerSrc.substring(pick, ledgerSrc.indexOf('\n  }\n', pick));
      expect(RegExp(r'_noteIsSpendable\(n\)').allMatches(body).length, 2,
          reason: 'both pickableNotes branches apply the note law');
      // X2 e51a989: the withdraw host and the vote fee rows come from
      // spendPoolNotes: the send gate, then the free whole rows of the
      // Spendable pool (the note law is applied inside poolSpendableNotes).
      for (final src in ['lib/shear_reserve.dart']) {
        final text = File(src).readAsStringSync();
        expect(text.contains('_freshWithdrawNote(ledger.spendPoolNotes())'), isTrue);
        expect(text.contains('feePool = ledger.spendPoolNotes(nanos: needNanos);'), isTrue);
        expect(text.contains('notes: feePool,'), isTrue);
      }
      final poolAt = ledgerSrc.indexOf('List<Map<String, dynamic>> spendPoolNotes(');
      expect(poolAt, greaterThan(0));
      final poolBody = ledgerSrc.substring(poolAt, ledgerSrc.indexOf('\n  }\n', poolAt));
      expect(poolBody, contains('_refuseUnscannedSpend(nanos ?? BigInt.zero);'));
      expect(poolBody, contains('_spendPoolRows('));
    });
  });
}
