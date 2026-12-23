// The one public node an Add Node screen offers (C-1094; Owner decision, 22 Dec 2026). With one name there
// is no closest to look for, so nothing is dialled to time it. The user can still type a different host:port.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_closest.dart';

void main() {
  test('the public endpoint is shear.digital, on the public dial', () {
    expect(qrPublicSentinelHosts, ['shear.digital']);
    expect(qrPublicSentinelPort, 443);
  });

  test('no node is dialled only to time it, and no screen speaks of a closest one', () {
    expect(File('lib/qr/qr_closest.dart').readAsStringSync(), isNot(contains('Socket')));
    expect(File('lib/main.dart').readAsStringSync(), isNot(contains('Closest node')));
  });
}
