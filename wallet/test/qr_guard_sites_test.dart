// Two guards over the whole wallet, in their v13 form (lanes on C-1193, order C-1208 item 2).
// They stood in two old-chain test files that were deleted with the old-chain tests; what they
// guard is not a matter of one chain.
//
// 1. No privacy hop, VPN service or RPT client comes back. The wallet's one foreground service
//    is the follow service (Owner ruling C-1175), and nothing else asks for one.
// 2. Every place the wallet opens a connection is a known site with its guard: the old screens'
//    requests behind the request guard, the pool requests of the new chain on the pinned dial
//    to a checked pool URL, and the node link to a host and port the user or the build named.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_open_wallet.dart';
import 'package:shear_wallet/qr/qr_miner_stats.dart';
import 'package:shear_wallet/qr/qr_share_pickup_box.dart';

bool _source(String path) =>
    path.endsWith('.dart') || path.endsWith('.kt') || path.endsWith('.xml') || path.endsWith('.cc') || path.endsWith('.h') || path.endsWith('.swift') || path.endsWith('.cpp');

Map<String, String> _tree(List<String> roots) {
  final out = <String, String>{};
  for (final root in roots) {
    final dir = Directory(root);
    if (!dir.existsSync()) continue;
    for (final file in dir.listSync(recursive: true)) {
      if (file is! File) continue;
      final name = file.path.replaceAll('\\', '/');
      if (name.contains('/build/') || name.contains('/.dart_tool/') || name.contains('/ephemeral/')) continue;
      if (_source(name)) out[name] = file.readAsStringSync();
    }
  }
  return out;
}

