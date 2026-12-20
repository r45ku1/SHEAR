import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart' show attachAdmitPub;
import 'package:shear_wallet/shear_eip712.dart' show hexToBytes;
import 'package:shear_wallet/shear_fs1.dart' show Fs1Native;
import 'package:shear_wallet/shear_identity.dart' show ShearIdentity, createIdentity;
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_note.dart' show sealCoinbaseNote;
import 'package:shear_wallet/shear_reserve.dart'
    show ShearReserve, kPiSheNanos, postMaturedWithdraws, reserveLockLeaves, vaultClaimLocks, vaultWithdrawSlotMs;
import 'package:shear_wallet/shear_vault_reward.dart' show proveLeafVote;
import 'dart:convert';

import 'package:shear_wallet/shear_request_guard.dart';
import 'package:shear_wallet/shear_withdraw.dart' show buildProvedWithdraw;

import 'support/flux_root.dart';
import 'support/scanned_book.dart';
import 'support/spend_chain.dart';

// Review round 6 (CA6-1, VS6-1) and the sweep of that class: a Vault lock row
// whose leaf, keys, commit, amount, epochs, unlock, index, portal or kind has
// the wrong shape is never counted, summed, signed or posted, by any reader
// of lock rows: the leaf list, the tranche-book rebuild, the row join, the
// withdraw build and post, the claim and the vote. Each shape below is the
// real π lock row with one field replaced. None of them throws.

const _height = 42;

/// The book a test ledger is on: the provers are handed it, as the product
/// callers hand them their ledger's (r46f WH46f-1).
final String _testBook = ShearLedger().bookMagic;

