import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_admit_ffi.dart' show debugEnforceRangeOffUi;
import 'package:shear_wallet/shear_body_scan.dart';
import 'package:shear_wallet/shear_ed25519.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_pack.dart';
import 'package:shear_wallet/shear_read_open.dart' show ReadBlockOpen;
import 'package:shear_wallet/shear_reserve.dart' show reserveLockLeaves;
import 'package:shear_wallet/shear_vault_reward.dart';
import 'package:shear_wallet/shear_ristretto.dart'
    show debugScalarMults, mulBytes, mulGBytes, ristrettoNativeLoaded, scalarBytes, scalarFromU64;
import 'package:shear_wallet/shear_withdraw.dart' show vaultLeafCommitEpochOf, vaultLeafEpochOf, vaultLeafNote;

import 'support/spend_chain.dart';

// R01b stage 6 follow-up: a wallet restored from its seed listed no π lock
// ("locks":[]) while the original listed lock@42. The wallet lock body posts
// the lock output without its blind (nanos 0, no noteCommit or admitPub) and
// the leaf as the tx-level vaultLockNote, so the body scan skipped it. The
// lock is rebuilt from (seed, lockIndex), as at lock time, and must match the
// chain bytes.

const _height = 42;
const _epoch = 0;

void main() {
  test('a restored wallet lists its π lock as the original does', () {
    final f = _fixture(lockIndex: 0);
    final out = scanSealedVouts({
      'vouts': f.rows,
      'dests': [f.dest],
      'dest': f.dest,
      'spendSeed': f.seed,
    });
    final locks = [
      for (final n in (out['notes'] as List))
        if ((n as Map)['kind'] == 'lock') n,
    ];
    // The fixture is a real lock tx: its change is found under the change key.
    expect((out['notes'] as List).where((n) => (n as Map)['kind'] != 'lock'), hasLength(1),
        reason: 'the lock change is found');
    expect(locks, hasLength(1), reason: 'the body scan finds the lock output');
    _expectSameLock(Map<String, dynamic>.from(locks.single), f);
  });

  test('the restored lock reaches the book of a ledger', () {
    final f = _fixture(lockIndex: 0);
    final ledger = ShearLedger()..bindIdentity(f.id);
    ledger.ingestSealedVouts(f.rows, spendSeed: f.seed, dest: f.dest);
    final locks = ledger.notes.where((n) => n['kind'] == 'lock').toList();
    expect(locks, hasLength(1), reason: 'the ledger keeps the restored lock');
    _expectSameLock(locks.single, f);
    expect(isVaultLockNote(locks.single), isTrue, reason: 'a lock never counts as Spendable');
  });

  test('a lock index past the scan floor is found when the scan end names it', () {
    final f = _fixture(lockIndex: kLockIndexFloor + 3);
    final input = <String, dynamic>{
      'vouts': f.rows,
      'dests': [f.dest],
      'dest': f.dest,
      'spendSeed': f.seed,
      'lockChangeEnd': kLockIndexFloor + 3 + kLockIndexGap,
    };
    // The progressive body scan goes through scanSealedWire; it must carry the
    // scan end, or a lock change (or lock) past index 63 is never found.
    final out = scanSealedWire(input);
    final kinds = [for (final n in (out['notes'] as List)) (n as Map)['kind']];
    expect(kinds.where((k) => k != 'lock'), isNotEmpty, reason: 'the lock change is found');
    expect(kinds, contains('lock'), reason: 'the lock is found');
  });

  // Review round 1 (CA P2-2, WH P2-1): the Vault read rebuilds the lock from
  // the tranche book with no output commit, and rememberNote merged only by
  // commit. When that read ran before the body scan reached the lock block,
  // the restored wallet listed its one π lock twice.
  test('a tranche-book lock and the scanned lock are one row, in either order', () {
    for (final trancheFirst in const [true, false]) {
      final order = trancheFirst ? 'tranche book first' : 'body scan first';
      final f = _fixture(lockIndex: 0);
      final ledger = ShearLedger()..bindIdentity(f.id);
      void tranche() => ledger.rememberDerivedLockLeaves([f.tranche]);
      void scan() => ledger.ingestSealedVouts(f.rows, spendSeed: f.seed, dest: f.dest);
      if (trancheFirst) {
        tranche();
        expect(ledger.notes.where((n) => n['kind'] == 'lock'), hasLength(1), reason: '$order: the tranche lock');
        scan();
      } else {
        scan();
        tranche();
      }
      final locks = ledger.notes.where((n) => n['kind'] == 'lock').toList();
      expect(locks, hasLength(1), reason: '$order: one π lock, one row');
      _expectSameLock(locks.single, f);
    }
  });

  // Review round 2 (CA P3-4): adoptCreditFollow installs the worker's notes,
  // then re-adds the rows this ledger kept. A tranche-book lock kept on the
  // UI must join the scanned row the follow brought, or a restored wallet
  // whose Vault read ran before the follow lists its π lock twice.
  test('a tranche-book lock kept across a credit follow joins the followed scanned row', () async {
    final f = _fixture(lockIndex: 0, lockEpoch: 2);
    final scanned = ShearLedger()..bindIdentity(f.id);
    scanned.ingestSealedVouts(f.rows, spendSeed: f.seed, dest: f.dest);
    expect(scanned.notes.where((n) => n['kind'] == 'lock'), hasLength(1), reason: 'the worker scanned the lock');
    final ledger = ShearLedger()..bindIdentity(f.id);
    ledger.rememberDerivedLockLeaves([f.tranche]);
    final kept = ledger.notes.where((n) => n['kind'] == 'lock').toList();
    expect(kept, hasLength(1), reason: 'the Vault read kept the tranche lock');
    expect(kept.single['commit'], isNull, reason: 'the tranche lock has no output commit');
    await ledger.adoptCreditFollow({'notes': _followNotes(scanned, f), 'restFrame': f.id.address});
    final locks = ledger.notes.where((n) => n['kind'] == 'lock').toList();
    expect(locks, hasLength(1), reason: 'one π lock, one row, after the follow');
    _expectSameLock(locks.single, f);
  });

  // Review round 2 (CA P3-5): the join took the later row's fields, so on the
  // follow path a tranche-book row overrode the chain-scanned lock. A tranche
  // book that lists the portal twice (epochs 2 and 3) gave epochs [2, 3]
  // there and [2] on the direct path. The scanned row's fields win in either
  // order.
  test('the scanned lock\'s fields win the join in either order', () async {
    final f = _fixture(lockIndex: 0, lockEpoch: 2);
    final book = [f.tranche, {...f.tranche, 'epoch': 3}];
    // Direct: the tranche book first, then the body scan.
    final direct = ShearLedger()..bindIdentity(f.id);
    direct.rememberDerivedLockLeaves(book);
    direct.ingestSealedVouts(f.rows, spendSeed: f.seed, dest: f.dest);
    final a = direct.notes.where((n) => n['kind'] == 'lock').toList();
    expect(a, hasLength(1), reason: 'direct: one row');
    _expectSameLock(a.single, f);
    // Follow: the scanned row is installed, then the kept tranche row joins it.
    final scanned = ShearLedger()..bindIdentity(f.id);
    scanned.ingestSealedVouts(f.rows, spendSeed: f.seed, dest: f.dest);
    final ledger = ShearLedger()..bindIdentity(f.id);
    ledger.rememberDerivedLockLeaves(book);
    expect(ledger.notes.where((n) => n['kind'] == 'lock').single['epochs'], [2, 3],
        reason: 'the tranche row lists every epoch the book names');
    await ledger.adoptCreditFollow({'notes': _followNotes(scanned, f), 'restFrame': f.id.address});
    final c = ledger.notes.where((n) => n['kind'] == 'lock').toList();
    expect(c, hasLength(1), reason: 'follow: one row');
    _expectSameLock(c.single, f);
  });

  // Full build v12r3-green24 (vault_fix_v12_test "two matured leaves of one
  // portal are one withdraw of their sum"): the lock join took the portal id
  // as the lock, so two distinct leaves of one portal became one row and the
  // withdraw lost one. A lock is its 64-byte leaf. On the restore path the π
  // lock (tranche book and body scan) and another leaf of the same portal
  // stay two rows in any order, and both reach the withdraw.
  test('two leaves of one portal stay two rows on the restore path, in any order', () {
    for (final order in const ['other leaf first', 'restore first', 'scan, other leaf, tranche book']) {
      final f = _fixture(lockIndex: 0, lockEpoch: 2);
      final scalar = scalarBytes(scalarFromU64(BigInt.from(7)));
      final blind = scalarBytes(scalarFromU64(BigInt.from(11)));
      // Every Vault leaf is one π (the node releases one π per retired leaf).
      final otherNote = vaultLeafNote(amount: kPiSheNanos, scalar: scalar, blind: blind, unlock: 0);
      final other = <String, dynamic>{
        'kind': 'lock',
        'scalar': scalar,
        'blind': blind,
        'note': otherNote,
        'unlock': 0,
        'amount': kPiSheNanos,
        'epochs': <int>[2],
        'withdrawPeriod': 2,
        'portalId': f.tranche['portalId'],
        'lockIndex': 0,
      };
      final book = [
        f.tranche,
        {'portalId': f.tranche['portalId'], 'epoch': 2, 'commit': _hexOf(otherNote.sublist(32, 64))},
      ];
      final ledger = ShearLedger()..bindIdentity(f.id);
      void tranche() => ledger.rememberDerivedLockLeaves(book);
      void scan() => ledger.ingestSealedVouts(f.rows, spendSeed: f.seed, dest: f.dest);
      void otherLeaf() => ledger.rememberNote(Map<String, dynamic>.from(other));
      switch (order) {
        case 'other leaf first':
          otherLeaf();
          tranche();
          expect(ledger.notes.where((n) => n['kind'] == 'lock'), hasLength(2),
              reason: '$order: the tranche book rebuilds the π lock beside the other leaf');
          scan();
        case 'restore first':
          tranche();
          scan();
          otherLeaf();
        default:
          scan();
          otherLeaf();
          tranche();
      }
      final locks = ledger.notes.where((n) => n['kind'] == 'lock').toList();
      expect(locks, hasLength(2), reason: '$order: two leaves, two rows');
      final pi = locks.singleWhere((n) => _hexOf(n['note']) == _hexOf(f.original['note']));
      _expectSameLock(pi, f);
      final kept = locks.singleWhere((n) => _hexOf(n['note']) == _hexOf(otherNote));
      expect(kept['amount'], kPiSheNanos, reason: '$order: the other leaf keeps its amount');
      expect(kept['withdrawPeriod'], 2, reason: '$order: the other leaf keeps its own fields');
      expect(kept['commit'], isNull, reason: '$order: the other leaf takes no output commit');
      final leaves = reserveLockLeaves(ledger.notes)!;
      expect(leaves, hasLength(2), reason: '$order: both leaves reach the withdraw');
      expect(leaves.fold<int>(0, (s, l) => s + (l['amount'] as int)), 2 * kPiSheNanos,
          reason: '$order: the withdraw is their sum');
    }
  });

  // The π lock counts as known only on its own portal: a row that carries its
  // blind and leaf under another portal id does not hide it from the rebuild,
  // and the two rows do not join (the portals differ).
  test('a row of another portal does not stand for the π lock', () {
    final f = _fixture(lockIndex: 0, lockEpoch: 2);
    final ledger = ShearLedger()..bindIdentity(f.id);
    ledger.rememberNote({
      'kind': 'lock',
      'scalar': f.original['scalar'],
      'blind': f.original['blind'],
      'note': f.original['note'],
      'unlock': f.original['unlock'],
      'amount': kPiSheNanos,
      'portalId': 'ab' * 32,
      'epochs': <int>[2],
    });
    ledger.rememberDerivedLockLeaves([f.tranche]);
    final locks = ledger.notes.where((n) => n['kind'] == 'lock').toList();
    expect(locks, hasLength(2), reason: 'the rebuild adds the π lock on its own portal');
    final pi = locks.singleWhere((n) => '${n['portalId']}'.toLowerCase() == f.tranche['portalId']);
    expect(pi['lockEpoch'], 2);
    expect(_hexOf(pi['note']), _hexOf(f.original['note']));
  });

  // Review round 4 (CA P3-1): a session or follow row of the π lock can reach
  // rememberNote with its leaf and output commit but no portal id. It joins
  // the tranche-book row of its portal, so the withdraw counts π once.
  test('a scanned lock row with no portal id joins the tranche-book row, and π counts once', () {
    final f = _fixture(lockIndex: 0, lockEpoch: 2);
    final ledger = ShearLedger()..bindIdentity(f.id);
    ledger.rememberDerivedLockLeaves([f.tranche]);
    ledger.rememberNote(Map<String, dynamic>.from(f.original)..remove('portalId'));
    final locks = ledger.notes.where((n) => n['kind'] == 'lock').toList();
    expect(locks, hasLength(1), reason: 'one π lock, one row');
    expect(_hexOf(locks.single['commit']), _hexOf(f.original['commit']), reason: 'the row takes the output commit');
    expect('${locks.single['portalId']}'.toLowerCase(), f.tranche['portalId'], reason: 'the row keeps its portal');
    final leaves = reserveLockLeaves(ledger.notes)!;
    expect(leaves, hasLength(1), reason: 'one leaf reaches the withdraw');
    expect(leaves.fold<int>(0, (s, l) => s + (l['amount'] as int)), kPiSheNanos, reason: 'the withdraw counts π once');
  });

  // Review round 4 (VS4-1): the rebuild counts the π lock as known only from
  // a row of its portal with its scalar, leaf and blind. Rows from a follow or
  // a stored session reach rememberNote unchecked; one with the π blind but no
  // leaf or no scalar does not stop the rebuild, so π reaches the withdraw.
  test('a row with the π blind but no leaf or no scalar does not stand for the π lock', () {
    final f = _fixture(lockIndex: 0, lockEpoch: 2);
    for (final drop in const [
      ['note', 'scalar'],
      ['note'],
      ['scalar'],
    ]) {
      final why = 'no ${drop.join(' and no ')}';
      final ledger = ShearLedger()..bindIdentity(f.id);
      ledger.rememberNote(<String, dynamic>{
        'kind': 'lock',
        'scalar': f.original['scalar'],
        'blind': f.original['blind'],
        'note': f.original['note'],
        'unlock': f.original['unlock'],
        'amount': kPiSheNanos,
        'portalId': f.tranche['portalId'],
        'epochs': <int>[2],
      }..removeWhere((k, _) => drop.contains(k)));
      ledger.rememberDerivedLockLeaves([f.tranche]);
      final leaves = reserveLockLeaves(ledger.notes);
      expect(leaves, hasLength(1), reason: '$why: the rebuild adds the π lock');
      expect(_hexOf(leaves!.single['note']), _hexOf(f.original['note']), reason: '$why: its leaf');
      expect(leaves.single['amount'], kPiSheNanos, reason: '$why: π reaches the withdraw');
    }
  });

  // Review round 5 (VS5-1): the known check takes a row's note as the π leaf
  // only when it is a 64-byte leaf, as sameVaultLock does. A row with the π
  // blind and scalar but a note of another length (empty, 32, 63 or 65 bytes)
  // does not stop the rebuild, so the π leaf reaches the withdraw.
  test('a row with the π blind but a note that is not a 64-byte leaf does not stand for the π lock', () {
    final f = _fixture(lockIndex: 0, lockEpoch: 2);
    final leaf = Uint8List.fromList(List<int>.from(f.original['note'] as List));
    expect(leaf, hasLength(64));
    final bad = <String, Uint8List>{
      'empty': Uint8List(0),
      '32 bytes': Uint8List(32),
      'the leaf commit half (32 bytes)': leaf.sublist(32, 64),
      'the leaf less its last byte (63 bytes)': leaf.sublist(0, 63),
      'the leaf and one byte more (65 bytes)': Uint8List.fromList([...leaf, 0]),
    };
    for (final e in bad.entries) {
      final why = 'note ${e.key}';
      final ledger = ShearLedger()..bindIdentity(f.id);
      ledger.rememberNote(<String, dynamic>{
        'kind': 'lock',
        'scalar': f.original['scalar'],
        'blind': f.original['blind'],
        'note': e.value,
        'unlock': f.original['unlock'],
        'amount': kPiSheNanos,
        'portalId': f.tranche['portalId'],
        'epochs': <int>[2],
      });
      ledger.rememberDerivedLockLeaves([f.tranche]);
      final leaves = reserveLockLeaves(ledger.notes) ?? const <Map<String, Object?>>[];
      final pi = leaves.where((l) => _hexOf(l['note']) == _hexOf(leaf)).toList();
      expect(pi, hasLength(1), reason: '$why: the rebuild adds the π leaf');
      expect(pi.single['amount'], kPiSheNanos, reason: '$why: π reaches the withdraw');
      final locks = ledger.notes.where((n) => n['kind'] == 'lock').toList();
      final rebuilt = locks.singleWhere((n) => _hexOf(n['note']) == _hexOf(leaf));
      expect(rebuilt['lockEpoch'], 2, reason: '$why: at its lock epoch');
    }
  });

  // Review round 6 (CA6-1, VS6-1): a lock row whose note is not a 64-byte
  // leaf is not a withdraw leaf, even when it carries the amount and its
  // first 64 bytes are the π leaf: the withdraw counts π once.
  test('a lock row whose note is not a 64-byte leaf is not a withdraw leaf', () {
    final f = _fixture(lockIndex: 0, lockEpoch: 2);
    final leaf = Uint8List.fromList(List<int>.from(f.original['note'] as List));
    final bad = <String, Uint8List>{
      'empty': Uint8List(0),
      '32 bytes': Uint8List(32),
      'the leaf less its last byte (63 bytes)': leaf.sublist(0, 63),
      'the leaf and one byte more (65 bytes)': Uint8List.fromList([...leaf, 0]),
      'the leaf and 32 bytes more (96 bytes)': Uint8List.fromList([...leaf, ...Uint8List(32)]),
    };
    for (final e in bad.entries) {
      final why = 'note ${e.key}';
      final ledger = ShearLedger()..bindIdentity(f.id);
      ledger.rememberNote(<String, dynamic>{
        'kind': 'lock',
        'scalar': f.original['scalar'],
        'blind': f.original['blind'],
        'note': e.value,
        'unlock': f.original['unlock'],
        'amount': kPiSheNanos,
        'portalId': f.tranche['portalId'],
        'epochs': <int>[2],
      });
      ledger.rememberDerivedLockLeaves([f.tranche]);
      final leaves = reserveLockLeaves(ledger.notes) ?? const <Map<String, Object?>>[];
      expect(leaves.map((l) => (l['note'] as List).length), everyElement(64), reason: '$why: a 64-byte leaf');
      expect(leaves, hasLength(1), reason: '$why: only the π leaf');
      expect(_hexOf(leaves.single['note']), _hexOf(leaf), reason: '$why: the π leaf');
      expect(leaves.single['amount'], kPiSheNanos, reason: '$why: π once');
    }
  });

  // Review round 6 (VS6-2): the known check reads the stored leaf in each
  // form the book keeps it (bytes, hex, a number list); a held lock in any of
  // them walks nothing on a Vault read.
  test('a lock the book holds as bytes, hex or a number list walks nothing', () {
    final f = _fixture(lockIndex: 0, lockEpoch: 2);
    final leaf = Uint8List.fromList(List<int>.from(f.original['note'] as List));
    final forms = <String, Object>{
      'bytes': leaf,
      'hex': _hexOf(leaf),
      'a number list': List<dynamic>.from(leaf),
    };
    for (final e in forms.entries) {
      final ledger = ShearLedger()..bindIdentity(f.id);
      ledger.rememberNote(<String, dynamic>{...f.original, 'note': e.value});
      debugScalarMults = 0;
      ledger.rememberDerivedLockLeaves([f.tranche]);
      expect(debugScalarMults, 0, reason: '${e.key}: a held lock walks nothing');
      expect(ledger.notes.where((n) => n['kind'] == 'lock'), hasLength(1), reason: '${e.key}: one row');
    }
  });

  // Review round 3 (VS3-M4 survived): the rebuild skips a portal whose lock
  // the book already holds with its leaf. Without the skip the result is the
  // same (the scanned row wins the join), but every Vault read walks the
  // epochs and builds the leaf again.
  test('a Vault read of a lock the book already holds walks nothing', () {
    final f = _fixture(lockIndex: 0, lockEpoch: 2);
    final fresh = ShearLedger()..bindIdentity(f.id);
    debugScalarMults = 0;
    fresh.rememberDerivedLockLeaves([f.tranche]);
    final rebuilt = debugScalarMults;
    final ledger = ShearLedger()..bindIdentity(f.id);
    ledger.ingestSealedVouts(f.rows, spendSeed: f.seed, dest: f.dest);
    debugScalarMults = 0;
    ledger.rememberDerivedLockLeaves([f.tranche]);
    final known = debugScalarMults;
    expect(rebuilt, greaterThanOrEqualTo(known + 7),
        reason: 'a known portal skips the walk (3) and the leaf build (4): known $known, rebuilt $rebuilt');
    final locks = ledger.notes.where((n) => n['kind'] == 'lock').toList();
    expect(locks, hasLength(1));
    _expectSameLock(locks.single, f);
  });

  // Review round 3 (CA-A6 survived): a stored committed lock row with the
  // leaf but not its keys (so the rebuild does not count the lock as known)
  // takes what the tranche row adds, and keeps its own fields.
  test('a tranche-book row fills in what a stored lock row lacks, and the stored fields win', () {
    final f = _fixture(lockIndex: 0, lockEpoch: 2);
    final ledger = ShearLedger()..bindIdentity(f.id);
    ledger.rememberNote({
      'kind': 'lock',
      'commit': f.original['commit'],
      'note': f.original['note'],
      'portalId': f.tranche['portalId'],
      'height': _height,
      'epochs': <int>[2],
    });
    ledger.rememberDerivedLockLeaves([f.tranche, {...f.tranche, 'epoch': 3}]);
    final locks = ledger.notes.where((n) => n['kind'] == 'lock').toList();
    expect(locks, hasLength(1), reason: 'one π lock, one row');
    final lock = locks.single;
    for (final k in const ['note', 'scalar', 'blind', 'commit']) {
      expect(_hexOf(lock[k]), _hexOf(f.original[k]), reason: k);
    }
    expect(lock['unlock'], f.original['unlock'], reason: 'the tranche row adds the unlock');
    expect(lock['lockEpoch'], 2, reason: 'the tranche row adds the lock epoch');
    expect(lock['epochs'], [2], reason: 'the stored row keeps its epochs');
    expect(lock['height'], _height, reason: 'the stored row keeps its height');
  });

  // The lock identity joins only a row with no output commit (the tranche
  // book) to the scanned row; two rows with commits stay apart, and an FS-1
  // time-lock note is never joined this way.
  test('sameVaultLock joins a tranche-book lock to its scanned row only', () {
    final f = _fixture(lockIndex: 0);
    final out = scanSealedVouts({
      'vouts': f.rows,
      'dests': [f.dest],
      'dest': f.dest,
      'spendSeed': f.seed,
    });
    final lock = Map<String, dynamic>.from(
      (out['notes'] as List).cast<Map>().singleWhere((n) => n['kind'] == 'lock'),
    );
    final tranche = Map<String, dynamic>.from(lock)
      ..remove('commit')
      ..remove('height');
    expect(sameVaultLock(tranche, lock), isTrue, reason: 'same leaf, same portal');
    expect(sameVaultLock(Map<String, dynamic>.from(tranche)..remove('portalId'), lock), isTrue,
        reason: 'same leaf, the stored row names no portal');
    // Review round 4 (CA P3-1): rememberNote passes the stored row first, so a
    // row with no portal joins on its leaf from either argument side.
    expect(sameVaultLock(tranche, Map<String, dynamic>.from(lock)..remove('portalId')), isTrue,
        reason: 'same leaf, the incoming row names no portal');
    expect(sameVaultLock(lock, {...lock, 'commit': _flip(lock['commit'], 3)}), isFalse, reason: 'two output commits');
    expect(sameVaultLock(tranche, {...lock, 'admitPub': Uint8List(32)}), isFalse, reason: 'an FS-1 time lock');
    expect(sameVaultLock(tranche, {...lock, 'portalId': 'ab' * 32}), isFalse, reason: 'another portal');
    expect(sameVaultLock({...tranche, 'kind': 'send'}, lock), isFalse, reason: 'not a lock');
  });

  // Review round 3 (VS3-1): rows from a credit follow or a stored session reach
  // rememberNote unchecked. Two lock rows with no portal join on the leaf only
  // when it is a 64-byte leaf; an equal shorter or empty note is no lock's leaf.
  test('lock rows whose note is not a 64-byte leaf are not joined', () {
    final c = Uint8List.fromList(List<int>.filled(32, 7));
    for (final len in const [32, 0, 63, 65]) {
      Map<String, dynamic> row({Uint8List? commit, int nanos = 5}) => {
            'kind': 'lock',
            'note': Uint8List.fromList(List<int>.filled(len, 9)),
            if (commit != null) 'commit': commit,
            'nanos': nanos,
          };
      expect(sameVaultLock(row(commit: c), row()), isFalse, reason: 'a $len-byte note (committed row first)');
      expect(sameVaultLock(row(), row(commit: c)), isFalse, reason: 'a $len-byte note (committed row second)');
      final ledger = ShearLedger();
      ledger.rememberNote(row(commit: c));
      ledger.rememberNote(row(nanos: 7));
      final locks = ledger.notes.where((n) => n['kind'] == 'lock').toList();
      expect(locks, hasLength(2), reason: 'a $len-byte note: two rows stay two rows');
      expect(locks.where((n) => n['commit'] == null).single['nanos'], 7, reason: 'a $len-byte note: the second row keeps its fields');
      expect(locks.where((n) => n['commit'] != null).single['nanos'], 5, reason: 'a $len-byte note: the first row keeps its fields');
    }
    final leaf = Uint8List.fromList(List<int>.filled(64, 9));
    expect(sameVaultLock({'kind': 'lock', 'note': leaf, 'commit': c}, {'kind': 'lock', 'note': Uint8List.fromList(leaf)}),
        isTrue, reason: 'the same 64-byte leaf still joins');
  });

  // Review round 2 (WH-R2-P3-3): rememberNote passes the stored row first, so
  // the time-lock guard must hold for either argument. A tranche-book rebuild
  // that meets an FS-1 time-lock row for the same portal adds its own row and
  // gives the time lock none of its keys.
  test('a tranche-book rebuild does not join an FS-1 time lock on the same portal', () {
    final f = _fixture(lockIndex: 0);
    final timeLock = <String, dynamic>{
      'kind': 'lock',
      'commit': Uint8List.fromList(List<int>.filled(32, 21)),
      'noteCommit': Uint8List.fromList(List<int>.filled(32, 22)),
      'admitPub': Uint8List.fromList(List<int>.filled(32, 23)),
      'unlockAtMs': 1,
      'portalId': f.tranche['portalId'],
      'lockIndex': 0,
      'vaultLock': true,
      'verified': true,
    };
    final tranche = Map<String, dynamic>.from(timeLock)
      ..remove('commit')
      ..remove('noteCommit')
      ..remove('admitPub');
    expect(sameVaultLock({...timeLock}, tranche), isFalse, reason: 'an FS-1 time lock (stored row)');
    expect(sameVaultLock(tranche, {...timeLock}), isFalse, reason: 'an FS-1 time lock (incoming row)');
    final ledger = ShearLedger()..bindIdentity(f.id);
    ledger.rememberNote(timeLock);
    ledger.rememberDerivedLockLeaves([f.tranche]);
    final locks = ledger.notes.where((n) => n['kind'] == 'lock').toList();
    expect(locks, hasLength(2), reason: 'the time lock and the π lock stay two rows');
    final kept = locks.singleWhere((n) => n['admitPub'] != null);
    for (final k in const ['scalar', 'blind', 'note', 'unlock', 'epochs']) {
      expect(kept[k], isNull, reason: 'the time lock takes no $k');
    }
    expect(_hexOf(kept['commit']), _hexOf(timeLock['commit']), reason: 'the time lock keeps its commit');

    // Since a lock is its leaf, a time-lock row with no leaf never reaches the
    // admit-pub guard. A time-lock row that carries the π lock's own leaf is
    // still refused, in either argument order, and stays its own row.
    final leaf = _bytesOf(f.original['note']);
    final leafTimeLock = <String, dynamic>{...timeLock, 'note': leaf};
    final leafTranche = <String, dynamic>{...tranche, 'note': leaf};
    expect(sameVaultLock(leafTimeLock, leafTranche), isFalse, reason: 'a time lock with the same leaf (stored row)');
    expect(sameVaultLock(leafTranche, leafTimeLock), isFalse, reason: 'a time lock with the same leaf (incoming row)');
    final book = ShearLedger()..bindIdentity(f.id);
    book.rememberNote(leafTimeLock);
    book.rememberDerivedLockLeaves([f.tranche]);
    final rows = book.notes.where((n) => n['kind'] == 'lock').toList();
    expect(rows, hasLength(2), reason: 'a time lock with the same leaf and the π lock stay two rows');
    final held = rows.singleWhere((n) => n['admitPub'] != null);
    for (final k in const ['scalar', 'blind', 'unlock', 'epochs']) {
      expect(held[k], isNull, reason: 'the time lock with the same leaf takes no $k');
    }
  });

  // Review round 1 (CA P2-1, VS-1, WH P3-1): every fixture locked at epoch 0,
  // so the epoch walk and its end were never decided by a test.
  test('a lock at a later tranche epoch restores its own epoch and unlock', () {
    for (final want in const {2: 48, 3: 64}.entries) {
      final f = _fixture(lockIndex: 0, lockEpoch: want.key);
      expect(f.original['unlock'], want.value, reason: 'the original lock at epoch ${want.key}');
      final ledger = ShearLedger()..bindIdentity(f.id);
      ledger.ingestSealedVouts(f.rows, spendSeed: f.seed, dest: f.dest);
      final locks = ledger.notes.where((n) => n['kind'] == 'lock').toList();
      expect(locks, hasLength(1), reason: 'epoch ${want.key}: the lock is found');
      expect(locks.single['lockEpoch'], want.key, reason: 'epoch ${want.key}');
      expect(locks.single['unlock'], want.value, reason: 'unlock at epoch ${want.key}');
      _expectSameLock(locks.single, f);
    }
  });

  // Review round 3 (CA P3-2): the tranche-book rebuild tried lock epochs 0..7
  // only, so a lock made at epoch 8 or later had no row until the body scan
  // reached its block (a testnet lock after day 32). It walks the restore
  // epochs from the tranche commit, at the same cost at any epoch; a commit
  // that is no epoch's leaf, or no commit, gives no row.
  test('a tranche-book lock at a late epoch is rebuilt, and a forged one is not', () {
    final real = <int, int>{};
    final forged = <String, int>{};
    final none = <int, int>{};
    for (final e in const [8, 20, 1023]) {
      final f = _fixture(lockIndex: 0, lockEpoch: e);
      int rebuild(Map<String, dynamic> row, int locks, String why) {
        final ledger = ShearLedger()..bindIdentity(f.id);
        debugScalarMults = 0;
        ledger.rememberDerivedLockLeaves([row]);
        final cost = debugScalarMults;
        final got = ledger.notes.where((n) => n['kind'] == 'lock').toList();
        expect(got, hasLength(locks), reason: why);
        if (locks == 1) {
          final lock = got.single;
          expect(lock['lockEpoch'], e, reason: '$why: lock epoch');
          expect(lock['unlock'], consensusUnlockPeriod(e), reason: '$why: unlock');
          expect(lock['epochs'], [e], reason: '$why: tranche epochs');
          expect(lock['lockIndex'], 0, reason: '$why: lock index');
          expect('${lock['portalId']}'.toLowerCase(), f.tranche['portalId'], reason: '$why: portal');
          expect(lock['commit'], isNull, reason: '$why: the tranche book has no output commit');
          for (final k in const ['note', 'scalar', 'blind']) {
            expect(_hexOf(lock[k]), _hexOf(f.original[k]), reason: '$why: $k');
          }
        }
        return cost;
      }

      real[e] = rebuild(f.tranche, 1, 'a lock at epoch $e');
      for (final at in const [0, 3, 31]) {
        forged['$e/$at'] = rebuild({...f.tranche, 'commit': _flip(f.tranche['commit'], at)}, 0, 'epoch $e, commit byte $at');
      }
      final past = vaultLeafNote(
        amount: kPiSheNanos,
        scalar: _bytesOf(f.original['scalar']),
        blind: _bytesOf(f.original['blind']),
        unlock: consensusUnlockPeriod(kRestoreLockEpochMax),
      );
      forged['$e/past'] = rebuild({...f.tranche, 'commit': _hexOf(past.sublist(32, 64))}, 0, 'a leaf past the walk');
      none[e] = rebuild(Map<String, dynamic>.from(f.tranche)..remove('commit'), 0, 'epoch $e, a tranche row with no commit');
    }
    expect(real.values.toSet(), hasLength(1), reason: 'a real lock costs the same at any epoch: $real');
    expect(real.values.first, greaterThan(0), reason: 'the rebuild is counted');
    expect(forged.values.toSet(), hasLength(1), reason: 'a forged commit costs the same at any epoch: $forged');
    expect(forged.values.first, lessThanOrEqualTo(real.values.first), reason: 'a forged commit costs no more than a lock');
    // Review round 4 (CA P3-2): a row with no commit has nothing to walk. A
    // forged commit costs the walk's three scalar multiplications (commit(π):
    // two; the unlock step: one) and nothing else; no commit costs none.
    expect(forged.values.first, 3, reason: 'a forged commit costs the walk only: $forged');
    expect(none.values.toSet(), {0}, reason: 'a row with no commit walks nothing: $none');
  });

  // A portal's tranche book can list other commits beside the lock leaf's
  // commit half. The walk compares each epoch against every listed commit of
  // 32 bytes, and only those.
  test('the tranche commit walk takes any listed 32-byte commit', () {
    final f = _fixture(lockIndex: 0, lockEpoch: 9);
    final ledger = ShearLedger()..bindIdentity(f.id);
    ledger.rememberDerivedLockLeaves([
      {...f.tranche, 'commit': 'cd' * 32, 'epoch': 3},
      f.tranche,
    ]);
    final locks = ledger.notes.where((n) => n['kind'] == 'lock').toList();
    expect(locks, hasLength(1), reason: 'the lock commit listed second');
    expect(locks.single['lockEpoch'], 9);
    expect(_hexOf(locks.single['note']), _hexOf(f.original['note']));
    final blind = _bytesOf(f.original['blind']);
    final half = _bytesOf(f.tranche['commit']);
    int? walk(List<List<int>> commits, {int end = kRestoreLockEpochMax}) =>
        vaultLeafCommitEpochOf(commits: commits, amount: kPiSheNanos, blind: blind, epochEnd: end);
    expect(walk([Uint8List(32), half]), 9, reason: 'any listed commit');
    expect(walk([half.sublist(0, 31)]), isNull, reason: 'a 31-byte commit');
    expect(walk([[...half, 0]]), isNull, reason: 'a 33-byte commit');
    expect(walk([half], end: 9), isNull, reason: 'the end is exclusive');
    expect(walk([half], end: 10), 9, reason: 'the last epoch below the end');
    expect(walk(const []), isNull, reason: 'no commit');
  });

  // Review round 2 (VS2-1, CA P3-1, WH-R2-P3-2): the walk's end was never
  // reached: an end of 4 or 1023, or a walk to `<=` the end, passed every test.
  test('a lock at the last restore epoch restores, and a leaf one epoch past it does not', () {
    final last = kRestoreLockEpochMax - 1;
    expect(last, 1023, reason: 'the restore walks epochs 0..1023');
    final f = _fixture(lockIndex: 0, lockEpoch: last);
    expect(f.original['unlock'], consensusUnlockPeriod(last), reason: 'the original lock at epoch $last');
    final ledger = ShearLedger()..bindIdentity(f.id);
    ledger.ingestSealedVouts(f.rows, spendSeed: f.seed, dest: f.dest);
    final locks = ledger.notes.where((n) => n['kind'] == 'lock').toList();
    expect(locks, hasLength(1), reason: 'epoch $last: the lock is found');
    expect(locks.single['lockEpoch'], last);
    expect(locks.single['unlock'], 16384);
    _expectSameLock(locks.single, f);

    // The same lock output with the leaf this seed would build at epoch 1024.
    final past = vaultLeafNote(
      amount: kPiSheNanos,
      scalar: _bytesOf(f.original['scalar']),
      blind: _bytesOf(f.original['blind']),
      unlock: consensusUnlockPeriod(kRestoreLockEpochMax),
    );
    final rows = [for (final r in f.rows) Map<String, dynamic>.from(r)];
    final lockRow = rows.singleWhere((r) => r['kind'] == 'lock');
    lockRow['vaultLockNote'] = lockRow['vaultLockNote'] is String ? _hexOf(past) : past;
    final out = scanSealedVouts({
      'vouts': rows,
      'dests': [f.dest],
      'dest': f.dest,
      'spendSeed': f.seed,
    });
    expect((out['notes'] as List).where((n) => (n as Map)['kind'] == 'lock'), isEmpty,
        reason: 'a leaf at epoch $kRestoreLockEpochMax is past the walk');
  });

  // Review round 1 (CA P3-1, VS-2): the output-commit and leaf checks of the
  // restore were never reached by a test. Each tampered row is one byte off.
  test('a lock row whose leaf or output commit is not this seed\'s is not taken', () {
    final tamper = <String, void Function(Map<String, dynamic>)>{
      'leaf owner half': (row) => row['vaultLockNote'] = _flip(row['vaultLockNote'], 5),
      'leaf commit half': (row) => row['vaultLockNote'] = _flip(row['vaultLockNote'], 40),
      // Review round 2 (VS2-3): both ends of the commit half are compared.
      'leaf commit half, first byte': (row) => row['vaultLockNote'] = _flip(row['vaultLockNote'], 32),
      'leaf commit half, last byte': (row) => row['vaultLockNote'] = _flip(row['vaultLockNote'], 63),
      'output commit': (row) => row['commit'] = _flip(row['commit'], 3),
      'output commit, last byte': (row) => row['commit'] = _flip(row['commit'], 31),
    };
    for (final t in tamper.entries) {
      final f = _fixture(lockIndex: 0);
      final rows = [for (final r in f.rows) Map<String, dynamic>.from(r)];
      final lockRow = rows.singleWhere((r) => r['kind'] == 'lock');
      t.value(lockRow);
      final out = scanSealedVouts({
        'vouts': rows,
        'dests': [f.dest],
        'dest': f.dest,
        'spendSeed': f.seed,
      });
      expect((out['notes'] as List).where((n) => (n as Map)['kind'] == 'lock'), isEmpty, reason: t.key);
      final ledger = ShearLedger()..bindIdentity(f.id);
      ledger.ingestSealedVouts(rows, spendSeed: f.seed, dest: f.dest);
      expect(ledger.notes.where((n) => n['kind'] == 'lock'), isEmpty, reason: '${t.key} (ledger)');
    }
  });

  // Review round 1 (CA P3-2): the book's guard on a scan lock row never
  // decided an outcome. A row that does not open under its own blind is refused.
  test('a restored lock row that does not open under its blind is refused', () {
    final f = _fixture(lockIndex: 0);
    final out = scanSealedVouts({
      'vouts': f.rows,
      'dests': [f.dest],
      'dest': f.dest,
      'spendSeed': f.seed,
    });
    final lock = Map<String, dynamic>.from(
      (out['notes'] as List).cast<Map>().singleWhere((n) => n['kind'] == 'lock'),
    );
    expect(restoredLockOpens(lock), isTrue, reason: 'the restored lock opens');
    expect(restoredLockOpens({...lock, 'blind': _flip(lock['blind'], 0)}), isFalse, reason: 'blind');
    expect(restoredLockOpens({...lock, 'commit': _flip(lock['commit'], 3)}), isFalse, reason: 'commit');
    expect(restoredLockOpens(Map<String, dynamic>.from(lock)..remove('note')), isFalse, reason: 'no leaf');
    expect(restoredLockOpens({...lock, 'kind': 'send'}), isFalse, reason: 'not a lock');
  });

  // Review round 1 (CA P3-3, VS-3, WH P3-2): a lock seen only on a read page
  // goes through stampChainScanVouts, which must carry the tx-level leaf.
  test('a lock read from a chain tx page is restored', () {
    final f = _fixture(lockIndex: 0);
    final tx = {...f.tx, 'vaultLockNote': _hexOf(f.tx['vaultLockNote'])};
    final rows = stampChainScanVouts([tx]);
    expect(rows.singleWhere((r) => r['kind'] == 'lock')['vaultLockNote'], tx['vaultLockNote']);
    final ledger = ShearLedger()..bindIdentity(f.id);
    ledger.ingestChainTxs([tx], dest: f.dest);
    final locks = ledger.notes.where((n) => n['kind'] == 'lock').toList();
    expect(locks, hasLength(1), reason: 'the read page restores the lock');
    // A read-page tx carries no block height; the block gives it later.
    _expectSameLock(locks.single, f, withHeight: false);
  });

  // Phone run, 5 Dec (profile build): the wallet's read sync hands each page
  // to the ledger on the UI isolate, and a page's reserve rows (a lock here)
  // were scanned there. That scan's range proofs throw range_on_ui_isolate on
  // the UI isolate in profile and release. A widget test has the Flutter
  // binding; debugEnforceRangeOffUi holds it to the profile rule. The read
  // sync's own entry, ingestReadOpenOffUi, must scan the page off the UI
  // isolate and restore the same lock as the caller path above.
  testWidgets('a lock on a read page is restored with its scan off the UI isolate (profile range rule)', (tester) async {
    await tester.runAsync(() async {
      final f = _fixture(lockIndex: 0);
      final tx = {...f.tx, 'vaultLockNote': _hexOf(f.tx['vaultLockNote'])};
      final ledger = ShearLedger()..bindIdentity(f.id);
      const open = ReadBlockOpen(
        order: [5],
        opened: [],
        unspendable: [],
        catchingUp: false,
        deferredUntilSync: false,
        spendableNanos: 0,
        ibd: false,
        liveTip: 5,
      );
      debugEnforceRangeOffUi = true;
      debugScanOffUiInTests = true;
      final offBefore = debugScanOffUiCount;
      try {
        await ledger.ingestReadOpenOffUi(open, blocks: [
          {'height': 5, 'txs': [tx]},
        ], dest: f.dest);
      } finally {
        debugEnforceRangeOffUi = false;
        debugScanOffUiInTests = false;
      }
      expect(debugScanOffUiCount, offBefore + 1, reason: 'the page scan left the UI isolate');
      final locks = ledger.notes.where((n) => n['kind'] == 'lock').toList();
      expect(locks, hasLength(1), reason: 'the read page restores the lock');
      _expectSameLock(locks.single, f, withHeight: false);
    });
  });

  // Review round 1 (VS-4) and round 2 (VS2-2): a row paying this seed's lock
  // address (public after the lock) with a forged leaf cost one full leaf
  // build per epoch, 1024 on every scan. The owner half is compared once and
  // the unlock term is stepped by point adds. The cost is counted where it is
  // spent, at the scalar multiplications, so one per epoch anywhere in the
  // walk shows.
  test('the restore epoch walk costs the same scalar multiplications at any epoch', () {
    final f = _fixture(lockIndex: 0);
    final scalar = _bytesOf(f.original['scalar']);
    final blind = _bytesOf(f.original['blind']);
    Uint8List leafAt(int e) =>
        vaultLeafNote(amount: kPiSheNanos, scalar: scalar, blind: blind, unlock: consensusUnlockPeriod(e));
    int multsOf(List<int> leaf, int epochEnd, int? want, String why) {
      debugScalarMults = 0;
      final got = vaultLeafEpochOf(leaf: leaf, amount: kPiSheNanos, scalar: scalar, blind: blind, epochEnd: epochEnd);
      expect(got, want, reason: why);
      return debugScalarMults;
    }

    final first = multsOf(leafAt(0), kRestoreLockEpochMax, 0, 'a lock at epoch 0');
    // Review round 3 (CA P3-1, VS3-2): the bound alone passed with the counter
    // dead, so the walk's count is exact: owner pub (G), commit(amount) (G and
    // H), one unlock term (U).
    expect(first, 4, reason: 'owner pub, commit(amount), one unlock term');
    for (final e in const [1, 2, 511, 1023]) {
      expect(multsOf(leafAt(e), kRestoreLockEpochMax, e, 'a lock at epoch $e'), first, reason: 'epoch $e');
    }
    // A leaf no epoch matches walks every epoch, and costs the same.
    expect(multsOf(leafAt(kRestoreLockEpochMax), kRestoreLockEpochMax, null, 'past the walk'), first,
        reason: 'a leaf past the walk');
    final forged = _flip(leafAt(0), 40) as Uint8List;
    expect(multsOf(forged, kRestoreLockEpochMax, null, 'forged'), first, reason: 'a forged commit half');
    // Review round 2 (VS2-3): a leaf one bit off at either end of the commit
    // half is no epoch's leaf.
    for (final at in const [32, 63]) {
      expect(multsOf(_flip(leafAt(1023), at) as Uint8List, kRestoreLockEpochMax, null, 'byte $at'), first,
          reason: 'commit half byte $at');
    }
    expect(multsOf(forged, 1, null, 'forged, one epoch'), first, reason: 'the same leaf over one epoch');
  });

  // Review round 3 (VS3-2): the tests run libsodium, so an increment below the
  // native return counted nothing and the cost tests still passed. Each
  // primitive counts one on the path the tests take.
  test('the scalar-multiplication counter counts the native path', () {
    expect(ristrettoNativeLoaded(), isTrue, reason: 'the wallet tests run libsodium ristretto');
    final s = scalarBytes(scalarFromU64(BigInt.from(16)));
    final p = mulGBytes(s);
    debugScalarMults = 0;
    mulBytes(p, s);
    expect(debugScalarMults, 1, reason: 'mulBytes');
    mulGBytes(s);
    expect(debugScalarMults, 2, reason: 'mulGBytes');
  });

  test('a forged lock leaf costs a scan no more than a real lock', () {
    final f = _fixture(lockIndex: 0);
    int scanMults(List<Map<String, dynamic>> rows, int locks, String why) {
      debugScalarMults = 0;
      final out = scanSealedVouts({
        'vouts': rows,
        'dests': [f.dest],
        'dest': f.dest,
        'spendSeed': f.seed,
      });
      expect((out['notes'] as List).where((n) => (n as Map)['kind'] == 'lock'), hasLength(locks), reason: why);
      return debugScalarMults;
    }

    final real = scanMults(f.rows, 1, 'the real lock at epoch 0');
    expect(real, greaterThan(0), reason: 'the scan of a real lock is counted');
    for (final at in const [5, 32, 40, 63]) {
      final rows = [for (final r in f.rows) Map<String, dynamic>.from(r)];
      final lockRow = rows.singleWhere((r) => r['kind'] == 'lock');
      lockRow['vaultLockNote'] = _flip(lockRow['vaultLockNote'], at);
      expect(scanMults(rows, 0, 'byte $at'), lessThanOrEqualTo(real), reason: 'scalar multiplications, forged byte $at');
    }
  });

  test('another seed does not take the lock', () {
    final f = _fixture(lockIndex: 0);
    final other = ShearLedger()..bindIdentity(createIdentity());
    final out = scanSealedVouts({
      'vouts': f.rows,
      'dests': [f.dest],
      'dest': f.dest,
      'spendSeed': other.spendSeed!,
    });
    expect((out['notes'] as List).where((n) => (n as Map)['kind'] == 'lock'), isEmpty);
  });
}

