// LAG-6 task 1 (owner answer 24 Nov: KEEP the wallet's own header check):
// the header check of block N runs on the long-lived hash isolate while the
// body of N is read, proven against N's merkle root and its notes opened into
// a cache that changes no ledger state. The block counts only from that cache,
// only after the header check passed and the roots match. A header that fails
// leaves nothing of N: no note, no history row, no Spendable change, no cursor.
//
// Short lane, no mining: real sealed notes on the test book
// (support/sealed_book.dart) and real checked headers over each body
// (support/scanned_book.dart BodyChain).
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_admit_ffi.dart' show debugEnforceRangeOffUi;
import 'package:shear_wallet/shear_hash.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_native_prove.dart' show nativeSealNote;
import 'package:shear_wallet/shear_note.dart';
import 'package:shear_wallet/shear_ristretto.dart';

import 'support/sealed_book.dart';
import 'support/scanned_book.dart';

/// The BodyChain's work floor (support/scanned_book.dart _bodyChainFloorBits).
const int _floorBits = 4 * 65536;

String _hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

/// A node double whose body read costs [bodySleepMs] of the caller's own
/// isolate (a blocking stand-in for the body's read, proof and scan), and
/// whose header at a height can be swapped for another.
class _Pool extends SealedNotePool {
  int bodySleepMs = 0;
  Uint8List? Function(int height)? headerSwap;

  @override
  Future<Map<String, dynamic>> wireBlock(int height, {Duration timeout = const Duration(seconds: 8)}) {
    if (bodySleepMs > 0) sleep(Duration(milliseconds: bodySleepMs));
    return super.wireBlock(height, timeout: timeout);
  }

  @override
  Future<Map<String, dynamic>> headerAt(int height, {Duration timeout = const Duration(seconds: 5)}) async {
    final swap = headerSwap?.call(height);
    if (swap != null) return <String, dynamic>{'height': height, 'header': _hex(swap)};
    return super.headerAt(height, timeout: timeout);
  }
}

class _Book {
  _Book(this.id, {required bool service}) {
    seed = seedOf(id);
    ledger = ShearLedger(pool: pool)..bindIdentity(id);
    ledger.headerHashService = service;
    pool.follow = ledger;
    ledger.spendSeed = seed;
    ledger.autoConsolidate = false;
    dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    ledger.pinTestBook();
    tip = ledger.bookTip;
    ledger.noteLiveHeight(tip);
    ledger.settleTo(tip);
    ledger.scanToTip();
  }

  final ShearIdentity id;
  final _Pool pool = _Pool();
  late final Uint8List seed;
  late final ShearLedger ledger;
  late final String dest;
  late int tip;

  Future<bool> follow(int hostTip) =>
      ledger.scanVerifiedBodies(restFrame: id.address, paymentCode: id.paymentCode, hostTip: hostTip);

  BigInt get spendable => ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode);
  BigInt get pending => ledger.pendingNanos(id.address, paymentCode: id.paymentCode);
}

Map<String, dynamic> _ownCoinbase(String dest, Uint8List seed, List<int> values) => <String, dynamic>{
      'coinbase': true,
      'vout': [
        for (final v in values)
          compactSealedVout(attachAdmitPub(
            nativeSealNote(v, dest20: hash20FromAddress(dest)!, kind: 'pot'),
            admitBase: pointFrom(admitBaseBytes(seed)),
          ))
            ..remove('address'),
      ],
    };

/// [good] with another nonce whose ShearHash misses the work floor: the same
/// parent, time, bits and merkle root, so its body still proves against it.
Uint8List _failingHeader(Uint8List good) {
  final h = Uint8List.fromList(good);
  for (var n = 1 << 20; n < (1 << 20) + 4096; n++) {
    shearSetNonce(h, n);
    final digest = shearHashV3(h);
    if (digest != null && !shearMeetsTarget(digest, _floorBits)) return Uint8List.fromList(h);
  }
  fail('no nonce misses the floor');
}

String _noteJson(Map<String, dynamic> n) => jsonEncode(n, toEncodable: (o) => o.toString());

