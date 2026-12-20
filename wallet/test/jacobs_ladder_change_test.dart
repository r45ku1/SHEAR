// C-708 (owner design GO, 7 Dec 2026), Jacob's Ladder: every Flow send has 3
// hidden outputs and the decoy. When a send's change is the coin the wallet's
// ladder would cut next (ladderCutIndex), the send cuts it itself: the change
// is posted as two coins, on two of this wallet's own one-time dests, in the
// hidden output a filler would otherwise take. No extra send, no extra levy.
// Otherwise the change stays one coin and the third output is a filler.
//
// Every case goes through submitContinuumSend (what the Send button calls).
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_fs1.dart' show kFs1AnchorQuantum;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';

import 'support/sealed_book.dart';
import 'support/scanned_book.dart';
import 'support/she.dart';

/// Accepts every Flow send and records what it posted. Nothing reaches a network.
class _LadderPool extends SealedNotePool {
  final vouts = <List<dynamic>>[];
  final fees = <int?>[];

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
    vouts.add(List<dynamic>.from(vout ?? const []));
    fees.add(fee);
    return {'ok': true, 'tx': {'id': 'tx-${vouts.length}', 'from': from, 'to': to, 'nanos': nanosWire, 'kind': kind ?? 'send'}};
  }
}

typedef _Book = ({ShearLedger ledger, ShearIdentity id, Uint8List seed, _LadderPool pool, String dest});

/// A wallet whose only coins are [nanosEach] (real sealed notes), all Spendable.
_Book _book(List<BigInt> nanosEach) {
  final id = createIdentity();
  final seed = seedOf(id);
  final pool = _LadderPool();
  final ledger = ShearLedger(pool: pool)..bindIdentity(id);
  pool.follow = ledger;
  ledger.spendSeed = seed;
  ledger.autoConsolidate = false;
  final dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
  for (final n in nanosEach) {
    final note = sealedNoteOn(dest, seed, n.toInt(), height: 1);
    ledger.rememberNote(note);
    pool.addLive(note, 1);
  }
  final tip = kFs1AnchorQuantum + ShearLedger.spendableConfirmations;
  ledger.noteLiveHeight(tip);
  ledger.settleTo(tip);
  ledger.scanToTip();
  ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
  return (ledger: ledger, id: id, seed: seed, pool: pool, dest: dest);
}

String _payee() {
  final payee = createIdentity();
  return (ShearLedger()..bindIdentity(payee)).allocateReceiveDest(payee.address, paymentCode: payee.paymentCode);
}

Future<ContinuumSendResult> _submit(_Book b, String to, BigInt nanos) => submitContinuumSend(
      ledger: b.ledger,
      restFrame: b.id.address,
      paymentCode: b.id.paymentCode,
      startTo: '',
      enteredTo: to,
      nanos: nanos,
      spendSeed: b.seed,
      local: false,
      allowPublicHttp: true,
      publicNode: false,
      publicIpConsent: true,
    );

/// This send's own unmined outputs the wallet kept: its change coins.
List<Map<String, dynamic>> _changeCoins(_Book b, String payee) => [
      for (final n in b.ledger.notes)
        if (n['postOut'] != null && n['spent'] != true && (n['address'] ?? n['dest']) != payee) n,
    ];

BigInt _units(Map<String, dynamic> n) => noteNanosExact(n)!;

const _timeout = Timeout(Duration(minutes: 10));

