// X2 (WH round-4 P2-2): a vote fee and a withdraw host are spends. They
// pass the send gate (no read this process, a failed read or a scan short of
// the verified tip refuses as a send does, and nothing is posted), they take
// their note from the Spendable pool (never a note a running send or merge
// holds), and they hold that note from the pick until the post ends.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_eip712.dart';
import 'package:shear_wallet/shear_fs1.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_note.dart';
import 'package:shear_wallet/shear_reserve.dart';
import 'package:shear_wallet/shear_ristretto.dart';
import 'package:shear_wallet/shear_withdraw.dart';

import 'support/flux_root.dart';
import 'support/scanned_book.dart';
import 'support/spend_chain.dart';

const _running = 'send-hold:running-send';

void main() {
  test('X2: a withdraw refuses with no read and posts nothing, as a send does; once read it posts', () async {
    final unread = await _withdraw(read: false);
    expect(unread.error, isA<StateError>(), reason: 'no read this process: ${unread.error}');
    expect((unread.error as StateError).message, kErrHeaderSync);
    expect(unread.posts, isEmpty, reason: 'nothing reaches the node');
    expect(unread.hosts.first['spent'], isNot(true));
    expect(unread.bookReads, 0, reason: 'the refusal comes before any vault read');

    final read = await _withdraw(read: true);
    expect(read.error, isNull, reason: '${read.error}');
    expect(read.posts, hasLength(1), reason: 'the same book once read posts, so the refusal was the gate');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('X2: a withdraw never takes a host a running send holds, and holds its host until the post ends', () async {
    final run = await _withdraw(read: true, hosts: 2, holdFirst: true);
    expect(run.error, isNull, reason: '${run.error}');
    expect(run.posts, hasLength(1));
    final held = run.hosts[0];
    final used = run.hosts[1];
    expect(held['spent'], isNot(true), reason: 'the held host is not spent');
    expect(held['reservedBy'], _running, reason: 'and the running send still holds it');
    expect(used['spent'], isTrue, reason: 'the free host paid the withdraw');
    expect(run.heldAtPost, isNotNull, reason: 'the host is held while the withdraw posts');
    expect(run.heldAtPost, startsWith('send-hold:'));
    expect(run.heldAtPost, isNot(_running));
    expect(run.spendableAtPost, BigInt.zero, reason: 'Spendable leaves out both held hosts at the post');
    expect(used['reservedBy'], isNull, reason: 'the hold ends with the post');
  }, timeout: const Timeout(Duration(minutes: 5)));

  // V9 (FUX r6 P3-2): a matured withdraw whose only fee host a running send
  // holds says the fee note is the reason, never that the epoch is open.
  test('V9: a matured withdraw with no free fee host says why (the fee note), never that the epoch is open', () async {
    final run = await _withdraw(read: true, holdFirst: true);
    expect(run.error, isNull, reason: '${run.error}');
    expect(run.posts, isEmpty, reason: 'nothing reaches the node');
    expect(run.hosts.first['reservedBy'], _running, reason: 'the running send keeps its hold');
    final shown = reservePostWaitCopy(remark: run.remark, waitMs: run.waitMs);
    expect(shown, isNot(contains('epoch is still open')), reason: shown);
    expect(shown, 'Not enough Continuum spendable for the withdraw tx fee.');
  }, timeout: const Timeout(Duration(minutes: 5)));

  // V2 (CA r6 P3-1, audit): the withdraw re-checks its host hold right
  // before the post, after the proof await, as the vote does.
  test('V2: a withdraw host another spender takes while the withdraw proves is never posted', () async {
    var took = 0;
    final run = await _withdraw(read: true, duringProof: (hosts) {
      final r = hosts[0]['reservedBy']?.toString() ?? '';
      if (r.startsWith('send-hold:withdraw:')) {
        hosts[0]['reservedBy'] = 'building:x';
        took += 1;
      }
    });
    expect(took, greaterThan(0), reason: 'the other spender took the host while the withdraw proved');
    expect(run.posts, isEmpty, reason: 'the withdraw posts no spend of a host another spender holds');
    expect(run.hosts[0]['spent'], isNot(true));
    expect(run.hosts[0]['reservedBy'], 'building:x', reason: 'the other spender keeps its hold');
    expect(reservePostWaitCopy(remark: run.remark, waitMs: run.waitMs), 'Not enough Continuum spendable for the withdraw tx fee.');
  }, timeout: const Timeout(Duration(minutes: 5)));

  // W5 (round-6 mutant v9a): the branch where the withdraw's hold on its
  // host is refused. The book holds two rows of one commit (a credit follow
  // install adds the rows it carries as they come, with no join): the first
  // a running send holds, the second free, so the Spendable pool offers the
  // second and the hold is refused on the live row of that commit. The
  // withdraw posts nothing and names the fee note.
  test('W5: a withdraw whose host hold is refused (another spender holds the live row of its commit) names the fee note',
      () async {
    final run = await _withdraw(read: true, hosts: 2, holdFirst: true, sameCommit: true);
    expect(run.error, isNull, reason: '${run.error}');
    expect(run.posts, isEmpty, reason: 'nothing reaches the node');
    expect(run.hosts[0]['reservedBy'], _running, reason: 'the running send keeps its hold');
    expect(run.hosts[1]['reservedBy'], isNull, reason: 'the refused hold changes nothing');
    expect(run.hosts[1]['spent'], isNot(true));
    expect(run.remark, kReserveWithdrawFeeShort);
  }, timeout: const Timeout(Duration(minutes: 5)));

  // W1: a withdraw the node took is reported as posted even when the local
  // vault book holds no stake to settle (a wallet restored with no saved
  // vault snapshot): never "nothing was posted" for a post that happened.
  test('W1: a withdraw the node took is reported as posted when the local vault book cannot settle it', () async {
    final run = await _withdraw(read: true, localStake: false);
    expect(run.error, isNull, reason: '${run.error}');
    expect(run.posts, hasLength(1), reason: 'the node took the withdraw');
    expect(run.remark, isEmpty, reason: 'the post is reported, not refused: ${run.remark}');
  }, timeout: const Timeout(Duration(minutes: 5)));

  // U2 (WH7-P3-2, CA P3-1, FUX P3-C, Supply P3-1/P3-2): after a withdraw the
  // node took, the local settle is what was posted (the posted principal),
  // never an invented empty settle, and a local payout label never refuses a
  // settle the chain already made.
  test('U2: a withdraw the node took, with no local stake, settles the posted principal (no empty settle)', () async {
    final run = await _withdraw(read: true, localStake: false);
    expect(run.error, isNull, reason: '${run.error}');
    expect(run.posts, hasLength(1), reason: 'the node took the withdraw');
    final settled = run.settled!;
    expect(settled['principal'], kPiSheNanos, reason: '$settled');
    expect(settled['payout'], kPiSheNanos, reason: 'the posted payout: $settled');
    expect(settled.containsKey('interest'), isFalse, reason: 'no local reward figure is invented: $settled');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('U2: a withdraw the node took settles the portal even when the lock named another payout dest', () async {
    final run = await _withdraw(read: true, otherPayoutLabel: true);
    expect(run.error, isNull, reason: '${run.error}');
    expect(run.posts, hasLength(1), reason: 'the node took the withdraw');
    expect(run.reserve.portal(run.dest).nanos, 0, reason: 'the posted pi is no longer shown locked');
    expect(run.reserve.totalLockedNanos, 0, reason: 'Overall drops by the posted principal');
    expect(run.settled!['principal'], kPiSheNanos);
    // r9 T1 (CA P3-1, Supply P3-A): a withdraw pays the principal only
    // (crypto/reserve_vault.js withdrawPaysInterest): the settle names the
    // posted payout, never a modelled reward.
    expect(run.settled!['payout'], kPiSheNanos, reason: 'the posted payout (no stub on this tranche): ${run.settled}');
    expect(run.settled!.containsKey('interest'), isFalse, reason: 'no reward is paid by a withdraw: ${run.settled}');
  }, timeout: const Timeout(Duration(minutes: 5)));

  // r9 T1 (CA P3-1, Supply P3-A): the chain pays a withdraw its principal
  // (plus the tranche's arrival stub on the receipt); the reward stays for
  // the claim, so the book keeps it claimable.
  test('T1: a withdraw the node took settles what the chain pays; the unclaimed reward stays claimable', () async {
    final run = await _withdraw(read: true);
    expect(run.error, isNull, reason: '${run.error}');
    expect(run.posts, hasLength(1), reason: 'the node took the withdraw');
    expect(run.settled!['principal'], kPiSheNanos, reason: '${run.settled}');
    expect(run.settled!['payout'], kPiSheNanos, reason: 'the posted payout, never principal + reward: ${run.settled}');
    expect(run.settled!.containsKey('interest'), isFalse, reason: '${run.settled}');
    expect(run.reserve.portal(run.dest).nanos, 0, reason: 'the posted principal left the portal');
  }, timeout: const Timeout(Duration(minutes: 5)));

  // r9 T1 follow: the payout shown is the posted receipt, the principal plus
  // the tranche's arrival stub, read from what was sealed and posted.
  test('T1: the settled payout is the posted receipt (principal + the arrival stub)', () async {
    const stub = 7654321;
    final run = await _withdraw(read: true, stub: stub);
    expect(run.error, isNull, reason: '${run.error}');
    expect(run.posts, hasLength(1), reason: 'the node took the withdraw');
    expect(run.settled!['principal'], kPiSheNanos, reason: '${run.settled}');
    expect(run.settled!['payout'], kPiSheNanos + stub, reason: 'the receipt carries principal + stub: ${run.settled}');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('U2: a withdraw the node took leaves the portal even when the local book cannot settle it by its clock', () async {
    final run = await _withdraw(read: true, clockMovesAtPost: true);
    expect(run.error, isNull, reason: '${run.error}');
    expect(run.posts, hasLength(1), reason: 'the node took the withdraw: ${run.remark}');
    expect(run.reserve.portal(run.dest).nanos, 0, reason: 'the posted pi is no longer shown locked (kills u2c)');
    expect(run.reserve.totalLockedNanos, 0, reason: 'Overall drops by the posted principal');
    expect(run.settled!['principal'], kPiSheNanos);
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('U2: a partial withdraw the node took, with another payout label, leaves the rest locked and Overall reduced', () async {
    final run = await _withdraw(read: true, otherPayoutLabel: true, stakedPi: 2);
    expect(run.error, isNull, reason: '${run.error}');
    expect(run.posts, hasLength(1), reason: 'the node took the withdraw');
    expect(run.reserve.portal(run.dest).nanos, kPiSheNanos, reason: 'one pi stays locked');
    expect(run.reserve.totalLockedNanos, kPiSheNanos, reason: 'Overall is 2pi - pi, never 3pi');
    expect(run.settled!['principal'], kPiSheNanos, reason: 'the posted principal: ${run.settled}');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('X2: a vote with no read refuses as a send does and posts nothing; once read it posts', () async {
    final unread = await _vote(read: false);
    expect(unread.result.enacted, isFalse);
    expect(unread.result.remark, kErrHeaderSync);
    expect(unread.posts, isEmpty, reason: 'nothing reaches the node');

    final read = await _vote(read: true);
    expect(read.result.enacted, isTrue, reason: read.result.remark);
    expect(read.posts, hasLength(1));
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('X2: a vote never takes a fee note a running send holds, and holds its fee note until it posts', () async {
    final blocked = await _vote(read: true, holdFee: true);
    expect(blocked.result.enacted, isFalse, reason: 'the only fee note is held by a running send');
    expect(blocked.posts, isEmpty);
    expect(blocked.fee['reservedBy'], _running);
    expect(blocked.fee['spent'], isNot(true));

    final run = await _vote(read: true);
    expect(run.result.enacted, isTrue, reason: run.result.remark);
    expect(run.heldAtPost, isNotNull, reason: 'the fee note is held while the vote posts');
    expect(run.heldAtPost, startsWith('send-hold:'));
    expect(run.spendableAtPost, BigInt.zero, reason: 'Spendable leaves the held fee note out at the post');
    expect(run.fee['spent'], isTrue);
    expect(run.fee['reservedBy'], isNull, reason: 'the hold ends with the post');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('Z5: a dry vote proves and signs every leaf, posts none, spends and keeps no note', () async {
    final run = await _vote(read: true, leaves: 2, dryRun: true);
    expect(run.posts, isEmpty, reason: 'a dry run posts nothing');
    expect(run.result.enacted, isFalse);
    final ids = run.result.dryRunTx;
    expect(ids, isNotNull, reason: run.result.remark);
    expect(ids!.split(','), hasLength(2), reason: 'each leaf signed: $ids');
    for (final id in ids.split(',')) {
      expect(id, matches(RegExp(r'^leaf-vote-[0-9a-f]{16}$')));
    }
    for (final f in run.fees) {
      expect(f['spent'], isNot(true), reason: 'a dry vote spends no fee note');
      expect(f['reservedBy'], isNull, reason: 'and holds none once it ends');
    }
  }, timeout: const Timeout(Duration(minutes: 5)));

  // Z3 (WH5-P2-1, VS P2-1, CA P2-1): a vote of two or more leaves holds
  // every planned fee note before its first prove/post await, and a hold
  // never overwrites another spender's hold.
  test('Z3: a two-leaf vote holds every planned fee note before its first post', () async {
    final run = await _vote(read: true, leaves: 2);
    expect(run.result.enacted, isTrue, reason: run.result.remark);
    expect(run.posts, hasLength(2));
    expect(run.heldAtFirstPost, hasLength(2));
    for (final (i, r) in run.heldAtFirstPost.indexed) {
      expect(r, isNotNull, reason: 'fee note $i is free while the first leaf posts');
      expect(r, startsWith('send-hold:vote:'), reason: 'fee note $i is held by the vote');
    }
    expect(run.spendableAtFirstPost, BigInt.zero, reason: 'Spendable leaves out every planned fee note at the first post');
    for (final f in run.fees) {
      expect(f['spent'], isTrue);
      expect(f['reservedBy'], isNull, reason: 'the holds end with the vote');
    }
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('Z3: a fee note another spender holds while the first leaf posts is never spent by the vote', () async {
    final run = await _vote(read: true, leaves: 2, atFirstPost: (fees) => fees[1]['reservedBy'] = _running);
    expect(run.result.enacted, isFalse, reason: 'the vote stops at the leaf whose fee note it no longer holds');
    expect(run.posts, hasLength(1), reason: 'the vote posts no spend of a note another spender holds');
    expect(run.fees[0]['spent'], isTrue);
    expect(run.fees[1]['spent'], isNot(true));
    expect(run.fees[1]['reservedBy'], _running, reason: 'the running spender keeps its hold');
    expect(run.spendableAfter, BigInt.zero, reason: 'Spendable still leaves out the note the running spender holds');
  }, timeout: const Timeout(Duration(minutes: 5)));

  // V2 (CA r6 P3-1): the vote re-checks its fee-note hold right before the
  // post, after the proof await: a spender that took the note while the leaf
  // proved (the merge's reserve, which overwrote holds) keeps it, and the
  // vote posts no spend of it.
  test('V2: a fee note another spender takes while its leaf proves is never posted by the vote', () async {
    var took = 0;
    final run = await _vote(read: true, duringProof: (fees) {
      final r = fees[0]['reservedBy']?.toString() ?? '';
      if (r.startsWith('send-hold:vote:')) {
        fees[0]['reservedBy'] = 'building:x';
        took += 1;
      }
    });
    expect(took, 1, reason: 'the other spender took the note while the leaf proved');
    expect(run.result.enacted, isFalse, reason: 'the vote stops at the leaf whose fee note it no longer holds');
    expect(run.posts, isEmpty, reason: 'the vote posts no spend of a note another spender holds');
    expect(run.fees[0]['spent'], isNot(true));
    expect(run.fees[0]['reservedBy'], 'building:x', reason: 'the other spender keeps its hold');
    expect(run.spendableAfter, BigInt.zero, reason: 'Spendable still leaves out the held note');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('Z3: holdSpendNote refuses a note another spender holds or a spent note, and never overwrites the hold', () async {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    ledger.rememberNote(attachAdmitPub(
      sealCoinbaseNote(4000, dest20: Uint8List(20)..[0] = 9, kind: 'pot'),
      spendSeed: hexToBytes(id.seedHex),
    ));
    final row = ledger.notes.last;
    row['reservedBy'] = _running;
    expect(ledger.holdSpendNote(row, 'withdraw'), isNull, reason: 'a held note is not taken');
    expect(row['reservedBy'], _running, reason: 'the other spender keeps its hold');
    row.remove('reservedBy');
    row['spent'] = true;
    expect(ledger.holdSpendNote(row, 'vote'), isNull, reason: 'a spent note is not taken');
    expect(row['reservedBy'], isNull);
    row.remove('spent');
    final key = ledger.holdSpendNote(row, 'vote');
    expect(key, startsWith('send-hold:vote:'), reason: 'a free note is held');
    expect(row['reservedBy'], key);
  }, timeout: const Timeout(Duration(minutes: 5)));
}

class _WdRun {
  _WdRun(this.posts, this.hosts, this.error, this.heldAtPost, this.spendableAtPost, this.bookReads,
      {this.remark = '', this.waitMs, this.settled, required this.reserve, this.dest = ''});
  final Map<String, int>? settled;
  final ShearReserve reserve;
  final String dest;
  final String remark;
  final int? waitMs;
  final List<Map<String, dynamic>> posts;
  final List<Map<String, dynamic>> hosts;
  final Object? error;
  final String? heldAtPost;
  final BigInt? spendableAtPost;
  final int bookReads;
}

Future<_WdRun> _withdraw({
  required bool read,
  int hosts = 1,
  bool holdFirst = false,
  bool sameCommit = false,
  bool localStake = true,
  int stakedPi = 1,
  bool otherPayoutLabel = false,
  bool clockMovesAtPost = false,
  int stub = 0,
  void Function(List<Map<String, dynamic>> hosts)? duringProof,
}) async {
  expect(Fs1Native.tryLoad(), isNotNull, reason: 'fs1_prover_unavailable');
  final bound = createIdentity();
  final spend = hexToBytes(bound.seedHex);
  final dest = bound.address;
  final portal = portalsFromSeed(spend, 1).first['portalId'] as String;
  final leaf = _leaf(portalId: portal);
  final hostNotes = <Map<String, dynamic>>[
    for (var i = 0; i < hosts; i++)
      attachAdmitPub(sealCoinbaseNote(4000, dest20: Uint8List(20)..[0] = 3 + i, kind: 'pot'), spendSeed: spend),
  ];
  final posts = <Map<String, dynamic>>[];
  late final ShearLedger ledger;
  ShearReserve? movingReserve;
  String? heldAtPost;
  BigInt? spendableAtPost;
  final pool = _Pool(posts, {
    'pubs': [for (final h in hostNotes) h['admitPub']],
    'commits': [for (final h in hostNotes) h['commit']],
    'anchors': [
      {'height': 32, 'n': hostNotes.length},
    ],
    'spendTags': <Object>[],
  }, tranches: {
    portal: [
      {'commit': _hex((leaf['note'] as Uint8List).sublist(32, 64)), 'epoch': 0, 'remainMs': 0, if (stub > 0) 'stubNanos': stub},
    ],
  }, atPost: () {
    for (final n in ledger.notes) {
      final r = n['reservedBy']?.toString();
      if ((n['kind'] ?? '') == 'pot' && r != null && r != _running) heldAtPost = r;
    }
    spendableAtPost = ledger.displayedSpendableNanos('', paymentCode: null);
    // U2: a vault read during the post moves the book's epoch clock on, so
    // its own rule cannot settle the withdraw the node just took.
    if (clockMovesAtPost) movingReserve!.epochStartMs = 4000000000000;
  });
  addTearDown(pool.close);
  ledger = ShearLedger(pool: pool)..bindIdentity(bound);
  bindTestSpendChain(ledger);
  ledger.noteLiveHeight(40);
  ledger.settleTo(40);
  final home = ledger.homeDest(dest, paymentCode: bound.paymentCode);
  for (final host in hostNotes) {
    host['height'] = 1;
    host['verified'] = true;
    host['address'] = home;
    host['dest'] = home;
    ledger.rememberNote(host);
  }
  ledger.rememberNote(Map<String, dynamic>.from(leaf));
  if (read) ledger.scanToTip();
  final stored = [for (final n in ledger.notes) if ((n['kind'] ?? '') == 'pot') n];
  if (sameCommit) {
    for (final k in const ['commit', 'noteCommit', 'r', 'admitPub']) {
      stored[1][k] = stored[0][k];
    }
  }
  if (holdFirst) stored.first['reservedBy'] = _running;
  if (duringProof != null) pool.atFlux = () => duringProof(stored);
  const t0 = 1700000000000;
  final reserve = ShearReserve()
    ..currentEpoch = 1
    ..epochStartMs = t0;
  if (localStake) {
    reserve.portal(dest)
      ..staked = stakedPi * kPiSheNanos
      ..joined = true;
    reserve.totalLockedNanos = stakedPi * kPiSheNanos;
    // U2: the lock recorded another dest as the portal payout (the funding
    // dest of a GUI lock), not the dest the withdraw names.
    if (otherPayoutLabel) reserve.portal(dest).payout = ledger.homeDest(createIdentity().address);
  }
  movingReserve = reserve;
  Object? error;
  List<({ShearTx tx, Map<String, int> settled})> got = const [];
  try {
    got = await postMaturedWithdraws(
      ledger,
      reserve: reserve,
      dest: dest,
      payout: dest,
      nowMs: vaultWithdrawSlotMs(reserve, 0, portal),
      spendSeed: spend,
      leaves: reserveLockLeaves(ledger.notes),
      local: false,
      publicIpConsent: true,
    );
  } catch (e) {
    error = e;
  }
  return _WdRun(posts, stored, error, heldAtPost, spendableAtPost, pool.bookReads,
      remark: ledger.reserveRemark,
      waitMs: ledger.reserveWaitMs,
      settled: got.isEmpty ? null : got.last.settled,
      reserve: reserve,
      dest: dest);
}

class _VoteRun {
  _VoteRun(this.result, this.posts, this.fees, this.heldAtPost, this.spendableAtPost, this.heldAtFirstPost,
      this.spendableAtFirstPost, this.spendableAfter);
  final ReserveVoteResult result;
  final List<Map<String, dynamic>> posts;
  final List<Map<String, dynamic>> fees;
  Map<String, dynamic> get fee => fees.first;
  final String? heldAtPost;
  final BigInt? spendableAtPost;

  /// Each fee note's `reservedBy` when the first leaf posts (plan order).
  final List<String?> heldAtFirstPost;
  final BigInt? spendableAtFirstPost;
  final BigInt spendableAfter;
}

/// A vote of [leaves] leaves (staked [leaves] pi, one fee note per leaf).
/// [atFirstPost] runs inside the first post, with the stored fee notes in
/// plan order, before the vote goes on to its next leaf.
Future<_VoteRun> _vote({
  required bool read,
  bool holdFee = false,
  int leaves = 1,
  void Function(List<Map<String, dynamic>> fees)? atFirstPost,
  bool dryRun = false,
  void Function(List<Map<String, dynamic>> fees)? duringProof,
}) async {
  expect(Fs1Native.tryLoad(), isNotNull, reason: 'fs1_prover_unavailable');
  final id = createIdentity();
  final dest = id.address;
  final seed = hexToBytes(id.seedHex);
  final voteL = estimateSendLevyUnits(inputs: 1, outputs: 1);
  final reserve = ShearReserve()..currentEpoch = 1;
  reserve.portal(dest).staked = leaves * kPiSheNanos;
  const open = 100;
  final close = voteCloseHeightOf(open)!;
  final feeNotes = <Map<String, dynamic>>[
    for (var i = 0; i < leaves; i++)
      attachAdmitPub(
        sealCoinbaseNote(voteL, dest20: Uint8List(20)..[0] = 4 + i, kind: 'pot'),
        spendSeed: seed,
      ),
  ];
  for (final fee in feeNotes) {
    fee['nanos'] = voteL;
  }
  final feeHexes = [for (final fee in feeNotes) _hex(fee['commit'] as Uint8List)];
  const height = 200;
  final posts = <Map<String, dynamic>>[];
  late final ShearLedger ledger;
  late final List<Map<String, dynamic>> stored;
  String? heldAtPost;
  BigInt? spendableAtPost;
  List<String?> heldAtFirstPost = const [];
  BigInt? spendableAtFirstPost;
  final pool = _Pool(posts, {
    'pubs': [for (final fee in feeNotes) fee['admitPub']],
    'commits': [for (final fee in feeNotes) fee['commit']],
    'height': 200,
    'anchors': [
      {'height': 192, 'n': feeNotes.length},
    ],
    'spendTags': <Object>[],
  }, atPost: () {
    for (final n in ledger.notes) {
      final r = n['reservedBy']?.toString();
      if ((n['kind'] ?? '') == 'pot' && r != null) heldAtPost = r;
    }
    spendableAtPost = ledger.displayedSpendableNanos(dest, paymentCode: id.paymentCode);
    if (posts.isEmpty) {
      heldAtFirstPost = [for (final n in stored) n['reservedBy']?.toString()];
      spendableAtFirstPost = spendableAtPost;
      atFirstPost?.call(stored);
    }
  });
  if (duringProof != null) pool.atFlux = () => duringProof(stored);
  addTearDown(pool.close);
  ledger = ShearLedger(pool: pool)..bindIdentity(id);
  final home = ledger.homeDest(dest, paymentCode: id.paymentCode);
  for (final fee in feeNotes) {
    fee['address'] = home;
    fee['dest'] = home;
    fee['verified'] = true;
  }
  ledger.rememberNodeChain(bodies: [
    {
      'height': open,
      'txs': [
        {
          'coinbase': true,
          'epochCensusCommit': [
            {'epoch': 1, 'leafCount': leaves, 'openHeight': open},
          ],
        },
      ],
    },
  ]);
  for (final fee in feeNotes) {
    fee['height'] = 30;
    ledger.rememberNote(fee);
  }
  ledger.noteLiveHeight(height);
  ledger.settleTo(height);
  for (var i = 0; i < leaves; i++) {
    ledger.rememberNote({
      'kind': 'lock',
      'scalar': scalarBytes(randomScalar()),
      'blind': scalarBytes(randomScalar()),
      'note': Uint8List(64)..[0] = i,
      'amount': kPiSheNanos,
      'epochs': [1],
      'unlock': 0,
    });
  }
  if (read) ledger.scanToTip();
  stored = [
    for (final hex in feeHexes)
      ledger.notes.firstWhere(
          (n) => (n['kind'] ?? '') == 'pot' && n['commit'] is List && _hex(List<int>.from(n['commit'] as List)) == hex),
  ];
  if (holdFee) stored.first['reservedBy'] = _running;
  final dir = Directory.systemTemp.createTempSync('shear-x2-vote-');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  File('${dir.path}${Platform.pathSeparator}vote-plan.json').writeAsStringSync(jsonEncode({
    'epoch': 1,
    'openHeight': open,
    'closeHeight': close,
    'txs': [
      for (var i = 0; i < leaves; i++) {'leaf': i, 'height': height, 'feeInput': feeHexes[i]},
    ],
  }));
  final result = await castPlannedLeafVotes(
    ledger: ledger,
    reserve: reserve,
    planDir: dir.path,
    restFrame: dest,
    dest: dest,
    choice: kVoteIncrease,
    spendSeed: seed,
    local: false,
    publicIpConsent: true,
    dryRun: dryRun,
  );
  return _VoteRun(result, posts, stored, heldAtPost, spendableAtPost, heldAtFirstPost, spendableAtFirstPost,
      ledger.displayedSpendableNanos(dest, paymentCode: id.paymentCode));
}

/// A Vault leaf of one pi, withdrawable at epoch 0 (as vault_fix_v12_test).
Map<String, Object?> _leaf({required String portalId}) {
  final scalar = scalarBytes(randomScalar());
  final blind = scalarBytes(randomScalar());
  final note = vaultLeafNote(amount: kPiSheNanos, scalar: scalar, blind: blind, unlock: 0);
  return {
    'kind': 'lock',
    'scalar': scalar,
    'blind': blind,
    'note': note,
    'unlock': 0,
    'amount': kPiSheNanos,
    'epochs': <int>[0],
    'withdrawPeriod': 0,
    'portalId': portalId,
    'lockIndex': 0,
  };
}

String _hex(List<int> raw) => raw.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

class _Pool extends ShearPoolClient with ServesGenesisHeader {
  _Pool(this.posts, this.flux, {this.tranches = const {}, this.atPost})
      : super(
          baseUrl: 'http://127.0.0.1:9',
          http: HttpClient()..connectionTimeout = const Duration(milliseconds: 50),
        );

  final List<Map<String, dynamic>> posts;
  final Map<String, dynamic> flux;
  final Map<String, List<Map<String, Object?>>> tranches;
  final void Function()? atPost;
  int bookReads = 0;

  /// Runs on every fluxset read (a spend proves against the set it reads).
  void Function()? atFlux;

  @override
  Future<Map<String, dynamic>> fluxset({String? since}) async {
    atFlux?.call();
    // r46c CA P3-6: each anchor row names the root of the leaves served now.
    return fluxWithRoots(flux);
  }

  @override
  Future<Map<String, dynamic>> reserveTrancheBook() async {
    bookReads += 1;
    final rows = <Map<String, Object?>>[];
    for (final entry in tranches.entries) {
      for (final row in entry.value) {
        rows.add({...row, 'portalId': entry.key});
      }
    }
    return {'ok': true, 'tranches': rows};
  }

  @override
  Future<Map<String, dynamic>> postRaw(Map<String, dynamic> body) async {
    atPost?.call();
    posts.add(body);
    return {'ok': true, 'id': 'x2-${posts.length}'};
  }
}
