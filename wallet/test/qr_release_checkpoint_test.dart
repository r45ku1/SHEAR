// The checkpoint a mainnet release ships (Owner ruling D3): none yet. Mainnet has no blocks, so
// the shipped pin is the empty placeholder for shear-mainnet-q1, the release gate refuses it, and
// the release job lets the build start without one while the chain is awaited
// (tool/checkpoint_guard.dart --release). What a pin must be once a block of mainnet is pinned is
// held here with a fixture pin built in this file (48-byte ids), never a shipped one.
// test/qr_mainnet_test.dart holds the placeholder's empty id fields and when a missing pin stops
// a product build; test/spendable_hard_lock_test.dart holds an empty and an old-chain pin.
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_networks.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/shear_checkpoint.dart';

final String _mainnetGenesis = qrHexOf(qrPinnedGenesis['mainnet']!.id);
final String _block11 = 'ab' * 48;

// Block 11 of a mainnet that does not exist yet: well formed, on the pinned genesis and its time.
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
  test('the shipped pin is the empty placeholder for shear-mainnet-q1, on the ruled genesis time', () {
    expect(kCheckpointIsPlaceholder, isTrue);
    expect(kCheckpointAwaitsChain, isTrue);
    expect(kV12GenesisMs, 1797811200000);
    expect(BigInt.from(kV12GenesisMs), qrPinnedGenesis['mainnet']!.timeMs);
    const pin = kReleaseCheckpoint;
    expect(pin.timeMs, 0);
    expect(pin.bits, 0);
    expect(pin.anchorHeight, 0);
    expect(pin.anchorTimeMs, 0);
    expect(pin.anchorBits, 0);
    expect(pin.priorTimesMs, isEmpty);
    expect(checkpointIdBytes(pin), 0);
    expect(checkpointPinWellFormed(pin), isFalse);
    // No old-chain pin ships, so the old-chain ledger holds no genesis time.
    expect(kOldChainGenesisMs, 0);
  });

  test('a release with no checkpoint: the gate refuses the empty pin, and the release job starts the build', () async {
    expect(() => requireReleaseCheckpoint(), throwsA(isA<StateError>().having((e) => e.message, 'message', 'checkpoint_pin')));
    final release = await _guard(['--release']);
    expect(release.exitCode, 0, reason: '${release.stdout}${release.stderr}');
    expect(release.stdout, contains('no block of the chain is pinned yet; the build starts without a checkpoint'));
    // The pull-request self-test: the placeholder is refused by the gate, and that is a pass.
    final selfTest = await _guard(const []);
    expect(selfTest.exitCode, 0, reason: '${selfTest.stdout}${selfTest.stderr}');
    expect(selfTest.stderr, isNot(contains('accepted an empty pin')));
  }, timeout: const Timeout(Duration(minutes: 8)));

  test('while the shipped pin is the placeholder, no pin is release-ready, a well-formed mainnet one included', () {
    final pin = _fixture();
    expect(checkpointIdBytes(pin), 48);
    expect(checkpointPinWellFormed(pin), isTrue);
    expect(releaseCheckpointReady(pin), isFalse);
    expect(() => requireReleaseCheckpoint(pin), throwsStateError);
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
    // The shipped pin carries nothing: mainnet and the testnet a wallet joins have no checkpoint.
    expect(qrCheckpointFor('shear-mainnet-q1', id), isNull);
    expect(QrNetwork.public('mainnet').checkpoint, isNull);
    expect(QrNetwork.public('testnet').checkpoint, isNull);
    expect(QrNetwork.regtest(genesisTimeMs: BigInt.from(kV12GenesisMs)).checkpoint, isNull);
  });
}