void main() {
  test('ladderChangeParts: halves the change only when it is the ladder\'s next cut', () {
    final cut = ladderCutMin();
    // No change: no coin.
    expect(ladderChangeParts(BigInt.zero, [she('1')]), isEmpty);
    // A lone change (no other coin, fewer coins than the ladder wants): the
    // smallest coin is a gap to nothing, so it is cut; the larger half first.
    expect(ladderChangeParts(she('7'), const []), [she('3.5'), she('3.5')]);
    final odd = she('7') + BigInt.one;
    expect(ladderChangeParts(odd, const []), [she('3.5') + BigInt.one, she('3.5')]);
    // The gap is another coin (4 > 2.5 x 1): the change stays whole.
    expect(ladderChangeParts(she('1'), [she('4'), she('0.25'), she('0.25')]), [she('1')]);
    // The change is the big coin over a small one (7 > 2.5 x 1): cut.
    expect(ladderChangeParts(she('7'), [she('1')]), [she('3.5'), she('3.5')]);
    // Under the cut minimum a coin is never cut, the ladder's own rule.
    expect(ladderChangeParts(cut - BigInt.one, const []), [cut - BigInt.one]);
    // The two parts always sum to the change.
    for (final c in [cut, cut + BigInt.one, she('0.01'), she('123.45678901234')]) {
      final parts = ladderChangeParts(c, const []);
      expect(parts.fold<BigInt>(BigInt.zero, (s, p) => s + p), c, reason: '$c');
    }
  });

  test('the background merge leaves a ladder alone and still merges past it', () {
    // Ten coins halving from 256 SHE: a ladder. More than the old flat merge
    // line (kConsolidateAboveCount, 8), under the ladder's (its count + 2).
    final ladder = [for (var k = 0; k < 10; k++) she('256') >> k];
    final balance = ladder.fold<BigInt>(BigInt.zero, (s, c) => s + c);
    expect(ladder.length > kConsolidateAboveCount, isTrue);
    expect(ladder.length <= ladderMergeAbove(balance), isTrue);
    final b = _book(ladder);
    expect(b.ledger.debugMergePickOnce(b.id.address, paymentCode: b.id.paymentCode).commits, isEmpty,
        reason: 'a ladder is not merged');
    // Past the ladder's line the merge runs, down to that line.
    final many = [for (var i = 0; i < ladderMergeAbove(she('0.2')) + 3; i++) she('0.01')];
    final m = _book(many);
    final over = many.length - ladderMergeAbove(many.fold<BigInt>(BigInt.zero, (s, c) => s + c));
    final took = m.ledger.debugMergePickOnce(m.id.address, paymentCode: m.id.paymentCode).commits;
    expect(took, hasLength(over + 1), reason: 'k inputs make one coin: the count lands on the ladder\'s line');
  }, timeout: _timeout);

  // C-717 (owner, 7 Dec 2026, option A): coins too small to split are not
  // ladder coins when the wallet decides to start merging, and the merge
  // still gathers them.
  test('dust does not start the background merge, and a merge that runs takes the dust first', () {
    final dust = ladderCutMin() - BigInt.one;
    final ladder = [for (var k = 0; k < 10; k++) she('256') >> k];
    final balance = ladder.fold<BigInt>(BigInt.zero, (s, c) => s + c);
    final pad = ladderMergeAbove(balance) - ladder.length + 3;
    final b = _book([...ladder, for (var i = 0; i < pad; i++) dust]);
    expect(b.ledger.debugMergePickOnce(b.id.address, paymentCode: b.id.paymentCode).commits, isEmpty,
        reason: 'the ladder coins are under the line; $pad dust coins do not push them over it');
    // Past the line in ladder coins, the round takes the dust first.
    final many = [for (var i = 0; i < ladderMergeAbove(she('0.2')) + 3; i++) she('0.01')];
    final m = _book([...many, for (var i = 0; i < 4; i++) dust]);
    final took = m.ledger.debugMergePickOnce(m.id.address, paymentCode: m.id.paymentCode).commits;
    expect(took, isNotEmpty, reason: 'the ladder coins are over the line');
    final dustCommits = {
      for (final n in m.ledger.notes)
        if (noteNanosExact(n) == dust) m.ledger.debugCommitHexOf(n),
    };
    expect(dustCommits, hasLength(4));
    expect(took.toSet().containsAll(dustCommits), isTrue, reason: 'the merge gathers the dust');
  }, timeout: _timeout);

  test('dust does not stop a background cut', () {
    final dust = ladderCutMin() - BigInt.one;
    // A gap in the ladder (4 SHE over 1 SHE coins) whose cut keeps Spendable
    // at least half the balance (C-707), so the cut runs without dust.
    final coins = [she('4'), for (var i = 0; i < 7; i++) she('1')];
    final b = coins.fold<BigInt>(BigInt.zero, (s, c) => s + c);
    final plain = _book(coins);
    final base = plain.ledger.ladderCutPick(plain.id.address, paymentCode: plain.id.paymentCode);
    expect(base, isNotNull, reason: 'the premise: this wallet cuts with no dust');
    expect(_units(base!.first), she('4'));
    final book = _book([...coins, for (var i = 0; i < ladderCoinCount(b) + 2; i++) dust]);
    final pick = book.ledger.ladderCutPick(book.id.address, paymentCode: book.id.paymentCode);
    expect(pick, isNotNull, reason: 'dust coins do not stop the cut');
    expect(_units(pick!.first), she('4'), reason: 'the cut is the big coin');
  }, timeout: _timeout);

  test('a lone coin: the send cuts its change into two coins, no filler', () async {
    final b = _book([she('8')]);
    final to = _payee();
    final r = await _submit(b, to, she('1'));
    expect(r.remark, '', reason: 'no refusal');
    expect(r.posted, isTrue);
    final posted = b.pool.vouts.single;
    expect(posted, hasLength(kFlowSendOutputs));
    expect(posted.where((o) => (o as Map)['kind'] == 'dummy'), hasLength(1));
    final levy = BigInt.from(b.pool.fees.single!);
    final change = she('8') - she('1') - levy;
    final coins = _changeCoins(b, to);
    expect(coins, hasLength(2), reason: 'the change is two coins: the third hidden output is the second, not a filler');
    expect(coins.fold<BigInt>(BigInt.zero, (s, n) => s + _units(n)), change, reason: 'the two coins are the change');
    final parts = [for (final n in coins) _units(n)]..sort();
    expect(parts.last - parts.first <= BigInt.one, isTrue, reason: 'the change is halved');
    final dests = {for (final n in coins) (n['address'] ?? n['dest']) as String};
    expect(dests, hasLength(2), reason: 'two own one-time dests: no dest repeats inside the send');
    expect(dests.contains(to), isFalse);
    expect(b.ledger.unminedChangeNanos(b.id.address, paymentCode: b.id.paymentCode), change,
        reason: 'both coins are this wallet\'s change on their way');
  }, timeout: _timeout);

  test('a change that is not the ladder\'s next cut stays one coin, and a filler takes the third output', () async {
    // 4, 2, 0.25, 0.25 SHE; a 0.99 SHE pay spends two coins (wallet_pad: a
    // one-coin payment pads to two inputs when two are held), the 2 and a
    // 0.25 SHE coin, so the change is about 1.26 SHE. With 4, 1.26, 0.25 the
    // gap is the 4 SHE coin (4 > 2.5 x 1.26), not the change: no cut.
    final b = _book([she('4'), she('2'), she('0.25'), she('0.25')]);
    final to = _payee();
    final r = await _submit(b, to, she('0.99'));
    expect(r.posted, isTrue, reason: r.remark);
    final posted = b.pool.vouts.single;
    expect(posted, hasLength(kFlowSendOutputs));
    final levy = BigInt.from(b.pool.fees.single!);
    final coins = _changeCoins(b, to);
    expect(coins, hasLength(1));
    expect(_units(coins.single), she('2.25') - she('0.99') - levy);
  }, timeout: _timeout);

  // C-707 (owner, 7 Dec 2026): the wallet cuts coins in the background, two
  // inputs per cut (no 1-input splits): the gap coin A and a partner B make
  // A's two halves and B less the levy. Never when Spendable after the cut
  // would be under half the balance; only while the levy is at most 0.1% of
  // A (ladderCutMin); never while a send is being made.
  test('the background cut: the gap coin and a partner become three coins, Spendable stays at half or more', () async {
    // 4, 4, 4, 0.1 SHE: the third 4 is the gap (4 > 2.5 x 0.1). Partner: the
    // 0.1 SHE coin, the smallest that pays the levy. Spendable after: 8 SHE
    // of 12.1 SHE.
    final b = _book([she('4'), she('4'), she('4'), she('0.1')]);
    b.ledger.autoConsolidate = true;
    // Background work proves on the bounded thread count, as the background
    // merge does (LAG-6), so a cut never starves the UI.
    final threads = <int?>[];
    debugProveThreadsSeen = threads.add;
    addTearDown(() => debugProveThreadsSeen = null);
    final run = b.ledger.startBackgroundCoinWork(b.id.address, paymentCode: b.id.paymentCode);
    expect(run, isNotNull, reason: 'a cut starts');
    expect(await run, isTrue);
    expect(threads, [kBackgroundProveThreads], reason: 'one proof run, on the background thread count');
    final posted = b.pool.vouts.single;
    expect(posted, hasLength(kFlowSendOutputs));
    expect(posted.where((o) => (o as Map)['kind'] == 'dummy'), hasLength(1));
    final levy = BigInt.from(b.pool.fees.single!);
    expect(levy, BigInt.from(estimateSendLevyUnits(inputs: 2)));
    expect(levy * BigInt.from(kLadderCutLevyShare) <= she('4'), isTrue, reason: 'the levy is at most 0.1% of the coin cut');
    final made = [
      for (final n in b.ledger.notes)
        if (n['height'] == null && n['spent'] != true) n,
    ];
    expect([for (final n in made) _units(n)]..sort(), [she('0.1') - levy, she('2'), she('2')]);
    expect({for (final n in made) (n['address'] ?? n['dest']) as String}, hasLength(3), reason: 'three own one-time dests');
    expect(b.ledger.spendableOwnedNanos(b.id.address, paymentCode: b.id.paymentCode), she('8'));
    // The cut is a record of its own until mined: no second cut meanwhile.
    expect(b.ledger.startBackgroundCoinWork(b.id.address, paymentCode: b.id.paymentCode), isNull);
  }, timeout: _timeout);

  test('no background cut: under half Spendable, one coin, coins too small, a send in progress, or switched off', () async {
    Future<void> none(_Book b, String why) async {
      b.ledger.autoConsolidate = true;
      final run = b.ledger.startBackgroundCoinWork(b.id.address, paymentCode: b.id.paymentCode);
      if (run != null) await run;
      expect(b.pool.vouts, isEmpty, reason: why);
    }

    // Cutting 8 with 0.5 would leave nothing Spendable of 8.5 SHE.
    await none(_book([she('8'), she('0.5')]), 'Spendable after would be under half');
    // One coin: a cut needs a partner (no 1-input splits).
    await none(_book([she('8')]), 'one coin');
    // Every coin under ladderCutMin: the levy would be over 0.1% of it.
    final small = ladderCutMin() - BigInt.one;
    await none(_book([small, small >> 3, small >> 3]), 'coins too small');
    // A send is being made: the cut waits.
    final busy = _book([she('4'), she('4'), she('4'), she('0.1')]);
    expect(busy.ledger.beginSend(), isTrue);
    await none(busy, 'a send in progress');
    busy.ledger.endSend();
    // Background work switched off.
    final off = _book([she('4'), she('4'), she('4'), she('0.1')]);
    expect(off.ledger.startBackgroundCoinWork(off.id.address, paymentCode: off.id.paymentCode), isNull);
    expect(off.pool.vouts, isEmpty);
  }, timeout: _timeout);

  // The ladder counts own coins on their way as rungs (_ladderCoinRows), but
  // a cut spends only Spendable coins (the note law). Here the gap coin is an
  // own 10 SHE coin with no height yet, and only the note law stops it: had
  // it been cut with a 3.9 SHE partner, 29 of 52.9 SHE would stay Spendable,
  // which the half rule allows.
  test('a background cut never spends a coin that is not Spendable yet', () async {
    final b = _book([for (var i = 0; i < 11; i++) she('3.9')]);
    final onItsWay = {...sealedNoteOn(b.dest, b.seed, she('10').toInt()), 'verified': true}..remove('height');
    b.ledger.rememberNote(onItsWay);
    b.ledger.recheckRestFrameSpendableNanos(b.id.address, paymentCode: b.id.paymentCode);
    final row = b.ledger.notes.firstWhere((n) => noteNanosExact(n) == she('10'));
    expect(row['height'], isNull, reason: 'the 10 SHE coin is on its way');
    final units = [for (final n in b.ledger.notes) noteNanosExact(n)!];
    expect(units[ladderCutIndex(units)!], she('10'), reason: 'the 10 SHE coin is the ladder\'s gap');
    b.ledger.autoConsolidate = true;
    final run = b.ledger.startBackgroundCoinWork(b.id.address, paymentCode: b.id.paymentCode);
    if (run != null) await run;
    final after = b.ledger.notes.firstWhere((n) => noteNanosExact(n) == she('10') && n['height'] == null);
    expect(after['spent'], isNot(true), reason: 'a coin with no height is not cut');
    expect(after['reservedBy'], isNull);
    expect(b.pool.vouts, isEmpty, reason: 'no cut while the gap coin is not Spendable');
  }, timeout: _timeout);
}
