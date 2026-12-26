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
import 'qr_outbox.dart';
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
  Duration timeout = qrNodeLinkWait,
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

// Whether a wallet file says that it is of the chain of `network`, by what a state is first held to
// (QrWalletSync.resume): read for itself, for a file may be refused before that is looked at.
bool _ofChain(Map<String, dynamic> saved, QrNetwork network) =>
    saved['chain'] == qrHexOf(network.genesis.id) && saved['genesisTimeMs'] == network.genesis.timeMs.toString();

QrOpenWallet qrOpenWallet({
  required Uint8List seed,
  required QrNetwork network,
  required Map<String, dynamic>? saved,
  required List<QrNodeAddress> Function() nodes,
  required Future<void> Function(Map<String, Object?> state) save,
  Future<QrWalletSource> Function(QrNodeAddress address)? connect,
  Uint8List? Function(Uint8List header) hash = shearV3Native,
  // The same hash off the UI isolate (qr_hash_off_ui.dart qrHashOffUi): the app gives it.
  Future<Uint8List?> Function(Uint8List header)? hashOff,
  // The wallet's keys tried on a block's notes off the UI isolate (qr_open_off_ui.dart qrOpenNotesOffUi):
  // the app gives it.
  Future<QrBlockOpened> Function(QrOpenJob job)? openOff,
  // A turn of the event loop between two blocks of a range (QrWalletSync.breath): the app gives it.
  Future<void> Function()? breath,
  BigInt Function()? nowMs,
  bool restored = false,
  bool hold = false,
  // How long a node may take to be picked; by default the internet's wait for the wallet's own
  // dial, and a test's short one for a connect of its own. An app that dials the internet through
  // a connect of its own gives the internet's.
  Duration? pickTimeout,
  Future<Uint8List> Function(Map<String, Object?> inputs)? prove,
  // Where the bytes of what the wallet hands in are kept until the chain settles it (qr_outbox.dart); the
  // app gives the wallet file's own (ShearSession.qrOutbox).
  QrOutbox? outbox,
  // Whether a payment that was not asked for at a form may still go (QrWalletController.payable).
  bool? Function(String tx)? payable,
  // The time since some moment, that only goes on; a test names its own.
  Duration Function()? clock,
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
  // What the wallet has on its way is no part of the state that was refused: a node may have it, and a block
  // of this chain may take it. So it is held while the chain is read again, each record checked for itself,
  // and the blocks read say what became of it. Of another chain nothing is kept.
  final ours = saved != null && (again == null || (again != 'qr_state_chain' && _ofChain(saved, network)));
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
  sync.hashOff = hashOff;
  sync.openOff = openOff;
  sync.breath = breath;
  final controller = QrWalletController(
    sync: sync,
    nodes: nodes,
    connect: connect ??
        (a) async => QrWalletSession(await QrWalletLinkTransport.dial(a.host, a.port, book: network.book, handshake: qrPublicPickTimeout)),
    save: save,
    // A real dial crosses the internet; another connect has the wait every node is given.
    pickTimeout: pickTimeout ?? (connect == null ? qrPublicPickTimeout : qrNodeLinkWait),
    hold: hold,
    // The votes the wallet was still to cast when it was closed, and what they are proved with.
    votes: saved?['votes'],
    // What the wallet was merging coins for when it was closed (qr_coin_plan.dart). Not of a saved
    // state the wallet refused (`again`: another chain, a file that does not read): a goal of the
    // old chain would pay its payee on this one.
    coinGoal: again == null ? (saved?['coinGoal']) : null,
    // The send or lock the wallet was making by itself when it was closed: said, never made again.
    coinEnding: ours ? saved['coinEnding'] : null,
    // The transactions on their way when it was closed, and so what they spend: held until a block has
    // them or none can any more.
    handed: ours ? saved['handed'] : null,
    // Which ballot tag a lock's leaf was shown with.
    shownTags: ours ? saved['shownTags'] : null,
    // What the user asked for that did not go: said until it is read.
    unfinished: ours ? saved['unfinished'] : null,
    paymentsLapsed: ours ? saved['paymentsLapsed'] : null,
    outbox: outbox,
    payable: payable,
    clock: clock,
    voteBook: network.book,
    voteProve: prove,
  );
  return QrOpenWallet._(keys, network, controller, again);
}
