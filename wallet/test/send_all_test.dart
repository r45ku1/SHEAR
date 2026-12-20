// Send all (owner card 26 Nov): a "Send all" choice on the send screen and a
// CLI flag set the amount to Spendable minus the exact fee, so the send never
// fails with fee_short. The figure comes from the real planner
// ([selectSpendNotesWire] through [ShearLedger.sendAllQuote]); the send of
// it must pass, pay + fee must be Spendable to the nano, and one nano more
// must be refused. Spendable is not changed by any of this.
//
// Real sealed notes (support/sealed_book.dart). The 16-note cases post real
// FS-1 sends; the 100/400/1000-note cases are the real send's dry run (the
// same plan, holds and per-batch pay, levy and change checks, no proof).
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_cli.dart';
import 'package:shear_wallet/shear_fs1.dart' show kFs1AnchorQuantum;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';

import 'support/sealed_book.dart';
import 'support/scanned_book.dart';

/// Accepts every Flow send and records its body. Nothing reaches the network.
class _SendPool extends SealedNotePool {
  final List<Map<String, dynamic>> sends = [];

  /// The pay each send asked the node to post, in nanos.
  final List<BigInt> paid = [];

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
    sends.add(body);
    paid.add(BigInt.parse(nanosWire));
    return {'ok': true, 'tx': {'id': 'tx-${sends.length}', 'from': from, 'to': to, 'nanos': nanosWire, 'kind': kind ?? 'send'}};
  }
}

typedef _Book = ({ShearLedger ledger, ShearIdentity id, Uint8List seed, _SendPool pool, String dest});

/// A book of real sealed notes, all spendable at the tip.
_Book _book(List<int> nanosEach) {
  final id = createIdentity();
  final seed = seedOf(id);
  final pool = _SendPool();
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
  ledger.scanToTip();
  ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
  return (ledger: ledger, id: id, seed: seed, pool: pool, dest: dest);
}

String _payee() {
  final payee = createIdentity();
  return (ShearLedger()..bindIdentity(payee)).allocateReceiveDest(payee.address, paymentCode: payee.paymentCode);
}

/// Notes of different sizes (about 1 SHE each), so batches are not uniform.
List<int> _mixed(int n) => [for (var i = 0; i < n; i++) kUnitsPerShe + (i * 7919) % 500000000];

BigInt _spendable(_Book b) => b.ledger.displayedSpendableNanos(b.id.address, paymentCode: b.id.paymentCode);
BigInt _planner(_Book b) => b.ledger.plannerSelectableNanos(b.id.address, paymentCode: b.id.paymentCode);

Future<ShearTx> _sendNanos(_Book b, BigInt nanos, {bool planOnly = false}) => b.ledger.sendSpendableSum(
      from: b.dest,
      to: _payee(),
      nanos: nanos,
      restFrame: b.id.address,
      paymentCode: b.id.paymentCode,
      spendSeed: b.seed,
      allowPublicHttp: true,
      planOnly: planOnly,
    );

/// The quote, checked against the figure on screen and what a send can use.
Future<({BigInt payNanos, BigInt feeNanos, BigInt restNanos, BigInt spendableNanos})> _quote(_Book b, String at) async {
  final shown = _spendable(b);
  expect(_planner(b), shown, reason: '$at: Spendable is what a send can use (unchanged)');
  final q = await b.ledger.sendAllQuote(b.id.address, paymentCode: b.id.paymentCode);
  expect(q, isNotNull, reason: '$at: a book with Spendable has a send-all figure');
  expect(q!.spendableNanos, shown, reason: '$at: the quote plans the Spendable figure');
  expect(q.payNanos + q.feeNanos + q.restNanos, shown, reason: '$at: pay + fee + rest is Spendable');
  return q;
}

/// What the posted sends paid, in nanos.
BigInt _paid(Iterable<BigInt> pays) => pays.fold(BigInt.zero, (s, p) => s + p);

/// What the book still holds unspent and unheld (Spendable or pending), in nanos.
BigInt _unspent(_Book b) {
  var s = BigInt.zero;
  for (final n in b.ledger.notes) {
    if (n['spent'] == true || n['reservedBy'] != null) continue;
    s += noteNanosExact(n) ?? BigInt.zero;
  }
  return s;
}

