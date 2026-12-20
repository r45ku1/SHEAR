// Money-flow matrix (owner card 5 Dec 2026): a send of more than Spendable
// says, in one line shared by the GUI, the e2e driver and the CLI:
//   'Not enough Spendable. You can send up to <send-all> SHE (fee <fee> SHE).'
// where send-all and fee are the Send-all quote (the figure the Send-all
// button fills, and its levy), exact integer units (C-590). An amount within
// Spendable but above send-all names what it needs (C-706a: amount plus
// levy, the levy, and the most it can send). A send that needs this
// wallet's own change, not mined yet, says kErrChangePending (a wait), never
// a shortfall and never the generic line.
//
// Each case goes through the real entry point: submitContinuumSend (what the
// Send button and wallet/bin/e2e_wallet.dart call), runShearCli `send` (the
// CLI binary's whole path, against a loopback node that serves a sealed
// chain), and flowSendAdvisoryOf (the line the Send screen paints for a
// thrown refusal). The expected copy is spelled out here, not built by the
// product function, so the red is real on the code before the fix.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_cli.dart';
import 'package:shear_wallet/shear_fs1.dart' show fs1ReadyHeight, kFs1AnchorQuantum;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_native_prove.dart' show nativeSealNote;
import 'package:shear_wallet/shear_note.dart';
import 'package:shear_wallet/shear_ristretto.dart';
import 'package:shear_wallet/shear_session.dart';

import 'support/sealed_book.dart';
import 'support/scanned_book.dart';

/// The owner's copy, spelled out (not the product's own builder).
String _copy(BigInt pay, BigInt fee) =>
    'Not enough Spendable. You can send up to ${sheText(pay)} SHE (fee ${sheText(fee)} SHE).';

/// C-706a's levy line, spelled out: what the send needs, the levy, the most.
String _levyCopy(BigInt amount, BigInt levy, BigInt most) =>
    'Not enough Spendable to pay the levy. This send needs ${sheText(amount + levy)} SHE '
    '(levy ${sheText(levy)} SHE). The most you can send is ${sheText(most)} SHE.';

/// Serves the sealed notes; nothing reaches a network.
class _Pool extends SealedNotePool {
  @override
  Future<Map<String, dynamic>> fluxset({String? since}) async => servedFluxset();
}

typedef _Book = ({ShearLedger ledger, ShearIdentity id, Uint8List seed, _Pool pool, String dest});

