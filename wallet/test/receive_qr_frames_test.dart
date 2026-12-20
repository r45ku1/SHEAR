// The animated receive QR (Owner C-1273): a whole she1 pay code is 3,802 characters, which as one
// QR code is version 40 (177 x 177 modules), too dense for a phone camera to read off a screen.
// lib/receive_qr_frames.dart cuts it into small parts and puts them back together in any order.
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:qr/qr.dart';
import 'package:shear_wallet/qr/qr_pay_code.dart';
import 'package:shear_wallet/receive_qr_frames.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_qr.dart';

Uint8List _bytes(int n, Random r) => Uint8List.fromList(List<int>.generate(n, (_) => r.nextInt(256)));

/// A whole pay code made by the wallet's own pay code maker (qrEncodePayCode) from seeded bytes.
String payCode(int seed) {
  final r = Random(seed);
  return qrEncodePayCode(QrPayCode(addr: _bytes(48, r), d: _bytes(48, r), xPublic: _bytes(32, r), hqcPublic: _bytes(2241, r)));
}

/// [frame] with the character at [at] changed to another character of the same set.
String changed(String frame, int at) {
  final c = frame[at];
  final to = c == 'Q' ? 'P' : 'Q';
  return frame.substring(0, at) + to + frame.substring(at + 1);
}

const String _b32 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

/// The first [n] base32 characters (RFC 4648) of SHA-256 over [text], as the format documents.
String b32Sha(String text, int n) {
  final h = sha256.convert(utf8.encode(text)).bytes;
  final out = StringBuffer();
  var acc = 0, bits = 0;
  for (final b in h) {
    acc = (acc << 8) | b;
    bits += 8;
    while (bits >= 5 && out.length < n) {
      bits -= 5;
      out.write(_b32[(acc >> bits) & 31]);
    }
    acc &= (1 << bits) - 1;
    if (out.length >= n) break;
  }
  return out.toString();
}

/// [frame] with its part checksum made again over whatever it now holds: what a forger would do.
String forge(String frame) {
  final p = frame.split(':');
  return 'SHEQR:${p[1]}:${p[2]}:${b32Sha('SHEQR:${p[1]}:${p[2]}:${p[4]}', 4)}:${p[4]}';
}

final RegExp _alnum = RegExp(r'^[0-9A-Z $%*+\-./:]+$');

/// A picture of one QR code as a phone camera would get it off a screen: drawn [side] pixels
/// wide on a grey surround, scaled to [shot] pixels with smoothing, then blurred.
Uint8List _onScreenShot(QrCode qr, {required int side, required int shot}) {
  final modules = QrImage(qr);
  final n = modules.moduleCount;
  final px = side / (n + 8);
  final sym = img.Image(width: side, height: side);
  img.fill(sym, color: img.ColorRgb8(255, 255, 255));
  for (var y = 0; y < n; y++) {
    for (var x = 0; x < n; x++) {
      if (!modules.isDark(y, x)) continue;
      img.fillRect(sym,
          x1: ((x + 4) * px).round(), y1: ((y + 4) * px).round(), x2: ((x + 5) * px).round() - 1, y2: ((y + 5) * px).round() - 1, color: img.ColorRgb8(0, 0, 0));
    }
  }
  final canvas = img.Image(width: side + 80, height: side + 80);
  img.fill(canvas, color: img.ColorRgb8(90, 90, 90));
  img.compositeImage(canvas, sym, dstX: 40, dstY: 40);
  final scaled = img.copyResize(canvas, width: shot * (side + 80) ~/ side, interpolation: img.Interpolation.linear);
  return Uint8List.fromList(img.encodePng(img.gaussianBlur(scaled, radius: 1)));
}

