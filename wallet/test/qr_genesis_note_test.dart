// A wallet on a network whose pin names a genesis commitment starts from that one note,
// before block 1. The pin is the commitment only. The receive code is not in the program.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_networks.dart';
import 'package:shear_wallet/qr/qr_open_wallet.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_tree.dart';

QrOpenWallet _open(QrNetwork network) => qrOpenWallet(
      seed: Uint8List(32),
      network: network,
      saved: null,
      nodes: () => const [],
      save: (_) async {},
      hash: (_) => Uint8List(32),
    );

void main() {
  test('a wallet given the pinned genesis commitment starts from that note before block 1', () {
    final id = Uint8List.fromList(List<int>.filled(48, 0x11));
    final note = Uint8List.fromList(List<int>.filled(48, 0x22));
    final net = QrNetwork.public('testnet', pinned: {
      'testnet': (id: id, timeMs: BigInt.parse('1797000000000'), note: note),
    });
    final ledger = _open(net).controller.sync.ledger;
    expect(ledger.height, 0);
    expect(ledger.notes, isEmpty);
    expect(ledger.tree.size, 1);
    final want = QrNoteTree()..append(note);
    expect(ledger.tree.root(), want.root());
    expect((ledger.snapshot().toJson()['sizes'] as Map)['0'], 1);
    expect(
      () => QrNetwork.public('testnet', pinned: {
        'testnet': (id: id, timeMs: BigInt.parse('1797000000000'), note: Uint8List(47)),
      }),
      throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_genesis_note')),
    );
  });

  test('the live testnet pin is the cut, and a developer chain starts from an empty tree', () {
    final id = qrHexBytes('f39e539f915c74e6949a7aa16730d373c4781bc823ebc2863c027015356a1eec01d2645b5d108d555b6a261b2eafeabb', 48);
    final note = qrHexBytes('d64c7c80545f8dcc95c8d32246d3e73f5e0702bfa22ea36e2e5ada0647fb7ccf777ebeb89c5308a58ed5fc28d2a99d9d', 48);
    final pin = qrPinnedGenesis['testnet'];
    expect(pin, isNotNull);
    expect(pin!.id, orderedEquals(id));
    expect(pin.timeMs, BigInt.parse('1797726300000'));
    expect(pin.note, orderedEquals(note));
    // Mainnet opens on an empty ledger: its pin has a time and an id, and no opening note.
    final main = qrPinnedGenesis['mainnet'];
    expect(main, isNotNull);
    expect(main!.note, isNull);
    expect(main.timeMs, BigInt.parse('1797811200000'));
    final ledger = _open(QrNetwork.regtest(genesisTimeMs: BigInt.parse('1800000000000'))).controller.sync.ledger;
    expect(ledger.height, 0);
    expect(ledger.tree.size, 0);
    expect((ledger.snapshot().toJson()['sizes'] as Map)['0'], 0);
  });
}
