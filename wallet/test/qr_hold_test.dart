// The socket keep-alive and the hiccup rule (C-1096).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_hold.dart';
import 'package:shear_wallet/qr/qr_suite.dart';

void main() {
  test('a dropped socket is a hiccup and a lie is not', () {
    expect(qrTransientDrop(QrError('peer_closed')), isTrue);
    expect(qrTransientDrop(QrError('qr_link_connect')), isTrue);
    expect(qrTransientDrop(QrError('scan_lie')), isFalse);
  });

  test('the wallet socket asks the OS to keep the connection', () async {
    final server = await ServerSocket.bind('127.0.0.1', 0);
    addTearDown(server.close);
    final client = await Socket.connect('127.0.0.1', server.port);
    addTearDown(client.close);
    qrArmKeepAlive(client);
  });
}
