// A hiccup is not a lie (C-1096). The wallet dials the same node again.
import 'dart:async';
import 'dart:io';

import 'qr_suite.dart';

const Set<String> _transientReasons = {
  'qr_wallet_closed',
  'qr_link_connect',
  'peer_closed',
  'handshake_timeout',
};

/// A dropped socket or a dial that did not open. Not a node that served false data.
bool qrTransientDrop(Object error) {
  if (error is TimeoutException || error is SocketException) return true;
  if (error is QrError) return _transientReasons.contains(error.reason);
  return false;
}

/// Whether a dial ended because nothing took the connection: the app's dial says so by this
/// word (QrLink.dial), a plain socket by its own fault. A dial that opened no link in any other
/// way (the handshake timed out, the other side hung up, the wait was over) met something that
/// holds the port.
bool qrNoConnection(Object error) => error is SocketException || (error is QrError && error.reason == 'qr_link_connect');

const Set<String> _unansweredReasons = {
  // The link closed or broke under the hand-in, or what came back was no answer.
  'qr_wallet_closed',
  'qr_wallet_answer',
  'peer_closed',
  // The wallet keeps it and hands it in again by itself.
  qrHandInKept,
  // It left the wallet, and a refusal does not call it back.
  qrHandInRefused,
};

/// The answer to a hand-in that was not taken and is not over: the bytes are on disk, and the wallet hands
/// them in again by itself (qr_outbox.dart). No node may have it yet; it may still land all the same.
const String qrHandInKept = 'qr_kept';

/// The answer to a hand-in a node refused for good once the bytes had left the wallet. What has left the
/// wallet stays held until the chain settles it: a block has it, or another spend of its coins, or no block
/// can take it any more. The wallet does not hand it in again.
const String qrHandInRefused = 'qr_refused_held';

/// What ended a hand-in was no answer of the node's: the transaction was handed in, and it may
/// still land. The one place that says so, for the wallet's own bookkeeping and for what every
/// form says. The session's own bound (qr_wallet_timeout) and the wallet's (qr_send_timeout,
/// qr_claim_timeout) are such ends; a refusal, a proof that was not built (qr_prover_*) and a
/// node that was never reached are not. Nor is a reason that holds another one after a colon
/// (qr_pay_partial:<units>:qr_wallet_timeout, a refusal with the node's own word): it says itself
/// what became of the transaction, and the reason in it is judged by whoever words it.
bool qrMayHaveLanded(Object error) {
  if (error is TimeoutException || error is SocketException) return true;
  if (error is! QrError) return false;
  final r = error.reason;
  if (r.contains(':')) return false;
  return _unansweredReasons.contains(r) || (r.startsWith('qr_') && r.endsWith('_timeout') && !r.startsWith('qr_prover_'));
}

/// Ask the operating system to notice a dead peer.
void qrArmKeepAlive(Socket socket) {
  final linux = Platform.isLinux || Platform.isAndroid;
  final level = linux ? 1 : 0xffff;
  final option = linux ? 9 : 8;
  socket.setRawOption(RawSocketOption.fromBool(level, option, true));
}
