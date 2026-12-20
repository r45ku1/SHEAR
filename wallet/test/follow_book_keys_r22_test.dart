// Round 22 lanes VS, WH, FUX (VS22-1 / WH22-1 / FUX22-1): a follow with no
// session file hands its worker the book state named by one list,
// kFollowBookKeys, and that list carries the pending figure.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';

void main() {
  test('the no-session follow spec keeps the pending figure', () {
    final id = createIdentity();
    final gui = ShearLedger()..bindIdentity(id);
    final dest = gui.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    const units = 10000000000000001;
    gui.mergeChainTx(ShearTx(
      id: 'recv-big',
      from: 'someone',
      to: dest,
      units: BigInt.from(units),
      kind: 'receive',
      confirmed: false,
    ));
    final book = gui.exportCreditFollow(restFrame: id.address, paymentCode: id.paymentCode, full: true);
    // The spec's own keys, then the book state the no-session branch copies.
    final spec = Map<String, dynamic>.of(book)..removeWhere((k, _) => k.startsWith('pending'));
    for (final key in kFollowBookKeys) {
      spec[key] = book[key];
    }
    final worker = newFollowWorkerLedger(null)..bindIdentity(id);
    worker.installCreditFollow(spec);
    expect(gui.pendingNanos(dest), greaterThan(BigInt.zero));
    expect(worker.pendingNanos(dest), gui.pendingNanos(dest), reason: 'the copy list left out the pending figure');
  });

  test('the book key list is named once, in lib, and the branch copies it', () {
    final lib = File('lib/shear_ledger.dart').readAsStringSync();
    expect(lib.contains('for (final key in kFollowBookKeys) {\n        spec[key] = book[key];'), isTrue);
    final copies = <String>[];
    for (final dir in ['lib', 'test']) {
      for (final f in Directory(dir).listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
        final n = RegExp("'open" "Collated',").allMatches(f.readAsStringSync()).length;
        if (n > 0) copies.add('${f.path} x$n');
      }
    }
    expect(copies, hasLength(1), reason: 'a hand copy of the list: $copies');
  });
}
