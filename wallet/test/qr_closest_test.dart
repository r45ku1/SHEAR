// The Add Node screen offers the closest public Sentinel (C-1094). Closeness is the time to
// open this wallet's own link to Shear's endpoints. No other service is asked. The user can
// still type a different host:port.
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_closest.dart';

void main() {
  test('the public endpoints are the three p2p names and shear.digital, on the public dial', () {
    expect(qrPublicSentinelHosts, [
      'p2pa.shear.digital',
      'p2pb.shear.digital',
      'p2pc.shear.digital',
      'shear.digital',
    ]);
    expect(qrPublicSentinelPort, 443);
  });

  test('the closest node is the endpoint that answers soonest', () async {
    final offer = await qrClosestNode(
      qrPublicSentinelHosts,
      port: qrPublicSentinelPort,
      dial: (host, port) async {
        expect(port, 443);
        if (host == 'p2pb.shear.digital') return const Duration(milliseconds: 12);
        if (host == 'p2pa.shear.digital') return const Duration(milliseconds: 40);
        if (host == 'shear.digital') return const Duration(milliseconds: 90);
        throw Exception('down');
      },
    );
    expect(offer, 'p2pb.shear.digital:443');
  });

  test('a node that does not answer is not offered, and a tie keeps the earlier name', () async {
    expect(
      await qrClosestNode(
        qrPublicSentinelHosts,
        port: 443,
        dial: (host, port) async {
          throw Exception('down');
        },
      ),
      isNull,
    );
    expect(
      await qrClosestNode(
        ['p2pa.shear.digital', 'p2pb.shear.digital'],
        port: 443,
        dial: (host, port) async => const Duration(milliseconds: 5),
      ),
      'p2pa.shear.digital:443',
    );
  });
}
