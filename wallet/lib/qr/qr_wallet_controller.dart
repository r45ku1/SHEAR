// The open wallet on the new chain: it keeps following the best placed node (PL-7 B) and says
// what Spendable may show (the Owner's rule: the first thing a wallet shows after login, what a
// send can actually use, never painted; C-519). The figure is a number only once a follow has
// reached the node's tip. While the wallet reads a few new blocks the figure of the tip it last
// reached stays (an open wallet is never more than that behind); more than a range behind, after
// a failed follow, or before the first one, it is "Syncing…"; with no node answering it says so.
// A node that fails or lies is left for the next best placed one in the same round and is not
// asked again for a while. Each round that moves the wallet saves it (qr_wallet_sync.dart toJson).
// Checked by test/qr_wallet_controller_test.dart.
import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../shear_units.dart';
import 'qr_block.dart' show qrItemDigest;
import 'qr_claim_build.dart';
import 'qr_hold.dart';
import 'qr_incoming_poll.dart';
import 'qr_incoming_waiting.dart' show QrIncomingWaiting;
import 'qr_keys.dart' show qrClaimSlots, qrSheAsset;
import 'qr_lock_book.dart';
import 'qr_pay_code.dart';
import 'qr_reserve.dart';
import 'qr_reserve_build.dart';
import 'qr_spend.dart';
import 'qr_suite.dart';
import 'qr_wallet_client.dart';
import 'qr_wallet_ledger.dart' show qrAnchorMinDepth, qrAnchorStep;
import 'qr_wallet_sync.dart';

/// In place of the Spendable figure until a follow reaches the node's tip.
const kQrSpendableSyncing = 'Syncing…';

/// In place of the Spendable figure when no node answers.
const kQrSpendableNoNode = 'not syncing: no node answers';

enum QrWalletPhase { starting, syncing, atTip, noNode }

/// What the wallet says beside its follow line while a save of the wallet file has not landed
/// (C-1170): the figures are the chain's all the same, and the wallet saves again by itself.
const String kQrSaveFaultNote = ' The wallet file could not be saved; the wallet will try again.';
String qrSaveFaultNote(QrWalletController? c) => c?.saveFault == null ? '' : kQrSaveFaultNote;

/// The word beside the logo: what the wallet's own follow of a node says, and nothing else.
String qrLinkWord(QrWalletPhase? phase) {
  switch (phase) {
    case QrWalletPhase.atTip:
      return 'CONNECTED';
    case QrWalletPhase.syncing:
      return 'SYNCING';
    case QrWalletPhase.starting:
    case QrWalletPhase.noNode:
    case null:
      return 'not connected';
  }
}

/// How many blocks the notes of a send handed in are kept from other sends when no block has
/// spent them: past the anchors a waiting send can still name.
const int qrSendHoldBlocks = 40;

/// Where a transaction of [QrHandedTx] stands: built and held (proved, then handed in) with no
/// node's answer yet, or taken by the node and waiting for a block.
enum QrHandedState { building, waiting }

/// One transaction of this wallet on its way: a send, a lock transaction, or a Reserve action (a
/// vote, a stake claim, a withdrawal). Kept from the moment the wallet holds what it spends (the
/// moment Spendable leaves it out, C-1223 P8) as [QrHandedState.building]; from the node's yes as
/// [QrHandedState.waiting], until a block the wallet reads holds it. Built from what the builder
/// already computed. It is the wallet's own memory of what it sent, never the chain's: part of no
/// figure (C-519). The Continuum pending-change line (qr_pending_change.dart) shows the change of
/// all of them; a Shearview History row "waiting for block" is built from the waiting ones
/// (C-1269). In memory only, like the holds: a wallet closed before the block forgets it.
class QrHandedTx {
  QrHandedTx({
    required this.kind,
    required this.amount,
    required this.fee,
    required this.change,
    required this.mint,
    required List<Uint8List> notes,
    required this.digest,
    required List<int> spent,
    required this.lock,
    required this.at,
    required this.state,
    required this.handedAt,
  })  : notes = List.unmodifiable(notes),
        spent = List.unmodifiable(spent);

  /// 'send', 'lock', the Reserve action's mode: 'vote', 'claim' (a stake claim), 'withdraw'; or
  /// 'mined', a claim of mined credit.
  final String kind;

  /// What leaves the wallet: to the payee (a send) or into the locks (a lock transaction). Zero
  /// for a Reserve action. For a mined claim, what it claims: the note it makes (the credit of
  /// its shares less the levy).
  final BigInt amount;

  /// The levy the transaction names.
  final BigInt fee;

  /// What comes back to the wallet from the notes it spends, in units: a send's or a lock
  /// transaction's change, a vote's coin less its levy. Zero when nothing comes back, and for a
  /// stake claim or a withdrawal, which spend no note.
  final BigInt change;

  /// What the chain mints into the wallet's note: a withdrawal's unit, a stake claim's locked
  /// return; zero otherwise.
  final BigInt mint;

  /// The commitments of the notes of this wallet the transaction makes (the change, or a Reserve
  /// action's note), as the block will hold them: the block read holds one of them when the
  /// transaction has landed.
  final List<Uint8List> notes;

  /// The digest that names the transaction (qr_block.dart qrItemDigest): the id the block's item,
  /// and its landing (QrLanding.digest), will have. Known from the build: the proof is no part of it.
  final Uint8List digest;

  /// The places in the note tree of the notes it spends (none for a stake claim or a withdrawal).
  final List<int> spent;

  /// The place in the lock tree of the lock leaf it spends (a Reserve action), or null.
  final int? lock;

  /// The wallet's height when it was built: the height its notes (and lock) are held from, and so
  /// the height its hold of qrSendHoldBlocks counts from.
  final int at;

  final QrHandedState state;

  /// The wallet's height when the node took it. While it is being sent, the height it was built at
  /// ([at]): [QrWalletController.waitingTxs] lists only those a node took.
  final int handedAt;

  /// The same transaction, taken by the node at `height`.
  QrHandedTx _taken(int height) => QrHandedTx(
        kind: kind,
        amount: amount,
        fee: fee,
        change: change,
        mint: mint,
        notes: notes,
        digest: digest,
        spent: spent,
        lock: lock,
        at: at,
        state: QrHandedState.waiting,
        handedAt: height,
      );
}

/// The second vote of a lock of 5.17 SHE follows its first by a wait of 1 to this many blocks
/// (two anchor steps), drawn, and counted from when the lock can act again. Never none: a
/// second vote in the very block the lock can first act again would mark the pair.
const int qrVoteSpreadBlocks = 16;

