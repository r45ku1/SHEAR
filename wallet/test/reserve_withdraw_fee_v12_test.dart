import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';

void main() {
  test('a withdraw fee rises with the mempool and is not a maxLevy field', () {
    final to = encodeDestAddress(Uint8List.fromList(List.filled(20, 3)));
    final from = encodeDestAddress(Uint8List.fromList(List.filled(20, 4)));
    final nonce = Uint8List(32)..[0] = 1;

    Map<String, dynamic> seal(int depth) {
      return sealSignReserveWire(<String, dynamic>{
        'to': to,
        'from': from,
        'kind': 'withdraw',
        'nanos': 1000,
        'vouts': <Map<String, dynamic>>[
          <String, dynamic>{'address': to, 'nanos': 1000, 'kind': 'withdraw'},
        ],
        'mempoolDepth': depth,
        'id': 'wd-00112233445566778899aabbccddeeff',
        'withdrawNonce': nonce,
      });
    }

    final quiet = seal(0);
    final busy = seal(2048);
    expect(quiet['fee'], isA<int>());
    expect(quiet['fee'] as int, greaterThan(0));
    expect(busy['fee'] as int, greaterThan(quiet['fee'] as int));
    expect(quiet.containsKey('maxLevy'), isFalse);
    expect(busy.containsKey('maxLevy'), isFalse);
  });
}
