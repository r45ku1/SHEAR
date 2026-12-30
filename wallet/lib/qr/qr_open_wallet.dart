// The new-chain wallet opened after login (PL-9 B): its keys come from the identity's seed (the
// same seed file and the same login as before), its state from the wallet file when that state is
// of this chain, and it follows the best placed node (qr_wallet_controller.dart).
//
// The nodes it asks: a node on this machine first (the wallet port of the network, trusted, PL-7
// B), then the nodes the user named, then the network's seeds. A state saved on another chain
// (another network, or another developer chain: qr_wallet_sync.dart checks the genesis id and
// start time) is not opened: the wallet starts again from the genesis on this one and says so.
// Checked by test/qr_open_wallet_test.dart.
import 'dart:isolate';
import 'dart:typed_data';

import '../shear_v3_ffi.dart';
import 'qr_keys.dart';
import 'qr_networks.dart';
import 'qr_outbox.dart';
import 'qr_private_codes.dart';
import 'qr_reserve.dart';
import 'qr_state_cut.dart';
import 'qr_state_lean.dart';
import 'qr_state_text.dart';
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

// What opening a wallet works out before there is a controller: the chain read, why the saved state was not
// opened, whether it is of this chain, and what it holds beside the chain read.
typedef _Opened = ({QrWalletKeys keys, QrWalletSync sync, String? again, bool ours, Map<String, dynamic> beside});

// The parts of a saved state that are the chain read; the rest is the controller's.
const Set<String> _read = {'ledger', 'held', 'snaps'};

_Opened _openState(Uint8List seed, QrNetwork network, Map<String, dynamic>? saved, bool restored, Uint8List? Function(Uint8List header) hash, BigInt Function() now) {
  final keys = QrWalletKeys.fromSeed(seed);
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
  return (
    keys: keys,
    sync: sync,
    again: again,
    ours: ours,
    beside: {
      for (final e in (saved ?? const <String, dynamic>{}).entries)
        if (!_read.contains(e.key)) e.key: e.value,
    },
  );
}

// Off the UI isolate a state is only read: no header is hashed and no clock is asked.
Uint8List? _noHash(Uint8List header) => throw StateError('hash');
BigInt _noClock() => throw StateError('clock');

_Opened _openText(Uint8List seed, QrNetwork network, QrStateText? saved, bool restored) =>
    _openState(seed, network, saved == null ? null : qrLeanState(qrStateRead(saved)), restored, _noHash, _noClock);

// The closure holds these four and nothing else of the app.
Future<_Opened> _openOff(Uint8List seed, QrNetwork network, QrStateText? saved, bool restored) =>
    Isolate.run(() => _openText(seed, network, saved, restored), debugName: 'wallet-open');

BigInt _clockNow() => BigInt.from(DateTime.now().millisecondsSinceEpoch);

QrOpenWallet qrOpenWallet({
  required Uint8List seed,
  required QrNetwork network,
  required Map<String, dynamic>? saved,
  required List<QrNodeAddress> Function() nodes,
  required Future<void> Function(Map<String, Object?> state) save,
  // The same with the state as text (QrWalletController.saveText): the app gives it.
  Future<void> Function(QrStateText state)? saveText,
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
}) => _openedWallet(
      _openState(seed, network, saved, restored, hash, nowMs ?? _clockNow),
      network,
      nodes: nodes,
      save: save,
      saveText: saveText,
      connect: connect,
      hashOff: hashOff,
      openOff: openOff,
      breath: breath,
      hold: hold,
      pickTimeout: pickTimeout,
      prove: prove,
      outbox: outbox,
      payable: payable,
      clock: clock,
    );

/// [qrOpenWallet] of a state held as text, with everything that is worked out of it done off the UI isolate:
/// every note, path, share and kept state is checked there as it is here, and the screen's thread only takes
/// the result over.
Future<QrOpenWallet> qrOpenWalletOffUi({
  required Uint8List seed,
  required QrNetwork network,
  required QrStateText? saved,
  required List<QrNodeAddress> Function() nodes,
  required Future<void> Function(Map<String, Object?> state) save,
  // The same with the state as text (QrWalletController.saveText): the app gives it.
  Future<void> Function(QrStateText state)? saveText,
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
}) async {
  final at = await _openOff(seed, network, saved, restored);
  return _openedWallet(
      (keys: at.keys, sync: at.sync.withHost(hash: hash, nowMs: nowMs ?? _clockNow), again: at.again, ours: at.ours, beside: at.beside),
      network,
      nodes: nodes,
      save: save,
      saveText: saveText,
      connect: connect,
      hashOff: hashOff,
      openOff: openOff,
      breath: breath,
      hold: hold,
      pickTimeout: pickTimeout,
      prove: prove,
      outbox: outbox,
      payable: payable,
      clock: clock,
    );
}

