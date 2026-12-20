// Unlock scaling gate (owner ruling 25 Nov, combined-1120): unlock must stay
// linear (or better) in notes, merges and height.
//
// A wallet is sealed at 100, 400 and 1,000 real notes with merge records
// pending (the GUI at-tip fixture: support/sealed_book.dart notes, real merge
// rounds, a real sealed session file), then unlocked the way the wallet does
// it: the ledger load from the unlocked session through to the Spendable
// figure, in the GUI login order (history archive first, then notes, merges,
// lock debits, body scan) and in the CLI order (notes with no archive).
//
// Gates, each order:
//  - time: the 1,000-note median is at most 12x the 100-note median and the
//    400-note median at most 5x (the owner's figures, as written);
//  - work: history-row visits per restored note do not grow with the book
//    (the counter is exact, so this gate does not depend on the host);
//  - absolute: the ledger load at 1,000 notes is under 1 s;
//  - the load gives back what was saved: Spendable to the nano, the note
//    count and the pending merge records.
// One UNLOCK_SCALING line per size and order, with the breakdown (session
// file open, one Argon2id run, archive, note replay, merges, Spendable).
// The checked-header file saved beside the wallet file is bound before the
// timed span, as the GUI binds it at start-up before the password: its
// cost is fixed in notes (one header window) and is printed on its own.
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_closure.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_lock.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_vault_reward.dart' show hiddenChangeNote;

import 'support/sealed_book.dart';
import 'support/scanned_book.dart';

const _pw = 'unlock-scaling-pass-1';
const _nanos = 200000000;
const _tip0 = 30;

/// The owner's ratio gates: time at 1,000 and at 400 notes against 100.
const _ratio1000 = 12.0;
const _ratio400 = 5.0;

/// The ledger load at 1,000 notes, median.
const _capMs1000 = 1000;

/// History-row visits per note may grow at most this much from 100 notes.
const _workGrowth = 1.10;

/// Timed loads per size and order (UNLOCK_SCALING_REPS overrides).
final int _reps = int.tryParse(Platform.environment['UNLOCK_SCALING_REPS'] ?? '') ?? 9;

/// Once the timed spans of one size and order add up to this, no more are
/// timed (a cubic unlock is minutes per load; one sample fails the gate).
const _budgetMs = 20000;

final ShearIdentity _id = createIdentity();
final Uint8List _seed = seedOf(_id);
String? _dest;
final List<Map<String, dynamic>> _notes = [];

Future<List<Map<String, dynamic>>> _notesUpTo(int n) async {
  final dest = _dest!;
  final seed = _seed;
  Future<List<Map<String, dynamic>>> lane(int from, int to) => Isolate.run(() {
        final d20 = hash20FromAddress(dest)!;
        final base = admitPub(admitBaseScalar(seed));
        final out = <Map<String, dynamic>>[];
        for (var i = from; i < to; i++) {
          final note = hiddenChangeNote(_nanos, d20, spendSeed: seed, admitBase: base);
          if (note == null) throw StateError('admit library not loaded');
          out.add({
            ...note,
            'address': dest,
            'dest': dest,
            'kind': 'send',
            'nanos': _nanos,
            'spendSeed': seed,
            'verified': true,
            'height': 1 + (i % 8),
            'bodyProven': true,
          });
        }
        return out;
      });
  final have = _notes.length;
  if (n > have) {
    final mid = have + (n - have) ~/ 2;
    final parts = await Future.wait([lane(have, mid), lane(mid, n)]);
    _notes
      ..addAll(parts[0])
      ..addAll(parts[1]);
  }
  return _notes.sublist(0, n);
}

int _pct(List<int> xs, double p) {
  final s = List<int>.from(xs)..sort();
  return s[((s.length - 1) * p).round()];
}

class _Wallet {
  _Wallet(this.count, this.dir, this.session, this.pool);
  final int count;
  final Directory dir;
  final ShearSession session;
  final SealedNotePool pool;
  int merges = 0;
  int notes = 0;
  int spendableNanos = 0;
}

int _nanosOf(BigInt units) => units.toInt();

