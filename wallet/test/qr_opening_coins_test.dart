// Which coins a send spends, from the opening of the note it pays, and what the wallet's own blocks say of
// them: for a top-up an older wallet kept with no word of its transaction (qr_opening_coins.dart).
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_opening_coins.dart';
import 'package:shear_wallet/qr/qr_pay_code.dart' show QrPayCode;
import 'package:shear_wallet/qr/qr_private_codes.dart' show qrMainPayCode;
import 'package:shear_wallet/qr/qr_spend.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';

import 'support/qr_test_chain.dart';

void main() {
  final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x21);
  final to = qrMainPayCode(QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x33), addressIndex: 0);
  TestChain chain() => testChainWith(keys, [testShe * BigInt.from(5), testShe * BigInt.two, testShe]);
  QrBuiltSpend send(TestChain c, BigInt amount, {List<int>? coins}) =>
      qrBuildSpend(ledger: c.maker, to: to, amount: amount, fee: testLevy, book: testBook, positions: coins);
  Uint8List rhoOf(QrBuiltSpend s) => Uint8List.fromList(((s.circuit['rhos']! as List).first as List).cast<int>());
  int place(TestChain c, int she) => c.maker.notes.singleWhere((n) => n.value == testShe * BigInt.from(she)).position;
  QrOpeningFate? fate(QrWalletLedger l, QrBuiltSpend s, BigInt value) => (QrOpeningCoins(l, rhoOf(s))..look(1000)).fate(value);

  for (final (what, coins) in const [('one coin', [2]), ('two coins', [2, 5]), ('two coins, the larger first', [5, 2])]) {
    test('a send of $what: unspent, then landed; another transaction in its place is told from it by what it pays', () {
      final c = chain(), places = [for (final v in coins) place(c, v)];
      final top = send(c, testShe, coins: places);
      expect(fate(c.maker, top, testShe), QrOpeningFate.unspent);
      c.add(items: [send(c, testShe ~/ BigInt.two, coins: [place(c, 1), if (coins.length == 1) place(c, 5)]).wireItem(Uint8List(0))]);
      expect(fate(c.maker, top, testShe), QrOpeningFate.unspent, reason: 'another coin');
      final other = chain()..add(items: [send(c, testShe * BigInt.from(3) ~/ BigInt.two, coins: places).wireItem(Uint8List(0))]);
      expect(fate(other.maker, top, testShe), QrOpeningFate.other);
      c.add(items: [top.wireItem(Uint8List(0))]);
      expect(fate(c.maker, top, testShe), QrOpeningFate.landed);
    });
  }

  test('one of its two coins goes with another coin, or alone: it cannot land', () {
    for (final with_ in [[2, 1], [2]]) {
      final c = chain(), top = send(c, testShe, coins: [place(c, 2), place(c, 5)]);
      c.add(items: [send(c, testShe, coins: [for (final v in with_) place(c, v)]).wireItem(Uint8List(0))]);
      expect(fate(c.maker, top, testShe), QrOpeningFate.other);
    }
  });

  test('one of its two coins goes with another, and its own coins less what comes back are its amount: it cannot land', () {
    final five = testShe * BigInt.from(5), c = chain(), top = send(c, five, coins: [place(c, 2), place(c, 5)]);
    c.add(items: [send(c, testShe, coins: [place(c, 2), place(c, 1)]).wireItem(Uint8List(0))]);
    expect(fate(c.maker, top, five), QrOpeningFate.other);
  });

  test('spent by what is not known, it counts as landed', () {
    final c = chain(), top = send(c, testShe);
    c.add(items: [top.wireItem(Uint8List(0))]);
    c.maker.landings.clear();
    expect(fate(c.maker, top, testShe), QrOpeningFate.landed);
  });

  test('whom it was paid to: the note the opening makes for that address is the one the block has', () {
    final other = qrMainPayCode(QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x34), addressIndex: 0);
    for (final (kept, before) in [(true, 0), (true, 1), (false, 0), (false, 1)]) {
      final c = chain();
      // The place of the change is even or odd by what came before.
      for (var i = 0; i < before; i++) {
        c.add(items: [testStrangerItem(c.height + 1)]);
      }
      final top = send(c, testShe, coins: [place(c, 2), place(c, 5)]), r = Uint8List.fromList(((top.circuit['outputs']! as List).first as Map)['r'].cast<int>() as List<int>);
      bool paid(QrWalletLedger l, {QrPayCode? code, BigInt? value, Uint8List? blind}) =>
          (QrOpeningCoins(l, rhoOf(top))..look(1000)).paid(value ?? testShe, blind ?? r, (code ?? to).addr);
      expect(paid(c.maker), isFalse, reason: 'no block has it');
      c.add(items: [top.wireItem(Uint8List(0))]);
      final file = c.maker.snapshot().toJson();
      if (!kept) {
        // As a wallet file has it that was written before the note was kept.
        for (final l in file['landings']! as List) {
          (l as Map).remove('pays');
        }
      }
      final l = testLedger(keys)..restore(QrLedgerSnapshot.fromJson(jsonDecode(jsonEncode(file)), keys));
      final change = l.landings.last.made.single;
      expect(paid(l), kept || change.isOdd, reason: '$kept $change');
      expect(paid(l, code: other), isFalse);
      expect(paid(l, value: testShe + BigInt.one), isFalse);
      expect(paid(l, blind: Uint8List(32)), isFalse);
      // The wallet lets go of the path of a change that was spent: then only what was kept tells.
      l.tree.unmark(change);
      expect(paid(l), kept);
    }
  });

  test('coins this wallet does not have are not known, and the search goes on a part at a time', () {
    final c = chain(), top = send(c, testShe, coins: [place(c, 2), place(c, 5)]);
    final none = QrOpeningCoins(c.maker, Uint8List(48))..look(1000);
    expect(none.fate(testShe), isNull);
    final some = QrOpeningCoins(c.maker, rhoOf(top));
    expect(some.fate(testShe), isNull);
    var parts = 0;
    while (some.found == null && parts < 20) {
      some.look(1);
      parts++;
    }
    expect(parts, inInclusiveRange(2, 6));
    expect(some.fate(testShe), QrOpeningFate.unspent);
    // Another wallet's blocks do not hold them.
    final stranger = QrOpeningCoins(testLedger(QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x44)), rhoOf(top))..look(1000);
    expect(stranger.fate(testShe), isNull);
  });
}