/// The most blocks the second vote of a lock follows its first by: the first is mined in the
/// next block, an anchor holds the lock's new leaf at the latest qrAnchorMinDepth +
/// qrAnchorStep - 1 blocks on, and then the longest wait.
const int qrVoteFollowBlocks = 1 + qrAnchorMinDepth + qrAnchorStep - 1 + qrVoteSpreadBlocks;

// What one press of Vote asked of one lock and the chain does not show yet. The wallet state
// holds its choice, tags, ballot and levy; never when it goes, which is drawn again.
class _QueuedVote {
  _QueuedVote(this.choice, this.byte, this.tags, this.ballot, this.fee, this.book, this.prove);
  final String choice;
  final int byte;

  /// For each vote left, in the order drawn: does it show the lock's second tag?
  final List<bool> tags;

  /// The ballot the votes were asked for; when another opens, nothing is left of them.
  final int ballot;
  final BigInt fee;

  /// What the press gave to build and prove with; null for a vote read back from the wallet
  /// state, which takes the controller's own (voteBook, voteProve).
  final Uint8List? book;
  final Future<Uint8List> Function(Map<String, Object?> inputs)? prove;

  /// The lock's leaf when the wait was drawn. A lock that has acted since (its vote before
  /// this one reached the chain) has another leaf, and the wait is drawn again from when that
  /// one can act.
  int? drawnFor;

  /// The first height the next vote may go at; null until the lock can act again.
  int? readyAt;
}

class QrWalletController extends ChangeNotifier {
  QrWalletController({
    required this.sync,
    required this.nodes,
    required this.connect,
    required this.save,
    this.pickTimeout = const Duration(seconds: 5),
    this.faultHold = const Duration(minutes: 10),
    this.progressSave = const Duration(seconds: 30),
    this.hold = false,
    int Function(int max)? pick,
    Object? votes,
    this.voteBook,
    this.voteProve,
  }) : _pick = pick ?? _securePick {
    _restoreVotes(votes);
  }

  /// What a vote read back from the wallet state is built and proved with: the network's book
  /// and the prover. Without them such a vote waits.
  final Uint8List? voteBook;
  final Future<Uint8List> Function(Map<String, Object?> inputs)? voteProve;

  static final Random _secure = Random.secure();
  static int _securePick(int max) => _secure.nextInt(max);

  /// A number from 0 up to, not including, `max`, that nobody else can guess: the order and the
  /// wait of a lock's votes are drawn with it. A test names its own.
  final int Function(int max) _pick;

  final QrWalletSync sync;

  /// The nodes to pick from: one on the wallet's own machine, the seeds, the opted-in nodes.
  final List<QrNodeAddress> Function() nodes;
  final Future<QrWalletSource> Function(QrNodeAddress address) connect;

  /// Writes the wallet's state into the wallet file.
  final Future<void> Function(Map<String, Object?> state) save;
  final Duration pickTimeout;

  /// How long a node that failed or lied is not asked again.
  final Duration faultHold;

  /// While a follow is still reading towards the tip, the wallet is saved this often, so a
  /// wallet that is closed (or stopped by its system) before the tip opens where it had got to.
  final Duration progressSave;
  DateTime _savedAt = DateTime.now();

  /// Why the last save of the wallet did not land, or null. A save is the wallet file's matter,
  /// not the node's: the node is kept, the figures stay the chain's, and the next round saves again.
  String? saveFault;
  bool _unsaved = false;

  /// Keep the selected node until the wallet is closed. A hiccup dials it again.
  final bool hold;
  int _hiccups = 0;

  QrWalletPhase phase = QrWalletPhase.starting;

  /// The node followed, and its tip when last asked.
  QrNodeAddress? node;
  int? nodeTip;

  /// Why the last node left was left.
  String? lastFault;

  QrPickedNode? _picked;
  final Map<QrNodeAddress, DateTime> _faults = {};
  bool _busy = false;
  Timer? _timer;

  /// Strictly what a send can use now (Technical Paper section 9; Owner ruling C-1223 P8): the
  /// chain's sum at the node's tip, less the notes a send, a lock or a Reserve action on its
  /// way holds, the very notes the builders leave out. Null when that is not known.
  BigInt? get spendable => phase == QrWalletPhase.atTip ? sync.ledger.spendableLess(_heldNow) : null;

  // The places [_onTheWay] still holds at this height: what the next build leaves out.
  Set<int> get _heldNow {
    final height = sync.ledger.height;
    return {
      for (final e in _onTheWay.entries)
        if (height - e.value <= qrSendHoldBlocks) e.key,
    };
  }

  /// The transactions on their way, oldest first: being sent (held, no node's answer yet) and
  /// waiting for a block (taken by a node). Part of no figure; in memory only. See [QrHandedTx].
  List<QrHandedTx> get handedTxs {
    _dropLandedWaiting();
    return List.unmodifiable(_handed);
  }

  /// The transactions a node took that no block read holds yet, oldest first: the Shearview
  /// History rows "waiting for block" (C-1269).
  List<QrHandedTx> get waitingTxs => List.unmodifiable(handedTxs.where((t) => t.state == QrHandedState.waiting));

  /// The change of the transactions on their way ([handedTxs]), in units: what comes back from the
  /// notes they spend. Never in Spendable, Pending or any other figure (C-519): the line under
  /// them only (qr_pending_change.dart).
  BigInt get pendingChange => handedTxs.fold(BigInt.zero, (sum, t) => sum + t.change);

  /// How many of [handedTxs] bring change back.
  int get pendingChangeCount => handedTxs.where((t) => t.change > BigInt.zero).length;

  /// How many records were let go because a block spent what they spend and holds none of their
  /// notes (another transaction of the same coin, from another device of this seed). It should
  /// stay 0; it is said, not hidden.
  int waitingLost = 0;

  final List<QrHandedTx> _handed = [];

  /// Payments in that wait for their block in the followed node's open mempool (C-1275): asked
  /// once a round, after the follow, on a link of its own to the followed node, outside the
  /// follow's busy section: a send, a hand-in or the next round never waits for it, and a round
  /// that finds it still asking does not ask again. Each ask is bounded by its link's session
  /// (qr_wallet_client.dart qrWalletIdleTimeout): no bytes for the bound cut it, and the link it
  /// was asked on is closed and dialled again next round; an answer whose bytes keep coming is
  /// read to the end however long it takes in all (PROT P3-2, round 2: a whole-answer bound cut
  /// a large first answer on a slow link every round, and the node sent it all again), within
  /// the answer's own bounds (qrWaitingMaxBytes, qrWaitingMaxItems). Part of no figure; in
  /// memory only.
  final QrIncomingPoll incoming = QrIncomingPoll();

