// Unlock replay, same book (owner ruling 25 Nov, combined-1120): the note
// replay finds each note's history row through the history book's kept
// lookups and skips a receipt collapse that has nothing to change. This test
// holds those to the plain walk of the whole book they replaced: two ledgers
// take the same steps, one with [debugHistoryScanEveryRow] (every lookup
// walks every row and the collapse runs on every call, as before), one
// without, and after every step the two books are the same, row for row and
// in order, with the same Pending and Spendable figures.
//
// The steps are drawn from a seeded generator over the shapes the replay
// meets: chain receipts with and without a height, equal and near-equal
// amounts (within and past the 1000-unit window: 1e-8 SHE), stand-in rows, pool
// withdraw echoes, chain rows a note of the same kind and value takes,
// rows whose id carries a note's commit tag inside a longer hex id, block,
// hash and pool-fee rows, notes replayed before and after their height is
// known, rows edited in place (the same id with another amount, kind, height
// or dest), rows a history page drops, a rest-frame `to` whose pay key
// moves, tip moves and prunes.
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_vault_reward.dart' show hiddenChangeNote;

import 'support/sealed_book.dart';
import 'support/she.dart';

const _seeds = 160;
const _steps = 36;
const _notesPerDest = 10;
final _amounts = [she('0.2'), she('0.200000006'), she('0.200000012'), she('0.5'), she('1')];
const _noteKinds = ['send', 'send', 'receive', 'withdraw', 'lock', 'coinbase', 'blockfound'];
const _rowKinds = ['receive', 'receive', 'receive', 'pool-withdraw', 'withdraw', 'lock', 'send', 'blockfound', 'coinbase', 'hash', 'pool-fee'];

final ShearIdentity _id = createIdentity();
final Uint8List _seed = seedOf(_id);

String _hex(Random r, int chars) => [for (var i = 0; i < chars; i++) r.nextInt(16).toRadixString(16)].join();

String _tagOf(Map<String, dynamic> note) {
  final c = note['commit'] as Uint8List;
  return [for (var i = 0; i < 8; i++) c[i].toRadixString(16).padLeft(2, '0')].join();
}

ShearLedger _ledger() {
  final l = ShearLedger()..bindIdentity(_id);
  l.spendSeed = _seed;
  l.autoConsolidate = false;
  return l;
}

/// One step, applied to both ledgers.
typedef _Step = void Function(ShearLedger l);

String _book(ShearLedger l, List<String> dests) => jsonEncode({
      'rows': [for (final t in l.transactions) t.toJson()],
      'pending': [for (final d in dests) '${l.pendingNanos(d)}'],
      'spendable': '${l.spendableOwnedNanos(_id.address, paymentCode: _id.paymentCode)}',
      'notes': l.notes.length,
    });

