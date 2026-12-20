// The networks a wallet joins are the chain's own (crypto/vectors/qr_networks.json): the book id
// its link names, its genesis, the port of its nodes' wallet service. Mainnet's own pin is
// checked in test/qr_mainnet_test.dart.
// The testnet pin is the public cut: header id, time, and the genesis note commitment.
// The receive code is not in the program.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_networks.dart';
import 'package:shear_wallet/qr/qr_suite.dart';

Uint8List _b(Object? h) => qrHexBytes(h);

const String _cutId = 'f39e539f915c74e6949a7aa16730d373c4781bc823ebc2863c027015356a1eec01d2645b5d108d555b6a261b2eafeabb';
const String _cutNote = 'd64c7c80545f8dcc95c8d32246d3e73f5e0702bfa22ea36e2e5ada0647fb7ccf777ebeb89c5308a58ed5fc28d2a99d9d';
const String _cutBook = '2a78981f19c7443c457b635d75236c2dd81176ffed23e4fc45c194cb96a9a914c64edf4a70d4e4a37d94bcdf41d3323a';
final BigInt _cutTime = BigInt.parse('1797726300000');

void main() {
  final v = jsonDecode(File('../crypto/vectors/qr_networks.json').readAsStringSync()) as Map<String, dynamic>;

  test('book ids are the chain\'s', () {
    for (final c in (v['books'] as List).cast<Map<String, dynamic>>()) {
      expect(qrHexOf(qrBookId(c['name'] as String, _b(c['genesis']))), c['book']);
    }
    expect(() => qrBookId('', Uint8List(48)), throwsA(isA<QrError>()));
    expect(() => qrBookId('x' * 65, Uint8List(48)), throwsA(isA<QrError>()));
  });

  test('the developer network, with the genesis time its chain was started at', () {
    final r = v['regtest'] as Map<String, dynamic>;
    final net = QrNetwork.regtest(genesisTimeMs: BigInt.parse('1800000000000'));
    expect(net.name, r['name']);
    expect(qrHexOf(net.book), r['book']);
    expect(qrHexOf(net.genesis.id), r['genesisId']);
    expect(net.genesis.height, 0);
    expect(net.genesis.bits, r['genesisBits']);
    expect(net.genesis.timeMs, BigInt.parse('1800000000000'));
    expect(net.walletPort, r['walletPort']);
    expect(net.genesisNote, isNull);
  });

  test('the testnet opens on the cut, mainnet on its own pin, and no other network opens', () {
    final mainnet = v['mainnet'] as Map<String, dynamic>;
    expect(qrPublicNetworkName('mainnet'), mainnet['name']);
    expect(qrPublicWalletPort('mainnet'), mainnet['walletPort']);
    expect(QrNetwork.public('mainnet').name, mainnet['name']);
    expect(() => QrNetwork.public('mainnet', pinned: {'mainnet': null}), throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_genesis_unset')));
    expect(() => QrNetwork.public('devnet'), throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_network')));

    final t = v['testnet'] as Map<String, dynamic>;
    final id = qrHexBytes(_cutId, 48);
    final note = qrHexBytes(_cutNote, 48);
    final net = QrNetwork.public('testnet');
    expect(net.name, t['name']);
    expect(net.walletPort, t['walletPort']);
    expect(net.genesis.bits, t['genesisBits']);
    expect(net.genesis.height, 0);
    expect(net.genesis.timeMs, _cutTime);
    expect(net.genesis.id, orderedEquals(id));
    expect(net.genesisNote, orderedEquals(note));
    expect(qrHexOf(net.book), _cutBook);
  });

  test('the wallet\'s testnet pin is the node\'s pin', () {
    // crypto/qr/params.js pins the same three values for the node and ShearK-Miner, and the
    // vector is written from it: a wallet and a node that differ would be on two networks.
    final t = v['testnet'] as Map<String, dynamic>;
    final pin = qrPinnedGenesis['testnet']!;
    expect(qrHexOf(pin.id), t['genesisId']);
    expect(pin.timeMs, BigInt.parse(t['genesisTimeMs'] as String));
    expect(qrHexOf(pin.note!), t['genesisNote']);
    expect(qrHexOf(QrNetwork.public('testnet').book), t['book']);
    // Mainnet opens with an empty ledger: its vector has an id and no note.
    expect((v['mainnet'] as Map<String, dynamic>).containsKey('genesisId'), isTrue);
    expect((v['mainnet'] as Map<String, dynamic>).containsKey('genesisNote'), isFalse);
  });

  test('empty pins stay on the developer chain, a lone testnet pin is joined, and the live pins are the cut and mainnet', () {
    final empty = qrDefaultNetwork(
      regtestGenesisTimeMs: BigInt.parse('1800000000000'),
      pinned: {'testnet': null, 'mainnet': null},
    );
    expect(empty.name, (v['regtest'] as Map)['name']);
    final id = Uint8List.fromList(List.filled(48, 0x5a));
    final note = Uint8List.fromList(List.filled(48, 0x22));
    final t = v['testnet'] as Map<String, dynamic>;
    final testnet = qrDefaultNetwork(
      regtestGenesisTimeMs: BigInt.parse('1800000000000'),
      pinned: {'testnet': (id: id, timeMs: BigInt.parse('1797000000000'), note: note)},
    );
    expect(testnet.name, t['name']);
    expect(testnet.walletPort, t['walletPort']);
    expect(testnet.genesis.bits, t['genesisBits']);
    expect(testnet.genesis.timeMs, BigInt.parse('1797000000000'));
    expect(qrHexOf(testnet.book), qrHexOf(qrBookId(t['name'] as String, id)));

    expect(qrDefaultNetwork(regtestGenesisTimeMs: BigInt.parse('1800000000000')).name, (v['mainnet'] as Map)['name']);
    final live = qrDefaultNetwork(regtestGenesisTimeMs: BigInt.parse('1800000000000'), pinned: {'testnet': qrPinnedGenesis['testnet'], 'mainnet': null});
    expect(live.name, t['name']);
    expect(live.genesis.timeMs, _cutTime);
    expect(live.genesisNote, orderedEquals(qrHexBytes(_cutNote, 48)));
    final pin = qrPinnedGenesis['testnet'];
    expect(pin, isNotNull);
    expect(pin!.id, orderedEquals(qrHexBytes(_cutId, 48)));
    expect(pin.timeMs, _cutTime);
    expect(pin.note, orderedEquals(qrHexBytes(_cutNote, 48)));
    expect(qrPinnedGenesis['mainnet'], isNotNull);
  });
}