void main() {
  test('no malformed lock row is a withdraw leaf, and one leaf is listed once', () {
    final f = _fixture();
    final good = f.row();
    expect(reserveLockLeaves([good]), hasLength(1), reason: 'control: the π row is a leaf');
    expect(reserveLockLeaves([f.copy({'portalId': ''})]), hasLength(1),
        reason: 'control: a row with an empty portal id is a leaf (its index names the portal)');
    final twice = reserveLockLeaves([f.row(), f.row()]);
    expect(twice, hasLength(1), reason: 'the same leaf twice is one leaf');
    expect(_sum(twice!), kPiSheNanos, reason: 'the same leaf twice is π once');
    for (final e in _shapes(f).entries) {
      final why = e.key;
      expect(reserveLockLeaves([f.copy(e.value)]), isNull, reason: '$why: not a leaf');
      for (final rows in [
        [f.copy(e.value), f.row()],
        [f.row(), f.copy(e.value)],
      ]) {
        final leaves = reserveLockLeaves(rows);
        expect(leaves, hasLength(1), reason: '$why: one leaf');
        expect(_hexOf(leaves!.single['note']), _hexOf(f.leaf), reason: '$why: the π leaf');
        expect(_sum(leaves), kPiSheNanos, reason: '$why: π once');
        expect(leaves.single['unlock'], f.good['unlock'], reason: '$why: the π leaf\'s own unlock');
      }
    }
  });

  test('a malformed lock row neither stands for the π lock nor joins it', () {
    final f = _fixture();
    final bare = f.row()..remove('commit');
    for (final e in <String, Map<String, dynamic>>{'control': const {}, ..._shapes(f)}.entries) {
      final why = e.key;
      final bad = f.copy(e.value);
      // The tranche-book rebuild: a malformed row does not stop it.
      final rebuilt = ShearLedger()..bindIdentity(f.id);
      rebuilt.rememberNote(f.copy(e.value));
      rebuilt.rememberDerivedLockLeaves([f.tranche]);
      final leaves = reserveLockLeaves(rebuilt.notes);
      expect(leaves, hasLength(1), reason: '$why: the rebuild gives the π leaf');
      expect(_hexOf(leaves!.single['note']), _hexOf(f.leaf), reason: '$why: the π leaf');
      expect(_sum(leaves), kPiSheNanos, reason: '$why: π once');
      if (e.key == 'control') continue;
      // The lock join: a malformed row is not the π lock. A row that only
      // lacks a field may join (the tranche book fills it in), but the join
      // must keep the π leaf whole.
      if (!why.endsWith('missing')) {
        expect(sameVaultLock(bare, bad), isFalse, reason: '$why: not joined');
        expect(sameVaultLock(bad, bare), isFalse, reason: '$why: not joined, either order');
      }
      for (final order in [
        [f.row(), f.copy(e.value)],
        [f.copy(e.value), f.row()],
        [Map<String, dynamic>.from(bare), f.copy(e.value)],
        [f.copy(e.value), Map<String, dynamic>.from(bare)],
      ]) {
        final ledger = ShearLedger()..bindIdentity(f.id);
        for (final row in order) {
          ledger.rememberNote(row);
        }
        final joined = reserveLockLeaves(ledger.notes);
        expect(joined, hasLength(1), reason: '$why: the book keeps the π leaf');
        expect(_hexOf(joined!.single['note']), _hexOf(f.leaf), reason: '$why: the π leaf');
        expect(_sum(joined), kPiSheNanos, reason: '$why: π once');
      }
    }
  });

  test('a malformed lock row is not a claim lock', () {
    final f = _fixture();
    final control = ShearLedger()..rememberNote(f.row());
    expect(vaultClaimLocks(control), hasLength(1), reason: 'control: the π row is a claim lock');
    for (final e in _shapes(f).entries) {
      final ledger = ShearLedger()..rememberNote(f.copy(e.value));
      expect(vaultClaimLocks(ledger), isEmpty, reason: '${e.key}: not a claim lock');
    }
  });

  test('a malformed lock row is not voted', () {
    final f = _fixture();
    final proposal = Uint8List(32)..[0] = 1;
    Map<String, Object?>? vote(Map<String, dynamic> row) => proveLeafVote(
          magic: _testBook,
          locks: [row],
          epoch: 1,
          choice: 0,
          seq: 1,
          proposalId: proposal,
        );
    expect(vote(f.row()), isNotNull, reason: 'control: the π row is voted');
    for (final e in _shapes(f).entries) {
      expect(vote(f.copy(e.value)), isNull, reason: '${e.key}: not voted');
    }
  });

  test('a malformed lock row is not signed into a withdraw, nor one leaf twice', () {
    final f = _fixture();
    Map<String, Object?>? build(List<Map<String, dynamic>> leaves) => buildProvedWithdraw(
          magic: _testBook,
          dest20: Uint8List(20)..[0] = 9,
          nanos: kPiSheNanos,
          id: 'wd-shape',
          portalId: f.portal,
          anchor: 1,
          excess: Uint8List(32)..[0] = 1,
          fs1: const [0xf1],
          vin: [
            {'commit': Uint8List(32)..[0] = 2},
          ],
          admitProofs: [
            {'blob': const [0xf1]},
          ],
          leaves: [for (final l in leaves) Map<String, Object?>.from(l)],
          spendSeed: f.seed,
          releaseEpoch: 1,
        );
    final signed = build([f.row()]);
    expect(signed, isNotNull, reason: 'control: the π leaf is signed');
    // maxLevy is a send's key. The node refuses it on a withdraw (body_key_kind).
    expect(signed!.containsKey('maxLevy'), isFalse);
    expect(signed['fee'], 0);
    expect(signed['fee'], isA<int>());
    expect(
      requestRefusal(
        method: 'POST',
        uri: Uri.parse('http://127.0.0.1:8088/api/wallet/send'),
        host: HostClass.ownLocal,
        identifiers: const [],
        remoteWarningSeen: true,
        body: jsonEncode(signed),
      ),
      isNull,
      reason: 'the withdraw the builder returns is posted',
    );
    expect(build([f.row(), f.row()]), isNull, reason: 'one leaf twice is not signed as 2π');
    for (final e in _shapes(f).entries) {
      expect(build([f.copy(e.value)]), isNull, reason: '${e.key}: not signed');
    }
  });

  test('a malformed lock row next to the π lock leaves the withdraw at π, and it posts', () async {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'fs1_prover_unavailable');
    final f = _fixture();
    for (final e in <String, Map<String, dynamic>>{'control': const {}, ..._shapes(f)}.entries) {
      final why = e.key;
      final run = _WdRun(f);
      // The book holds the malformed row; the Vault read rebuilds the π lock.
      run.ledger.rememberNote(f.copy(e.value));
      run.ledger.rememberDerivedLockLeaves([f.tranche]);
      final leaves = reserveLockLeaves(run.ledger.pickableNotes) ?? const <Map<String, Object?>>[];
      expect(leaves, hasLength(1), reason: '$why: one leaf');
      // The caller's list may hold the raw row too: the post reads it the same way.
      await postMaturedWithdraws(
        run.ledger,
        reserve: run.reserve,
        dest: f.id.address,
        payout: f.id.address,
        nowMs: run.slot,
        spendSeed: f.seed,
        leaves: [
          if (e.key != 'control') Map<String, Object?>.from(f.copy(e.value)),
          ...leaves,
        ],
        local: false,
        publicIpConsent: true,
      );
      expect(run.posts, hasLength(1), reason: '$why: the π withdraw posts');
      expect(run.posts.single['nanos'], kPiSheNanos, reason: '$why: for π');
      final proofs = run.posts.single['retireProofs'];
      expect(proofs, isNull, reason: '$why: one retired leaf');
    }
  }, timeout: const Timeout(Duration(minutes: 15)));

  // Z11: the fixtures above stand for a wallet that read the chain to its
  // verified tip. Before that read the withdraw refuses at the send gate
  // (X2) with the send's own refusal and posts nothing; after it, the same
  // book posts the π withdraw.
  test('before a verified read the withdraw refuses as a send does and posts nothing; after it, it posts', () async {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'fs1_prover_unavailable');
    final f = _fixture();
    final run = _WdRun(f, read: false);
    run.ledger.rememberNote(f.row());
    await expectLater(
      _withdrawAsTheAppDoes(run, f),
      throwsA(isA<StateError>().having((e) => e.message, 'message', kErrHeaderSync)),
    );
    expect(run.posts, isEmpty, reason: 'no read: nothing is posted');
    expect(run.pool.bookReads, 0, reason: 'no read: the gate refuses before the vault is read');
    run.ledger.scanToTip();
    await _withdrawAsTheAppDoes(run, f);
    expect(run.posts, hasLength(1), reason: 'after the read the π withdraw posts');
    expect(run.posts.single['nanos'], kPiSheNanos, reason: 'for π');
  }, timeout: const Timeout(Duration(minutes: 5)));

  // Review round 7, CA7-1: the app and the CLI post the withdraw with no
  // leaf list of their own. The post reads the Vault, rebuilds the π lock
  // from the tranche book, and only then lists the leaves. A book with no
  // well-formed lock row withdraws the π lock in the first run.
  test('the app and the CLI post the withdraw with no leaf list of their own', () {
    for (final path in const ['lib/main.dart', 'lib/shear_cli.dart']) {
      final src = File(path).readAsStringSync();
      final at = src.indexOf('await postMaturedWithdraws(');
      expect(at, greaterThan(0), reason: '$path posts the withdraw');
      expect(src.indexOf('await postMaturedWithdraws(', at + 1), -1, reason: '$path: one call');
      final call = src.substring(at, src.indexOf(');', at));
      expect(call, isNot(contains('leaves:')), reason: '$path: the post lists the leaves after the Vault read');
    }
  });

  test('a book with no well-formed lock row withdraws the π lock from the tranche book, as the app calls it', () async {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'fs1_prover_unavailable');
    final f = _fixture();
    for (final e in <String, Map<String, dynamic>?>{'no lock row': null, ..._shapes(f)}.entries) {
      final why = e.key;
      final run = _WdRun(f);
      if (e.value != null) run.ledger.rememberNote(f.copy(e.value!));
      await _withdrawAsTheAppDoes(run, f);
      expect(run.posts, hasLength(1), reason: '$why: the π withdraw posts in the first run');
      expect(run.posts.single['nanos'], kPiSheNanos, reason: '$why: for π');
      expect(run.posts.single['retireProofs'], isNull, reason: '$why: one retired leaf');
    }
  }, timeout: const Timeout(Duration(minutes: 15)));

  // Ruling 6: in body mode (every shipped build) a lock leaf is picked only
  // once its body is proven. The tranche-book rebuild proves no body, so a
  // rebuilt row waits for the body scan; a proven row posts.
  test('in body mode a rebuilt lock row waits for its proven body; a proven one posts', () async {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'fs1_prover_unavailable');
    debugBodyProofShipped = true;
    addTearDown(() => debugBodyProofShipped = false);
    final f = _fixture();
    final proven = _WdRun(f, bodyProven: true);
    expect(proven.ledger.bodyProofRequired, isTrue);
    proven.ledger.rememberNote({...f.row(), 'bodyProven': true});
    await _withdrawAsTheAppDoes(proven, f);
    expect(proven.posts, hasLength(1), reason: 'control: the proven π lock posts');
    expect(proven.posts.single['nanos'], kPiSheNanos);
    final rebuilt = _WdRun(f, bodyProven: true);
    await _withdrawAsTheAppDoes(rebuilt, f);
    expect(reserveLockLeaves(rebuilt.ledger.notes), hasLength(1), reason: 'the Vault read rebuilt the π lock');
    expect(rebuilt.posts, isEmpty, reason: 'its body is not proven yet');
  }, timeout: const Timeout(Duration(minutes: 5)));

  // Review round 8, WH8-1: the release side of body mode. A restored wallet
  // learns its π lock from the tranche book and from the body scan, in
  // either order. The scanned row joins the rebuilt one (one row, the
  // scanned commit), the scan's proof marks that commit proven, and only
  // then does the withdraw post: once, at π. The proof is written the way
  // the scan's proof loop marks a row, by its output commit.
  test('in body mode a rebuilt lock row posts π once after the scan joins it and proves its body, in either order', () async {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'fs1_prover_unavailable');
    debugBodyProofShipped = true;
    addTearDown(() => debugBodyProofShipped = false);
    final f = _fixture();
    final commit = _hexOf(f.good['commit']);
    List<Map<String, dynamic>> locks(_WdRun run) =>
        [for (final n in run.ledger.notes) if ((n['kind'] ?? '').toString() == 'lock') n];
    void prove(_WdRun run) =>
        run.ledger.rememberNote(<String, dynamic>{'commit': f.good['commit'], 'height': _height, 'bodyProven': true});

    // Order A: the withdraw's own Vault read rebuilds the row; the scan comes after.
    final a = _WdRun(f, bodyProven: true);
    await _withdrawAsTheAppDoes(a, f);
    expect(a.posts, isEmpty, reason: 'A: the rebuilt row waits for its proven body');
    expect(locks(a), hasLength(1), reason: 'A: the Vault read rebuilt the π lock');
    expect(locks(a).single['commit'], isNull, reason: 'A: the rebuild has no output commit');
    a.ledger.rememberNote(f.row());
    expect(locks(a), hasLength(1), reason: 'A: the scanned lock joins the rebuilt row');
    expect(_hexOf(locks(a).single['commit']), commit, reason: 'A: the joined row carries the scanned commit');
    await _withdrawAsTheAppDoes(a, f);
    expect(a.posts, isEmpty, reason: 'A: scanned but not yet proven');
    prove(a);
    expect(locks(a).single['bodyProven'], isTrue, reason: 'A: the proof marks the joined row');
    await _withdrawAsTheAppDoes(a, f);
    expect(a.posts, hasLength(1), reason: 'A: the proven π lock posts once');
    expect(a.posts.single['nanos'], kPiSheNanos, reason: 'A: at π');
    expect(a.posts.single['retireProofs'], isNull, reason: 'A: one retired leaf');

    // Order B: the scan's row is first; the withdraw's Vault read adds no second row.
    final b = _WdRun(f, bodyProven: true);
    b.ledger.rememberNote(f.row());
    await _withdrawAsTheAppDoes(b, f);
    expect(b.posts, isEmpty, reason: 'B: scanned but not yet proven');
    expect(locks(b), hasLength(1), reason: 'B: the Vault read rebuilds no second row');
    prove(b);
    expect(locks(b).single['bodyProven'], isTrue, reason: 'B: the proof marks the scanned row');
    await _withdrawAsTheAppDoes(b, f);
    expect(locks(b), hasLength(1), reason: 'B: still one row after the second Vault read');
    expect(b.posts, hasLength(1), reason: 'B: the proven π lock posts once');
    expect(b.posts.single['nanos'], kPiSheNanos, reason: 'B: at π');
    expect(b.posts.single['retireProofs'], isNull, reason: 'B: one retired leaf');
  }, timeout: const Timeout(Duration(minutes: 10)));

  // Review round 7, CA7-2: the rule takes a leaf, scalar and blind held as
  // bytes, hex or a number list. Every reader that takes the rule reads each
  // form, and the leaf list hands bytes on.
  test('a π lock held as hex or as a number list is a leaf, a claim lock, voted, signed and withdrawn at π', () async {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'fs1_prover_unavailable');
    final f = _fixture();
    final forms = <String, Object Function(Uint8List)>{
      'hex': (b) => _hexOf(b),
      'a number list': (b) => List<dynamic>.from(b),
    };
    for (final form in forms.entries) {
      final why = form.key;
      final row = f.copy({
        for (final k in const ['note', 'scalar', 'blind']) k: form.value(_bytesOf(f.good[k])),
      });
      final leaves = reserveLockLeaves([row]);
      expect(leaves, hasLength(1), reason: '$why: a leaf');
      for (final k in const ['note', 'scalar', 'blind']) {
        expect(leaves!.single[k], isA<Uint8List>(), reason: '$why: the leaf list hands the $k on as bytes');
        expect(_hexOf(leaves.single[k]), _hexOf(f.good[k]), reason: '$why: the $k');
      }
      final claims = vaultClaimLocks(ShearLedger()..rememberNote(row));
      expect(claims, hasLength(1), reason: '$why: a claim lock');
      expect(_hexOf(claims.single.note), _hexOf(f.leaf), reason: '$why: the claim leaf');
      expect(_hexOf(claims.single.scalar), _hexOf(f.good['scalar']), reason: '$why: the claim scalar');
      expect(_hexOf(claims.single.blind), _hexOf(f.good['blind']), reason: '$why: the claim blind');
      expect(_vote(row), isNotNull, reason: '$why: voted as the book holds it');
      expect(_vote(Map<String, dynamic>.from(leaves!.single)), isNotNull, reason: '$why: voted as the leaf list gives it');
      expect(_build(f, [row]), isNotNull, reason: '$why: signed as the book holds it');
      final run = _WdRun(f);
      run.ledger.rememberNote(row);
      await _withdrawAsTheAppDoes(run, f);
      expect(run.posts, hasLength(1), reason: '$why: the π withdraw posts');
      expect(run.posts.single['nanos'], kPiSheNanos, reason: '$why: for π');
    }
  }, timeout: const Timeout(Duration(minutes: 5)));
}

