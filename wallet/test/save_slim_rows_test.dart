// combined-1120 save, owner card 25 Nov "(a) slim + native cipher", part 1:
// a body-proven note is saved without its range proof. The proof is 94% of
// the wallet file and no code reads a stored one again: it is checked once,
// at acceptance, from the node's row. A note not yet body-proven keeps it.
//
// A wallet loaded from slim rows must behave as one that holds every proof:
// the same Spendable to the nano at every block, equal to what a send can
// use; a merge (a real FS-1 spend) proven from the slim-loaded notes, mined,
// reorged out and mined again. An old full file opens and is saved slim the
// next time.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_fs1.dart' show fs1ReadyHeight, kFs1AnchorQuantum;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';

import 'support/sealed_book.dart';
import 'support/scanned_book.dart';

const _pw = 'slim-rows-pass-1';
const _nanos = 200000000;
const _count = 10;

/// The pool double: serves the live note set and records each posted spend.
class _Pool extends SealedNotePool {
  final List<Map<String, dynamic>> sends = [];
  List<String> chainTags = const [];

  @override
  Future<Map<String, dynamic>> fluxset({String? since}) async => servedFluxset(spendTags: chainTags);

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
    lastSendBase = baseUrl;
    lastSendWalkThrew = false;
    sends.add(body);
    return {'ok': true, 'tx': {'id': 'tx-${sends.length}', 'from': from, 'to': to, 'nanos': nanosWire, 'kind': kind ?? 'send'}};
  }
}

typedef _Wallet = ({ShearLedger ledger, _Pool pool});

/// The notes every wallet of this file holds: real sealed notes, mined at or
/// below the pin and body-proven, each with its range proof.
class _Fixture {
  _Fixture() : id = createIdentity() {
    seed = seedOf(id);
    final probe = ShearLedger()..bindIdentity(id);
    dest = probe.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    dests = probe.exportedDests();
    stealth = probe.exportStealthDests();
    final top = (_count ~/ kFs1AnchorQuantum) * kFs1AnchorQuantum;
    for (var i = 0; i < _count; i++) {
      final at = 1 + i <= top ? 1 + i : top;
      notes.add(sealedNoteOn(dest, seed, _nanos, height: at)..['bodyProven'] = true);
    }
  }

  final ShearIdentity id;
  late final Uint8List seed;
  late final String dest;
  late final List<String> dests;
  late final Map<String, String> stealth;
  final List<Map<String, dynamic>> notes = [];
  int get tip => _count + ShearLedger.spendableConfirmations;

  /// A wallet whose book is [rows] (session rows, or live note maps).
  /// [txs] are the saved history rows, applied as the app applies them at
  /// unlock (before the notes). [savedDests] and [savedStealth] are the dests
  /// and stealth keys the wallet saved (the app restores the session's, which
  /// hold every dest the wallet made since, such as a merge's output dest);
  /// without them, the ones this fixture started with.
  _Wallet load(Object rows,
      {Object? merges,
      List<Map<String, dynamic>>? txs,
      List<String>? savedDests,
      Map<String, String>? savedStealth,
      int? at}) {
    final dests = savedDests ?? this.dests;
    final stealth = savedStealth ?? this.stealth;
    final pool = _Pool();
    final ledger = ShearLedger(pool: pool)..bindIdentity(id);
    pool.follow = ledger;
    ledger.spendSeed = seed;
    ledger.autoConsolidate = false;
    ledger.restoreDests(dests);
    ledger.restoreStealthDests(stealth);
    if (txs != null && txs.isNotEmpty) {
      applyUserArchive(ledger, {'dests': dests, 'stealth': stealth, 'sealedHeight': at ?? tip, 'txs': txs});
    }
    for (final n in notes) {
      pool.addLive(n, n['height'] as int);
    }
    ledger.restoreSessionNotes(rows, paymentCode: id.paymentCode);
    if (merges != null) ledger.restoreSessionMerges(merges);
    ledger.pinTestBook();
    ledger.noteLiveHeight(at ?? tip);
    ledger.settleTo(at ?? tip);
    ledger.scanToTip();
    ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
    return (ledger: ledger, pool: pool);
  }

  /// Every note as a session row with its range proof: the rows of a wallet
  /// file written before this change (and of a wallet that never dropped one).
  List<Map<String, dynamic>> get fullRows => [for (final n in notes) _row(n) as Map<String, dynamic>];

  int spendable(ShearLedger l) {
    l.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
    return l.spendableOwnedNanos(id.address, paymentCode: id.paymentCode).toInt();
  }

  int pending(ShearLedger l) => l.pendingNanos(id.address, paymentCode: id.paymentCode).toInt();