void main() {
  test('a row a history page drops lets the next collapse pair the rows it held apart', () {
    // A and B are chain receipts of the same money at two heights (two
    // anchors: the collapse keeps both). C, edited in place to the money of
    // B but not of A, sits after B, so the pass that starts at A takes B and
    // C stays alone: a pass over A, B, C changes nothing. Once a history
    // page drops A, the next pass pairs B and C.
    final plain = _ledger(), kept = _ledger();
    String? dest;
    for (final l in [plain, kept]) {
      dest = l.allocateReceiveDest(_id.address, paymentCode: _id.paymentCode);
    }
    final to = dest!;
    final idA = 'a1' * 32, idB = 'b2' * 32, idC = 'c3' * 32;
    final steps = <void Function(ShearLedger l)>[
      (l) => l.mergeChainTx(ShearTx(id: idA, from: 'ssa1sender0', to: to, units: she('0.2'), kind: 'receive', height: 2, confirmed: true)),
      (l) => l.mergeChainTx(ShearTx(id: idB, from: 'ssa1sender0', to: to, units: she('0.200000006'), kind: 'receive', height: 3, confirmed: true)),
      (l) => l.mergeChainTx(ShearTx(id: idC, from: 'pool', to: to, units: she('0.7'), kind: 'pool-withdraw', height: 4, confirmed: true)),
      (l) => l.mergeChainTx(ShearTx(id: idC, from: 'pool', to: to, units: she('0.200000012'), kind: 'pool-withdraw', height: 4, confirmed: true)),
      (l) => l.creditReceive(to: to, units: she('3'), id: 'recv-pending-x'),
      (l) {
        l.noteLiveHeight(24);
        l.settleTo(24);
      },
      (l) => l.adoptLiveHistory(to, [
            for (final t in l.transactions)
              if (t.id != idA && (t.height ?? 0) >= 1) t,
          ]),
      (l) => l.creditReceive(to: to, units: she('5'), id: 'recv-pending-y'),
    ];
    for (var k = 0; k < steps.length; k++) {
      debugHistoryScanEveryRow = true;
      try {
        steps[k](plain);
      } finally {
        debugHistoryScanEveryRow = false;
      }
      steps[k](kept);
      debugHistoryScanEveryRow = true;
      final want = _book(plain, [to]);
      debugHistoryScanEveryRow = false;
      expect(_book(kept, [to]), want, reason: 'step $k: the same book');
    }
    final ids = [for (final t in kept.transactions) t.id];
    expect(ids, isNot(contains(idA)), reason: 'the page dropped A');
    expect(ids.where((id) => id == idB || id == idC).length, 1, reason: 'B and C are one receipt after the drop');
  });

  test('the kept lookups give the book a walk of every row gives, step by step', () {
    final probe = _ledger();
    final destA = probe.allocateReceiveDest(_id.address, paymentCode: _id.paymentCode);
    final destB = probe.newDest(_id.address, paymentCode: _id.paymentCode);
    expect(destA, isNot(destB));
    final base = admitPub(admitBaseScalar(_seed));
    final made = <String, List<Map<String, dynamic>>>{};
    for (final dest in [destA, destB]) {
      made[dest] = [
        for (var i = 0; i < _notesPerDest; i++)
          {
            ...hiddenChangeNote(200000000, hash20FromAddress(dest)!, spendSeed: _seed, admitBase: base)!,
            'address': dest,
            'dest': dest,
            'spendSeed': _seed,
            'verified': true,
          },
      ];
    }
    // The rest frame is not a dest: its rows meet the rows of the dest its
    // pay key names now (the home dest), and that dest is in the list too.
    final home = probe.payKey(_id.address);
    expect(home, isNot(_id.address));
    final dests = [destA, destB, _id.address, home];
    var restPairs = 0, restAtStart = 0;
    var collapses = 0, lifted = 0, tagInside = 0, maxRows = 0, bound = 0, stepsRun = 0, edits = 0, liveDrops = 0;

    for (var seed = 0; seed < _seeds; seed++) {
      final r = Random(seed);
      final plain = _ledger(), kept = _ledger();
      for (final l in [plain, kept]) {
        l.allocateReceiveDest(_id.address, paymentCode: _id.paymentCode);
        l.newDest(_id.address, paymentCode: _id.paymentCode);
      }
      // The history archive an unlock starts from: rows as saved, some to
      // the rest frame (its pay key is the home dest), put in as they are.
      final saved = [
        for (var i = 0; i < 6; i++)
          ShearTx(
            id: _hex(r, 64),
            from: 'ssa1sender${r.nextInt(3)}',
            to: [_id.address, _id.address, home, destA][r.nextInt(4)],
            units: _amounts[r.nextInt(3)],
            kind: r.nextInt(3) == 0 ? 'pool-withdraw' : 'receive',
            height: r.nextInt(3) == 0 ? null : 1 + r.nextInt(5),
            confirmed: r.nextBool(),
          ),
      ];
      for (final l in [plain, kept]) {
        debugHistoryScanEveryRow = identical(l, plain);
        try {
          l.replaceFromBackup(address: _id.address, pendingNanos: BigInt.zero, txs: saved);
        } finally {
          debugHistoryScanEveryRow = false;
        }
      }
      restAtStart += kept.transactions.where((t) => t.to == _id.address).length;
      // What each note looked like when it was last given to the book.
      final heightOf = <String, int>{};
      var tip = 6;
      var serial = 0;
      String dest() => dests[r.nextInt(r.nextInt(3) == 0 ? 4 : 2)];
      BigInt amount() => _amounts[r.nextInt(_amounts.length)];

      _Step step() {
        final pick = r.nextInt(100);
        if (pick < 30) {
          // Notes given to the book, then replayed onto the history rows.
          final rows = <Map<String, dynamic>>[];
          final n = 1 + r.nextInt(5);
          for (var i = 0; i < n; i++) {
            final d = r.nextBool() ? destA : destB;
            final note = made[d]![r.nextInt(_notesPerDest)];
            final tag = _tagOf(note);
            final had = heightOf[tag];
            final h = (had != null && had > 0) ? had : r.nextInt(6);
            if (had == 0 && h > 0) lifted++;
            heightOf[tag] = h;
            final a = amount();
            rows.add({
              ...note,
              'kind': _noteKinds[(note['commit'] as Uint8List)[9] % _noteKinds.length],
              'nanos': a.toInt(),
              if (h > 0) 'height': h,
            });
          }
          return (l) {
            for (final row in rows) {
              l.rememberNote(Map<String, dynamic>.from(row));
            }
            l.restoreSessionNotes(l.exportNotesForSession(), paymentCode: _id.paymentCode);
          };
        }
        if (pick < 42) {
          // A row edited in place: the same id comes again with another
          // amount, kind, height or dest (the two books hold the same rows).
          final have = kept.transactions.toList();
          if (have.isNotEmpty) {
            final was = have[r.nextInt(have.length)];
            final h = r.nextInt(3) == 0 ? (was.height ?? 0) : 1 + r.nextInt(5);
            final tx = ShearTx(
              id: was.id,
              from: was.from,
              to: r.nextInt(4) == 0 ? dest() : was.to,
              units: r.nextBool() ? amount() : was.units,
              kind: r.nextInt(3) == 0 ? _rowKinds[r.nextInt(_rowKinds.length)] : was.kind,
              height: h == 0 ? null : h,
              confirmed: r.nextBool(),
            );
            edits++;
            return (l) {
              l.mergeChainTx(tx);
              // A later receipt step runs the collapse over the edited row.
            };
          }
        }
        if (pick < 78) {
          // A chain row.
          final kind = _rowKinds[r.nextInt(_rowKinds.length)];
          final to = dest();
          final h = r.nextInt(3) == 0 ? 0 : 1 + r.nextInt(5);
          var id = _hex(r, 64);
          if (r.nextInt(5) == 0) {
            // A note's commit tag inside a longer hex id.
            final d = r.nextBool() ? destA : destB;
            id = '${_hex(r, 20)}${_tagOf(made[d]![r.nextInt(_notesPerDest)])}${_hex(r, 28)}';
            tagInside++;
          } else if (kind == 'pool-withdraw') {
            id = 'pw-${serial++}';
          } else if (kind == 'blockfound' && r.nextBool()) {
            id = 'blockfound:$h:$to';
          }
          var a = amount();
          if (kind == 'pool-withdraw' && r.nextBool()) a += BigInt.from((r.nextInt(7) - 3) * 400);
          final tx = ShearTx(
            id: id,
            from: kind == 'receive' ? 'ssa1sender${r.nextInt(3)}' : (isWalletBlockKind(kind) ? 'coinbase' : 'pool'),
            to: to,
            units: a,
            kind: kind,
            height: h == 0 ? null : h,
            confirmed: h > 0 && r.nextBool(),
          );
          return (l) => l.mergeChainTx(tx);
        }
        if (pick < 88) {
          final to = dest();
          final a = amount();
          final id = r.nextBool() ? null : 'recv-pending-${r.nextInt(4)}';
          return (l) => l.creditReceive(to: to, units: a, id: id);
        }
        if (pick < 91) {
          // A history page that leaves out one mined row: the row goes (a
          // removal that is not a receipt collapse). The tip moves past the
          // confirmation floor first, as a page read does.
          tip = tip < 20 ? 20 + r.nextInt(4) : tip + 1;
          final at = tip;
          final to = r.nextBool() ? destA : destB;
          final mined = [
            for (final t in kept.transactions)
              if (t.to == to && (t.height ?? 0) >= 1) t,
          ];
          final drop = mined.isEmpty ? -1 : r.nextInt(mined.length);
          final live = [
            for (var i = 0; i < mined.length; i++)
              if (i != drop) mined[i],
            if (mined.length < 2) ShearTx(id: 'live-${serial++}', from: 'ssa1sender0', to: to, units: she('9'), kind: 'receive', height: 1, confirmed: true),
          ];
          if (drop >= 0) liveDrops++;
          return (l) {
            l.noteLiveHeight(at);
            l.settleTo(at);
            l.adoptLiveHistory(to, live);
          };
        }
        if (pick < 94) {
          tip += 1 + r.nextInt(3);
          final at = tip;
          return (l) {
            l.noteLiveHeight(at);
            l.settleTo(at);
          };
        }
        if (pick < 97) return (l) => l.prune();
        // A new dest: the rest frame's pay key can move.
        return (l) => l.newDest(_id.address, paymentCode: _id.paymentCode);
      }

      var rowsBefore = 0;
      for (var k = 0; k < _steps; k++) {
        final s = step();
        String run(ShearLedger l, bool everyRow) {
          debugHistoryScanEveryRow = everyRow;
          try {
            s(l);
            return 'ok';
          } catch (e) {
            return 'threw ${e.runtimeType}';
          } finally {
            debugHistoryScanEveryRow = false;
          }
        }

        final a = run(plain, true), b = run(kept, false);
        stepsRun++;
        expect(b, a, reason: 'seed $seed step $k: the step ends the same way');
        debugHistoryScanEveryRow = true;
        final want = _book(plain, dests);
        debugHistoryScanEveryRow = false;
        final got = _book(kept, dests);
        expect(got, want, reason: 'seed $seed step $k: the same book');
        final rows = kept.transactions.length;
        if (rows < rowsBefore) collapses++;
        if (rows > maxRows) maxRows = rows;
        rowsBefore = rows;
        final tos = {for (final t in kept.transactions) t.to};
        if (tos.contains(_id.address)) restPairs++;
      }
      bound += kept.transactions.where((t) => !t.id.startsWith('note') && (t.kind == 'withdraw' || t.kind == 'lock')).length;
    }
    // ignore: avoid_print
    print('UNLOCK_REPLAY_EQUAL seeds=$_seeds steps=$stepsRun rowsDropped=$collapses liftedNotes=$lifted '
        'tagInsideIds=$tagInside chainRowsOfNoteKinds=$bound maxRows=$maxRows editsInPlace=$edits liveDrops=$liveDrops restFrameRowSteps=$restPairs restFrameRowsAtStart=$restAtStart');
    expect(restAtStart, greaterThan(200), reason: 'rows to the rest frame in the saved archive');
    expect(liveDrops, greaterThan(100), reason: 'rows dropped by a history page');
    expect(edits, greaterThan(100), reason: 'rows edited in place');
    // The generator reached the shapes it is here for.
    expect(collapses, greaterThan(20), reason: 'receipt collapses happened');
    expect(lifted, greaterThan(20), reason: 'notes replayed before and after their height');
    expect(tagInside, greaterThan(20), reason: 'ids with a tag inside a longer hex run');
    expect(maxRows, greaterThan(12));
  });
}