class _Fixture {
  _Fixture(this.id, this.seed, this.dest, this.rows, this.original, this.tx, this.tranche);
  final ShearIdentity id;
  final Uint8List seed;
  final String dest;
  final List<Map<String, dynamic>> rows;
  final Map<String, dynamic> original;

  /// The chain tx as a read page lists it.
  final Map<String, dynamic> tx;

  /// The public tranche-book row of this lock (what the Vault read sees).
  final Map<String, dynamic> tranche;
}

/// One mined lock tx as the wallet posts it (sealWalletLockTx): the lock
/// output with no blind, a hidden change to the lock change key, and the leaf.
_Fixture _fixture({required int lockIndex, int lockEpoch = _epoch}) {
  final id = createIdentity();
  final ledger = ShearLedger()..bindIdentity(id);
  final seed = ledger.spendSeed!;
  final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
  final sealed = sealSignReserveWire({
    'to': id.address,
    'from': id.address,
    'kind': 'lock',
    'nanos': kPiSheNanos,
    'spendSeed': seed,
    'magic': kTestSpendBook,
    'genesis': kTestSpendGenesis,
    'lockIndex': lockIndex,
    'lockEpoch': lockEpoch,
    'vouts': [
      {'address': id.address, 'nanos': kPiSheNanos, 'kind': 'lock'},
    ],
  });
  final lockOut = Map<String, dynamic>.from(
    (sealed['vouts'] as List).cast<Map>().firstWhere((o) => o['kind'] == 'lock'),
  );
  final changeSeed = lockChangeSeedOf(seed, lockIndex)!;
  final change = hiddenChangeNote(
    1665740734642,
    destCommitFromSpendPub(ed25519PublicFromSeed(changeSeed)),
    spendSeed: changeSeed,
    admitBase: admitPub(admitBaseScalar(seed)),
  )!;
  final leaf = _hex(sealed['vaultLockNote'] as String);
  final tx = <String, dynamic>{
    'kind': 'lock',
    'portalId': sealed['portalId'],
    'programId': 'shear-reserve-v1',
    'vaultLockNote': leaf,
    'vout': [
      {
        'kind': 'lock',
        'commit': lockOut['commit'],
        'rangeProof': lockOut['rangeProof'],
        'dest20': lockOut['dest20'],
        'portalId': sealed['portalId'],
      },
      {
        for (final k in const ['kind', 'commit', 'noteCommit', 'admitPub', 'rEph', 'rCt', 'amtCt', 'rangeProof', 'dest20'])
          if (change[k] != null) k: change[k],
      },
    ],
  };
  final rows = wireScanRows([tx], height: _height, blockHash: Uint8List(32));
  // The note the original wallet keeps after the lock (the send lock path).
  final original = <String, dynamic>{
    'kind': 'lock',
    'scalar': sealed['lockScalar'],
    'blind': sealed['lockBlind'],
    'note': leaf,
    'unlock': sealed['lockUnlock'],
    'amount': kPiSheNanos,
    'nanos': kPiSheNanos,
    'epochs': <int>[lockEpoch],
    'lockEpoch': lockEpoch,
    'lockIndex': lockIndex,
    'portalId': sealed['portalId'],
    'commit': lockOut['commit'],
  };
  final tranche = <String, dynamic>{
    'portalId': '${sealed['portalId']}'.toLowerCase(),
    'epoch': lockEpoch,
    'commit': _hexOf(leaf.sublist(32, 64)),
  };
  return _Fixture(id, seed, dest, rows, original, tx, tranche);
}

