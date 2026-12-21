// The checkpoint a mainnet release ships (security audit #1): block 224 of shear-mainnet-q1, as
// every public node served it on 21 Dec 2026. crypto/vectors/qr_mainnet_checkpoint.json holds
// headers 1 to 224; here the wallet checks them from the pinned genesis with its own header
// rules and ShearHash, and the shipped pin must name the last of them, with its time, bits and
// the ten times before it. The release gate takes the pin, and the release job starts the build
// with it (tool/checkpoint_guard.dart --release). What any pin must be is held with a fixture pin
// built in this file (48-byte ids). test/qr_mainnet_test.dart holds when a missing pin stops a
// product build; test/spendable_hard_lock_test.dart holds an empty and an old-chain pin;
// test/qr_wallet_sync_test.dart holds that a wallet does not follow a chain without the pinned block.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_header_check.dart';
import 'package:shear_wallet/qr/qr_networks.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/shear_checkpoint.dart';
import 'package:shear_wallet/shear_v3_ffi.dart' show shearV3Native;

final String _mainnetGenesis = qrHexOf(qrPinnedGenesis['mainnet']!.id);
final String _block11 = 'ab' * 48;

final Map<String, dynamic> _vector =
    jsonDecode(File('../crypto/vectors/qr_mainnet_checkpoint.json').readAsStringSync()) as Map<String, dynamic>;

Uint8List _b(String s) => Uint8List.fromList(List<int>.generate(s.length ~/ 2, (i) => int.parse(s.substring(2 * i, 2 * i + 2), radix: 16)));

List<Uint8List> _headers() => [for (final h in _vector['headers'] as List) _b(h as String)];

BigInt _now() => BigInt.from(DateTime.now().millisecondsSinceEpoch);

// Block 11 of a mainnet chain made up here: well formed, on the pinned genesis and its time.
CheckpointPin _fixture({String? network, String? hashHex, String? genesisHashHex}) => CheckpointPin(
      network: network ?? 'shear-mainnet-q1',
      height: 11,
      hashHex: hashHex ?? _block11,
      timeMs: kV12GenesisMs + 11 * 90000,
      bits: 17 * 65536,
      anchorHeight: kConsensusAnchorHeight,
      anchorTimeMs: kV12GenesisMs,
      anchorBits: kConsensusAnchorBits,
      priorTimesMs: [for (var h = 1; h <= 10; h++) kV12GenesisMs + h * 90000],
      genesisHashHex: genesisHashHex ?? _mainnetGenesis,
    );

Future<ProcessResult> _guard(List<String> args) =>
    Process.run('dart', ['tool/checkpoint_guard.dart', ...args]).timeout(const Duration(minutes: 3));