_Book _book(List<int> nanosEach) {
  final id = createIdentity();
  final seed = seedOf(id);
  final pool = _Pool();
  final ledger = ShearLedger(pool: pool)..bindIdentity(id);
  pool.follow = ledger;
  ledger.spendSeed = seed;
  ledger.autoConsolidate = false;
  final dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
  final count = nanosEach.length;
  final top = (count ~/ kFs1AnchorQuantum) * kFs1AnchorQuantum;
  for (var i = 0; i < count; i++) {
    final at = 1 + i <= top ? 1 + i : (top < 1 ? 1 : top);
    final note = sealedNoteOn(dest, seed, nanosEach[i], height: at);
    ledger.rememberNote(note);
    pool.addLive(note, at);
  }
  final tip = (count < kFs1AnchorQuantum ? kFs1AnchorQuantum : count) + ShearLedger.spendableConfirmations;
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

Future<ContinuumSendResult> _submit(_Book b, BigInt nanos) {
  final to = _payee();
  return submitContinuumSend(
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
}

Map<String, dynamic> _coinbase(String dest, int nanos, Uint8List seed) {
  var pot = nativeSealNote(nanos, dest20: hash20FromAddress(dest)!, kind: 'pot');
  pot = attachAdmitPub(pot, admitBase: pointFrom(admitBaseBytes(seed)));
  final row = compactSealedVout(pot)..remove('address');
  return {'coinbase': true, 'vout': [row]};
}

void main() {
  test('GUI and driver (submitContinuumSend): one unit above Spendable names the Send-all figure and its fee',
      () async {
    final b = _book([for (var i = 0; i < 8; i++) kUnitsPerShe + i * 1234567]);
    final spendable = b.ledger.displayedSpendableNanos(b.id.address, paymentCode: b.id.paymentCode);
    expect(b.ledger.plannerSelectableNanos(b.id.address, paymentCode: b.id.paymentCode), spendable,
        reason: 'Spendable is what a send can use');
    final q = (await b.ledger.sendAllQuote(b.id.address, paymentCode: b.id.paymentCode))!;
    expect(q.payNanos + q.feeNanos + q.restNanos, spendable);
    final over = await _submit(b, spendable + BigInt.one);
    expect(over.posted, isFalse);
    expect(over.tx, isNull);
    expect(over.remark, _copy(q.payNanos, q.feeNanos), reason: 'the over-Spendable line, exact units');
    expect(b.ledger.transactions.where((t) => t.kind == 'send'), isEmpty, reason: 'nothing was posted');
    expect(b.ledger.displayedSpendableNanos(b.id.address, paymentCode: b.id.paymentCode), spendable,
        reason: 'a refusal changes no figure');
  }, timeout: const Timeout(Duration(minutes: 10)));

  // Round 46 (FUX P3-1): with nothing sendable (Spendable at or under one
  // levy) the Send-all quote is null, and the line said "fee 0 SHE": a fee
  // no send pays. It names the least a send pays, one input's levy, as the
  // levy line (C-706a) already does.
  test('GUI and driver: with nothing sendable, the over-Spendable line names the one-input levy, never fee 0',
      () async {
    final levy = estimateSendLevyUnits(inputs: 1);
    final b = _book([levy]);
    final spendable = b.ledger.displayedSpendableNanos(b.id.address, paymentCode: b.id.paymentCode);
    expect(spendable, BigInt.from(levy), reason: 'setup: Spendable is exactly one levy');
    expect(await b.ledger.sendAllQuote(b.id.address, paymentCode: b.id.paymentCode), isNull,
        reason: 'setup: nothing is sendable');
    final over = await _submit(b, spendable + BigInt.one);
    expect(over.posted, isFalse);
    expect(over.remark, _copy(BigInt.zero, BigInt.from(levy)), reason: 'up to 0 SHE, and the levy a send would pay');
  }, timeout: const Timeout(Duration(minutes: 10)));

  test('GUI and driver: within Spendable but above send-all names what the levy needs (C-706a)', () async {
    final b = _book([for (var i = 0; i < 8; i++) kUnitsPerShe + i * 7654321]);
    final q = (await b.ledger.sendAllQuote(b.id.address, paymentCode: b.id.paymentCode))!;
    final spendable = b.ledger.displayedSpendableNanos(b.id.address, paymentCode: b.id.paymentCode);
    expect(q.payNanos + BigInt.one <= spendable, isTrue);
    final over = q.payNanos + BigInt.one;
    final short = await _submit(b, over);
    expect(short.posted, isFalse);
    expect(short.remark, _levyCopy(over, q.feeNanos, q.payNanos));
    final exact = await _submit(b, spendable);
    expect(exact.posted, isFalse);
    expect(exact.remark, _levyCopy(spendable, q.feeNanos, q.payNanos),
        reason: 'Spendable itself is within Spendable: the levy line');
  }, timeout: const Timeout(Duration(minutes: 10)));

  test('a send from a wallet that has not read its chain yet says it waits for header sync (no figure, never insufficient)',
      () async {
    // Money-flow round 2: the real header-sync wait (no verified header yet), not the node's
    // checkpoint wait, which the checkpoint tree maps on its own.
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final b = (ledger: ledger, id: id, seed: seedOf(id), pool: _Pool(), dest: '');
    expect(ledger.bookTip, lessThan(1), reason: 'no header read yet');
    final early = await _submit(b, BigInt.from(kUnitsPerShe));
    expect(early.posted, isFalse);
    expect(early.remark, 'waiting for header sync', reason: 'the waiting copy, spelled out');
    expect(flowSendAdvisoryOf(StateError('waiting for header sync')), 'waiting for header sync');
  });

  test('the Send screen line for a thrown change wait is the wait, not the generic line', () {
    expect(flowSendAdvisoryOf(StateError(kErrChangePending)), kErrChangePending);
    expect(flowSendAdvisoryOf(StateError(_copy(BigInt.from(5), BigInt.from(100)))), _copy(BigInt.from(5), BigInt.from(100)));
  });

  test('CLI (runShearCli send): one unit above Spendable prints the same line and exits 2', () async {
    HttpOverrides.global = null;
    final dir = Directory.systemTemp.createTempSync('shear-money-over-');
    final id = createIdentity();
    final book = ShearLedger()..bindIdentity(id);
    final dest = book.syncDests(id.address, paymentCode: id.paymentCode).first;
    final seed = book.spendSeed!;
    final minedAt = kTestBookPinHeight + 1;
    final deep = minedAt + ShearLedger.spendableConfirmations;
    final ready = fs1ReadyHeight(minedAt)! - 1;
    final chain = BodyChain.fromGenesis(pinHeight: kTestBookPinHeight, tip: deep > ready ? deep : ready);
    chain.addRow(minedAt, _coinbase(dest, 4 * kUnitsPerShe, seed));
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      try {
        await req.drain<void>();
        if (await answerChainRead(chain, req)) return;
        req.response.headers.contentType = ContentType.json;
        if (req.uri.path.endsWith('/history')) {
          req.response.write(jsonEncode({'ok': true, 'txs': const []}));
        } else {
          req.response.statusCode = 404;
          req.response.write('{"ok":false}');
        }
        await req.response.close();
      } catch (_) {
        try {
          req.response.statusCode = 500;
          await req.response.close();
        } catch (_) {}
      }
    });
    final base = 'http://127.0.0.1:${server.port}';
    debugCliCheckpoint = chain.pin;
    ShearLedger? probe;
    try {
      // The figures the CLI must name: the same chain, read by a ledger.
      final pool = ShearPoolClient(baseUrl: base)..useOwnNode(base);
      probe = ShearLedger(pool: pool)..bindIdentity(id);
      probe.autoConsolidate = false;
      probe.installCheckpoint(chain.pin);
      chain.bindClock(probe);
      await probe.syncCreditsNanos(id.address, paymentCode: id.paymentCode);
      final spendable = probe.plannerSelectableNanos(id.address, paymentCode: id.paymentCode);
      expect(spendable, BigInt.from(4 * kUnitsPerShe), reason: 'the mined coin is Spendable: ${probe.bodyScanError}');
      final q = (await probe.sendAllQuote(id.address, paymentCode: id.paymentCode))!;

      final session = ShearSession(store: File('${dir.path}/session.json'));
      await session.loadOrCreate();
      session.identity = id;
      await session.setPassword('money-over-pass');
      await session.persistDurable();
      final pw = File('${dir.path}/pw')..writeAsStringSync('money-over-pass');
      final out = StringBuffer();
      final err = StringBuffer();
      final code = await runShearCli(
        [
          'send', '--to', _payee(), '--amount', sheText(spendable + BigInt.one), '--dry-run',
          '--store', session.store.path, '--password-file', pw.path, '--rpc', base,
        ],
        stdout: out,
        stderr: err,
        env: const {},
      );
      expect(err.toString().trim().split('\n').last, _copy(q.payNanos, q.feeNanos), reason: 'out=$out err=$err');
      expect(code, 2, reason: 'a refusal, as fee_short');
      expect(out.toString(), isNot(contains('sent')));
    } finally {
      debugCliCheckpoint = null;
      probe?.pool?.close();
      await server.close(force: true);
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    }
  }, timeout: const Timeout(Duration(minutes: 20)));
}
