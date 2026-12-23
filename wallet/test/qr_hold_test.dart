// The socket keep-alive and the hiccup rule (C-1096).
import 'dart:async';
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

  test('a hand-in with no answer may have landed; a refusal, a failed proof and a node never reached have not', () {
    for (final reason in const ['qr_wallet_timeout', 'qr_wallet_answer', 'qr_wallet_closed', 'peer_closed', 'qr_send_timeout', 'qr_claim_timeout']) {
      expect(qrMayHaveLanded(QrError(reason)), isTrue, reason: reason);
    }
    expect(qrMayHaveLanded(TimeoutException('no answer')), isTrue);
    expect(qrMayHaveLanded(const SocketException('reset')), isTrue);
    for (final reason in const [
      'qr_send_refused:mempool_full', 'qr_send_no_node', 'qr_send_unreached', 'qr_prover_failed', 'qr_prover_timeout', 'handshake_timeout', 'qr_link_connect', 'qr_lock_terms_moved',
      // A reason with another one in it says itself what became of the transaction (VS-R6-1).
      'qr_pay_partial:70000000000:qr_wallet_timeout', 'qr_pay_partial:70000000000:qr_send_timeout', 'qr_send_refused:node_timeout',
    ]) {
      expect(qrMayHaveLanded(QrError(reason)), isFalse, reason: reason);
    }
    expect(qrMayHaveLanded(StateError('x')), isFalse);
  });

  test('the wallet socket asks the OS to keep the connection', () async {
    final server = await ServerSocket.bind('127.0.0.1', 0);
    addTearDown(server.close);
    final client = await Socket.connect('127.0.0.1', server.port);
    addTearDown(client.close);
    qrArmKeepAlive(client);
  });
}