void main() {
  test('the mainnet headers vector holds on the pinned genesis under the wallet\'s own header rules and ShearHash', () {
    expect(_vector['network'], 'shear-mainnet-q1');
    expect(_vector['genesisId'], _mainnetGenesis);
    final headers = _headers();
    expect(headers.length, _vector['checkpointHeight']);
    final genesis = QrNetwork.public('mainnet').genesis;
    final verdict = qrCheckHeaders(QrHeaderRun(genesis), headers, genesis: genesis, nowMs: _now(), work: QrWorkPolicy.every(), hash: shearV3Native);
    expect(verdict.ok, isTrue, reason: '${verdict.reason} at ${verdict.height}');
    expect(verdict.height, 224);
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('the shipped pin is block 224 of shear-mainnet-q1: its id, time, bits and the ten times before it', () {
    expect(kCheckpointIsPlaceholder, isFalse);
    expect(kCheckpointAwaitsChain, isFalse);
    expect(kV12GenesisMs, 1797811200000);
    expect(BigInt.from(kV12GenesisMs), qrPinnedGenesis['mainnet']!.timeMs);
    final headers = _headers();
    final genesis = QrNetwork.public('mainnet').genesis;
    final run = QrHeaderRun(genesis);
    // Link, time and bits only here: the test above checks the work.
    expect(qrCheckHeaders(run, headers, genesis: genesis, nowMs: _now(), work: QrWorkPolicy.trustedNode(), hash: (_) => null).ok, isTrue);
    const pin = kReleaseCheckpoint;
    expect(pin.network, 'shear-mainnet-q1');
    expect(pin.height, 224);
    expect(pin.hashHex, qrHexOf(run.tip.id));
    expect(pin.hashHex, qrHexOf(qrHeaderId(headers[223])));
    expect(BigInt.from(pin.timeMs), run.tip.timeMs);
    expect(pin.bits, run.tip.bits);
    expect(pin.priorTimesMs, [for (var h = 214; h <= 223; h++) run.chain[h - 1].timeMs.toInt()]);
    expect(pin.anchorHeight, kConsensusAnchorHeight);
    expect(pin.anchorTimeMs, kV12GenesisMs);
    expect(pin.anchorBits, kConsensusAnchorBits);
    expect(pin.genesisHashHex, _mainnetGenesis);
    expect(checkpointIdBytes(pin), 48);
    expect(checkpointPinWellFormed(pin), isTrue);
    expect(releaseCheckpointReady(), isTrue);
    // No old-chain pin ships, so the old-chain ledger holds no genesis time.
    expect(kOldChainGenesisMs, 0);
  });

  test('a release with the pin: the gate takes it, and the release job and the self-test pass', () async {
    expect(() => requireReleaseCheckpoint(), returnsNormally);
    final release = await _guard(['--release']);
    expect(release.exitCode, 0, reason: '${release.stdout}${release.stderr}');
    expect(release.stdout, isNot(contains('no block of the chain is pinned yet')));
    final selfTest = await _guard(const []);
    expect(selfTest.exitCode, 0, reason: '${selfTest.stdout}${selfTest.stderr}');
    expect(selfTest.stderr, isNot(contains('accepted an empty pin')));
  }, timeout: const Timeout(Duration(minutes: 8)));

  test('a well-formed mainnet pin on the genesis time is release-ready; an empty one, or one naming no genesis, is not', () {
    final pin = _fixture();
    expect(checkpointIdBytes(pin), 48);
    expect(checkpointPinWellFormed(pin), isTrue);
    expect(releaseCheckpointReady(pin), isTrue);
    expect(() => requireReleaseCheckpoint(pin), returnsNormally);
    final empty = _fixture(hashHex: '');
    expect(releaseCheckpointReady(empty), isFalse);
    expect(() => requireReleaseCheckpoint(empty), throwsA(isA<StateError>().having((e) => e.message, 'message', 'checkpoint_pin')));
    expect(releaseCheckpointReady(_fixture(genesisHashHex: '')), isFalse);
  });

  test('a pin of the old 32-byte form is not carried, and mixed or odd widths are not a pin', () {
    final id = qrPinnedGenesis['mainnet']!.id;
    final old = _fixture(hashHex: 'ab' * 32, genesisHashHex: 'cd' * 32);
    expect(checkpointIdBytes(old), 32);
    expect(checkpointPinWellFormed(old), isTrue);
    expect(releaseCheckpointReady(old), isFalse);
    expect(qrCheckpointFor('shear-mainnet-q1', id, pin: old), isNull);
    // A 48-byte block id with a 32-byte genesis, and the other way round.
    expect(checkpointPinWellFormed(_fixture(genesisHashHex: 'cd' * 32)), isFalse);
    expect(checkpointPinWellFormed(_fixture(hashHex: 'ab' * 32)), isFalse);
    // Neither width.
    expect(checkpointIdBytes(_fixture(hashHex: 'ab' * 40)), 0);
    expect(checkpointPinWellFormed(_fixture(hashHex: 'ab' * 40)), isFalse);
    expect(checkpointPinWellFormed(_fixture(hashHex: '${'ab' * 47}zz')), isFalse);
    // A pin that does not name its genesis is well formed, and names no chain a wallet joins.
    expect(checkpointPinWellFormed(_fixture(genesisHashHex: '')), isTrue);
    expect(qrCheckpointFor('shear-mainnet-q1', id, pin: _fixture(genesisHashHex: '')), isNull);
  });

  test('a well-formed pin on the pinned mainnet genesis is carried; another genesis, network name or the developer chain has none', () {
    final id = qrPinnedGenesis['mainnet']!.id;
    final cp = qrCheckpointFor('shear-mainnet-q1', id, pin: _fixture());
    expect(cp, isNotNull);
    expect(cp!.height, 11);
    expect(qrHexOf(cp.id), _block11);
    final upper = qrCheckpointFor('shear-mainnet-q1', id, pin: _fixture(hashHex: _block11.toUpperCase(), genesisHashHex: _mainnetGenesis.toUpperCase()));
    expect(upper, isNotNull);
    expect(qrHexOf(upper!.id), _block11);
    // Another network name, on either side.
    expect(qrCheckpointFor('shear-testnet-q1', id, pin: _fixture()), isNull);
    expect(qrCheckpointFor('shear-mainnet-q1', id, pin: _fixture(network: 'shear-testnet-q1')), isNull);
    // Another genesis, on either side.
    expect(qrCheckpointFor('shear-mainnet-q1', qrPinnedGenesis['testnet']!.id, pin: _fixture()), isNull);
    expect(qrCheckpointFor('shear-mainnet-q1', id, pin: _fixture(genesisHashHex: '5a' * 48)), isNull);
    // The shipped pin: a mainnet wallet carries block 224; the testnet and the developer chain carry none.
    final shipped = qrCheckpointFor('shear-mainnet-q1', id);
    expect(shipped, isNotNull);
    expect(shipped!.height, 224);
    expect(qrHexOf(shipped.id), kReleaseCheckpoint.hashHex);
    final mainnet = QrNetwork.public('mainnet').checkpoint;
    expect(mainnet, isNotNull);
    expect(mainnet!.height, 224);
    expect(qrHexOf(mainnet.id), kReleaseCheckpoint.hashHex);
    expect(QrNetwork.public('testnet').checkpoint, isNull);
    expect(QrNetwork.regtest(genesisTimeMs: BigInt.from(kV12GenesisMs)).checkpoint, isNull);
  });
}
