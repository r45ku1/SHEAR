// R01c test 10: the remote-node warning.
//
// A node on this device is the default and needs no warning. Any other node
// (a public seed, the pool, or the user's own node on another machine) gets
// one plain warning, and no request leaves for it until the user has seen
// the warning. The gate is in the request guard, so it holds in the app, in
// the background follow worker and in the CLI alike. The text says what
// that node sees and what reading the wallet never sends it.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_public_confirm.dart';
import 'package:shear_wallet/shear_request_guard.dart';

String? _stats(String base, HostClass host, {required bool warned}) => requestRefusal(
      method: 'GET',
      uri: Uri.parse('$base/stats'),
      host: host,
      identifiers: const [],
      remoteWarningSeen: warned,
    );

void main() {
  const local = ['http://127.0.0.1:18332', 'http://localhost:18332', 'http://[::1]:18332', 'http://127.0.0.1:8088'];
  const remote = ['http://nas.lan:18332', 'http://node.example:18332', 'https://p2p.shear.digital', 'https://pool.shear.digital'];

  test('the warning says what a remote node sees and what reading the wallet never sends', () {
    expect(
      kRemoteNodeWarning,
      'This node is not on this device. It sees your IP address, when you sync '
      'and each transaction you send through it. Reading your balance and '
      'history sends it nothing about your addresses or keys.',
    );
  });

  test('the dialog title names any node that is not on this device, not only a public one', () {
    expect(kUnprivateConfirmTitle, 'This node may see your IP');
  });

  test('the docs page says what the app says', () {
    final docs = File('../site/docs/content.js').readAsStringSync().replaceAll(r"'", "'");
    expect(docs.contains('history requests carry your view key'), isFalse);
    expect(docs.contains(kRemoteNodeWarning), isTrue);
  });

  test('host classes', () {
    // Loopback is this device, whether or not it is the Own node field.
    expect(hostClassOf('http://127.0.0.1:18332', ownNode: true), HostClass.ownLocal);
    expect(hostClassOf('http://127.0.0.1:18332', ownNode: false), HostClass.ownLocal);
    expect(hostClassOf('http://localhost:18332', ownNode: false), HostClass.ownLocal);
    expect(hostClassOf('http://[::1]:18332', ownNode: true), HostClass.ownLocal);
    // The pool ledger port on loopback is the pool class (pool account routes).
    expect(hostClassOf('http://127.0.0.1:8088', ownNode: false), HostClass.poolHost);
    expect(hostClassOf('http://nas.lan:18332', ownNode: true), HostClass.ownRemote);
    expect(hostClassOf('http://node.example:18332', ownNode: true), HostClass.ownRemote);
    expect(hostClassOf('https://p2p.shear.digital', ownNode: false), HostClass.publicSeed);
    expect(hostClassOf('https://pool.shear.digital', ownNode: false), HostClass.poolHost);
  });

  test('the warning is needed exactly for a node that is not on this device', () {
    for (final base in local) {
      expect(remoteWarningNeeded(base), isFalse, reason: base);
    }
    for (final base in remote) {
      expect(remoteWarningNeeded(base), isTrue, reason: base);
    }
  });

  test('no request leaves for a remote node before the warning was seen', () {
    for (final base in local) {
      final host = hostClassOf(base, ownNode: true);
      expect(_stats(base, host, warned: false), isNull, reason: '$base needs no warning');
    }
    // Each remote base with whether it is the user's Own node field.
    const own = {
      'http://nas.lan:18332': true,
      'http://node.example:18332': true,
      'https://p2p.shear.digital': false,
      'https://pool.shear.digital': false,
    };
    expect(own.keys.toSet(), remote.toSet());
    for (final base in remote) {
      final host = hostClassOf(base, ownNode: own[base]!);
      expect(host, isNot(HostClass.ownLocal), reason: base);
      expect(_stats(base, host, warned: false), 'remote_warning', reason: base);
      expect(_stats(base, host, warned: true), isNull, reason: '$base after the warning');
    }
  });

  test('the app, the follow worker and the CLI carry the warning state to the guard', () {
    final mainSrc = File('lib/main.dart').readAsStringSync();
    final cli = File('lib/shear_cli.dart').readAsStringSync();
    final ledger = File('lib/shear_ledger.dart').readAsStringSync();
    expect(mainSrc.contains('kRemoteNodeWarning'), isTrue, reason: 'the app shows the warning');
    expect(mainSrc.contains("Key('remote-node-warning')"), isTrue);
    expect(mainSrc.contains("Key('remote-node-warning-accept')"), isTrue);
    expect(cli.contains('kRemoteNodeWarning'), isTrue, reason: 'the CLI prints the same warning');
    // The follow worker runs in its own isolate; it is told the state.
    expect(ledger.contains("'remoteWarningSeen'"), isTrue, reason: 'the follow spec carries the warning state');
    expect(kPublicNodeEverySendCopy, kRemoteNodeWarning, reason: 'one text for every node that is not on this device');
    expect(mainSrc.contains('exposes your read openings'), isFalse);
  });
}
