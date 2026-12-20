// A claim leaves the wallet as a peer transaction. The wallet-service socket
// only asks for headers and scan bodies, and a request there is at most 256
// bytes. This does not invent a proof.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_block.dart';
import 'package:shear_wallet/qr/qr_claim_peer.dart';
import 'package:shear_wallet/qr/qr_claim_tx.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_networks.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wire.dart';

Uint8List _b(int n, int mark) => Uint8List(n)..[0] = mark;

bool _walletRequest(Object? msg) {
  if (msg is! Map) return false;
  final keys = [for (final k in msg.keys) '$k']..sort();
  final joined = keys.join(',');
  if (msg['t'] == QrWalletMsg.hello && joined == 't,v' && msg['v'] == 1) return true;
  if ((msg['t'] == QrWalletMsg.getHeaders || msg['t'] == QrWalletMsg.getScan) && joined == 'from,t') return true;
  return false;
}

void main() {
  test('a sealed claim is a peer transaction, not a wallet scan request', () {
    final ct = _b(qrDeliveryCtBytes, 6);
    final open = qrBuildOpenClaim(
      anchor: _b(48, 1),
      shares: [QrClaimShare(cks: _b(48, 4), secret: _b(32, 9), amount: BigInt.from(50))],
      addr: _b(48, 3),
      asset: qrSheAsset,
      fee: BigInt.one,
      r: _b(32, 5),
      ct: ct,
      book: QrNetwork.regtest(genesisTimeMs: BigInt.zero).book,
    );
    expect(open.proof, isNull);
    expect(() => qrClaimPeerItem(open), throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_claim_unproven')));

    final proof = Uint8List(400)..[0] = 1;
    final sealed = QrOpenClaim(core: open.core, cm: open.cm, nfs: open.nfs, value: open.value, digest: open.digest, proof: proof, ct: open.ct);
    final wire = qrClaimPeerItem(sealed);
    final frame = qrClaimPeerFrame(wire);
    final sent = <Uint8List>[];
    qrClaimPeerSend(wire, sent.add);

    expect(sent.single, frame);
    expect(frame.length, greaterThan(qrWalletRequestMax));
    expect(qrWalletHello().length, lessThanOrEqualTo(qrWalletRequestMax));
    expect(qrWalletGetHeaders(1).length, lessThanOrEqualTo(qrWalletRequestMax));
    expect(qrWalletGetScan(1).length, lessThanOrEqualTo(qrWalletRequestMax));

    final msg = qrWireDecode(frame);
    expect(_walletRequest(msg), isFalse);
    expect(_walletRequest(qrWireDecode(qrWalletGetScan(1))), isTrue);
    expect(msg, isA<Map<String, Object?>>());
    final record = msg as Map<String, Object?>;
    expect(record['t'], qrPeerMsgTx);
    expect(record['stem'], isFalse);
    final item = record['item'] as Map<String, Object?>;
    expect(item['kind'], qrKindClaim);
    expect(item['core'], open.core);
    expect(item['cts'], [ct]);
    expect(item['proof'], proof);
  });
}