void main() {
  final code = payCode(1);
  final other = payCode(2);

  test('a whole 3,802-character pay code is cut into 12 parts, each a version 11 QR code (61 x 61) at M in alphanumeric mode', () {
    expect(code.length, 3802, reason: 'a whole pay code from the wallet pay code maker');
    expect(qrPayCodeQr(code).typeNumber, 40, reason: 'the one-QR form is version 40, the dense code the phone cannot read');
    expect(qrPayCodeQr(code).moduleCount, 177);

    final frames = receiveQrFrames(code);
    expect(frames.length, 12);
    expect(kReceiveQrFrameVersion, 11);
    expect(kReceiveQrFrameModules, 61);
    expect(kReceiveQrFrameCapacity, 366);
    for (var i = 0; i < frames.length; i++) {
      final f = frames[i];
      expect(f.startsWith('SHEQR:${i + 1}/12:'), isTrue, reason: 'part ${i + 1} names its number and the count');
      expect(_alnum.hasMatch(f), isTrue, reason: 'part ${i + 1} is all QR alphanumeric characters');
      expect(f.length, lessThanOrEqualTo(kReceiveQrFrameCapacity), reason: 'part ${i + 1} is ${f.length} characters');
      final qr = receiveQrFrameQr(f);
      expect(qr.typeNumber, 11);
      expect(qr.errorCorrectLevel, QrErrorCorrectLevel.M);
      expect(qr.moduleCount, 61);
      // The QR package's own capacity tables: a part that does not fit throws InputTooLongException.
      expect(QrImage(qr).moduleCount, 61);
    }
    // The 366 bound is the package's own: one more alphanumeric character does not fit version 11 at M.
    expect(QrImage(QrCode(11, QrErrorCorrectLevel.M)..addAlphaNumeric('A' * 366)).moduleCount, 61);
    expect(() => QrImage(QrCode(11, QrErrorCorrectLevel.M)..addAlphaNumeric('A' * 367)), throwsA(isA<InputTooLongException>()));
    // The documented checksums: T over the whole code in upper case, F over the part.
    for (final f in frames) {
      final p = f.split(':');
      expect(p.length, 5);
      expect(p[2], b32Sha(code.toUpperCase(), 8));
      expect(p[3], b32Sha('SHEQR:${p[1]}:${p[2]}:${p[4]}', 4));
    }
    // The parts together are the code in upper case, in order.
    expect(frames.map((f) => f.split(':')[4]).join(), code.toUpperCase());
  });

  test('parts read in any order, with repeats, give back the pay code; the count rises by one per new part', () {
    final frames = receiveQrFrames(code);
    final order = [...frames, ...frames.take(5)]..shuffle(Random(7));
    final a = ReceiveQrAssembler();
    String? got;
    final seen = <String>{};
    for (final f in order) {
      final before = a.have;
      final step = a.add(f);
      if (step.kind == ReceiveQrStepKind.done) {
        got = step.code;
        break;
      }
      if (seen.contains(f)) {
        expect(step.kind, ReceiveQrStepKind.duplicate);
        expect(a.have, before, reason: 'a repeat does not count');
      } else {
        expect(step.kind, ReceiveQrStepKind.part);
        expect(a.have, before + 1);
      }
      seen.add(f);
      expect(step.total, 12);
      expect(receiveQrProgressText(step), '${a.have} / 12');
    }
    expect(got, code, reason: 'the whole pay code, in its own lower case form');
    expect(qrDecodePayCode(got!).hqcPublic.length, 2241, reason: 'the wallet pay code parser takes it');
  });

  test('a part with one character changed is refused and the count does not move', () {
    final frames = receiveQrFrames(code);
    final a = ReceiveQrAssembler();
    expect(a.add(frames[0]).kind, ReceiveQrStepKind.part);
    expect(a.add(frames[1]).kind, ReceiveQrStepKind.part);
    expect(a.have, 2);
    final f = frames[2];
    // One character changed in the chunk, the part number, the code checksum and the part checksum.
    for (final at in [f.length - 1, f.length ~/ 2, 'SHEQR:'.length, 'SHEQR:3/12:'.length + 2, 'SHEQR:3/12:'.length + 9]) {
      final bad = changed(f, at);
      expect(bad, isNot(f));
      final step = a.add(bad);
      expect(step.kind, ReceiveQrStepKind.refused, reason: 'changed at $at: $bad');
      expect(a.have, 2, reason: 'the count does not move');
    }
    expect(a.add('SHEQR:3/12:${f.substring(11)}X').kind, ReceiveQrStepKind.refused, reason: 'a character added');
    expect(a.add('SHEQR:13/12:${f.substring(11)}').kind, ReceiveQrStepKind.refused, reason: 'a part number over the count');
    expect(a.have, 2);
    // A part rebuilt with a good part checksum over a changed chunk is caught by the whole-code
    // checksum when the set is complete: nothing is filled in and the set starts again.
    final forged = forge(changed(frames[3], frames[3].length - 3));
    expect(a.add(forged).kind, ReceiveQrStepKind.part);
    ReceiveQrStep last = a.add(frames[0]);
    for (final g in frames.skip(4)) {
      last = a.add(g);
    }
    last = a.add(frames[2]);
    expect(last.kind, ReceiveQrStepKind.refused, reason: 'the whole code does not match its checksum');
    expect(last.code, isNull);
    expect(a.have, 0, reason: 'the set starts again');
    String? got;
    for (final g in frames) {
      final s = a.add(g);
      if (s.kind == ReceiveQrStepKind.done) got = s.code;
    }
    expect(got, code);
  });

  test('parts of two codes mixed: a part of another code starts the count again, and the result is never a mix', () {
    final fa = receiveQrFrames(code);
    final fb = receiveQrFrames(other);
    final a = ReceiveQrAssembler();
    for (final f in fa.take(6)) {
      a.add(f);
    }
    expect(a.have, 6);
    final step = a.add(fb[0]);
    expect(step.kind, ReceiveQrStepKind.part);
    expect(step.restarted, isTrue, reason: 'the code in view is another one');
    expect(a.have, 1);
    final results = <String>[];
    final r = Random(11);
    // Interleaved parts of both codes, many times over: whatever completes is one of the two whole.
    final mixed = [for (var k = 0; k < 40; k++) ...[fa[r.nextInt(12)], fb[r.nextInt(12)]]];
    for (final f in mixed) {
      final s = a.add(f);
      if (s.kind == ReceiveQrStepKind.done) results.add(s.code!);
    }
    for (final got in results) {
      expect([code, other], contains(got));
    }
    // Then only the second code in view: it completes as the second code.
    String? got;
    for (final f in fb) {
      final s = a.add(f);
      if (s.kind == ReceiveQrStepKind.done) got = s.code;
    }
    expect(got, other);
  });

  test('a plain pay code in one QR is taken as today: as made, in upper case, after shear:', () {
    for (final raw in [code, code.toUpperCase(), 'shear:$code', '  $code\n']) {
      final s = ReceiveQrAssembler().add(raw);
      expect(s.kind, ReceiveQrStepKind.done, reason: raw.substring(0, 12));
      expect(s.code, code);
    }
    // A short receive code of the first chain is taken as parseReceiveQr takes it.
    final id = createIdentity(Uint8List.fromList(List<int>.generate(32, (i) => i * 7 + 1)));
    final s = ReceiveQrAssembler().add(id.paymentCodeFull);
    expect(s.kind, ReceiveQrStepKind.done);
    expect(s.code, parseReceiveQr(id.paymentCodeFull));
    // A short code is shown as one plain QR code, with no part header.
    expect(receiveQrFrames(id.paymentCodeFull), [id.paymentCodeFull]);
    // Not a code at all, or a pay code with a character changed: not taken, nothing counted.
    final a = ReceiveQrAssembler();
    for (final raw in ['hello', 'https://example.org', changed(code.toUpperCase(), 2000).toLowerCase(), '']) {
      expect(a.add(raw).kind, ReceiveQrStepKind.notOurs, reason: raw.length > 12 ? raw.substring(0, 12) : raw);
    }
    expect(a.have, 0);
    expect(a.total, isNull);
  });

  test('every part, drawn as shown, reads back from its picture to the pay code', () {
    final frames = receiveQrFrames(code);
    final a = ReceiveQrAssembler();
    String? got;
    for (final f in frames.reversed) {
      final png = encodeReceiveQrPng(f, qr: receiveQrFrameQr(f));
      expect(decodeQrImageText(png), f);
      final s = a.add(decodeQrImageText(png));
      if (s.kind == ReceiveQrStepKind.done) got = s.code;
    }
    expect(got, code);
  });

  test('at the same size on screen, every part reads from a scaled, blurred picture; the one-QR form does not', () {
    // 260 logical pixels shown, caught by the camera at 240 pixels across: the one-QR form has
    // 1.3 pixels a module, a part 3.5.
    expect(decodeQrImageText(_onScreenShot(qrPayCodeQr(code), side: 555, shot: 240)), isNull, reason: 'version 40 does not read at this size');
    for (final f in receiveQrFrames(code)) {
      expect(decodeQrImageText(_onScreenShot(receiveQrFrameQr(f), side: 552, shot: 240)), f);
    }
  });
}