/// The withdraw as the app (main.dart) and the CLI (shear_cli.dart) call it.
Future<void> _withdrawAsTheAppDoes(_WdRun run, _Fixture f) async {
  await postMaturedWithdraws(
    run.ledger,
    reserve: run.reserve,
    dest: f.id.address,
    payout: f.id.address,
    nowMs: run.slot,
    spendSeed: f.seed,
    local: false,
    publicIpConsent: true,
  );
}

Map<String, Object?>? _vote(Map<String, dynamic> row) => proveLeafVote(
      magic: _testBook,
      locks: [row],
      epoch: 1,
      choice: 0,
      seq: 1,
      proposalId: Uint8List(32)..[0] = 1,
    );

Map<String, Object?>? _build(_Fixture f, List<Map<String, dynamic>> leaves) => buildProvedWithdraw(
      magic: _testBook,
      dest20: Uint8List(20)..[0] = 9,
      nanos: kPiSheNanos,
      id: 'wd-shape',
      portalId: f.portal,
      anchor: 1,
      excess: Uint8List(32)..[0] = 1,
      fs1: const [0xf1],
      vin: [
        {'commit': Uint8List(32)..[0] = 2},
      ],
      admitProofs: [
        {'blob': const [0xf1]},
      ],
      leaves: [for (final l in leaves) Map<String, Object?>.from(l)],
      spendSeed: f.seed,
      releaseEpoch: 1,
    );

