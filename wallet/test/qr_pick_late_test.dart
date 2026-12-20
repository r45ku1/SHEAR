// A node that answers after the wallet stopped waiting for it must not be left holding an open
// connection: on the Owner's phone each 5 second round left one more link open on the node.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';

class _Late implements QrWalletSource {
  String? closed;
  @override
  void close([String reason = 'done']) => closed = reason;
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

void main() {
  test('a connection that opens after the wait is over is closed, not left open', () async {
    final late = _Late();
    final picked = await qrPickWalletNode(
      const [QrNodeAddress('slow.example', 443)],
      (_) => Future<QrWalletSource>.delayed(const Duration(milliseconds: 200), () => late),
      timeout: const Duration(milliseconds: 50),
    );
    expect(picked, isNull);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(late.closed, isNotNull, reason: 'the late link is hung up');
  });

  test('the wait for a public node is long enough for a phone over the internet', () {
    expect(qrPublicPickTimeout, greaterThanOrEqualTo(const Duration(seconds: 20)));
  });
}