  /// The home screen's Pending line (main.dart paints unminedChangeNanos).
  int paintedPending(ShearLedger l) =>
      l.unminedChangeNanos(id.address, paymentCode: id.paymentCode).toInt();

  /// What a send can use now.
  int sendable(ShearLedger l) => l.plannerSelectableNanos(id.address, paymentCode: id.paymentCode).toInt();

  Future<void> sync(_Wallet w) => w.ledger.syncCreditsNanos(id.address, paymentCode: id.paymentCode);

  Future<int> merge(_Wallet w) => w.ledger.consolidateSpendableNotes(
      restFrame: id.address, paymentCode: id.paymentCode, spendSeed: seed, allowPublicHttp: true, publicNode: false);
}

Future<ShearSession> _session(String path, _Fixture f, {List<Map<String, dynamic>>? notes}) async {
  final s = ShearSession(store: File(path));
  await s.loadOrCreate();
  s.identity = f.id;
  await s.setPassword(_pw);
  if (notes != null) {
    s.rememberedNotes = notes;
    await s.persist();
  }
  return s;
}

Future<ShearSession> _unlocked(String path) async {
  final s = ShearSession(store: File(path));
  await s.loadOrCreate();
  await s.unlock(_pw);
  return s;
}

/// A live note as a session row: every byte field as {__b64: ...}, the
/// encoding a save uses. With the range proof left in, it is the row a
/// wallet before this change saved.
Object? _row(Object? v) {
  if (v is Uint8List) return <String, String>{'__b64': base64Encode(v)};
  if (v is Map) return <String, dynamic>{for (final e in v.entries) e.key.toString(): _row(e.value)};
  if (v is List) return [for (final x in v) _row(x)];
  return v;
}

