// The checkpoint a release ships (C-1225): block 11 of the live testnet, on the pinned genesis,
// in the new chain's form (48-byte SHA-384 header ids). The release gate passes on it, and the
// network a wallet joins carries it, so the sync can refuse a chain whose block 11 is another.
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_networks.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/shear_checkpoint.dart';

const String _block11 = 'ba75e6c026495e397d48c544c340914b11837a746a3ecf5cb09257541ad3d57234e11c002591f31b1685212f369a4066';
const String _genesis = 'f39e539f915c74e6949a7aa16730d373c4781bc823ebc2863c027015356a1eec01d2645b5d108d555b6a261b2eafeabb';

CheckpointPin _with({String? hashHex, String? genesisHashHex, String? network}) => CheckpointPin(
      network: network ?? kReleaseCheckpoint.network,
      height: kReleaseCheckpoint.height,
      hashHex: hashHex ?? kReleaseCheckpoint.hashHex,
      timeMs: kReleaseCheckpoint.timeMs,
      bits: kReleaseCheckpoint.bits,
      anchorHeight: kReleaseCheckpoint.anchorHeight,
      anchorTimeMs: kReleaseCheckpoint.anchorTimeMs,
      anchorBits: kReleaseCheckpoint.anchorBits,
      priorTimesMs: kReleaseCheckpoint.priorTimesMs,
      genesisHashHex: genesisHashHex ?? kReleaseCheckpoint.genesisHashHex,
    );

void main() {
  test('the shipped checkpoint is the approved block 11 of the live testnet, to the value', () {
    expect(kCheckpointIsPlaceholder, isFalse);
    expect(kV12GenesisMs, 1797726300000);
    const pin = kReleaseCheckpoint;
    expect(pin.network, 'shear-testnet-q1');
    expect(pin.height, 11);
    expect(pin.hashHex, _block11);
    expect(pin.timeMs, 1797733018092);
    expect(pin.bits, 1061259);
    expect(pin.anchorHeight, 1);
    expect(pin.anchorTimeMs, 1797726300000);
    expect(pin.anchorBits, 17 * 65536);
    expect(pin.priorTimesMs, [
      1797728051338,
      1797729645263,
      1797729751767,
      1797730146749,
      1797730348589,
      1797730774952,
      1797730860145,
      1797731180603,
      1797731504549,
      1797733006568,
    ]);
    expect(pin.genesisHashHex, _genesis);
  });

  test('the release gate passes on it: a release build starts, it does not show checkpoint missing', () {
    expect(checkpointIdBytes(kReleaseCheckpoint), 48);
    expect(checkpointPinWellFormed(kReleaseCheckpoint), isTrue);
    expect(releaseCheckpointReady(), isTrue);
    requireReleaseCheckpoint();
  });

  test('a pin of the old 32-byte form may not ship, and mixed or odd widths are not a pin', () {
    final old = _with(hashHex: 'ab' * 32, genesisHashHex: 'cd' * 32);
    expect(checkpointIdBytes(old), 32);
    expect(checkpointPinWellFormed(old), isTrue);
    expect(releaseCheckpointReady(old), isFalse);
    expect(() => requireReleaseCheckpoint(old), throwsStateError);
    // A 48-byte block id with a 32-byte genesis, and the other way round.
    expect(checkpointPinWellFormed(_with(genesisHashHex: 'cd' * 32)), isFalse);
    expect(checkpointPinWellFormed(_with(hashHex: 'ab' * 32)), isFalse);
    // Neither width.
    expect(checkpointIdBytes(_with(hashHex: 'ab' * 40)), 0);
    expect(checkpointPinWellFormed(_with(hashHex: 'ab' * 40)), isFalse);
    expect(checkpointPinWellFormed(_with(hashHex: '${'ab' * 47}zz')), isFalse);
    // A release names its genesis.
    expect(releaseCheckpointReady(_with(genesisHashHex: '')), isFalse);
  });

  test('the checkpoint is on the pinned testnet genesis, and the testnet a wallet joins carries it', () {
    expect(kReleaseCheckpoint.genesisHashHex, qrHexOf(qrPinnedGenesis['testnet']!.id));
    final net = QrNetwork.public('testnet');
    expect(kReleaseCheckpoint.network, net.name);
    final cp = net.checkpoint;
    expect(cp, isNotNull);
    expect(cp!.height, 11);
    expect(qrHexOf(cp.id), _block11);
  });

  test('no checkpoint for the developer chain, another genesis, another network name or an old-form pin', () {
    expect(QrNetwork.regtest(genesisTimeMs: BigInt.from(1797726300000)).checkpoint, isNull);
    final other = qrPinnedGenesis['testnet']!;
    final moved = QrNetwork.public('testnet', pinned: {
      'testnet': (id: qrHexBytes('5a' * 48, 48), timeMs: other.timeMs, note: other.note),
      'mainnet': null,
    });
    expect(moved.checkpoint, isNull);
    final id = qrPinnedGenesis['testnet']!.id;
    expect(qrCheckpointFor('shear-testnet-q1', id), isNotNull);
    expect(qrCheckpointFor('shear-mainnet-q1', id), isNull);
    expect(qrCheckpointFor('shear-testnet-q1', id, pin: _with(hashHex: 'ab' * 32, genesisHashHex: 'cd' * 32)), isNull);
    expect(qrCheckpointFor('shear-testnet-q1', id, pin: _with(genesisHashHex: '5a' * 48)), isNull);
  });
}