/// Every malformed shape: the field it replaces and the bad value.
Map<String, Map<String, dynamic>> _shapes(_Fixture f) {
  final leaf = f.leaf;
  final scalar = _bytesOf(f.good['scalar']);
  final blind = _bytesOf(f.good['blind']);
  final commit = _bytesOf(f.good['commit']);
  return {
    // A key the book holds as null: the row lacks that field.
    'note missing': {'note': null},
    'scalar missing': {'scalar': null},
    'blind missing': {'blind': null},
    // Every withdraw, vote and claim reader needs the amount, the epochs and
    // the unlock (review round 7, VS7-1).
    'amount missing': {'amount': null},
    'epochs missing': {'epochs': null},
    'unlock missing': {'unlock': null},
    'note empty': {'note': Uint8List(0)},
    'note 32 bytes': {'note': Uint8List(32)},
    'note the leaf less its last byte (63 bytes)': {'note': leaf.sublist(0, 63)},
    'note the leaf and one byte more (65 bytes)': {'note': Uint8List.fromList([...leaf, 0])},
    'note the leaf and 32 bytes more (96 bytes)': {'note': Uint8List.fromList([...leaf, ...Uint8List(32)])},
    'note 65 bytes as hex': {'note': _hexOf([...leaf, 0])},
    'note 63 bytes as hex': {'note': _hexOf(leaf.sublist(0, 63))},
    'note 128 characters that are not hex': {'note': 'zz' * 64},
    'note a number list with a value past a byte': {'note': <int>[...leaf.sublist(0, 63), 256]},
    'note a number': {'note': 12345},
    'scalar 31 bytes': {'scalar': scalar.sublist(0, 31)},
    'scalar 33 bytes': {'scalar': Uint8List.fromList([...scalar, 0])},
    'blind 31 bytes': {'blind': blind.sublist(0, 31)},
    'blind 33 bytes': {'blind': Uint8List.fromList([...blind, 0])},
    'commit 31 bytes': {'commit': commit.sublist(0, 31)},
    'commit 33 bytes': {'commit': Uint8List.fromList([...commit, 0])},
    'amount 2π': {'amount': 2 * kPiSheNanos},
    'amount π less one': {'amount': kPiSheNanos - 1},
    'amount 0': {'amount': 0},
    'amount π as a double': {'amount': kPiSheNanos.toDouble()},
    'amount π as text': {'amount': '$kPiSheNanos'},
    'unlock -1': {'unlock': -1},
    'unlock as text': {'unlock': '${f.good['unlock']}'},
    'unlockEpoch -1': {'unlockEpoch': -1},
    'unlockEpoch as text': {'unlockEpoch': '0'},
    'lockEpoch -1': {'lockEpoch': -1},
    'lockEpoch as text': {'lockEpoch': '0'},
    'lockIndex -1': {'lockIndex': -1},
    'lockIndex as text': {'lockIndex': '0'},
    'withdrawPeriod -1': {'withdrawPeriod': -1},
    'withdrawPeriod as text': {'withdrawPeriod': '0'},
    'epochs empty': {'epochs': <int>[]},
    'epochs -1': {'epochs': <int>[-1]},
    'epochs as text': {'epochs': <String>['0']},
    'epochs not a list': {'epochs': '0'},
    'portalId not hex': {'portalId': 'zz' * 32},
    'portalId 63 hex characters': {'portalId': f.portal.substring(1)},
    'portalId a number': {'portalId': 5},
    'kind send': {'kind': 'send'},
    'kind lockx': {'kind': 'lockx'},
  };
}

