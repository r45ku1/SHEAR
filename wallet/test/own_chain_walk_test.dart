import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_checkpoint.dart';
import 'package:shear_wallet/shear_eip712.dart' show hexToBytes;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';

/// The pin-less own-chain header walk (R01b) runs only on the regtest book.
/// A wallet on a production book with no release pin refuses to sync, with
/// a clear error, and never falls back to that walk. The pinned production
/// path is unchanged.

ShearLedger _ownNodeLedger(String book, [ShearIdentity? ident]) {
  final id = ident ?? createIdentity();
  final pool = ShearPoolClient(baseUrl: 'http://127.0.0.1:9')..useOwnNode('http://127.0.0.1:9');
  final ledger = ShearLedger(pool: pool)
    ..bookMagic = book
    ..bindIdentity(id)
    ..spendSeed = hexToBytes(id.seedHex);
  return ledger;
}

void main() {
  test('the shipped checkpoint is the empty mainnet placeholder, which this ledger does not install', () {
    // The rules below guard a ledger with no pin. Mainnet has no block to pin yet, so the release
    // pin is the empty placeholder (no id of either width): the old-chain ledger installs none.
    expect(kCheckpointIsPlaceholder, isTrue);
    expect(kReleaseCheckpoint.network, 'shear-mainnet-q1');
    expect(checkpointIdBytes(kReleaseCheckpoint), 0);
    final ledger = ShearLedger();
    ledger.debugInstallReleaseCheckpoint();
    expect(ledger.debugHasCheckpoint, isFalse);
  });

  for (final book in <String>[kBookMagic, 'shear-v1']) {
    test('a production book ($book) with no pin refuses to sync: no header walk, a clear error', () async {
      final ledger = _ownNodeLedger(book);
      expect(ledger.pool!.usesOwnNode, isTrue);
      var headerReads = 0;
      final tip = await ledger.catchUpVerifiedChain(
        30,
        fetch: (from, to) async {
          headerReads += 1;
          return <({int height, Uint8List header})>[];
        },
      );
      expect(tip, 0, reason: 'nothing is verified');
      expect(headerReads, 0, reason: 'the pin-less walk never runs on a production book');
      expect(ledger.headerSyncError, contains('no release checkpoint'));
      expect(ledger.headerSyncError, contains(book));
      final id = createIdentity();
      var bodyReads = 0;
      final scanned = await ledger.scanVerifiedBodies(
        restFrame: id.address,
        paymentCode: id.paymentCode,
        hostTip: 30,
        fetch: (height) async {
          bodyReads += 1;
          return null;
        },
        fetchHeaders: (from, to) async {
          headerReads += 1;
          return <({int height, Uint8List header})>[];
        },
      );
      expect(scanned, isFalse);
      expect(headerReads, 0);
      expect(bodyReads, 0);
      expect(ledger.bodyScanError, contains('no release checkpoint'));
      expect(ledger.bodyScanError, contains(book));
      expect(ledger.headerSyncError, ledger.bodyScanError, reason: 'one refusal, on both reads');
    });
  }

  test('a header read that times out is counted, so a stalled walk is visible and never silent', () async {
    final ledger = _ownNodeLedger(kRegtestBookMagic);
    ledger.headerReadTimeout = const Duration(milliseconds: 50);
    var reads = 0;
    final tip = await ledger.catchUpVerifiedChain(
      30,
      fetch: (from, to) {
        reads += 1;
        return Completer<List<({int height, Uint8List header})>>().future; // the node never answers
      },
    );
    expect(tip, 0, reason: 'nothing verified from a read that never came');
    expect(reads, greaterThanOrEqualTo(1));
    expect(ledger.headerReadTimeouts, reads, reason: 'every timed-out page is counted');
  });

  test('the regtest book with no pin walks its own chain from the node', () async {
    final ledger = _ownNodeLedger(kRegtestBookMagic);
    var headerReads = 0;
    await ledger.catchUpVerifiedChain(
      30,
      fetch: (from, to) async {
        headerReads += 1;
        expect(from, 1, reason: 'the walk starts at the node genesis');
        return <({int height, Uint8List header})>[];
      },
    );
    expect(headerReads, greaterThan(0));
    expect(ledger.headerSyncError, isNot(contains('no release checkpoint')));
  });

  test('the regtest walk keeps its genesis anchor past the checked window (24 real regtest headers)', () async {
    // node/tests/gen_regtest_headers.mjs: real ShearHash work, bits from the
    // book's own ASERT quote anchored on its genesis header. The checked
    // window keeps the last 16 headers; the walk's anchor is the genesis row
    // and must stay, as the pin row does on the pinned path.
    final fixture = jsonDecode(File('test/fixtures/regtest_headers_24.json').readAsStringSync()) as Map<String, dynamic>;
    expect(fixture['book'], kRegtestBookMagic);
    final rows = [
      for (final r in fixture['headers'] as List)
        (height: (r as Map)['height'] as int, header: _hexBytes(r['header'] as String)),
    ];
    expect(rows.length, 24);
    // One wallet: the ledger that walks and the ledger that adopts its follow
    // are bound to the same identity, as the credit worker and the UI are.
    final id = createIdentity();
    final ledger = _ownNodeLedger(kRegtestBookMagic, id);
    var tip = 0;
    for (var pass = 0; pass < 8; pass++) {
      tip = await ledger.catchUpVerifiedChain(
        24,
        fetch: (from, to) async => [for (final r in rows) if (r.height >= from && r.height <= to) r],
      );
      if (tip >= 24) break;
    }
    expect(ledger.headerSyncError, '');
    expect(tip, 24, reason: 'every header past the 16-header window is still checked against the genesis anchor');
    expect(ledger.bookTip, 24);
    expect(ledger.chainGenesisMs, headerTimestampMs(rows.first.header), reason: 'the chain clock counts from block 1');
    // R07: the genesis hash a spend signature names is block 1 of the chain
    // this walk verified. It is the hash header 2 links to, which the wallet
    // hashed itself; no node field was read for it.
    String hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
    final block1 = hex(rows[1].header.sublist(4, 36));
    expect(ledger.spendGenesisHex, block1, reason: 'block 1 of the verified chain');
    expect(hex(await ledger.spendGenesisForSigning()), block1);
    // A node that later serves some other header 1 does not move it: the
    // header the chain verified is the one that counts.
    final foreign = Uint8List.fromList(rows.first.header)..[80] ^= 0x55;
    expect(ShearLedger.isHeightOneHeader(hex(foreign)), isTrue);
    expect(ledger.noteGenesisHeader(hex(foreign)), isTrue);
    expect(hex(await ledger.spendGenesisForSigning()), block1, reason: 'the verified chain wins over a served header');
    // The ledger that adopts this follow signs for the same block 1.
    final out = jsonDecode(jsonEncode(
      ledger.exportCreditFollow(restFrame: id.address, paymentCode: id.paymentCode, full: true),
    )) as Map<String, dynamic>;
    expect(out['verifiedGenesisHash'], block1);
    expect(out['address'], id.address, reason: 'the follow names the wallet it was made for');
    final ui = ShearLedger()..bindIdentity(id);
    expect(ui.spendGenesisHex, isNull, reason: 'nothing known before the follow');
    await ui.adoptCreditFollow(out);
    expect(ui.spendGenesisHex, block1, reason: 'the adopting ledger');
    // A ledger bound to another wallet does not take this follow, so it does
    // not take its genesis either: it signs only for a chain it verified.
    final stranger = ShearLedger()..bindIdentity(createIdentity());
    await stranger.adoptCreditFollow(out);
    expect(stranger.spendGenesisHex, isNull, reason: 'a follow made for another wallet is not adopted');
  });

  test('a pinned ledger keeps the production path: the pin anchors the walk, own node and book notwithstanding', () async {
    // The fixture pin and header of spendable_hard_lock_test: the same bytes,
    // the same acceptance (tip 19 to 20), with an own node set and the regtest
    // book named. The pin wins; the regtest rule and the genesis bootstrap
    // never engage.
    final id = createIdentity();
    final pool = ShearPoolClient(baseUrl: 'http://127.0.0.1:9')..useOwnNode('http://127.0.0.1:9');
    final ledger = ShearLedger(pool: pool)
      ..bookMagic = kRegtestBookMagic
      ..bindIdentity(id)
      ..installCheckpoint(_fixturePin());
    expect(ledger.bookTip, 19);
    final child = _hexBytes(_v3CkptHeader);
    final tip = await ledger.catchUpVerifiedChain(
      20,
      fetch: (from, to) async => [(height: 20, header: child)],
    );
    expect(tip, 20);
    expect(ledger.bookTip, 20);
    expect(ledger.headerSyncError, '');
    // A genesis header with the zero parent at height 1 is not a bootstrap
    // on the pinned path: the pin's chain is the only chain.
    final pinned = ShearLedger(pool: pool)
      ..bookMagic = kRegtestBookMagic
      ..bindIdentity(id)
      ..installCheckpoint(_fixturePin());
    final genesis = _hexBytes(_v3GenesisHeader);
    final low = await pinned.catchUpVerifiedChain(
      1,
      fetch: (from, to) async => [(height: 1, header: genesis)],
    );
    expect(low, 19, reason: 'a shorter host tip below the pin changes nothing');
    expect(pinned.bookTip, 19);
  });

  test('a missing ShearHash on the regtest walk is named, not a header-sync wait', () async {
    final ledger = _ownNodeLedger(kRegtestBookMagic);
    ledger.reportHeaderHasherMissing(hostTip: 30);
    expect(ledger.headerVerifyLine, 'ShearHash unavailable');
    final id = createIdentity();
    final scanned = await ledger.scanVerifiedBodies(
      restFrame: id.address,
      paymentCode: id.paymentCode,
      hostTip: 30,
      fetch: (height) async => null,
      fetchHeaders: (from, to) async => <({int height, Uint8List header})>[],
    );
    expect(scanned, isFalse);
    expect(ledger.bodyScanError, 'ShearHash unavailable');
  });
}

// Fixtures shared with spendable_hard_lock_test.dart (committed vectors).
const _v3GenesisMs = 1600000000000;
const _v3AnchorMs = 1599904780000;
const _v3GenesisDigest = '00004d7c7a860507e2c4a7188a1b618dde4982d88d55f1afc7c7129b50ba97f7';
const _v3GenesisHeader =
    '0100000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000806e8774010000000011004a7c0100000000000000000000000000';
const _v3CkptHeader =
    '0100000000004d7c7a860507e2c4a7188a1b618dde4982d88d55f1afc7c7129b50ba97f70000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000090df6f87740100000000040004000000000000000000000000000000';

CheckpointPin _fixturePin() {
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
  );
}

Uint8List _hexBytes(String hex) {
  final out = Uint8List(hex.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}
