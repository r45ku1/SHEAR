import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/shear_cli.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_native_prove.dart';
import 'package:shear_wallet/shear_read_sync.dart';
import 'package:shear_wallet/shear_admit.dart';

import 'support/sealed_book.dart' show seedOf;
import 'support/she.dart';
import 'support/verified_chain.dart';

class _PassthroughHttpOverrides extends HttpOverrides {}

HttpClient _http() =>
    _PassthroughHttpOverrides().createHttpClient(null)
      ..connectionTimeout = const Duration(seconds: 8);

String _hexHeader() => List.filled(128, 0x11).map((b) => b.toRadixString(16).padLeft(2, '0')).join();

Map<String, dynamic> _landBody(int height, String dest, BigInt units) => {
      'height': height,
      'header': _hexHeader(),
      'txs': [
        {
          'coinbase': true,
          'vout': [
            {'dest': dest, 'kind': 'coinbase', 'nanos': '$units'},
          ],
        },
      ],
    };

/// A real mined coinbase note to [dest]: a commit that opens to [nanos], the
/// node range proof, the blind, and the admit key the wallet's seed derives
/// (an FS-1 leaf), at [height]. Spendable is only such notes, at 9
/// confirmations from the verified tip (Gate 3, 25 Oct; ruling 6, 28 Oct).
Map<String, dynamic> _coinbaseNote(String dest, Uint8List seed, int nanos, int height) {
  final note = attachAdmitPub(
    nativeSealNote(nanos, dest20: hash20FromAddress(dest), kind: 'coinbase'),
    spendSeed: seed,
  );
  return {
    ...note,
    'address': dest,
    'dest': dest,
    'nanos': nanos,
    'height': height,
    'verified': true,
  };
}

