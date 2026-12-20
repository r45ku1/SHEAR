// X4 (WH round-4 P2-3): Shearview Advanced / raw names a Spendable figure
// only through the figure's gate: before a read in this process it says
// syncing, never a figure from the saved book or a painted 0. The GUI builds
// the transcript each time it is shown, so a later read shows the live
// figure, never a copy cached before it.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ctf_cli.dart';
import 'package:shear_wallet/shear_fs1.dart' show fs1ReadyHeight;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';

import 'support/scanned_book.dart';
import 'support/sealed_book.dart';
import 'support/she.dart';

void main() {
  test('X4: Advanced / raw names no Spendable figure before a read, and the live one after it', () {
    final id = createIdentity();
    final seed = seedOf(id);
    final ledger = ShearLedger()..bindIdentity(id);
    ledger.spendSeed = seed;
    final from = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    // A restored session: one proven 5 SHE note and its receive row, no read
    // in this process yet.
    ledger.rememberNote(sealedNoteOn(from, seed, 5 * kUnitsPerShe, height: 1)..['bodyProven'] = true);
    final deep = 1 + ShearLedger.spendableConfirmations;
    final ready = fs1ReadyHeight(1)! - 1;
    final at = deep > ready ? deep : ready;
    ledger.noteLiveHeight(at);
    ledger.settleTo(at);
    final row = ShearTx(id: 'in-x4', from: 'peer', to: from, units: she('5'), kind: 'receive', height: 1, confirmed: true);
    expect(ledger.spendableFigureReady(id.address, paymentCode: id.paymentCode), isFalse);
    final before = shearviewTranscript(ledger, id, row);
    expect(before, contains('spendable   syncing'), reason: before);
    expect(before, isNot(contains('spendable   5')), reason: before);
    expect(before, isNot(contains('spendable   0')), reason: before);
    ledger.scanToTip();
    final after = shearviewTranscript(ledger, id, row);
    expect(after, contains('spendable   5 SHE  (Continuum)'), reason: after);
  });

  test('X4: the GUI builds Advanced / raw from the row when it is shown, not from a copy made at the tap', () {
    final src = File('lib/main.dart').readAsStringSync();
    expect(src, isNot(contains('final Map<String, String> _cliById')), reason: 'no transcript text is cached');
    final at = src.indexOf('String get _cliText');
    expect(at, greaterThan(0));
    final body = src.substring(at, src.indexOf('\n  }\n', at));
    expect(body, contains('shearviewTranscript(ledger'), reason: 'built from the ledger as it is now');
  });
}