  // The link what waits is asked on, the node it goes to, and the ask in flight.
  QrWalletSource? _waitLink;
  QrNodeAddress? _waitFor;
  Future<void>? _asking;
  bool _disposed = false;

  void _closeWaitLink(String reason) {
    final l = _waitLink;
    _waitLink = null;
    _waitFor = null;
    l?.close(reason);
  }

  // The link to ask on for `picked`: the one open to its node, or a new one. Null when the node
  // lists nothing that waits (its link is no QrWaitingSource).
  Future<QrWalletSource?> _waitingLinkTo(QrPickedNode picked) async {
    if (picked.source is! QrWaitingSource) {
      _closeWaitLink('not_waiting');
      return null;
    }
    final open = _waitLink;
    if (open != null && _waitFor == picked.address) return open;
    _closeWaitLink('other_node');
    final dialing = connect(picked.address);
    final QrWalletSource link;
    try {
      link = await dialing.timeout(pickTimeout);
    } on TimeoutException {
      // The dial may still open later: hang that link up, or the node holds it for nothing.
      unawaited(dialing.then((s) => s.close('late'), onError: (_) {}));
      rethrow;
    }
    if (_disposed) {
      link.close('closed');
      return null;
    }
    _waitLink = link;
    _waitFor = picked.address;
    return link;
  }

  // One ask of what waits, of the node `picked` (the follow's), on its own link.
  Future<void> _askWaiting(QrPickedNode picked) async {
    QrIncomingTick waited;
    try {
      final link = await _waitingLinkTo(picked);
      if (_disposed) return;
      waited = await incoming.tick(sync.ledger, link, own: [for (final t in _handed) t.digest]);
    } catch (_) {
      // The link could not be dialled: nothing is shown, and the next round dials again.
      if (_disposed) return;
      waited = incoming.drop('waiting_dial');
    }
    if (_disposed) return;
    if (waited.failed) _closeWaitLink(incoming.fault ?? 'waiting');
    if (waited.changed) notifyListeners();
  }

  // Start an ask of what waits, unless one is still running: null then (the round skips the ask,
  // not the follow).
  Future<void>? _startAsk(QrPickedNode picked) {
    if (_asking != null) return null;
    late final Future<void> ask;
    ask = _askWaiting(picked).whenComplete(() {
      if (identical(_asking, ask)) _asking = null;
    });
    _asking = ask;
    return ask;
  }

  /// What of [incoming] no block read holds yet: the Continuum line and the Shearview History
  /// rows read it (qr_incoming_waiting.dart). Empty when the wallet is not at the node's tip.
  List<QrIncomingWaiting> get incomingWaiting => phase == QrWalletPhase.atTip ? incoming.visible(sync.ledger) : const [];

  // Let the records go that the chain has answered, in the read that answered them, so the line
  // and the figure never both show the change, and never neither. Landed: the block read holds a
  // note it makes (its change is then in Pending, the chain's figure). Spent by another: a block
  // spent a note or the lock it spends and holds none of its notes (counted in [waitingLost]). The
  // hold ended: the same qrSendHoldBlocks from the same height as the hold of its notes
  // ([_heldNow]) and of its lock, so its notes are free again in the same block.
  void _dropLandedWaiting() {
    if (_handed.isEmpty) return;
    final ledger = sync.ledger;
    final made = {for (final n in ledger.notes) qrHexOf(n.cm)};
    final spent = {
      for (final n in ledger.notes)
        if (n.spentAt != null) n.position,
    };
    final live = _handed.any((t) => t.lock != null) ? {for (final l in ledger.locks.live) l.position} : const <int>{};
    _handed.removeWhere((t) {
      if (t.notes.any((cm) => made.contains(qrHexOf(cm)))) return true;
      if (t.spent.any(spent.contains) || (t.lock != null && !live.contains(t.lock))) {
        waitingLost += 1;
        return true;
      }
      return ledger.height - t.at > qrSendHoldBlocks;
    });
  }

  // The node took it: from being sent to waiting for a block, and the screen is told. A record the
  // chain has answered already (see [_dropLandedWaiting]) is not made again.
  void _taken(QrHandedTx record) {
    final i = _handed.indexOf(record);
    if (i < 0) return;
    _handed[i] = record._taken(sync.ledger.height);
    notifyListeners();
  }

  /// SHE with nine confirmations waiting for an anchor, and SHE short of nine; null when not known.
  BigInt? get anchoring => phase == QrWalletPhase.atTip ? sync.ledger.anchoring : null;
  BigInt? get pending => phase == QrWalletPhase.atTip ? sync.ledger.pending : null;

  /// Mined credits this wallet can claim, only once the follow has reached the node's tip.
  BigInt? get claimable => phase == QrWalletPhase.atTip ? sync.ledger.claimable : null;

  void _set(QrWalletPhase p) {
    phase = p;
    notifyListeners();
  }

  bool _faulty(QrNodeAddress a) {
    final at = _faults[a];
    if (at == null) return false;
    if (DateTime.now().difference(at) < faultHold) return true;
    _faults.remove(a);
    return false;
  }

  void _redial() {
    final p = _picked;
    _picked = null;
    p?.source.close('reconnect');
  }

  void _leave(String reason) {
    final p = _picked;
    if (p != null) {
      _faults[p.address] = DateTime.now();
      p.source.close('left');
    }
    if (p != null && _waitFor == p.address) _closeWaitLink('left');
    _picked = null;
    node = null;
    lastFault = reason;
  }

  /// Ask every node again, the ones left for a fault included.
  void forgetFaults() => _faults.clear();

  /// One round: follow the best placed node to its tip, or the next best when it fails; then, at
  /// the tip, ask what waits there ([incoming]), outside the follow.
  Future<void> round() async {
    final (:ask) = await _follow();
    _dropLandedWaiting();
    // The votes the wallet was asked for and can cast now (vote). After the read, with the link
    // free: a hand-in waits for a read in flight.
    if (phase == QrWalletPhase.atTip) await _castQueued();
    // The ask this round started, if it started one; it holds nothing the follow or a send needs.
    if (ask != null) await ask;
  }

