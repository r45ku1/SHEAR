import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/miner_stats.dart';
import 'package:shear_wallet/pool_self_check.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_tip_tick.dart';

void main() {
  // C-820 item 5: My pool no longer reads the public list with a bare
  // client. Its check is the guarded miner stats post, which dials through
  // the wallet pin like every wallet client.
  test('the My pool check dials through the wallet pin, only to the host set', () async {
    final previous = walletConnect;
    addTearDown(() {
      walletConnect = previous;
    });
    final dialled = <Uri>[];
    walletConnect = (Uri uri, {required bool allowPublic, String? proxyHost, int? proxyPort}) async {
      dialled.add(uri);
      throw const SocketException('pinned');
    };
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final got = await loadPoolSelfCheck(
      poolAddress: 'https://pool.example',
      postFor: (base) => minerStatsPostFor(ledger, base),
      askRemoteConsent: () async => true,
    );
    expect(dialled, isNotEmpty, reason: 'the request went through the pinned dial');
    expect(dialled.every((u) => u.host == 'pool.example' && u.scheme == 'https'), isTrue, reason: '$dialled');
    expect(got.wording, kMyPoolUnreachable);
  });
}
