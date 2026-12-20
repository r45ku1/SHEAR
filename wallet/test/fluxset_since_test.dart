// Red: an unknown or rewound fluxset cursor is the whole spent-tag set.
// The follow must send the cursor it was given, add only a delta, and
// replace its set when the answer says full. A node that ignores since
// and returns the whole list is that same full read.
import 'dart:typed_data';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ledger.dart';

const _fork = 'bb22bb22bb22bb22';
const _live = 'aa11aa11aa11aa11';
const _extra = 'cc33cc33cc33cc33';
// A cursor is a chain tip, "<height>.<block hash>"; the wallet keeps one only
// when it is the wallet's own checked tip, height and hash.
String _tip(int height, int byte) => '$height.${byte.toRadixString(16).padLeft(2, '0') * 32}';
final _cursor = _tip(7, 0xa1);
final _cur2 = _tip(8, 0xa2);
final _curA = _tip(9, 0xaa);
final _curB = _tip(9, 0xbb);
final _curC = _tip(10, 0xcc);

/// The headers behind those cursors, as checked by [ledger]; the one at
/// [tip] is the wallet's own verified tip (the first one named at a height).
void _know(ShearLedger ledger, {required int tip}) {
  for (final t in const [(7, 0xa1), (8, 0xa2), (9, 0xaa), (9, 0xbb), (10, 0xcc)]) {
    ledger.debugCheckedHeaderAt(t.$1, Uint8List.fromList(List<int>.filled(32, t.$2)), tip: t.$1 == tip);
  }
}

