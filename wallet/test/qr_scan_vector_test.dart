// Shared vector: crypto/vectors/qr_scan.json, a regtest chain made by crypto/vectors/qr_scan.mjs
// with the chain's honest builders, read by crypto/qr/scan.js and checked by
// crypto/qr_scan_vectors.test.js. The wallet reads the same blocks from the same wire bytes as
// the chain (R158): each block's scan-only body, bound to its header, gives exactly the chain's
// notes, positions and note roots; a body that is not the block's own is refused for the chain's
// reason and leaves the wallet's tree as it was; and a note counts only where the chain holds it.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha384;
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_scan.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_tree.dart';
import 'package:shear_wallet/qr/qr_wire.dart';

Map<String, dynamic> _vector() {
  for (final p in ['../crypto/vectors/qr_scan.json', 'crypto/vectors/qr_scan.json']) {
    final f = File(p);
    if (f.existsSync()) return jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
  }
  throw StateError('crypto/vectors/qr_scan.json not found');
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

void main() {
  final v = _vector();
  final blocks = (v['blocks'] as List).cast<Map<String, dynamic>>();
  final refusals = (v['refusals'] as List).cast<Map<String, dynamic>>();

  test('every block of the chain read in order from its wire bytes: the chain\'s notes, positions and roots; every refusal for the chain\'s reason, the tree as it was', () {
    expect(blocks.length, greaterThan(50));
    expect(refusals.length, greaterThanOrEqualTo(5));
    final tree = QrNoteTree();
    final claims = QrNoteTree();
    var notesSeen = 0;
    var refused = 0;
    final kinds = <int>{};
    for (final b in blocks) {
      final height = b['height'] as int;
      for (final r in refusals.where((r) => r['before'] == height)) {
        final name = r['name'] as String;
        final size = tree.size;
        final root = _h(tree.root());
        final claimSize = claims.size;
        final claimRoot = _h(claims.root());
        expect(size, r['sizeBefore'], reason: name);
        expect(root, r['rootBefore'], reason: name);
        final got = qrScanBlock(_b(r['header']), qrWireDecode(_b(r['served'])), tree, claims);
        expect(got.ok, isFalse, reason: name);
        expect(got.reason, r['reason'], reason: name);
        expect(got.notes, isEmpty, reason: name);
        expect(got.credits, isEmpty, reason: name);
        expect(tree.size, size, reason: '$name: the tree is as it was');
        expect(_h(tree.root()), root, reason: '$name: the tree is as it was');
        expect(claims.size, claimSize, reason: '$name: the claim tree is as it was');
        expect(_h(claims.root()), claimRoot, reason: '$name: the claim tree is as it was');
        refused += 1;
      }
      expect(tree.size, b['sizeBefore'], reason: 'block $height');
      expect(claims.size, b['claimSizeBefore'], reason: 'block $height');
      final served = qrWireDecode(_b(b['served']));
      final items = ((served as Map)['body'] as Map)['items'] as List;
      expect(items.map((i) => (i as Map)['kind']).toList(), (b['kinds'] as List).cast<int>(), reason: 'block $height');
      kinds.addAll((b['kinds'] as List).cast<int>());
      final got = qrScanBlock(_b(b['header']), served, tree, claims);
      expect(got.reason, isNull, reason: 'block $height');
      expect(got.ok, isTrue, reason: 'block $height');
      final want = (b['notes'] as List).cast<Map<String, dynamic>>();
      expect(got.notes.length, want.length, reason: 'block $height');
      for (var i = 0; i < want.length; i++) {
        final n = got.notes[i];
        expect(n.at, want[i]['at'], reason: 'block $height note $i');
        expect(_h(n.cm), want[i]['cm'], reason: 'block $height note $i');
        expect(_h(sha384.convert(n.ct).bytes), want[i]['ctSha384'], reason: 'block $height note $i');
        expect(n.position, want[i]['position'], reason: 'block $height note $i');
      }
      notesSeen += want.length;
      expect(_h(tree.root()), b['rootAfter'], reason: 'block $height');
      final wantCredits = (b['credits'] as List).cast<Map<String, dynamic>>();
      expect(got.credits.length, wantCredits.length, reason: 'block $height credits');
      for (var i = 0; i < wantCredits.length; i++) {
        final c = got.credits[i];
        expect(_h(c.commitment), wantCredits[i]['commitment'], reason: 'block $height credit $i');
        expect(c.amount.toString(), wantCredits[i]['amount'], reason: 'block $height credit $i');
        expect(c.position, wantCredits[i]['position'], reason: 'block $height credit $i');
      }
      final wantNfs = (b['claimNullifiers'] as List).cast<String>();
      expect(got.claimNullifiers.map(_h).toList(), wantNfs, reason: 'block $height claim nullifiers');
      expect(_h(claims.root()), b['claimRootAfter'], reason: 'block $height claim root');
    }
    expect(refused, refusals.length, reason: 'every refusal was tried');
    expect(notesSeen, greaterThan(10));
    expect(kinds, (v['kinds'] as Map).values.cast<int>().toSet(), reason: 'every kind a scan-only body carries');
    final reasons = refusals.map((r) => (r['reason'] as String).split(':').first).toSet();
    expect(reasons, containsAll(<String>['scan_shape', 'scan_header', 'scan_body', 'scan_note_root', 'scan_claim_root']));
  });

  test('a block read twice is refused the second time, the tree as it was', () {
    final tree = QrNoteTree();
    final claims = QrNoteTree();
    final withNotes = blocks.firstWhere((b) => (b['notes'] as List).isNotEmpty);
    for (final b in blocks.takeWhile((b) => b != withNotes)) {
      expect(qrScanBlock(_b(b['header']), qrWireDecode(_b(b['served'])), tree, claims).ok, isTrue);
    }
    expect(qrScanBlock(_b(withNotes['header']), qrWireDecode(_b(withNotes['served'])), tree, claims).ok, isTrue);
    final size = tree.size;
    final claimSize = claims.size;
    final again = qrScanBlock(_b(withNotes['header']), qrWireDecode(_b(withNotes['served'])), tree, claims);
    expect(again.ok, isFalse);
    expect(again.reason, 'scan_note_root');
    expect(tree.size, size);
    expect(claims.size, claimSize);
  });

  test('wire bytes that are no value are refused, never guessed', () {
    final junk = (v['junk'] as List).cast<Map<String, dynamic>>();
    expect(junk.length, greaterThan(10));
    for (final j in junk) {
      expect(
        () => qrWireDecode(_b(j['wire'])),
        throwsA(isA<QrError>().having((e) => e.reason, 'reason', j['reason'])),
        reason: j['name'] as String,
      );
    }
  });

  test('a note the wallet opened counts only when it is the note whose commitment the chain holds', () {
    final c = v['noteCounts'] as Map<String, dynamic>;
    final cm = _b(c['cm']);
    for (final k in (c['cases'] as List).cast<Map<String, dynamic>>()) {
      final n = k['note'] as Map<String, dynamic>;
      expect(
        qrNoteCounts(cm, value: BigInt.parse(n['value'] as String), asset: _b(n['asset']), addr: _b(n['addr']), rho: _b(n['rho']), r: _b(n['r'])),
        k['counts'],
        reason: k['name'] as String,
      );
    }
    final real = ((c['cases'] as List).first as Map<String, dynamic>)['note'] as Map<String, dynamic>;
    expect(qrNoteCounts(cm, value: -BigInt.one, asset: _b(real['asset']), addr: _b(real['addr']), rho: _b(real['rho']), r: _b(real['r'])), isFalse, reason: 'a note that cannot be');
  });
}
