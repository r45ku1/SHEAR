// Lane round 4. A posted row takes the body that holds it. A short scan
// does not plan a send. A vote-change row keeps the tx choice. The CLI
// prints the warning before a vortice register.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_body_scan.dart';
import 'package:shear_wallet/shear_cli.dart';
import 'package:shear_wallet/shear_eip712.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_request_guard.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_vortex.dart';

import 'support/sealed_book.dart';
import 'support/spend_chain.dart';
import 'support/she.dart';

void main() {
  test('a wire vote row keeps the tx choice', () {
    for (final choice in <int>[0, 1, -1]) {
      final rows = wireScanRows(
        [
          {
            'kind': 'leaf-vote',
            'choice': choice,
            'vout': [
              {'kind': 'send', 'voteChange': true},
            ],
          },
        ],
        height: 4,
        blockHash: Uint8List(32),
      );
      expect(rows, hasLength(1));
      expect(rows.single['scanTxKind'], 'leaf-vote');
      expect(rows.single['scanChoice'], choice);
      expect(rows.single.containsKey('choice'), isFalse);
    }
  });

  test('a posted send waits for its own change note', () {
    final ledger = ShearLedger();
    const from = 'ssa1fundingsend';
    const change = 'ssa1freshchange';
    ledger.restoreSessionNotes([
      {
        'verified': true,
        'kind': 'send',
        'address': from,
        'dest': from,
        'height': 5,
        'bodyProven': true,
        'nanos': 1,
      },
    ]);
    ledger.debugReplacePosted([
      ShearTx(
        id: 'send-1',
        from: from,
        to: 'ssa1recipient',
        units: she('1'),
        kind: 'send',
        change: change,
        confirmed: false,
      ),
    ]);
    ledger.debugStampPostedHeights();
    expect(ledger.debugPosted.single.height, isNull);

    ledger.restoreSessionNotes([
      {
        'verified': true,
        'kind': 'send',
        'address': from,
        'dest': from,
        'height': 5,
        'bodyProven': true,
        'nanos': 1,
      },
      {
        'verified': true,
        'kind': 'send',
        'address': change,
        'dest': change,
        'height': 12,
        'bodyProven': true,
        'nanos': 1,
      },
    ]);
    ledger.debugStampPostedHeights();
    expect(ledger.debugPosted.single.height, 12);
  });

  test('a second lock does not inherit the first lock height', () {
    final ledger = ShearLedger();
    const from = 'ssa1fundinglock';
    ledger.restoreSessionNotes([
      {
        'verified': true,
        'kind': 'lock',
        'address': 'ssa1vault',
        'dest': 'ssa1vault',
        'height': 4,
        'bodyProven': true,
        'nanos': 1,
      },
    ]);
    ledger.debugReplacePosted([
      ShearTx(
        id: 'lock-1',
        from: from,
        to: 'ssa1vault',
        units: she('1'),
        kind: 'lock',
        height: 4,
        confirmed: true,
      ),
      ShearTx(
        id: 'lock-2',
        from: from,
        to: 'ssa1vault',
        units: she('1'),
        kind: 'lock',
        confirmed: false,
      ),
    ]);
    ledger.debugStampPostedHeights();
    expect(ledger.debugPosted[1].height, isNull);

    ledger.restoreSessionNotes([
      {
        'verified': true,
        'kind': 'lock',
        'address': 'ssa1vault',
        'dest': 'ssa1vault',
        'height': 9,
        'bodyProven': true,
        'nanos': 1,
      },
    ]);
    ledger.debugStampPostedHeights();
    expect(ledger.debugPosted[1].height, 9);
    expect(ledger.debugPosted[0].height, 4);
  });

  test('a short body scan does not plan a send', () async {
    debugBodyProofShipped = true;
    addTearDown(() => debugBodyProofShipped = false);
    final dir = Directory.systemTemp.createTempSync('r4-short-scan-');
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
      ledger.sendSpendableSum(
        from: home,
        to: 'ssa1other',
        nanos: she('1'),
        local: false,
        restFrame: id.address,
        paymentCode: id.paymentCode,
        spendSeed: hexToBytes(id.seedHex),
      ),
      throwsA(
        isA<StateError>().having((e) => e.message, 'message', kErrHeaderSync),
      ),
    );
  });

  test('vortex register prints the warning before it fetches', () async {
    final dir = Directory.systemTemp.createTempSync('r4-vortex-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final store = File('${dir.path}/session.json');
    final pw = File('${dir.path}/pw.txt')..writeAsStringSync('test-pass-1');
    final created = StringBuffer();
    final createErr = StringBuffer();
    expect(
      await runShearCli(
        ['create', '--store', store.path, '--password-file', pw.path, '--json'],
        stdout: created,
        stderr: createErr,
      ),
      0,
      reason: createErr.toString(),
    );
    final key = mintVorticeDeployKey(
      programId: 'lane-round4',
      origin: 'http://192.0.2.1:9/bundle.js',
      source: 'return 1;',
    );
    expect(key, isNotNull);
    final err = StringBuffer();
    final code = await runShearCli(
      ['vortex', 'register', '--vort1', key!, '--store', store.path, '--password-file', pw.path],
      stdout: StringBuffer(),
      stderr: err,
    );
    expect(code, 2);
    expect(err.toString(), contains(kRemoteNodeWarning));
    expect(err.toString(), contains('--public-ok'));

    final warned = StringBuffer();
    final withFlag = await runShearCli(
      [
        'vortex',
        'register',
        '--vort1',
        key,
        '--public-ok',
        '--store',
        store.path,
        '--password-file',
        pw.path,
      ],
      stdout: StringBuffer(),
      stderr: warned,
    );
    expect(warned.toString(), contains('warning: $kRemoteNodeWarning'));
    expect(withFlag, isNot(2));
  });
}