void main() {
  tearDown(resetMultiBatchGapProbe);

  test('send all at 16 notes with a padded send\'s change pending (R100): the real send passes, pay + fee is Spendable to the nano, nothing is left', () async {
    final b = _book(_mixed(16));
    // A small send first: one note pays it, wallet_pad (R100) adds a second,
    // and that send's change is pending (not mined, not Spendable).
    final small = BigInt.from(kUnitsPerShe ~/ 10);
    await _sendNanos(b, small);
    expect(b.pool.sends, hasLength(1));
    final padded = b.ledger.notes.where((n) => n['spent'] == true).length;
    expect(padded, 2, reason: 'wallet_pad spent a second note');
    final pendingChange = _unspent(b) - _spendable(b);
    expect(pendingChange, greaterThan(BigInt.zero), reason: 'the padded send\'s change is pending');

    final q = await _quote(b, '14 notes + pending change');
    expect(q.restNanos, BigInt.zero, reason: 'every Spendable note is sent');
    expect(q.payNanos + q.feeNanos, _spendable(b), reason: 'amount + fee is Spendable to the nano');
    final before = b.pool.sends.length;
    await _sendNanos(b, q.payNanos);
    expect(b.pool.sends.length - before, 2, reason: '14 notes: two batches');
    expect(_paid(b.pool.paid.skip(before)), q.payNanos, reason: 'the batches paid the whole figure');
    expect(_spendable(b), BigInt.zero, reason: 'Spendable is 0 after send all');
    expect(_planner(b), BigInt.zero);
    expect(_unspent(b), pendingChange, reason: 'no change: only the earlier pending change stays on the book');
    expect(b.ledger.notes.where((n) => n['reservedBy'] != null), isEmpty);
  }, timeout: const Timeout(Duration(minutes: 10)));

  test('send all at 16 notes with a stake held: the real send passes and leaves only the held part', () async {
    final b = _book([for (var i = 0; i < 16; i++) kUnitsPerShe]);
    final hold = BigInt.from(kUnitsPerShe * 5 ~/ 2);
    b.ledger.setReserveHeldUnits(b.dest, hold);
    b.ledger.recheckRestFrameSpendableNanos(b.id.address, paymentCode: b.id.paymentCode);
    final total = _unspent(b);
    expect(_spendable(b), total - hold, reason: 'the stake is not Spendable');
    final q = await _quote(b, 'stake held');
    expect(q.restNanos, BigInt.zero);
    expect(q.payNanos + q.feeNanos, _spendable(b), reason: 'amount + fee is Spendable to the nano');
    await _sendNanos(b, q.payNanos);
    expect(_paid(b.pool.paid), q.payNanos, reason: 'the batches paid the whole figure, none of it cut for the levy');
    expect(_spendable(b), BigInt.zero, reason: 'Spendable is 0 after send all');
    expect(_unspent(b), hold, reason: 'the held part comes back as change; nothing else is left');
  }, timeout: const Timeout(Duration(minutes: 10)));

  for (final count in [100, 400, 1000]) {
    test('send all at $count notes: the send\'s dry run passes with pay + fee = Spendable, one nano more is refused', () async {
      final b = _book(_mixed(count));
      final q = await _quote(b, '$count notes');
      expect(q.restNanos, BigInt.zero, reason: 'every Spendable note is sent');
      expect(q.payNanos + q.feeNanos, _spendable(b), reason: 'amount + fee is Spendable to the nano');
      // One levy per batch of the real plan, each priced by its own inputs
      // (C-708: a 3+1 send's levy grows with its input count): full batches
      // of kMaxInputsPerSend, then one batch of the rest.
      final full = count ~/ kMaxInputsPerSend;
      final rest = count % kMaxInputsPerSend;
      expect(
          q.feeNanos,
          BigInt.from(full * estimateSendLevyUnits(inputs: kMaxInputsPerSend) +
              (rest == 0 ? 0 : estimateSendLevyUnits(inputs: rest))),
          reason: 'one levy per batch of the real plan');
      final tx = await _sendNanos(b, q.payNanos, planOnly: true);
      expect(tx.units, q.payNanos, reason: 'the dry run pays the whole figure');
      await expectLater(_sendNanos(b, q.payNanos + BigInt.one, planOnly: true), throwsA(anything),
          reason: 'the figure is the maximum: one nano more does not pass');
      expect(_spendable(b), q.spendableNanos, reason: 'a quote and a dry run change nothing');
    }, timeout: const Timeout(Duration(minutes: 20)));
  }

  test('send all at 100 notes with merges pending: the held merge inputs stay out; the dry run passes to the nano', () async {
    final b = _book(_mixed(100));
    for (var i = 0; i < 12; i++) {
      b.ledger.notes[i * 7]['reservedBy'] = 'merge-pending';
    }
    b.ledger.recheckRestFrameSpendableNanos(b.id.address, paymentCode: b.id.paymentCode);
    final q = await _quote(b, 'merges pending');
    expect(q.restNanos, BigInt.zero);
    expect(q.payNanos + q.feeNanos, _spendable(b));
    final tx = await _sendNanos(b, q.payNanos, planOnly: true);
    expect(tx.units, q.payNanos);
    await expectLater(_sendNanos(b, q.payNanos + BigInt.one, planOnly: true), throwsA(anything));
    expect(b.ledger.notes.where((n) => n['reservedBy'] == 'merge-pending'), hasLength(12),
        reason: 'the merge still holds its inputs');
  }, timeout: const Timeout(Duration(minutes: 20)));

  test('a send of exactly Spendable is still refused with the levy line (the figure is gross; send all takes the fee off)', () async {
    final b = _book(_mixed(16));
    final q = await _quote(b, 'exactly Spendable');
    // C-706a: what the send needs, the levy, and the most it can send.
    await expectLater(
      _sendNanos(b, _spendable(b), planOnly: true),
      throwsA(isA<StateError>().having((e) => e.message, 'message',
          'Not enough Spendable to pay the levy. This send needs ${sheText(_spendable(b) + q.feeNanos)} SHE '
          '(levy ${sheText(q.feeNanos)} SHE). The most you can send is ${sheText(q.payNanos)} SHE.')),
    );
  }, timeout: const Timeout(Duration(minutes: 10)));

  test('CLI --all: the same figure as the send screen, and the same line', () async {
    final b = _book(_mixed(24));
    final q = await _quote(b, 'cli');
    final cli = await cliSendAllNanos(b.ledger, b.id);
    expect(cli, q.payNanos, reason: 'shear send --all sends the send screen\'s figure');
    expect(sendAllLine(cli), 'Send all  (${formatSheFromNanos(q.payNanos.toInt())} SHE after the fee)');
    final tx = await _sendNanos(b, cli, planOnly: true);
    expect(tx.units, cli);
  }, timeout: const Timeout(Duration(minutes: 10)));

  test('CLI --all: --amount with --all is refused; --all needs no --amount', () async {
    final both = StringBuffer();
    expect(
      await runShearCli(['send', '--to', 'not-an-address', '--all', '--amount', '1', '--dry-run'],
          stdout: StringBuffer(), stderr: both),
      2,
    );
    expect(both.toString(), contains('send takes --amount or --all, not both'));
    final dir = Directory.systemTemp.createTempSync('shear-send-all-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final only = StringBuffer();
    final code = await runShearCli(
      ['send', '--to', 'not-an-address', '--all', '--dry-run', '--store', '${dir.path}/missing.json'],
      stdout: StringBuffer(),
      stderr: only,
    );
    expect(code, isNonZero);
    expect(only.toString(), isNot(contains('send needs --amount')));
    final help = StringBuffer();
    expect(await runShearCli(['send', '--help'], stdout: help, stderr: StringBuffer()), 0);
    expect(help.toString(), contains('  --all                  in place of --amount: send all of Spendable after the fee\n'));
  });

  test('CLI --all: the send reads the chain, then plans the figure, prints the line and sends that figure', () {
    final cli = File('lib/shear_cli.dart').readAsStringSync();
    final send = cli.substring(cli.indexOf('Future<int> _send('), cli.indexOf('Future<int> _history('));
    final read = send.indexOf('syncCreditsNanos(');
    final quote = send.indexOf('nanos = await cliSendAllNanos(ledger, id, memo: flags[\'memo\']);');
    final line = send.indexOf('writeln(sendAllLine(nanos));');
    final post = send.indexOf('sendSpendableSum(');
    expect(read, greaterThan(0));
    expect(quote, greaterThan(read), reason: 'the figure is planned on the book the CLI just read');
    expect(line, greaterThan(quote));
    expect(post, greaterThan(line));
    expect(send.substring(post), contains('nanos: nanos,'), reason: 'the send sends that exact figure');
  });
}
