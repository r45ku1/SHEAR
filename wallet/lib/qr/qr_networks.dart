// The networks a wallet joins on the new chain (crypto/qr/params.js, sentinel/src/config.js):
// the book id its links name, its genesis, and the port its nodes' wallet service listens on.
// Mainnet is pinned on its ruled start (2026-12-21T00:00:00Z, 17 bits, an empty ledger: no
// opening note), and it is the network a wallet joins. The testnet pin is the public cut. The
// developer network (regtest) names the empty
// leaf as its genesis hash, starts at 6 bits, and takes the genesis time its chain was started
// at. Checked against crypto/vectors/qr_networks.json by test/qr_networks_test.dart.
import 'dart:convert';
import 'dart:typed_data';

import '../shear_checkpoint.dart';
import 'qr_header_check.dart';
import 'qr_reserve.dart';
import 'qr_suite.dart';

/// params.js bookId: what a link names as its network, from the name and the genesis hash.
Uint8List qrBookId(String name, Uint8List genesisHash) {
  final text = utf8.encode(name);
  if (text.isEmpty || text.length > 64) throw QrError('qr_book_name');
  return qrH('book', [Uint8List.fromList([text.length]), Uint8List.fromList(text), qrNeed48(genesisHash, 'genesis')]);
}

const String _regtestName = 'shear-regtest-q1';
const int _regtestBits = 0x00060000;
const int _regtestWalletPort = 30604;

/// The public networks' day-0 bits (params.js QR_NETWORKS genesisBits).
const int _publicBits = 0x00110000;

/// A pinned genesis: the header id, the genesis time, and the commitment of the opening note
/// where the network has one. The testnet pin is the public cut; the receive code is not
/// stored. Mainnet opens with an empty ledger, so its pin has no note. A wallet joins mainnet
/// when its pin is set, else the testnet when that pin is set, else the developer chain.
typedef QrGenesisPin = ({Uint8List id, BigInt timeMs, Uint8List? note});

final Map<String, QrGenesisPin?> qrPinnedGenesis = {
  'testnet': (
    id: qrHexBytes('f39e539f915c74e6949a7aa16730d373c4781bc823ebc2863c027015356a1eec01d2645b5d108d555b6a261b2eafeabb', 48),
    timeMs: BigInt.parse('1797726300000'),
    note: qrHexBytes('d64c7c80545f8dcc95c8d32246d3e73f5e0702bfa22ea36e2e5ada0647fb7ccf777ebeb89c5308a58ed5fc28d2a99d9d', 48),
  ),
  'mainnet': (
    id: qrHexBytes('cd81cb4d46e7d662d032de67d477fcd47c639080c9a5c84c94256e977918983f1393ff8e4eb3fefe4ab00b1084a8d6ab', 48),
    timeMs: BigInt.parse('1797811200000'),
    note: null,
  ),
};

const Map<String, ({String name, int walletPort})> _public = {
  'testnet': (name: 'shear-testnet-q1', walletPort: 2974),
  'mainnet': (name: 'shear-mainnet-q1', walletPort: 44044),
};

/// The genesis allocation of a chain in rho (crypto/qr/block.js GENESIS_ALLOC_SHE): 144,000 SHE
/// on the public testnet, for its faucet. Null where no SHE exists before the first block:
/// mainnet and every developer chain. Held to the chain library by
/// crypto/vectors/qr_genesis_note.json.
BigInt? qrGenesisAllocation(String name) => name == 'shear-testnet-q1' ? BigInt.from(144000) * BigInt.from(100000000000) : null;
/// Whether the chain called `name` is a public network (mainnet or the testnet): a wallet on one
/// also asks Shear's public Sentinels. A developer chain is not.
bool qrIsPublicNetwork(String name) => _public.values.any((n) => n.name == name);

/// The public network a wallet joins: mainnet once its genesis is pinned, else the testnet once
/// that one is, else none (the developer chain).
String? qrHomeNetwork({Map<String, QrGenesisPin?>? pinned}) {
  final use = pinned ?? qrPinnedGenesis;
  if (use['mainnet'] != null) return 'mainnet';
  if (use['testnet'] != null) return 'testnet';
  return null;
}

