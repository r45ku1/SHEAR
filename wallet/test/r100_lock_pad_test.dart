import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_identity.dart' show createIdentity;
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_vault_reward.dart' show kPiSheNanos;

import 'support/sealed_book.dart';
import 'support/spend_chain.dart';

/// R100 for the sealed lock. A lock is a wallet tx like a send, so it hides
/// its real input count the same way: fs1 wallet_pad (rulings.rs R-1) pads
/// to 2, 4 or 8 real notes when the wallet holds that many. The pad value
/// goes back as change, which has no height and so is not Spendable yet.
void main() {
  const she = kUnitsPerShe;

  Future<void> lockPads(List<int> notes, int real) async {
    final book = SealedBook.fund(notes);
    addTearDown(book.pool.close);
    book.ledger.bindChainGenesis(testGenesisHeaderHex());
    final frame = book.id.address;
    final code = book.id.paymentCode;
    final before = book.ledger.spendableOwnedNanos(frame, paymentCode: code);
    await book.ledger.send(
      from: book.from,
      to: book.from,
      nanos: BigInt.from(kPiSheNanos),
      kind: 'lock',
      lockEpoch: 0,
      restFrame: frame,
      paymentCode: code,
      spendSeed: book.seed,
      allowPublicHttp: true,
    );
    expect(book.pool.posts, hasLength(1));
    final body = book.pool.posts.single;
    expect(body['kind'], 'lock');
    final want = walletPadCount(real, notes.length)!;
    expect((body['vin'] as List).length, want,
        reason: 'a lock that needs $real real notes, with ${notes.length} held, posts the fs1 count');
    final fee = (body['fee'] as num).toInt();
    final spent = book.ledger.notes.where((n) => n['spent'] == true && n['kind'] != 'lock');
    expect(spent, hasLength(want), reason: 'every posted input is a real note, marked spent');
    final change = book.ledger.notes
        .where((n) => n['spent'] != true && n['kind'] == 'send' && n['height'] == null);
    expect(change, hasLength(1), reason: 'the pad value is in the unmined change');
    final shown = book.ledger.spendableOwnedNanos(frame, paymentCode: code);
    final unpicked = notes.skip(want).fold<int>(0, (s, v) => s + v);
    expect(shown, BigInt.from(unpicked),
        reason: 'only notes the lock did not take stay Spendable');
    expect(
      (change.single['nanos'] as int) + kPiSheNanos + fee,
      notes.take(want).fold<int>(0, (s, v) => s + v),
      reason: 'inputs = lock + levy + change',
    );
    expect(before, BigInt.from(notes.fold<int>(0, (s, v) => s + v)));
  }

  test('R100 a lock funded by one real note pads to two when two are held', () async {
    await lockPads(const [5 * she, she], 1);
  }, timeout: const Timeout(Duration(minutes: 10)));

  test('R100 a lock funded by three real notes pads to four when four are held', () async {
    await lockPads(const [12 * she ~/ 10, 12 * she ~/ 10, 12 * she ~/ 10, she], 3);
  }, timeout: const Timeout(Duration(minutes: 10)));

  test('R100 a lock funded by five real notes pads to eight when eight are held', () async {
    await lockPads(
      const [7 * she ~/ 10, 7 * she ~/ 10, 7 * she ~/ 10, 7 * she ~/ 10, 7 * she ~/ 10, she ~/ 2, she ~/ 2, she ~/ 2],
      5,
    );
  }, timeout: const Timeout(Duration(minutes: 15)));

  test('R100 a lock with no spare note stays at its real count', () async {
    await lockPads(const [5 * she], 1);
  }, timeout: const Timeout(Duration(minutes: 10)));

  test('W7: a lock pad is a free row of the frame Spendable pool, not of every dest on the book', () async {
    final id = createIdentity();
    final seed = seedOf(id);
    final pool = SealedNotePool();
    // A note of this seed on a dest outside the rest frame (another frame's dest).
    final other = createIdentity();
    final foreignDest = (ShearLedger()..bindIdentity(other)).allocateReceiveDest(other.address, paymentCode: other.paymentCode);
    final foreign = sealedNoteOn(foreignDest, seed, she, height: 1);
    pool.addLive(foreign, 1);
    final book = SealedBook.fund(const [5 * she, 15 * she ~/ 10], identity: id, notePool: pool);
    addTearDown(book.pool.close);
    book.ledger.rememberNote(foreign);
    book.ledger.bindChainGenesis(testGenesisHeaderHex());
    final frame = book.id.address;
    final code = book.id.paymentCode;
    // A stake hold of 1 SHE: in the frame pool it peels the 1.5 SHE note to a 0.5 SHE slice.
    book.ledger.setReserveHeldUnits(book.from, BigInt.from(she));
    book.ledger.recheckRestFrameSpendableNanos(frame, paymentCode: code);
    expect(book.ledger.spendableOwnedNanos(frame, paymentCode: code), BigInt.from(55 * she ~/ 10));
    await book.ledger.send(
      from: book.from,
      to: book.from,
      nanos: BigInt.from(kPiSheNanos),
      kind: 'lock',
      lockEpoch: 0,
      restFrame: frame,
      paymentCode: code,
      spendSeed: book.seed,
      allowPublicHttp: true,
    );
    expect(book.pool.posts, hasLength(1));
    final held = book.ledger.notes.where((n) => n['spent'] == true && n['nanos'] == 15 * she ~/ 10);
    expect(held, isEmpty, reason: 'the 1.5 SHE note is partly held in the frame pool: it is no pad');
    expect(book.ledger.spendableOwnedNanos(frame, paymentCode: code), BigInt.from(she ~/ 2),
        reason: 'the free slice the figure showed is still Spendable after the lock');
  }, timeout: const Timeout(Duration(minutes: 10)));
}
