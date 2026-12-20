import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_admit_ffi.dart' show AdmitNative;
import 'package:shear_wallet/shear_hash.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_native_prove.dart';
import 'package:shear_wallet/shear_note.dart';
import 'package:shear_wallet/shear_ristretto.dart';

import 'support/scanned_book.dart';
import 'support/she.dart';

/// Each wallet shows its own opened coins. A pool-fee row stays on the wallet
/// that received it until the confirmation floor, and does not appear on another.
void main() {
  test('a header ahead of the notes host does not count as caught up', () {
    expect(notesHostStamp(sealed: 40, hostHeight: 39), 39);
    expect(notesHostStamp(sealed: 40, hostHeight: 40), 40);
    expect(notesHostStamp(sealed: 40, hostHeight: 0), 0);
    final main = File('lib/main.dart').readAsStringSync();
    final fly = main.indexOf('Future<void> _runFlyclientSample');
    final bar = main.indexOf('PreferredSizeWidget _topBar');
    expect(fly, greaterThan(0));
    expect(bar, greaterThan(fly));
    final body = main.substring(fly, bar);
    expect(body.contains('noteLiveHeight'), isTrue);
    expect(body.contains('_kickNotesForTip'), isTrue);
  });

  test('a host live height and a 1-bit header are not spendable depth', () {
    final ledger = ShearLedger();
    ledger.noteLiveHeight(9);
    ledger.noteCovered(9);
    expect(ledger.sealedHeight, 9);
    expect(ledger.bookTip, 0);
    expect(ledger.confirmationsOf(1), 0);
    ledger.noteLiveHeight(11);
    expect(ledger.sealedHeight, 11);
    expect(ledger.notesCovered, 9);
    expect(ledger.bookTip, 0);
    ledger.applyTipHeader(_checkedHeader(), sealedHeight: 11);
    expect(ledger.bookTip, 0);
    expect(ledger.confirmationsOf(1), 0);
    expect(ledger.confirmationsOf(3), 0);
    ledger.noteCovered(11);
    expect(ledger.bookTip, 0);
    expect(ledger.confirmationsOf(4), 0);
  });

  test('pool stats fill the continuity box and do not move the tip', () async {
    final ledger = ShearLedger()..noteLiveHeight(4);
    ledger.applyContinuityStats({
      'height': 63,
      'hashrate': 6224.7,
      'circulatingNanos': 63 * kUnitsPerShe,
      'potEmittedNanos': 63 * kUnitsPerShe,
      'hashBonusEmittedNanos': 0,
      'bits': 19.0816,
      'blockBits': 1250529,
      'networkAvgBlockTimeMs': 112129.3,
      'avgBlockTimeMs': 92883,
    });
    expect(ledger.sealedHeight, 4);
    expect(ledger.networkHashrate, 6225);
    expect(ledger.circulatingNanos, 63 * kUnitsPerShe);
    expect(ledger.emittedAtHeight, 63);
    expect(ledger.networkWorkBits, closeTo(19.0816, 1e-6));
    expect(resistanceBitsLabel(ledger.networkWorkBits), '19.0816');
    expect(ledger.sealedMeanBlockMs, 112129);
    expect(observedIntervalLabel(ledger.sealedMeanBlockMs), '112.1 s');
    expect(
      avgBlockRewardLabel(
        potEmittedNanos: ledger.potEmittedNanos,
        hashBonusEmittedNanos: ledger.hashBonusEmittedNanos,
        height: ledger.emittedAtHeight ?? 0,
      ),
      '1 SHE',
    );
    expect(observedIntervalLabel(null), '');
    expect(resistanceBitsLabel(1250529), '');
    final meanOnly = sealedMeanBlockMsFromStats({'avgBlockTimeMs': 90000});
    expect(meanOnly, 90000);
    final preferSealed = sealedMeanBlockMsFromStats({
      'networkAvgBlockTimeMs': 112000,
      'avgBlockTimeMs': 90000,
    });
    expect(preferSealed, 112000);
    final mainSrc = File('lib/main.dart').readAsStringSync();
    final tick = mainSrc.indexOf('void _startAccrualTick');
    final paint = mainSrc.indexOf('unawaited(_paintContinuity())', tick);
    final tipWait = mainSrc.indexOf(
      'timeout(const Duration(seconds: 4))',
      tick,
    );
    expect(tick, greaterThan(0));
    expect(paint, greaterThan(tick));
    expect(tipWait, greaterThan(paint));
    final ledgerSrc = File('lib/shear_ledger.dart').readAsStringSync();
    final syncAt = ledgerSrc.indexOf('Future<void> syncTip');
    final spendAt = ledgerSrc.indexOf('Future<BigInt> syncSpendableNanos(');
    expect(syncAt, greaterThan(0));
    expect(spendAt, greaterThan(syncAt));
    final syncBody = ledgerSrc.substring(syncAt, spendAt);
    expect(syncBody.contains('readContinuityFigures'), isFalse);
    expect(syncBody.contains('applyContinuityStats'), isFalse);
    final loop = ShearLedger(
      pool: ShearPoolClient(baseUrl: 'http://127.0.0.1:9'),
    );
    expect(await loop.readContinuityFigures(), isFalse);
    expect(loop.sealedHeight, 0);
  });

  test(
    'fee note open stays on the credit worker and does not nest another isolate',
    () {
      final src = File('lib/shear_ledger.dart').readAsStringSync();
      final start = src.indexOf('Future<void> _scanNotesProgressive');
      final end = src.indexOf('Future<bool> collateSpendNotes');
      expect(start, greaterThan(0));
      expect(end, greaterThan(start));
      final body = src.substring(start, end);
      expect(body.contains('Isolate.run'), isFalse);
      expect(body.contains('notesNotYetAccepted'), isTrue);
      expect(src.contains('Isolate.run(() => scanSealedWire'), isTrue);
      final mainSrc = File('lib/main.dart').readAsStringSync();
      final phone = mainSrc.indexOf('bool get _hostAndroid');
      expect(phone, greaterThan(0));
      expect(mainSrc.substring(phone, phone + 240), contains('Platform.isIOS'));
    },
  );

  test(
    'pool-fee rows stay until Spendable (9 confirmations, then Anchoring to the anchor) and do not credit another wallet',
    () {
      final feeId = createIdentity();
      final otherId = createIdentity();
      final fee = ShearLedger()..bindIdentity(feeId);
      final other = ShearLedger()..bindIdentity(otherId);
      final feeDest = fee.homeDest(
        feeId.address,
        paymentCode: feeId.paymentCode,
      );
      final otherDest = other.homeDest(
        otherId.address,
        paymentCode: otherId.paymentCode,
      );
      fee.rememberDest(feeDest);
      other.rememberDest(otherDest);

      fee.mergeChainTx(
        ShearTx(
          id: 'fee:13:$feeDest',
          from: 'coinbase',
          to: feeDest,
          units: she('0.01'),
          kind: 'pool-fee',
          height: 13,
          confirmed: false,
        ),
      );
      fee.mergeChainTx(
        ShearTx(
          id: 'fee:14:$feeDest',
          from: 'coinbase',
          to: feeDest,
          units: she('0.01'),
          kind: 'pool-fee',
          height: 14,
          confirmed: false,
        ),
      );
      other.mergeChainTx(
        ShearTx(
          id: 'recv:14:$otherDest',
          from: 'pending',
          to: otherDest,
          units: she('1'),
          kind: 'receive',
          height: 14,
          confirmed: false,
        ),
      );

      fee.settleTo(20);
      other.settleTo(20);

      final feePending = fee.pendingTxs(feeId.address);
      final feeHeights = feePending
          .where((t) => t.kind == 'pool-fee')
          .map((t) => t.height)
          .toSet();
      expect(feeHeights, {13, 14});
      expect(feePending.where((t) => t.units == she('0.01')).length, 2);
      expect(
        other.pendingTxs(otherId.address).any((t) => t.units == she('0.01')),
        isFalse,
      );
      expect(
        other
            .pendingTxs(otherId.address)
            .any((t) => t.to == otherDest && t.units == she('1')),
        isTrue,
      );
      expect(
        fee.pendingTxs(feeId.address).any((t) => t.to == otherDest),
        isFalse,
      );

      // Anchoring card (owner, 6 Dec 2026): at 9 confirmations (tip 21) the
      // coin from 13 is not Spendable until its anchor is 9 deep (tip 24), so
      // its row stays and reads Anchoring with the blocks left; it drops on
      // the tip that makes it Spendable.
      Set<int?> feeRowsAt(int tip) {
        fee.settleTo(tip);
        return fee
            .pendingTxs(feeId.address)
            .where((t) => t.kind == 'pool-fee')
            .map((t) => t.height)
            .toSet();
      }

      expect(feeRowsAt(21), {13, 14});
      expect(fee.anchoringBlocksLeft(13), 3, reason: '9 deep at 21; anchored at 24');
      expect(fee.anchoringBlocksLeft(14), isNull, reason: '8 deep: still confirming');
      expect(feeRowsAt(23), {13, 14});
      expect(fee.anchoringBlocksLeft(13), 1);
      expect(feeRowsAt(24), isEmpty, reason: 'both anchored at 24: Spendable, rows gone');
    },
  );

  test('fee pending keeps pool-fee once and another wallet is not doubled', () {
    final feeId = createIdentity();
    final userId = createIdentity();
    final fee = ShearLedger()..bindIdentity(feeId);
    final user = ShearLedger()..bindIdentity(userId);
    final feeDest = fee.homeDest(feeId.address, paymentCode: feeId.paymentCode);
    final userDest = user.homeDest(
      userId.address,
      paymentCode: userId.paymentCode,
    );
    fee.rememberDest(feeDest);
    user.rememberDest(userDest);

    fee.mergeChainTx(
      ShearTx(
        id: 'blockfound:18:$feeDest',
        from: 'coinbase',
        to: feeDest,
        units: she('0.01'),
        kind: 'coinbase',
        height: 18,
        confirmed: false,
      ),
    );
    // A real sealed pool-fee note (commit, blind, range proof, admit key).
    fee.rememberNote({
      ..._feeNote(feeDest, fee.spendSeed!, height: 18),
      'address': feeDest,
      'nanos': _feeNanos(),
      'verified': true,
    });
    expect(_feeNanos(), kUnitsPerShe ~/ 100);
    fee.settleTo(20);

    final feePending = fee
        .pendingTxs(feeId.address)
        .where((t) => t.height == 18)
        .toList();
    expect(feePending.where((t) => t.kind == 'pool-fee'), hasLength(1));
    expect(
      feePending.where((t) => t.kind == 'blockfound' || t.kind == 'coinbase'),
      isEmpty,
    );
    expect(
      feePending.fold<BigInt>(BigInt.zero, (n, t) => n + t.units!),
      she('0.01'),
    );
    final feeView = fee
        .shearviewTxs(feeId.address)
        .where((t) => t.height == 18)
        .toList();
    expect(feeView.where((t) => t.kind == 'pool-fee'), hasLength(1));
    expect(
      feeView.where((t) => t.kind == 'blockfound' || t.kind == 'coinbase'),
      isEmpty,
    );

    user.mergeChainTx(
      ShearTx(
        id: 'recv:18:$userDest',
        from: 'ssa1payer',
        to: userDest,
        units: she('1.5'),
        kind: 'receive',
        height: 18,
        confirmed: false,
      ),
    );
    user.mergeChainTx(
      ShearTx(
        id: 'recv-echo:18:$userDest',
        from: 'ssa1payer',
        to: userDest,
        units: she('1.5'),
        kind: 'receive',
        height: 18,
        confirmed: false,
      ),
    );
    user.mergeChainTx(
      ShearTx(
        id: 'cb-a:18:$userDest',
        from: 'coinbase',
        to: userDest,
        units: she('0.99'),
        kind: 'coinbase',
        height: 18,
        confirmed: false,
      ),
    );
    user.mergeChainTx(
      ShearTx(
        id: 'cb-b:18:$userDest',
        from: 'coinbase',
        to: userDest,
        units: she('0.99'),
        kind: 'coinbase',
        height: 18,
        confirmed: false,
      ),
    );
    user.mergeChainTx(
      ShearTx(
        id: 'hash:18:$userDest',
        from: 'hash',
        to: userDest,
        units: BigInt.from(kHashBonusUnits),
        kind: 'hash',
        height: 18,
        confirmed: false,
      ),
    );
    user.settleTo(20);

    final userPending = user
        .pendingTxs(userId.address)
        .where((t) => t.height == 18)
        .toList();
    final receives = userPending.where((t) => t.kind == 'receive').toList();
    expect(receives, hasLength(1));
    expect(receives.single.units, she('1.5'));
    final blocks = userPending.where((t) => t.kind == 'blockfound').toList();
    expect(blocks, hasLength(1));
    expect(blocks.single.units, she('0.99') + BigInt.from(kHashBonusUnits));
    expect(
      user.pendingTxs(userId.address).any((t) => t.kind == 'hash'),
      isFalse,
    );
    expect(
      user.pendingTxs(userId.address).any((t) => t.to == feeDest),
      isFalse,
    );
  });

  test(
    'a cached opening is this proof only and does not open a swapped proof',
    () {
      final id = createIdentity();
      final ledger = ShearLedger()..bindIdentity(id);
      final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
      final d20 = hash20FromAddress(dest)!;
      // A real sealed 25 SHE note: commit, blind and value proof (R, z). Each
      // row claims v = 1, which that proof does not open, and carries no
      // amount cipher, so the cached nanos are the only way it opens. Every
      // row is an FS-1 leaf under the scanning wallet's seed (N-1, 14 Oct).
      final sealed = nativeSealNote(2500000000, dest20: d20, kind: 'receive');
      final commit = sealed['commit'] as Uint8List;
      final blind = sealed['r'] as Uint8List;
      final sealedVp = sealed['valueProof'] as Map;
      final r = sealedVp['R'] as Uint8List;
      final z = sealedVp['z'] as Uint8List;
      final swappedZ = scalarBytes(randomScalar());
      final key = proofCacheKey(sealed)!;
      final spend = ledger.spendSeed!;
      Map<String, dynamic> leaf(Map<String, dynamic> row, Uint8List seed) =>
          attachAdmitPub(row, spendSeed: seed);

      Map<String, dynamic> scan(Uint8List proofZ) => scanSealedVouts({
        'vouts': [
          leaf({
            'dest': dest,
            'kind': 'receive',
            'noteCommit': noteCommitOfDest20(d20),
            'commit': commit,
            'r': blind,
            'valueProof': {'R': r, 'z': proofZ, 'v': 1},
            'height': 1,
          }, spend),
        ],
        'dests': [dest],
        'dest': dest,
        'spendSeed': spend,
        'openedProofs': [
          {'k': key, 'n': 2500000000},
        ],
      });

      final hit = (scan(z)['notes'] as List).cast<Map>();
      expect(hit, isNotEmpty);
      expect(hit.first['verified'], isTrue);
      expect(hit.first['verifiedNanos'].toString(), '2500000000');
      expect(noteNanosExact(hit.first), BigInt.from(2500000000));

      final miss = (scan(swappedZ)['notes'] as List).cast<Map>();
      expect(miss.where((n) => n['verified'] == true), isEmpty);

      // A second wallet with no cache does not open this proof, and it does not
      // receive the fee. Kind receive fails the claimed v once and stops.
      final other = createIdentity();
      final otherLedger = ShearLedger()..bindIdentity(other);
      final otherDest = otherLedger.homeDest(
        other.address,
        paymentCode: other.paymentCode,
      );
      final otherScan = scanSealedVouts({
        'vouts': [
          leaf({
            'dest': otherDest,
            'kind': 'receive',
            'noteCommit': noteCommitOfDest20(hash20FromAddress(otherDest)!),
            'commit': commit,
            'r': blind,
            'valueProof': {'R': r, 'z': z, 'v': 1},
            'height': 1,
          }, otherLedger.spendSeed!),
        ],
        'dests': [otherDest],
        'dest': otherDest,
        'spendSeed': otherLedger.spendSeed,
      });
      final foreign = (otherScan['notes'] as List).cast<Map>();
      expect(foreign.where((n) => n['verified'] == true), isEmpty);
      expect(foreign.any((n) => n['kind'] == 'pool-fee'), isFalse);

      final noCache = scanSealedVouts({
        'vouts': [
          leaf({
            'dest': dest,
            'kind': 'receive',
            'noteCommit': noteCommitOfDest20(d20),
            'commit': commit,
            'r': blind,
            'valueProof': {'R': r, 'z': z, 'v': 1},
            'height': 3,
          }, spend),
        ],
        'dests': [dest],
        'dest': dest,
        'spendSeed': spend,
      });
      expect(
        (noCache['notes'] as List).where(
          (n) => n is Map && n['verified'] == true,
        ),
        isEmpty,
      );

      final wired = scanSealedWire({
        'vouts': [
          leaf({
            'dest': dest,
            'kind': 'receive',
            'noteCommit': noteCommitOfDest20(d20),
            'commit': commit,
            'r': blind,
            'valueProof': {'R': r, 'z': z, 'v': 1},
            'height': 1,
          }, spend),
        ],
        'dests': [dest],
        'dest': dest,
        'spendSeed': spend,
        'openedProofs': [
          {'k': key, 'n': 2500000000},
        ],
      });
      final wiredNotes = (wired['notes'] as List).cast<Map>();
      expect(wiredNotes, isNotEmpty);
      expect(wiredNotes.first['verifiedNanos'].toString(), '2500000000');
    },
  );

  test('a saved note paints spendable without opening it again', () {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    final commit = Uint8List.fromList(List<int>.filled(32, 4));
    ledger.rememberNote({
      'address': dest,
      'dest': dest,
      'kind': 'pool-fee',
      'commit': commit,
      'noteCommit': Uint8List.fromList(List<int>.filled(32, 5)),
      'r': Uint8List.fromList(List<int>.filled(32, 6)),
      'nanos': 1000000000,
      'height': 1,
      'verified': true,
      'proofChecked': true,
      'verifiedNanos': 1000000000,
      'proofKey': 'aa|bb|cc',
    });
    ledger.restoreOpenedProofs([
      {'k': 'aa|bb|cc', 'n': 1000000000},
    ]);
    final saved = ledger.exportNotesForSession();
    final fresh = ShearLedger()..bindIdentity(id);
    // anchor-ready depth (admit_v3 readyHeight; C-013): the note at 1 is ready at inclusion 17.
    fresh.restoreSealedTip(16);
    fresh.settleTo(16);
    fresh.restoreSessionNotes(saved, covered: 16, paymentCode: id.paymentCode);
    expect(fresh.restoredBook, isTrue);
    expect(
      fresh.spendableFigureReady(id.address, paymentCode: id.paymentCode),
      isFalse,
    );
    expect(fresh.notes, isNotEmpty);
    expect(
      fresh.spendableOwnedNanos(id.address, paymentCode: id.paymentCode),
      she('0.01'),
    );
    expect(
      fresh.pendingTxs(id.address).where((t) => t.kind == 'pool-fee'),
      isEmpty,
    );
    final again = notesNotYetAccepted(
      [
        {'commit': commit, 'kind': 'pool-fee'},
        {
          'commit': Uint8List.fromList(List<int>.filled(32, 8)),
          'kind': 'pool-fee',
        },
      ],
      {_commitHex(commit)},
    );
    expect(again, hasLength(1));
  });

  // R01c (docs/R01c-DESIGN.md 5.1): "Notes, balances and history then have
  // one source, the proven-body scan"; collateSpendNotes' node read is gone.
  // The fee notes are in proven bodies above the book's pin. The next block
  // carries the accepted note again beside the new one, as the notes list
  // did, and only the new one is opened.
  test('the next block opens only the note that was not accepted', () async {
    final firstAt = kTestBookPinHeight + 1;
    final chain = BodyChain(tip: firstAt);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      try {
        await req.drain<void>();
        if (await answerChainRead(chain, req)) return;
        req.response.headers.contentType = ContentType.json;
        req.response.statusCode = 404;
        req.response.write('{"ok":false}');
        await req.response.close();
      } catch (_) {
        try {
          req.response.statusCode = 500;
          await req.response.close();
        } catch (_) {}
      }
    });
    final id = createIdentity();
    final ledger = ShearLedger(
      pool: ShearPoolClient(baseUrl: 'http://127.0.0.1:${server.port}'),
    )..bindIdentity(id);
    ledger.pinTestBook();
    final dest = ledger
        .syncDests(id.address, paymentCode: id.paymentCode)
        .first;
    final opened = _feeNote(dest, ledger.spendSeed!, height: firstAt);
    final vp = opened['valueProof'] as Map;
    ledger.restoreOpenedProofs([
      {'k': proofCacheKey(opened), 'n': _feeNanos()},
    ]);
    final second = _feeNote(dest, ledger.spendSeed!, height: firstAt + 1);
    expect(proofCacheKey(second), isNot(proofCacheKey(opened)));
    expect(vp['v'], _feeNanos());
    Map<String, dynamic> row(Map<String, dynamic> n) => Map<String, dynamic>.from(n)
      ..remove('height')
      ..remove('dest');
    chain.addRow(firstAt, {
      'kind': 'send',
      'vout': [row(opened)],
    });
    final saw = await ledger.collateSpendNotes(
      restFrame: id.address,
      paymentCode: id.paymentCode,
      hostHeight: chain.tip,
    );
    expect(saw, isTrue);
    expect(ledger.notes.where((n) => n['verified'] == true), isNotEmpty);
    chain.addRow(firstAt + 1, {
      'kind': 'send',
      'vout': [row(opened), row(second)],
    });
    debugNotesOpenedThisScan = -1;
    await ledger.collateSpendNotes(
      restFrame: id.address,
      paymentCode: id.paymentCode,
      hostHeight: chain.tip,
    );
    expect(debugNotesOpenedThisScan, 1);
  }, timeout: const Timeout(Duration(minutes: 3)));
}
int _feeNanos() => kBlockPotUnits.toInt() * kPoolFeeBps ~/ 10000;