void _expectSameLock(Map<String, dynamic> got, _Fixture f, {bool withHeight = true}) {
  final want = f.original;
  if (withHeight) expect(got['height'], _height, reason: 'height');
  expect(got['nanos'], want['nanos'], reason: 'amount');
  expect(got['amount'], want['amount'], reason: 'amount');
  expect(got['epochs'], want['epochs'], reason: 'tranche epochs');
  expect(got['lockEpoch'], want['lockEpoch'], reason: 'tranche epoch');
  expect(got['unlock'], want['unlock'], reason: 'unlock period');
  expect(got['lockIndex'], want['lockIndex'], reason: 'lock index');
  expect('${got['portalId']}'.toLowerCase(), '${want['portalId']}'.toLowerCase(), reason: 'tranche portal');
  for (final k in const ['commit', 'note', 'scalar', 'blind']) {
    expect(_hexOf(got[k]), _hexOf(want[k]), reason: k);
  }
}

Uint8List _hex(String s) => Uint8List.fromList([
      for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16),
    ]);

/// The notes a credit follow brings back from [scanned], in the follow's own
/// encoding (the session export writes nanos as text; a follow does not).
Object? _followNotes(ShearLedger scanned, _Fixture f) =>
    scanned.exportCreditFollow(restFrame: f.id.address, full: true)['notes'];

/// [v] (hex or bytes) as bytes.
Uint8List _bytesOf(Object? v) => v is String ? _hex(v) : Uint8List.fromList(List<int>.from(v as List));

/// [v] (hex or bytes) with byte [at] flipped, in the same form.
Object _flip(Object? v, int at) {
  final bytes = v is String ? _hex(v) : Uint8List.fromList(List<int>.from(v as List));
  bytes[at] ^= 0x01;
  return v is String ? _hexOf(bytes) : bytes;
}

String _hexOf(Object? v) {
  if (v is String) return v.toLowerCase();
  if (v is List) return v.map((b) => (b as int).toRadixString(16).padLeft(2, '0')).join();
  return '$v';
}
