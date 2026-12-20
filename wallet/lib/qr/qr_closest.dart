// The public Sentinel endpoints an Add Node screen may offer (C-1094).
// Closeness is how long this device takes to open a connection to Shear's own
// wallet port. No other service is asked. The user can type a different node.
import 'dart:io';

/// p2pa, p2pb, and p2pc, plus the node on shear-pool (C-1094).
const List<String> qrPublicSentinelHosts = [
  'p2pa.shear.digital',
  'p2pb.shear.digital',
  'p2pc.shear.digital',
  'shear.digital',
];

/// The public dial. shear.digital answers a wallet on this port.
const int qrPublicSentinelPort = 443;

typedef QrDialDelay = Future<Duration> Function(String host, int port);

/// The host:port that answered soonest, or null when none answered.
/// An equal time keeps the earlier name.
Future<String?> qrClosestNode(
  List<String> hosts, {
  required int port,
  required QrDialDelay dial,
}) async {
  final measured = await Future.wait(hosts.map((host) async {
    try {
      return (host: host, delay: await dial(host, port));
    } catch (_) {
      return null;
    }
  }));
  ({String host, Duration delay})? best;
  for (final one in measured) {
    if (one == null) continue;
    if (best == null || one.delay < best.delay) best = one;
  }
  if (best == null) return null;
  return '${best.host}:$port';
}

/// How long a TCP connection to this host and port takes.
Future<Duration> qrTcpDelay(String host, int port, {Duration limit = const Duration(seconds: 3)}) async {
  final watch = Stopwatch()..start();
  final socket = await Socket.connect(host, port, timeout: limit);
  try {
    return watch.elapsed;
  } finally {
    socket.destroy();
  }
}