void main() {
  test('package pin and CLI pin are Continuum 0.70', () {
    expect(kWalletVersion, '11.3.3');
    expect(kCliVersion, '11.3.3');
    expect(File('pubspec.yaml').readAsStringSync(), contains('version: 11.3.3+103'));
    expect(kBookMagic, 'shear-testnet-v13');
    final sync = ShearReadSync(jitter: Duration.zero);
    expect(sync.seeds.first, kLocalNodeRpc);
    expect(sync.seeds.contains(kPublicPoolHttp), isFalse);
    expect(sync.seeds.contains(kLocalPoolHttp), isFalse);
    expect(sync.seeds.contains('https://p2p.shear.digital'), isTrue);
    final poolOnly = chainPaintFromPoolPayload({
      'height': 40,
      'header': _hexHeader(),
      'hashrate': 999,
      'circulatingNanos': 5 * kUnitsPerShe,
      'bits': 12,
      'balance': 8,
      'owedPi': 3,
    });
    expect(poolOnly.usable, isFalse);
    expect(poolOnly.tip, 0);
    expect(poolOnly.hashrate, isNull);
    expect(poolOnly.circulatingNanos, isNull);
    expect(poolOnly.bits, isNull);
    final node = chainPaintFromNodeStats({
      'height': 9,
      'header': _hexHeader(),
      'hashrate': 100,
      'circulatingNanos': 2 * kUnitsPerShe,
      'bits': 16,
      'magic': kBookMagic,
    });
    expect(node.usable, isTrue);
    expect(node.tip, 9);
    expect(node.hashrate, 100);
    expect(node.bits, 16);
    expect(node.circulatingNanos, 2 * kUnitsPerShe);
    expect(chainPaintFromNodeStats(null).usable, isFalse);
  });

  test('tip delta above 1 credits every node land in the gap', () {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    ledger.rememberDest(dest);
    ledger.rememberNodeChain(bodies: [
      for (final h in const [5, 6, 7]) _landBody(h, dest, she('1')),
    ]);
    ledger.applyTipHex(_hexHeader(), sealedHeight: 7);
    final lands = ledger.pendingTxs(id.address).where((t) => t.kind == 'blockfound').toList();
    expect(lands.map((t) => t.height).toSet(), {5, 6, 7});
    expect(lands.length, 3);
    expect(lands.map((t) => t.to).toSet(), {dest});
    expect(ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode), BigInt.zero);
    expect(ledger.honestLandMisses, containsAll([1, 2, 3, 4]));
    expect(ledger.honestLandMisses.contains(5), isFalse);
  });

  test('a hole in the node gap is an honest miss, not a pool fill', () {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    ledger.rememberDest(dest);
    ledger.rememberNodeChain(bodies: [
      _landBody(5, dest, she('1')),
      _landBody(7, dest, she('1')),
    ]);
    ledger.applyTipHex(_hexHeader(), sealedHeight: 7);
    final heights = ledger.pendingTxs(id.address).where((t) => t.kind == 'blockfound').map((t) => t.height).toSet();
    expect(heights, {5, 7});
    expect(ledger.honestLandMisses, contains(6));
    expect(ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode), BigInt.zero);
  });

  test('a land mined to another money dest stays on that dest', () {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    final other = encodeDestAddress(Uint8List.fromList(List.filled(20, 9)));
    expect(other, isNot(home));
    ledger.rememberDest(home);
    ledger.rememberDest(other);
    ledger.rememberNodeChain(bodies: [
      _landBody(3, other, she('1.25')),
    ]);
    ledger.applyTipHex(_hexHeader(), sealedHeight: 3);
    final rows = ledger.transactions.where((t) => t.kind == 'blockfound' || t.kind == 'mine').toList();
    expect(rows.single.to, other);
    expect(rows.single.height, 3);
    expect(rows.single.units, she('1.25'));
    expect(ledger.pendingTxs(other).single.to, other);
    expect(ledger.pendingTxs(id.address).any((t) => t.to == home && t.kind == 'blockfound'), isFalse);
  });

  test('pending admits height-less unconfirmed blockfound, coinbase, and mine', () {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    for (final kind in const ['blockfound', 'coinbase', 'mine']) {
      ledger.mergeChainTx(ShearTx(
        id: 'open-$kind',
        from: 'coinbase',
        to: dest,
        units: she('1'),
        kind: kind,
        confirmed: false,
      ));
    }
    final pending = ledger.pendingTxs(id.address);
    for (final kind in const ['blockfound', 'coinbase', 'mine']) {
      expect(
        pending.any((t) => (t.height ?? 0) < 1 && (t.kind == kind || t.kind == 'blockfound')),
        isTrue,
        reason: kind,
      );
    }
    expect(ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode), BigInt.zero);
  });

  test('Shearview lists a just-landed owner land and Spendable waits for 9', () async {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    ledger.rememberDest(dest);
    // The land is block 16, the verified tip (a pin sits at 11 or above).
    // anchor-ready depth (admit_v3 readyHeight; C-013): at 16 (a quantum boundary) 9 confirmations is ready.
    final chain = VerifiedChain(pinHeight: 16);
    await chain.verify(ledger, 16);
    ledger.rememberNodeChain(bodies: [_landBody(16, dest, she('1'))]);
    ledger.rememberNote(_coinbaseNote(dest, seedOf(id), kUnitsPerShe, 16));
    expect(ledger.confirmationsOf(16), 1);
    expect(ledger.shearviewTxs(id.address).any((t) => t.kind == 'blockfound' && t.height == 16), isTrue);
    expect(ledger.pendingTxs(id.address).any((t) => t.kind == 'blockfound' && t.height == 16), isTrue);
    expect(ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode), BigInt.zero);
    ledger.mergeChainTx(ShearTx(
      id: 'ahead',
      from: 'coinbase',
      to: dest,
      units: she('0.5'),
      kind: 'blockfound',
      height: 30,
      confirmed: false,
    ));
    expect(ledger.confirmationsOf(30), 0);
    expect(ledger.shearviewTxs(id.address).any((t) => t.height == 30), isTrue);
    // The header sync verifies 17..24: the land has 9 confirmations.
    await chain.verify(ledger, 24);
    expect(ledger.confirmationsOf(16), 9);
    expect(ledger.pendingTxs(id.address).where((t) => t.height == 16), isEmpty);
    expect(ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode), she('1'));
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('pool balance and owed-pi add neither a pending land nor spendable', () {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    ledger.rememberDest(dest);
    ledger.applyTipHex(_hexHeader(), sealedHeight: 4);
    // R01c (docs/R01c-DESIGN.md 5.1): the pool snapshot reader is gone; no pool balance, pending, incoming or owed figure reaches the book.
    // The tip move it carried (4 to 8) is chain data and stays.
    ledger.creditNodeLandsInGap(before: 4, tip: 8, extraDest: dest);
    ledger.settleTo(ledger.bookTip);
    expect(ledger.pendingTxs(id.address).where((t) => t.kind == 'blockfound' || t.kind == 'coinbase' || t.kind == 'mine'), isEmpty);
    expect(ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode), BigInt.zero);
    expect(ledger.honestLandMisses, [5, 6, 7, 8]);
  });

  test('Bare hydrate lists node compact lands when pool /blocks is 404', () async {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    ledger.rememberDest(dest);
    final header = _hexHeader();
    final poolHits = <String>[];
    final pool = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => pool.close(force: true));
    pool.listen((req) async {
      poolHits.add(req.uri.path);
      req.response.statusCode = 404;
      req.response.write('missing');
      await req.response.close();
    });
    final nodeHits = <String>[];
    final node = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => node.close(force: true));
    node.listen((req) async {
      nodeHits.add(req.uri.path);
      req.response.headers.contentType = ContentType.json;
      final path = req.uri.path;
      if (path == '/stats' || path == '/api/stats') {
        req.response.write(jsonEncode({
          'ok': true,
          'height': 3,
          'header': header,
          'magic': kBookMagic,
          'network': kBookMagic,
        }));
      } else if (path == '/headers' || path == '/api/explorer/headers') {
        final from = int.tryParse(req.uri.queryParameters['from'] ?? '') ?? 1;
        final to = int.tryParse(req.uri.queryParameters['to'] ?? '') ?? from;
        req.response.write(jsonEncode({
          'ok': true,
          'headers': [
            for (var h = from; h <= to && h <= 3; h++) {'height': h, 'header': header},
          ],
        }));
      } else if (path == '/header' || path == '/api/explorer/header') {
        req.response.write(jsonEncode({'ok': true, 'height': 1, 'header': header}));
      } else if (path == '/blocks' || path == '/compactblocks') {
        final from = int.tryParse(req.uri.queryParameters['from'] ?? '') ?? 1;
        final to = int.tryParse(req.uri.queryParameters['to'] ?? '') ?? 3;
        req.response.write(jsonEncode({
          'ok': true,
          'from': from,
          'to': to,
          'blocks': [
            for (var h = from; h <= to && h <= 3; h++) _landBody(h, dest, she('1')),
          ],
        }));
      } else if (path == '/jroot' || path == '/api/wallet/jroot' || path == '/fluxset') {
        req.response.write(jsonEncode({'ok': true, 'jroot': List.filled(64, '0').join()}));
      } else {
        req.response.statusCode = 404;
        req.response.write(jsonEncode({'ok': false}));
      }
      await req.response.close();
    });
    final sync = ShearReadSync(
      seeds: ['http://127.0.0.1:${node.port}'],
      http: _http(),
      jitter: Duration.zero,
    );
    sync.proofSink = ledger;
    sync.proofDest = dest;
    sync.proofDests = [dest];
    await sync.followTip();
    expect(nodeHits, contains('/blocks'));
    expect(poolHits, isEmpty);
    expect(sync.liveBase, 'http://127.0.0.1:${node.port}');
    final lands = ledger.pendingTxs(id.address).where((t) => t.kind == 'blockfound').map((t) => t.height).toSet();
    expect(lands, {1, 2, 3});
    expect(ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode), BigInt.zero);
    expect(poolHits.where((p) => p == '/blocks'), isEmpty);
  });
}
