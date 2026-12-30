// The miner's shares file taken in by hand (Flux, Import mined shares). Every line is checked with two hashes, and that
// was done on the screen's thread: 55,000 shares held the window for 0.4 s, 200,000 for 1.7 s.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';

import 'support/qr_test_chain.dart';

List<String> _lines(QrWalletKeys keys, int n) {
  final tag = qrClaimKeyTag(qrClaimKeySecret(keys.sk));
  return [
    for (var i = 0; i < n; i++)
      () {
        final s = Uint8List(32)..[31] = 9;
        ByteData.sublistView(s).setUint32(0, i + 1);
        return jsonEncode({'s': qrHexOf(s), 'commitment': qrHexOf(qrShareCommit(tag, s))});
      }(),
  ];
}

void main() {
  final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x71);
  late final chain = testChainWith(keys, [testShe]); // made in the first test: it checks what it makes
  final many = _lines(keys, 1000);

  ({QrWalletController c, List<Map<String, Object?>> saved}) wallet() {
    final saved = <Map<String, Object?>>[];
    return (c: testController(testSync(keys), TestNode(chain), save: (s) async => saved.add(jsonDecode(jsonEncode(s)) as Map<String, Object?>)), saved: saved);
  }

  List<Object?> shares(Map<String, Object?> state) => (state['ledger'] as Map)['shares'] as List<Object?>;

  test('a big file is checked beside the window and taken in whole, as before', () async {
    final w = wallet();
    addTearDown(w.c.dispose);
    final plain = testLedger(keys)..importMinedShares(many.join('\n'));
    debugSharesChecked = 0;
    var given = 0;
    await w.c.importMinedShares(many.join('\n'), withSave: () => given += 1);
    expect(debugSharesChecked, 0, reason: 'not one on this thread');
    expect(given, 1);
    expect(shares(w.saved.last), hasLength(1000));
    expect(jsonEncode(shares(w.saved.last)), jsonEncode((jsonDecode(jsonEncode(plain.snapshot().toJson())) as Map)['shares']));
  });

  test('one line that is not this wallet\'s: the whole file is refused, nothing of it is kept', () async {
    final w = wallet();
    addTearDown(w.c.dispose);
    final other = _lines(QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x72), 1);
    for (final bad in [other.single, '{"s":"00"}', 'no line of a miner']) {
      var given = 0;
      final was = w.c.sync.ledger.shareRevision;
      await expectLater(w.c.importMinedShares([...many, bad].join('\n'), withSave: () => given += 1),
          throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'mined_share')));
      expect((given, w.saved.length, w.c.sync.ledger.shareRevision), (0, 0, was), reason: bad);
      expect((jsonDecode(jsonEncode(w.c.sync.ledger.snapshot().toJson())) as Map)['shares'], isEmpty, reason: bad);
    }
  });

  test('a page from the pool\'s box is checked at once, as before', () async {
    final w = wallet();
    addTearDown(w.c.dispose);
    final page = many.take(256).join('\n');
    debugSharesChecked = 0;
    final done = w.c.importMinedShares(page);
    expect(debugSharesChecked, 256, reason: 'before the first wait');
    await done;
    expect(shares(w.saved.last), hasLength(256));
  });

  test('a wallet closed meanwhile takes nothing in and does not say that it did', () async {
    final w = wallet();
    final done = w.c.importMinedShares(many.join('\n'));
    w.c.dispose();
    await expectLater(done, throwsA(isA<StateError>()));
    expect(w.saved, isEmpty);
    expect(w.c.sync.ledger.shareRevision, 0);
  });
}
