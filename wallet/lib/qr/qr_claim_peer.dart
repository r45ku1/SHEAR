// A claim the wallet gives a peer (crypto/qr/peer.js PEER_MSG.tx). The wallet
// service only answers hello, headers and scan, and refuses a request longer
// than [qrWalletRequestMax]. A claim's ciphertext alone is longer than that,
// so the claim goes out as a peer transaction. The proof bytes are the
// prover's. This does not prove, and it does not move Spendable.
import 'dart:typed_data';

import 'qr_block.dart';
import 'qr_claim_tx.dart';
import 'qr_suite.dart';
import 'qr_wire.dart';

/// The peer message for a transaction (peer.js PEER_MSG.tx).
const int qrPeerMsgTx = 7;

/// The largest wallet-service request (sentinel/src/wallet_service.js REQUEST_MAX).
const int qrWalletRequestMax = 256;

/// The frame a node reads as a transaction: kind, core, ciphertext and proof,
/// stem false, which is the relay a node admits (peer.js peerSay.relay).
/// An empty proof is refused. A frame that would fit in a wallet-service
/// request is refused.
Uint8List qrClaimPeerFrame(QrClaimWire item) {
  if (item.kind != qrKindClaim || item.proof.isEmpty) throw QrError('qr_claim_unproven');
  if (item.cts.length != 1 || item.cts.single.length != qrDeliveryCtBytes) throw QrError('qr_tx_ct_len');
  if (item.core.length != qrClaimCoreLen) throw QrError('qr_tx_core_len');
  final frame = qrWireEncode(<String, Object>{
    't': qrPeerMsgTx,
    'item': <String, Object>{
      'kind': item.kind,
      'core': item.core,
      'cts': item.cts,
      'proof': item.proof,
    },
    'stem': false,
  });
  if (frame.length <= qrWalletRequestMax) throw QrError('qr_claim_peer');
  return frame;
}

/// Send [item] on a peer link. [send] is that link's frame send.
void qrClaimPeerSend(QrClaimWire item, void Function(Uint8List frame) send) {
  send(qrClaimPeerFrame(item));
}