void main() {
  late Directory dir;
  late String path;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('shear-slim-rows-');
    path = '${dir.path}/session.json';
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('a body-proven note is saved without its range proof and under 2 KB; a note not yet proven keeps its proof',
      () async {
    final f = _Fixture();
    final w = f.load(f.fullRows);
    // One more note the body scan has not proven yet (a read-page note).
    final fresh = sealedNoteOn(f.dest, f.seed, _nanos, height: f.tip);
    w.ledger.rememberNote(fresh);
    expect(w.ledger.notes.where((n) => n['rangeProof'] is Uint8List), hasLength(_count + 1),
        reason: 'the fixture holds a real range proof on every note');

    final rows = w.ledger.exportNotesForSession();
    expect(rows, hasLength(_count + 1));
    var proven = 0;
    for (final row in rows) {
      final live = w.ledger.notes.firstWhere((n) => base64Encode(n['commit'] as Uint8List) == (row['commit'] as Map)['__b64']);
      if (row['bodyProven'] == true) {
        proven++;
        expect(row.containsKey('rangeProof'), isFalse, reason: 'a body-proven note is saved without its range proof');
        expect(utf8.encode(jsonEncode(row)).length, lessThan(2000), reason: 'a body-proven row is under 2 KB of plaintext');
        // Nothing else leaves the row: every other field of the live note is saved.
        expect(row.keys.toSet(), live.keys.toSet()..remove('rangeProof'));
      } else {
        expect(row['rangeProof'], isA<Map>(), reason: 'a note not yet body-proven keeps its range proof');
        expect(row.keys.toSet(), live.keys.toSet());
      }
    }
    expect(proven, _count);

    // The file: about 1.1 KB per body-proven note, not about 27 KB.
    final s = await _session(path, f, notes: rows);
    final withProofs = f.fullRows;
    expect(withProofs.every((r) => r['bodyProven'] == true && r['rangeProof'] is Map), isTrue);
    expect(File(path).lengthSync(), lessThan(_count * 2700 + 30000 + 8000),
        reason: 'the file holds $_count slim rows and one full row');
    s.rememberedNotes = withProofs;
    await s.persist();
    expect(File(path).lengthSync(), greaterThan(_count * 20000), reason: 'the same rows with their proofs are 20 KB each');
  });

  test('an old full file opens, shows the same Spendable, and is saved slim the next time', () async {
    final f = _Fixture();
    final before = f.load(f.fullRows);
    final want = f.spendable(before.ledger);
    expect(want, _count * _nanos);
    // The file as a wallet before this change wrote it: every row with its proof.
    final old = f.fullRows;
    expect(old.every((r) => r['rangeProof'] is Map), isTrue);
    await _session(path, f, notes: old);
    final fullBytes = File(path).lengthSync();

    final s = await _unlocked(path);
    expect(s.rememberedNotes.every((r) => r['rangeProof'] is Map), isTrue, reason: 'the old file still opens whole');
    final w = f.load(s.rememberedNotes);
    expect(w.ledger.notes.every((n) => n['rangeProof'] is Uint8List), isTrue);
    expect(f.spendable(w.ledger), want);
    expect(f.sendable(w.ledger), want, reason: 'Spendable is what a send can use');

    // The next save writes slim rows; no full row is written again.
    s.rememberedNotes = w.ledger.exportNotesForSession();
    await s.persist();
    expect(File(path).lengthSync(), lessThan(fullBytes ~/ 8), reason: 'the file was $fullBytes bytes with the proofs');
    final again = await _unlocked(path);
    expect(again.rememberedNotes, hasLength(_count));
    expect(again.rememberedNotes.any((r) => r.containsKey('rangeProof')), isFalse);
    final slim = f.load(again.rememberedNotes);
    expect(slim.ledger.notes.any((n) => n.containsKey('rangeProof')), isFalse,
        reason: 'a wallet loaded from the slim file holds no range proof');
    expect(f.spendable(slim.ledger), want);
    expect(f.sendable(slim.ledger), want);
    // And its own save is the same rows: slim in, slim out, nothing lost.
    expect(jsonEncode(slim.ledger.exportNotesForSession()), jsonEncode(again.rememberedNotes));
  });

  test(
      'slim-loaded and full wallets: Spendable equal to the nano at every block and equal to what a send can use; '
      'a merge proven from slim notes is mined, reorged out and mined again', () async {
    final f = _Fixture();
    // The full wallet never drops a proof. The slim wallet is loaded from a
    // session file whose rows are slim.
    var full = f.load(f.fullRows);
    final s = await _session(path, f, notes: f.load(f.fullRows).ledger.exportNotesForSession());
    var slim = f.load((await _unlocked(path)).rememberedNotes);
    expect(slim.ledger.notes.any((n) => n.containsKey('rangeProof')), isFalse);
    expect(full.ledger.notes.every((n) => n['rangeProof'] is Uint8List), isTrue);

    var blocks = 0;
    void same(String at) {
      blocks++;
      final a = f.spendable(full.ledger);
      final b = f.spendable(slim.ledger);
      expect(b, a, reason: 'Spendable, slim against full, $at');
      expect(f.pending(slim.ledger), f.pending(full.ledger), reason: 'Pending, slim against full, $at');
      expect(f.sendable(slim.ledger), b, reason: 'slim: Spendable is what a send can use, $at');
      expect(f.sendable(full.ledger), a, reason: 'full: Spendable is what a send can use, $at');
    }

    same('at the start');
    expect(f.spendable(slim.ledger), _count * _nanos);

    // A merge round on each: a real FS-1 spend over the stored notes.
    expect(await f.merge(full), 1);
    expect(await f.merge(slim), 1, reason: 'a merge is proven and posted from notes that hold no range proof');
    expect(slim.pool.sends, hasLength(1));
    same('with the merge posted');

    // Both wallets are saved and loaded again mid-flight (notes, merge
    // records and history rows, as the app restores them at unlock): the
    // slim one from the session file, the full one from rows that still
    // carry every range proof. Each goes on from what it loaded.
    final pendingPosted = f.paintedPending(full.ledger);
    final spendablePosted = f.spendable(full.ledger);
    expect(pendingPosted, greaterThan(0), reason: 'the merge in flight shows in Pending');
    List<Map<String, dynamic>> txsOf(ShearLedger l) => [
          for (final t in l.transactions)
            if (t.kind != 'sample') t.toJson(),
        ];
    // What the app saves before a merge body leaves (its merge hook saves the
    // whole ledger): the dests and stealth keys with the notes and records.
    s
      ..rememberedDests = slim.ledger.exportedDests()
      ..rememberedStealth = slim.ledger.exportStealthDests()
      ..rememberedNotes = slim.ledger.exportNotesForSession()
      ..rememberedMerges = slim.ledger.exportMergesForSession()
      ..rememberedTxs = txsOf(slim.ledger);
    await s.persist();
    final mid = await _unlocked(path);
    expect(mid.rememberedNotes.where((r) => r['bodyProven'] == true && r.containsKey('rangeProof')), isEmpty);
    final slimSends = slim.pool.sends;
    expect(mid.rememberedStealth.length, greaterThan(f.stealth.length),
        reason: 'the merge made a stealth dest for its output; the save holds its key');
    slim = f.load(mid.rememberedNotes,
        merges: mid.rememberedMerges,
        txs: mid.rememberedTxs,
        savedDests: mid.rememberedDests,
        savedStealth: mid.rememberedStealth);
    slim.pool.sends.addAll(slimSends);
    final fullSends = full.pool.sends;
    final fullMidRows = [
      for (final n in full.ledger.notes)
        if (n['verified'] == true) _row(n) as Map<String, dynamic>,
    ];
    expect(fullMidRows.where((r) => r['bodyProven'] == true).every((r) => r['rangeProof'] is Map), isTrue);
    full = f.load(
      jsonDecode(jsonEncode(fullMidRows)) as List,
      merges: jsonDecode(jsonEncode(full.ledger.exportMergesForSession())),
      txs: txsOf(full.ledger),
      savedDests: full.ledger.exportedDests(),
      savedStealth: full.ledger.exportStealthDests(),
    );
    full.pool.sends.addAll(fullSends);
    expect(slim.ledger.pendingMerges, hasLength(1));
    expect(full.ledger.pendingMerges, hasLength(1));
    expect(slim.ledger.notes.any((n) => n['bodyProven'] == true && n.containsKey('rangeProof')), isFalse);
    expect(slim.ledger.notes.where((n) => n['bodyProven'] != true && n['rangeProof'] is Uint8List), hasLength(1),
        reason: 'the merge output is not body-proven yet: it keeps its range proof through the save');
    for (final (name, w) in [('slim', slim), ('full', full)]) {
      expect(f.paintedPending(w.ledger), pendingPosted,
          reason: '$name: the merge in flight still shows in Pending after the reload');
      expect(f.spendable(w.ledger), spendablePosted, reason: '$name: Spendable is the same after the reload');
    }
    same('after both wallets were saved and loaded again');

    // Each wallet's own merge is mined on its own chain (the bodies differ:
    // each proof has its own randomness), block by block to the depth a
    // send needs.
    final chains = <_Wallet, BodyChain>{};
    for (final w in [full, slim]) {
      final chain = BodyChain(tip: w.ledger.bookTip);
      w.pool.bodyChain = chain;
      chains[w] = chain;
    }
    Future<void> mineMergeAt(int h) async {
      for (final w in [full, slim]) {
        chains[w]!.mineSpend(h, w.pool.sends.single);
        w.pool.chainTags = (w.ledger.pendingMerges.single['inputTags'] as List).cast<String>();
        await f.sync(w);
      }
    }

    Future<void> extendTo(int h) async {
      for (final w in [full, slim]) {
        chains[w]!.extendTo(h);
        await f.sync(w);
      }
    }

    // The first follow after the reload.
    await extendTo(f.tip);
    same('after the first follow of the reloaded wallets');

    final h = f.tip + 1;
    await mineMergeAt(h);
    expect(slim.ledger.pendingMerges.single['state'], 'mined');
    same('with the merge mined at $h');
    await extendTo(h + 1);
    same('one block on');

    // A reorg below the block that holds the merge output: the note loses
    // its block and its body proof on both wallets.
    for (final w in [full, slim]) {
      chains[w]!.reorgFrom(h, newTip: h + 3);
      w.pool.chainTags = const [];
      await f.sync(w);
    }
    expect(slim.ledger.pendingMerges.single['state'], 'posted');
    same('after a reorg below the merge block');

    // Mined again on the new branch, then every block to the floor.
    final h2 = h + 4;
    await mineMergeAt(h2);
    expect(slim.ledger.pendingMerges.single['state'], 'mined');
    same('with the merge mined again at $h2');
    final floor = h2 + ShearLedger.spendableConfirmations;
    final ready = fs1ReadyHeight(h2)! - 1;
    final last = floor > ready ? floor : ready;
    for (var at = h2 + 1; at <= last; at++) {
      await extendTo(at);
      same('at block $at');
    }
    expect(f.pending(slim.ledger), 0, reason: 'the merged output matured');
    final fee = (slim.pool.sends.single['fee'] as num).toInt();
    expect(f.spendable(slim.ledger), _count * _nanos - fee, reason: 'everything but the merge fee is Spendable again');
    expect(blocks, greaterThan(12));

    // The slim wallet's save after all this still holds no proof of a
    // body-proven note, and the full wallet's save is the same size class.
    final rows = slim.ledger.exportNotesForSession();
    expect(rows.where((r) => r['bodyProven'] == true && r.containsKey('rangeProof')), isEmpty);
    final fullRows = full.ledger.exportNotesForSession();
    expect(fullRows.where((r) => r['bodyProven'] == true && r.containsKey('rangeProof')), isEmpty,
        reason: 'a wallet that held every proof saves slim rows too');
  }, timeout: const Timeout(Duration(minutes: 20)));
}