  // The follow; at the tip, the ask of what waits it started (not part of the busy section).
  Future<({Future<void>? ask})> _follow() async {
    if (_busy) return (ask: null);
    _busy = true;
    try {
      // At most one try per node in a round.
      for (var left = nodes().length + 1; left > 0; left--) {
        var picked = _picked;
        if (picked == null) {
          picked = await qrPickWalletNode([for (final a in nodes()) if (!_faulty(a)) a], connect, timeout: pickTimeout, start: sync.genesis.timeMs);
          if (picked == null) {
            if (hold && nodes().isNotEmpty) {
              _hiccups += 1;
              if (_hiccups <= 3) continue;
              _hiccups = 0;
              _set(QrWalletPhase.syncing);
              return (ask: null);
            }
            node = null;
            nodeTip = null;
            _set(QrWalletPhase.noNode);
            return (ask: null);
          }
          _picked = picked;
          node = picked.address;
        }
        final before = sync.ledger.height;
        try {
          final tip = (await picked.source.hello().timeout(pickTimeout)).height;
          nodeTip = tip;
          if (phase != QrWalletPhase.atTip || tip - before > qrWalletRange) _set(QrWalletPhase.syncing);
          final r = await sync.follow(picked.source, work: picked.work(), onRead: _onRead);
          // Over to another branch, whether or not the follow then reached the tip: before the
          // screen and the automatic claim are told.
          final fork = r.fork;
          if (fork != null) _releaseClaimsAbove(fork);
          if (r.ok) {
            _hiccups = 0;
            // At the tip as soon as the tip block is read: the figures are the chain's from here,
            // and they do not wait for the wallet file.
            _set(QrWalletPhase.atTip);
            if (sync.ledger.height != before || r.fork != null || _unsaved) await _saveKept();
            // What waits for a block in the node's open mempool: one ask a round, on a link of its
            // own to this node (C-1275), outside the busy section. A failed answer dials that link
            // again next round; it holds nothing against the node.
            return (ask: _startAsk(picked));
          }
          // A node that stopped in the middle of an answer (qr_wallet_client.dart
          // qrWalletIdleTimeout): with the node held, a hiccup like any other dropped link.
          if (hold && r.reason == 'qr_wallet_timeout') throw TimeoutException(r.reason);
          _leave(r.reason ?? 'sync_failed');
        } catch (error) {
          if (hold && qrTransientDrop(error)) {
            _redial();
            _hiccups += 1;
            if (_hiccups <= 3) continue;
            _hiccups = 0;
            _set(QrWalletPhase.syncing);
            return (ask: null);
          }
          _leave('sync_node');
        }
        _set(QrWalletPhase.syncing);
      }
      if (hold && phase != QrWalletPhase.atTip) {
        _hiccups = 0;
        _set(QrWalletPhase.syncing);
      }
      return (ask: null);
    } finally {
      _busy = false;
    }
  }

  // Save the wallet; a save that does not land is kept as [saveFault] and tried again.
  Future<void> _saveKept() async {
    try {
      await saveState();
      _unsaved = false;
      if (saveFault != null) {
        saveFault = null;
        notifyListeners();
      }
    } catch (_) {
      _unsaved = true;
      saveFault = 'wallet_file';
      notifyListeners();
    }
    _savedAt = DateTime.now();
  }

  // A range of blocks was read on the way to the tip: the screen shows the new height, and the
  // wallet is saved when the last save is [progressSave] old.
  Future<void> _onRead() async {
    notifyListeners();
    if (DateTime.now().difference(_savedAt) >= progressSave) await _saveKept();
  }

  /// The notes of sends handed to a node and not yet seen spent: place in the tree -> the
  /// wallet's height when the send was built. It keeps the wallet from spending one note in two
  /// sends, and Spendable leaves these notes out (C-1223 P8, which overrides C-519 for this one
  /// figure); every other figure is the chain's alone.
  final Map<int, int> _onTheWay = {};

  /// Send `amount` to `to` with levy `fee` on the network `book`: built from the wallet's own
  /// notes (qr_spend.dart), proved by `prove` (the prover's input file in, the proof out), and
  /// handed to the node the wallet follows. [beforeHandIn], when given, is called with the
  /// proved send just before it is handed in; if it throws, nothing is handed in, the notes are
  /// free again and its error comes back. The built send is the answer. Refused with a
  /// QrError: qr_send_not_at_tip, the builder's and the prover's own reasons,
  /// qr_send_no_node (the node takes no sends), qr_send_refused:<the node's reason>.
  Future<QrBuiltSpend> send({
    required QrPayCode to,
    required BigInt amount,
    required BigInt fee,
    required Uint8List book,
    required Future<Uint8List> Function(Map<String, Object?> inputs) prove,
    Uint8List? memo,
    QrSpendRandom? random,
    Duration answerTimeout = const Duration(seconds: 60),
    Future<void> Function(QrBuiltSpend made)? beforeHandIn,
  }) async {
    if (phase != QrWalletPhase.atTip || _picked == null) throw QrError('qr_send_not_at_tip');
    final ledger = sync.ledger;
    final spent = {
      for (final n in ledger.notes)
        if (n.spentAt != null) n.position,
    };
    _onTheWay.removeWhere((position, at) => spent.contains(position) || ledger.height - at > qrSendHoldBlocks);
    final made = qrBuildSpend(ledger: ledger, to: to, amount: amount, fee: fee, book: book, exclude: _onTheWay.keys.toSet(), memo: memo, random: random);
    // The send on its way, from the build: its second output is the change, sealed to this wallet.
    final record = QrHandedTx(
      kind: 'send',
      amount: made.amount,
      fee: made.fee,
      change: made.change,
      mint: BigInt.zero,
      notes: [made.cms[1]],
      digest: qrItemDigest(made.wireItem(Uint8List(0)), book),
      spent: [for (final n in made.spent) n.position],
      lock: null,
      at: ledger.height,
      state: QrHandedState.building,
      handedAt: ledger.height,
    );
    // Held from here, so a second send asked for while this one is proved takes other notes,
    // and out of Spendable from here: the screen is told at once (C-1223 P8), and its change is
    // the pending-change line from the same moment.
    for (final n in made.spent) {
      _onTheWay[n.position] = ledger.height;
    }
    _handed.add(record);
    notifyListeners();
    try {
      final proof = await prove(made.circuit);
      // The caller's last word before the node sees it (the Privacy VPN keeps the payment first).
      if (beforeHandIn != null) await beforeHandIn(made);
      final said = await _handIn(made.wireItem(proof), answerTimeout);
      if (!said.ok) throw QrError('qr_send_refused:${said.reason}');
      _taken(record);
      return made;
    } catch (_) {
      for (final n in made.spent) {
        _onTheWay.remove(n.position);
      }
      _handed.remove(record);
      notifyListeners();
      rethrow;
    }
  }

