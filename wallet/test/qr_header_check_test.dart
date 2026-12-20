// How a light wallet checks the headers a node gives it (owner ruling PL-7 B), against the shared
// vector crypto/vectors/qr_headers.json made from the chain's own rules: the same verdict, reason
// and height as the node on every case. Then the work-check policy: every header's link, time and
// bits always; its work on the last 32 below the tip and on a secret 1-in-32 sample of the rest;
// none of it re-hashed when the node is on the wallet's own machine.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_header_check.dart';

Uint8List _b(Object? h) {
  final s = h as String;
  return Uint8List.fromList(List<int>.generate(s.length ~/ 2, (i) => int.parse(s.substring(2 * i, 2 * i + 2), radix: 16)));
}

String _h(Uint8List b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

QrChainPoint _point(Map<String, dynamic> p) => QrChainPoint(id: _b(p['id']), height: p['height'] as int, bits: p['bits'] as int, timeMs: BigInt.parse(p['timeMs'] as String));

Map<String, dynamic> _verdict(QrHeaderVerdict r) => r.ok ? {'ok': true, 'height': r.height} : {'ok': false, 'reason': r.reason, 'height': r.height};

/// A Random whose every draw is `value`.
class _Fixed implements Random {
  _Fixed(this.value);
  final int value;
  @override
  int nextInt(int max) => value % max;
  @override
  double nextDouble() => 0;
  @override
  bool nextBool() => false;
}

void main() {
  final v = jsonDecode(File('../crypto/vectors/qr_headers.json').readAsStringSync()) as Map<String, dynamic>;
  final genesis = _point(v['genesis'] as Map<String, dynamic>);
  final now = BigInt.parse(v['nowMs'] as String);
  final headers = (v['headers'] as List).map(_b).toList();
  final heightOf = {for (final (i, id) in (v['ids'] as List).indexed) id as String: i + 1};
  var hashed = <int>[];
  Uint8List? sha(Uint8List header) {
    hashed.add(heightOf[_h(qrHeaderId(header))] ?? 0);
    return Uint8List.fromList(c.sha256.convert(header).bytes);
  }

  test('the chain, every changed header and a run from the middle: the node\'s verdicts', () {
    expect(qrHeaderAheadMs.toString(), v['headerAheadMs']);
    expect(headers.map((h) => _h(qrHeaderId(h))).toList(), v['ids']);
    final run = QrHeaderRun(genesis);
    final whole = qrCheckHeaders(run, headers, genesis: genesis, nowMs: now, work: QrWorkPolicy.every(), hash: sha);
    expect(_verdict(whole), {'ok': true, 'height': headers.length});
    expect(run.work.toString(), v['work']);
    for (final k in (v['cases'] as List).cast<Map<String, dynamic>>()) {
      final r = qrCheckHeaders(QrHeaderRun(genesis), (k['headers'] as List).map(_b).toList(), genesis: genesis, nowMs: now, work: QrWorkPolicy.every(), hash: sha);
      expect(_verdict(r), k['verdict'], reason: k['name'] as String);
    }
    final m = v['middle'] as Map<String, dynamic>;
    final from = _point(m['from'] as Map<String, dynamic>);
    final mid = QrHeaderRun(from);
    final r = qrCheckHeaders(mid, headers.sublist(from.height), genesis: genesis, nowMs: now, work: QrWorkPolicy.every(), hash: sha);
    expect(r.ok, isTrue);
    expect(mid.length, m['count']);
    expect(mid.work.toString(), m['work']);
  });

  test('a run that fails in the middle keeps what held before it, and can go on', () {
    final run = QrHeaderRun(genesis);
    final bad = [...headers.sublist(0, 9), Uint8List.fromList(headers[9])..[4] ^= 1];
    final r = qrCheckHeaders(run, bad, genesis: genesis, nowMs: now, work: QrWorkPolicy.every(), hash: sha);
    expect(_verdict(r), {'ok': false, 'reason': 'header_prev', 'height': 10});
    expect(run.length, 9);
    expect(_h(run.tip.id), (v['ids'] as List)[8]);
    expect(qrCheckHeaders(run, headers.sublist(9), genesis: genesis, nowMs: now, work: QrWorkPolicy.every(), hash: sha).ok, isTrue);
    expect(run.work.toString(), v['work']);
  });

  test('the difficulty rule, block work and the work test', () {
    for (final k in (v['bitsCases'] as List).cast<Map<String, dynamic>>()) {
      final parent = QrChainPoint(id: Uint8List(48), height: k['height'] as int, bits: 0, timeMs: BigInt.parse(k['timeMs'] as String));
      expect(qrBitsAfter(genesis, parent), k['bits'], reason: '${k['height']} ${k['timeMs']}');
    }
    for (final k in (v['works'] as List).cast<Map<String, dynamic>>()) {
      expect(qrBlockWork(k['bits'] as int).toString(), k['work']);
    }
    for (final k in (v['meets'] as List).cast<Map<String, dynamic>>()) {
      expect(qrMeetsWork(_b(k['hash']), BigInt.parse(k['work'] as String)), k['meets']);
    }
  });

  test('work is re-hashed on the last 32 below the tip and on the sample; link, time and bits on all', () {
    final tip = headers.length;
    hashed = [];
    expect(qrCheckHeaders(QrHeaderRun(genesis), headers, genesis: genesis, nowMs: now, work: QrWorkPolicy.sample(tipHeight: tip, random: _Fixed(1)), hash: sha).ok, isTrue);
    expect(hashed, List<int>.generate(qrWorkRecent, (i) => tip - qrWorkRecent + 1 + i), reason: 'none of the older ones drawn');
    hashed = [];
    expect(qrCheckHeaders(QrHeaderRun(genesis), headers, genesis: genesis, nowMs: now, work: QrWorkPolicy.sample(tipHeight: tip, random: _Fixed(0)), hash: sha).ok, isTrue);
    expect(hashed, List<int>.generate(tip, (i) => i + 1), reason: 'every older one drawn');
    // An old header without its work is found only when it is drawn.
    final notEnough = (v['cases'] as List).cast<Map<String, dynamic>>().firstWhere((k) => k['name'] == 'not enough work');
    final at = notEnough['at'] as int;
    // Up to the changed header: the ones after it name the header it replaced.
    final list = (notEnough['headers'] as List).map(_b).toList().sublist(0, at);
    final farTip = at + qrWorkRecent + 100;
    expect(qrCheckHeaders(QrHeaderRun(genesis), list, genesis: genesis, nowMs: now, work: QrWorkPolicy.sample(tipHeight: farTip, random: _Fixed(0)), hash: sha).reason, 'block_work');
    expect(qrCheckHeaders(QrHeaderRun(genesis), list, genesis: genesis, nowMs: now, work: QrWorkPolicy.sample(tipHeight: farTip, random: _Fixed(1)), hash: sha).ok, isTrue);
    // Within the last 32 it is always found.
    expect(qrCheckHeaders(QrHeaderRun(genesis), list, genesis: genesis, nowMs: now, work: QrWorkPolicy.sample(tipHeight: at, random: _Fixed(1)), hash: sha).reason, 'block_work');
    // The rest of the rules hold whatever is drawn.
    final otherBits = (v['cases'] as List).cast<Map<String, dynamic>>().firstWhere((k) => k['name'] == 'other bits');
    expect(qrCheckHeaders(QrHeaderRun(genesis), (otherBits['headers'] as List).map(_b).toList(), genesis: genesis, nowMs: now, work: QrWorkPolicy.trustedNode(), hash: sha).reason, 'share_bits');
  });

  test('a node on the wallet\'s own machine is trusted for work; a failed hash is never a pass', () {
    hashed = [];
    expect(qrCheckHeaders(QrHeaderRun(genesis), headers, genesis: genesis, nowMs: now, work: QrWorkPolicy.trustedNode(), hash: sha).ok, isTrue);
    expect(hashed, isEmpty);
    final r = qrCheckHeaders(QrHeaderRun(genesis), headers, genesis: genesis, nowMs: now, work: QrWorkPolicy.every(), hash: (_) => null);
    expect(_verdict(r), {'ok': false, 'reason': 'pow_error', 'height': 1});
    expect(qrCheckHeaders(QrHeaderRun(genesis), headers, genesis: genesis, nowMs: now, work: QrWorkPolicy.every(), hash: (_) => Uint8List(32)).reason, 'pow_error');
  });

  test('the sample is drawn from the system\'s secure source unless a test gives one', () {
    expect(QrWorkPolicy.sample(tipHeight: 100).secure, isTrue);
    expect(QrWorkPolicy.sample(tipHeight: 100, random: _Fixed(0)).secure, isFalse);
    expect(qrWorkSampleOneIn, 32);
  });
}
