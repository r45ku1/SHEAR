// Lane round 3. The warning flag has to reach the read sync. Old public
// consent is not that flag. A restored vote-change note keeps its choice.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_read_sync.dart';
import 'package:shear_wallet/shear_reserve.dart';

void main() {
  test('the warning flag is copied onto the read sync', () {
    final http = HttpClient();
    final sync = ShearReadSync(
      seeds: const ['http://127.0.0.1:9'],
      http: http,
      jitter: Duration.zero,
    );
    final client = ShearPoolClient(http: http, sync: sync);
    addTearDown(() {
      client.close();
      http.close(force: true);
    });
    client.remoteWarningSeen = true;
    expect(sync.remoteWarningSeen, isTrue);
  });

  test('a vote-change note keeps a numeric hold choice', () {
    final ledger = ShearLedger();
    final reserve = ShearReserve();
    const dest = 'ssa1restoredvote';
    ledger.restoreSessionNotes([
      {
        'verified': true,
        'kind': 'send',
        'choice': 0,
        'address': dest,
        'nanos': 1,
      },
    ]);
    ownPortalFigures(reserve, ledger, dest);
    expect(reserve.portal(dest).vote, kVoteHold);
  });

  test('old public consent is not copied into the warning flag', () {
    final mainSrc = File('lib/main.dart').readAsStringSync();
    expect(
      mainSrc.contains('remoteWarningSeen = session.publicNodeConsent'),
      isFalse,
    );
    final vortex = File('lib/shear_vortex.dart').readAsStringSync();
    expect(vortex.contains('remoteWarningSeen: publicConsent'), isFalse);
  });
}
