// Lane round 9. Unlock and a later merge must keep the leaf and the tags
// that were already on the posted row.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';
import 'support/she.dart';

void main() {
  test('unlock keeps the leaf on the restored lock', () async {
    final dir = Directory.systemTemp.createTempSync('r9-lock-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final session = ShearSession(store: File('${dir.path}/session.json'));
    await session.loadOrCreate();
    await session.setPassword('test-pass-1');
    final id = session.identity!;
    final ledger = ShearLedger()..bindIdentity(id);
    final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    final leafOther = '22' * 64;
    final leafOwn = '11' * 64;
    final posted = ShearTx(
      id: 'lock-own',
      from: home,
      to: 'ssa1vaultown',
      units: she('1'),
      kind: 'lock',
      confirmed: false,
      vaultLeaf: leafOwn,
    );
    await applyUserArchiveOffUi(ledger, <String, dynamic>{
      'txs': <Object?>[posted.toJson()],
      'dests': <String>[home],
    });
    expect(ledger.debugPosted.single.vaultLeaf, leafOwn);
    ledger.restoreSessionNotes(<Map<String, dynamic>>[
      <String, dynamic>{
        'verified': true,
        'kind': 'lock',
        'address': home,
        'dest': home,
        'height': 8,
        'bodyProven': true,
        'nanos': 1,
        'note': leafOther,
      },
      <String, dynamic>{
        'verified': true,
        'kind': 'lock',
        'address': home,
        'dest': home,
        'height': 30,
        'bodyProven': true,
        'nanos': 1,
        'note': leafOwn,
      },
    ]);
    ledger.restoreSealedTip(40);
    ledger.settleTo(40);
    ledger.debugStampPostedHeights();
    expect(ledger.debugPosted.single.height, 30);
    expect(ledger.debugPosted.single.vaultLeaf, leafOwn);
  });

  test('opening a memo keeps the spend tags', () {
    final ledger = ShearLedger();
    const from = 'ssa1memofrom';
    final tag = 'c3' * 32;
    ledger.restoreSessionNotes(<Map<String, dynamic>>[
      <String, dynamic>{
        'verified': true,
        'kind': 'send',
        'address': from,
        'dest': from,
        'height': 4,
        'bodyProven': true,
        'nanos': 1,
        'spendTag': tag,
      },
    ]);
    ledger.debugNoteScanSpend(tag, 30);
    ledger.debugReplacePosted(<ShearTx>[
      ShearTx(
        id: 'send-memo',
        from: from,
        to: 'ssa1memoto',
        units: she('1'),
        kind: 'send',
        confirmed: false,
        spendTags: <String>[tag],
      ),
    ]);
    ledger.applyMemoPlain('send-memo', 'hello');
    expect(ledger.debugPosted.single.spendTags, <String>[tag]);
    ledger.debugStampPostedHeights();
    expect(ledger.debugPosted.single.height, 30);
    expect(ledger.debugPosted.single.memoPlain, 'hello');
  });
}