  /// Hand one transaction item to the node the wallet follows. One request at a time on the
  /// link: it waits for a read in flight, and holds the next back.
  Future<QrSubmitAnswer> _handIn(Map<String, Object?> item, Duration answerTimeout) async {
    while (_busy) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    _busy = true;
    try {
      final source = _picked?.source;
      if (source is! QrWalletSubmitter) throw QrError('qr_send_no_node');
      return await (source as QrWalletSubmitter).submit(item).timeout(answerTimeout);
    } on TimeoutException {
      // The node may still answer. On this link its late answer would be read as the answer to
      // the next request, so the link is closed: the next round dials again.
      _picked?.source.close('submit_timeout');
      _picked = null;
      rethrow;
    } finally {
      _busy = false;
    }
  }

  /// The shares of claims handed to a node and not yet seen collected: place in the claim tree
  /// -> the wallet's height when the claim was built. Not part of any figure (C-519).
  final Map<int, int> _claimsOnTheWay = {};

  /// The wallet went over to another branch from block `fork` (QrSyncResult.fork). A claim names
  /// the claim tree as the block it was built on left it (qr_claim_build.dart; crypto/qr/ledger.js
  /// freshHeights), so one built on a block above the fork names a root the chain the wallet now
  /// follows need not have, and a node drops it without a word. Its shares are let go at once,
  /// free to be claimed again on the new tip, not held for [qrSendHoldBlocks]. A claim built at or
  /// below the fork names a root both chains hold and stays; one the chain collected goes as ever
  /// ([_dropLandedClaims]). The notes of sends, locks and Reserve actions are not touched: their
  /// anchors are 9 or more blocks deep.
  void _releaseClaimsAbove(int fork) {
    _claimsOnTheWay.removeWhere((position, at) => at > fork);
    // Its record goes with it: no block will hold it.
    _handed.removeWhere((t) => t.kind == 'mined' && t.at > fork);
  }

  void _dropLandedClaims() {
    final held = {for (final s in sync.ledger.claimableShares) s.position};
    _claimsOnTheWay.removeWhere((position, at) => !held.contains(position) || sync.ledger.height - at > qrSendHoldBlocks);
    // A mined claim no block took in as long as its shares are held for it is not on its way.
    _handed.removeWhere((t) => t.kind == 'mined' && sync.ledger.height - t.at > qrSendHoldBlocks);
  }

  /// What a claim asked for now would collect: Claimable less the shares of claims already on
  /// their way. Null when Claimable is not known. It only says whether there is something left
  /// to ask for; the figure the wallet shows is [claimable], the chain's.
  BigInt? get claimableLeft {
    if (phase != QrWalletPhase.atTip) return null;
    _dropLandedClaims();
    var sum = BigInt.zero;
    for (final s in sync.ledger.claimableShares) {
      if (!_claimsOnTheWay.containsKey(s.position)) sum += s.amount;
    }
    return sum;
  }

  /// The shares a claim asked for now would take, by their places among the credits: the oldest
  /// not on their way, up to 26 (as qr_claim_build.dart picks them). None while not at the tip.
  List<int> get claimNext {
    if (phase != QrWalletPhase.atTip) return const [];
    _dropLandedClaims();
    return [
      for (final s in sync.ledger.claimableShares)
        if (!_claimsOnTheWay.containsKey(s.position)) s.position,
    ].take(qrClaimSlots).toList();
  }

  /// Claim mined credit with levy `fee` on the network `book`: built from the wallet's own
  /// credited shares (qr_claim_build.dart; its oldest, up to 26, unless `positions` names them),
  /// proved by `prove`, and handed to the node the wallet follows. The built claim is the
  /// answer. Refused with a QrError: qr_claim_not_at_tip, the builder's and the prover's own
  /// reasons, qr_send_no_node (the node takes none), qr_claim_refused:<the node's reason>.
  Future<QrBuiltClaim> claim({
    required BigInt fee,
    required Uint8List book,
    required Future<Uint8List> Function(Map<String, Object?> inputs) prove,
    List<int>? positions,
    QrClaimRandom? random,
    Duration answerTimeout = const Duration(seconds: 60),
  }) async {
    if (phase != QrWalletPhase.atTip || _picked == null) throw QrError('qr_claim_not_at_tip');
    final ledger = sync.ledger;
    _dropLandedClaims();
    final made = qrBuildClaim(ledger: ledger, fee: fee, book: book, positions: positions, exclude: _claimsOnTheWay.keys.toSet(), random: random);
    // The claim on its way, as the wallet's other hand-ins (CA P3-1): it spends no note, and its
    // one note, the credit less the levy, is the wallet's own; no change comes back. It is what
    // tells the wallet's own claim waiting in a node's mempool from a payment in.
    final record = QrHandedTx(
      kind: 'mined',
      amount: made.value,
      fee: made.fee,
      change: BigInt.zero,
      mint: BigInt.zero,
      notes: [made.cm],
      digest: qrItemDigest(made.wireItem(Uint8List(0)), book),
      spent: const [],
      lock: null,
      at: ledger.height,
      state: QrHandedState.building,
      handedAt: ledger.height,
    );
    // Held from here, so a second claim asked for while this one is proved takes other shares.
    for (final s in made.claimed) {
      _claimsOnTheWay[s.position] = ledger.height;
    }
    _handed.add(record);
    notifyListeners();
    try {
      final proof = await prove(made.circuit);
      final said = await _handIn(made.wireItem(proof), answerTimeout);
      if (!said.ok) throw QrError('qr_claim_refused:${said.reason}');
      _taken(record);
      return made;
    } catch (_) {
      for (final s in made.claimed) {
        _claimsOnTheWay.remove(s.position);
      }
      _handed.remove(record);
      notifyListeners();
      rethrow;
    }
  }

  /// What this wallet has locked, as the chain has it; null when not known.
  BigInt? get locked => phase == QrWalletPhase.atTip ? sync.ledger.locked : null;

  /// The lock leaves of actions handed to a node and not yet seen spent: place in the lock tree
  /// -> the wallet's height when the action was built. Not part of any figure (C-519).
  final Map<int, int> _locksOnTheWay = {};