class _Fixture {
  _Fixture(this.id, this.seed, this.good, this.tranche);
  final ShearIdentity id;
  final Uint8List seed;

  /// The π lock row the wallet keeps after its lock (the send lock path).
  final Map<String, dynamic> good;

  /// The public tranche-book row of this lock.
  final Map<String, dynamic> tranche;

  Uint8List get leaf => good['note'] as Uint8List;
  String get portal => good['portalId'] as String;

  Map<String, dynamic> row() => Map<String, dynamic>.from(good);

  Map<String, dynamic> copy(Map<String, dynamic> change) => {...good, ...change};
}

/// One π lock, as the wallet seals it (sealSignReserveWire), at lock epoch 0.
_Fixture _fixture() {
  final id = createIdentity();
  final ledger = ShearLedger()..bindIdentity(id);
  final seed = ledger.spendSeed!;
  final sealed = sealSignReserveWire({
    'to': id.address,
    'from': id.address,
    'kind': 'lock',
    'nanos': kPiSheNanos,
    'spendSeed': seed,
    'magic': kTestSpendBook,
    'genesis': kTestSpendGenesis,
    'lockIndex': 0,
    'lockEpoch': 0,
    'vouts': [
      {'address': id.address, 'nanos': kPiSheNanos, 'kind': 'lock'},
    ],
  });
  final lockOut = Map<String, dynamic>.from(
    (sealed['vouts'] as List).cast<Map>().firstWhere((o) => o['kind'] == 'lock'),
  );
  final leaf = hexToBytes(sealed['vaultLockNote'] as String);
  final portal = '${sealed['portalId']}'.toLowerCase();
  final good = <String, dynamic>{
    'kind': 'lock',
    'scalar': _bytesOf(sealed['lockScalar']),
    'blind': _bytesOf(sealed['lockBlind']),
    'note': leaf,
    'unlock': sealed['lockUnlock'],
    'amount': kPiSheNanos,
    'nanos': kPiSheNanos,
    'epochs': <int>[0],
    'lockEpoch': 0,
    'lockIndex': 0,
    'portalId': portal,
    'commit': _bytesOf(lockOut['commit']),
    'height': _height,
    'vaultLock': true,
    'verified': true,
  };
  final tranche = <String, dynamic>{
    'portalId': portal,
    'epoch': 0,
    'commit': _hexOf(leaf.sublist(32, 64)),
  };
  return _Fixture(id, seed, good, tranche);
}

