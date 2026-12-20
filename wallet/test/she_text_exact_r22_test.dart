// Round 22 lanes VS, WH, FUX, CA, Supply (VS22-1, WH22-1, FUX22-1, CA-R22-1,
// S22-1), with the owner cards of 30 Nov (a round's reward is its pot and
// hash bonus only): the paths that brought units guessed from a double above
// the recover bound (a pool pay with no units, a backup's pending figure)
// make no round row at all, and Unconfirmed shows no figure, never a guess
// (owner ruling C-590: unknown units show a dash).
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';

/// 100000 SHE and 3 units: its double rebuilds as ...004, one unit too many.
const _units = 10000000000000003;

void main() {
  late ShearIdentity id;
  late ShearLedger ledger;
  late String dest;
  setUp(() {
    id = createIdentity();
    ledger = ShearLedger()..bindIdentity(id);
    dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
  });
  List<ShearTx> coinbase() => [for (final t in ledger.debugPosted) if (t.kind == 'coinbase') t];

  test('a pool pay with no units: no round row, no Unconfirmed figure', () {
    ledger.mergeChainTx(ShearTx(
        id: 'recv-pool', from: 'someone', to: dest, kind: 'receive', confirmed: false));
    ledger.confirmRound(address: dest, height: 10);
    expect(coinbase(), isEmpty);
    final sum = ledger.unconfirmedIncomingSum(id.address, paymentCode: id.paymentCode);
    expect(sum.exact, isFalse);
    expect(formatSheSum(sum), kSheUnknown);
  });

  test('a backup pending figure: no round row and no Unconfirmed figure from it', () {
    ledger.replaceFromBackup(address: dest, pendingNanos: BigInt.from(_units), txs: const []);
    ledger.confirmRound(address: dest, height: 10);
    expect(coinbase(), isEmpty);
    expect(ledger.unconfirmedIncomingNanos(id.address, paymentCode: id.paymentCode), BigInt.zero);
  });
}
