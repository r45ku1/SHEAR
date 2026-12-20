// A wallet's side of a Sentinel node's wallet service (R158, R161), against the shared vector
// crypto/vectors/qr_wallet_service.json made from the service itself: the same request bytes, the
// node's exact answers read strictly, and a session that reads whole ranges. Also the wire writer,
// which must write every value the node writes in its one form.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wire.dart';

Uint8List _b(Object? h) {
  final s = h as String;
  return Uint8List.fromList(List<int>.generate(s.length ~/ 2, (i) => int.parse(s.substring(2 * i, 2 * i + 2), radix: 16)));
}

String _h(Uint8List b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

Matcher _refused(String reason) => throwsA(isA<QrError>().having((e) => e.reason, 'reason', reason));

/// A node that answers each request with the vector's frames, or with frames a test gives.
class _Node implements QrWalletTransport {
  _Node(this.answers);
  final Map<String, List<Uint8List>> answers;
  final _in = StreamController<Uint8List>();
  final sent = <String>[];
  String? closedWith;

  @override
  Stream<Uint8List> get frames => _in.stream;

  @override
  void send(Uint8List frame) {
    sent.add(_h(frame));
    final a = answers[_h(frame)];
    if (a == null) return;
    scheduleMicrotask(() {
      for (final f in a) {
        _in.add(f);
      }
    });
  }

  @override
  void close(String reason) {
    closedWith ??= reason;
    _in.close();
  }
}

void main() {
  final v = jsonDecode(File('../crypto/vectors/qr_wallet_service.json').readAsStringSync()) as Map<String, dynamic>;
  final ex = {for (final x in (v['exchanges'] as List).cast<Map<String, dynamic>>()) x['name'] as String: x};
  List<Uint8List> answersOf(String name) => (ex[name]!['answers'] as List).map(_b).toList();
  final headers = (v['headers'] as List).map(_b).toList();
  Map<String, List<Uint8List>> all() => {for (final x in ex.values) x['request'] as String: (x['answers'] as List).map(_b).toList()};

  test('the wire writer writes every value the node wrote, in its one form', () {
    final scan = jsonDecode(File('../crypto/vectors/qr_scan.json').readAsStringSync()) as Map<String, dynamic>;
    final wires = [
      for (final x in ex.values) ...[x['request'] as String, ...(x['answers'] as List).cast<String>()],
      for (final b in (scan['blocks'] as List).cast<Map<String, dynamic>>()) b['served'] as String,
    ];
    for (final w in wires) {
      expect(_h(qrWireEncode(qrWireDecode(_b(w)))), w);
    }
    expect(_h(qrWireEncode({'b': 1, 'a': BigInt.from(2), 'c': Uint8List(0)})), _h(qrWireEncode({'a': BigInt.from(2), 'b': 1, 'c': Uint8List(0)})));
    for (final bad in <Object?>[1 << 53, -1, BigInt.from(-1), BigInt.one << 256, 1.5, {'': 1}, {'a_b': 1}, 'text']) {
      expect(() => qrWireEncode(bad), throwsA(isA<QrError>()), reason: '$bad');
    }
  });

  test('the requests are the bytes the node takes; a range not at 1 + 16k is not asked', () {
    expect(_h(qrWalletHello()), ex['hello']!['request']);
    expect(_h(qrWalletGetHeaders(1)), ex['headers of the first range']!['request']);
    expect(_h(qrWalletGetHeaders(49)), ex['headers past the tip']!['request']);
    expect(_h(qrWalletGetScan(17)), ex['scan of the second range']!['request']);
    for (final from in [0, 2, 16, -15]) {
      expect(() => qrWalletGetScan(from), _refused('qr_wallet_range'));
      expect(() => qrWalletGetHeaders(from), _refused('qr_wallet_range'));
    }
    expect(qrWalletRangeStart(1), 1);
    expect(qrWalletRangeStart(16), 1);
    expect(qrWalletRangeStart(17), 17);
    expect(qrWalletRangeStart(40), 33);
  });

  test('the answers are read strictly', () {
    final status = qrReadStatus(answersOf('hello').single);
    expect(status.height, headers.length);
    expect(status.range, 16);
    expect(status.start, BigInt.parse(v['genesisTimeMs'] as String));
    final got = qrReadHeaders(answersOf('headers of the second range').single, from: 17);
    expect(got.map(_h).toList(), headers.sublist(16, 32).map(_h).toList());
    expect(qrReadHeaders(answersOf('headers past the tip').single, from: 49), isEmpty);
    // Headers for another range, a status in their place, or more than a range: refused.
    expect(() => qrReadHeaders(answersOf('headers of the second range').single, from: 1), _refused('qr_wallet_answer'));
    expect(() => qrReadHeaders(answersOf('hello').single, from: 1), _refused('qr_wallet_answer'));
    final seventeen = qrWireEncode({'t': 4, 'from': 1, 'headers': [...headers.sublist(0, 17)]});
    expect(() => qrReadHeaders(seventeen, from: 1), _refused('qr_wallet_answer'));
    final short = qrWireEncode({'t': 4, 'from': 1, 'headers': [headers[0].sublist(0, 127)]});
    expect(() => qrReadHeaders(short, from: 1), _refused('qr_wallet_answer'));
    expect(() => qrReadStatus(Uint8List.fromList([0x68, 0x69])), _refused('qr_wallet_answer'));
    final extra = qrWireEncode({'t': 2, 'height': 3, 'range': 16, 'start': BigInt.from(5), 'x': 1});
    expect(() => qrReadStatus(extra), _refused('qr_wallet_answer'));
    // A status that does not say the chain's start (PL-11 B).
    expect(() => qrReadStatus(qrWireEncode({'t': 2, 'height': 3, 'range': 16})), _refused('qr_wallet_answer'));
  });

  test('a session asks, and reads a whole scan range in order', () async {
    final node = _Node(all());
    final s = QrWalletSession(node);
    expect((await s.hello()).height, headers.length);
    expect((await s.headers(33)).length, 8);
    final range = await s.scan(33);
    expect(range.map((b) => b.height), [for (var h = 33; h <= 40; h++) h]);
    expect(range.every((b) => b.served != null && b.reason == null), isTrue);
    expect(await s.scan(49), isEmpty);
    expect(node.closedWith, isNull);
    s.close();
    expect(node.closedWith, 'done');
  });

  test('a node that answers wrongly is hung up on with the reason', () async {
    final scan = answersOf('scan of the range at the tip');
    final cases = <String, List<Uint8List>>{
      'a block left out': [scan[0], ...scan.sublist(2)],
      'blocks out of order': [scan[1], scan[0], ...scan.sublist(2)],
      'an end that counts otherwise': [...scan.sublist(0, scan.length - 1), qrWireEncode({'t': 7, 'from': 33, 'count': 7})],
      'a block of another range': [answersOf('scan of the second range').first, ...scan.sublist(1)],
      'more blocks than a range holds': [...answersOf('scan of the first range').sublist(0, 16), answersOf('scan of the second range').first, qrWireEncode({'t': 7, 'from': 1, 'count': 17})],
      'a status in a scan': [answersOf('hello').single],
    };
    for (final c in cases.entries) {
      final from = c.key.startsWith('more') ? 1 : 33;
      final node = _Node({_h(qrWalletGetScan(from)): c.value});
      final s = QrWalletSession(node);
      await expectLater(s.scan(from), _refused('qr_wallet_answer'), reason: c.key);
      expect(node.closedWith, 'qr_wallet_answer', reason: c.key);
    }
    // A node that ends the link mid-range: the wallet is told, nothing half-read is kept.
    final node = _Node({_h(qrWalletGetScan(33)): scan.sublist(0, 3)});
    final s = QrWalletSession(node);
    final pending = s.scan(33);
    await Future<void>.delayed(Duration.zero);
    node.close('peer_closed');
    await expectLater(pending, _refused('qr_wallet_closed'));
  });
}