/// One withdraw run: a ledger with one own fee host, the tranche book of the
/// lock (matured at epoch 1), and the pool that records the posts. In body
/// mode the fee host's body is proven ([bodyProven]).
///
/// [read]: the wallet read the chain to its verified tip in this process
/// (the body scan reached the tip), as a real wallet has before any spend.
/// Without it the withdraw refuses at the send gate (X2) and posts nothing.
class _WdRun {
  factory _WdRun(_Fixture f, {bool bodyProven = false, bool read = true}) {
    final host = attachAdmitPub(
      sealCoinbaseNote(4000, dest20: Uint8List(20)..[0] = 3, kind: 'pot'),
      spendSeed: f.seed,
    );
    final posts = <Map<String, dynamic>>[];
    final pool = _WdPool(posts, {
      'pubs': [host['admitPub']],
      'commits': [host['commit']],
      'anchors': [
        {'height': 32, 'n': 1},
      ],
      'spendTags': <Object>[],
    }, [
      {...f.tranche, 'remainMs': 0},
    ]);
    addTearDown(pool.close);
    final ledger = ShearLedger(pool: pool)..bindIdentity(f.id);
    bindTestSpendChain(ledger);
    ledger.noteLiveHeight(40);
    ledger.settleTo(40);
    // The fee host is this wallet's own note (a withdraw draws it from the
    // Spendable pool, X2), as x2_vote_withdraw_gate_test seeds it.
    final home = ledger.homeDest(f.id.address, paymentCode: f.id.paymentCode);
    host['address'] = home;
    host['dest'] = home;
    host['height'] = 1;
    host['verified'] = true;
    if (bodyProven) host['bodyProven'] = true;
    ledger.rememberNote(host);
    if (read) ledger.scanToTip();
    const t0 = 1700000000000;
    final reserve = ShearReserve()
      ..currentEpoch = 1
      ..epochStartMs = t0;
    reserve.portal(f.id.address)
      ..staked = kPiSheNanos
      ..joined = true;
    return _WdRun._(ledger, reserve, posts, vaultWithdrawSlotMs(reserve, 0, f.portal), pool);
  }
  _WdRun._(this.ledger, this.reserve, this.posts, this.slot, this.pool);
  final _WdPool pool;
  final ShearLedger ledger;
  final ShearReserve reserve;
  final List<Map<String, dynamic>> posts;
  final int slot;
}

