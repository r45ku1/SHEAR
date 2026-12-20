// Lane round 6 and 7. A scanned lock leaf lives at the wallet home.
// The posted lock names that leaf. An exact send names the tags it spent
// and takes that body's height, not another note's.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_reserve.dart';
import 'package:shear_wallet/shear_session.dart';

import 'support/she.dart';

void main() {
  test('a scanned lock leaf stamps the posted lock', () async {
    final dir = Directory.systemTemp.createTempSync('r6-lock-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final session = ShearSession(store: File('${dir.path}/session.json'));
    await session.loadOrCreate();
    await session.setPassword('test-pass-1');
    final id = session.identity!;
    final ledger = ShearLedger()..bindIdentity(id);
    final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    const vault = 'ssa1vaultround6';
    ledger.restoreSessionNotes([
      {
        'verified': true,
        'kind': 'lock',
        'address': home,
        'dest': home,
        'height': 8,
        'bodyProven': true,
        'nanos': 1,
      },
    ]);
    ledger.debugReplacePosted([
      ShearTx(
        id: 'lock-leaf',
        from: home,
        to: vault,
        units: she('1'),
        kind: 'lock',
        confirmed: false,
      ),
    ]);
    ledger.restoreSealedTip(16);
    ledger.settleTo(16);
    ledger.debugStampPostedHeights();
    expect(ledger.debugPosted.single.height, 8);
    expect(reserveVoteConfirmationWait(ledger, vault), isNull);
  });

  test('an exact send takes the body that spent its note', () {
    final ledger = ShearLedger();
    const from = 'ssa1exactfrom';
    final tag = 'ab' * 32;
    ledger.restoreSessionNotes([
      {
        'verified': true,
        'kind': 'send',
        'address': from,
        'dest': from,
        'height': 5,
        'bodyProven': true,
        'nanos': 1,
        'spendTag': tag,
      },
    ]);
    ledger.debugNoteScanSpend(tag, 12);
    ledger.debugBindPostedSpend('send-exact', [tag]);
    ledger.debugReplacePosted([
      ShearTx(
        id: 'send-exact',
        from: from,
        to: 'ssa1exactto',
        units: she('1'),
        kind: 'send',
        confirmed: false,
      ),
    ]);
    ledger.debugStampPostedHeights();
    expect(ledger.debugPosted.single.height, 12);
  });

  test('two home leaves stamp the lock that owns each leaf', () async {
    final dir = Directory.systemTemp.createTempSync('r7-lock-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final session = ShearSession(store: File('${dir.path}/session.json'));
    await session.loadOrCreate();
    await session.setPassword('test-pass-1');
    final id = session.identity!;
    final ledger = ShearLedger()..bindIdentity(id);
    final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    final leaf30 = '11' * 64;
    final leaf8 = '22' * 64;
    const vault30 = 'ssa1vaultthirty';
    const vault8 = 'ssa1vaulteight';
    ledger.restoreSessionNotes([
      {
        'verified': true,
        'kind': 'lock',
        'address': home,
        'dest': home,
        'height': 30,
        'bodyProven': true,
        'nanos': 1,
        'note': leaf30,
        'vaultLockNote': leaf30,
      },
      {
        'verified': true,
        'kind': 'lock',
        'address': home,
        'dest': home,
        'height': 8,
        'bodyProven': true,
        'nanos': 1,
        'note': leaf8,
        'vaultLockNote': leaf8,
      },
    ]);
    ledger.debugBindPostedLeaf('lock-30', leaf30);
    ledger.debugBindPostedLeaf('lock-8', leaf8);
    ledger.debugReplacePosted([
      ShearTx(
        id: 'lock-30',
        from: home,
        to: vault30,
        units: she('1'),
        kind: 'lock',
        confirmed: false,
      ),
      ShearTx(
        id: 'lock-8',
        from: home,
        to: vault8,
        units: she('1'),
        kind: 'lock',
        confirmed: false,
      ),
    ]);
    ledger.restoreSealedTip(16);
    ledger.settleTo(16);
    ledger.debugStampPostedHeights();
    final rows = ledger.debugPosted;
    expect(rows[0].height, 30);
    expect(rows[1].height, 8);
    expect(reserveLockConfirmations(ledger, rows[0]), 0);
    expect(reserveVoteConfirmationWait(ledger, vault30), isNotNull);
  });

  test('an exact send does not take a change spend', () {
    final ledger = ShearLedger();
    const from = 'ssa1changespend';
    final early = 'aa' * 32;
    final mine = 'bb' * 32;
    ledger.restoreSessionNotes([
      {
        'verified': true,
        'kind': 'send',
        'address': from,
        'dest': from,
        'height': 3,
        'bodyProven': true,
        'nanos': 1,
        'spendTag': early,
      },
      {
        'verified': true,
        'kind': 'send',
        'address': from,
        'dest': from,
        'height': 4,
        'bodyProven': true,
        'nanos': 1,
        'spendTag': mine,
      },
    ]);
    ledger.debugNoteScanSpend(early, 10);
    ledger.debugNoteScanSpend(mine, 38);
    ledger.debugBindPostedSpend('send-exact', [mine]);
    ledger.debugReplacePosted([
      ShearTx(
        id: 'send-change',
        from: from,
        to: 'ssa1pay',
        change: 'ssa1change',
        units: she('1'),
        kind: 'send',
        height: 10,
        confirmed: true,
      ),
      ShearTx(
        id: 'send-exact',
        from: from,
        to: 'ssa1exactto',
        units: she('1'),
        kind: 'send',
        confirmed: false,
      ),
    ]);
    ledger.restoreSealedTip(40);
    ledger.settleTo(40);
    ledger.debugStampPostedHeights();
    final exact = ledger.debugPosted[1];
    expect(exact.height, 38);
    expect(exact.confirmed, isFalse);
  });

  test('two exact sends take their own spend heights', () {
    final ledger = ShearLedger();
    const from = 'ssa1twoexact';
    final later = 'cc' * 32;
    final earlier = 'dd' * 32;
    ledger.restoreSessionNotes([
      {
        'verified': true,
        'kind': 'send',
        'address': from,
        'dest': from,
        'height': 2,
        'bodyProven': true,
        'nanos': 1,
        'spendTag': later,
      },
      {
        'verified': true,
        'kind': 'send',
        'address': from,
        'dest': from,
        'height': 1,
        'bodyProven': true,
        'nanos': 1,
        'spendTag': earlier,
      },
    ]);
    ledger.debugNoteScanSpend(later, 30);
    ledger.debugNoteScanSpend(earlier, 12);
    ledger.debugBindPostedSpend('send-30', [later]);
    ledger.debugBindPostedSpend('send-12', [earlier]);
    ledger.debugReplacePosted([
      ShearTx(
        id: 'send-30',
        from: from,
        to: 'ssa1first',
        units: she('1'),
        kind: 'send',
        confirmed: false,
      ),
      ShearTx(
        id: 'send-12',
        from: from,
        to: 'ssa1second',
        units: she('1'),
        kind: 'send',
        confirmed: false,
      ),
    ]);
    ledger.debugStampPostedHeights();
    expect(ledger.debugPosted[0].height, 30);
    expect(ledger.debugPosted[1].height, 12);
  });

  test('two inputs at one height do not pull the next send forward', () {
    final ledger = ShearLedger();
    const from = 'ssa1twoin';
    final a = 'ee' * 32;
    final b = 'ff' * 32;
    final c = 'a1' * 32;
    ledger.restoreSessionNotes([
      {
        'verified': true,
        'kind': 'send',
        'address': from,
        'dest': from,
        'height': 2,
        'bodyProven': true,
        'nanos': 1,
        'spendTag': a,
      },
      {
        'verified': true,
        'kind': 'send',
        'address': from,
        'dest': from,
        'height': 2,
        'bodyProven': true,
        'nanos': 1,
        'spendTag': b,
      },
      {
        'verified': true,
        'kind': 'send',
        'address': from,
        'dest': from,
        'height': 3,
        'bodyProven': true,
        'nanos': 1,
        'spendTag': c,
      },
    ]);
    ledger.debugNoteScanSpend(a, 12);
    ledger.debugNoteScanSpend(b, 12);
    ledger.debugNoteScanSpend(c, 38);
    ledger.debugBindPostedSpend('send-two', [a, b]);
    ledger.debugBindPostedSpend('send-next', [c]);
    ledger.debugReplacePosted([
      ShearTx(
        id: 'send-two',
        from: from,
        to: 'ssa1two',
        units: she('1'),
        kind: 'send',
        confirmed: false,
      ),
      ShearTx(
        id: 'send-next',
        from: from,
        to: 'ssa1next',
        units: she('1'),
        kind: 'send',
        confirmed: false,
      ),
    ]);
    ledger.debugStampPostedHeights();
    expect(ledger.debugPosted[0].height, 12);
    expect(ledger.debugPosted[1].height, 38);
  });

  test('an unnamed exact send stays without a height', () {
    final ledger = ShearLedger();
    const from = 'ssa1unnamed';
    final tag = 'b2' * 32;
    ledger.restoreSessionNotes([
      {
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
    ledger.debugNoteScanSpend(tag, 4);
    ledger.debugReplacePosted([
      ShearTx(
        id: 'send-unnamed',
        from: from,
        to: 'ssa1else',
        units: she('1'),
        kind: 'send',
        confirmed: false,
      ),
    ]);
    ledger.restoreSealedTip(20);
    ledger.settleTo(20);
    ledger.debugStampPostedHeights();
    expect(ledger.debugPosted.single.height, isNull);
    expect(ledger.debugPosted.single.confirmed, isFalse);
  });

  test('a second unnamed lock does not take the first leaf', () async {
    final dir = Directory.systemTemp.createTempSync('r8-lock-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final session = ShearSession(store: File('${dir.path}/session.json'));
    await session.loadOrCreate();
    await session.setPassword('test-pass-1');
    final id = session.identity!;
    final ledger = ShearLedger()..bindIdentity(id);
    final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    final leaf8 = '22' * 64;
    final leaf30 = '11' * 64;
    const vaultA = 'ssa1vaultfirst';
    const vaultB = 'ssa1vaultsecond';
    ledger.restoreSessionNotes([
      {
        'verified': true,
        'kind': 'lock',
        'address': home,
        'dest': home,
        'height': 8,
        'bodyProven': true,
        'nanos': 1,
        'note': leaf8,
        'vaultLockNote': leaf8,
      },
    ]);
    ledger.debugReplacePosted([
      ShearTx(
        id: 'lock-a',
        from: home,
        to: vaultA,
        units: she('1'),
        kind: 'lock',
        height: 8,
        confirmed: true,
      ),
      ShearTx(
        id: 'lock-b',
        from: home,
        to: vaultB,
        units: she('1'),
        kind: 'lock',
        confirmed: false,
      ),
    ]);
    ledger.restoreSealedTip(16);
    ledger.settleTo(16);
    ledger.debugStampPostedHeights();
    expect(ledger.debugPosted[1].height, isNull);
    expect(reserveLockConfirmations(ledger, ledger.debugPosted[1]), 0);
    expect(reserveVoteConfirmationWait(ledger, vaultB), isNotNull);
    ledger.restoreSessionNotes([
      {
        'verified': true,
        'kind': 'lock',
        'address': home,
        'dest': home,
        'height': 30,
        'bodyProven': true,
        'nanos': 1,
        'note': leaf30,
        'vaultLockNote': leaf30,
      },
    ]);
    ledger.debugStampPostedHeights();
    expect(ledger.debugPosted[1].height, 30);
  });

  test('a revived exact send keeps the tags it spent', () {
    final ledger = ShearLedger();
    const from = 'ssa1revived';
    final tag = 'c3' * 32;
    ledger.restoreSessionNotes([
      {
        'verified': true,
        'kind': 'send',
        'address': from,
        'dest': from,
        'height': 1,
        'bodyProven': true,
        'nanos': 1,
        'spendTag': tag,
      },
    ]);
    ledger.debugNoteScanSpend(tag, 30);
    final posted = ShearTx(
      id: 'send-revived',
      from: from,
      to: 'ssa1out',
      units: she('1'),
      kind: 'send',
      confirmed: false,
      spendTags: [tag],
    );
    final revived = ShearTx.fromJson(posted.toJson());
    ledger.debugReplacePosted([revived]);
    ledger.debugStampPostedHeights();
    expect(revived.spendTags, [tag]);
    expect(ledger.debugPosted.single.height, 30);
  });
}