void main() {
  test('the privacy hop, the VPN service and the RPT client are gone, and the follow service is the one foreground service', () {
    const banned = ['privacyHop', 'PrivacyHop', 'privacy_hop', 'SHEAR-HOP', 'RPT2', 'RptClient', 'RptObfuscation', 'RptTraffic', 'VpnService', 'BIND_VPN_SERVICE'];
    // What the follow service needs (C-1175), and the only two files that may name it.
    const service = ['FOREGROUND_SERVICE', 'WAKE_LOCK', 'POST_NOTIFICATIONS'];
    const serviceFiles = {
      'android/app/src/main/kotlin/com/shear/shear_wallet/FollowService.kt',
      'android/app/src/main/AndroidManifest.xml',
    };
    final files = _tree(['lib', 'android', 'linux', 'macos', 'windows']);
    expect(files.length, greaterThan(50), reason: 'the wallet tree was read');
    for (final e in files.entries) {
      for (final needle in banned) {
        expect(e.value.contains(needle), isFalse, reason: '${e.key} contains $needle');
      }
      for (final needle in service) {
        if (e.value.contains(needle)) expect(serviceFiles, contains(e.key), reason: '${e.key} contains $needle');
      }
    }
    expect(File('lib/shear_privacy_hop.dart').existsSync(), isFalse);
    expect(File('android/app/src/main/kotlin/com/shear/shear_wallet/PrivacyHopVpnService.kt').existsSync(), isFalse);
    expect(File('android/app/src/main/kotlin/com/shear/shear_wallet/RptClientEngine.kt').existsSync(), isFalse);
    // The one service is declared once, and it is the follow service.
    final manifest = files['android/app/src/main/AndroidManifest.xml']!;
    expect(RegExp(r'<service\b').allMatches(manifest), hasLength(1));
    expect(manifest, contains('FollowService'));
    expect(RegExp(r'foregroundServiceType="([^"]*)"').allMatches(manifest).map((m) => m.group(1)), ['specialUse']);
  });

  test('every place the wallet opens a connection is a known site with its guard', () {
    // The only files that may open a connection, and how many times each.
    const allowed = <String, int>{
      'lib/shear_ledger.dart': 2, // ShearPoolClient: one getUrl, one postUrl
      'lib/shear_read_sync.dart': 2, // ShearReadSync._get, probeNodeSeedHeight
      'lib/shear_tip_tick.dart': 1, // listenNodeTips
      'lib/shear_vortex.dart': 1, // downloadVorticeFromOrigin
      'lib/shear_public_confirm.dart': 1, // the pinned dial every HTTP client goes through
      'lib/qr/qr_miner_stats.dart': 1, // the pool's stats row and the share pickup (qrMinerStatsFetch)
      'lib/qr/qr_link.dart': 1, // the encrypted link to the node the wallet follows
      'lib/qr/qr_closest.dart': 1, // how long a node takes to answer, to pick the closest
      'lib/qr/qr_privacy_vpn.dart': 1, // the Shear Privacy VPN app's control API, on 127.0.0.1 only
    };
    // Every way dart:io can open a connection.
    final call = RegExp(
      r'\.(getUrl|postUrl|openUrl|putUrl|deleteUrl|headUrl|patchUrl)\('
      r'|\b(Socket|SecureSocket|RawSocket|RawSecureSocket|WebSocket)\.(connect|startConnect)\(',
    );
    // The host-and-port forms of HttpClient (get, post, open and friends).
    final hostPort = RegExp(
      r'''\.(get|post|put|delete|head|patch|open)\(\s*(["'][^"']*["']|[A-Za-z_][A-Za-z0-9_.]*)\s*,\s*[A-Za-z0-9_.]+\s*,''',
    );
    const newChain = {'lib/qr/qr_miner_stats.dart', 'lib/qr/qr_link.dart', 'lib/qr/qr_closest.dart', 'lib/qr/qr_privacy_vpn.dart'};
    final found = <String, int>{};
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart')) continue;
      final path = f.path.replaceAll('\\', '/');
      final src = f.readAsStringSync();
      expect(hostPort.hasMatch(src), isFalse, reason: '$path opens a connection by host and port');
      final count = call.allMatches(src).length;
      if (count == 0) continue;
      found[path] = count;
      // The dial itself; its callers are the guarded sites.
      if (path == 'lib/shear_public_confirm.dart' || newChain.contains(path)) continue;
      final guards = 'requestRefusal('.allMatches(src).length + 'contentRefusal('.allMatches(src).length;
      expect(guards, greaterThanOrEqualTo(count), reason: '$path opens $count connections and guards $guards');
    }
    expect(found, allowed);

    // The new chain's one HTTP site: on the wallet's pinned dial, with no redirect followed.
    final stats = File('lib/qr/qr_miner_stats.dart').readAsStringSync();
    final dial = stats.indexOf('pinWalletHttp(client');
    final get = stats.indexOf('client.getUrl(');
    expect(dial, greaterThan(0));
    expect(dial, lessThan(get), reason: 'the client is pinned before it is used');
    expect(stats, contains('req.followRedirects = false;'));
    expect(RegExp(r'HttpClient\(').allMatches(stats), hasLength(1));
    // The Privacy VPN vortice dials the loopback address and nothing else (the tunnel is in its own app).
    final vpn = File('lib/qr/qr_privacy_vpn.dart').readAsStringSync();
    expect(RegExp(r'Socket\.connect\(([^,]*),').allMatches(vpn).map((m) => m.group(1)), ['InternetAddress.loopbackIPv4']);
    // No other new-chain file makes an HTTP client of its own.
    for (final f in Directory('lib/qr').listSync().whereType<File>()) {
      final path = f.path.replaceAll('\\', '/');
      if (path == 'lib/qr/qr_miner_stats.dart' || !path.endsWith('.dart')) continue;
      expect(f.readAsStringSync().contains('HttpClient('), isFalse, reason: '$path makes an HTTP client');
    }
  });

  test('a new-chain request goes only to a checked pool URL or a named node', () {
    // A pool URL is https, a plain host, and a worker tag that is not a wallet's own name.
    expect(qrMinerStatsUri('https://pool.example', 'rig-01'), isNotNull);
    expect(qrPickupUri('https://pool.example', 'rig-01', 0), isNotNull);
    for (final bad in ['http://pool.example', 'ftp://pool.example', 'https://user@pool.example', '']) {
      expect(qrMinerStatsUri(bad, 'rig-01'), isNull, reason: bad);
      expect(qrPickupUri(bad, 'rig-01', 0), isNull, reason: bad);
    }
    for (final tag in ['shear1notatag', 'she1notatag', 'ssa1notatag', '0123456789abcdef0123456789abcdef', 'shc1' 'qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq', 'a/b', 'a?b', '']) {
      expect(qrMinerStatsUri('https://pool.example', tag), isNull, reason: tag);
      expect(qrPickupUri('https://pool.example', tag, 0), isNull, reason: tag);
    }
    // A node is host:port and nothing more.
    expect(qrParseNode('node.example:30604'), isNotNull);
    for (final bad in ['http://node.example:30604', 'node.example:30604/path', 'node.example', 'node.example:0', 'node.example:99999', 'user@node.example:30604']) {
      expect(qrParseNode(bad), isNull, reason: bad);
    }
  });
}