class _WdPool extends ShearPoolClient with ServesGenesisHeader {
  _WdPool(this.posts, this.flux, this.tranches)
      : super(
          baseUrl: 'http://127.0.0.1:9',
          http: HttpClient()..connectionTimeout = const Duration(milliseconds: 50),
        );

  final List<Map<String, dynamic>> posts;
  final Map<String, dynamic> flux;
  final List<Map<String, Object?>> tranches;

  @override
  // r46c CA P3-6: each anchor row names the root of the leaves served now.
  Future<Map<String, dynamic>> fluxset({String? since}) async => fluxWithRoots(flux);

  /// Vault (tranche book) reads.
  int bookReads = 0;

  @override
  Future<Map<String, dynamic>> reserveTrancheBook() async {
    bookReads += 1;
    return {'ok': true, 'tranches': tranches};
  }

  @override
  Future<Map<String, dynamic>> postRaw(Map<String, dynamic> body) async {
    posts.add(body);
    return {'ok': true, 'id': 'wd-shape'};
  }
}

int _sum(List<Map<String, Object?>> leaves) =>
    leaves.fold<int>(0, (s, l) => s + (l['amount'] is int ? l['amount'] as int : 0));

Uint8List _bytesOf(Object? v) =>
    v is String ? hexToBytes(v) : Uint8List.fromList(List<int>.from(v as List));

String _hexOf(Object? v) {
  if (v is String) return v.toLowerCase();
  if (v is List) return v.map((b) => (b as int).toRadixString(16).padLeft(2, '0')).join();
  return '$v';
}
