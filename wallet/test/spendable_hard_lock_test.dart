import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_checkpoint.dart';
import 'package:shear_wallet/shear_tip_tick.dart';
import 'package:shear_wallet/shear_v3_ffi.dart';
import 'package:shear_wallet/shear_closure.dart';
import 'package:shear_wallet/shear_eip712.dart';
import 'package:shear_wallet/shear_hash.dart';
import 'package:shear_wallet/shear_hash_v3.dart' as v3;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_levy.dart';
import 'package:shear_wallet/shear_native_prove.dart';
import 'package:shear_wallet/shear_note.dart';
import 'package:shear_wallet/shear_public_confirm.dart';
import 'package:shear_wallet/shear_read_open.dart';
import 'package:shear_wallet/shear_request_guard.dart' show kRemoteNodeWarning;
import 'package:shear_wallet/shear_reserve.dart' show vaultClaimLocks;
import 'package:shear_wallet/shear_ristretto.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_vault_reward.dart';

import 'support/flux_root.dart';
import 'support/spend_chain.dart';
import 'support/scanned_book.dart';
import 'support/she.dart';

/// Saved coin the old login painted before any read. 2.5 SHE, fully sealed.
const _savedNanos = 250000000000;

void main() {
  test(
    'spendableFigureReady is false until a read succeeds, failure first',
    () {
      final id = createIdentity();
      final ledger = ShearLedger()..bindIdentity(id);
      final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
      ledger.noteLiveHeight(40);
      ledger.settleTo(40);
      ledger.rememberNote(_coin(dest, nanos: _savedNanos, height: 1));
      ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
      expect(
        ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode),
        greaterThan(BigInt.zero),
      );
      expect(
        ledger.spendableFigureReady(id.address, paymentCode: id.paymentCode),
        isFalse,
      );
      ledger.noteSpendableReadFailed();
      expect(
        ledger.spendableFigureReady(id.address, paymentCode: id.paymentCode),
        isFalse,
      );
    },
  );

  test('dart ShearHash-v3 matches committed vectors byte for byte', () {
    final cases = <String, String>{
      _v3SelfHex(): _v3SelfDigest,
      _v3PatHeader: _v3PatDigest,
      _v3GenesisHeader: _v3GenesisDigest,
      _v3ChildHeader: _v3ChildDigest,
      _v3CkptHeader: _v3CkptDigest,
    };
    for (final entry in cases.entries) {
      final got = v3.shearHashV3(_hexBytes(entry.key));
      expect(got, isNotNull);
      expect(_hexOf(got!), entry.value);
    }
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('native ShearHash-v3 matches the JS vectors and reuses the key cache', () {
    final cold = Stopwatch()..start();
    final first = shearHashV3(_hexBytes(_v3CkptHeader));
    cold.stop();
    final warm = Stopwatch()..start();
    final second = shearHashV3(_hexBytes(_v3CkptHeader));
    warm.stop();
    // ignore: avoid_print
    print(
      'SHEAR_V3_MS cold=${cold.elapsedMilliseconds} warm=${warm.elapsedMilliseconds}',
    );
    expect(first, isNotNull);
    expect(_hexOf(first!), _v3CkptDigest);
    expect(_hexOf(second!), _v3CkptDigest);
    expect(warm.elapsedMilliseconds, lessThan(cold.elapsedMilliseconds));
    expect(cold.elapsedMilliseconds, lessThan(3000));
    final fresh = <int>[];
    for (final entry in {
      _v3SelfHex(): _v3SelfDigest,
      _v3PatHeader: _v3PatDigest,
      _v3GenesisHeader: _v3GenesisDigest,
      _v3ChildHeader: _v3ChildDigest,
    }.entries) {
      final sw = Stopwatch()..start();
      final got = shearHashV3(_hexBytes(entry.key));
      sw.stop();
      fresh.add(sw.elapsedMilliseconds);
      expect(_hexOf(got!), entry.value);
    }
    final mean = fresh.reduce((a, b) => a + b) / fresh.length;
    const headersPerDay = 960;
    // ignore: avoid_print
    print(
      'SHEAR_V3_NEWKEY_MS ${fresh.join(",")} mean=${mean.toStringAsFixed(1)} '
      'day=${(mean * headersPerDay / 1000).toStringAsFixed(0)}s '
      'week=${(mean * headersPerDay * 7 / 1000).toStringAsFixed(0)}s '
      'fortnight=${(mean * headersPerDay * 14 / 1000).toStringAsFixed(0)}s',
    );
    final quote = asertQuoteForHeight(
      anchorTimeMs: _v3GenesisMs,
      blockTimeMs: _v3ChildMs,
      blockHeight: 2,
      parentTimeMs: _v3GenesisMs,
    );
    expect(quote.packed, _v3ChildBits);
    expect(quote.eased, 918332);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('the release guard fails on an empty or old-form checkpoint pin', () {
    // The shipped pin is the new chain's (test/qr_release_checkpoint_test.dart). An empty pin
    // and this old-chain fixture (32-byte ids) are both refused by the release guard.
    const empty = CheckpointPin(
      network: 'testnet-v13',
      height: 0,
      hashHex: '',
      timeMs: 0,
      bits: 0,
      anchorHeight: 0,
      anchorTimeMs: 0,
      anchorBits: 0,
      priorTimesMs: <int>[],
    );
    expect(checkpointPinWellFormed(empty), isFalse);
    expect(releaseCheckpointReady(empty), isFalse);
    expect(() => requireReleaseCheckpoint(empty), throwsStateError);
    expect(releaseCheckpointMissing(), isFalse);
    expect(releaseCheckpointReady(_fixturePin()), isFalse);
    expect(() => requireReleaseCheckpoint(_fixturePin()), throwsStateError);
    expect(checkpointPinWellFormed(_fixturePin()), isTrue);
    expect(_fixturePin().anchorHeight, kConsensusAnchorHeight);
    expect(_fixturePin().anchorBits, kGenesisBitsPacked);
    expect(_fixturePin().anchorBits, kConsensusAnchorBits);
    final drifted = CheckpointPin(
      network: _fixturePin().network,
      height: _fixturePin().height,
      hashHex: _fixturePin().hashHex,
      timeMs: _fixturePin().timeMs,
      bits: _fixturePin().bits,
      anchorHeight: 19,
      anchorTimeMs: _fixturePin().anchorTimeMs,
      anchorBits: kGenesisBitsPacked,
      priorTimesMs: _fixturePin().priorTimesMs,
    );
    expect(checkpointPinWellFormed(drifted), isFalse);
    final wrongBits = CheckpointPin(
      network: _fixturePin().network,
      height: _fixturePin().height,
      hashHex: _fixturePin().hashHex,
      timeMs: _fixturePin().timeMs,
      bits: _fixturePin().bits,
      anchorHeight: 1,
      anchorTimeMs: _fixturePin().anchorTimeMs,
      anchorBits: 4 * 65536,
      priorTimesMs: _fixturePin().priorTimesMs,
    );
    expect(checkpointPinWellFormed(wrongBits), isFalse);
    final ignored = ShearLedger()..installCheckpoint(drifted);
    expect(ignored.bookTip, 0);
    expect(isPackedBits(65535), isFalse);
    expect(isPackedBits(kGenesisBitsPacked), isTrue);
    final quote = asertQuoteForHeight(
      anchorTimeMs: _fixturePin().anchorTimeMs,
      blockTimeMs: _v3CkptMs,
      blockHeight: 20,
      anchorHeight: 1,
      anchorBits: kGenesisBitsPacked,
      parentTimeMs: _v3GenesisMs,
    );
    expect(quote.packed, 4 * 65536);
    expect(unpackBits(quote.packed), kAsertLiveMinBits);
    expect(consensusBitsOk(quote.packed, quote), isTrue);
    expect(consensusBitsOk(1, quote), isFalse);
    expect(
      verifiedHeaderStorePath(r'C:\Shear\session.json'),
      r'C:\Shear\verified-headers.json',
    );
    expect(
      verifiedHeaderStorePath('/home/a/.shear/session.json'),
      '/home/a/.shear/verified-headers.json',
    );
    expect(
      shearV3BundledLibrary(operatingSystem: 'linux', exeDir: '/opt/shear'),
      '/opt/shear/lib/libshear_v3.so',
    );
    expect(
      shearV3BundledLibrary(operatingSystem: 'windows', exeDir: r'C:\Shear'),
      r'C:\Shear\shear_v3.dll',
    );
    expect(
      shearV3BundledLibrary(
        operatingSystem: 'macos',
        exeDir: '/App/Contents/MacOS',
      ),
      '/App/Contents/Frameworks/libshear_v3.dylib',
    );
  });

  test(
    'backfill from a fixture checkpoint gives depth without settleTo or FlyClient',
    () async {
      final id = createIdentity();
      final dir = Directory.systemTemp.createTempSync('shear-hdr-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final path = '${dir.path}/verified-headers.json';
      final ledger = ShearLedger()..bindIdentity(id);
      final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
      ledger.rememberNote(_coin(dest, nanos: kUnitsPerShe, height: 12));
      // A second coin an anchor holds from inclusion 17 (admit_v3 readyHeight):
      // the backfilled depth alone must make it Spendable. The coin at 12 is
      // ready only from inclusion 25, so at its 9th confirmation (tip 20) it
      // is Pending, not Spendable (C-013).
      ledger.rememberNote(_coin(dest, nanos: kUnitsPerShe, height: 4, salt: 7));
      ledger.noteLiveHeight(40);
      expect(ledger.bookTip, 0);
      expect(ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode), BigInt.zero);
      ledger.installCheckpoint(_fixturePin(), storePath: path);
      expect(ledger.bookTip, 19);
      expect(ledger.confirmationsOf(12), 8);
      expect(
        ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode),
        she('1'),
        reason: 'the backfilled depth makes the ready coin Spendable; the coin at 12 has eight confirmations',
      );
      ledger.noteVerifiedHeight(100);
      expect(ledger.bookTip, 19, reason: 'FlyClient does not set depth');
      final child = _hexBytes(_v3CkptHeader);
      final tip = await ledger.catchUpVerifiedChain(
        20,
        fetch: (from, to) async => [(height: 20, header: child)],
      );
      expect(tip, 20);
      expect(ledger.bookTip, 20);
      expect(ledger.confirmationsOf(12), 9);
      expect(ledger.spendReadyAt(12), isFalse, reason: 'nine deep, in no anchor until inclusion 25');
      expect(
        ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode),
        she('1'),
        reason: 'only the ready coin; the coin at 12 is Pending',
      );
      final resumed = ShearLedger()..bindIdentity(id);
      resumed.installCheckpoint(_fixturePin(), storePath: path);
      expect(resumed.bookTip, 20);
      final again = await resumed.catchUpVerifiedChain(
        20,
        fetch: (from, to) async => throw StateError('fetch'),
      );
      expect(again, 20);

      final pin = _hexBytes(_v3GenesisDigest);
      final broken = Uint8List.fromList(child);
      broken[4] ^= 0xff;
      final brokenBook = ShearLedger()..installCheckpoint(_fixturePin());
      brokenBook.applyTipHeader(broken, sealedHeight: 20);
      expect(brokenBook.bookTip, 19, reason: 'broken parent');

      final late = _linkedHeader(
        prev: pin,
        timestampMs: _v3GenesisMs + 26 * 60 * 60 * 1000,
        bits: 4 * 65536,
      );
      final lateBook = ShearLedger()..installCheckpoint(_fixturePin());
      lateBook.applyTipHeader(late, sealedHeight: 20);
      expect(lateBook.bookTip, 19, reason: '26h late');

      final futureBook = ShearLedger()
        ..installCheckpoint(_fixturePin())
        ..bindHeaderClock(_v3GenesisMs);
      futureBook.applyTipHeader(
        _linkedHeader(
          prev: pin,
          timestampMs: _v3GenesisMs + 60000,
          bits: 4 * 65536,
        ),
        sealedHeight: 20,
      );
      expect(futureBook.bookTip, 19, reason: 'future time');

      final low = Uint8List.fromList(child);
      low[108] = 1;
      low[109] = 0;
      low[110] = 0;
      low[111] = 0;
      final lowBook = ShearLedger()..installCheckpoint(_fixturePin());
      lowBook.applyTipHeader(low, sealedHeight: 20);
      expect(lowBook.bookTip, 19, reason: 'low bits');

      final wrong = CheckpointPin(
        network: _fixturePin().network,
        height: 19,
        hashHex: '11${_v3GenesisDigest.substring(2)}',
        timeMs: _v3GenesisMs,
        bits: 4 * 65536,
        anchorHeight: 1,
        anchorTimeMs: _fixturePin().anchorTimeMs,
        anchorBits: kGenesisBitsPacked,
        priorTimesMs: _fixturePin().priorTimesMs,
      );
      final wrongBook = ShearLedger()..installCheckpoint(wrong);
      wrongBook.applyTipHeader(child, sealedHeight: 20);
      expect(wrongBook.bookTip, 19, reason: 'wrong checkpoint');
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  testWidgets('a release build with no pin shows checkpoint missing', (
    tester,
  ) async {
    await tester.pumpWidget(const CheckpointMissingApp());
    expect(find.text('checkpoint missing'), findsOneWidget);
  });

  test('a timed-out tip tick stays busy until that pass finishes', () async {
    var busy = false;
    final gate = Completer<void>();
    var runs = 0;
    final stalled = runTipAccrualTick(
      busy: busy,
      setBusy: (v) => busy = v,
      timeout: const Duration(milliseconds: 40),
      work: () {
        runs++;
        return gate.future;
      },
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(busy, isTrue);
    expect(runs, 1);
    await runTipAccrualTick(
      busy: busy,
      setBusy: (v) => busy = v,
      work: () async {
        runs++;
      },
    );
    expect(runs, 1);
    gate.complete();
    await stalled;
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(busy, isFalse);
  });

  test(
    'one catch-up runs at a time and an unlinked file does not raise the tip',
    () async {
      final dir = Directory.systemTemp.createTempSync('shear-hdr-gap-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final path = '${dir.path}/verified-headers.json';
      final child = _hexBytes(_v3CkptHeader);
      final ledger = ShearLedger()
        ..installCheckpoint(_fixturePin(), storePath: path)
        ..bindHeaderClock(_v3CkptMs);
      var fetches = 0;
      final gate = Completer<void>();
      final entered = Completer<void>();
      final first = ledger.catchUpVerifiedChain(
        20,
        fetch: (from, to) async {
          fetches++;
          if (!entered.isCompleted) entered.complete();
          await gate.future;
          return [(height: 20, header: child)];
        },
      );
      await entered.future;
      final second = ledger.catchUpVerifiedChain(
        99,
        fetch: (from, to) async {
          fetches++;
          return [(height: 20, header: child)];
        },
      );
      gate.complete();
      final tips = await Future.wait([first, second]);
      expect(fetches, 1);
      expect(tips, [20, 20]);
      expect(ledger.bookTip, 20);

      const resumeTipMs = 1600005490000;
      final rows = <Map<String, Object>>[];
      Uint8List? prevId;
      for (var h = 69; h <= 79; h++) {
        final id = Uint8List.fromList(List<int>.filled(32, h == 79 ? 0x11 : h));
        final prev = prevId ?? Uint8List(32);
        final header = _linkedHeader(
          prev: prev,
          timestampMs: resumeTipMs - (80 - h) * 90000,
          bits: 4 * 65536,
        );
        rows.add({
          'h': h,
          't': resumeTipMs - (80 - h) * 90000,
          'hdr': _hexOf(header),
          'id': _hexOf(id),
        });
        prevId = id;
      }
      rows.add({
        'h': 80,
        't': resumeTipMs,
        'hdr': _v3ResumeHeader,
        'id': _v3ResumeDigest,
      });
      final gapPath = '${dir.path}/gap.json';
      File(gapPath).writeAsStringSync(
        jsonEncode({'v': 2, 'pin': _fixturePin().hashHex, 'rows': rows}),
      );
      final resumed = ShearLedger()
        ..bindIdentity(createIdentity())
        ..bindHeaderClock(resumeTipMs);
      resumed.installCheckpoint(_fixturePin(), storePath: gapPath);
      expect(resumed.bookTip, _fixturePin().height);
      expect(resumed.headerVerifyLine, isNull);
      expect(File(gapPath).existsSync(), isFalse);
      final behind = ShearLedger()
        ..installCheckpoint(_fixturePin())
        ..bindHeaderClock(_v3CkptMs);
      await behind.catchUpVerifiedChain(
        100,
        fetch: (from, to) async => [(height: 20, header: child)],
      );
      expect(behind.bookTip, 20);
      expect(behind.headerVerifyLine, 'Verifying headers 1/81');
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test('a one-block competing header does not erase confirmations', () async {
    final id = createIdentity();
    final ledger = ShearLedger()
      ..bindIdentity(id)
      ..bindHeaderClock(1600000180000)
      ..installCheckpoint(_fixturePin());
    final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    ledger.rememberNote(_coin(dest, nanos: kUnitsPerShe, height: 13));
    // A coin an anchor holds from inclusion 17: its Spendable figure shows the
    // depth the sibling must not erase. The coin at 13 is 9 deep at tip 21 but
    // ready only from inclusion 25, so it stays Pending (C-013).
    ledger.rememberNote(_coin(dest, nanos: kUnitsPerShe, height: 8, salt: 7));
    ledger.noteLiveHeight(40);
    final child = _hexBytes(_v3CkptHeader);
    final extend = _hexBytes(_v3ExtendHeader);
    final sibling = _hexBytes(_v3SiblingHeader);
    final tip = await ledger.catchUpVerifiedChain(
      21,
      fetch: (from, to) async => [
        (height: 20, header: child),
        (height: 21, header: extend),
      ],
    );
    expect(tip, 21);
    expect(ledger.confirmationsOf(13), 9);
    expect(
      ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode),
      she('1'),
      reason: 'the ready coin, at the depth the verified tip gives',
    );
    final held = await ledger.catchUpVerifiedChain(
      20,
      fetch: (from, to) async => [(height: 20, header: sibling)],
    );
    expect(held, 21);
    expect(ledger.bookTip, 21);
    expect(ledger.confirmationsOf(13), 9);
    expect(
      ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode),
      she('1'),
      reason: 'the ready coin, at the depth the verified tip gives',
    );
    var hinted = 0;
    ledger.noteHostReorg(<int>[20]);
    expect(ledger.bookTip, 21);
    final after = await ledger.catchUpVerifiedChain(
      21,
      fetch: (from, to) async {
        hinted++;
        expect(from, 20);
        return [(height: 20, header: sibling)];
      },
    );
    expect(hinted, 1);
    expect(after, 21);
    expect(ledger.bookTip, 21);
    expect(
      ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode),
      she('1'),
      reason: 'the ready coin, at the depth the verified tip gives',
    );
  }, timeout: const Timeout(Duration(minutes: 2)));

  test(
    'a chain longer than 17 headers resumes from the first saved row',
    () async {
      final id = createIdentity();
      final dir = Directory.systemTemp.createTempSync('shear-hdr-resume-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final path = '${dir.path}/verified-headers.json';
      const tip = 37;
      final mined = await _mineAbovePin(from: 20, to: tip);
      final ledger = ShearLedger()
        ..bindIdentity(id)
        ..bindHeaderClock(_lowBitsAt(tip))
        ..installCheckpoint(_fixturePin(), storePath: path);
      final reached = await ledger.catchUpVerifiedChain(
        tip,
        fetch: (from, to) => _headersFrom(mined, from, to),
      );
      expect(reached, tip);
      final saved = jsonDecode(File(path).readAsStringSync()) as Map;
      final rows = (saved['rows'] as List).cast<Map>();
      final first = (rows.first['h'] as num).toInt();
      expect(first, greaterThan(_fixturePin().height + 1));
      expect(rows.length, greaterThan(10));
      var fetches = 0;
      final resumed = ShearLedger()
        ..bindIdentity(id)
        ..bindHeaderClock(_lowBitsAt(tip));
      resumed.installCheckpoint(_fixturePin(), storePath: path);
      expect(resumed.bookTip, tip);
      final again = await resumed.catchUpVerifiedChain(
        tip,
        fetch: (from, to) async {
          fetches++;
          return _headersFrom(mined, from, to);
        },
      );
      expect(fetches, 0);
      expect(again, tip);
      expect(resumed.bookTip, tip);
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );

  test('an unverified competing header cannot wipe back to the pin', () async {
    final id = createIdentity();
    final dir = Directory.systemTemp.createTempSync('shear-hdr-wipe-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final path = '${dir.path}/verified-headers.json';
    const tip = 28;
    final mined = await _mineAbovePin(from: 20, to: tip);
    final ledger = ShearLedger()
      ..bindIdentity(id)
      ..bindHeaderClock(_lowBitsAt(tip))
      ..installCheckpoint(_fixturePin(), storePath: path);
    expect(
      await ledger.catchUpVerifiedChain(
        tip,
        fetch: (from, to) => _headersFrom(mined, from, to),
      ),
      tip,
    );
    final parent = shearHashV3(mined[22]!)!;
    final fake = _linkedHeader(
      prev: parent,
      timestampMs: _lowBitsAt(23),
      bits: 200 * 65536,
    );
    shearSetNonce(fake, 1);
    final held = await ledger.catchUpVerifiedChain(
      23,
      fetch: (from, to) async => [(height: 23, header: fake)],
    );
    expect(held, tip);
    expect(ledger.bookTip, tip);
    final saved = jsonDecode(File(path).readAsStringSync()) as Map;
    final rows = (saved['rows'] as List).cast<Map>();
    final top = rows.map((row) => (row['h'] as num).toInt()).reduce(max);
    expect(top, tip);
  }, timeout: const Timeout(Duration(minutes: 4)));

  test(
    'an equal-work one-block reorg is not stuck once the next header is heavier',
    () async {
      final id = createIdentity();
      final ledger = ShearLedger()
        ..bindIdentity(id)
        ..bindHeaderClock(_lowBitsAt(21))
        ..installCheckpoint(_fixturePin());
      final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
      ledger.rememberNote(_coin(dest, nanos: kUnitsPerShe, height: 12));
      // A coin an anchor holds from inclusion 17 shows the depth the reorg must
      // keep; the coin at 12 is 9 deep at tip 20 but ready only from inclusion
      // 25, so it stays Pending (admit_v3 readyHeight; C-013).
      ledger.rememberNote(_coin(dest, nanos: kUnitsPerShe, height: 8, salt: 7));
      ledger.noteLiveHeight(40);
      final honest = await _mineAbovePin(from: 20, to: 20);
      expect(
        await ledger.catchUpVerifiedChain(
          20,
          fetch: (from, to) => _headersFrom(honest, from, to),
        ),
        20,
      );
      expect(ledger.confirmationsOf(12), 9);
      expect(
        ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode),
        she('1'),
        reason: 'the ready coin, at the depth the verified tip gives',
      );
      final sibling = _mineLinked(
        prev: _hexBytes(_v3GenesisDigest),
        timestampMs: _lowBitsAt(20),
        salt: 3,
      );
      expect(sibling, isNotNull);
      final held = await ledger.catchUpVerifiedChain(
        20,
        fetch: (from, to) async => [(height: 20, header: sibling!)],
      );
      expect(held, 20);
      expect(ledger.bookTip, 20);
      expect(ledger.confirmationsOf(12), 9);
      final child = _mineLinked(
        prev: shearHashV3(sibling!)!,
        timestampMs: _lowBitsAt(21),
      );
      expect(child, isNotNull);
      final moved = await ledger.catchUpVerifiedChain(
        21,
        fetch: (from, to) async {
          final out = <({int height, Uint8List header})>[];
          for (var h = from; h <= to; h++) {
            if (h == 20) out.add((height: 20, header: sibling));
            if (h == 21) out.add((height: 21, header: child!));
          }
          return out;
        },
      );
      expect(moved, 21);
      expect(ledger.bookTip, 21);
      expect(ledger.confirmationsOf(12), greaterThanOrEqualTo(9));
      expect(
        ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode),
        she('1'),
        reason: 'the ready coin, at the depth the verified tip gives',
      );
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test('a heavier multi-block fork replaces the lighter tip', () async {
    final id = createIdentity();
    final ledger = ShearLedger()
      ..bindIdentity(id)
      ..bindHeaderClock(_lowBitsAt(22))
      ..installCheckpoint(_fixturePin());
    final honest = await _mineAbovePin(from: 20, to: 20);
    expect(
      await ledger.catchUpVerifiedChain(
        20,
        fetch: (from, to) => _headersFrom(honest, from, to),
      ),
      20,
    );
    final alt = await _mineAbovePin(from: 20, to: 22, salt: 9);
    final moved = await ledger.catchUpVerifiedChain(
      22,
      fetch: (from, to) => _headersFrom(alt, from, to),
    );
    expect(moved, 22);
    expect(ledger.bookTip, 22);
    expect(ledger.confirmationsOf(12), greaterThanOrEqualTo(9));
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('VS-R4-1: a confirmed fork switch strips the height of a note mined above the fork point; the clock reads the headers', () async {
    final id = createIdentity();
    final ledger = ShearLedger()
      ..bindIdentity(id)
      ..bindHeaderClock(_lowBitsAt(22))
      ..installCheckpoint(_fixturePin());
    final honest = await _mineAbovePin(from: 20, to: 20);
    expect(await ledger.catchUpVerifiedChain(20, fetch: (from, to) => _headersFrom(honest, from, to)), 20);
    final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    final commit = Uint8List.fromList(List<int>.generate(32, (i) => 77 + i));
    ledger.rememberNote(<String, dynamic>{'commit': commit, 'address': dest, 'dest': dest, 'kind': 'reward-claim', 'nanos': 1000, 'height': 20, 'verified': true, 'bodyProven': true});
    final alt = await _mineAbovePin(from: 20, to: 22, salt: 9);
    expect(await ledger.catchUpVerifiedChain(22, fetch: (from, to) => _headersFrom(alt, from, to)), 22);
    final row = ledger.notes.firstWhere((n) => n['kind'] == 'reward-claim');
    expect(row['height'], isNull, reason: 'block 20 of the lighter branch is gone');
    expect(ledger.tipTimeMs, _lowBitsAt(22), reason: 'the tip header\'s time');
    expect(ledger.chainGenesisMs, _fixturePin().anchorTimeMs, reason: 'the pin\'s genesis anchor');
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('WH F-N24: a confirmed switch leaves its fork point beside the header store until the adopting ledger applies it', () async {
    final id = createIdentity();
    final dir = Directory.systemTemp.createTempSync('shear-fork-point-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final store = '${dir.path}/verified-headers.json';
    final worker = ShearLedger()
      ..bindIdentity(id)
      ..bindHeaderClock(_lowBitsAt(22))
      ..installCheckpoint(_fixturePin())
      ..bindHeaderStore(store);
    final honest = await _mineAbovePin(from: 20, to: 20);
    expect(await worker.catchUpVerifiedChain(20, fetch: (from, to) => _headersFrom(honest, from, to)), 20);
    final alt = await _mineAbovePin(from: 20, to: 22, salt: 9);
    expect(await worker.catchUpVerifiedChain(22, fetch: (from, to) => _headersFrom(alt, from, to)), 22);
    final fp = readForkPoint(store);
    expect(fp?.at, 19, reason: 'the switch is on disk beside the saved headers');
    // The follow died before adopt: the next worker on the same store still reports the fork point.
    final next = ShearLedger()
      ..bindIdentity(id)
      ..installCheckpoint(_fixturePin())
      ..bindHeaderStore(store);
    final out = next.exportCreditFollow(restFrame: id.address, paymentCode: id.paymentCode, full: true);
    expect(out['reorgedAt'], 19);
    expect(out['reorgSeq'], fp!.seq);
    // Once adopted, the file goes (a newer reorg would keep it).
    clearForkPoint(store, fp.seq);
    expect(readForkPoint(store), isNull);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('R8 (VS-R7-1, WH F-N33, CA R7-1): the fork point stays on disk until the adopted state is durable; a newer one survives the mark', () async {
    final id = createIdentity();
    final dir = Directory.systemTemp.createTempSync('shear-fork-settle-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final store = '${dir.path}/verified-headers.json';
    writeForkPoint(store, 3, 19);
    final ui = ShearLedger()
      ..bindIdentity(id)
      ..bindHeaderStore(store);
    // The session write fails (locked, disk full): the reorg must not be lost.
    ui.durablePersist = () async => throw StateError('session_persist');
    await ui.settleAdoptedForkPoint(store, 3);
    expect(readForkPoint(store)?.at, 19, reason: 'not durable yet: the next start re-applies it');
    var wrote = 0;
    ui.durablePersist = () async {
      wrote += 1;
    };
    await ui.settleAdoptedForkPoint(store, 3);
    expect(wrote, 1, reason: 'the adopted state is written first');
    expect(readForkPoint(store), isNull, reason: 'applied and durable');
    expect(ui.exportCreditFollow(restFrame: id.address, paymentCode: id.paymentCode, full: true)['reorgedAt'], isNull,
        reason: 'the next worker is not told to strip again');
    // A worker confirmed a newer switch while the UI was settling seq 3.
    writeForkPoint(store, 4, 17);
    await ui.settleAdoptedForkPoint(store, 3);
    expect(readForkPoint(store)?.seq, 4, reason: 'the newer fork point is kept');
  });

  test('R8 (VS-R7-2): a confirmed switch strips above the lowest pending fork point, not only its own', () async {
    final id = createIdentity();
    final dir = Directory.systemTemp.createTempSync('shear-fork-lowest-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final store = '${dir.path}/verified-headers.json';
    writeForkPoint(store, 1, 15);
    final worker = ShearLedger()
      ..bindIdentity(id)
      ..bindHeaderClock(_lowBitsAt(22))
      ..installCheckpoint(_fixturePin())
      ..bindHeaderStore(store);
    final honest = await _mineAbovePin(from: 20, to: 20);
    expect(await worker.catchUpVerifiedChain(20, fetch: (from, to) => _headersFrom(honest, from, to)), 20);
    final dest = worker.homeDest(id.address, paymentCode: id.paymentCode);
    final commit = Uint8List.fromList(List<int>.generate(32, (i) => 91 + i));
    worker.rememberNote(<String, dynamic>{'commit': commit, 'address': dest, 'dest': dest, 'kind': 'reward-claim', 'nanos': 1000, 'height': 17, 'verified': true, 'bodyProven': true});
    final alt = await _mineAbovePin(from: 20, to: 22, salt: 9);
    expect(await worker.catchUpVerifiedChain(22, fetch: (from, to) => _headersFrom(alt, from, to)), 22);
    expect(readForkPoint(store)?.at, 15);
    final row = worker.notes.firstWhere((n) => n['kind'] == 'reward-claim');
    expect(row['height'], isNull, reason: 'height 17 is above the pending fork point 15');
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('R8 (WH F-N35): at login a pending fork point strips the saved rows above it before any follow', () {
    final id = createIdentity();
    final dir = Directory.systemTemp.createTempSync('shear-fork-login-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final store = '${dir.path}/verified-headers.json';
    writeForkPoint(store, 2, 19);
    final ui = ShearLedger()
      ..bindHeaderStore(store)
      ..bindIdentity(id);
    final dest = ui.homeDest(id.address, paymentCode: id.paymentCode);
    final commit = Uint8List.fromList(List<int>.generate(32, (i) => 33 + i));
    ui.rememberNote(<String, dynamic>{'commit': commit, 'address': dest, 'dest': dest, 'kind': 'reward-claim', 'nanos': 1000, 'height': 21, 'verified': true, 'bodyProven': true});
    ui.restoreBodyScan(required: false, scanTo: 22);
    ui.applyPendingForkPoint();
    expect(ui.notes.single['height'], isNull);
    expect(ui.bodyScanTo, lessThanOrEqualTo(19));
  });

  test('R8 (VS-R6-1): a read page block off the checked branch gives a claim note no height; the checked block does', () async {
    final seed = Uint8List.fromList(List<int>.generate(32, (i) => (i * 7 + 3) & 0xff));
    final id = createIdentity(seed);
    final ledger = ShearLedger()
      ..bindIdentity(id)
      ..bindHeaderClock(_lowBitsAt(22))
      ..installCheckpoint(_fixturePin());
    final honest = await _mineAbovePin(from: 20, to: 20);
    expect(await ledger.catchUpVerifiedChain(20, fetch: (from, to) => _headersFrom(honest, from, to)), 20);
    final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    const nanos = 5000;
    final note = attachAdmitPub(
      sealCoinbaseNote(nanos, dest20: hash20FromAddress(home)!, kind: 'pot'),
      spendSeed: seed,
      admitBase: admitPub(admitBaseScalar(seed)),
      v: BigInt.from(nanos),
    );
    final commit = Uint8List.fromList(note['commit'] as List<int>);
    ledger.rememberNote(<String, dynamic>{...note, 'address': home, 'dest': home, 'kind': 'reward-claim', 'nanos': nanos, 'verified': true});
    String hx(List<int> b) => b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();
    ReadBlockOpen open() => ReadBlockOpen(
          order: const [20],
          opened: [OpenedReadNote(height: 20, nanos: nanos, verified: true, commit: commit, dest: home)],
          unspendable: const [],
          catchingUp: false,
          deferredUntilSync: false,
          spendableNanos: nanos,
          ibd: false,
          liveTip: 20,
        );
    Map<String, dynamic> block(String hash) => {
          'height': 20,
          'hash': hash,
          'txs': [
            {'kind': 'send', 'vout': [{...compactSealedVout(note), 'valueProof': note['valueProof'], 'height': 20}]},
          ],
        };
    Map<String, dynamic> row() => ledger.notes.firstWhere((n) => n['commit'] is List && hx(n['commit'] as List<int>) == hx(commit));
    expect(row()['kind'], 'reward-claim');
    // A page of a replaced branch (or a host still on it).
    ledger.ingestReadOpen(open(), blocks: [block('ff' * 32)], dest: home);
    expect(row()['height'], isNull, reason: 'block 20 of that page is not the checked block 20');
    ledger.ingestReadOpen(open(), blocks: [block(hx(shearHashV3(honest[20]!)!))], dest: home);
    expect(row()['height'], 20, reason: 'the checked block gives it its height');
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('R8 (VS-R7-5c): a fork point written after this ledger bound the store is kept when a higher one comes', () async {
    final id = createIdentity();
    final dir = Directory.systemTemp.createTempSync('shear-fork-after-bind-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final store = '${dir.path}/verified-headers.json';
    final worker = ShearLedger()
      ..bindIdentity(id)
      ..bindHeaderClock(_lowBitsAt(22))
      ..installCheckpoint(_fixturePin())
      ..bindHeaderStore(store);
    final honest = await _mineAbovePin(from: 20, to: 20);
    expect(await worker.catchUpVerifiedChain(20, fetch: (from, to) => _headersFrom(honest, from, to)), 20);
    // Another follow on the same store saved a lower fork point meanwhile.
    writeForkPoint(store, 5, 12);
    final alt = await _mineAbovePin(from: 20, to: 22, salt: 9);
    expect(await worker.catchUpVerifiedChain(22, fetch: (from, to) => _headersFrom(alt, from, to)), 22);
    final fp = readForkPoint(store);
    expect(fp?.at, 12, reason: 'the lower fork point is kept');
    expect(fp!.seq, greaterThan(5));
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('R8 (VS-R7-4, CA R7-4): a held leaf row whose block is not the checked block is replaced by the checked page', () async {
    final id = createIdentity();
    final ledger = ShearLedger()
      ..bindIdentity(id)
      ..bindHeaderClock(_lowBitsAt(23))
      ..installCheckpoint(_fixturePin());
    final honest = await _mineAbovePin(from: 20, to: 20);
    expect(await ledger.catchUpVerifiedChain(20, fetch: (from, to) => _headersFrom(honest, from, to)), 20);
    final alt = await _mineAbovePin(from: 20, to: 22, salt: 9);
    expect(await ledger.catchUpVerifiedChain(21, fetch: (from, to) => _headersFrom(alt, from, to)), 21);
    String hx(List<int> b) => b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();
    final lockA = List<int>.generate(64, (i) => (i * 5 + 1) & 0xff);
    final lockB = List<int>.generate(64, (i) => (i * 7 + 2) & 0xff);
    // An old-branch page lands above the checked tip (no header checked at 22 yet).
    ledger.rememberNodeChain(bodies: [
      {'height': 22, 'hash': 'ee' * 32, 'txs': [{'kind': 'lock', 'vaultLockNote': hx(lockA)}]},
    ]);
    expect(await ledger.catchUpVerifiedChain(22, fetch: (from, to) => _headersFrom(alt, from, to)), 22);
    ledger.rememberNodeChain(bodies: [
      {'height': 22, 'hash': hx(shearHashV3(alt[22]!)!), 'txs': [{'kind': 'lock', 'vaultLockNote': hx(lockB)}]},
    ]);
    final leaves = ledger.vaultLeavesBefore(1 << 30).map(hx).toList();
    expect(leaves, contains(hx(lockB)));
    expect(leaves, isNot(contains(hx(lockA))));
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('R9 (VS-R8-1): a height a page gave from a block above the checked tip goes once the checked header there names another block', () async {
    final seed = Uint8List.fromList(List<int>.generate(32, (i) => (i * 11 + 5) & 0xff));
    final id = createIdentity(seed);
    final ledger = ShearLedger()
      ..bindIdentity(id)
      ..bindHeaderClock(_lowBitsAt(23))
      ..installCheckpoint(_fixturePin());
    final honest = await _mineAbovePin(from: 20, to: 20);
    expect(await ledger.catchUpVerifiedChain(20, fetch: (from, to) => _headersFrom(honest, from, to)), 20);
    final alt = await _mineAbovePin(from: 20, to: 22, salt: 9);
    expect(await ledger.catchUpVerifiedChain(21, fetch: (from, to) => _headersFrom(alt, from, to)), 21);
    final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    const nanos = 5000;
    Map<String, dynamic> claimNote() => attachAdmitPub(
          sealCoinbaseNote(nanos, dest20: hash20FromAddress(home)!, kind: 'pot'),
          spendSeed: seed,
          admitBase: admitPub(admitBaseScalar(seed)),
          v: BigInt.from(nanos),
        );
    String hx(List<int> b) => b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();
    void page(Map<String, dynamic> note, String hash) {
      final commit = Uint8List.fromList(note['commit'] as List<int>);
      ledger.rememberNote(<String, dynamic>{...note, 'address': home, 'dest': home, 'kind': 'reward-claim', 'nanos': nanos, 'verified': true});
      ledger.ingestReadOpen(
        ReadBlockOpen(
          order: const [22],
          opened: [OpenedReadNote(height: 22, nanos: nanos, verified: true, commit: commit, dest: home)],
          unspendable: const [],
          catchingUp: false,
          deferredUntilSync: false,
          spendableNanos: nanos,
          ibd: false,
          liveTip: 22,
        ),
        blocks: [
          {
            'height': 22,
            'hash': hash,
            'txs': [
              {'kind': 'send', 'vout': [{...compactSealedVout(note), 'valueProof': note['valueProof'], 'height': 22}]},
            ],
          },
        ],
        dest: home,
      );
    }
    Map<String, dynamic> row(Map<String, dynamic> note) =>
        ledger.notes.firstWhere((n) => n['commit'] is List && hx(n['commit'] as List<int>) == hx(note['commit'] as List<int>));
    // Branch A's block 22 lands before header 22 is checked; a true-label page too.
    final stale = claimNote();
    final honestPage = claimNote();
    final provenLater = claimNote();
    page(stale, 'ee' * 32);
    page(honestPage, hx(shearHashV3(alt[22]!)!));
    page(provenLater, 'ee' * 32);
    expect(row(stale)['height'], 22, reason: 'no checked header at 22 yet');
    // The body scan proves the third one at 22 (the same tx re-mined on the checked branch).
    ledger.rememberNote(<String, dynamic>{'commit': provenLater['commit'], 'height': 22, 'bodyProven': true});
    expect(await ledger.catchUpVerifiedChain(22, fetch: (from, to) => _headersFrom(alt, from, to)), 22);
    // The claim planner's read settles page heights itself (VS-R9-2).
    vaultClaimLocks(ledger);
    expect(row(provenLater)['height'], 22, reason: 'a proven row keeps its height (Supply S9-3)');
    expect(row(stale)['height'], isNull, reason: 'the checked block 22 is not the one the page named');
    expect(row(honestPage)['height'], 22, reason: 'the page that named the checked block keeps it');
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('R9 (Supply S8-1 kill): with body proof on, a page leaf never enters the frozen set, even before any scan', () {
    debugBodyProofShipped = true;
    addTearDown(() => debugBodyProofShipped = false);
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    expect(ledger.bodyProofRequired, isTrue);
    expect(ledger.bodyScanTo, 0);
    final forged = List<int>.generate(64, (i) => (i * 3 + 9) & 0xff);
    String hx(List<int> b) => b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();
    ledger.rememberNodeChain(bodies: [
      {'height': 20, 'txs': [{'kind': 'lock', 'vaultLockNote': hx(forged)}]},
    ]);
    expect(ledger.vaultLeavesBefore(1 << 30), isEmpty);
  });

  test('R9 (PROT P3-R8-1 kill): a restored proven range is exported again, to the session and the worker', () {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final leaf = List<int>.generate(64, (i) => (i * 5 + 3) & 0xff);
    String hx(List<int> b) => b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();
    ledger.restoreBodyScan(required: true, scanTo: 40, leaves: {
      '20': [hx(leaf)],
    });
    expect(ledger.bodyScanTo, 40);
    expect(ledger.exportProvenLeaves()?.keys, contains('20'));
    expect(ledger.creditFollowSpec(restFrame: id.address, paymentCode: id.paymentCode, full: true)['provenLeaves'], isNotNull);
  });

  test('R9 (PROT P3-R8-2): an empty unlabeled page leaves its height open; a page naming a wrong block never replaces a held row', () async {
    final id = createIdentity();
    final ledger = ShearLedger()
      ..bindIdentity(id)
      ..bindHeaderClock(_lowBitsAt(23))
      ..installCheckpoint(_fixturePin());
    final honest = await _mineAbovePin(from: 20, to: 20);
    expect(await ledger.catchUpVerifiedChain(20, fetch: (from, to) => _headersFrom(honest, from, to)), 20);
    final alt = await _mineAbovePin(from: 20, to: 22, salt: 9);
    expect(await ledger.catchUpVerifiedChain(21, fetch: (from, to) => _headersFrom(alt, from, to)), 21);
    String hx(List<int> b) => b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();
    final lockL = List<int>.generate(64, (i) => (i * 3 + 4) & 0xff);
    final lockA = List<int>.generate(64, (i) => (i * 5 + 6) & 0xff);
    final lockC = List<int>.generate(64, (i) => (i * 7 + 8) & 0xff);
    // An empty unlabeled page at 25, then a page with a lock there.
    ledger.rememberNodeChain(bodies: [
      {'height': 25, 'txs': <Object>[]},
    ]);
    ledger.rememberNodeChain(bodies: [
      {'height': 25, 'txs': [{'kind': 'lock', 'vaultLockNote': hx(lockL)}]},
    ]);
    expect(ledger.vaultLeavesBefore(1 << 30).map(hx), contains(hx(lockL)));
    // A held row from branch A at 22; the checked block 22 comes; a page naming a third block.
    ledger.rememberNodeChain(bodies: [
      {'height': 22, 'hash': 'ee' * 32, 'txs': [{'kind': 'lock', 'vaultLockNote': hx(lockA)}]},
    ]);
    expect(await ledger.catchUpVerifiedChain(22, fetch: (from, to) => _headersFrom(alt, from, to)), 22);
    ledger.rememberNodeChain(bodies: [
      {'height': 22, 'hash': 'dd' * 32, 'txs': [{'kind': 'lock', 'vaultLockNote': hx(lockC)}]},
    ]);
    expect(ledger.vaultLeavesBefore(1 << 30).map(hx), isNot(contains(hx(lockC))));
    // PROT P3-R9-1: an unlabeled page there replaces nothing either.
    final lockD = List<int>.generate(64, (i) => (i * 11 + 1) & 0xff);
    ledger.rememberNodeChain(bodies: [
      {'height': 22, 'txs': [{'kind': 'lock', 'vaultLockNote': hx(lockD)}]},
    ]);
    expect(ledger.vaultLeavesBefore(1 << 30).map(hx), isNot(contains(hx(lockD))));
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('R10 (CA R9-3): a fork point write that lost a race keeps the other writer\'s lower point; no shared temp file', () {
    final dir = Directory.systemTemp.createTempSync('shear-fork-race-');
    addTearDown(() {
      debugBetweenForkReadAndWrite = null;
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final store = '${dir.path}/verified-headers.json';
    File('$store.fork.tmp').writeAsStringSync('{"seq":9,"at":1}');
    // Another isolate saves a lower fork point between this writer's read and write.
    debugBetweenForkReadAndWrite = () {
      debugBetweenForkReadAndWrite = null;
      writeForkPoint(store, 5, 12);
    };
    writeForkPoint(store, 1, 30);
    expect(readForkPoint(store)?.at, 12, reason: 'the lower fork point is not overwritten');
    // Fork writes only append (no writer makes a fork temp file since round 10),
    // so a shared .fork.tmp can only be a killed round-8 write's orphan: cleared.
    expect(File('$store.fork.tmp').existsSync(), isFalse);
  });

  test('R10 (PROT P3-R9-2): a lock-free page that names the checked block holds its height against a later unlabeled page', () async {
    final id = createIdentity();
    final ledger = ShearLedger()
      ..bindIdentity(id)
      ..bindHeaderClock(_lowBitsAt(22))
      ..installCheckpoint(_fixturePin());
    final honest = await _mineAbovePin(from: 20, to: 20);
    expect(await ledger.catchUpVerifiedChain(20, fetch: (from, to) => _headersFrom(honest, from, to)), 20);
    String hx(List<int> b) => b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();
    final forged = List<int>.generate(64, (i) => (i * 9 + 2) & 0xff);
    ledger.rememberNodeChain(bodies: [
      {'height': 20, 'hash': hx(shearHashV3(honest[20]!)!), 'txs': <Object>[]},
    ]);
    ledger.rememberNodeChain(bodies: [
      {'height': 20, 'txs': [{'kind': 'lock', 'vaultLockNote': hx(forged)}]},
    ]);
    expect(ledger.vaultLeavesBefore(1 << 30).map(hx), isNot(contains(hx(forged))));
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('R10 (VS-R9-1, CA R9-2d): the worker carries the UI switch count it started from', () {
    final id = createIdentity();
    final ui = ShearLedger()..bindIdentity(id);
    ui.rollBackChainForTest(10);
    final spec = jsonDecode(jsonEncode(ui.creditFollowSpec(restFrame: id.address, paymentCode: id.paymentCode, full: true))) as Map<String, dynamic>;
    expect(spec['switchSeq'], 1);
    final w = newFollowWorkerLedger(null)..bindIdentity(id);
    w.installCreditFollow(spec);
    expect(w.exportCreditFollow(restFrame: id.address, paymentCode: id.paymentCode, full: true)['switchSeq'], 1);
  });

  test('R11 (VS-R10-1, PROT P3-R10-1): a torn last line in the fork log never swallows the next fork point', () {
    final dir = Directory.systemTemp.createTempSync('shear-fork-torn-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final store = '${dir.path}/verified-headers.json';
    // A kill or a full disk cut the last append short.
    File('$store.fork').writeAsStringSync('{"seq":3,"at":40}\n{"seq":4,"a');
    writeForkPoint(store, 1, 30);
    expect(readForkPoint(store)?.at, 30, reason: 'the whole new line is read');
  });

  test('R11 (CA R10-1): the UI and the worker never lose each other\'s fork point, whatever the append offset', () {
    final dir = Directory.systemTemp.createTempSync('shear-fork-two-');
    addTearDown(() {
      debugAfterForkOpen = null;
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final store = '${dir.path}/verified-headers.json';
    // The worker appends after the UI opened the file and before the UI writes.
    debugAfterForkOpen = () {
      debugAfterForkOpen = null;
      writeForkPoint(store, 5, 12, writer: 'worker');
    };
    writeForkPoint(store, 1, 30, writer: 'ui');
    expect(readForkPoint(store)?.at, 12, reason: 'the worker\'s lower point survives the UI write');
  });

  test('R11 (PA-R10-1, CA NIT): fork writes leave no temp file, and clear one an earlier kill left', () {
    final dir = Directory.systemTemp.createTempSync('shear-fork-temp-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final store = '${dir.path}/verified-headers.json';
    List<String> temps() => [
          for (final f in dir.listSync())
            if (f.path.endsWith('.tmp')) f.path,
        ];
    File('$store.fork.applied.111.222.tmp').writeAsStringSync('{"seq":1}');
    File('$store.fork.333.444.tmp').writeAsStringSync('{"seq":2,"at":5}');
    writeForkPoint(store, 1, 30);
    clearForkPoint(store, 1);
    expect(temps(), isEmpty, reason: 'orphans of killed writes are removed');
    // A write that cannot land (a directory at the marker path) leaves no temp either.
    final other = '${dir.path}/other-headers.json';
    Directory('$other.fork.applied').createSync();
    clearForkPoint(other, 1);
    expect(temps(), isEmpty);
  });

  test('R11 (PROT P3-R11-1, Supply S11-1): a worker\'s confirmed switch writes the worker fork file, a UI ledger\'s the UI one', () async {
    final id = createIdentity();
    final honest = await _mineAbovePin(from: 20, to: 20);
    final alt = await _mineAbovePin(from: 20, to: 22, salt: 9);
    for (final asWorker in [true, false]) {
      final dir = Directory.systemTemp.createTempSync('shear-fork-writer-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final store = '${dir.path}/verified-headers.json';
      final ledger = (asWorker ? newFollowWorkerLedger(null) : ShearLedger())
        ..bindIdentity(id)
        ..bindHeaderClock(_lowBitsAt(22))
        ..installCheckpoint(_fixturePin())
        ..bindHeaderStore(store);
      expect(await ledger.catchUpVerifiedChain(20, fetch: (from, to) => _headersFrom(honest, from, to)), 20);
      expect(await ledger.catchUpVerifiedChain(22, fetch: (from, to) => _headersFrom(alt, from, to)), 22);
      expect(File('$store.fork.worker').existsSync(), asWorker, reason: 'worker=$asWorker');
      expect(File('$store.fork.ui').existsSync(), !asWorker, reason: 'worker=$asWorker');
    }
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('R11 (PROT P3-R11-2, Supply S11-2): a fork write never removes the applied marker\'s temp file', () {
    final dir = Directory.systemTemp.createTempSync('shear-fork-applied-tmp-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final store = '${dir.path}/verified-headers.json';
    final live = File('$store.fork.applied.7.8.tmp')..writeAsStringSync('{"seq":3}');
    writeForkPoint(store, 1, 30, writer: 'worker');
    expect(live.existsSync(), isTrue, reason: 'the UI may be writing the applied marker right now');
  });

  test('PROT P3-R6-2: a read page never replaces the leaves already held for a height; a body above the checked tip still adds', () async {
    final id = createIdentity();
    final ledger = ShearLedger()
      ..bindIdentity(id)
      ..bindHeaderClock(_lowBitsAt(22))
      ..installCheckpoint(_fixturePin());
    final honest = await _mineAbovePin(from: 20, to: 20);
    expect(await ledger.catchUpVerifiedChain(20, fetch: (from, to) => _headersFrom(honest, from, to)), 20);
    final own = shearHashV3(honest[20]!)!;
    String hx(List<int> b) => b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();
    final lock = List<int>.generate(64, (i) => (i * 11 + 4) & 0xff);
    ledger.rememberNodeChain(bodies: [
      {'height': 20, 'txs': [{'kind': 'lock', 'vaultLockNote': hx(lock)}]},
    ]);
    // A seed serves the true block label with its txs emptied.
    ledger.rememberNodeChain(bodies: [
      {'height': 20, 'hash': hx(own), 'txs': <Object>[]},
    ]);
    expect(ledger.vaultLeavesBefore(1 << 30).map(hx), contains(hx(lock)), reason: 'the held leaf stays');
    // A new block above the checked tip (no header checked there yet) still adds its leaves.
    final fresh = List<int>.generate(64, (i) => (i * 13 + 6) & 0xff);
    ledger.rememberNodeChain(bodies: [
      {'height': 21, 'hash': 'ee' * 32, 'txs': [{'kind': 'lock', 'vaultLockNote': hx(fresh)}]},
    ]);
    expect(ledger.vaultLeavesBefore(1 << 30).map(hx), contains(hx(fresh)));
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('VS-R5-3: a body that is not the checked block at its height adds no frozen leaf', () async {
    final id = createIdentity();
    final ledger = ShearLedger()
      ..bindIdentity(id)
      ..bindHeaderClock(_lowBitsAt(22))
      ..installCheckpoint(_fixturePin());
    final honest = await _mineAbovePin(from: 20, to: 20);
    expect(await ledger.catchUpVerifiedChain(20, fetch: (from, to) => _headersFrom(honest, from, to)), 20);
    final own = shearHashV3(honest[20]!)!;
    String hx(List<int> b) => b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();
    final good = List<int>.generate(64, (i) => (i * 3 + 1) & 0xff);
    final stale = List<int>.generate(64, (i) => (i * 5 + 2) & 0xff);
    ledger.rememberNodeChain(bodies: [
      {'height': 20, 'hash': 'ff' * 32, 'txs': [{'kind': 'lock', 'vaultLockNote': hx(stale)}]},
    ]);
    expect(ledger.vaultLeavesBefore(1 << 30).map(hx), isNot(contains(hx(stale))), reason: 'an old-branch body at a checked height');
    ledger.rememberNodeChain(bodies: [
      {'height': 20, 'hash': hx(own), 'txs': [{'kind': 'lock', 'vaultLockNote': hx(good)}]},
    ]);
    expect(ledger.vaultLeavesBefore(1 << 30).map(hx), contains(hx(good)));
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('a fake trivial-bits chain is rejected before ShearHash', () async {
    final id = createIdentity();
    final ledger = ShearLedger()
      ..bindIdentity(id)
      ..bindHeaderClock(_lowBitsAt(24))
      ..installCheckpoint(_fixturePin());
    final honest = await _mineAbovePin(from: 20, to: 22);
    expect(
      await ledger.catchUpVerifiedChain(
        22,
        fetch: (from, to) => _headersFrom(honest, from, to),
      ),
      22,
    );
    final hashes = ledger.headerHashCount;
    final asked = <int>[];
    final fakeTip = _linkedHeader(
      prev: Uint8List(32),
      timestampMs: _lowBitsAt(23),
      bits: 65536,
    );
    final held = await ledger.catchUpVerifiedChain(
      23,
      fetch: (from, to) async {
        asked.add(from);
        final header = from == 23
            ? fakeTip
            : _linkedHeader(
                prev: Uint8List(32),
                timestampMs: _lowBitsAt(from),
                bits: 65536,
              );
        return [(height: from, header: header)];
      },
    );
    expect(held, 22);
    expect(ledger.bookTip, 22);
    expect(ledger.headerHashCount, hashes);
    expect(asked.where((h) => h < 22), isEmpty);
    expect(ledger.forkProofAttempts, 1);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test(
    'a heavier fork below the retained window survives a moving tip and an empty read',
    () async {
      const forkTip = 46;
      final id = createIdentity();
      final ledger = ShearLedger()
        ..bindIdentity(id)
        ..bindHeaderClock(_lowBitsAt(forkTip + 4))
        ..forkWalkCap = 8
        ..bindForkClock(1)
        ..installCheckpoint(_fixturePin());
      final main = await _mineAbovePin(from: 20, to: 36);
      expect(
        await ledger.catchUpVerifiedChain(
          36,
          fetch: (from, to) => _headersFrom(main, from, to),
        ),
        36,
      );
      expect(ledger.bookTip, 36);
      // A note mined on the lighter branch (VS-R5-4: the reorg through the below-window path).
      final noteDest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
      ledger.rememberNote(<String, dynamic>{'commit': Uint8List.fromList(List<int>.generate(32, (i) => 61 + i)), 'address': noteDest, 'dest': noteDest, 'kind': 'reward-claim', 'nanos': 1000, 'height': 30, 'verified': true});
      final fork = await _mineAbovePin(from: 20, to: forkTip, salt: 4);
      var emptied = false;
      var deadlineTripped = false;
      var hostTip = forkTip;
      var movedWhileBehind = false;
      const kPasses = 24;
      for (var pass = 0; pass < kPasses && ledger.bookTip < forkTip; pass++) {
        final previousTip = hostTip;
        if (ledger.bookTip <= 36) {
          hostTip = forkTip + pass;
        } else {
          hostTip = forkTip;
        }
        if (pass > 0 && ledger.bookTip <= 36 && hostTip > previousTip) {
          movedWhileBehind = true;
        }
        await ledger.catchUpVerifiedChain(
          hostTip,
          fetch: (from, to) async {
            if (!emptied && from < 37) {
              emptied = true;
              return <({int height, Uint8List header})>[];
            }
            if (emptied && !deadlineTripped && from < 37) {
              deadlineTripped = true;
              ledger.bindForkClock(
                1 + ledger.headerWalkDeadline.inMilliseconds,
              );
            }
            return _headersFrom(fork, from, to);
          },
        );
      }
      expect(emptied, isTrue);
      expect(deadlineTripped, isTrue);
      expect(movedWhileBehind, isTrue);
      expect(ledger.notes.firstWhere((n) => n['kind'] == 'reward-claim')['height'], isNull,
          reason: 'block 30 of the lighter branch is gone');
      expect(ledger.forkProofAttempts, greaterThan(2));
      expect(ledger.bookTip, forkTip);
    },
    timeout: const Timeout(Duration(minutes: 12)),
  );

  test('a digest cap smaller than the branch still switches', () async {
    const forkTip = 59;
    final id = createIdentity();
    final ledger = ShearLedger()
      ..bindIdentity(id)
      ..bindHeaderClock(_lowBitsAt(forkTip + 2))
      ..forkDigestCap = 16
      ..forkWalkCap = 24
      ..headerWalkDeadline = const Duration(hours: 1)
      ..bindForkClock(1)
      ..installCheckpoint(_fixturePin());
    final main = await _mineAbovePin(from: 20, to: 30);
    expect(
      await ledger.catchUpVerifiedChain(
        30,
        fetch: (from, to) => _headersFrom(main, from, to),
      ),
      30,
    );
    final fork = await _mineAbovePin(from: 20, to: forkTip, salt: 3);
    const passes = 12;
    for (var pass = 0; pass < passes && ledger.bookTip < forkTip; pass++) {
      await ledger.catchUpVerifiedChain(
        forkTip,
        fetch: (from, to) => _headersFrom(fork, from, to),
      );
    }
    expect(ledger.bookTip, forkTip);
  }, timeout: const Timeout(Duration(minutes: 10)));

  test('a failed fork proof backs off and then doubles the wait', () async {
    final id = createIdentity();
    final ledger = ShearLedger()
      ..bindIdentity(id)
      ..bindHeaderClock(_lowBitsAt(24))
      ..forkProofBackoff = const Duration(milliseconds: 1000)
      ..bindForkClock(50000)
      ..installCheckpoint(_fixturePin());
    final honest = await _mineAbovePin(from: 20, to: 22);
    expect(
      await ledger.catchUpVerifiedChain(
        22,
        fetch: (from, to) => _headersFrom(honest, from, to),
      ),
      22,
    );
    Future<void> offerFake() async {
      final fake = _linkedHeader(
        prev: Uint8List(32),
        timestampMs: _lowBitsAt(23),
        bits: 65536,
      );
      await ledger.catchUpVerifiedChain(
        23,
        fetch: (from, to) async => [(height: from, header: fake)],
      );
    }

    await offerFake();
    expect(ledger.forkProofAttempts, 1);
    expect(ledger.bookTip, 22);
    await offerFake();
    expect(ledger.forkProofAttempts, 1);
    ledger.bindForkClock(50999);
    await offerFake();
    expect(ledger.forkProofAttempts, 1);
    ledger.bindForkClock(51000);
    await offerFake();
    expect(ledger.forkProofAttempts, 2);
    ledger.bindForkClock(52999);
    await offerFake();
    expect(ledger.forkProofAttempts, 2);
    ledger.bindForkClock(53000);
    await offerFake();
    expect(ledger.forkProofAttempts, 3);
    expect(ledger.bookTip, 22);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('a light branch does not clear fork backoff', () async {
    final id = createIdentity();
    final ledger = ShearLedger()
      ..bindIdentity(id)
      ..bindHeaderClock(_lowBitsAt(30))
      ..forkProofBackoff = const Duration(milliseconds: 1000)
      ..bindForkClock(1000)
      ..installCheckpoint(_fixturePin());
    final honest = await _mineAbovePin(from: 20, to: 22);
    expect(
      await ledger.catchUpVerifiedChain(
        22,
        fetch: (from, to) => _headersFrom(honest, from, to),
      ),
      22,
    );
    Future<void> offerFake() {
      final fake = _linkedHeader(
        prev: Uint8List(32),
        timestampMs: _lowBitsAt(23),
        bits: 65536,
      );
      return ledger.catchUpVerifiedChain(
        23,
        fetch: (from, to) async => [(height: from, header: fake)],
      );
    }

    await offerFake();
    expect(ledger.forkProofAttempts, 1);
    ledger.bindForkClock(2000);
    final light = _linkedHeader(
      prev: _hexBytes(_v3GenesisDigest),
      timestampMs: _lowBitsAt(20),
      bits: 4 * 65536,
    );
    await ledger.catchUpVerifiedChain(
      20,
      fetch: (from, to) async => [(height: 20, header: light)],
    );
    expect(ledger.bookTip, 22);
    expect(ledger.forkProofAttempts, 2);
    await offerFake();
    expect(ledger.forkProofAttempts, 3);
    ledger.bindForkClock(3999);
    await offerFake();
    expect(ledger.forkProofAttempts, 3);
    expect(ledger.bookTip, 22);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('a fork walk deadline releases the catch-up pass', () async {
    final id = createIdentity();
    final ledger = ShearLedger()
      ..bindIdentity(id)
      ..bindHeaderClock(_lowBitsAt(24))
      ..headerWalkDeadline = const Duration(milliseconds: 20)
      ..bindForkClock(0)
      ..installCheckpoint(_fixturePin());
    final honest = await _mineAbovePin(from: 20, to: 22);
    expect(
      await ledger.catchUpVerifiedChain(
        22,
        fetch: (from, to) => _headersFrom(honest, from, to),
      ),
      22,
    );
    final hashes = ledger.headerHashCount;
    final fake = _linkedHeader(
      prev: Uint8List(32),
      timestampMs: _lowBitsAt(23),
      bits: 4 * 65536,
    );
    final hung = await ledger.catchUpVerifiedChain(
      23,
      fetch: (from, to) async {
        if (from < 23) ledger.bindForkClock(50);
        final header = from == 23
            ? fake
            : _linkedHeader(
                prev: Uint8List(32),
                timestampMs: _lowBitsAt(from),
                bits: 4 * 65536,
              );
        return [(height: from, header: header)];
      },
    );
    expect(hung, 22);
    expect(ledger.bookTip, 22);
    expect(ledger.headerHashCount, hashes);
    final released = await ledger.catchUpVerifiedChain(
      23,
      fetch: (from, to) async => <({int height, Uint8List header})>[],
    );
    expect(released, 22);
    expect(ledger.bookTip, 22);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('a rejected fork is not hashed again', () async {
    final id = createIdentity();
    final ledger = ShearLedger()
      ..bindIdentity(id)
      ..bindHeaderClock(_lowBitsAt(40))
      ..forkProofBackoff = const Duration(milliseconds: 1000)
      ..bindForkClock(1000)
      ..installCheckpoint(_fixturePin());
    final honest = await _mineAbovePin(from: 20, to: 22);
    expect(
      await ledger.catchUpVerifiedChain(
        22,
        fetch: (from, to) => _headersFrom(honest, from, to),
      ),
      22,
    );
    final fake = _linkedHeader(
      prev: shearHashV3(honest[20]!)!,
      timestampMs: _lowBitsAt(21),
      bits: 4 * 65536,
    );
    Uint8List? fakeHash;
    for (var n = 0; n < 64; n++) {
      shearSetNonce(fake, n);
      final digest = shearHashV3(fake);
      if (digest != null && !shearMeetsTarget(digest, 4 * 65536)) {
        fakeHash = digest;
        break;
      }
    }
    expect(fakeHash, isNotNull);
    final fork = await _mineFrom(
      prev: fakeHash!,
      from: 22,
      to: 34,
      salt: 7,
    );
    final served = Map<int, Uint8List>.of(fork)..[21] = fake;
    Future<void> offer() {
      return ledger.catchUpVerifiedChain(
        34,
        fetch: (from, to) => _headersFrom(served, from, to),
      );
    }

    final before = ledger.headerHashCount;
    final attempts = ledger.forkProofAttempts;
    await offer();
    expect(ledger.bookTip, 22);
    expect(ledger.forkProofAttempts, attempts + 1);
    expect(ledger.headerHashCount - before, greaterThan(3));
    final hashed = ledger.headerHashCount;
    ledger.bindForkClock(2000);
    await offer();
    expect(ledger.forkProofAttempts, attempts + 1);
    expect(ledger.headerHashCount - hashed, lessThanOrEqualTo(3));
    expect(ledger.bookTip, 22);
    expect(ledger.headerStallLine, isNull);
    for (var i = 0; i < 3; i++) {
      await offer();
    }
    expect(ledger.headerStallLine, 'host not serving headers');
    expect(ledger.forkProofAttempts, attempts + 1);
    expect(ledger.headerHashCount - hashed, lessThanOrEqualTo(3));
    final again = ledger.headerHashCount;
    final badTip = _linkedHeader(
      prev: shearHashV3(fork[33]!)!,
      timestampMs: _lowBitsAt(34),
      bits: 4 * 65536,
    );
    var badTipFails = false;
    for (var n = 0; n < 64; n++) {
      shearSetNonce(badTip, n);
      final digest = shearHashV3(badTip);
      if (digest != null && !shearMeetsTarget(digest, 4 * 65536)) {
        badTipFails = true;
        break;
      }
    }
    expect(badTipFails, isTrue);
    await ledger.catchUpVerifiedChain(
      34,
      fetch: (from, to) async {
        final out = <({int height, Uint8List header})>[];
        for (var h = from; h <= to; h++) {
          if (h == 21) {
            out.add((height: h, header: fake));
          } else if (h == 34) {
            out.add((height: h, header: badTip));
          } else if (h != 34) {
            final header = fork[h];
            if (header == null) break;
            out.add((height: h, header: header));
          }
        }
        return out;
      },
    );
    expect(ledger.bookTip, 22);
    expect(ledger.headerHashCount - again, lessThanOrEqualTo(3));
    final bare = ledger.forkProofAttempts;
    await ledger.catchUpVerifiedChain(
      35,
      fetch: (from, to) => _headersFrom(served, from, to),
    );
    expect(ledger.forkProofAttempts, bare);
    expect(ledger.bookTip, 22);
    final cheapFail = _linkedHeader(
      prev: shearHashV3(fork[34]!)!,
      timestampMs: _lowBitsAt(35),
      bits: 4 * 65536,
    );
    cheapFail[0] = 0;
    await ledger.catchUpVerifiedChain(
      35,
      fetch: (from, to) async {
        final out = await _headersFrom(served, from, to);
        if (from <= 35 && to >= 35) {
          out.add((height: 35, header: cheapFail));
        }
        return out;
      },
    );
    expect(ledger.forkProofAttempts, bare);
    expect(ledger.bookTip, 22);
    final fresh = _linkedHeader(
      prev: shearHashV3(fork[34]!)!,
      timestampMs: _lowBitsAt(35),
      bits: 4 * 65536,
    );
    var freshFails = false;
    for (var n = 0; n < 64; n++) {
      shearSetNonce(fresh, n);
      final digest = shearHashV3(fresh);
      if (digest != null && !shearMeetsTarget(digest, 4 * 65536)) {
        freshFails = true;
        break;
      }
    }
    expect(freshFails, isTrue);
    await ledger.catchUpVerifiedChain(
      35,
      fetch: (from, to) async {
        final out = await _headersFrom(served, from, to);
        if (from <= 35 && to >= 35) {
          out.add((height: 35, header: fresh));
        }
        return out;
      },
    );
    expect(ledger.forkProofAttempts, bare + 1);
    expect(ledger.bookTip, 22);
  }, timeout: const Timeout(Duration(minutes: 4)));

  test('a host that serves no fork headers is shown as stalled', () async {
    final id = createIdentity();
    final ledger = ShearLedger()
      ..bindIdentity(id)
      ..bindHeaderClock(_lowBitsAt(30))
      ..installCheckpoint(_fixturePin());
    final honest = await _mineAbovePin(from: 20, to: 24);
    expect(
      await ledger.catchUpVerifiedChain(
        22,
        fetch: (from, to) => _headersFrom(honest, from, to),
      ),
      22,
    );
    expect(ledger.headerStallLine, isNull);
    final fake = _linkedHeader(
      prev: Uint8List(32),
      timestampMs: _lowBitsAt(23),
      bits: 4 * 65536,
    );
    Future<void> stallPass() {
      return ledger.catchUpVerifiedChain(
        23,
        fetch: (from, to) async {
          if (from >= 23) return [(height: from, header: fake)];
          return <({int height, Uint8List header})>[];
        },
      );
    }

    await stallPass();
    expect(ledger.headerStallLine, isNull);
    for (var i = 0; i < 6; i++) {
      await stallPass();
    }
    expect(ledger.headerStallLine, 'host not serving headers');
    expect(ledger.bookTip, 22);
    expect(
      await ledger.catchUpVerifiedChain(
        24,
        fetch: (from, to) => _headersFrom(honest, from, to),
      ),
      24,
    );
    expect(ledger.bookTip, 24);
    expect(ledger.headerStallLine, isNull);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('a header ahead of the clock is not banned', () async {
    final id = createIdentity();
    final ledger = ShearLedger()
      ..bindIdentity(id)
      ..bindHeaderClock(_lowBitsAt(22))
      ..bindForkClock(1000)
      ..installCheckpoint(_fixturePin());
    final honest = await _mineAbovePin(from: 20, to: 22);
    expect(
      await ledger.catchUpVerifiedChain(
        22,
        fetch: (from, to) => _headersFrom(honest, from, to),
      ),
      22,
    );
    final ahead = _linkedHeader(
      prev: shearHashV3(honest[22]!)!,
      timestampMs: _lowBitsAt(22) + 60000,
      bits: 4 * 65536,
    );
    Future<void> offer() {
      return ledger.catchUpVerifiedChain(
        23,
        fetch: (from, to) async {
          if (from >= 23) return [(height: from, header: ahead)];
          final header = honest[from];
          if (header == null) return <({int height, Uint8List header})>[];
          return [(height: from, header: header)];
        },
      );
    }

    await offer();
    expect(ledger.bookTip, 22);
    expect(ledger.forkProofAttempts, 1);
    await offer();
    expect(ledger.bookTip, 22);
    expect(ledger.forkProofAttempts, 2);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test(
    'a fake below the retained window fails before the real prefix is hashed again',
    () async {
      const tip = 40;
      const split = 22;
      final id = createIdentity();
      final ledger = ShearLedger()
        ..bindIdentity(id)
        ..bindHeaderClock(_lowBitsAt(tip + 4))
        ..forkProofBackoff = const Duration(milliseconds: 1000)
        ..bindForkClock(1000)
        ..installCheckpoint(_fixturePin());
      final honest = await _mineAbovePin(from: 20, to: tip);
      expect(
        await ledger.catchUpVerifiedChain(
          tip,
          fetch: (from, to) => _headersFrom(honest, from, to),
        ),
        tip,
      );
      expect(split, lessThan(tip - 15));
      final fake = _linkedHeader(
        prev: shearHashV3(honest[split - 1]!)!,
        timestampMs: _lowBitsAt(split),
        bits: 4 * 65536,
      );
      Uint8List? fakeHash;
      for (var n = 0; n < 64; n++) {
        shearSetNonce(fake, n);
        final digest = shearHashV3(fake);
        if (digest != null && !shearMeetsTarget(digest, 4 * 65536)) {
          fakeHash = digest;
          break;
        }
      }
      expect(fakeHash, isNotNull);
      final fork = await _mineFrom(
        prev: fakeHash!,
        from: split + 1,
        to: 32,
        salt: 6,
      );
      Future<List<({int height, Uint8List header})>> serve(
        int from,
        int to,
      ) async {
        final out = <({int height, Uint8List header})>[];
        for (var h = from; h <= to; h++) {
          if (h == split) {
            out.add((height: h, header: fake));
            continue;
          }
          final mined = fork[h] ?? (h < split ? honest[h] : null);
          if (mined == null) break;
          out.add((height: h, header: mined));
        }
        return out;
      }

      final before = ledger.headerHashCount;
      final attempts = ledger.forkProofAttempts;
      await ledger.catchUpVerifiedChain(32, fetch: serve);
      final delta = ledger.headerHashCount - before;
      expect(ledger.bookTip, tip);
      expect(ledger.forkProofAttempts, attempts + 1);
      expect(delta, greaterThan(3));
      expect(delta, lessThanOrEqualTo(12), reason: 'prefix re-hash $delta');
      ledger.bindForkClock(2000);
      final again = ledger.headerHashCount;
      await ledger.catchUpVerifiedChain(32, fetch: serve);
      expect(ledger.forkProofAttempts, attempts + 1);
      expect(ledger.headerHashCount - again, lessThanOrEqualTo(3));
      expect(ledger.bookTip, tip);
    },
    timeout: const Timeout(Duration(minutes: 8)),
  );

  test('a legacy header file with no stored work is discarded', () async {
    final id = createIdentity();
    final dir = Directory.systemTemp.createTempSync('shear-hdr-legacy-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final path = '${dir.path}/verified-headers.json';
    final pin = _fixturePin();
    final rows = [
      {
        'h': 20,
        't': _lowBitsAt(20),
        'hdr': _v3CkptHeader,
        'id': 'ab' * 32,
      },
    ];
    final legacyBody = jsonEncode({
      'v': 2,
      'pin': pin.hashHex.toLowerCase(),
      'rows': rows,
    });
    File(path).writeAsStringSync(
      jsonEncode({
        'v': 2,
        'pin': pin.hashHex,
        'rows': rows,
        'mac': _legacyHeaderMac(hexToBytes(id.seedHex), legacyBody),
      }),
    );
    final ledger = ShearLedger()
      ..bindIdentity(id)
      ..bindHeaderClock(_lowBitsAt(20));
    ledger.installCheckpoint(pin, storePath: path);
    expect(ledger.bookTip, pin.height);
    expect(File(path).existsSync(), isFalse);
    final cheap = _linkedHeader(
      prev: _hexBytes(_v3GenesisDigest),
      timestampMs: _lowBitsAt(20),
      bits: 4 * 65536,
    );
    final held = await ledger.catchUpVerifiedChain(
      20,
      fetch: (from, to) async => [(height: 20, header: cheap)],
    );
    expect(held, pin.height);
    expect(ledger.bookTip, pin.height);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test(
    'a send during backfill from a real pin waits for header sync',
    () async {
      final id = createIdentity();
      final ledger = ShearLedger()
        ..bindIdentity(id)
        ..bindHeaderClock(_lowBitsAt(40))
        ..installCheckpoint(_fixturePin(genesisHashHex: testGenesisHashHex()));
      // The chain its spends sign for: header 1 of the test chain, which the
      // pin names (R07). A pin that names no genesis takes header 1 only from
      // headers that link up to it, never one handed to the ledger.
      bindTestSpendChain(ledger);
      final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
      final bobId = createIdentity();
      final bob = (ShearLedger()..bindIdentity(bobId)).homeDest(
        bobId.address,
        paymentCode: bobId.paymentCode,
      );
      ledger.rememberNote(_coin(dest, nanos: kUnitsPerShe, height: 12));
      expect(ledger.bookTip, _fixturePin().height);
      expect(ledger.headerDepthPending, isFalse);
      Future<void> send() => ledger.send(
        from: dest,
        to: bob,
        nanos: she('0.1'),
        local: true,
        restFrame: id.address,
        paymentCode: id.paymentCode,
        spendSeed: hexToBytes(id.seedHex),
      );
      await expectLater(
        send(),
        throwsA(
          isA<StateError>().having((e) => e.message, 'msg', kErrNoSealedNote),
        ),
      );
      await ledger.catchUpVerifiedChain(40, fetch: (from, to) async => []);
      expect(ledger.headerVerifyLine, isNotNull);
      expect(ledger.headerDepthPending, isTrue);
      expect(
        ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode),
        BigInt.zero,
      );
      await expectLater(
        send(),
        throwsA(
          isA<StateError>().having((e) => e.message, 'msg', kErrHeaderSync),
        ),
      );
      ledger.mergeChainTx(
        ShearTx(
          id: 'in-pin',
          from: 'alice',
          to: dest,
          units: she('1'),
          kind: 'receive',
          height: 30,
          confirmed: true,
        ),
      );
      final view = ledger.shearviewTxs(id.address);
      final row = view.where((t) => t.id == 'in-pin');
      expect(row, isNotEmpty);
      final title = shearviewListTitle(
        row.single,
        confs: ledger.confirmationsOf(30),
        outgoing: false,
        depthPending: ledger.headerDepthPending,
      );
      expect(title, startsWith('pending'));
      expect(title.contains('h='), isFalse);
      expect(title.contains('conf'), isFalse);
      expect(ledger.confirmationCountHidden(30), isTrue);
    },
  );

  test(
    'a short spendable note plus a depth-pending note waits for header sync',
    () async {
      final id = createIdentity();
      final ledger = ShearLedger()
        ..bindIdentity(id)
        ..bindHeaderClock(_lowBitsAt(40))
        ..installCheckpoint(_fixturePin(genesisHashHex: testGenesisHashHex()));
      // The chain its spends sign for: header 1 of the test chain, which the
      // pin names (R07). A pin that names no genesis takes header 1 only from
      // headers that link up to it, never one handed to the ledger.
      bindTestSpendChain(ledger);
      final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
      final bobId = createIdentity();
      final bob = (ShearLedger()..bindIdentity(bobId)).homeDest(
        bobId.address,
        paymentCode: bobId.paymentCode,
      );
      ledger.rememberNote(
        // anchor-ready depth (admit_v3 readyHeight; C-013): Spendable from tip 16.
        _coin(dest, nanos: kUnitsPerShe ~/ 10, height: 8, salt: 3),
      );
      ledger.rememberNote(
        _coin(dest, nanos: 5 * kUnitsPerShe, height: 19, salt: 4),
      );
      await ledger.catchUpVerifiedChain(40, fetch: (from, to) async => []);
      expect(ledger.headerDepthPending, isTrue);
      expect(
        ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode),
        she('0.1'),
      );
      Future<void> send(BigInt nanos) => ledger.send(
        from: dest,
        to: bob,
        nanos: nanos,
        local: true,
        restFrame: id.address,
        paymentCode: id.paymentCode,
        spendSeed: hexToBytes(id.seedHex),
      );
      await expectLater(
        send(she('1')),
        throwsA(
          isA<StateError>().having((e) => e.message, 'msg', kErrHeaderSync),
        ),
      );
      await expectLater(
        send(she('6')),
        throwsA(
          isA<StateError>().having((e) => e.message, 'msg', 'insufficient'),
        ),
      );
    },
  );

  test(
    'a tampered header file is discarded and backfill starts at the pin',
    () async {
      final id = createIdentity();
      final dir = Directory.systemTemp.createTempSync('shear-hdr-mac-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final path = '${dir.path}/verified-headers.json';
      final child = _hexBytes(_v3CkptHeader);
      final ledger = ShearLedger()
        ..bindIdentity(id)
        ..bindHeaderClock(_v3CkptMs)
        ..installCheckpoint(_fixturePin(), storePath: path);
      await ledger.catchUpVerifiedChain(
        20,
        fetch: (from, to) async => [(height: 20, header: child)],
      );
      expect(ledger.bookTip, 20);
      final saved = jsonDecode(File(path).readAsStringSync()) as Map;
      expect(saved['mac'], isA<String>());
      saved['mac'] = '00' * 32;
      File(path).writeAsStringSync(jsonEncode(saved));
      final stolen = ShearLedger()
        ..bindIdentity(id)
        ..bindHeaderClock(_v3CkptMs);
      stolen.installCheckpoint(_fixturePin(), storePath: path);
      expect(stolen.bookTip, _fixturePin().height);
      expect(File(path).existsSync(), isFalse);
      var fetches = 0;
      final again = await stolen.catchUpVerifiedChain(
        20,
        fetch: (from, to) async {
          fetches++;
          return [(height: 20, header: child)];
        },
      );
      expect(fetches, 1);
      expect(again, 20);
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test('a stalled header read releases the catch-up pass', () async {
    final id = createIdentity();
    final ledger = ShearLedger()
      ..bindIdentity(id)
      ..bindHeaderClock(_v3CkptMs)
      ..headerReadTimeout = const Duration(milliseconds: 40)
      ..installCheckpoint(_fixturePin());
    final hung = Completer<List<({int height, Uint8List header})>>();
    final stalled = ledger.catchUpVerifiedChain(
      20,
      fetch: (from, to) => hung.future,
    );
    final tip = await stalled;
    expect(tip, _fixturePin().height);
    final child = _hexBytes(_v3CkptHeader);
    final next = await ledger.catchUpVerifiedChain(
      20,
      fetch: (from, to) async => [(height: 20, header: child)],
    );
    expect(next, 20);
    if (!hung.isCompleted) {
      hung.complete(const <({int height, Uint8List header})>[]);
    }
  });

  test('a stalled prelogin pass releases its busy flag', () async {
    var busy = true;
    final hung = Completer<void>();
    final job =
        runPreloginOnce(
          work: () => hung.future,
          timeout: const Duration(milliseconds: 40),
        ).then<void>((_) {}, onError: (_) {}).whenComplete(() {
          busy = false;
        });
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(busy, isFalse);
    if (!hung.isCompleted) hung.complete();
    await job;
  });

  test('a missing hasher is not a stuck zero progress line', () {
    final ledger = ShearLedger()
      ..bindHeaderClock(_v3CkptMs)
      ..installCheckpoint(_fixturePin());
    ledger.reportHeaderHasherMissing(hostTip: 100);
    expect(ledger.headerVerifyLine, 'ShearHash unavailable');
  });

  test('desktop own-node depth comes from the node tip without settleTo', () {
    expect(
      desktopNodeTipCounts(ClosureSendMode.connectBare, ownNode: false),
      isFalse,
    );
    expect(
      desktopNodeTipCounts(ClosureSendMode.connectBare, ownNode: true),
      isTrue,
    );
    expect(
      desktopNodeTipCounts(ClosureSendMode.localNode, ownNode: false),
      isTrue,
    );
    expect(
      desktopNodeTipCounts(ClosureSendMode.localNodeFull, ownNode: false),
      isTrue,
    );
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    ledger.rememberNote(_coin(dest, nanos: kUnitsPerShe, height: 1));
    ledger.noteLiveHeight(40);
    expect(ledger.bookTip, 0);
    expect(ledger.settledHeight, 0);
    expect(ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode), BigInt.zero);
    ledger.noteNodeCheckedTip(40);
    expect(ledger.bookTip, 40);
    expect(ledger.settledHeight, 0);
    final shown = ledger.spendableOwnedNanos(
      id.address,
      paymentCode: id.paymentCode,
    );
    expect(shown, greaterThan(BigInt.zero));
    expect(
      ledger.plannerAtTip(id.address, paymentCode: id.paymentCode),
      ledger.displayedSpendableNanos(id.address, paymentCode: id.paymentCode),
    );
  });

  test(
    'a 1.48 note under a 1 SHE stake shows 0.48 and the stake returns as change',
    () async {
      const noteNanos = 148000000000;
      const freeNanos = 48000000000;
      final id = createIdentity();
      final ledger = ShearLedger()..bindIdentity(id);
      // The chain its spends sign for: header 1 of the test chain (R07).
      bindTestSpendChain(ledger);
      final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
      final note = _coin(home, nanos: noteNanos, height: 1, salt: 11);
      ledger.noteNodeCheckedTip(40);
      ledger.rememberNote(note);
      ledger.setReserveHeldNanos(home, kUnitsPerShe);
      expect(
        ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode),
        she('0.48'),
      );
      expect(
        ledger.displayedSpendableNanos(id.address, paymentCode: id.paymentCode),
        BigInt.from(freeNanos),
      );
      expect(
        ledger.plannerAtTip(id.address, paymentCode: id.paymentCode),
        BigInt.from(freeNanos),
      );
      final bobId = createIdentity();
      final bob = (ShearLedger()..bindIdentity(bobId)).homeDest(
        bobId.address,
        paymentCode: bobId.paymentCode,
      );
      final tx = await ledger.send(
        from: home,
        to: bob,
        nanos: BigInt.from(freeNanos),
        local: true,
        restFrame: id.address,
        paymentCode: id.paymentCode,
        spendSeed: hexToBytes(id.seedHex),
        spendNote: note,
      );
      expect(tx.to, bob);
      // A one-coin send posts the one-coin quote (its 3+1 body as the chain
      // weighs it; C-708), not the floor.
      final fee = estimateSendLevyUnits(inputs: 1);
      final pay = BigInt.from(freeNanos) - BigInt.from(fee);
      expect(debugLastFeeNanos, BigInt.from(fee));
      expect(debugLastPayNanos, pay);
      expect(debugLastChangeNanos, BigInt.from(kUnitsPerShe));
      expect(tx.units, pay);
      final shown = await ledger.quoteConfirmRecipientShe(
        restFrame: id.address,
        paymentCode: id.paymentCode,
        nanos: BigInt.from(freeNanos),
      );
      expect(shown, formatSheFromNanos(pay.toInt()));
    },
  );

  test(
    'a 5 plus 5 under a 3 SHE stake sends 7 minus the fee and returns the stake',
    () async {
      const note = 5 * kUnitsPerShe;
      const hold = 3 * kUnitsPerShe;
      const ask = 7 * kUnitsPerShe;
      final id = createIdentity();
      final ledger = ShearLedger()..bindIdentity(id);
      final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
      ledger.noteNodeCheckedTip(40);
      // W6: a book that quotes a send stands for a wallet whose read reached the tip.
      ledger.scanToTip();
      ledger.rememberNote(_coin(home, nanos: note, height: 1, salt: 21));
      ledger.rememberNote(_coin(home, nanos: note, height: 1, salt: 22));
      ledger.setReserveHeldNanos(home, hold);
      expect(
        ledger.displayedSpendableNanos(id.address, paymentCode: id.paymentCode),
        BigInt.from(ask),
      );
      final bobId = createIdentity();
      final bob = (ShearLedger()..bindIdentity(bobId)).homeDest(
        bobId.address,
        paymentCode: bobId.paymentCode,
      );
      final fee = estimateSendLevyUnits(inputs: 2, outputs: kFlowSendOutputs);
      final shown = await ledger.quoteConfirmRecipientShe(
        restFrame: id.address,
        paymentCode: id.paymentCode,
        nanos: BigInt.from(ask),
      );
      final tx = await ledger.sendSpendableSum(
        from: home,
        to: bob,
        nanos: BigInt.from(ask),
        local: true,
        restFrame: id.address,
        paymentCode: id.paymentCode,
        spendSeed: hexToBytes(id.seedHex),
      );
      final pay = BigInt.from(ask) - BigInt.from(fee);
      expect(debugLastFeeNanos, BigInt.from(fee));
      expect(debugLastPayNanos, pay);
      expect(debugLastChangeNanos, BigInt.from(hold));
      expect(tx.units, pay);
      expect(tx.to, bob);
      expect(shown, formatSheFromNanos(pay.toInt()));
    },
  );

  test(
    'a held multi-note send on the app path posts the reduced amount',
    () async {
      final id = createIdentity();
      final seed = hexToBytes(id.seedHex);
      final probe = ShearLedger()..bindIdentity(id);
      final dest = probe.homeDest(id.address, paymentCode: id.paymentCode);
      final d20 = hash20FromAddress(dest)!;
      final notes = <Map<String, dynamic>>[];
      final pubs = <Uint8List>[];
      final commits = <Uint8List>[];
      for (var i = 0; i < 2; i++) {
        var note = nativeSealNote(5 * kUnitsPerShe, dest20: d20, kind: 'pot');
        note = attachAdmitPub(note, admitBase: pointFrom(admitBaseBytes(seed)));
        note = compactSealedVout(note);
        note['height'] = 2;
        notes.add(note);
        final x = admitScalarFromSeed(seed, note);
        pubs.add(pointBytes(admitPub(x)));
        commits.add(note['commit'] as Uint8List);
      }
      final pool = _PostPool(
        pubs.map(_hexOf).toList(),
        commits.map(_hexOf).toList(),
      );
      final ledger = ShearLedger(pool: pool)..bindIdentity(id);
      ledger.noteNodeCheckedTip(40);
      // W6: a book that quotes a send stands for a wallet whose read reached the tip.
      ledger.scanToTip();
      ledger.ingestSealedVouts(
        notes,
        spendSeed: seed,
        dest: dest,
        prev: Uint8List(32),
        startIndex: 0,
      );
      ledger.setReserveHeldNanos(dest, 3 * kUnitsPerShe);
      const ask = 7 * kUnitsPerShe;
      expect(
        ledger.displayedSpendableNanos(id.address, paymentCode: id.paymentCode),
        BigInt.from(ask),
      );
      final bobId = createIdentity();
      final bob = (ShearLedger()..bindIdentity(bobId)).homeDest(
        bobId.address,
        paymentCode: bobId.paymentCode,
      );
      final fee = estimateSendLevyUnits(inputs: 2, outputs: kFlowSendOutputs);
      final shown = await ledger.quoteConfirmRecipientShe(
        restFrame: id.address,
        paymentCode: id.paymentCode,
        nanos: BigInt.from(ask),
      );
      debugNativeSealNote = (v, {dest20, kind = 'send'}) {
        final r = randomScalar();
        final value = proveValue(v, r);
        final nc = dest20 != null ? noteCommitOfDest20(dest20) : Uint8List(32);
        return {
          'kind': kind,
          'noteCommit': nc,
          'commit': value['C'],
          'valueProof': {'R': value['R'], 'z': value['z'], 'v': v},
          'rangeProof': Uint8List.fromList([2, ...List<int>.filled(64, 4)]),
          'r': scalarBytes(r),
          'nanos': v,
          if (dest20 != null) 'dest20': dest20,
        };
      };
      addTearDown(() {
        debugNativeSealNote = null;
      });
      final result = await submitContinuumSend(
        ledger: ledger,
        restFrame: id.address,
        paymentCode: id.paymentCode,
        startTo: bob,
        enteredTo: bob,
        nanos: BigInt.from(ask),
        spendSeed: seed,
        local: false,
        publicNode: false,
        allowPublicHttp: true,
      );
      final pay = BigInt.from(ask) - BigInt.from(fee);
      expect(debugLastFeeNanos, BigInt.from(fee));
      expect(debugLastPayNanos, pay);
      expect(debugLastChangeNanos, BigInt.from(3 * kUnitsPerShe));
      expect(result.posted, isTrue);
      expect(result.tx, isNotNull);
      expect(result.tx!.units, pay);
      expect(pool.postedNanos, pay);
      expect(shown, formatSheFromNanos(pay.toInt()));
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  testWidgets('the flow line shows the reduced recipient amount', (
    tester,
  ) async {
    final oneFee = levyNanos(48000000000);
    final oneShe = formatSheFromNanos(48000000000 - oneFee);
    final manyFee = estimateSendLevyUnits(inputs: 2, outputs: kFlowSendOutputs);
    final manyShe = formatSheFromNanos(7 * kUnitsPerShe - manyFee);
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: flowRecipientAmountLine(oneShe))),
    );
    expect(find.byKey(const Key('flow-recipient-amount')), findsOneWidget);
    expect(find.text('Recipient $oneShe SHE'), findsOneWidget);
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: flowRecipientAmountLine(manyShe))),
    );
    expect(find.text('Recipient $manyShe SHE'), findsOneWidget);
  });

  test('a Vault lock stays out of Spendable after unlockAtMs', () {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    const unlockAt = 1700000000000;
    const pot = 50 * kUnitsPerShe;
    const hard = 7 * kUnitsPerShe;
    ledger.noteLiveHeight(100);
    ledger.settleTo(100);
    ledger.rememberNote(_coin(dest, nanos: pot, height: 1, salt: 1));
    ledger.rememberNote({
      ..._coin(dest, nanos: hard, height: 1, salt: 2),
      'kind': 'lock',
      'unlockAtMs': unlockAt,
    });
    final vault = {
      ..._coin(dest, nanos: kPiSheNanos, height: 1, salt: 3),
      'kind': 'lock',
      'unlockAtMs': unlockAt,
      'portalId': 'ab' * 32,
      'lockIndex': 4,
      'lockEpoch': 0,
      'vaultLock': true,
    };
    ledger.rememberNote(vault);
    expect(ledger.tipTimestampMs, isNull);
    final before = ledger.displayedSpendableNanos(
      id.address,
      paymentCode: id.paymentCode,
    );
    expect(before, BigInt.from(pot));
    final header = _linkedHeader(
      prev: Uint8List(32),
      timestampMs: unlockAt + 1000,
      bits: 0x1d00ffff,
    );
    ledger.applyTipHeader(header, sealedHeight: 100);
    ledger.settleTo(100);
    expect(ledger.tipTimestampMs, unlockAt + 1000);
    final shown = ledger.displayedSpendableNanos(
      id.address,
      paymentCode: id.paymentCode,
    );
    final planned = ledger.plannerAtTip(
      id.address,
      paymentCode: id.paymentCode,
    );
    final want = BigInt.from(pot + hard);
    expect(shown, want);
    expect(planned, shown);
    final painted = ledger.spendableOwnedNanos(
      id.address,
      paymentCode: id.paymentCode,
    );
    expect(painted, planned);
    final vaultIndex = ledger.notes.indexWhere(
      (n) => n['portalId'] == vault['portalId'],
    );
    expect(vaultIndex, greaterThanOrEqualTo(0));
    final picked = selectSpendNotesWire({
      'notes': [
        for (final n in ledger.notes)
          {
            'spent': n['spent'] == true,
            'verified': n['verified'] == true,
            'sealed': true,
            'address': dest,
            'height': n['height'],
            'nanos': n['nanos'],
            'kind': n['kind'],
            'unlockAtMs': n['unlockAtMs'],
            if (n['vaultLock'] == true) 'vaultLock': true,
            if (n['portalId'] != null) 'portalId': n['portalId'],
            if (n['lockIndex'] is int) 'lockIndex': n['lockIndex'],
            if (n['lockEpoch'] is int) 'lockEpoch': n['lockEpoch'],
          },
      ],
      'needNanos': (pot + hard + kPiSheNanos).toString(),
      'tip': ledger.bookTip,
      'tipMs': ledger.tipTimestampMs,
      'confs': ShearLedger.spendableConfirmations,
      'dests': [dest],
    });
    expect(picked['spendableNanos'], want.toString());
    final indexes = <int>[
      for (final batch in (picked['batches'] as List))
        for (final note in ((batch as Map)['notes'] as List))
          ((note as Map)['index'] as num).toInt(),
    ];
    expect(indexes, isNotEmpty);
    expect(indexes.contains(vaultIndex), isFalse);
  });

  test('displayed Spendable matches the planner max-send sum', () {
    final rnd = Random(0x5EE);
    for (var seed = 0; seed < 8; seed++) {
      final id = createIdentity();
      final ledger = ShearLedger()..bindIdentity(id);
      final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
      ledger.noteLiveHeight(100);
      ledger.settleTo(100);
      ledger.noteCovered(3);
      final eligible = _coin(
        dest,
        nanos: 100000000000 + seed,
        height: 1,
        salt: 1,
      );
      ledger.rememberNote(eligible);
      for (var i = 0; i < 24; i++) {
        ledger.rememberNote(_randomNote(rnd, dest, 10 + i + seed * 24));
      }
      ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
      final shown = ledger.displayedSpendableNanos(
        id.address,
        paymentCode: id.paymentCode,
      );
      final planned = ledger.plannerAtTip(
        id.address,
        paymentCode: id.paymentCode,
      );
      expect(planned, shown, reason: 'seed=$seed');
      expect(
        shown,
        greaterThanOrEqualTo(BigInt.from(100000000000 + seed)),
        reason: 'seed=$seed',
      );
    }
  });

  test('a chain spend tag leaves Spendable before any send', () async {
    final book = await _liveBook();
    addTearDown(() async => book.close());
    final note = _coin(book.dest, nanos: _savedNanos, height: 1, salt: 7);
    final tag = _spendTagHex(book.ledger.spendSeed!, note);
    expect(tag, isNotEmpty);
    book.ledger.noteLiveHeight(40);
    book.ledger.settleTo(40);
    book.ledger.rememberNote(note);
    book.ledger.recheckRestFrameSpendableNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    final before = book.ledger.displayedSpendableNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    expect(before, BigInt.from(_savedNanos));
    book.hold.spendTags.add(tag);
    await _remember(book);
    await book.ledger.followOffUiNanos(
      restFrame: book.id.address,
      paymentCode: book.id.paymentCode,
      full: false,
      chain: true,
      spendableFirst: true,
      sessionPath: book.session.store.path,
      sessionPassword: book.session.password,
    );
    expect(
      book.ledger.displayedSpendableNanos(
        book.id.address,
        paymentCode: book.id.paymentCode,
      ),
      BigInt.zero,
    );
    expect(
      book.ledger.plannerAtTip(
        book.id.address,
        paymentCode: book.id.paymentCode,
      ),
      BigInt.zero,
    );
    expect(book.ledger.notes.any((n) => n['spent'] == true), isTrue);
    expect(
      book.ledger.spendableOwnedNanos(
        book.id.address,
        paymentCode: book.id.paymentCode,
      ),
      BigInt.zero,
    );
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('a host reorg list does not wipe an opened note', () async {
    // R01c: a pinned book whose scan read the served chain to 40; its notes
    // sit above the pin, in bodies that scan proved.
    final book = await _liveBook(chain: BodyChain(tip: 40));
    addTearDown(() async => book.close());
    // B1 (owner GO 22 Nov): the scan that reached 40 checked the headers to
    // 40, and the session holds them, as a real wallet does.
    book.hold.chain!.bindClock(book.ledger);
    book.ledger.bindHeaderStore(verifiedHeaderStorePath(book.session.store.path));
    expect(await book.ledger.catchUpVerifiedChain(40, fetch: book.hold.chain!.fetch), 40, reason: book.ledger.headerSyncError);
    final kept = _coin(book.dest, nanos: 100000000000, height: 13, salt: 3)..['bodyProven'] = true;
    final orphan = _coin(book.dest, nanos: _savedNanos, height: 17, salt: 7)..['bodyProven'] = true;
    book.ledger.noteLiveHeight(40);
    book.ledger.settleTo(40);
    book.ledger.scanToTip();
    book.ledger.noteCovered(4);
    final cursor = book.ledger.notesCovered;
    book.ledger.rememberNote(kept);
    book.ledger.rememberNote(orphan);
    book.ledger.recheckRestFrameSpendableNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    expect(
      book.ledger.displayedSpendableNanos(
        book.id.address,
        paymentCode: book.id.paymentCode,
      ),
      BigInt.from(100000000000 + _savedNanos),
    );
    book.hold.stats['reorgHeights'] = [17];
    await _remember(book);
    await book.ledger.followOffUiNanos(
      restFrame: book.id.address,
      paymentCode: book.id.paymentCode,
      full: false,
      chain: true,
      spendableFirst: true,
      sessionPath: book.session.store.path,
      sessionPassword: book.session.password,
    );
    expect(book.ledger.notes.any((n) => n['height'] == 17), isTrue);
    expect(book.ledger.notes.any((n) => n['height'] == 13), isTrue);
    expect(book.ledger.notesCovered, greaterThanOrEqualTo(cursor));
    expect(
      book.ledger.displayedSpendableNanos(
        book.id.address,
        paymentCode: book.id.paymentCode,
      ),
      BigInt.from(100000000000 + _savedNanos),
    );
    expect(
      book.ledger.plannerAtTip(
        book.id.address,
        paymentCode: book.id.paymentCode,
      ),
      BigInt.from(100000000000 + _savedNanos),
    );
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('painted Spendable equals the max send', () {
    BigInt painted(ShearLedger ledger, ShearIdentity id) {
      return ledger.spendableOwnedNanos(
        id.address,
        paymentCode: id.paymentCode,
      );
    }

    void check(ShearLedger ledger, ShearIdentity id, BigInt want, String why) {
      final planned = ledger.plannerAtTip(
        id.address,
        paymentCode: id.paymentCode,
      );
      expect(painted(ledger, id), planned, reason: why);
      expect(planned, want, reason: why);
      expect(
        ledger.spendableOwnedNanos(
          id.address,
          paymentCode: id.paymentCode,
        ),
        want,
        reason: why,
      );
    }

    final plain = createIdentity();
    final plainBook = ShearLedger()..bindIdentity(plain);
    final plainDest = plainBook.homeDest(
      plain.address,
      paymentCode: plain.paymentCode,
    );
    plainBook.settleTo(40);
    plainBook.confirmRound(address: plainDest, pot: she('8'), height: 1);
    // W18: a round credit with no note is no gate either: one source.
    expect(plainBook.spendableNanos(plainDest), BigInt.zero);
    check(plainBook, plain, BigInt.zero, 'map fallback');

    final mixed = createIdentity();
    final mixedBook = ShearLedger()..bindIdentity(mixed);
    final mixedDest = mixedBook.homeDest(
      mixed.address,
      paymentCode: mixed.paymentCode,
    );
    mixedBook.settleTo(40);
    mixedBook.rememberNote(_coin(mixedDest, nanos: kUnitsPerShe, height: 1));
    mixedBook.rememberNote(
      _coin(mixedDest, nanos: 9 * kUnitsPerShe, height: 1, salt: 2)
        ..remove('noteCommit'),
    );
    mixedBook.rememberNote({
      'address': mixedDest,
      'dest': mixedDest,
      'amount': 4.0,
      'nanos': 4 * kUnitsPerShe,
      'height': 1,
    });
    mixedBook.rememberNote(
      _coin(mixedDest, nanos: 2 * kUnitsPerShe, height: 1, salt: 3)
        ..['verified'] = false,
    );
    mixedBook.rememberNote(
      _coin(mixedDest, nanos: 2 * kUnitsPerShe, height: 1, salt: 4)
        ..remove('verified'),
    );
    check(
      mixedBook,
      mixed,
      BigInt.from(kUnitsPerShe),
      'unsealed bare unverified',
    );

    final held = createIdentity();
    final heldBook = ShearLedger()..bindIdentity(held);
    final heldDest = heldBook.homeDest(
      held.address,
      paymentCode: held.paymentCode,
    );
    heldBook.settleTo(40);
    heldBook.rememberNote(
      _coin(heldDest, nanos: 5 * kUnitsPerShe, height: 1, salt: 5),
    );
    heldBook.rememberNote(
      _coin(heldDest, nanos: 5 * kUnitsPerShe, height: 1, salt: 6),
    );
    heldBook.setReserveHeldNanos(heldDest, 3 * kUnitsPerShe);
    check(heldBook, held, BigInt.from(7 * kUnitsPerShe), 'partial hold');
  });

  test(
    'a send and a consolidation during follow leave the book consistent',
    () async {
      final id = createIdentity();
      final seed = hexToBytes(id.seedHex);
      final probe = ShearLedger()..bindIdentity(id);
      final dest = probe.homeDest(id.address, paymentCode: id.paymentCode);
      final d20 = hash20FromAddress(dest)!;
      final notes = <Map<String, dynamic>>[];
      final pubs = <Uint8List>[];
      final commits = <Uint8List>[];
      for (var i = 0; i < 2; i++) {
        var note = nativeSealNote(kUnitsPerShe, dest20: d20, kind: 'pot');
        note = attachAdmitPub(note, admitBase: pointFrom(admitBaseBytes(seed)));
        note = compactSealedVout(note);
        note['height'] = 2;
        notes.add(note);
        final x = admitScalarFromSeed(seed, note);
        pubs.add(pointBytes(admitPub(x)));
        commits.add(note['commit'] as Uint8List);
      }
      final commitHex = commits
          .map((c) => c.map((b) => b.toRadixString(16).padLeft(2, '0')).join())
          .toList();
      final pubHex = pubs
          .map((c) => c.map((b) => b.toRadixString(16).padLeft(2, '0')).join())
          .toList();
      final gate = Completer<void>();
      var heldNotes = false;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        if (!gate.isCompleted) gate.complete();
        await server.close(force: true);
      });
      server.listen((req) async {
        try {
          final path = req.uri.path;
          // R01c's first read of the follow (`/stats`) is held.
          if (path.contains('stats') && !heldNotes) {
            heldNotes = true;
            await gate.future;
          }
          req.response.headers.contentType = ContentType.json;
          if (path.contains('fluxset')) {
            req.response.write(
              jsonEncode({
                'ok': true,
                'pubs': pubHex,
                'commits': commitHex,
                'height': 40,
                // r46c CA P3-6: the row names the root of the leaves served.
                'anchors': fluxAnchorsWithRoots([
                  {'height': 32, 'n': pubs.length},
                ], pubHex, commitHex),
                'spendTags': const <String>[],
              }),
            );
          } else if (path.contains('notes')) {
            req.response.write(
              jsonEncode({
                'ok': true,
                'notes': [
                  for (final c in commitHex) {'commit': c, 'height': 2},
                ],
              }),
            );
          } else if (req.method == 'POST') {
            req.response.write(
              jsonEncode({
                'ok': true,
                'tx': {
                  'id': 'mid-follow',
                  'from': dest,
                  'to': dest,
                  'amount': 0,
                },
              }),
            );
          } else {
            req.response.write(
              jsonEncode({'ok': true, 'height': 40, 'balance': 0}),
            );
          }
          await req.response.close();
        } catch (_) {}
      });
      final pool = _MidPool(
        pubHex,
        commitHex,
        'http://127.0.0.1:${server.port}',
      );
      addTearDown(pool.close);
      final ledger = ShearLedger(pool: pool)..bindIdentity(id);
      ledger.ingestSealedVouts(
        notes,
        spendSeed: seed,
        dest: dest,
        prev: Uint8List(32),
        startIndex: 0,
      );
      ledger.settleTo(40);
      ledger.setReserveHeldNanos(dest, 0);
      final holdBefore = ledger.plannerAtTip(
        id.address,
        paymentCode: id.paymentCode,
      );
      expect(holdBefore, greaterThan(BigInt.zero));
      final before = <String>{
        for (final n in ledger.notes)
          if (n['commit'] != null)
            (n['commit'] as Uint8List)
                .map((b) => b.toRadixString(16).padLeft(2, '0'))
                .join(),
      };
      final cursor = ledger.notesCovered;
      final follow = ledger.followOffUiNanos(
        restFrame: id.address,
        paymentCode: id.paymentCode,
        full: false,
        chain: true,
        spendableFirst: true,
      );
      final deadline = DateTime.now().add(const Duration(seconds: 20));
      while (!heldNotes && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(heldNotes, isTrue);
      final bobId = createIdentity();
      final bob = (ShearLedger()..bindIdentity(bobId)).homeDest(
        bobId.address,
        paymentCode: bobId.paymentCode,
      );
      await ledger.send(
        from: dest,
        to: bob,
        nanos: she('0.2'),
        restFrame: id.address,
        paymentCode: id.paymentCode,
        spendSeed: seed,
        allowPublicHttp: true,
      );
      final rounds = await ledger.consolidateSpendableNotes(
        restFrame: id.address,
        paymentCode: id.paymentCode,
        spendSeed: seed,
        allowPublicHttp: true,
        publicNode: false,
      );
      expect(rounds, greaterThanOrEqualTo(0));
      final during = <String>{
        for (final n in ledger.notes)
          if (n['commit'] is Uint8List)
            (n['commit'] as Uint8List)
                .map((b) => b.toRadixString(16).padLeft(2, '0'))
                .join(),
      };
      expect(during.length, greaterThan(before.length));
      final spentBySend = <String>{
        for (final n in ledger.notes)
          if (n['spent'] == true) _commitHex(n),
      }..remove('');
      expect(spentBySend, isNotEmpty);
      if (!gate.isCompleted) gate.complete();
      await follow.timeout(const Duration(seconds: 40));
      final after = <String>[
        for (final n in ledger.notes)
          if (n['commit'] is Uint8List)
            (n['commit'] as Uint8List)
                .map((b) => b.toRadixString(16).padLeft(2, '0'))
                .join(),
      ];
      expect(after.toSet().length, after.length);
      for (final born in during.difference(before)) {
        expect(after.contains(born), isTrue, reason: born);
      }
      for (final spent in spentBySend) {
        final still = [
          for (final n in ledger.notes)
            if (_commitHex(n) == spent) n,
        ];
        expect(still, isNotEmpty, reason: spent);
        expect(still.every((n) => n['spent'] == true), isTrue, reason: spent);
      }
      expect(ledger.notesCovered, greaterThanOrEqualTo(cursor));
      final owned = ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode);
      expect(
        owned,
        ledger.plannerAtTip(id.address, paymentCode: id.paymentCode),
      );
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  for (final mode in const ['connect-bare', 'own-node', 'p2p', 'solo']) {
    testWidgets('restored $mode book shows Syncing before the first read', (
      tester,
    ) async {
      await _restoredHidesUntilRead(tester, mode);
    }, timeout: const Timeout(Duration(minutes: 2)));
  }

  testWidgets('a failed read hides the figure that a previous read showed', (
    tester,
  ) async {
    _wide(tester);
    // R01c: the figure comes from the verified scan. The server serves a
    // chain to 40 above the book's pin; the note sits below the pin.
    final chain = BodyChain(tip: 40);
    final book = (await tester.runAsync(() => _liveBook(chain: chain)))!;
    addTearDown(() async => book.close());
    // B1 (owner GO 22 Nov): the scan that reached 40 checked the headers to
    // 40, and the session holds them, as a real wallet does.
    chain.bindClock(book.ledger);
    book.ledger.bindHeaderStore(verifiedHeaderStorePath(book.session.store.path));
    expect(await tester.runAsync(() => book.ledger.catchUpVerifiedChain(40, fetch: chain.fetch)), 40, reason: book.ledger.headerSyncError);
    book.ledger.noteLiveHeight(40);
    book.ledger.settleTo(40);
    book.ledger.scanToTip();
    book.ledger.rememberNote(
      _coin(book.dest, nanos: _savedNanos, height: 1, salt: 4)..['bodyProven'] = true,
    );
    book.ledger.recheckRestFrameSpendableNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    book.session
      ..answerPublicNode()
      ..closureSendMode = kClosureModeBare;
    await tester.runAsync(() => _remember(book));
    final state = await _lockScreen(tester, book);
    await tester.runAsync(
      () => state.unlockNow().timeout(const Duration(seconds: 40)),
    );
    await tester.pump();
    final painted = tester
        .widget<Text>(find.byKey(const Key('continuum-spendable')))
        .data;
    final shown = book.ledger.spendableOwnedNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    expect(shown, greaterThan(BigInt.zero));
    expect(painted, '${sheText(shown)} SHE');
    expect(painted, isNot(kSpendableSyncing));
    // The next block's body read fails: the read of this wallet failed.
    chain.extendTo(41);
    book.hold.failBodies = true;
    await tester.runAsync(
      () => book.ledger.followOffUiNanos(
        restFrame: book.id.address,
        paymentCode: book.id.paymentCode,
        full: false,
        chain: true,
        spendableFirst: true,
        sessionPath: book.session.store.path,
        sessionPassword: book.session.password,
      ),
    );
    tester.element(find.byType(ShearWalletApp)).markNeedsBuild();
    await tester.pump();
    final hidden = tester
        .widget<Text>(find.byKey(const Key('continuum-spendable')))
        .data;
    expect(hidden, kSpendableSyncing);
    expect(hidden, isNot('${sheText(shown)} SHE'));
    expect(
      book.ledger.spendableOwnedNanos(
        book.id.address,
        paymentCode: book.id.paymentCode,
      ),
      shown,
    );
    expect(
      book.ledger.spendableFigureReady(
        book.id.address,
        paymentCode: book.id.paymentCode,
      ),
      isFalse,
    );
    await _dropShell(tester, book);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('connect bare without consent says not syncing', (tester) async {
    await _blocked(tester, own: false);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('an unresolved own node says not syncing', (tester) async {
    await _blocked(tester, own: true);
  }, timeout: const Timeout(Duration(minutes: 2)));

  // W13 (FUX P3-6, R01c 5.7): a saved own node on another machine, with no
  // recorded answer to the remote-node warning. Login opens the warning
  // first: no Spendable figure exists to paint and no request leaves until
  // the answer. The remote name resolves to this test's server, so a read
  // that did leave would be seen here.
  testWidgets('login with a saved own node on another machine shows the remote warning first: no figure, no request', (tester) async {
    _wide(tester);
    final previous = ownNodeLookup;
    ownNodeLookup = (host) async {
      if (host == 'node.local') return [InternetAddress.loopbackIPv4];
      return InternetAddress.lookup(host);
    };
    addTearDown(() => ownNodeLookup = previous);
    final book = (await tester.runAsync(_liveBook))!;
    addTearDown(() async => book.close());
    book.ledger.noteLiveHeight(40);
    book.ledger.settleTo(40);
    book.ledger.rememberNote(
      _coin(book.dest, nanos: _savedNanos, height: 1, salt: 13),
    );
    book.ledger.recheckRestFrameSpendableNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    final saved = book.ledger.spendableOwnedNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    expect(saved, greaterThan(BigInt.zero));
    book.session
      ..publicNodeConsent = false
      ..publicNodeChoiceMade = true
      ..closureSendMode = kClosureModeBare
      ..ownNodeUrl = 'http://node.local:${book.server.port}'
      ..remoteWarningAck = false;
    expect(ownNodeSkipsPublicConsent(book.session.ownNodeUrl), isFalse);
    await tester.runAsync(() => _remember(book));
    final state = await _lockScreen(tester, book);
    final before = book.hold.seen.length;
    await tester.runAsync(
      () => state.unlockNow().timeout(const Duration(seconds: 40)),
    );
    await tester.pump();
    // The warning is the first screen after the password.
    final warning = find.byKey(const Key('public-node-choice-copy'));
    expect(warning, findsOneWidget, reason: _screen(tester));
    expect(tester.widget<Text>(warning).data, kRemoteNodeWarning);
    expect(find.byKey(const Key('public-node-choice-accept')), findsOneWidget);
    // No figure: the wallet body (and its Spendable line) is not built.
    expect(find.byKey(const Key('continuum-spendable')), findsNothing, reason: _screen(tester));
    expect(find.text('${sheText(saved)} SHE'), findsNothing);
    expect(find.text('0 SHE'), findsNothing);
    // No request: give any read the login might start time to land.
    await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 2)));
    await tester.pump();
    expect(book.hold.seen.sublist(before), isEmpty, reason: 'a request left before the warning was answered');
    expect(book.ledger.pool!.remoteWarningSeen, isFalse);
    expect(book.session.remoteWarningAck, isFalse);
    await _dropShell(tester, book);
  }, timeout: const Timeout(Duration(minutes: 2)));
}

class _PostPool extends ShearPoolClient with ServesGenesisHeader {
  _PostPool(this.pubHex, this.commitHex)
    : super(
        baseUrl: 'http://127.0.0.1:9',
        http: HttpClient()..idleTimeout = const Duration(milliseconds: 50),
      );
  final List<String> pubHex;
  final List<String> commitHex;
  BigInt? postedNanos;

  @override
  Future<Map<String, dynamic>> fluxset({String? since}) async => {
    'ok': true,
    'pubs': pubHex,
    'commits': commitHex,
    'height': 40,
    // r46c CA P3-6: the row names the root of the leaves served.
    'anchors': fluxAnchorsWithRoots([
      {'height': 32, 'n': pubHex.length},
    ], pubHex, commitHex),
    'spendTags': const <String>[],
  };

  @override
  Future<Map<String, dynamic>> mempoolPressure() async => {'depth': 0};

  @override
  Future<Map<String, dynamic>> send({
    required String from,
    required String to,
    Map<String, dynamic>? memoCt,
    String? open,
    String? sig,
    String? portalOpen,
    String? kind,
    String? programId,
    String? choice,
    int? currentEpoch,
    int? epochStartMs,
    String? change,
    String? spendPub,
    String? ephPub,
    List<dynamic>? vin,
    List<dynamic>? vout,
    dynamic excess,
    Map<String, dynamic>? admitProof,
    List<Map<String, dynamic>>? admitProofs,
    String? spendTag,
    int? fee,
    int paintedOwedNanos = 0,
    bool legacyPoolSend = false,
    bool publicConsent = false,
    required String nanosWire,
    String? id,
    String? withdrawNonce,
    String? portalId,
    String? payoutPortalId,
    String? lockAuth,
    String? ownerPub,
    String? vaultLockNote,
    String? fs1,
    int? anchor,
  }) async {
    postedNanos = BigInt.parse(nanosWire);
    return {
      'ok': true,
      'tx': {
        'id': 'held-send',
        'from': from,
        'to': to,
        'nanos': nanosWire,
        'kind': kind ?? 'send',
      },
    };
  }
}

class _MidPool extends ShearPoolClient with ServesGenesisHeader {
  _MidPool(this.pubHex, this.commitHex, String baseUrl)
    : super(
        baseUrl: baseUrl,
        http: HttpClient()..idleTimeout = const Duration(milliseconds: 50),
      );
  final List<String> pubHex;
  final List<String> commitHex;

  @override
  Future<Map<String, dynamic>> fluxset({String? since}) async => {
    'ok': true,
    'pubs': pubHex,
    'commits': commitHex,
    'height': 40,
    // r46c CA P3-6: the row names the root of the leaves served.
    'anchors': fluxAnchorsWithRoots([
      {'height': 32, 'n': pubHex.length},
    ], pubHex, commitHex),
    'spendTags': const <String>[],
  };

  @override
  Future<Map<String, dynamic>> mempoolPressure() async => {'depth': 0};

  @override
  Future<Map<String, dynamic>> send({
    required String from,
    required String to,
    Map<String, dynamic>? memoCt,
    String? open,
    String? sig,
    String? portalOpen,
    String? kind,
    String? programId,
    String? choice,
    int? currentEpoch,
    int? epochStartMs,
    String? change,
    String? spendPub,
    String? ephPub,
    List<dynamic>? vin,
    List<dynamic>? vout,
    dynamic excess,
    Map<String, dynamic>? admitProof,
    List<Map<String, dynamic>>? admitProofs,
    String? spendTag,
    int? fee,
    int paintedOwedNanos = 0,
    bool legacyPoolSend = false,
    bool publicConsent = false,
    required String nanosWire,
    String? id,
    String? withdrawNonce,
    String? portalId,
    String? payoutPortalId,
    String? lockAuth,
    String? ownerPub,
    String? vaultLockNote,
    String? fs1,
    int? anchor,
  }) async => {
    'ok': true,
    'tx': {
      'id': 'mid-follow',
      'from': from,
      'to': to,
      'nanos': nanosWire,
      'kind': kind ?? 'send',
    },
  };
}

const _v3GenesisMs = 1600000000000;

/// ASERT anchor time that makes the committed child quote equal 4 packed bits.
const _v3AnchorMs = 1599904780000;
const _v3CkptMs = 1600000090000;
const _v3ChildMs = 1600007199000;
const _v3ChildBits = 1049404;
const _v3SelfDigest =
    'e9e9dee13e2240383e0bdfb65ae962f52d9962a2e3bebd7623d418464ceb8cd4';
const _v3PatDigest =
    '047a993f45b44755866f139a6bb81f98f71d8b64a825d1df90ea9e042653cf70';
const _v3GenesisDigest =
    '00004d7c7a860507e2c4a7188a1b618dde4982d88d55f1afc7c7129b50ba97f7';
const _v3ChildDigest =
    '0000e2920ef5a87285ac2a786ff87c5802b9492be784a849c50175b5301c4d85';
const _v3PatHeader =
    '0100000000000000000000000000000000000000000000000000000000000000000000000202020202020202020202020202020202020202020202020202020202020202ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff0068e5cf8b0100000000200007000000000000000100000000000000';
const _v3GenesisHeader =
    '0100000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000806e8774010000000011004a7c0100000000000000000000000000';
const _v3ChildHeader =
    '0100000000004d7c7a860507e2c4a7188a1b618dde4982d88d55f1afc7c7129b50ba97f7000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000001859dc87740100003c0310005edd0000000000000000000000000000';
const _v3CkptDigest =
    '0fd91c1a6aec5734e7d6095035b2f35dc38b0cabcf73b3dbc99a391321a6e369';
const _v3CkptHeader =
    '0100000000004d7c7a860507e2c4a7188a1b618dde4982d88d55f1afc7c7129b50ba97f70000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000090df6f87740100000000040004000000000000000000000000000000';
const _v3SiblingHeader =
    '0100000000004d7c7a860507e2c4a7188a1b618dde4982d88d55f1afc7c7129b50ba97f70000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000090df6f87740100000000040019000000000000000000000000000000';
const _v3ExtendHeader =
    '010000000fd91c1a6aec5734e7d6095035b2f35dc38b0cabcf73b3dbc99a391321a6e36900000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000203f7187740100000000040007000000000000000000000000000000';
const _v3ResumeHeader =
    '010000001111111111111111111111111111111111111111111111111111111111111111000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000005045c287740100000000040006000000000000000000000000000000';
const _v3ResumeDigest =
    '01d7f1f1ecaa724b69ffedcf3e0f7e919f5176714b6699e7debdffec2e363100';

CheckpointPin _fixturePin({String genesisHashHex = ''}) {
  const time = _v3GenesisMs;
  return CheckpointPin(
    network: 'testnet-v12-fixture',
    height: 19,
    hashHex: _v3GenesisDigest,
    timeMs: time,
    bits: 4 * 65536,
    anchorHeight: 1,
    anchorTimeMs: _v3AnchorMs,
    anchorBits: kGenesisBitsPacked,
    priorTimesMs: [for (var i = 10; i >= 1; i--) time - i * 90000],
    genesisHashHex: genesisHashHex,
  );
}

String _v3SelfHex() => '${'01'}${'00' * 127}';

Uint8List _hexBytes(String hex) {
  final out = Uint8List(hex.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

String _hexOf(Uint8List bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

int _lowBitsAt(int height) => _v3AnchorMs + (height - 1) * 90000 + 93600000;

/// MAC over the pre-work header body. A missing `work` key must still discard
/// the file when this MAC is genuine.
String _legacyHeaderMac(Uint8List seed, String body) {
  final key = Hmac(
    sha256,
    utf8.encode('shear-verified-headers-v1'),
  ).convert(seed).bytes;
  return Hmac(sha256, key).convert(utf8.encode(body)).toString();
}

Uint8List? _mineLinked({
  required Uint8List prev,
  required int timestampMs,
  int bits = 4 * 65536,
  int salt = 0,
}) {
  final header = _linkedHeader(
    prev: prev,
    timestampMs: timestampMs,
    bits: bits,
  );
  header[80] = salt;
  for (var n = 0; n < 4000; n++) {
    shearSetNonce(header, n);
    final digest = shearHashV3(Uint8List.fromList(header));
    if (digest != null && shearMeetsTarget(digest, bits)) {
      return Uint8List.fromList(header);
    }
  }
  return null;
}

Future<Map<int, Uint8List>> _mineAbovePin({
  required int from,
  required int to,
  int salt = 0,
}) async {
  var parent = _hexBytes(_v3GenesisDigest);
  final out = <int, Uint8List>{};
  for (var h = from; h <= to; h++) {
    if (h > from) parent = shearHashV3(out[h - 1]!)!;
    final header = _mineLinked(
      prev: parent,
      timestampMs: _lowBitsAt(h),
      salt: salt,
    );
    expect(header, isNotNull, reason: 'header $h');
    out[h] = header!;
  }
  return out;
}

Future<Map<int, Uint8List>> _mineFrom({
  required Uint8List prev,
  required int from,
  required int to,
  int salt = 0,
}) async {
  var parent = prev;
  final out = <int, Uint8List>{};
  for (var h = from; h <= to; h++) {
    if (h > from) parent = shearHashV3(out[h - 1]!)!;
    final header = _mineLinked(
      prev: parent,
      timestampMs: _lowBitsAt(h),
      salt: salt,
    );
    expect(header, isNotNull, reason: 'header $h');
    out[h] = header!;
  }
  return out;
}

Future<List<({int height, Uint8List header})>> _headersFrom(
  Map<int, Uint8List> all,
  int from,
  int to,
) async {
  final out = <({int height, Uint8List header})>[];
  for (var h = from; h <= to; h++) {
    final header = all[h];
    if (header == null) break;
    out.add((height: h, header: header));
  }
  return out;
}

Uint8List _linkedHeader({
  required Uint8List prev,
  required int timestampMs,
  required int bits,
}) {
  final h = Uint8List(128);
  h[0] = 1;
  h.setRange(4, 36, prev);
  var ts = timestampMs;
  for (var i = 0; i < 8; i++) {
    h[100 + i] = ts & 0xff;
    ts >>= 8;
  }
  var b = bits;
  for (var i = 0; i < 4; i++) {
    h[108 + i] = b & 0xff;
    b >>= 8;
  }
  return h;
}

String _commitHex(Map<dynamic, dynamic> note) {
  final c = note['commit'];
  if (c is! Uint8List || c.isEmpty) return '';
  return c.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

Map<String, dynamic> _coin(
  String dest, {
  required int nanos,
  required int height,
  int salt = 1,
}) {
  return {
    'address': dest,
    'dest': dest,
    'kind': 'pot',
    'commit': Uint8List.fromList(List<int>.filled(32, salt)),
    'noteCommit': Uint8List.fromList(List<int>.filled(32, salt + 1)),
    'r': Uint8List.fromList(List<int>.filled(32, salt + 2)),
    'nanos': nanos,
    'height': height,
    'verified': true,
    'spent': false,
  };
}

Map<String, dynamic> _randomNote(Random rnd, String dest, int i) {
  final note = _coin(
    dest,
    nanos: 1000000000 * (1 + rnd.nextInt(9)),
    height: rnd.nextBool() ? 1 : 95,
    salt: 20 + i,
  );
  if (rnd.nextInt(5) == 0) note['spent'] = true;
  if (rnd.nextInt(6) == 0) note['reorged'] = true;
  if (rnd.nextInt(5) == 0) note['locked'] = true;
  if (rnd.nextInt(4) == 0) note['verified'] = false;
  if (rnd.nextInt(7) == 0) {
    note['kind'] = 'lock';
    note['unlockAtMs'] = rnd.nextBool() ? 0 : 1;
  }
  if (rnd.nextInt(5) == 0) note['nanos'] = 0;
  if (rnd.nextInt(5) == 0) note.remove('r');
  return note;
}

String _spendTagHex(Uint8List seed, Map<String, dynamic> note) {
  final x = admitScalarFromSeed(seed, {
    'kind': note['kind'],
    'commit': note['commit'],
    'noteCommit': note['noteCommit'],
  });
  final raw = pointBytes(spendTagPoint(x, admitPub(x)));
  return raw.map((e) => e.toRadixString(16).padLeft(2, '0')).join();
}

class _Hold {
  /// R01c's first chain read of a sync (`/stats`, a header or a body), held
  /// while [hold] is set.
  HttpRequest? firstRead;
  /// Every body read (`/block?wire=1`) fails: the read of this wallet fails.
  bool failBodies = false;
  bool hold = false;
  /// The chain the server serves (verified headers and their bodies), when set.
  BodyChain? chain;
  final List<String> spendTags = [];
  final Map<String, dynamic> stats = {'ok': true, 'height': 40};
  final Completer<void> gate = Completer<void>();
  /// Every request the server saw: its Host header, method and path.
  final List<String> seen = [];
}

class _Book {
  _Book(this.server, this.hold, this.ledger, this.session, this.id, this.dest);
  final HttpServer server;
  final _Hold hold;
  final ShearLedger ledger;
  final ShearSession session;
  final ShearIdentity id;
  final String dest;

  Future<void> close() async {
    if (!hold.gate.isCompleted) hold.gate.complete();
    ledger.pool?.close();
    await server.close(force: true);
  }
}

/// [chain]: the book is pinned ([pinTestBook]) and the server serves that
/// chain's headers and bodies, as R01c reads them.
Future<_Book> _liveBook({BodyChain? chain}) async {
  final hold = _Hold()..chain = chain;
  final server = await _bind(hold);
  final dir = Directory.systemTemp.createTempSync('shear-spendable-lock-');
  late final ShearSession session;
  addTearDown(() async {
    // The shell's last session write (an Argon seal, then the rename, each in
    // its own isolate) can outlive the shell: on a loaded host it lands after
    // the test body. The folder goes only once that write has landed, or the
    // write fails into the next test (rename into a deleted folder) or the
    // delete fails (a file put back mid-delete).
    await _persistLanded(session);
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  session = ShearSession(store: File('${dir.path}/session.json'));
  await session.loadOrCreate();
  await session.setPassword('test-pass-1');
  final id = session.identity!;
  final http = HttpClient()..idleTimeout = const Duration(milliseconds: 50);
  final pool = ShearPoolClient(
    baseUrl: 'http://127.0.0.1:${server.port}',
    http: http,
  );
  final ledger = ShearLedger(pool: pool)..bindIdentity(id);
  if (chain != null) ledger.pinTestBook();
  final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
  return _Book(server, hold, ledger, session, id, dest);
}

Future<void> _remember(_Book book) async {
  book.session.rememberedNotes = book.ledger.exportNotesForSession();
  book.session.rememberedNotesCovered = 40;
  book.session.rememberedSealedHeight = 40;
  book.session.rememberedDests = [book.dest];
  // The cursor, its leaves and the whole stamp, as the app saves them beside
  // the notes (main.dart _rememberLedger). A file without them is read again
  // from block 1 at the next unlock.
  book.session.rememberedBodyProof = book.ledger.bodyProofRequired;
  book.session.rememberedBodyScanTo = book.ledger.bodyScanTo;
  book.session.rememberedBodyLeaves = book.ledger.exportProvenLeaves();
  await book.session.persist();
}

Future<HttpServer> _bind(_Hold hold) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  var held = false;
  server.listen((req) async {
    hold.seen.add('${req.headers.host ?? ''} ${req.method} ${req.uri.path}');
    try {
      final path = req.uri.path;
      final chainRead = path.contains('stats') || path == '/header' || path == '/block';
      if (chainRead && hold.hold && !held) {
        held = true;
        hold.firstRead = req;
        await hold.gate.future;
      }
      final chain = hold.chain;
      if (chain != null &&
          await answerChainRead(chain, req, extraStats: {
            for (final e in hold.stats.entries)
              if (e.key != 'height' && e.key != 'ok') e.key: e.value,
          }, failBodies: hold.failBodies)) {
        return;
      }
      req.response.headers.contentType = ContentType.json;
      if (path.contains('fluxset')) {
        req.response.write(
          jsonEncode({'ok': true, 'spendTags': hold.spendTags}),
        );
      } else if (path.contains('stats')) {
        req.response.write(jsonEncode(hold.stats));
      } else {
        req.response.write('{"ok":true,"balance":0,"height":40}');
      }
      await req.response.close();
    } catch (_) {}
  });
  return server;
}

void _wide(WidgetTester tester) {
  tester.view.physicalSize = const Size(800, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _restoredHidesUntilRead(WidgetTester tester, String mode) async {
  _wide(tester);
  // R01c: a pinned book on a served chain to 40; the note sits below the pin.
  final book = (await tester.runAsync(() => _liveBook(chain: BodyChain(tip: 40))))!;
  addTearDown(() async => book.close());
  book.hold.hold = true;
  book.ledger.noteLiveHeight(40);
  book.ledger.settleTo(40);
  book.ledger.scanToTip();
  book.ledger.rememberNote(
    _coin(book.dest, nanos: _savedNanos, height: 1, salt: 9)..['bodyProven'] = true,
  );
  book.ledger.recheckRestFrameSpendableNanos(
    book.id.address,
    paymentCode: book.id.paymentCode,
  );
  final saved = book.ledger.spendableOwnedNanos(
    book.id.address,
    paymentCode: book.id.paymentCode,
  );
  expect(saved, greaterThan(BigInt.zero));
  book.session.publicNodeChoiceMade = true;
  if (mode == 'connect-bare') {
    // R01c 5.7: the public-node choice records the remote warning's answer too.
    book.session
      ..answerPublicNode()
      ..closureSendMode = kClosureModeBare;
  } else if (mode == 'own-node') {
    book.session
      ..publicNodeConsent = false
      ..closureSendMode = kClosureModeBare
      ..ownNodeUrl = 'http://127.0.0.1:${book.server.port}';
  } else if (mode == 'p2p') {
    book.session
      ..publicNodeConsent = false
      ..closureSendMode = kClosureModeLocal;
  } else {
    book.session
      ..publicNodeConsent = false
      ..closureSendMode = kClosureModeFull;
  }
  await tester.runAsync(() => _remember(book));
  final state = await _lockScreen(tester, book);
  await tester.runAsync(() async {
    final unlock = state.unlockNow();
    final deadline = DateTime.now().add(const Duration(seconds: 30));
    while (book.hold.firstRead == null && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(book.hold.firstRead, isNotNull, reason: mode);
    _draw(tester);
    final during = tester
        .widget<Text>(find.byKey(const Key('continuum-spendable')))
        .data;
    expect(during, kSpendableSyncing, reason: '$mode $during');
    expect(during, isNot('${sheText(saved)} SHE'), reason: mode);
    expect(during, isNot('0 SHE'), reason: mode);
    expect(find.text('Spendable'), findsWidgets);
    if (!book.hold.gate.isCompleted) book.hold.gate.complete();
    await unlock.timeout(const Duration(seconds: 40));
  });
  await tester.pump();
  await _dropShell(tester, book);
}

Future<void> _blocked(WidgetTester tester, {required bool own}) async {
  _wide(tester);
  final previous = ownNodeLookup;
  ownNodeLookup = (host) async {
    if (host == 'missing.local') throw const SocketException('dns');
    return InternetAddress.lookup(host);
  };
  addTearDown(() => ownNodeLookup = previous);
  final book = (await tester.runAsync(_liveBook))!;
  addTearDown(() async => book.close());
  book.ledger.noteLiveHeight(40);
  book.ledger.settleTo(40);
  book.ledger.rememberNote(
    _coin(book.dest, nanos: _savedNanos, height: 1, salt: 11),
  );
  book.ledger.recheckRestFrameSpendableNanos(
    book.id.address,
    paymentCode: book.id.paymentCode,
  );
  final saved = book.ledger.spendableOwnedNanos(
    book.id.address,
    paymentCode: book.id.paymentCode,
  );
  expect(saved, greaterThan(BigInt.zero));
  book.session
    ..publicNodeConsent = false
    ..publicNodeChoiceMade = true
    ..closureSendMode = kClosureModeBare;
  if (own) {
    // R01c 5.7: an own node on another machine shows the remote warning
    // once; this session recorded the answer at an earlier login.
    book.session
      ..ownNodeUrl = 'http://missing.local:18332'
      ..remoteWarningAck = true;
  }
  await tester.runAsync(() => _remember(book));
  final state = await _lockScreen(tester, book);
  await tester.runAsync(
    () => state.unlockNow().timeout(const Duration(seconds: 40)),
  );
  await tester.pump();
  final text = tester
      .widget<Text>(find.byKey(const Key('continuum-spendable')))
      .data;
  expect(text, kSpendableNotSyncing, reason: _screen(tester));
  expect(text, isNot(kSpendableSyncing));
  expect(text, isNot('${sheText(saved)} SHE'));
  expect(find.text('Spendable'), findsWidgets);
  // The saved file is read again from the chain, and no source can read it:
  // the wallet is not syncing, so the re-read line (it promises Spendable
  // back when the read is done) is not shown under "not syncing".
  expect(book.ledger.chainRereadActive, isTrue, reason: 'the unstamped file is flagged for a re-read');
  expect(find.byKey(const Key('chain-reread-line')), findsNothing, reason: _screen(tester));
  expect(find.text(kChainRereadLine), findsNothing, reason: _screen(tester));
  await _dropShell(tester, book);
}

Future<ShearWalletAppState> _lockScreen(WidgetTester tester, _Book book) async {
  await tester.pumpWidget(
    ShearWalletApp(
      session: book.session,
      ledger: book.ledger,
      skipPoolSync: false,
    ),
  );
  await tester.pump();
  await tester.enterText(find.byType(TextField).first, 'test-pass-1');
  return tester.state<ShearWalletAppState>(find.byType(ShearWalletApp));
}

void _draw(WidgetTester tester) {
  final binding = tester.binding;
  binding.scheduleFrame();
  if (!binding.hasScheduledFrame) return;
  binding.handleBeginFrame(Duration.zero);
  binding.handleDrawFrame();
}

String _screen(WidgetTester tester) =>
    tester.widgetList<Text>(find.bySubtype<Text>()).map((w) => w.data).join(' | ');

Future<void> _dropShell(WidgetTester tester, _Book book) async {
  book.ledger.pool?.close();
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 1)));
  await tester.pump(const Duration(seconds: 12));
  // The shell's last session write lands inside this test, not after it.
  await tester.runAsync(() => _persistLanded(book.session));
}

/// Waits until [session]'s write queue is empty (every queued persist has
/// sealed, renamed and fsynced). A write that has not landed in two minutes
/// fails the test; it is never left to run into a deleted folder.
Future<void> _persistLanded(ShearSession session) async {
  final until = DateTime.now().add(const Duration(minutes: 2));
  while (!ShearSession.debugPersistIdle(session.store)) {
    if (DateTime.now().isAfter(until)) fail('the session write did not land');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}