  void _dropLandedHolds() {
    final ledger = sync.ledger;
    final spent = {
      for (final n in ledger.notes)
        if (n.spentAt != null) n.position,
    };
    _onTheWay.removeWhere((position, at) => spent.contains(position) || ledger.height - at > qrSendHoldBlocks);
    final live = {for (final l in ledger.locks.live) l.position};
    _locksOnTheWay.removeWhere((position, at) => !live.contains(position) || ledger.height - at > qrSendHoldBlocks);
  }

  /// The wallet's live locks no action of which is on its way; none while it is not at the tip.
  List<QrOwnLock> get locksFree {
    if (phase != QrWalletPhase.atTip) return const [];
    _dropLandedHolds();
    return [
      for (final l in sync.ledger.locks.live)
        if (!_locksOnTheWay.containsKey(l.position)) l,
    ];
  }

  /// Lock `locks` locks of unit `unit` (0 is pi SHE, 1 is 5.17 SHE) with levy `fee` on the
  /// network `book`: one lock transaction, built from the wallet's own coins
  /// (qr_reserve_build.dart), proved by `prove`, and handed to the node the wallet follows.
  /// Refused with a QrError: qr_lock_not_at_tip, the builder's and the prover's own reasons,
  /// qr_send_no_node (the node takes none), qr_lock_refused:<the node's reason>.
  Future<QrBuiltLock> lock({
    required int locks,
    required int unit,
    required BigInt fee,
    required Uint8List book,
    required Future<Uint8List> Function(Map<String, Object?> inputs) prove,
    QrLockRandom? random,
    Duration answerTimeout = const Duration(seconds: 60),
  }) async {
    if (phase != QrWalletPhase.atTip || _picked == null) throw QrError('qr_lock_not_at_tip');
    final ledger = sync.ledger;
    _dropLandedHolds();
    final made = qrBuildLock(ledger: ledger, locks: locks, unit: unit, fee: fee, book: book, exclude: _onTheWay.keys.toSet(), random: random);
    final record = QrHandedTx(
      kind: 'lock',
      amount: qrLockUnits[made.unit] * BigInt.from(made.locks),
      fee: made.fee,
      change: made.change,
      mint: BigInt.zero,
      notes: [Uint8List.fromList((made.circuit['change_cm'] as List).cast<int>())],
      digest: qrItemDigest(made.wireItem(Uint8List(0)), book),
      spent: [for (final n in made.spent) n.position],
      lock: null,
      at: ledger.height,
      state: QrHandedState.building,
      handedAt: ledger.height,
    );
    for (final n in made.spent) {
      _onTheWay[n.position] = ledger.height;
    }
    _handed.add(record);
    notifyListeners();
    try {
      final proof = await prove(made.circuit);
      final said = await _handIn(made.wireItem(proof), answerTimeout);
      if (!said.ok) throw QrError('qr_lock_refused:${said.reason}');
      _taken(record);
      return made;
    } catch (_) {
      for (final n in made.spent) {
        _onTheWay.remove(n.position);
      }
      _handed.remove(record);
      notifyListeners();
      rethrow;
    }
  }

  /// One action of the wallet's lock at tree place `lock` with levy `fee` on the network `book`:
  /// mode 'withdraw', 'claim' or 'vote' (with its `choice`, and `second` for the second tag of a
  /// lock of 5.17 SHE). A vote mints nothing, so the wallet carries in its smallest coin that
  /// covers the levy. Built (qr_reserve_build.dart), proved by `prove`, and handed to the node.
  /// Refused with a QrError: qr_reserve_not_at_tip, qr_reserve_on_the_way (an action of this
  /// lock is with a node already), qr_reserve_no_coin (a vote, and no coin to pay its levy), the
  /// builder's and the prover's own reasons, qr_send_no_node, qr_reserve_refused:<the node's reason>.
  Future<QrBuiltReserve> reserve({
    required String mode,
    required int lock,
    required BigInt fee,
    required Uint8List book,
    required Future<Uint8List> Function(Map<String, Object?> inputs) prove,
    String? choice,
    bool second = false,
    QrReserveRandom? random,
    Duration answerTimeout = const Duration(seconds: 60),
  }) async {
    if (phase != QrWalletPhase.atTip || _picked == null) throw QrError('qr_reserve_not_at_tip');
    final ledger = sync.ledger;
    _dropLandedHolds();
    if (_locksOnTheWay.containsKey(lock)) throw QrError('qr_reserve_on_the_way');
    // A withdrawal ends the lock: the locked return of an ended period it has not claimed
    // would be given up for good. The wallet claims first, whatever asks for the withdrawal.
    if (mode == 'withdraw' && ledger.locks.live.any((l) => l.position == lock && ledger.locks.claimDue(l))) throw QrError('qr_reserve_claim_first');
    int? input;
    if (mode == 'vote') {
      final frontier = ledger.spendAnchor;
      final she = qrSheAsset;
      bool isShe(Uint8List a) {
        if (a.length != she.length) return false;
        for (var i = 0; i < a.length; i++) {
          if (a[i] != she[i]) return false;
        }
        return true;
      }

      final usable = [
        for (final n in ledger.notes)
          if (frontier != null && n.spentAt == null && n.position < frontier.size && isShe(n.asset) && !_onTheWay.containsKey(n.position) && n.value >= fee) n,
      ]..sort((a, b) => a.value.compareTo(b.value));
      if (usable.isEmpty) throw QrError('qr_reserve_no_coin');
      input = usable.first.position;
    }
    final made = qrBuildReserve(ledger: ledger, mode: mode, lock: lock, fee: fee, book: book, input: input, choice: choice, second: second, random: random);
    final record = QrHandedTx(
      kind: mode,
      amount: BigInt.zero,
      fee: made.fee,
      // The note's value is the coin in and the mint, less the levy: what is not minted came
      // from the coin, and is its change.
      change: made.input == null ? BigInt.zero : made.value - made.mint,
      mint: made.mint,
      notes: [Uint8List.fromList((made.circuit['cm'] as List).cast<int>())],
      digest: qrItemDigest(made.wireItem(Uint8List(0)), book),
      spent: [if (made.input case final coin?) coin.position],
      lock: lock,
      at: ledger.height,
      state: QrHandedState.building,
      handedAt: ledger.height,
    );
    _locksOnTheWay[lock] = ledger.height;
    if (input != null) _onTheWay[input] = ledger.height;
    _handed.add(record);
    notifyListeners();
    try {
      final proof = await prove(made.circuit);
      final said = await _handIn(made.wireItem(proof), answerTimeout);
      if (!said.ok) throw QrError('qr_reserve_refused:${said.reason}');
      _taken(record);
      return made;
    } catch (_) {
      _locksOnTheWay.remove(lock);
      if (input != null) _onTheWay.remove(input);
      _handed.remove(record);
      notifyListeners();
      rethrow;
    }
  }

