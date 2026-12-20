// r46b FUX46b-3: a follow on the UI isolate parsed every fluxset page there:
// up to 16 MiB of JSON a page, and 64 hex chars a leaf row decoded into the
// leaf cache. Each page must be parsed (and its rows packed) off it.
//
// Its own file: the case needs a Flutter binding (the UI-isolate rule is
// hasFlutterBinding()), and TestWidgetsFlutterBinding answers every real
// HttpClient request 400 in the file that starts it. The node double here
// is a real loopback server; the wallet's client is made under the base
// HttpOverrides, so it is a real client. No other case with a node lives
// in this file.
//
// Red at the code before round 46b: debugNodeJsonIsolateRuns does not move
// on a fluxset read.
//
// r46c FUX P3-1 / WH46c-3: the packed rows themselves. decodeFluxPage lays
// each leaf as pub || commit, in set order, and the reader counts leaves
// (not bytes) against the size the page names. Mutants killed: the pub and
// commit offsets swapped in decodeFluxPage; `n += packed.length` in
// _FluxRead.take.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_read_sync.dart' show debugNodeJsonIsolateRuns, decodeFluxPage;

String _hex(List<int> raw) => raw.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

String _hashAt(int h) => _hex(sha256.convert(utf8.encode('off-ui-block:$h')).bytes);

List<int> _leafHalfBytes(String what, int h) => sha256.convert(utf8.encode('off-ui-$what:$h')).bytes;

String _leafHalf(String what, int h) => _hex(_leafHalfBytes(what, h));

/// The base overrides: HttpClient() under them is a real client.
class _RealHttp extends HttpOverrides {}

void main() {
  test('r46c FUX P3-1: decodeFluxPage packs each leaf as pub || commit, in set order, and leaves bad rows to the reader', () {
    final page = decodeFluxPage(jsonEncode({
      'ok': true,
      'from': 0,
      'n': 3,
      'pubs': [for (var h = 1; h <= 3; h++) _leafHalf('pub', h)],
      'commits': [for (var h = 1; h <= 3; h++) _leafHalf('commit', h)],
    }))!;
    final packed = page['leafBytes'];
    expect(packed, isA<Uint8List>(), reason: 'a page of 64-hex rows was not packed');
    expect(packed as Uint8List, [
      for (var h = 1; h <= 3; h++) ...[..._leafHalfBytes('pub', h), ..._leafHalfBytes('commit', h)],
    ], reason: 'a packed leaf is not pub || commit, 64 bytes a leaf, in set order');
    expect(page.containsKey('pubs') || page.containsKey('commits'), isFalse, reason: 'a packed page kept its hex rows');
    expect(page['n'], 3);

    // One row a digit short: nothing is packed, the reader refuses the rows.
    final short = _leafHalf('commit', 2).substring(1);
    final bad = decodeFluxPage(jsonEncode({
      'ok': true,
      'pubs': [_leafHalf('pub', 1), _leafHalf('pub', 2)],
      'commits': [_leafHalf('commit', 1), short],
    }))!;
    expect(bad.containsKey('leafBytes'), isFalse, reason: 'a page with a 63-digit row was packed');
    expect(bad['pubs'], [_leafHalf('pub', 1), _leafHalf('pub', 2)]);
    expect(bad['commits'], [_leafHalf('commit', 1), short]);
  });

  testWidgets('r46b FUX46b-3: a follow on the UI isolate parses every fluxset page off it', (tester) async {
    await tester.runAsync(() async {
      const tip = 20;
      const perPage = 4;
      final tag = _hex(sha256.convert(utf8.encode('off-ui-tag:last-page')).bytes);
      final served = <Map<String, dynamic>>[];
      // One leaf a block; block 19 spends [tag]. Pages of [perPage] blocks,
      // as node/src/flux_page.js serves them.
      Map<String, dynamic> page(String? since) {
        var start = 1;
        var full = true;
        final m = since == null ? null : RegExp(r'^(\d{1,10})\.([0-9a-f]{64})$').firstMatch(since);
        if (m != null) {
          final h = int.parse(m[1]!);
          if (h >= 1 && h <= tip && _hashAt(h) == m[2]) {
            start = h + 1;
            full = false;
          }
        }
        final end = start + perPage - 1 < tip ? start + perPage - 1 : tip;
        final out = <String, dynamic>{
          'ok': true,
          'height': tip,
          'anchors': const <Object>[],
          'from': start - 1,
          'n': end,
          'pubs': [for (var h = start; h <= end; h++) _leafHalf('pub', h)],
          'commits': [for (var h = start; h <= end; h++) _leafHalf('commit', h)],
          'spendTags': [if (start <= 19 && 19 <= end) tag],
          if (full) 'full': true,
          'cursor': '$end.${_hashAt(end)}',
          'more': end < tip,
        };
        served.add(out);
        return out;
      }

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        final path = req.uri.path;
        final body = path == '/fluxset' || path == '/api/wallet/fluxset'
            ? page(req.uri.queryParameters['since'])
            : <String, dynamic>{'ok': true};
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(body));
        await req.response.close();
      });
      final http = HttpOverrides.runWithHttpOverrides(() => HttpClient(), _RealHttp());
      final client = ShearPoolClient(baseUrl: 'http://${server.address.host}:${server.port}', http: http);
      final ledger = ShearLedger(pool: client)..followWorker = true;
      ledger.rememberNote({'spendTag': tag, 'kind': 'coin', 'commit': '01'});
      for (var h = 1; h <= tip; h++) {
        ledger.debugCheckedHeaderAt(h, Uint8List.fromList([
          for (var i = 0; i < 64; i += 2) int.parse(_hashAt(h).substring(i, i + 2), radix: 16),
        ]), tip: h == tip);
      }
      // The production rule on the UI isolate (flutter_tester keeps crypto on
      // the caller unless told).
      debugScanOffUiInTests = true;
      // r46c FUX P3-1: the set sizes the leaf cache took (step fluxLeaves is
      // named only when a read's leaves were laid on the cache).
      final laid = <Object?>[];
      debugFollowStepSink = (step, micros, more) {
        if (step == 'fluxLeaves') laid.add(more['n']);
      };
      try {
        final before = debugNodeJsonIsolateRuns;
        await ledger.syncCreditsNanos('not-a-dest');
        expect(served.length, 5, reason: 'setup: the set came in five pages: ${served.length}');
        final rows = ledger.notes.where((n) => n['spendTag'] == tag).toList();
        expect(rows.length == 1 && rows.single['spent'] == true, isTrue, reason: 'setup: a tag on the last page was taken');
        expect(debugNodeJsonIsolateRuns - before, served.length,
            reason: 'fluxset pages were parsed (and their leaf rows decoded) on the UI isolate');
        expect(laid, [tip],
            reason: 'the packed pages were not laid on the leaf cache as $tip leaves, one a block: $laid');
      } finally {
        debugFollowStepSink = null;
        debugScanOffUiInTests = false;
        http.close(force: true);
        await server.close(force: true);
      }
    });
  });
}