/// [qrOpenWalletOffUi] with nothing off this isolate: for a test that runs in a clock of its own.
Future<QrOpenWallet> qrOpenWalletInPlace({
  required Uint8List seed,
  required QrNetwork network,
  required QrStateText? saved,
  required List<QrNodeAddress> Function() nodes,
  required Future<void> Function(Map<String, Object?> state) save,
  // The same with the state as text (QrWalletController.saveText): the app gives it.
  Future<void> Function(QrStateText state)? saveText,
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
}) async {
  final at = _openText(seed, network, saved, restored);
  return _openedWallet(
      (keys: at.keys, sync: at.sync.withHost(hash: hash, nowMs: nowMs ?? _clockNow), again: at.again, ours: at.ours, beside: at.beside),
      network,
      nodes: nodes,
      save: save,
      saveText: saveText,
      connect: connect,
      hashOff: hashOff,
      openOff: openOff,
      breath: breath,
      hold: hold,
      pickTimeout: pickTimeout,
      prove: prove,
      outbox: outbox,
      payable: payable,
      clock: clock,
    );
}

QrOpenWallet _openedWallet(
  _Opened at,
  QrNetwork network, {
  required List<QrNodeAddress> Function() nodes,
  required Future<void> Function(Map<String, Object?> state) save,
  required Future<void> Function(QrStateText state)? saveText,
  required Future<QrWalletSource> Function(QrNodeAddress address)? connect,
  required Future<Uint8List?> Function(Uint8List header)? hashOff,
  required Future<QrBlockOpened> Function(QrOpenJob job)? openOff,
  required Future<void> Function()? breath,
  required bool hold,
  required Duration? pickTimeout,
  required Future<Uint8List> Function(Map<String, Object?> inputs)? prove,
  required QrOutbox? outbox,
  required bool? Function(String tx)? payable,
  required Duration Function()? clock,
}) {
  final sync = at.sync;
  sync.hashOff = hashOff;
  sync.openOff = openOff;
  sync.breath = breath;
  final controller = QrWalletController(
    sync: sync,
    nodes: nodes,
    connect: connect ??
        (a) async => QrWalletSession(await QrWalletLinkTransport.dial(a.host, a.port, book: network.book, handshake: qrPublicPickTimeout)),
    save: save,
    saveText: saveText,
    // A real dial crosses the internet; another connect has the wait every node is given.
    pickTimeout: pickTimeout ?? (connect == null ? qrPublicPickTimeout : qrNodeLinkWait),
    hold: hold,
    // The votes the wallet was still to cast when it was closed, and what they are proved with.
    votes: at.beside['votes'],
    // What the wallet was merging coins for when it was closed (qr_coin_plan.dart). Not of a saved
    // state the wallet refused (`again`: another chain, a file that does not read): a goal of the
    // old chain would pay its payee on this one.
    coinGoal: at.again == null ? at.beside['coinGoal'] : null,
    // The send or lock the wallet was making by itself when it was closed: said, never made again.
    coinEnding: at.ours ? at.beside['coinEnding'] : null,
    // The transactions on their way when it was closed, and so what they spend: held until a block has
    // them or none can any more.
    handed: at.ours ? at.beside['handed'] : null,
    // Which ballot tag a lock's leaf was shown with.
    shownTags: at.ours ? at.beside['shownTags'] : null,
    // What the user asked for that did not go: said until it is read.
    unfinished: at.ours ? at.beside['unfinished'] : null,
    paymentsLapsed: at.ours ? at.beside['paymentsLapsed'] : null,
    outbox: outbox,
    payable: payable,
    clock: clock,
    voteBook: network.book,
    voteProve: prove,
  );
  return QrOpenWallet._(at.keys, network, controller, at.again);
}