  // The votes still to cast, by lock id: what one press of Vote asked for and the chain does
  // not show yet. They are part of the wallet state (_state), so a wallet closed before its
  // second vote went casts it after it is opened again.
  final Map<String, _QueuedVote> _votes = {};
  bool _casting = false;

  List<Map<String, Object?>> _votesJson() => [
        for (final e in _votes.entries)
          {
            'lock': e.key,
            'choice': e.value.choice,
            'tags': [for (final second in e.value.tags) second ? 1 : 0],
            'ballot': e.value.ballot,
            'fee': e.value.fee.toString(),
          },
      ];

  /// The wallet state as the wallet file holds it: the chain the wallet has read, and the votes
  /// it is still to cast.
  Map<String, Object?> _state() => {...sync.toJson(), if (_votes.isNotEmpty) 'votes': _votesJson()};

  // The votes as the wallet file last got them.
  String _votesSaved = '[]';

  /// Save the wallet. Every save goes through here, whatever asked for it: a save of the chain
  /// state alone would write the votes still to cast out of the wallet file.
  Future<void> saveState() async {
    final votes = jsonEncode(_votesJson());
    await save(_state());
    _votesSaved = votes;
  }

  /// Take the miner's shares file in (QrWalletLedger.importMinedShares) and save the wallet.
  Future<void> importMinedShares(String text) async {
    sync.ledger.importMinedShares(text);
    await saveState();
    // Claimable may have changed: whoever shows it, or claims by itself (qr_auto_claim.dart), is
    // told, once the shares are in the saved wallet.
    notifyListeners();
  }

  Future<void> _saveVotes() async {
    if (jsonEncode(_votesJson()) == _votesSaved) return;
    await saveState();
  }

  // Read the votes back from the wallet state. An entry that is not a vote is left out: the
  // chain decides at the cast whether the lock is held and the ballot open.
  void _restoreVotes(Object? saved) {
    if (saved is! List) return;
    final lockId = RegExp(r'^[0-9a-f]{96}$');
    for (final e in saved) {
      if (e is! Map) continue;
      final id = e['lock'], choice = e['choice'], tags = e['tags'], ballot = e['ballot'], fee = e['fee'];
      if (id is! String || !lockId.hasMatch(id) || choice is! String || ballot is! int || tags is! List || fee is! String) continue;
      final byte = qrReserveChoices.indexOf(choice);
      final levy = BigInt.tryParse(fee);
      if (byte < 1 || ballot < 1 || levy == null || levy < BigInt.zero) continue;
      if (tags.isEmpty || tags.length > 2 || tags.any((t) => t != 0 && t != 1) || (tags.length == 2 && tags[0] == tags[1])) continue;
      _votes[id] = _QueuedVote(choice, byte, [for (final t in tags) t == 1], ballot, levy, null, null);
    }
    _votesSaved = jsonEncode(_votesJson());
  }

  /// Why a vote the wallet was to cast by itself was given up, when one was; null otherwise.
  String? voteFault;

  /// The votes the wallet will cast by itself: each waits for the chain to hold the vote before
  /// it, for the wait drawn for it, and for a coin to pay its levy.
  int get votesQueued => _votes.values.fold(0, (n, q) => n + q.tags.length);

  /// For a test: the queued votes now name a ballot that is not the open one.
  @visibleForTesting
  void closeBallotForTest() {
    for (final id in _votes.keys.toList()) {
      final q = _votes[id]!;
      _votes[id] = _QueuedVote(q.choice, q.byte, q.tags, q.ballot - 1, q.fee, q.book, q.prove);
    }
  }

  /// Has this lock votes the wallet will cast by itself?
  bool voteQueued(QrOwnLock lock) => _votes.containsKey(qrHexOf(lock.id));

  /// Vote `choice` ('up', 'hold' or 'down') with the lock at `lock`: with every ballot tag of it
  /// the chain does not show cast that way on the ballot now open. A lock of pi SHE has one tag
  /// and a lock of 5.17 SHE two (ruling C-1125), and a vote shows one tag, so the larger lock
  /// casts two votes. Both are taken from this one call. Which tag goes first is drawn. The
  /// first is built, proved and handed in now; the other is cast by the wallet itself, in a
  /// later round, once the chain holds the first, an anchor holds that, and a wait drawn for it
  /// (1 to qrVoteSpreadBlocks blocks) has passed. So the two votes of one lock do not follow
  /// a fixed order or a fixed distance, and what is on the chain does not tell the lock's size
  /// by them. A vote that has no coin to pay its levy yet waits for one in the same way.
  ///
  /// Returns how many votes were handed in now (votesQueued says how many follow). Refused with
  /// a QrError: qr_reserve_not_at_tip, qr_reserve_waiting, qr_reserve_choice, qr_reserve_lock,
  /// and for the vote sent now the builder's, the prover's and the node's own reasons.
  Future<int> vote({
    required int lock,
    required String choice,
    required BigInt fee,
    required Uint8List book,
    required Future<Uint8List> Function(Map<String, Object?> inputs) prove,
  }) async {
    if (phase != QrWalletPhase.atTip || _picked == null) throw QrError('qr_reserve_not_at_tip');
    final locks = sync.ledger.locks;
    final ve = locks.voteEpoch;
    if (ve == null) throw QrError('qr_reserve_waiting');
    final byte = qrReserveChoices.indexOf(choice);
    if (byte < 1) throw QrError('qr_reserve_choice');
    final held = locks.live.where((l) => l.position == lock);
    if (held.isEmpty) throw QrError('qr_reserve_lock');
    final k = held.first;
    final id = qrHexOf(k.id);
    final cast = k.ballot == ve + 1 ? k.cast : const [0, 0];
    final tags = <bool>[if (cast[0] != byte) false, if (k.value == qrLockUnits[1] && cast[1] != byte) true];
    if (tags.isEmpty) {
      _votes.remove(id);
      await _saveVotes();
      return 0;
    }
    if (tags.length == 2 && _pick(2) == 1) {
      tags
        ..[0] = true
        ..[1] = false;
    }
    voteFault = null;
    // The first goes now: no wait is drawn for it.
    _votes[id] = _QueuedVote(choice, byte, tags, ve + 1, fee, book, prove)
      ..readyAt = sync.ledger.height
      ..drawnFor = k.position;
    return _castQueued(only: id, faults: true);
  }