Future<void> _landed(ShearSession session) async {
  while (!ShearSession.debugPersistIdle(session.store)) {
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
}

/// The wallet as it was saved: the builder ledger holds the notes and makes
/// the merge records (a real round each), then the session is sealed.
Future<_Wallet> _seal(int count, int mergeRounds) async {
  final dir = Directory.systemTemp.createTempSync('shear-unlock-scale-');
  final session = ShearSession(store: File('${dir.path}/session.json'));
  final chain = BodyChain(tip: _tip0);
  await session.loadOrCreate();
  session.identity = _id;
  await session.setPassword(_pw);
  final pool = SealedNotePool();
  final w = _Wallet(count, dir, session, pool);
  final a = ShearLedger(pool: pool)..bindIdentity(_id);
  pool.follow = a;
  a.spendSeed = _seed;
  a.autoConsolidate = false;
  final dest = a.allocateReceiveDest(_id.address, paymentCode: _id.paymentCode);
  _dest ??= dest;
  expect(dest, _dest, reason: 'the cached notes are on this dest');
  final notes = await _notesUpTo(count);
  for (final note in notes) {
    a.rememberNote(Map<String, dynamic>.from(note));
    pool.addLive(note, note['height'] as int);
  }
  a.pinTestBook();
  pool.bodyChain = chain;
  chain.bindClock(a);
  a.bindHeaderStore(verifiedHeaderStorePath(session.store.path));
  expect(await a.catchUpVerifiedChain(_tip0, fetch: chain.fetch), _tip0, reason: a.headerSyncError);
  a.noteLiveHeight(_tip0);
  a.settleTo(_tip0);
  a.scanToTip();
  a.recheckRestFrameSpendableNanos(_id.address, paymentCode: _id.paymentCode);
  w.merges = await a.consolidateSpendableNotes(
    restFrame: _id.address,
    paymentCode: _id.paymentCode,
    spendSeed: _seed,
    allowPublicHttp: true,
    publicNode: false,
    maxRounds: mergeRounds,
  );
  expect(w.merges, greaterThan(0), reason: 'a merge round was made');
  expect(a.pendingMerges.length, w.merges, reason: 'merge records pending');
  session
    ..rememberedDests = a.exportedDests()
    ..rememberedStealth = a.exportStealthDests()
    ..rememberedDestCount = a.destCount
    ..rememberedDestIndex = a.destIndex
    ..rememberedSealedHeight = a.savedRestoreTip
    ..rememberedOpenedProofs = a.exportOpenedProofs()
    ..rememberedNotes = a.exportNotesForSession()
    ..rememberedLockDebitRows = a.exportLockDebitRows()
    ..rememberedMerges = a.exportMergesForSession()
    ..rememberedNotesCovered = a.notesCovered
    ..rememberedBodyProof = a.bodyProofRequired
    ..rememberedBodyScanTo = a.bodyScanTo
    ..rememberedBodyLeaves = a.exportProvenLeaves()
    ..rememberedChainGenesis = a.chainGenesis
    ..rememberedTxs = [for (final t in a.transactions) if (t.kind != 'sample') t.toJson()]
    ..answerPublicNode()
    ..closureSendMode = kClosureModeBare;
  await session.persist();
  await _landed(session);
  w.notes = a.notes.length;
  w.spendableNanos = _nanosOf(a.spendableOwnedNanos(_id.address, paymentCode: _id.paymentCode));
  return w;
}

class _Load {
  int totalUs = 0, headersUs = 0, archiveUs = 0, replayUs = 0, mergesUs = 0, spendableUs = 0;
  int rowVisits = 0, notes = 0, merges = 0, spendableNanos = 0, rows = 0;
}

/// The ledger load from an unlocked session through to Spendable, in the
/// GUI login order ([archive]) or the CLI order (no archive).
_Load _load(_Wallet w, ShearSession s, {required bool archive}) {
  final r = _Load();
  final b = ShearLedger(pool: w.pool)..bindIdentity(_id);
  b.pinTestBook();
  // The checked headers saved beside the wallet file: the tip Spendable is
  // counted against.
  final hw = Stopwatch()..start();
  b.bindHeaderStore(verifiedHeaderStorePath(s.store.path));
  r.headersUs = hw.elapsedMicroseconds;
  final visits0 = debugHistoryRowVisits;
  final sw = Stopwatch()..start();
  b.prepareFullWalletUnlock();
  b.bindIdentity(_id);
  b.bindVaultDest(restFrame: _id.address, viewKey: _id.viewKey);
  b.restoreDests(s.rememberedDests);
  b.restoreStealthDests(s.rememberedStealth);
  b.restoreSealedTip(s.rememberedSealedHeight, genesis: s.rememberedChainGenesis);
  b.restoreOpenedProofs(s.rememberedOpenedProofs);
  var mark = sw.elapsedMicroseconds;
  if (archive && s.rememberedTxs.isNotEmpty) {
    applyUserArchive(b, {
      'dests': s.rememberedDests,
      'destCount': s.rememberedDestCount,
      'destIndex': s.rememberedDestIndex,
      'sealedHeight': s.rememberedSealedHeight,
      if (s.rememberedChainGenesis != null) 'chainGenesis': s.rememberedChainGenesis,
      'txs': s.rememberedTxs,
    });
  }
  r.archiveUs = sw.elapsedMicroseconds - mark;
  mark = sw.elapsedMicroseconds;
  b.restoreSessionNotes(s.rememberedNotes, covered: s.rememberedNotesCovered, paymentCode: _id.paymentCode);
  r.replayUs = sw.elapsedMicroseconds - mark;
  mark = sw.elapsedMicroseconds;
  b.restoreSessionMerges(s.rememberedMerges);
  b.restoreSessionLockDebits(s.rememberedLockDebitRows);
  b.restoreBodyScan(required: s.rememberedBodyProof, scanTo: s.rememberedBodyScanTo, leaves: s.rememberedBodyLeaves);
  b.applyPendingForkPoint();
  r.mergesUs = sw.elapsedMicroseconds - mark;
  mark = sw.elapsedMicroseconds;
  r.spendableNanos = _nanosOf(b.spendableOwnedNanos(_id.address, paymentCode: _id.paymentCode));
  r.spendableUs = sw.elapsedMicroseconds - mark;
  r.totalUs = sw.elapsedMicroseconds;
  r.rowVisits = debugHistoryRowVisits - visits0;
  r.notes = b.notes.length;
  r.merges = b.pendingMerges.length;
  r.rows = b.transactions.length;
  return r;
}

void main() {
  test('unlock stays linear in notes: 100, 400 and 1,000 notes with merge records', () async {
    const sizes = [
      [100, 2],
      [400, 3],
      [1000, 3],
    ];
    final wallets = <_Wallet>[];
    addTearDown(() {
      for (final w in wallets) {
        if (w.dir.existsSync()) w.dir.deleteSync(recursive: true);
      }
    });
    for (final c in sizes) {
      wallets.add(await _seal(c[0], c[1]));
    }
    final violations = <String>[];
    // order -> notes -> (median load us, visits per note)
    final med = <String, Map<int, int>>{};
    final work = <String, Map<int, double>>{};
    var warm = false;
    for (final w in wallets) {
      // The session unlock (file read, one Argon2id run, decrypt, decode):
      // reported, not gated here; the file load is another lane's work.
      final sessionUs = <int>[];
      late ShearSession s;
      for (var i = 0; i < 3; i++) {
        final sw = Stopwatch()..start();
        s = ShearSession(store: w.session.store);
        await s.loadOrCreate();
        expect(await s.unlock(_pw), isNotNull, reason: 'the sealed session opens');
        sessionUs.add(sw.elapsedMicroseconds);
      }
      final env = Map<String, dynamic>.from(jsonDecode(w.session.store.readAsStringSync()) as Map);
      final argonUs = <int>[];
      for (var i = 0; i < 3; i++) {
        final sw = Stopwatch()..start();
        await ShearLock.deriveKey(_pw, salt: base64Decode(env['salt'] as String));
        argonUs.add(sw.elapsedMicroseconds);
      }
      for (final archive in const [true, false]) {
        final order = archive ? 'gui' : 'cli';
        if (!warm) {
          // The first loads compile the code; they are not timed.
          for (var i = 0; i < 3; i++) {
            _load(w, s, archive: true);
            _load(w, s, archive: false);
          }
          warm = true;
        }
        final loads = <_Load>[];
        var spentUs = 0;
        for (var i = 0; i < _reps; i++) {
          final l = _load(w, s, archive: archive);
          loads.add(l);
          spentUs += l.totalUs;
          if (spentUs > _budgetMs * 1000) break;
        }
        final one = loads.first;
        final total = [for (final l in loads) l.totalUs];
        final p50 = _pct(total, 0.5);
        (med[order] ??= {})[w.count] = p50;
        (work[order] ??= {})[w.count] = one.rowVisits / one.notes;
        // ignore: avoid_print
        print('UNLOCK_SCALING notes=${w.count} order=$order restoredNotes=${one.notes} merges=${one.merges} '
            'historyRows=${one.rows} loads=${loads.length} loadP50Us=$p50 loadP95Us=${_pct(total, 0.95)} '
            'loadMinUs=${_pct(total, 0)} loadMaxUs=${_pct(total, 1)} '
            'headersP50Us=${_pct([for (final l in loads) l.headersUs], 0.5)} '
            'archiveP50Us=${_pct([for (final l in loads) l.archiveUs], 0.5)} '
            'replayP50Us=${_pct([for (final l in loads) l.replayUs], 0.5)} '
            'mergesP50Us=${_pct([for (final l in loads) l.mergesUs], 0.5)} '
            'spendableP50Us=${_pct([for (final l in loads) l.spendableUs], 0.5)} '
            'rowVisits=${one.rowVisits} visitsPerNote=${(one.rowVisits / one.notes).toStringAsFixed(2)} '
            'sessionUnlockP50Us=${_pct(sessionUs, 0.5)} argonP50Us=${_pct(argonUs, 0.5)} '
            'fileBytes=${w.session.store.lengthSync()}');
        for (final l in loads) {
          if (l.rowVisits != one.rowVisits) violations.add('${w.count} $order: row visits differ between loads');
        }
        if (one.spendableNanos != w.spendableNanos) {
          violations.add('${w.count} $order: Spendable ${one.spendableNanos} nanos, saved ${w.spendableNanos}');
        }
        if (one.notes != w.notes) violations.add('${w.count} $order: ${one.notes} notes, saved ${w.notes}');
        if (one.merges != w.merges) violations.add('${w.count} $order: ${one.merges} merges, saved ${w.merges}');
      }
    }
    for (final order in const ['gui', 'cli']) {
      final t = med[order]!, k = work[order]!;
      final r400 = t[400]! / t[100]!, r1000 = t[1000]! / t[100]!;
      // ignore: avoid_print
      print('UNLOCK_SCALING_RATIO order=$order t100Us=${t[100]} t400Us=${t[400]} t1000Us=${t[1000]} '
          'ratio400=${r400.toStringAsFixed(2)} ratio1000=${r1000.toStringAsFixed(2)} '
          'visitsPerNote100=${k[100]!.toStringAsFixed(2)} visitsPerNote400=${k[400]!.toStringAsFixed(2)} '
          'visitsPerNote1000=${k[1000]!.toStringAsFixed(2)}');
      if (r400 > _ratio400) violations.add('$order: 400 notes take ${r400.toStringAsFixed(1)}x the 100-note time (gate ${_ratio400}x)');
      if (r1000 > _ratio1000) {
        violations.add('$order: 1,000 notes take ${r1000.toStringAsFixed(1)}x the 100-note time (gate ${_ratio1000}x)');
      }
      if (t[1000]! > _capMs1000 * 1000) {
        violations.add('$order: the ledger load at 1,000 notes is ${t[1000]! ~/ 1000} ms (cap $_capMs1000 ms)');
      }
      for (final n in const [400, 1000]) {
        if (k[n]! > k[100]! * _workGrowth) {
          violations.add('$order: ${k[n]!.toStringAsFixed(1)} history-row visits per note at $n notes, '
              '${k[100]!.toStringAsFixed(1)} at 100 (not linear)');
        }
      }
    }
    expect(violations, isEmpty, reason: violations.join('; '));
  }, timeout: const Timeout(Duration(minutes: 120)));
}