void main() {
  tearDown(() {
    debugHeaderHashSleepMs = 0;
    debugHeaderHashServiceInTests = false;
    debugHeaderHashServiceSilent = false;
    debugResetHeaderHashService();
  });

  // Phone run, 5 Dec (profile build): the follow runs on the UI isolate
  // there, and the body read beside the check opened its notes on the caller.
  // The range proofs in that scan threw range_on_ui_isolate, as profile and
  // release do on the UI isolate. Debug and flutter_tester only assert, so no
  // desktop run saw it. A widget test has the Flutter binding (the UI
  // isolate); debugEnforceRangeOffUi holds it to the profile rule.
  testWidgets('a body read beside its check opens its own note off the UI isolate (profile range rule)', (tester) async {
    await tester.runAsync(() async {
      debugHeaderHashServiceInTests = true;
      final b = _Book(createIdentity(), service: true);
      final chain = BodyChain(tip: b.tip);
      b.pool.bodyChain = chain;
      b.tip += 1;
      chain.extendTo(b.tip);
      expect(await b.follow(b.tip), isTrue, reason: b.ledger.bodyScanError);

      // The block is sealed (the test's own prover) before the rule is on:
      // only the wallet's follow is held to it.
      b.tip += 1;
      chain.addRow(b.tip, _ownCoinbase(b.dest, b.seed, [100000007]));
      debugEnforceRangeOffUi = true;
      debugScanOffUiInTests = true;
      final offBefore = debugScanOffUiCount;
      try {
        expect(await b.follow(b.tip), isTrue, reason: b.ledger.bodyScanError);
        expect(b.ledger.bodyScanError, isNot(contains('range_on_ui_isolate')));
        expect(b.ledger.bookTip, b.tip);
        expect([for (final n in b.ledger.notes) if (n['height'] == b.tip) noteNanosExact(n)!.toInt()], [100000007]);
        expect(b.ledger.debugBodyAheadOpens, 1, reason: 'the own note was opened beside the check, off the UI isolate');
        expect(debugScanOffUiCount, greaterThan(offBefore), reason: 'the sealed scan left the UI isolate');
      } finally {
        debugEnforceRangeOffUi = false;
        debugScanOffUiInTests = false;
      }
    });
  });

  test('LAG-6 side-by-side: a follow of one block takes about the longer of its header check and its body, not their sum', () async {
    debugHeaderHashServiceInTests = true;
    final b = _Book(createIdentity(), service: true);
    final chain = BodyChain(tip: b.tip);
    b.pool.bodyChain = chain;
    // Warm: the first follow starts the hash isolate.
    b.tip += 1;
    chain.extendTo(b.tip);
    expect(await b.follow(b.tip), isTrue, reason: b.ledger.bodyScanError);
    expect(b.ledger.bookTip, b.tip);

    const headerMs = 800, bodyMs = 800;
    debugHeaderHashSleepMs = headerMs;
    b.pool.bodySleepMs = bodyMs;
    b.tip += 1;
    chain.addRow(b.tip, _ownCoinbase(b.dest, b.seed, [100000007]));
    final sw = Stopwatch()..start();
    expect(await b.follow(b.tip), isTrue, reason: b.ledger.bodyScanError);
    final ms = sw.elapsedMilliseconds;
    // ignore: avoid_print
    print('SIDE_BY_SIDE headerMs=$headerMs bodyMs=$bodyMs followMs=$ms');
    expect(b.ledger.bookTip, b.tip);
    expect(b.ledger.bodyScanTo, b.tip);
    expect([for (final n in b.ledger.notes) if (n['height'] == b.tip) noteNanosExact(n)!.toInt()], [100000007]);
    expect(b.pool.bodyReads.where((h) => h == b.tip), hasLength(1), reason: 'the body is read once');
    expect(b.ledger.debugBodyAheadOpens, 1, reason: 'the own note was opened beside the check');
    expect(debugHeaderHashServiceCalls, greaterThan(0), reason: 'the header hash ran on the hash isolate');
    // Side by side: the longer of the two plus the block's own work. In
    // series it is at least their sum (1600 ms).
    expect(ms, lessThan(headerMs + bodyMs - 300), reason: 'header check and body ran one after the other: $ms ms');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('LAG-6 side-by-side: a header that fails its check leaves no trace of its block, though its body was read beside the check', () async {
    debugHeaderHashServiceInTests = true;
    final b = _Book(createIdentity(), service: true);
    final chain = BodyChain(tip: b.tip);
    b.pool.bodyChain = chain;
    b.tip += 1;
    chain.extendTo(b.tip);
    expect(await b.follow(b.tip), isTrue, reason: b.ledger.bodyScanError);

    final n = b.tip + 1;
    chain.addRow(n, _ownCoinbase(b.dest, b.seed, [300000001, 300000002]));
    final bad = _failingHeader(chain.headerAt(n));
    b.pool.headerSwap = (h) => h == n ? bad : null;
    final notesBefore = [for (final x in b.ledger.notes) _noteJson(x)];
    final txsBefore = b.ledger.transactions.length;
    final spendableBefore = b.spendable;
    final pendingBefore = b.pending;
    final bookTipBefore = b.ledger.bookTip;
    final scanBefore = b.ledger.bodyScanTo;

    await b.follow(n);

    expect(b.pool.bodyReads, contains(n), reason: 'the body of N is read beside its header check');
    expect(b.ledger.bookTip, bookTipBefore, reason: 'the failed header is not on the checked chain');
    expect(b.ledger.bodyScanTo, scanBefore, reason: 'the body cursor does not move past a failed header');
    expect([for (final x in b.ledger.notes) _noteJson(x)], notesBefore, reason: 'no note of N, and no note changed');
    expect(b.ledger.transactions.length, txsBefore, reason: 'no history row of N');
    expect(b.spendable, spendableBefore, reason: 'Spendable takes nothing of N');
    expect(b.pending, pendingBefore, reason: 'Pending takes nothing of N');
    expect(b.ledger.debugBodyAheadHeld, 0, reason: 'the body read beside the failed check is dropped');

    // The honest header: N counts, from a fresh check.
    b.pool.headerSwap = null;
    expect(await b.follow(n), isTrue, reason: b.ledger.bodyScanError);
    expect(b.ledger.bookTip, n);
    expect(b.ledger.bodyScanTo, n);
    expect([for (final x in b.ledger.notes) if (x['height'] == n) noteNanosExact(x)!.toInt()]..sort(), [300000001, 300000002]);
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('LAG-6 side-by-side: the notes a block opens beside its check equal the notes it opens after the check', () async {
    final id = createIdentity();
    final side = _Book(id, service: true);
    final serial = _Book(id, service: false);
    expect(side.dest, serial.dest);
    final chain = BodyChain(tip: side.tip);
    side.pool.bodyChain = chain;
    serial.pool.bodyChain = chain;
    final n = side.tip + 1;
    chain.addRow(n, _ownCoinbase(side.dest, side.seed, [500000001, 500000002, 500000003]));
    chain.extendTo(n + 1);

    debugHeaderHashServiceInTests = false;
    expect(await serial.follow(n + 1), isTrue, reason: serial.ledger.bodyScanError);
    debugHeaderHashServiceInTests = true;
    expect(await side.follow(n + 1), isTrue, reason: side.ledger.bodyScanError);

    expect(side.ledger.bookTip, n + 1);
    expect(side.ledger.bodyScanTo, n + 1);
    final want = [for (final x in serial.ledger.notes) _noteJson(x)];
    expect(want.where((j) => j.contains('"height":$n')), hasLength(3));
    expect([for (final x in side.ledger.notes) _noteJson(x)], want, reason: 'the same notes, field for field');
    expect(side.spendable, serial.spendable);
    expect(side.pending, serial.pending);
    expect(side.ledger.transactions.length, serial.ledger.transactions.length);
    expect(side.ledger.debugBodyAheadOpens, 3, reason: 'each own note opened beside its check');
    expect(serial.ledger.debugBodyAheadOpens, 0);
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('LAG-6 side-by-side: a hash isolate that never answers costs one bounded wait, then the follow hashes inline and reaches the tip with the same headers', () async {
    debugHeaderHashServiceInTests = true;
    debugHeaderHashServiceSilent = true;
    final id = createIdentity();
    final side = _Book(id, service: true);
    final serial = _Book(id, service: false);
    final chain = BodyChain(tip: side.tip);
    side.pool.bodyChain = chain;
    serial.pool.bodyChain = chain;
    final n = side.tip + 1;
    chain.addRow(n, _ownCoinbase(side.dest, side.seed, [700000001]));
    chain.extendTo(n + 1);

    final sw = Stopwatch()..start();
    expect(await side.follow(n + 1), isTrue, reason: side.ledger.bodyScanError);
    final ms = sw.elapsedMilliseconds;
    // ignore: avoid_print
    print('HASH_SERVICE_SILENT followMs=$ms');
    expect(headerHashServiceBroken, isTrue, reason: 'the silent service is marked broken for this process');
    expect(side.ledger.bookTip, n + 1);
    expect(side.ledger.bodyScanTo, n + 1);
    expect(ms, lessThan(3000), reason: 'one bounded wait, under the 3 s cap: $ms ms');

    // The next block waits for nothing: the service is not asked again.
    final calls = debugHeaderHashServiceCalls;
    chain.extendTo(n + 2);
    final sw2 = Stopwatch()..start();
    expect(await side.follow(n + 2), isTrue, reason: side.ledger.bodyScanError);
    final ms2 = sw2.elapsedMilliseconds;
    expect(side.ledger.bookTip, n + 2);
    expect(debugHeaderHashServiceCalls, calls);
    expect(ms2, lessThan(1000), reason: 'no second wait: $ms2 ms');

    // The same headers, notes and figures as a follow that hashed inline.
    debugHeaderHashServiceInTests = false;
    expect(await serial.follow(n + 2), isTrue, reason: serial.ledger.bodyScanError);
    expect(side.ledger.debugCheckedHeaderHexes, serial.ledger.debugCheckedHeaderHexes);
    expect([for (final x in side.ledger.notes) _noteJson(x)], [for (final x in serial.ledger.notes) _noteJson(x)]);
    expect(side.spendable, serial.spendable);
    expect(side.pending, serial.pending);
  }, timeout: const Timeout(Duration(seconds: 60)));
}
