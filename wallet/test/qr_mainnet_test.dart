// A wallet of this build is a mainnet wallet (Owner rulings D1 to D4): it joins mainnet on the
// node's pinned genesis, which has no opening note, on wallet port 44044, with no testnet
// ribbon or wording, and it ships a pinned block of mainnet as its checkpoint.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_miner_stats.dart';
import 'package:shear_wallet/qr/qr_networks.dart';
import 'package:shear_wallet/qr/qr_open_wallet.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';
import 'package:shear_wallet/qr_shell.dart';
import 'package:shear_wallet/shear_checkpoint.dart';

void main() {
  final v = jsonDecode(File('../crypto/vectors/qr_networks.json').readAsStringSync()) as Map<String, dynamic>;
  final m = v['mainnet'] as Map<String, dynamic>;
  final t = v['testnet'] as Map<String, dynamic>;

  test('the wallet\'s mainnet pin is the node\'s: the ruled start, with no opening note', () {
    final pin = qrPinnedGenesis['mainnet']!;
    expect(qrHexOf(pin.id), m['genesisId']);
    expect(pin.timeMs, BigInt.parse(m['genesisTimeMs'] as String));
    expect(pin.timeMs, BigInt.from(DateTime.utc(2026, 12, 21).millisecondsSinceEpoch));
    expect(pin.note, isNull);
    expect(m.containsKey('genesisNote'), isFalse);

    final net = QrNetwork.public('mainnet');
    expect(net.name, 'shear-mainnet-q1');
    expect(net.name, m['name']);
    expect(net.walletPort, 44044);
    expect(net.walletPort, m['walletPort']);
    expect(net.genesis.bits, 17 * 65536);
    expect(net.genesis.bits, m['genesisBits']);
    expect(net.genesis.height, 0);
    expect(net.genesis.timeMs, pin.timeMs);
    expect(net.genesisNote, isNull);
    expect(qrHexOf(net.book), m['book']);
    expect(net.reserve.epochBlocks, 144000);
  });

  test('the testnet, kept beside it, serves wallets on 2974', () {
    expect(qrPublicWalletPort('testnet'), 2974);
    expect(qrPublicWalletPort('testnet'), t['walletPort']);
    expect(qrPublicWalletPort('mainnet'), isNot(qrPublicWalletPort('testnet')));
  });

  test('only mainnet opens without a note, and mainnet takes none', () {
    final id = Uint8List.fromList(List.filled(48, 0x5a));
    final time = BigInt.parse('1797000000000');
    expect(
      () => QrNetwork.public('testnet', pinned: {'testnet': (id: id, timeMs: time, note: null)}),
      throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_genesis_note')),
    );
    expect(
      () => QrNetwork.public('mainnet', pinned: {'mainnet': (id: id, timeMs: time, note: Uint8List(48))}),
      throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_genesis_note')),
    );
    expect(() => QrNetwork.public('mainnet', pinned: {'mainnet': null}), throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_genesis_unset')));
  });

  test('a wallet joins mainnet, without asking a node which chain to join', () async {
    expect(qrHomeNetwork(), 'mainnet');
    expect(qrDefaultNetwork(regtestGenesisTimeMs: BigInt.zero).name, 'shear-mainnet-q1');
    var asked = 0;
    final joined = await qrJoinNetwork([QrNodeAddress('127.0.0.1', 1)], (_) async {
      asked++;
      throw const SocketException('refused');
    });
    expect(joined!.name, 'shear-mainnet-q1');
    expect(asked, 0);

    // With mainnet's pin empty the testnet pin is joined, and with both empty the developer chain.
    final onlyTestnet = {'mainnet': null, 'testnet': qrPinnedGenesis['testnet']};
    expect(qrHomeNetwork(pinned: onlyTestnet), 'testnet');
    expect(qrDefaultNetwork(regtestGenesisTimeMs: BigInt.zero, pinned: onlyTestnet).name, 'shear-testnet-q1');
    expect(qrHomeNetwork(pinned: {'mainnet': null, 'testnet': null}), isNull);
    expect(qrDefaultNetwork(regtestGenesisTimeMs: BigInt.zero, pinned: {'mainnet': null, 'testnet': null}).name, 'shear-regtest-q1');
  });

  test('a public network asks the public Sentinels; a developer chain does not', () {
    expect(qrIsPublicNetwork('shear-mainnet-q1'), isTrue);
    expect(qrIsPublicNetwork('shear-testnet-q1'), isTrue);
    expect(qrIsPublicNetwork('shear-regtest-q1'), isFalse);
    expect(qrEffectivePool('', publicNetwork: true), 'https://pool.shear.digital');
    expect(qrEffectivePool('my.pool.example', publicNetwork: true), 'my.pool.example');
    expect(qrEffectivePool('', publicNetwork: false), '');
  });

  test('mainnet shows no testnet wording', () {
    final label = qrCornerLabel('shear-mainnet-q1');
    expect(label, kQrMainnetLabel);
    expect(label, 'SHE IS PRIVATE', reason: 'the banner of mainnet is these words exactly');
    expect(label.toLowerCase(), isNot(contains('testnet')));
    expect(qrCornerLabel('shear-testnet-q1'), kQrTestnetLabel);
    expect(qrCornerLabel('shear-regtest-q1'), kQrRegtestLabel);
    expect(qrCornerLabel(null), kQrRegtestLabel);

    final vote = qrVoteCopy('shear-mainnet-q1');
    expect(vote.toLowerCase(), isNot(contains('testnet')));
    expect(vote, contains('an epoch is 150 days'));
    expect(qrVoteCopy('shear-testnet-q1'), contains('On this testnet an epoch is 4 days'));
  });

  test('a mainnet build ships a pinned block of mainnet, and a release build with no pin stops', () {
    // test/qr_release_checkpoint_test.dart checks the pin against the chain's own headers.
    expect(kCheckpointAwaitsChain, isFalse);
    expect(kReleaseCheckpoint.network, 'shear-mainnet-q1');
    expect(kReleaseCheckpoint.height, greaterThanOrEqualTo(200));
    expect(kReleaseCheckpoint.genesisHashHex, qrHexOf(qrPinnedGenesis['mainnet']!.id));
    expect(releaseCheckpointReady(), isTrue);
    // A release build starts with the shipped pin.
    expect(releaseCheckpointBlocksStart(product: true), isFalse);
    expect(releaseCheckpointBlocksStart(product: false), isFalse);
    // Mainnet has blocks: a release build with no pin stops at the checkpoint-missing screen.
    const none = CheckpointPin(network: 'shear-mainnet-q1', height: 0, hashHex: '', timeMs: 0, bits: 0, anchorHeight: 0, anchorTimeMs: 0, anchorBits: 0, priorTimesMs: <int>[]);
    expect(releaseCheckpointBlocksStart(product: true, pin: none), isTrue);
    expect(releaseCheckpointBlocksStart(product: false, pin: none), isFalse);
  });
}
