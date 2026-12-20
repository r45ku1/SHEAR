// Lane round 5. Quotes plan nothing while the scan is short of the tip.
// A posted row takes the smallest unused proven height at its own output
// dest, not another transaction's note.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_reserve.dart';
import 'package:shear_wallet/shear_session.dart';

import 'support/sealed_book.dart';
import 'support/she.dart';
import 'support/spend_chain.dart';

void main() {
  test('a short scan does not quote a send', () async {
    debugBodyProofShipped = true;
    addTearDown(() => debugBodyProofShipped = false);
    final dir = Directory.systemTemp.createTempSync('r5-quote-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final session = ShearSession(store: File('${dir.path}/session.json'));
    await session.loadOrCreate();
    await session.setPassword('test-pass-1');
    final id = session.identity!;
    final ledger = ShearLedger(pool: ShearPoolClient(baseUrl: 'http://127.0.0.1:9'))
      ..bindIdentity(id);
    addTearDown(ledger.pool!.close);
    bindTestSpendChain(ledger);
    final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    ledger.rememberNote(sealedNoteOn(home, seedOf(id), 4 * kUnitsPerShe, height: 1));
    ledger.restoreSealedTip(20);
    ledger.settleTo(20);
    expect(ledger.bodyProofRequired, isTrue);
    expect(ledger.spendableFigureReady(id.address, paymentCode: id.paymentCode), isFalse);

    await expectLater(
      ledger.quoteConfirmRecipientShe(
        restFrame: id.address,
        paymentCode: id.paymentCode,
        nanos: she('1'),
      ),
      throwsA(
        isA<StateError>().having((e) => e.message, 'message', kErrHeaderSync),
      ),
    );
    await expectLater(
      ledger.quoteSendLevyUnits(
        restFrame: id.address,
        paymentCode: id.paymentCode,
        nanos: she('1'),
      ),
      throwsA(
        isA<StateError>().having((e) => e.message, 'message', kErrHeaderSync),
      ),
    );
  });

  test('W6: with no read this process, or after a failed read, the send gate is the figure gate', () async {
    final dir = Directory.systemTemp.createTempSync('w6-gate-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final session = ShearSession(store: File('${dir.path}/session.json'));
    await session.loadOrCreate();
    await session.setPassword('test-pass-1');
    final id = session.identity!;
    final ledger = ShearLedger(pool: ShearPoolClient(baseUrl: 'http://127.0.0.1:9'))
      ..bindIdentity(id);
    addTearDown(ledger.pool!.close);
    bindTestSpendChain(ledger);
    final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    // A restored session: a proven 4 SHE note, the cursor saved at the tip.
    ledger.rememberNote(sealedNoteOn(home, seedOf(id), 4 * kUnitsPerShe, height: 1)..['bodyProven'] = true);
    ledger.restoreSealedTip(20);
    ledger.settleTo(20);
    ledger.restoreBodyScan(required: true, scanTo: 20, leaves: const <String, List<String>>{});
    expect(ledger.bodyScanTo, ledger.bookTip);
    expect(ledger.spendableFigureReady(id.address, paymentCode: id.paymentCode), isFalse,
        reason: 'no read this process: the figure says syncing');
    Future<void> refused(String when) async {
      expect(ledger.plannerSelectableNanos(id.address, paymentCode: id.paymentCode), BigInt.zero, reason: when);
      await expectLater(
        ledger.sendSpendableSum(
          from: home,
          to: home,
          nanos: she('1'),
          restFrame: id.address,
          paymentCode: id.paymentCode,
          spendSeed: seedOf(id),
          allowPublicHttp: true,
        ),
        throwsA(isA<StateError>().having((e) => e.message, 'message', kErrHeaderSync)),
        reason: when,
      );
    }

    await refused('no read this process');
    ledger.noteSpendableReadFailed();
    await refused('after a failed read');
  });


  test('two locks in one body both take that height', () {
    final ledger = ShearLedger();
    const d1 = 'ssa1lockdest1';
    const d2 = 'ssa1lockdest2';
    ledger.restoreSessionNotes([
      _lockNote(d1, 8),
      _lockNote(d2, 8),
    ]);
    ledger.debugReplacePosted([
      _lockRow('lock-a', d1),
      _lockRow('lock-b', d2),
    ]);
    ledger.restoreSealedTip(16);
    ledger.settleTo(16);
    ledger.debugStampPostedHeights();
    expect(ledger.bookTip, 16);
    expect(ledger.debugPosted[0].height, 8);
    expect(ledger.debugPosted[1].height, 8);
    expect(
      reserveLockConfirmations(ledger, ledger.debugPosted[0]),
      greaterThanOrEqualTo(ShearLedger.spendableConfirmations),
    );
    expect(
      reserveLockConfirmations(ledger, ledger.debugPosted[1]),
      greaterThanOrEqualTo(ShearLedger.spendableConfirmations),
    );
  });

  test('two sends in one body both take that height', () {
    final ledger = ShearLedger();
    const c1 = 'ssa1changeone';
    const c2 = 'ssa1changetwo';
    ledger.restoreSessionNotes([
      _sendNote(c1, 12),
      _sendNote(c2, 12),
    ]);
    ledger.debugReplacePosted([
      _sendRow('send-a', change: c1),
      _sendRow('send-b', change: c2),
    ]);
    ledger.debugStampPostedHeights();
    expect(ledger.debugPosted[0].height, 12);
    expect(ledger.debugPosted[1].height, 12);
  });

  test('two locks keep posting order', () {
    final ledger = ShearLedger();
    const dest = 'ssa1sharedlock';
    ledger.restoreSessionNotes([
      _lockNote(dest, 4),
      _lockNote(dest, 9),
    ]);
    ledger.debugReplacePosted([
      _lockRow('lock-older', dest),
      _lockRow('lock-newer', dest),
    ]);
    ledger.debugStampPostedHeights();
    expect(ledger.debugPosted[0].height, 4);
    expect(ledger.debugPosted[1].height, 9);
  });

  test('an exact send does not take the funding note', () {
    final ledger = ShearLedger();
    const from = 'ssa1fundingsend';
    const to = 'ssa1recipient';
    ledger.restoreSessionNotes([_sendNote(from, 5)]);
    ledger.debugReplacePosted([
      ShearTx(
        id: 'send-exact',
        from: from,
        to: to,
        units: she('1'),
        kind: 'send',
        confirmed: false,
      ),
    ]);
    ledger.debugStampPostedHeights();
    expect(ledger.debugPosted.single.height, isNull);

    ledger.restoreSessionNotes([_sendNote(to, 12)]);
    ledger.debugStampPostedHeights();
    expect(ledger.debugPosted.single.height, 12);
  });

  test('a new lock does not take an older funding note', () {
    final ledger = ShearLedger();
    const from = 'ssa1oldlock';
    const vault = 'ssa1newvault';
    ledger.restoreSessionNotes([_lockNote(from, 4)]);
    ledger.debugReplacePosted([_lockRow('lock-new', vault, from: from)]);
    ledger.restoreSealedTip(20);
    ledger.settleTo(20);
    ledger.debugStampPostedHeights();
    expect(ledger.debugPosted.single.height, isNull);
    expect(reserveVoteConfirmationWait(ledger, vault), isNotNull);
  });
}

Map<String, dynamic> _lockNote(String dest, int height) => {
      'verified': true,
      'kind': 'lock',
      'address': dest,
      'dest': dest,
      'height': height,
      'bodyProven': true,
      'nanos': 1,
    };

Map<String, dynamic> _sendNote(String dest, int height) => {
      'verified': true,
      'kind': 'send',
      'address': dest,
      'dest': dest,
      'height': height,
      'bodyProven': true,
      'nanos': 1,
    };

ShearTx _lockRow(String id, String to, {String? from}) => ShearTx(
      id: id,
      from: from ?? to,
      to: to,
      units: she('1'),
      kind: 'lock',
      confirmed: false,
    );

ShearTx _sendRow(String id, {required String change}) => ShearTx(
      id: id,
      from: 'ssa1funding',
      to: 'ssa1recipient',
      units: she('1'),
      kind: 'send',
      change: change,
      confirmed: false,
    );
