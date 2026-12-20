import 'package:shear_wallet/shear_ledger.dart';

String _hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

/// Which chain the fixture's wallet is on: `genesisHeader` is that chain's
/// height-1 header (hex), as a header read serves it. The wallet hashes it
/// itself for the genesis hash its spend signatures name; the fixture never
/// hands over the hash. A fixture with no `genesisHeader` leaves the chain
/// unknown, and a send, lock or withdraw then refuses (kErrSpendGenesis).
void applyChainGenesis(ShearLedger ledger, Map raw) {
  // The book the fixture's node is on (`magic`, the store's own name). A
  // fixture that names none leaves the ledger on its build's pin. Every
  // proof and signature the driver's wallet builds names this book
  // (r46f WH46f-1: the withdraw and the leaf vote named the compiled one).
  final magic = raw['magic'];
  if (magic is String && magic.isNotEmpty) ledger.bookMagic = magic;
  final genesisHeader = raw['genesisHeader'];
  if (genesisHeader is! String || genesisHeader.isEmpty) return;
  if (!ledger.noteGenesisHeader(genesisHeader)) {
    throw StateError('genesisHeader is not a height-1 header');
  }
}

/// What a chain read tells a real wallet, from the node e2e fixture: the
/// chain it is on ([applyChainGenesis]), the tip, and the block height each
/// note's commitment was mined at. Spendable needs both (spendableNote: a
/// height with the required confirmations); a note the chain has not mined
/// keeps no height and stays Pending.
void applyChainHeights(ShearLedger ledger, Map raw) {
  applyChainGenesis(ledger, raw);
  final tip = raw['tip'];
  final heights = raw['heights'];
  if (heights is Map) {
    for (final n in ledger.notes) {
      final commit = n['commit'];
      if (commit is! List<int>) continue;
      final h = heights[_hex(commit)];
      if (h is int && h >= 1) n['height'] = h;
    }
  }
  if (tip is int && tip >= 1) {
    ledger.noteLiveHeight(tip);
    ledger.settleTo(tip);
    readReachedTip(ledger);
  }
}

/// The rest of what that chain read leaves a real wallet: the read succeeded
/// in this process and its body scan reached the verified tip. Since W4
/// (79ad393: the note pick reads the Spendable pool and its scan gate), W6
/// (3dc7897: no successful read plans nothing) and W20 (d18993c: a lock takes
/// the send gate), a send or a lock plans nothing without both. The node e2e
/// fixture hands the driver the chain's facts (tip, heights, notes) instead
/// of serving it bodies, so the driver stands for a wallet whose read and
/// scan reached the tip the fixture names, as the Dart tests' scanToTip does.
/// It never moves the cursor past the tip or marks a note proven.
void readReachedTip(ShearLedger ledger) {
  ledger.restoreBodyScan(
    required: false,
    scanTo: ledger.bookTip,
    leaves: const <String, List<String>>{},
  );
  // These drivers run only under flutter test (wallet/test/emit_*_test.dart).
  // ignore: invalid_use_of_visible_for_testing_member
  ledger.markSpendableReadForTest();
}

/// The lock epoch a node fixture names for the lock the driver signs. The
/// lock owner signature names it, so a fixture that names none stops the
/// driver here; it is never read as epoch 0 (R02).
int fixtureLockEpoch(Map raw) {
  final epoch = raw['lockEpoch'];
  if (epoch is! int || epoch < 0) {
    throw StateError('lockEpoch: the fixture names no lock epoch');
  }
  return epoch;
}
