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

/// Ask the operating system to notice a dead peer.
void qrArmKeepAlive(Socket socket) {
  final linux = Platform.isLinux || Platform.isAndroid;
  final level = linux ? 1 : 0xffff;
  final option = linux ? 9 : 8;
  socket.setRawOption(RawSocketOption.fromBool(level, option, true));
}