/// A pool-fee note whose claimed v opens. A stand-in proof never opens and
/// the 1..200 bps hunt does not return inside the test. As a mined payout it
/// carries the node range proof (inbox 030) and the admit key [seed] derives
/// for it (an FS-1 leaf, N-1, 14 Oct).
Map<String, dynamic> _feeNote(String dest, Uint8List seed, {required int height}) {
  final d20 = hash20FromAddress(dest)!;
  final fee = _feeNanos();
  final blind = randomScalar();
  final value = proveValue(fee, blind);
  final range = AdmitNative.tryLoad()!.proveRange(BigInt.from(fee), scalarBytes(blind));
  expect(range, isNotNull, reason: 'node range proof');
  return attachAdmitPub({
    'dest': dest,
    'kind': 'pool-fee',
    'noteCommit': noteCommitOfDest20(d20),
    'commit': value['C'],
    'r': scalarBytes(blind),
    'valueProof': {'R': value['R'], 'z': value['z'], 'v': fee},
    'rangeProof': range,
    'height': height,
  }, spendSeed: seed);
}

Uint8List _checkedHeader() {
  final h = Uint8List(shearHeaderLen);
  h[0] = 1;
  var ts = 1700000000000;
  for (var i = 0; i < 8; i++) {
    h[100 + i] = ts & 0xff;
    ts >>= 8;
  }
  h[108] = 1;
  for (var nonce = 0; nonce < 100000; nonce++) {
    shearSetNonce(h, nonce);
    if (shearMeetsTarget(shearHash(h), 1)) return h;
  }
  throw StateError('pow');
}

String _commitHex(Uint8List b) =>
    b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();