/// The chain name of a public network.
String qrPublicNetworkName(String network) => (_public[network] ?? (throw QrError('qr_network'))).name;

/// The port a public network's nodes serve wallets on.
int qrPublicWalletPort(String network) => (_public[network] ?? (throw QrError('qr_network'))).walletPort;

/// The release checkpoint for the chain of `name` and `genesisId`, or null: when the shipped pin
/// is still the placeholder, is not a well-formed new-chain pin, or names another network or
/// another genesis. `pin` is the shipped one unless a test gives another.
QrCheckpoint? qrCheckpointFor(String name, Uint8List genesisId, {CheckpointPin? pin}) {
  if (pin == null && kCheckpointIsPlaceholder) return null;
  final p = pin ?? kReleaseCheckpoint;
  if (!checkpointPinWellFormed(p) || checkpointIdBytes(p) != 48) return null;
  if (p.network != name || p.genesisHashHex.toLowerCase() != qrHexOf(genesisId)) return null;
  return (height: p.height, id: qrHexBytes(p.hashHex.toLowerCase(), 48));
}

class QrNetwork {
  QrNetwork._(this.name, this.book, this.genesis, this.walletPort, this.genesisNote, [this.checkpoint]);

  /// The developer network, its chain started at `genesisTimeMs`.
  factory QrNetwork.regtest({required BigInt genesisTimeMs}) {
    final id = qrH('emptyLeaf', const []);
    return QrNetwork._(
      _regtestName,
      qrBookId(_regtestName, id),
      QrChainPoint(id: id, height: 0, bits: _regtestBits, timeMs: genesisTimeMs),
      _regtestWalletPort,
      null,
    );
  }

  /// A public network, with its genesis as `pinned` holds it; refused while it has none.
  /// A commitment that is not 48 bytes is refused. Mainnet opens with an empty ledger and has
  /// no opening note; every other public network has one. The receive code is not part of the pin.
  factory QrNetwork.public(String network, {Map<String, QrGenesisPin?>? pinned}) {
    final use = pinned ?? qrPinnedGenesis;
    final name = qrPublicNetworkName(network);
    final g = use[network];
    if (g == null) throw QrError('qr_genesis_unset');
    final note = g.note;
    if (network == 'mainnet' ? note != null : (note == null || note.length != 48)) throw QrError('qr_genesis_note');
    return QrNetwork._(
      name,
      qrBookId(name, g.id),
      QrChainPoint(id: qrNeed48(g.id, 'genesis'), height: 0, bits: _publicBits, timeMs: g.timeMs),
      qrPublicWalletPort(network),
      note == null ? null : Uint8List.fromList(note),
      qrCheckpointFor(name, g.id),
    );
  }

  final String name;

  /// The network's Reserve clock.
  QrReserveNet get reserve => qrReserveSettings(name);
  final Uint8List book;
  final QrChainPoint genesis;

  /// The genesis note commitment, when this network has one. Null on mainnet and on a
  /// developer chain.
  final Uint8List? genesisNote;

  /// What the genesis note holds, in rho; null when this network has no allocation.
  BigInt? get genesisValue => genesisNote == null ? null : qrGenesisAllocation(name);
  final int walletPort;

  /// The release checkpoint of this chain, when the build ships one for it. Null on a
  /// developer chain and on any chain the shipped pin does not name.
  final QrCheckpoint? checkpoint;
}

/// The network a wallet joins: mainnet once its genesis is pinned, else the testnet once that
/// one is, and the developer network (its chain started at `regtestGenesisTimeMs`) until then.
QrNetwork qrDefaultNetwork({required BigInt regtestGenesisTimeMs, Map<String, QrGenesisPin?>? pinned}) {
  final use = pinned ?? qrPinnedGenesis;
  final home = qrHomeNetwork(pinned: use);
  return home != null ? QrNetwork.public(home, pinned: use) : QrNetwork.regtest(genesisTimeMs: regtestGenesisTimeMs);
}
