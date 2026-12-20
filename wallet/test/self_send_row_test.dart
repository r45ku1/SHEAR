// A move row (C-1036: a send whose outputs are all the wallet's own) keeps its toSelf flag through
// every place that rebuilds a history row, and two rows that differ only in it are not equal
// (CA round 6 NIT: a rebuild that dropped the flag would show the row as a plain send again).
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ledger.dart';

void main() {
  ShearTx move({String id = 'move-1', bool merge = false, int? height = 12, bool confirmed = true}) => ShearTx(
        id: id,
        from: 'ssa1home',
        to: 'tx-move',
        units: BigInt.from(144),
        kind: 'send',
        height: height,
        confirmed: confirmed,
        merge: merge,
        toSelf: true,
        spendTags: const <String>['ab'],
      );

  test('two rows that differ only in toSelf are not equal and hash apart', () {
    final a = move();
    final b = ShearTx(
      id: a.id,
      from: a.from,
      to: a.to,
      units: a.units,
      kind: a.kind,
      height: a.height,
      confirmed: a.confirmed,
      spendTags: a.spendTags,
    );
    expect(a == b, isFalse);
    expect(a.hashCode == b.hashCode, isFalse);
  });

  test('a memo opened on a move row keeps it a move', () {
    final ledger = ShearLedger();
    ledger.debugReplacePosted(<ShearTx>[move(merge: true)]);
    ledger.applyMemoPlain('move-1', 'note to self');
    final row = ledger.debugPosted.single;
    expect(row.memoPlain, 'note to self');
    expect(row.toSelf, isTrue, reason: 'the memo rebuild dropped toSelf');
    expect(row.merge, isTrue, reason: 'the memo rebuild dropped merge');
    expect(walletTxLabel(row), kMovedToOwnAddress);
  });

  test('a chain row that confirms a pending move row keeps it a move', () {
    final ledger = ShearLedger();
    // Posted, not yet in a block: the chain row is new (height, confirmed), so it is merged in.
    ledger.debugReplacePosted(<ShearTx>[move(height: null, confirmed: false)]);
    ledger.mergeChainTx(ShearTx(
      id: 'move-1',
      from: 'ssa1home',
      to: 'tx-move',
      units: BigInt.from(144),
      kind: 'send',
      height: 12,
      confirmed: true,
    ));
    final row = ledger.debugPosted.single;
    expect(row.height, 12, reason: 'the chain row was merged');
    expect(row.confirmed, isTrue);
    expect(row.toSelf, isTrue, reason: 'the chain merge dropped toSelf');
  });
}
