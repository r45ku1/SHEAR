// The new-chain wallet opened after login (PL-9 B): its keys come from the identity's seed (the
// same seed file and the same login as before), its state from the wallet file when that state is
// of this chain, and it follows the best placed node (qr_wallet_controller.dart).
//
// The nodes it asks: a node on this machine first (the wallet port of the network, trusted, PL-7
// B), then the nodes the user named, then the network's seeds. A state saved on another chain
// (another network, or another developer chain: qr_wallet_sync.dart checks the genesis id and
// start time) is not opened: the wallet starts again from the genesis on this one and says so.
// Checked by test/qr_open_wallet_test.dart.
import 'dart:typed_data';

import '../shear_v3_ffi.dart';
import 'qr_keys.dart';
import 'qr_networks.dart';
import 'qr_private_codes.dart';
import 'qr_reserve.dart';
import 'qr_suite.dart';
import 'qr_wallet_client.dart';
import 'qr_wallet_controller.dart';
import 'qr_wallet_ledger.dart';
import 'qr_wallet_sync.dart';

class QrOpenWallet {
  QrOpenWallet._(this.keys, this.network, this.controller, this.startedAgain);

  final QrWalletKeys keys;
  final QrNetwork network;
  final QrWalletController controller;

  /// Why a saved state was not opened (another chain, or a state that does not check), or null.
  final String? startedAgain;
}

/// The network a wallet joins (PL-11 B): mainnet once its genesis is pinned (Owner ruling D4),
/// else the testnet once that one is; until then the
/// developer chain of the node the wallet would follow (the best placed of `nodes`), whose status
/// says the chain's start time. Null when no node answers.
Future<QrNetwork?> qrJoinNetwork(
  List<QrNodeAddress> nodes,
  Future<QrWalletSource> Function(QrNodeAddress address) connect, {
  Map<String, QrGenesisPin?>? pinned,
  Duration timeout = const Duration(seconds: 5),
}) async {
  final use = pinned ?? qrPinnedGenesis;
  final home = qrHomeNetwork(pinned: use);
  if (home != null) return QrNetwork.public(home, pinned: use);
  final picked = await qrPickWalletNode(nodes, connect, timeout: timeout);
  if (picked == null) return null;
  picked.source.close('joined');
  return QrNetwork.regtest(genesisTimeMs: picked.status.start);
}

/// 'host:port' as a node to ask, or null when it is not one.
QrNodeAddress? qrParseNode(String text, {bool ownMachine = false}) {
  final m = RegExp(r'^\[([0-9a-fA-F:.]+)\]:(\d{1,5})$').firstMatch(text.trim()) ?? RegExp(r'^([A-Za-z0-9.-]{1,253}):(\d{1,5})$').firstMatch(text.trim());
  if (m == null) return null;
  final port = int.parse(m.group(2)!);
  if (port < 1 || port > 65535) return null;
  return QrNodeAddress(m.group(1)!, port, ownMachine: ownMachine);
}

/// The nodes in the order they are asked: this machine's node, the named ones, the seeds; each once.
List<QrNodeAddress> qrWalletNodes(QrNetwork network, {required bool ownMachine, List<String> named = const [], List<QrNodeAddress> seeds = const []}) {
  final out = <QrNodeAddress>[];
  void add(QrNodeAddress a) {
    if (!out.any((b) => b.host == a.host && b.port == a.port)) out.add(a);
  }

  if (ownMachine) add(QrNodeAddress('127.0.0.1', network.walletPort, ownMachine: true));
  for (final t in named) {
    final a = qrParseNode(t);
    if (a != null) add(a);
  }
  seeds.forEach(add);
  return out;
}

/// The ledger a wallet starts its chain read with. A refused file (`again` says why) is still
/// the user's own, and what only the file knows is kept from it, each part checked for itself:
/// the private codes the user made (a record with its own check sum), and the mined shares
/// brought in by hand (each held to this wallet's claim key). On another chain (qr_state_chain:
/// the network started again) the codes are tried from the wallet's first block, and the shares
/// of the old chain are not carried. A part that cannot be read is left out; nothing else of a
/// refused file is used.
QrWalletLedger qrStartLedger({
  required QrWalletKeys keys,
  required bool restored,
  Uint8List? genesisNote,
  BigInt? genesisValue,
  QrReserveNet reserve = qrReserveRegtest,
  Map<String, dynamic>? saved,
  String? again,
  Uint8List? book,
}) {
  final otherChain = again == 'qr_state_chain';
  QrPrivateCodes? codes;
  if (saved != null && again != null) {
    try {
      final c = QrPrivateCodes.decode(qrHexBytes(saved['codes']));
      codes = otherChain ? c.onNewChain() : c;
    } catch (_) {
      codes = null;
    }
  }
  final ledger = QrWalletLedger(
    keys: keys,
    codes: codes ?? (restored ? QrPrivateCodes.restored(birth: 0) : QrPrivateCodes.fresh(birth: 0)),
    genesisNote: genesisNote,
    genesisValue: genesisValue,
    reserve: reserve,
    book: book,
  );
  if (saved != null && again != null && !otherChain) ledger.keepShares(saved['ledger']);
  return ledger;
}

QrOpenWallet qrOpenWallet({
  required Uint8List seed,
  required QrNetwork network,
  required Map<String, dynamic>? saved,
  required List<QrNodeAddress> Function() nodes,
  required Future<void> Function(Map<String, Object?> state) save,
  Future<QrWalletSource> Function(QrNodeAddress address)? connect,
  Uint8List? Function(Uint8List header) hash = shearV3Native,
  BigInt Function()? nowMs,
  bool restored = false,
  bool hold = false,
  Future<Uint8List> Function(Map<String, Object?> inputs)? prove,
}) {
  final keys = QrWalletKeys.fromSeed(seed);
  final now = nowMs ?? () => BigInt.from(DateTime.now().millisecondsSinceEpoch);
  QrWalletSync? sync;
  String? again;
  if (saved != null) {
    try {
      sync = QrWalletSync.resume(saved, keys: keys, genesis: network.genesis, hash: hash, nowMs: now, reserve: network.reserve, checkpoint: network.checkpoint, genesisNote: network.genesisNote, genesisValue: network.genesisValue, book: network.book);
    } on QrError catch (e) {
      again = e.reason;
    }
  }
  sync ??= QrWalletSync(
    ledger: qrStartLedger(
      keys: keys,
      restored: restored,
      genesisNote: network.genesisNote,
      genesisValue: network.genesisValue,
      reserve: network.reserve,
      saved: saved,
      again: again,
      book: network.book,
    ),
    genesis: network.genesis,
    hash: hash,
    nowMs: now,
    checkpoint: network.checkpoint,
  );
  final controller = QrWalletController(
    sync: sync,
    nodes: nodes,
    connect: connect ??
        (a) async => QrWalletSession(await QrWalletLinkTransport.dial(a.host, a.port, book: network.book, handshake: qrPublicPickTimeout)),
    save: save,
    // A real dial crosses the internet; a test's own connect keeps the short wait.
    pickTimeout: connect == null ? qrPublicPickTimeout : const Duration(seconds: 5),
    hold: hold,
    // The votes the wallet was still to cast when it was closed, and what they are proved with.
    votes: saved?['votes'],
    voteBook: network.book,
    voteProve: prove,
  );
  return QrOpenWallet._(keys, network, controller, again);
}