void main() {
  test('unknown or rewound fluxset cursor replaces the spent-tag set', () async {
    final uris = <Uri>[];
    var reads = 0;
    final server = await _serve((req) {
      final path = req.uri.path;
      if (path != '/fluxset' && path != '/api/wallet/fluxset') {
        return {'ok': true};
      }
      uris.add(req.uri);
      reads += 1;
      final since = req.uri.queryParameters['since'];
      if (reads == 1) {
        return {
          'ok': true,
          'full': true,
          'epoch': 1,
          'cursor': _cursor,
          'spendTags': [_live],
        };
      }
      if (reads == 2) {
        if (since == _cursor) {
          return {
            'ok': true,
            'epoch': 1,
            'cursor': _cursor,
            'spendTags': [_extra],
          };
        }
        return {
          'ok': true,
          'full': true,
          'epoch': 1,
          'cursor': _cursor,
          'spendTags': [_live, _extra],
        };
      }
      return {
        'ok': true,
        'full': true,
        'epoch': 2,
        'cursor': _cur2,
        'spendTags': [_extra],
      };
    });
    final client = ShearPoolClient(
      baseUrl: 'http://${server.address.host}:${server.port}',
    );
    final ledger = ShearLedger(pool: client)..followWorker = true;
    _know(ledger, tip: 7);
    ledger.rememberNote({'spendTag': _fork, 'kind': 'coin', 'commit': '01'});
    ledger.rememberNote({'spendTag': _live, 'kind': 'coin', 'commit': '02'});
    ledger.rememberNote({'spendTag': _extra, 'kind': 'coin', 'commit': '03'});
    await ledger.debugFollowSpentTags(const [_fork]);
    expect(_spent(ledger, _fork), isTrue, reason: 'setup marks the fork tag');
    expect(_spent(ledger, _live), isFalse);
    expect(_spent(ledger, _extra), isFalse);
    final misses = <String>[];
    try {
      await ledger.syncCreditsNanos('not-a-dest');
      if (_spent(ledger, _fork)) {
        misses.add('fork tag stayed spent after a full set');
      }
      if (!_spent(ledger, _live)) {
        misses.add('a tag in the full set was not spent');
      }
      await ledger.syncCreditsNanos('not-a-dest');
      final since = uris.length < 2 ? null : uris[1].queryParameters['since'];
      if (since != _cursor) {
        misses.add('in-place pass sent since=$since');
      }
      if (!_spent(ledger, _extra)) {
        misses.add('a tag added since the cursor was not spent');
      }
      if (!_spent(ledger, _live)) {
        misses.add('a delta cleared a tag the full set still held');
      }
      await ledger.syncCreditsNanos('not-a-dest');
      if (_spent(ledger, _live)) {
        misses.add('live tag stayed spent after a rewound full set');
      }
      if (_spent(ledger, _fork)) {
        misses.add('fork tag stayed spent after a rewound full set');
      }
      if (!_spent(ledger, _extra)) {
        misses.add('a tag in the rewound full set was not spent');
      }
    } finally {
      client.debugHttp.close(force: true);
      await server.close(force: true);
    }
    expect(
      misses,
      isEmpty,
      reason: misses.join('; ') +
          ' uris=' +
          uris.map((u) => '${u.path}?${u.query}').join(','),
    );
  });

  test('a node that ignores since is read as the full set', () async {
    final uris = <Uri>[];
    final server = await _serve((req) {
      if (req.uri.path == '/fluxset' || req.uri.path == '/api/wallet/fluxset') {
        uris.add(req.uri);
        return {'ok': true, 'spendTags': [_live]};
      }
      return {'ok': true};
    });
    final client = ShearPoolClient(
      baseUrl: 'http://${server.address.host}:${server.port}',
    );
    final ledger = ShearLedger(pool: client)..followWorker = true;
    _know(ledger, tip: 7);
    ledger.rememberNote({'spendTag': _fork, 'kind': 'coin', 'commit': '01'});
    ledger.rememberNote({'spendTag': _live, 'kind': 'coin', 'commit': '02'});
    await ledger.debugFollowSpentTags(const [_fork]);
    expect(_spent(ledger, _fork), isTrue, reason: 'setup marks the fork tag');
    final misses = <String>[];
    try {
      await ledger.syncCreditsNanos('not-a-dest');
      if (uris.isEmpty) misses.add('the follow never read fluxset');
      if (_spent(ledger, _fork)) {
        misses.add('fork tag stayed spent when the node ignored since');
      }
      if (!_spent(ledger, _live)) {
        misses.add('a tag in the ignored-since set was not spent');
      }
    } finally {
      client.debugHttp.close(force: true);
      await server.close(force: true);
    }
    expect(misses, isEmpty, reason: misses.join('; '));
  });
  test('a full replace un-spends through the one spent writer', () async {
    final server = await _serve((req) {
      if (req.uri.path == '/fluxset' || req.uri.path == '/api/wallet/fluxset') {
        return {
          'ok': true,
          'full': true,
          'epoch': 1,
          'cursor': _cursor,
          'spendTags': [_live],
        };
      }
      return {'ok': true};
    });
    final client = ShearPoolClient(
      baseUrl: 'http://${server.address.host}:${server.port}',
    );
    final ledger = ShearLedger(pool: client)..followWorker = true;
    _know(ledger, tip: 7);
    ledger.rememberNote({'spendTag': _fork, 'kind': 'coin', 'commit': '01'});
    ledger.rememberNote({'spendTag': _live, 'kind': 'coin', 'commit': '02'});
    await ledger.debugFollowSpentTags(const [_fork, _live]);
    expect(_spent(ledger, _fork), isTrue);
    expect(_spent(ledger, _live), isTrue);
    final before = ledger.sessionNoteRev;
    final misses = <String>[];
    try {
      await ledger.syncCreditsNanos('not-a-dest');
      if (_spent(ledger, _fork)) {
        misses.add('fork tag stayed spent after a full set');
      }
      if (!_spent(ledger, _live)) {
        misses.add('live tag was cleared by a set that still holds it');
      }
      if (ledger.sessionNoteRev <= before) {
        misses.add('un-spend left sessionNoteRev at $before');
      }
    } finally {
      client.debugHttp.close(force: true);
      await server.close(force: true);
    }
    expect(misses, isEmpty, reason: misses.join('; '));
  });


  test('a node change does not send the previous flux cursor', () async {
    final first = await _serve((req) {
      if (req.uri.path == '/fluxset' || req.uri.path == '/api/wallet/fluxset') {
        return {
          'ok': true,
          'full': true,
          'epoch': 1,
          'cursor': _curA,
          'spendTags': [_live],
        };
      }
      return {'ok': true};
    });
    final secondUris = <Uri>[];
    final second = await _serve((req) {
      if (req.uri.path == '/fluxset' || req.uri.path == '/api/wallet/fluxset') {
        secondUris.add(req.uri);
        if (req.uri.queryParameters['since'] == _curA) {
          return {
            'ok': true,
            'epoch': 1,
            'cursor': _curA,
            'spendTags': <String>[],
          };
        }
        return {
          'ok': true,
          'full': true,
          'epoch': 1,
          'cursor': _curB,
          'spendTags': [_extra],
        };
      }
      return {'ok': true};
    });
    final client = ShearPoolClient(
      baseUrl: 'http://${first.address.host}:${first.port}',
    );
    final ledger = ShearLedger(pool: client)..followWorker = true;
    _know(ledger, tip: 9);
    ledger.rememberNote({'spendTag': _live, 'kind': 'coin', 'commit': '02'});
    ledger.rememberNote({'spendTag': _extra, 'kind': 'coin', 'commit': '03'});
    final misses = <String>[];
    try {
      await ledger.syncCreditsNanos('not-a-dest');
      if (!_spent(ledger, _live)) misses.add('the first node full set was not applied');
      client.useOwnNode('http://${second.address.host}:${second.port}');
      await ledger.syncCreditsNanos('not-a-dest');
      if (secondUris.isEmpty) {
        misses.add('the follow never read the new node');
      } else if (secondUris.first.queryParameters['since'] == _curA) {
        misses.add('the new node was sent the previous cursor');
      }
      if (!_spent(ledger, _extra)) {
        misses.add('the new node full set was not applied');
      }
    } finally {
      client.debugHttp.close(force: true);
      await first.close(force: true);
      await second.close(force: true);
    }
    expect(misses, isEmpty, reason: misses.join('; '));
  });

  test('a full answer drops the cursor it replaced', () async {
    var reads = 0;
    final uris = <Uri>[];
    final server = await _serve((req) {
      if (req.uri.path != '/fluxset' && req.uri.path != '/api/wallet/fluxset') {
        return {'ok': true};
      }
      uris.add(req.uri);
      reads += 1;
      if (reads == 1) {
        return {
          'ok': true,
          'full': true,
          'epoch': 1,
          'cursor': _curA,
          'spendTags': [_live],
        };
      }
      if (reads == 2) {
        return {'ok': true, 'spendTags': [_extra]};
      }
      return {
        'ok': true,
        'full': true,
        'epoch': 3,
        'cursor': _curC,
        'spendTags': [_extra],
      };
    });
    final client = ShearPoolClient(
      baseUrl: 'http://${server.address.host}:${server.port}',
    );
    final ledger = ShearLedger(pool: client)..followWorker = true;
    _know(ledger, tip: 9);
    ledger.rememberNote({'spendTag': _live, 'kind': 'coin', 'commit': '02'});
    ledger.rememberNote({'spendTag': _extra, 'kind': 'coin', 'commit': '03'});
    final misses = <String>[];
    try {
      await ledger.syncCreditsNanos('not-a-dest');
      await ledger.syncCreditsNanos('not-a-dest');
      await ledger.syncCreditsNanos('not-a-dest');
      if (uris.length < 3) {
        misses.add('the follow read fluxset ${uris.length} times');
      } else if (uris[2].queryParameters['since'] == _curA) {
        misses.add('a full answer left the old cursor in place');
      }
      if (!_spent(ledger, _extra)) misses.add('the later full set was not applied');
      if (_spent(ledger, _live)) misses.add('a tag absent from the full answer stayed spent');
    } finally {
      client.debugHttp.close(force: true);
      await server.close(force: true);
    }
    expect(misses, isEmpty, reason: misses.join('; '));
  });

  // Round 12 (PA11-P3-2): the owner rule is that the wallet sends only its
  // own checked tip. A node that names any other header the wallet holds
  // checked (one of the last 16, the pin row) could pick an offset per
  // caller and have the wallet carry it to its next read.
  test('a cursor below the wallet\'s own tip is not kept', () async {
    final uris = <Uri>[];
    final server = await _serve((req) {
      if (req.uri.path != '/fluxset' && req.uri.path != '/api/wallet/fluxset') {
        return {'ok': true};
      }
      uris.add(req.uri);
      return {
        'ok': true,
        'full': true,
        'epoch': 1,
        'cursor': _curA,
        'spendTags': [_live],
      };
    });
    final client = ShearPoolClient(
      baseUrl: 'http://${server.address.host}:${server.port}',
    );
    final ledger = ShearLedger(pool: client)..followWorker = true;
    _know(ledger, tip: 10);
    ledger.rememberNote({'spendTag': _live, 'kind': 'coin', 'commit': '02'});
    try {
      expect(ledger.bookTip, 10);
      expect(ledger.debugTipCursor, _curC, reason: 'the wallet\'s own tip cursor');
      await ledger.syncCreditsNanos('not-a-dest');
      await ledger.syncCreditsNanos('not-a-dest');
      expect(uris.length, greaterThanOrEqualTo(2), reason: 'the follow read fluxset ${uris.length} times');
      expect(uris[1].queryParameters['since'], anyOf(isNull, ledger.debugTipCursor),
          reason: 'the wallet sent back a cursor the node chose below its own tip');
    } finally {
      client.debugHttp.close(force: true);
      await server.close(force: true);
    }
  });

}

bool _spent(ShearLedger ledger, String tag) {
  final rows = ledger.notes.where((n) => n['spendTag'] == tag).toList();
  if (rows.length != 1) return false;
  return rows.single['spent'] == true;
}

Future<HttpServer> _serve(
  Map<String, dynamic> Function(HttpRequest req) reply,
) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) async {
    try {
      final body = reply(req);
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode(body));
      await req.response.close();
    } catch (_) {
      req.response.statusCode = 500;
      await req.response.close();
    }
  });
  return server;
}
