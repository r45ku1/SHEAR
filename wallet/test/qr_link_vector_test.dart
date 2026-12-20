// Shared vector: crypto/vectors/qr_link.json, made from crypto/qr/link.js (QR-DESIGN section 33)
// and checked there by crypto/qr_link_vectors.test.js. The wallet's end of the peer link (the
// initiator: the wallet dials, a node answers) given the same randomness sends the same bytes as
// link.js, byte for byte, reads the node's, renews its keys at the same places and refuses what
// link.js refuses, for the same reason. The X25519, HQC-1 and ChaCha20-Poly1305 work runs in the
// wallet's native library (crypto/native/qr/wallet); a test run names it with SHEAR_QR_WALLET_LIB.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha384;
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_link.dart';
import 'package:shear_wallet/qr/qr_suite.dart';

Map<String, dynamic> _vector() {
  for (final p in ['../crypto/vectors/qr_link.json', 'crypto/vectors/qr_link.json']) {
    final f = File(p);
    if (f.existsSync()) return jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
  }
  throw StateError('crypto/vectors/qr_link.json not found');
}

Uint8List _b(Object? h) {
  final s = h as String;
  final out = Uint8List(s.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(s.substring(2 * i, 2 * i + 2), radix: 16);
  }
  return out;
}

String _h(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

/// The vector's payload [n, s]: n bytes, byte i = (s + 13 i) & 0xff.
Uint8List _run(List<dynamic> spec) {
  final n = spec[0] as int, s = spec[1] as int;
  return Uint8List.fromList(List<int>.generate(n, (i) => (s + 13 * i) & 0xff));
}

Uint8List _cat(List<Uint8List> parts) {
  final out = BytesBuilder(copy: false);
  for (final p in parts) {
    out.add(p);
  }
  return out.toBytes();
}

Matcher _refused(String reason) => throwsA(isA<QrError>().having((e) => e.reason, 'reason', reason));

void main() {
  final v = _vector();
  final link = v['link'] as Map<String, dynamic>;
  final book = _b(v['book']);
  final sessions = (v['sessions'] as List).cast<Map<String, dynamic>>();

  QrLinkInitiator initiatorOf(Map<String, dynamic> s, {int? maxFrame}) {
    final o = (s['initiator'] as Map).cast<String, dynamic>();
    final r = (s['random'] as Map)['initiator'] as Map;
    return QrLinkInitiator(
      book: book,
      maxFrame: maxFrame ?? (o['maxFrame'] as int? ?? qrLinkMaxFrame),
      rekeyFrames: o['rekeyFrames'] as int? ?? qrLinkRekeyFrames,
      rekeyBytes: o['rekeyBytes'] as int? ?? qrLinkRekeyBytes,
      random: QrLinkRandom(_b(r['xSecret']), _b(r['hqcSeed'])),
    );
  }

  void expectWire(Uint8List got, Map<String, dynamic> wire, String what) {
    if (wire['hex'] != null) {
      expect(_h(got), wire['hex'], reason: what);
    } else {
      expect(got.length, wire['length'], reason: what);
      expect(sha384.convert(got).toString(), wire['sha384'], reason: what);
    }
  }

  test('the sizes and limits are link.js\'s', () {
    expect(_h(qrLinkMagic), link['magic']);
    expect(qrLinkVersion, link['version']);
    expect(qrLinkX25519At, link['x25519At']);
    expect(qrLinkHelloBytes, link['helloBytes']);
    expect(qrLinkReplyBytes, link['replyBytes']);
    expect(qrLinkConfirmBytes, link['confirmBytes']);
    expect(qrLinkMaxFrame, link['maxFrame']);
    expect(qrLinkMinBucket, link['minBucket']);
    expect(qrLinkRekeyFrames, link['rekeyFrames']);
    expect(qrLinkRekeyBytes, link['rekeyBytes']);
    expect(qrLinkHandshake.inMilliseconds, link['handshakeMs']);
    expect(qrLinkAckEvery.inMilliseconds, link['ackMs']);
    expect(qrLinkAckPerSec, link['ackPerSec']);
    expect(qrLinkAckBurst, link['ackBurst']);
  });

  test('a frame is padded to link.js\'s bucket, and sealed to its size; a size out of range is refused', () {
    for (final row in (v['buckets'] as List).cast<List<dynamic>>()) {
      expect(qrLinkBucket(row[0] as int), row[1], reason: 'bucket of ${row[0]}');
      expect(qrLinkSealedBytes(row[0] as int), row[2], reason: 'sealed size of ${row[0]}');
    }
    for (final n in (v['badSizes'] as List).cast<int>()) {
      expect(() => qrLinkBucket(n), _refused('qr_link_frame_size'), reason: 'size $n');
    }
  });

  test('the keys from two secrets and a handshake hash are link.js\'s, and a wrong length is refused', () {
    for (final k in (v['keys'] as List).cast<Map<String, dynamic>>()) {
      final got = qrLinkKeys(x25519: _b(k['x25519']), hqc: _b(k['hqc']), transcript: _b(k['transcript']));
      expect(_h(got.toResponder), k['toResponder']);
      expect(_h(got.toInitiator), k['toInitiator']);
      expect(_h(got.sessionId), k['sessionId']);
      got.wipe();
      expect(got.toResponder.every((b) => b == 0) && got.toInitiator.every((b) => b == 0) && got.sessionId.every((b) => b == 0), isTrue);
    }
    expect(() => qrLinkKeys(x25519: Uint8List(31), hqc: Uint8List(32), transcript: Uint8List(48)), _refused('qr_link_keys'));
    expect(() => qrLinkKeys(x25519: Uint8List(32), hqc: Uint8List(33), transcript: Uint8List(48)), _refused('qr_link_keys'));
    expect(() => qrLinkKeys(x25519: Uint8List(32), hqc: Uint8List(32), transcript: Uint8List(47)), _refused('qr_link_keys'));
  });

  for (final s in sessions) {
    test('session "${s['name']}": the same hello, confirmation, frames, acks and renewed keys as link.js', () {
      final rnd = (s['random'] as Map)['initiator'] as Map;
      final xSecret = _b(rnd['xSecret']);
      final hqcSeed = _b(rnd['hqcSeed']);
      final o = (s['initiator'] as Map).cast<String, dynamic>();
      final i = QrLinkInitiator(
        book: book,
        rekeyFrames: o['rekeyFrames'] as int? ?? qrLinkRekeyFrames,
        rekeyBytes: o['rekeyBytes'] as int? ?? qrLinkRekeyBytes,
        random: QrLinkRandom(xSecret, hqcSeed),
      );
      expect(i.isOpen, isFalse);
      expect(() => i.seal(Uint8List(1)), _refused('qr_link_state'));
      final hello = i.start();
      expect(_h(hello), s['hello']);
      expect(() => i.start(), _refused('qr_link_state'));
      // The HQC-1 seed is used once the hello is made, and wiped.
      expect(hqcSeed.every((b) => b == 0), isTrue, reason: 'the HQC-1 seed is wiped');
      expect(xSecret.every((b) => b == 0), isFalse);

      // The reply and the node's confirmation, cut at odd places.
      final back = _b(s['replyAndConfirm']);
      final send = <Uint8List>[];
      final cut = s == sessions.first ? 1 : 997;
      for (var at = 0; at < back.length; at += cut) {
        final out = i.feed(Uint8List.sublistView(back, at, at + cut > back.length ? back.length : at + cut));
        expect(out.frames, isEmpty);
        expect(out.fault, isNull);
        send.addAll(out.send);
      }
      expect(i.isOpen, isTrue);
      expect(_h(_cat(send)), s['confirm']);
      expect(_h(i.sessionId!), (s['parts'] as Map)['sessionId']);
      expect(xSecret.every((b) => b == 0), isTrue, reason: 'the X25519 secret is wiped');

      for (final (n, step) in (s['steps'] as List).cast<Map<String, dynamic>>().indexed) {
        final what = 'step $n';
        if (step['by'] == 'initiator') {
          final sealed = step['frame'] != null ? i.seal(_run(step['frame'] as List)) : i.sealAck(step['ack'] as int);
          expectWire(sealed, (step['wire'] as Map).cast<String, dynamic>(), what);
        } else {
          final out = i.feed(_b((step['wire'] as Map)['hex']));
          expect(out.send, isEmpty, reason: what);
          if (step['frame'] != null) {
            expect(out.frames.map(_h).toList(), [_h(_run(step['frame'] as List))], reason: what);
            expect(out.acks, isEmpty, reason: what);
          } else {
            expect(out.frames, isEmpty, reason: what);
            expect(out.acks, [step['ack']], reason: what);
          }
        }
        final want = ((step['rekeys'] as Map)['initiator'] as Map).cast<String, dynamic>();
        expect([i.rekeysOut, i.rekeysIn], [want['out'], want['in']], reason: what);
      }
      expect(i.pending, 0);
      i.close();
      expect(i.isOpen, isFalse);
      expect(() => i.seal(Uint8List(1)), _refused('qr_link_state'));
      expect(() => i.feed(Uint8List(1)), _refused('qr_link_closed'));
    });
  }

  test('the node\'s frames, cut anywhere on the way, come whole and in order', () {
    final s = sessions.first;
    final i = initiatorOf(s)..start();
    i.feed(_b(s['replyAndConfirm']));
    final steps = (s['steps'] as List).cast<Map<String, dynamic>>().where((t) => t['by'] == 'responder').toList();
    final all = _cat([for (final t in steps) _b((t['wire'] as Map)['hex'])]);
    final frames = <String>[];
    final acks = <int>[];
    for (var at = 0; at < all.length; at += 333) {
      final out = i.feed(Uint8List.sublistView(all, at, at + 333 > all.length ? all.length : at + 333));
      frames.addAll(out.frames.map(_h));
      acks.addAll(out.acks);
      expect(i.pending, lessThanOrEqualTo(qrLinkSealedBytes(1100)));
    }
    expect(frames, [for (final t in steps.where((t) => t['frame'] != null)) _h(_run(t['frame'] as List))]);
    expect(acks, [for (final t in steps.where((t) => t['ack'] != null)) t['ack']]);
  });

  test('a reply that was changed on the way is refused for link.js\'s reason, and the end is done', () {
    final s = sessions.first;
    final good = _b(s['replyAndConfirm']);
    for (final c in (v['bent'] as List).cast<Map<String, dynamic>>()) {
      var bytes = Uint8List.fromList(good);
      if (c['flip'] != null) bytes[(c['flip'] as List)[0] as int] ^= (c['flip'] as List)[1] as int;
      if (c['zero'] != null) bytes.fillRange((c['zero'] as List)[0] as int, (c['zero'] as List)[1] as int, 0);
      if (c['set'] != null) bytes.setAll((c['set'] as List)[0] as int, _b((c['set'] as List)[1]));
      if (c['append'] != null) bytes = _cat([bytes, _b(c['append'])]);
      final i = initiatorOf(s)..start();
      expect(() => i.feed(bytes), _refused(c['reason'] as String), reason: c['name'] as String);
      expect(i.isOpen, isFalse, reason: c['name'] as String);
      expect(() => i.feed(Uint8List(1)), _refused('qr_link_closed'), reason: c['name'] as String);
    }
  });

  test('frames above the end\'s bound: those before come, with the fault, and the end is done', () {
    final s = sessions.first;
    final bound = (v['bound'] as Map).cast<String, dynamic>();
    final i = initiatorOf(s, maxFrame: bound['maxFrame'] as int)..start();
    i.feed(_b(s['replyAndConfirm']));
    final all = _cat([
      for (final t in (s['steps'] as List).cast<Map<String, dynamic>>().where((t) => t['by'] == 'responder')) _b((t['wire'] as Map)['hex']),
    ]);
    final out = i.feed(all);
    expect(out.frames.map(_h).toList(), bound['frames']);
    expect(out.acks, bound['acks']);
    expect(out.fault?.reason, bound['fault']);
    expect(i.isOpen, isFalse);
    expect(() => i.feed(Uint8List(1)), _refused('qr_link_closed'));
    // With no frame before it, the fault is thrown.
    final j = initiatorOf(s, maxFrame: 1000)..start();
    j.feed(_b(s['replyAndConfirm']));
    final big = (s['steps'] as List).cast<Map<String, dynamic>>().firstWhere((t) => t['by'] == 'responder' && t['frame'] != null && ((t['frame'] as List)[0] as int) > 1000);
    final ahead = (s['steps'] as List).cast<Map<String, dynamic>>().takeWhile((t) => t != big).where((t) => t['by'] == 'responder');
    for (final t in ahead) {
      j.feed(_b((t['wire'] as Map)['hex']));
    }
    // Refused when its sealed length is in (20 bytes), before any of the frame is taken.
    expect(() => j.feed(_b((big['wire'] as Map)['hex']).sublist(0, 20)), _refused('qr_link_frame_size'));
  });

  test('options that make no link, and calls out of turn, are refused as link.js refuses them', () {
    expect(() => QrLinkInitiator(book: Uint8List(47)), _refused('qr_link'));
    expect(() => QrLinkInitiator(book: book, maxFrame: 0), _refused('qr_link'));
    expect(() => QrLinkInitiator(book: book, maxFrame: qrLinkMaxFrame + 1), _refused('qr_link'));
    expect(() => QrLinkInitiator(book: book, rekeyFrames: 0), _refused('qr_link'));
    expect(() => QrLinkInitiator(book: book, rekeyFrames: qrLinkRekeyFrames + 1), _refused('qr_link'));
    expect(() => QrLinkInitiator(book: book, rekeyBytes: qrLinkRekeyBytes + 1), _refused('qr_link'));
    expect(() => QrLinkInitiator(book: book, random: QrLinkRandom(Uint8List(31), Uint8List(32))), _refused('qr_link'));
    // Bytes before the hello: the end is done.
    final a = QrLinkInitiator(book: book);
    expect(() => a.feed(Uint8List(1)), _refused('qr_link_state'));
    expect(() => a.feed(Uint8List(1)), _refused('qr_link_closed'));
    // A fresh initiator draws its own keys: two hellos differ, and are hellos of this book.
    final h1 = QrLinkInitiator(book: book).start();
    final h2 = QrLinkInitiator(book: book).start();
    expect(h1.length, qrLinkHelloBytes);
    expect(_h(h1) == _h(h2), isFalse);
    expect(_h(h1.sublist(0, qrLinkX25519At)), _h(h2.sublist(0, qrLinkX25519At)));
    expect(_h(h1.sublist(12, 60)), v['book']);
    // An open end seals nothing above its bound, and no count an end cannot count to.
    final s = sessions.first;
    final i = initiatorOf(s, maxFrame: 5000)..start();
    i.feed(_b(s['replyAndConfirm']));
    expect(() => i.seal(Uint8List(5001)), _refused('qr_link_frame_size'));
    expect(() => i.sealAck(-1), _refused('qr_link_frame'));
    expect(() => i.sealAck(9007199254740992), _refused('qr_link_frame'));
    expect(i.seal(Uint8List(5000)).length, qrLinkSealedBytes(5000));
    expect(i.sealAck(1).length, qrLinkSealedBytes(0));
  });
}
