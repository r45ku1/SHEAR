// Lane round 2. These cases are the open findings on 960d2046.
// A chain-published field may carry its own published value. A view key
// in that field is still a wallet name. A private node that is not on
// this device needs the same warning as a public one. Old public consent
// is not that warning. Portal ids run to the lock floor. A posted row
// takes its height from the proven body. The e2e driver fills its own stake.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_public_confirm.dart';
import 'package:shear_wallet/shear_request_guard.dart';

String? _post(String body, List<String> ids) => requestRefusal(
      method: 'POST',
      uri: Uri.parse('http://127.0.0.1:18332/api/wallet/send'),
      host: HostClass.ownLocal,
      identifiers: ids,
      body: body,
      remoteWarningSeen: true,
    );

void main() {
  const view = 'a1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f90';
  const pay = 'she1examplelogin0123456789abcdef';
  const d20 = '00112233445566778899aabbccddeeff00112233';
  const pid = 'ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00';

  test('a view key in a lock portalId is refused', () {
    expect(
      _post('{"kind":"lock","portalId":"$view","vin":[],"vout":[]}', [view, pay]),
      'identifier',
    );
    expect(
      _post(
        '{"kind":"lock","portalId":"$pid","dest20":"$d20","ownerPub":"$pid","vin":[],"vout":[]}',
        [d20, pid],
      ),
      isNull,
    );
  });

  test('a private node that is not on this device needs --public-ok', () {
    expect(cliAllowsPublicPost(rpc: 'http://10.1.2.3:18332', publicOk: true), isTrue);
    expect(cliAllowsPublicPost(rpc: 'http://127.0.0.1:18332', publicOk: false), isFalse);
    expect(cliAllowsPublicPost(rpc: 'http://127.0.0.1:18332', publicOk: true), isFalse);
  });

  test('an own node on another machine does not skip the warning', () {
    expect(ownNodeSkipsPublicConsent('http://127.0.0.1:18332'), isTrue);
    expect(ownNodeSkipsPublicConsent('http://10.1.2.3:18332'), isFalse);
    expect(ownNodeSkipsPublicConsent(''), isFalse);
  });

  test('sync prints the warning, and the scan keeps its own spent marks', () {
    final cli = File('lib/shear_cli.dart').readAsStringSync();
    final syncAt = cli.indexOf('Future<int> _sync(');
    expect(syncAt, greaterThan(0));
    final sync = cli.substring(syncAt, cli.indexOf('Future<int> _reserve(', syncAt));
    expect(sync.contains('_warnPublicIp('), isTrue);
    final helpAt = cli.indexOf('--public-ok');
    expect(helpAt, greaterThan(0));
    final help = cli.substring(helpAt, helpAt + 160);
    expect(help.contains('not on this device'), isTrue);
    expect(help.contains('public --rpc'), isFalse);

    final ledger = File('lib/shear_ledger.dart').readAsStringSync();
    expect(ledger.contains('_scanSpentTagHex'), isTrue);
    // Z13: the vault read clears the restored snapshot hold, and the GUI
    // vault read calls that clear.
    expect(ledger.contains('void clearSnapshotStakeHold(String dest) => setReserveHeldNanos(dest, 0);'), isTrue);
    expect(ledger.contains('holdUnlockedLockNotes'), isFalse);
    expect(File('lib/main.dart').readAsStringSync().contains('ledger.clearSnapshotStakeHold(dest);'), isTrue);
    expect(ledger.contains('_stampPostedHeights'), isTrue);
    expect(ledger.contains('_remoteWarningSeen || _publicConsent'), isFalse);
    final readyAt = ledger.indexOf('bool spendableFigureReady(');
    final ready = ledger.substring(readyAt, ledger.indexOf('BigInt spendableOwnedNanos(', readyAt));
    // W28: the figure reads the one scan gate, which reads the verified tip.
    expect(ready.contains('_scanAtVerifiedTip'), isTrue);
    expect(ready.contains('_bodyScanTo < _chainTip'), isFalse);

    final idsAt = ledger.indexOf('List<String> _walletIdentifiers(');
    final ids = ledger.substring(idsAt, ledger.indexOf('void bindIdentity(', idsAt));
    expect(ids.contains('kLockIndexFloor'), isTrue);
    expect(ids.contains('paymentCode'), isTrue);

    final seedAt = ledger.indexOf('base = await firstLiveNodeSeed(');
    expect(seedAt, greaterThan(0));
    final seed = ledger.substring(seedAt, seedAt + 180);
    expect(seed.contains('publicConsent: true'), isFalse);

    final choiceAt = File('lib/main.dart').readAsStringSync().indexOf('bool _needsPublicChoice()');
    final choice = File('lib/main.dart').readAsStringSync().substring(
          choiceAt,
          File('lib/main.dart').readAsStringSync().indexOf('void _armRememberedConsent(', choiceAt),
        );
    expect(choice.contains('remoteWarningAck'), isTrue);
    expect(choice.contains('publicNodeConsent ||'), isFalse);

    final readSync = File('lib/shear_read_sync.dart').readAsStringSync();
    expect(readSync.contains('remoteWarningSeen: publicConsent'), isFalse);
    expect(readSync.contains('remoteWarningSeen: allowPublic'), isFalse);

    final driver = File('bin/e2e_wallet.dart').readAsStringSync();
    final bookAt = driver.indexOf('readVaultPortal');
    expect(bookAt, greaterThan(0));
    expect(driver.substring(bookAt, bookAt + 900).contains('ownPortalFigures'), isTrue);
  });

  test('a published portal id does not exempt a view key', () {
    expect(
      requestRefusal(
        method: 'POST',
        uri: Uri.parse('http://127.0.0.1:18332/api/wallet/send'),
        host: HostClass.ownLocal,
        identifiers: [view, d20, pid],
        body: '{"kind":"lock","portalId":"$view","dest20":"$d20","vin":[],"vout":[]}',
        remoteWarningSeen: true,
        published: [d20, pid],
      ),
      'identifier',
    );
  });

  test('old public consent is not the warning', () async {
    final seen = <String>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      seen.add('${req.method} ${req.uri.path}');
      req.response.headers.contentType = ContentType.json;
      req.response.write('{"ok":true,"height":3,"header":""}');
      await req.response.close();
    });
    final http = HttpClient();
    final client = ShearPoolClient(baseUrl: 'http://127.0.0.1:${server.port}', http: http);
    addTearDown(client.close);
    client.publicConsent = true;
    client.remoteWarningSeen = false;
    client.debugTreatHostAsRemote = true;
    await expectLater(client.stats(), throwsA(isA<RequestRefused>()));
    expect(seen, isEmpty);
  });
}