  // A reason a queued vote keeps waiting for, and is tried again at a later round.
  static bool _voteWaits(Object e) {
    if (e is TimeoutException) return true;
    if (e is! QrError) return false;
    const waits = {
      'qr_reserve_no_coin', 'qr_reserve_on_the_way', 'qr_reserve_not_at_tip', 'qr_reserve_no_anchor', 'qr_reserve_unanchored',
      'qr_reserve_refused:wallet_submit_rate', 'qr_reserve_refused:reserve_clock', 'qr_send_no_node', 'qr_wallet_closed', 'qr_wallet_answer',
      // The node holds a transaction of this lock or of the coin already: the vote before this
      // one, handed in before the wallet was closed.
      'qr_reserve_refused:mempool_conflict',
    };
    return waits.contains(e.reason);
  }

  // Cast the queued votes that can go now. `faults`: a fault that ends a vote is thrown to the
  // caller (the press that asked for it); otherwise it is kept in voteFault.
  Future<int> _castQueued({String? only, bool faults = false}) async {
    if (_casting || _votes.isEmpty) return 0;
    _casting = true;
    var sent = 0;
    try {
      for (final id in _votes.keys.toList()) {
        if (only != null && id != only) continue;
        final q = _votes[id];
        if (q == null || phase != QrWalletPhase.atTip) continue;
        final ledger = sync.ledger;
        final locks = ledger.locks;
        final ve = locks.voteEpoch;
        final found = locks.live.where((l) => qrHexOf(l.id) == id);
        // The lock is gone, or the ballot it was asked for has closed: nothing is left to cast.
        // A ballot that closed on a lock the wallet still holds is said (voteFault): the vote
        // was asked for and did not go.
        if (found.isEmpty || ve == null || ve + 1 != q.ballot) {
          _votes.remove(id);
          if (found.isNotEmpty) {
            if (faults) throw QrError('qr_vote_ballot_closed');
            voteFault = 'qr_vote_ballot_closed';
          }
          continue;
        }
        final k = found.first;
        // What the chain shows cast is done, whoever sent it.
        final cast = k.ballot == q.ballot ? k.cast : const [0, 0];
        q.tags.removeWhere((second) => cast[second ? 1 : 0] == q.byte);
        if (q.tags.isEmpty) {
          _votes.remove(id);
          continue;
        }
        _dropLandedHolds();
        final anchor = locks.anchor;
        if (_locksOnTheWay.containsKey(k.position) || anchor == null || k.position >= anchor.size) continue;
        final book = q.book ?? voteBook;
        final prove = q.prove ?? voteProve;
        if (book == null || prove == null) continue;
        // A wait drawn for a leaf the lock has since left counts for nothing.
        if (q.readyAt != null && q.drawnFor != k.position) q.readyAt = null;
        // The lock can act again: the wait for this vote is drawn now, and counted from here.
        if (q.readyAt == null) {
          q.readyAt = ledger.height + 1 + _pick(qrVoteSpreadBlocks);
          q.drawnFor = k.position;
        }
        if (ledger.height < q.readyAt!) continue;
        try {
          await reserve(mode: 'vote', lock: k.position, choice: q.choice, second: q.tags.first, fee: q.fee, book: book, prove: prove);
          sent += 1;
          q.tags.removeAt(0);
          q.readyAt = null;
          if (q.tags.isEmpty) _votes.remove(id);
        } catch (e) {
          if (_voteWaits(e)) continue;
          _votes.remove(id);
          if (faults) rethrow;
          voteFault = e is QrError ? e.reason : 'unknown';
        }
      }
    } finally {
      _casting = false;
      try {
        await _saveVotes();
      } finally {
        notifyListeners();
      }
    }
    return sent;
  }

  /// Follow on every `every` (a block is 90 s; the wallet looks far more often).
  void start({Duration every = const Duration(seconds: 10)}) {
    _timer?.cancel();
    unawaited(round());
    _timer = Timer.periodic(every, (_) => unawaited(round()));
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  @override
  void dispose() {
    _disposed = true;
    stop();
    _votes.clear();
    _handed.clear();
    _closeWaitLink('closed');
    incoming.clear();
    _picked?.source.close('closed');
    _picked = null;
    super.dispose();
  }
}

/// The Spendable figure: a number only at the node's tip.
String qrSpendableFigure(QrWalletController c) {
  if (c.phase == QrWalletPhase.noNode) return kQrSpendableNoNode;
  final v = c.spendable;
  if (v == null) return kQrSpendableSyncing;
  return '${sheText(v)} SHE';
}

/// Why coin under Anchoring is not yet Spendable.
const kQrAnchoringHelp = 'Nine confirmations reached. This coin waits up to 7 blocks for the next anchor, then it is Spendable.';

/// The Anchoring line under Spendable, or null when nothing waits for an anchor or it is not known.
String? qrAnchoringLine(QrWalletController c) {
  final v = c.anchoring;
  return v == null || v == BigInt.zero ? null : 'Anchoring  ${sheText(v)} SHE';
}

/// The Pending list under that line (Owner order C-1208b): one entry for each block that holds
/// coin of this wallet short of nine confirmations, with its whole confirmations. It changes
/// only when a block comes. Empty when Pending is not known or nothing is pending.
List<String> qrPendingEntries(QrWalletController c) {
  if (c.phase != QrWalletPhase.atTip) return const [];
  return [
    for (final e in c.sync.ledger.pendingByBlock)
      '${sheText(e.value)} SHE  ·  block ${e.height}  ·  ${e.confirmations} of $qrAnchorMinDepth confirmations',
  ];
}

/// The Pending line under Spendable, or null when nothing is short of nine confirmations.
String? qrPendingLine(QrWalletController c) {
  final v = c.pending;
  return v == null || v == BigInt.zero ? null : 'Pending  ${sheText(v)} SHE';
}

/// Claimable, under Spendable: a number only at the node's tip.
String qrClaimableFigure(QrWalletController c) {
  if (c.phase == QrWalletPhase.noNode) return kQrSpendableNoNode;
  final v = c.claimable;
  if (v == null) return kQrSpendableSyncing;
  return '${sheText(v)} SHE';
}
