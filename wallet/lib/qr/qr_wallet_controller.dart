// The open wallet on the new chain: it keeps following the best placed node (PL-7 B) and says
// what Spendable may show (the Owner's rule: the first thing a wallet shows after login, what a
// send can actually use, never painted; C-519). The figure is a number only once a follow has
// reached the node's tip. While a follow reads a few new blocks on from there it stays a number and
// moves with them (an open wallet is never more than that behind); more than a range behind, after
// a follow that ended below the tip, or before the first one, it is "Syncing…"; with no node
// answering it says so.
// A node that fails or lies is left for the next best placed one in the same round and is not
// asked again for a while. Each round that moves the wallet saves it (qr_wallet_sync.dart toJson).
// Checked by test/qr_wallet_controller_test.dart.
import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../shear_session.dart' show kSessionOtherText, sessionSaveMetOther;
import '../shear_units.dart';
import 'qr_block.dart' show qrItemDigest, qrSameBytes;
import 'qr_claim_build.dart';
import 'qr_coin_plan.dart';
import 'qr_hold.dart';
import 'qr_incoming_poll.dart';
import 'qr_incoming_waiting.dart' show QrIncomingWaiting;
import 'qr_keys.dart' show qrClaimKeySecret, qrClaimSlots, qrSheAsset;
import 'qr_lock_book.dart';
import 'qr_opening_coins.dart';
import 'qr_outbox.dart';
import 'qr_pay_code.dart';
import 'qr_private_codes.dart' show qrMainPayCode;
import 'qr_reserve.dart';
import 'qr_reserve_build.dart';
import 'qr_spend.dart';
import 'qr_state_text.dart';
import 'qr_suite.dart';
import 'qr_wallet_client.dart';
import 'qr_wallet_ledger.dart' show QrAnchorHold, QrCheckedShares, QrOwnNote, qrAnchorMinDepth, qrAnchorStep, qrBlocksUntilHeld, qrCheckMinedShares, qrMinableMost;
import 'qr_wallet_sync.dart';
import 'qr_wire.dart' show qrWireDecode, qrWireEncode;

/// In place of the Spendable figure until a follow reaches the node's tip.
const kQrSpendableSyncing = 'Syncing…';

/// In place of the Spendable figure when no node answers.
const kQrSpendableNoNode = 'not syncing: no node answers';

enum QrWalletPhase { starting, syncing, atTip, noNode }

/// Asked on the home page when [QrWalletController.askPublicCheck]: nothing is read from a
/// public node for the check of the older blocks before the user says so. What the public node
/// is sent is what any first read sends: asks for headers and for ranges of whole blocks, no
/// key, no code, no address of the wallet's. It sees where the asks come from.
const kQrAskPublicCheck = 'Your own node does not hold the older blocks. Check them through the public node? '
    'It will see your IP address, not your codes or your SHE.';
const kQrAskPublicCheckButton = 'Check through the public node';

/// In place of the question while the node on this machine runs and can not serve the check just
/// now ([QrWalletController.askPublicCheck]): the wallet waits for it, nothing needs a press, and
/// the public node is offered.
const kQrOfferPublicBehind = 'Your own node is behind. Your wallet waits for it and checks the older blocks when it has caught up. '
    'You can use the public node now instead: it sees your IP address, not your codes or your SHE.';
const kQrOfferPublicNotReady = 'Your own node is not ready. Your wallet waits for it and checks the older blocks when it is ready. '
    'You can use the public node now instead: it sees your IP address, not your codes or your SHE.';

/// The line under the figures while the wallet reads blocks (both shells show it): where it stands,
/// and, when it reads its chain again from the first block ([QrWalletController.readingAgain]), that
/// it does, so a wallet that stood at the tip a moment ago does not seem to have lost its place.
String qrSyncingLine(QrWalletController c) {
  final height = c.sync.ledger.height, tip = c.nodeTip;
  final at = tip == null ? 'block $height' : 'block $height of $tip';
  if (c.askPublicCheck) return c.publicCheckQuestion;
  // Whole, and on its way back to the node on this machine, which is some blocks behind.
  if (c.sync.publicAsk == 3 && c.stalled) return 'The older blocks are checked. Waiting for your own node to be ready.';
  if (!c.readingAgain) return 'Checking the chain: $at.';
  if (c.stalled && c.lastFault != null) {
    // No node asked has the chain this wallet had read: that is not a check on its way.
    if (c.lastFault == 'node_behind') {
      return 'The node has fewer blocks than this wallet had read. Nothing is lost: your sum shows when the node has caught up.';
    }
    // Nor is one that no node serves just now.
    return 'The older blocks can not be read from a node just now. Nothing is lost: the check goes on when one serves them.';
  }
  const rest = 'Nothing is lost: your sum shows, and you can send, when this is done.';
  // Before the reading has begun the ledger still stands where the file left it: no block is named.
  return c.sync.ledger.codesWhole ? 'Checking older blocks again: $at. $rest' : 'Checking older blocks again. $rest';
}

/// What the wallet says beside its follow line while a save of the wallet file has not landed
/// (C-1170): the figures are the chain's all the same, and the wallet saves again by itself.
const String kQrSaveFaultNote = ' The wallet file could not be saved; the wallet will try again.';
String qrSaveFaultNote(QrWalletController? c) => switch (c?.saveFault) {
      null => '',
      kQrSaveMetOther => ' $kSessionOtherText Keep this window open, and make a backup of this wallet.',
      _ => kQrSaveFaultNote,
    };

/// [QrWalletController.saveFault] when another wallet's file stands in the place of this one's.
const String kQrSaveMetOther = 'wallet_file_other';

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

// How long a wallet of before the anchor was kept ([QrCoinGoal.hold]) waited for a merging step:
// read from its wallet file only, to know the height that step was made at.
const int _oldHoldBlocks = 40;

/// How long a tip the wallet knows of by its headers' work holds it below that tip once no node serves
/// one as high ([QrWalletController.phase]).
const Duration qrKnownTipHold = Duration(minutes: 10);

/// Where a transaction of [QrHandedTx] stands: built and held (proved, then handed in) with no
/// node's answer yet; taken by the node and waiting for a block; or handed in with no answer, so that
/// the node may have it and a block may still bring it.
enum QrHandedState { building, waiting, unanswered }

/// One transaction of this wallet on its way: a send, a lock transaction, or a Reserve action (a
/// vote, a stake claim, a withdrawal). Kept from the moment the wallet holds what it spends (the
/// moment Spendable leaves it out, C-1223 P8) as [QrHandedState.building]; from the node's yes as
/// [QrHandedState.waiting], or [QrHandedState.unanswered] when its answer never came, until a block
/// the wallet reads holds it or none can any more ([QrWalletController.lastBlockOf]). Built from what the builder
/// already computed. It is the wallet's own memory of what it sent, never the chain's: part of no
/// figure (C-519). The Continuum pending-change line (qr_pending_change.dart) shows the change of
/// all of them; a Shearview History row "waiting for block" is built from the waiting ones
/// (C-1269). In the wallet file from just before the node is handed it, and the holds with it: a wallet
/// closed before the block opens with both (Owner decision, 22 Dec 2026).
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
    QrAnchorHold? hold,
    List<int> shares = const [],
  })  : notes = List.unmodifiable(notes),
        spent = List.unmodifiable(spent),
        shares = List.unmodifiable(shares),
        hold = hold ?? QrAnchorHold(at: at);

  // What the wallet keeps beside it, one for all the copies made of it ([_as]).
  _TxTrace _trace = _TxTrace();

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
  /// transaction has landed. Of a Reserve action made again, those of its earlier hand-ins too.
  final List<Uint8List> notes;

  /// The digest that names the transaction (qr_block.dart qrItemDigest): the id the block's item,
  /// and its landing (QrLanding.digest), will have. Known from the build: the proof is no part of it.
  final Uint8List digest;

  /// The places in the note tree of the notes it spends (none for a stake claim or a withdrawal).
  final List<int> spent;

  /// The place in the lock tree of the lock leaf it spends (a Reserve action), or null.
  final int? lock;

  /// The wallet's height when it was built: the height its notes (and lock) are held from.
  final int at;

  /// The anchor it was built under. What it spends is held until the wallet has read the last block
  /// that can hold it (QrWalletLedger.lastMinable) and one more: only then is it sure not to land (the
  /// block after it also settles a change of branch of that last one).
  final QrAnchorHold hold;

  /// The places in the claim tree of the shares a mined claim collects; none otherwise.
  final List<int> shares;

  final QrHandedState state;

  /// The wallet's height when the node took it. While it is being sent, the height it was built at
  /// ([at]): [QrWalletController.waitingTxs] lists only those a node took.
  final int handedAt;

  /// The same transaction, taken by the node at `height`.
  QrHandedTx _taken(int height) => _as(QrHandedState.waiting, height);

  /// The same transaction, handed in with no answer.
  QrHandedTx _unanswered() => _as(QrHandedState.unanswered, handedAt);

  // This hand-in, as the one made of the same action after it keeps it ([_TxTrace.also]).
  _HandIn get _handIn =>
      (digest: qrHexOf(digest), note: qrHexOf(notes.last), act: _trace.act, at: at, hold: hold, ungiven: _trace.sent == false, refused: _trace.refused, later: false);

  // The same transaction, beside `r`, the same action made again after it: that one was put on a link to a node,
  // so whatever the node said of it, it may land too. `refused`: what the node said.
  QrHandedTx _beside(QrHandedTx r, String? refused) {
    _trace.also = [..._trace.also, _kindred(r._handIn, refused: refused, later: true)];
    return _as(state, handedAt, notes: [...notes.take(notes.length - 1), r.notes.last, notes.last]);
  }

  QrHandedTx _as(QrHandedState state, int handedAt, {QrAnchorHold? hold, List<Uint8List>? notes}) => QrHandedTx(
        kind: kind,
        amount: amount,
        fee: fee,
        change: change,
        mint: mint,
        notes: notes ?? this.notes,
        digest: digest,
        spent: spent,
        lock: lock,
        at: at,
        state: state,
        handedAt: handedAt,
        hold: hold ?? this.hold,
        shares: shares,
      ).._trace = _trace;

  // As the wallet file has it. One with no answer yet is one with no answer when the file is opened.
  Map<String, Object?> _toJson() => {
        'kind': kind,
        'amount': amount.toString(),
        'fee': fee.toString(),
        'change': change.toString(),
        'mint': mint.toString(),
        'notes': [for (final cm in notes) qrHexOf(cm)],
        'digest': qrHexOf(digest),
        'spent': spent,
        if (lock != null) 'lock': lock,
        if (shares.isNotEmpty) 'shares': shares,
        'at': at,
        'handedAt': handedAt,
        if (state == QrHandedState.waiting) 'waiting': 1,
        'hold': hold.toJson(),
        ..._trace._toJson(),
      };

  // Read back from [_toJson]; null for one that does not read.
  static QrHandedTx? _fromJson(Object? j) {
    if (j is! Map) return null;
    BigInt? sum(String name) => switch (BigInt.tryParse('${j[name]}')) { final BigInt v when v >= BigInt.zero => v, _ => null };
    List<int>? places(Object? list) => list is List && list.every((p) => p is int && p >= 0) ? list.cast<int>() : null;
    Uint8List? id(Object? hex) => hex is String && RegExp(r'^[0-9a-f]{96}$').hasMatch(hex) ? qrHexBytes(hex) : null;
    final kind = j['kind'], lock = j['lock'], at = j['at'], handedAt = j['handedAt'], made = j['notes'];
    final amount = sum('amount'), fee = sum('fee'), change = sum('change'), mint = sum('mint'), digest = id(j['digest']);
    final spent = places(j['spent']), shares = places(j['shares'] ?? const <int>[]);
    if (kind is! String || !const {'send', 'lock', 'merge', 'vote', 'claim', 'withdraw', 'mined'}.contains(kind)) return null;
    if (amount == null || fee == null || change == null || mint == null || digest == null || spent == null || shares == null) return null;
    if (at is! int || at < 0 || (lock != null && (lock is! int || lock < 0)) || made is! List) return null;
    final notes = [for (final cm in made) id(cm)];
    if (notes.isEmpty || notes.contains(null)) return null;
    return QrHandedTx(
      kind: kind,
      amount: amount,
      fee: fee,
      change: change,
      mint: mint,
      notes: notes.nonNulls.toList(),
      digest: digest,
      spent: spent,
      lock: lock as int?,
      at: at,
      state: j['waiting'] == 1 ? QrHandedState.waiting : QrHandedState.unanswered,
      handedAt: handedAt is int ? handedAt : at,
      hold: QrAnchorHold.fromJson(j['hold']),
      shares: shares,
    ).._trace = _TxTrace._fromJson(j);
  }
}

// A record of the wallet file that does not read, or is not as the wallet wrote it ([qrSealHolds]), of a
// transaction that may still land. Nothing in it is believed: any coin, lock or credit the wallet had when it was
// written may be what it spends, so all of them are held, from a height the wallet knows by itself.
class _Unread {
  _Unread({this.at, this.credits, this.anchor, this.size, this.since, this.digest});

  // A height the transaction was not built after, with the anchor a spend built there has, the size of the note
  // tree at that anchor and the size of the claim tree. Null until the wallet is at a tip whose block is not older
  // than `since`, the time the record was first found not to read: a wallet file may be of a lower height than
  // the transaction was built at, and a node may be behind.
  int? at, credits, anchor, size;
  BigInt? since;

  // The id the record names, when it names one. Only a block that has that very transaction is a word on it.
  final String? digest;

  // Whether what the wallet got in block `height` was there when it was built.
  bool had(int height) => at == null || height <= at!;

  static final _id = RegExp(r'^[0-9a-f]{96}$');

  // What stands in the place of the record, when the wallet wrote it of one that did not read before.
  static _Unread? kept(Object? j) {
    if (j is! Map || j['unread'] != 1 || !qrSealHolds(j)) return null;
    int? known(String name) => switch (j[name]) { final int v when v >= 0 => v, _ => null };
    final since = j['since'], id = j['digest'];
    return _Unread(
        at: known('at'), credits: known('credits'), anchor: known('anchor'), size: known('size'), since: since is String ? BigInt.tryParse(since) : null, digest: id is String ? id : null);
  }

  static String? idOf(Object? j) => switch (j is Map ? j['digest'] : null) { final String id when _id.hasMatch(id) => id, _ => null };

  Map<String, Object?> toJson() => qrSealed({
        'unread': 1,
        if (at != null) 'at': at,
        if (credits != null) 'credits': credits,
        if (anchor != null) 'anchor': anchor,
        if (size != null) 'size': size,
        if (since != null) 'since': since.toString(),
        if (digest != null) 'digest': digest,
      });
}

// One hand-in of an action that was made again since: its digest and its note (hex), what it was
// ([_TxTrace.act]), the height it was built at and what it was built under, whether no node was ever given it,
// for sure (it can not land then), the reason of the node that refused it, if one did, and whether it was made
// after the one it is kept with. A wallet file of before any of the last five was kept has it not.
typedef _HandIn = ({String digest, String? note, String? act, int? at, QrAnchorHold? hold, bool ungiven, String? refused, bool later});

_HandIn _kindred(_HandIn h, {String? refused, required bool later}) =>
    (digest: h.digest, note: h.note, act: h.act, at: h.at, hold: h.hold, ungiven: h.ungiven, refused: refused ?? h.refused, later: later);

// What of a send in parts did not go: no node was given it, for sure. `why` says more, when there is more to
// say; `told`: the form it was asked for at has said so.
typedef _NotSent = ({BigInt amount, String? why, bool told});

// What the wallet keeps of a transaction beside what the build gave. Every field may be missing from a
// wallet file: one of before it was kept.
class _TxTrace {
  _TxTrace();

  // The wallet file must have it, though no node has answered yet: it is about to be handed in.
  bool out = false;

  // Its end was read: the user has asked anew since, or it is said elsewhere (a vote's: voteFaults).
  bool told = false;

  // Part of the send or lock the wallet makes by itself at a goal's end ([QrWalletController.coinEnding]).
  bool ending = false;

  // A merge the wallet made by itself, with no goal.
  bool own = false;

  // Of a send in parts: the digest (hex) of its first part, and what was asked to be sent in all.
  String? group;
  BigInt? whole;

  // Of a send that stopped at one of its parts: the parts whose record is gone, for they were never handed
  // in. The others say themselves what became of them. Emptied once the user has read it.
  List<_NotSent> cut = const [];

  // What those come to; null when there is none.
  BigInt? get unsent => cut.isEmpty ? null : cut.fold<BigInt>(BigInt.zero, (s, p) => s + p.amount);

  // Of a vote: what it casts, its choice and its ballot tag, as "up:0" (":1" is the lock's second tag).
  String? act;

  // Of a vote: the id (hex) of its lock, whose place in the lock tree moves with every action of it.
  String? lockId;

  // Of a Reserve action with no answer: the node refused the same action made again because it, or the
  // chain, has this one. Nobody said yes to this very hand-in, so its vote stays queued ([_owedTags]).
  bool named = false;

  // Of a Reserve action made again: each of its other hand-ins, oldest first, and what it was. They are the
  // earlier ones, and later ones a node refused for good ([QrHandedTx._beside]). Their bytes are gone: they are
  // not handed in again, and what is here is all that holding them, and knowing one that lands, takes.
  List<_HandIn> also = const [];

  // The hand-in before this one, with no answer, while this one is proved and handed in: it is said until
  // when that one may land, and it stands again when this one does not go. In memory only: the wallet file
  // has this one with [also].
  QrHandedTx? earlier;

  // The reason of the node that refused it for good, once its bytes had left the wallet: it is not handed in
  // again, and what it spends is held as before, for that is no word of the chain's. Null when none did.
  String? refused;

  // What follows is of a transaction whose bytes the wallet keeps on disk (qr_outbox.dart), and is in the
  // wallet file only for one.

  // The hash of its bytes; null when the wallet has none of it.
  String? bytes;

  // The node it was handed to, or is about to be: "host:port".
  String? node;

  // Whether it was put on a link to a node. False: no node has seen it, for sure; the wallet file does not
  // say that (one may have since), but of a [payment]. Null: not known, as of one read from a file written
  // before its hand-in.
  bool? sent;

  // Of a [payment]: the wallet file is being told that a node may have it from here ([_noteGiven]).
  bool giving = false;

  // The wallet's height when a node last said that it has it. No proof that the node has it still.
  int? okAt;

  // What the last node said that did not take it: 'has' or 'later' ([QrHandInWord]); null when none
  // answered.
  String? said;

  // Of a lock: the epoch it unlocks at, as when Lock was pressed. On other terms it is not handed in.
  int? unlock;

  // The wallet does not hand it in again by itself. Of a vote: the user has pressed another choice since. Of a
  // part of a send: a node has refused an earlier part for good ([QrWalletController._refusedAgain]).
  bool unwished = false;

  // In memory only: the height it was last handed in at, how often, and since when the node it was handed
  // to is gone (the wallet's clock).
  int? triedAt;
  int tries = 0;
  Duration? away;

  // When its making began (milliseconds since 1970). In memory only.
  int? began;

  // Whether it is a payment the user did not ask for at a form (the Privacy VPN's). In the wallet file also
  // once its bytes are gone: that it did not go is told by its digest ([QrWalletController.paymentOver]).
  bool payment = false;

  // Of a vote of a lock with two ballot tags: the lock's leaf it is shown beside, by its rho (hex). In memory
  // only ([_unseen]).
  String? leaf;

  // Whether it shows the lock's second ballot tag; null when it is no vote, or that is not known.
  bool? get second => act?.endsWith(':1');

  // Whether the hand-in that landed, by its note (hex, one of `shown`; `own` is this one's), is not the last one
  // made nor the same as that: another choice, or another vote of the lock.
  bool otherLanded(Set<String> shown, String own) {
    final landed = shown.contains(own) ? act : also.where((h) => shown.contains(h.note)).firstOrNull?.act;
    return landed != null && lastAct != null && landed != lastAct;
  }

  // Of a vote: what the last hand-in of the lock's casts, as [act] says it.
  String? get lastAct => also.where((h) => h.later).lastOrNull?.act ?? act;

  // Of a vote: the choice the user pressed for its lock since it was made, when that is not the one of its last
  // hand-in ([QrWalletController.vote]): what was pressed may never have left the wallet.
  String? wish;
  String? get lastChoice => wish ?? lastAct?.split(':').first;

  Map<String, Object?> _toJson() => {
        if (told) 'told': 1,
        if (wish != null) 'wish': wish,
        if (ending) 'ending': 1,
        if (own) 'own': 1,
        if (group != null) 'group': group,
        if (whole != null) 'whole': whole.toString(),
        if (cut.isNotEmpty)
          'cut': [
            for (final p in cut) {'amount': p.amount.toString(), if (p.why != null) 'why': p.why, if (p.told) 'told': 1},
          ],
        if (payment) 'payment': 1,
        if (act != null) 'act': act,
        if (lockId != null) 'lockId': lockId,
        if (named) 'named': 1,
        if (refused != null) 'refused': refused,
        if (also.isNotEmpty)
          'also': [
            for (final h in also)
              {'digest': h.digest, if (h.note != null) 'note': h.note, if (h.act != null) 'act': h.act, if (h.at != null) 'at': h.at, if (h.hold != null) 'hold': h.hold!.toJson(), if (h.ungiven) 'ungiven': 1, if (h.refused != null) 'refused': h.refused, if (h.later) 'later': 1},
          ],
        if (bytes != null) ...{
          'bytes': bytes,
          if (node != null) 'node': node,
          if (sent == true) 'sent': 1,
          if (payment && sent == false && !giving) 'ungiven': 1,
          if (okAt != null) 'okAt': okAt,
          if (said != null) 'said': said,
          if (unlock != null) 'unlock': unlock,
          if (unwished) 'unwished': 1,
        },
      };

  static _TxTrace _fromJson(Map<Object?, Object?> j) {
    final name = RegExp(r'^[0-9a-f]{96}$'), vote = RegExp(r'^(up|hold|down):[01]$');
    String? known(Object? v, RegExp of) => v is String && of.hasMatch(v) ? v : null;
    BigInt? sum(String field) => switch (BigInt.tryParse('${j[field]}')) { final BigInt v when v > BigInt.zero => v, _ => null };
    final t = _TxTrace()
      ..told = j['told'] == 1
      ..ending = j['ending'] == 1
      ..own = j['own'] == 1
      ..act = known(j['act'], vote)
      ..wish = known(j['wish'], RegExp(r'^(up|hold|down)$'))
      ..lockId = known(j['lockId'], name)
      ..named = j['named'] == 1
      ..refused = known(j['refused'], RegExp(r'^.{1,200}$'))
      ..payment = j['payment'] == 1
      ..also = [
        if (j['also'] case final List list)
          for (final h in list)
            // A file of before the rest was kept has the digest alone.
            if (known(h is Map ? h['digest'] : h, name) case final digest?)
              (
                digest: digest,
                note: h is Map ? known(h['note'], name) : null,
                act: h is Map ? known(h['act'], vote) : null,
                at: switch (h is Map ? h['at'] : null) { final int v when v >= 0 => v, _ => null },
                hold: h is Map ? QrAnchorHold.fromJson(h['hold']) : null,
                ungiven: h is Map && h['ungiven'] == 1,
                refused: h is Map ? known(h['refused'], RegExp(r'^.{1,200}$')) : null,
                later: h is Map && h['later'] == 1,
              ),
      ];
    final group = j['group'], whole = sum('whole');
    if (group is String && name.hasMatch(group) && whole != null) {
      t
        ..group = group
        ..whole = whole
        ..cut = [
          if (j['cut'] case final List list)
            for (final p in list)
              if (p is Map)
                if (BigInt.tryParse('${p['amount']}') case final amount? when amount > BigInt.zero)
                  (amount: amount, why: known(p['why'], RegExp(r'^.{1,200}$')), told: p['told'] == 1),
        ];
    }
    if (known(j['bytes'], RegExp(r'^[0-9a-f]{64}$')) case final hash?) {
      int? height(Object? v) => v is int && v >= 0 ? v : null;
      t
        ..bytes = hash
        ..node = known(j['node'], RegExp(r'^.{1,260}:[0-9]{1,5}$'))
        ..sent = j['sent'] == 1 ? true : (t.payment && j['ungiven'] == 1 ? false : null)
        ..okAt = height(j['okAt'])
        ..said = known(j['said'], RegExp(r'^(has|later)$'))
        ..unlock = height(j['unlock'])
        ..unwished = j['unwished'] == 1;
    }
    return t;
  }
}

// What the blocks read say of a transaction the wallet built ([QrWalletController._judged]).
//   held    it may still land, or is being proved: what it spends is held
//   landed  a block of the current chain holds it
//   lost    another transaction spent a coin, the lock or a share of it: it can not land on this chain
//   replaced  a hand-in of it landed that is not the last one made, and was not the same (a vote's other
//             choice): the last one can not land
//   over    no block holds it, and none can any more
enum _Fate { held, landed, lost, replaced, over }

/// What the wallet is merging coins for (qr_coin_plan.dart; Owner rulings of 21 Dec 2026): a send
/// that 4 transactions cannot pay ('send': it goes by itself once merged), a lock two coins cannot
/// carry ('lock': handed in by itself once merged), or a send of one transaction, as the Privacy
/// VPN makes, that two coins cannot pay ('coins': the merging ends when two coins can; the send
/// is asked for again by its owner). Saved in the wallet state, so a wallet closed between steps
/// goes on when it is opened again. Part of no figure.
class QrCoinGoal {
  QrCoinGoal({
    required this.kind,
    required this.need,
    required this.fee,
    required this.steps,
    this.amount,
    this.to,
    this.memo,
    this.locks,
    this.unit,
    this.step = 0,
    this.remade = 0,
    this.nextAt,
    this.hold,
    this.heldUntil,
    this.readyAt,
    this.unlock,
    this.from,
    List<String> waiting = const [],
    List<String> unanswered = const [],
    List<String> others = const [],
  })  : waiting = List.of(waiting),
        unanswered = List.of(unanswered),
        others = List.of(others);

  /// 'send', 'lock' or 'coins'.
  final String kind;

  /// What the end transactions take from the coins: a send's amount and its levies, a lock's
  /// locks and its levy.
  final BigInt need;

  /// The levy of each merge, and of the end transactions.
  final BigInt fee;

  /// The steps of merging there were when it was asked for.
  final int steps;

  /// A send's amount and pay code (she1 text) and memo; a lock's count and unit.
  final BigInt? amount;
  final String? to;
  final Uint8List? memo;
  final int? locks;
  final int? unit;

  /// The steps handed in so far. A step made again because no block held it is the same step
  /// ([remade]).
  int step;

  /// How many times a step was made again: counted apart from [step], so that the count never passes
  /// the plan, and with it for when the goal is given up. Not in a wallet file of before it was kept.
  int remade;

  /// The first block the last step's merged coins can be spent in.
  int? nextAt;

  /// The anchor the last merge of the last step was built under (the newest of the step's). Of a step
  /// read from a wallet file of before this was kept, only the height it was made at is known.
  QrAnchorHold? hold;

  /// The last block that can hold a merge of the last step. Past it the wallet stops waiting for the
  /// merged coins: no block took them, and none can any more. As far as the blocks read tell: it moves
  /// on while the anchors have the root of [hold] (QrWalletLedger.lastMinable).
  int? heldUntil;

  /// The commitments (hex) of the last step's merged coins, until an anchor holds them.
  List<String> waiting;

  /// Those of [waiting] whose merge was handed in and got no answer, until a block holds the coin
  /// or the step is made again: the node may not have that merge. It says what the goal line says
  /// ([qrCoinGoalLine]) and is part of no figure.
  List<String> unanswered;

  /// Once an anchor holds them: the first height the next step may go at, drawn 1 to
  /// [qrVoteSpreadBlocks] blocks on, so a step never goes in the very block its coins can first
  /// be spent in (that would tie it to the merges before it).
  int? readyAt;

  /// A lock's unlock epoch as it was when Lock was pressed: the lock is handed in on these terms
  /// or not at all.
  final int? unlock;

  /// The wallet's height when the goal was asked for. What left the wallet in a block from here
  /// on is looked at before every step: a goal whose send or lock the chain already shows (a
  /// wallet file put back from an older copy) goes no further. Set when the goal starts, at the
  /// same moment as [others].
  int? from;

  /// The transactions the wallet knows are not the goal's own doing, by digest (hex): what this
  /// wallet had sent or locked in the blocks a change of branch can still replace, the sends and
  /// locks that were with a node when the goal began, and those the user made beside it since.
  /// One that is let go (not proved, or refused) is taken off again.
  final List<String> others;

  Map<String, Object?> toJson() => {
        'kind': kind,
        'need': need.toString(),
        'fee': fee.toString(),
        'steps': steps,
        if (amount != null) 'amount': amount.toString(),
        if (to != null) 'to': to,
        if (memo != null) 'memo': qrHexOf(memo!),
        if (locks != null) 'locks': locks,
        if (unit != null) 'unit': unit,
        'step': step,
        if (remade > 0) 'remade': remade,
        if (nextAt != null) 'nextAt': nextAt,
        if (heldUntil != null) 'heldUntil': heldUntil,
        if (hold != null) 'hold': hold!.toJson(),
        if (readyAt != null) 'readyAt': readyAt,
        if (unlock != null) 'unlock': unlock,
        if (from != null) 'from': from,
        if (others.isNotEmpty) 'others': others,
        'waiting': List.of(waiting),
        if (unanswered.isNotEmpty) 'unanswered': List.of(unanswered),
      };

  /// The goal a wallet state holds, or null for anything that is not one.
  static QrCoinGoal? fromJson(Object? j) {
    if (j is! Map) return null;
    final kind = j['kind'], need = BigInt.tryParse('${j['need']}'), fee = BigInt.tryParse('${j['fee']}'), steps = j['steps'], step = j['step'];
    if (!const ['send', 'lock', 'coins'].contains(kind) || need == null || fee == null || steps is! int || step is! int) return null;
    if (need <= BigInt.zero || fee <= BigInt.zero) return null;
    final amount = j['amount'] == null ? null : BigInt.tryParse('${j['amount']}');
    final to = j['to'], memo = j['memo'], locks = j['locks'], unit = j['unit'], waiting = j['waiting'];
    if (kind == 'send' && (amount == null || amount <= BigInt.zero || to is! String)) return null;
    if (kind == 'lock' && (locks is! int || unit is! int || unit < 0 || unit >= qrLockUnits.length)) return null;
    if (memo != null && (memo is! String || !RegExp(r'^([0-9a-f]{2})*$').hasMatch(memo))) return null;
    if (waiting is! List || waiting.any((w) => w is! String || !RegExp(r'^[0-9a-f]{96}$').hasMatch(w))) return null;
    final nextAt = j['nextAt'], heldUntil = j['heldUntil'], readyAt = j['readyAt'], unlock = j['unlock'];
    if (kind == 'lock' && unlock is! int) return null;
    // A file of before the anchor was kept has the height the step was handed in at and 40 blocks. The
    // step was built no later, so its anchor is no newer than one of a build at that height.
    final hold = QrAnchorHold.fromJson(j['hold']) ?? (heldUntil is int ? QrAnchorHold(at: heldUntil - _oldHoldBlocks) : null);
    return QrCoinGoal(
      kind: kind as String,
      need: need,
      fee: fee,
      steps: steps,
      amount: amount,
      to: to as String?,
      memo: memo == null ? null : qrHexBytes(memo),
      locks: locks as int?,
      unit: unit as int?,
      step: step,
      remade: switch (j['remade']) { final int n when n > 0 => n, _ => 0 },
      nextAt: nextAt is int ? nextAt : null,
      hold: hold,
      heldUntil: hold == null ? null : (j['hold'] is Map && heldUntil is int ? heldUntil : hold.at + qrMinableMost),
      readyAt: readyAt is int ? readyAt : null,
      unlock: unlock is int ? unlock : null,
      from: j['from'] is int ? j['from'] as int : null,
      others: [
        if (j['others'] case final List list)
          for (final o in list)
            if (o is String && RegExp(r'^[0-9a-f]{2,128}$').hasMatch(o)) o,
      ],
      waiting: waiting.cast<String>(),
      unanswered: [
        if (j['unanswered'] case final List list)
          for (final cm in list)
            if (cm is String && waiting.contains(cm)) cm,
      ],
    );
  }
}

/// Something the user asked for that did not go, as the wallet says it when it is opened again
/// ([QrWalletController.unfinished]): closed while it was proved (`why` null), or a lock no
/// longer on its terms before any node was given it (`why`, the wallet's own reason).
/// Nothing of it is held, and nothing is sent by itself. Part of no figure.
class QrUnfinished {
  const QrUnfinished({required this.kind, required this.amount, required this.at, this.payment = false, this.why, this.tx});

  /// As [QrHandedTx.kind].
  final String kind;
  final BigInt amount;

  /// When it was asked for, in milliseconds since 1970.
  final int at;

  /// A payment the user did not ask for at a form (the Privacy VPN's top-up).
  final bool payment;
  final String? why;

  /// Of such a payment that was being made: its digest (hex), by which its owner knows it
  /// ([QrWalletController.paymentOver]).
  final String? tx;

  Map<String, Object?> toJson() => {
        'kind': kind,
        'amount': amount.toString(),
        'at': at,
        if (payment) 'payment': 1,
        if (why != null) 'why': why,
        if (tx != null) 'tx': tx,
      };

  static QrUnfinished? fromJson(Object? j) {
    if (j is! Map) return null;
    final kind = j['kind'], amount = BigInt.tryParse('${j['amount']}'), at = j['at'], why = j['why'], tx = j['tx'];
    if (!const ['send', 'lock', 'vote', 'claim', 'withdraw', 'mined'].contains(kind) || amount == null || amount.isNegative || at is! int) return null;
    return QrUnfinished(
        kind: kind as String,
        amount: amount,
        at: at,
        payment: j['payment'] == 1,
        why: why is String && why.length <= 200 ? why : null,
        tx: tx is String && RegExp(r'^[0-9a-f]{96}$').hasMatch(tx) ? tx : null);
  }
}

// A hand-in again that is not made now ([QrWalletController._sendAgain]).
class _NotNow implements Exception {
  const _NotNow();
}

/// What a send asked for with [QrWalletController.pay] became: the transactions handed in (one,
/// or up to [qrPayMaxTxs] in the same block), or none while the wallet merges coins for it first.
class QrPayResult {
  const QrPayResult(this.sent, {this.merging = false});
  final List<QrBuiltSpend> sent;
  final bool merging;
}

/// The second vote of a lock of 5.17 SHE follows its first by a wait of 1 to this many blocks
/// (two anchor steps), drawn, and counted from when the lock can act again. Never none: a
/// second vote in the very block the lock can first act again would mark the pair.
const int qrVoteSpreadBlocks = 16;

/// The most blocks the second vote of a lock follows its first by: the first is mined in the
/// next block, an anchor holds the lock's new leaf at the latest qrAnchorMinDepth +
/// qrAnchorStep - 1 blocks on, and then the longest wait.
const int qrVoteFollowBlocks = 1 + qrAnchorMinDepth + qrAnchorStep - 1 + qrVoteSpreadBlocks;

// What one press of Vote asked of one lock, until the chain shows it or a node has it and nothing on its
// way can undo it ([_owing]). The wallet state holds its choice, tags, ballot,
// epoch and levy; never when it goes, which is drawn again.
class _QueuedVote {
  _QueuedVote(this.choice, this.byte, this.tags, this.ballot, this.epoch, this.fee, this.book, this.prove);
  final String choice;
  final int byte;

  /// For each vote still owed, in the order they go: does it show the lock's second tag? Worked out anew
  /// from the chain at each look ([_owedTags]); empty while only an earlier vote of another choice may
  /// still land over it.
  List<bool> tags;

  /// The ballot the votes were asked for; when another opens, nothing is left of them.
  final int ballot;

  /// The Reserve epoch they were asked for in: they are not cast in a later one, though the ballot of an
  /// epoch's last part goes on there. Null for a vote from a wallet file of before this was kept: the
  /// epoch the wallet first looks at it in.
  int? epoch;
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

  /// The press's first vote is being proved: closed now, the wallet says that it was not cast
  /// ([QrUnfinished]) and casts nothing of the press by itself, so the wallet file has no such vote yet.
  bool asked = false;
}

// A vote the wallet was asked for that is not over, beside the queue of those still to cast: one that
// was handed in and got no answer (it may land whatever became of a later try), or one that was given
// up with such a vote before it. One for each lock, tag and choice, in the order they came. It is in
// the wallet file with the queue, and part of no figure. It ends by itself: when the chain shows that
// vote cast, or another in its place, when it can land no more and the user has pressed another choice
// since, or when its ballot has closed without it. A choice pressed again is the newest of its lock.
class _LostVote {
  _LostVote(
      {required this.lock, required this.ballot, required this.byte, required this.second, required this.sent, required this.was, required this.leaf, required this.replaced, this.hold});
  final String lock;
  final int ballot;
  final int byte;

  /// Does it show the lock's second tag?
  final bool second;

  /// It was handed in, and may still land. False: it is not with any node, and is not cast.
  bool sent;

  /// What the chain showed cast under that tag at the hand-in, and the lock's leaf then. Once a block
  /// has spent that leaf for something else, the hand-in can land no more.
  int was;
  int leaf;

  /// The user has pressed another choice for this lock since, and not this one again: that one is what
  /// the wallet looks after, whatever became of it, and of this one it is only said that it may land.
  bool replaced;

  /// What its last hand-in was built under: past the last block that can hold it, it was not cast. Null
  /// for one from a wallet file of before this was kept, which waits for its ballot to close.
  QrAnchorHold? hold;

  bool isFor(String id, int onBallot, int choice, bool tag) => lock == id && ballot == onBallot && byte == choice && second == tag;
}

/// How many claims of one run may fail to be proved one after another before the run ends: the prover does not
/// work here then, and each try takes its time.
const int kQrClaimProofFaults = 3;

/// Why a run of claims ended with shares left: the wallet fell below the tip and was not there again in time.
const String qrClaimBehind = 'qr_claim_behind';

// A link whose answers are counted.
class _Answered implements QrWalletSource {
  _Answered(this._link, this._came);
  final QrWalletSource _link;
  final void Function() _came;
  Future<T> _said<T>(Future<T> answer) async {
    final said = await answer;
    _came();
    return said;
  }

  @override
  Future<QrWalletStatus> hello() => _said(_link.hello());
  @override
  Future<List<Uint8List>> headers(int from) => _said(_link.headers(from));
  @override
  Future<List<QrWalletBlock>> scan(int from) => _said(_link.scan(from));
  @override
  void close([String reason = 'done']) => _link.close(reason);
}


class QrWalletController extends ChangeNotifier {
  QrWalletController({
    required this.sync,
    required this.nodes,
    required this.connect,
    required this.save,
    this.saveText,
    this.pickTimeout = qrNodeLinkWait,
    this.faultHold = const Duration(minutes: 10),
    this.progressSave = const Duration(seconds: 30),
    this.hold = false,
    int Function(int max)? pick,
    Object? votes,
    Object? coinGoal,
    Object? coinEnding,
    Object? handed,
    Object? shownTags,
    this.outbox,
    this.payable,
    Object? unfinished,
    Object? paymentsLapsed,
    this.voteBook,
    this.voteProve,
    this.backgroundIdleRounds = qrBackgroundIdleRounds,
    this.submitWait = const Duration(seconds: 10),
    Duration Function()? clock,
  })  : _pick = pick ?? _securePick,
        _clock = clock ?? _monotonic {
    _restoreVotes(votes);
    _restoreShown(shownTags);
    if (unfinished is List) _left.addAll(unfinished.map(QrUnfinished.fromJson).nonNulls.take(_leftMost));
    final digest = RegExp(r'^[0-9a-f]{96}$');
    if (paymentsLapsed is List) paymentsLapsed.whereType<String>().where(digest.hasMatch).forEach(_payOver);
    // Closed while it was being made: its bytes were not on disk, so no node ever had it.
    for (final u in _left) {
      if (u.payment && u.why == null) _payOver(u.tx);
    }
    _goal = QrCoinGoal.fromJson(coinGoal);
    if (_goal?.hold case final hold?) _goal!.hold = sync.ledger.filled(hold);
    _moveGoalHold();
    final unmade = _restoreHanded(handed);
    // The wallet was closed while the send or lock it made by itself was proved or handed in:
    // it is not made again (it may have gone), and the wallet says so.
    final ending = coinEnding is String && RegExp(r'^(send|lock):[0-9]{1,40}$').hasMatch(coinEnding) ? coinEnding : null;
    // Unless the wallet knows better: it was still being proved, which is said ([unfinished]), or its bytes
    // are on disk and are handed in again.
    if (ending != null && _goal == null && !unmade && !_records.any((t) => t._trace.ending && t._trace.bytes != null)) {
      _fault = 'qr_goal_closed:$ending';
      _faultTxs = {
        for (final t in _records)
          if (t._trace.ending) qrHexOf(t.digest),
      };
    }
    // The goal as the wallet file has it: a Stop or a finish is written at once.
    _goalSaved = jsonEncode([_goal?.toJson(), ending]);
  }

  /// Where the bytes of what the wallet hands in are kept (qr_outbox.dart). Without one nothing is handed in
  /// again: a transaction with no answer waits for its block or its end.
  final QrOutbox? outbox;

  /// Whether the payment of [send] named `tx` (its digest, hex), which no node was ever given, may still go
  /// when the wallet hands it in later than it was made ([_handInAgain]): what it was made for may be gone
  /// since. False: it is not sent, and nothing is kept of it ([paymentOver]). Null: not known yet, it waits.
  /// Not asked of one a node was given: that one may land whatever is done here.
  final bool? Function(String tx)? payable;

  /// How many rounds at the tip with nothing asked of the wallet pass before it merges coins by
  /// itself: the user who has just opened it may be about to send.
  final int backgroundIdleRounds;

  /// How long a hand-in the node asked to wait for (wallet_submit_rate) waits before it is tried
  /// again, for the transactions the wallet sends in a row: merges, a split send, claims.
  final Duration submitWait;

  /// What a vote read back from the wallet state is built and proved with: the network's book
  /// and the prover. Without them such a vote waits.
  final Uint8List? voteBook;
  final Future<Uint8List> Function(Map<String, Object?> inputs)? voteProve;

  static final Random _secure = Random.secure();
  static int _securePick(int max) => _secure.nextInt(max);

  /// A number from 0 up to, not including, `max`, that nobody else can guess: the wait of a
  /// lock's votes is drawn with it. A test names its own.
  final int Function(int max) _pick;

  /// The time since some moment, that only goes on (no change of the device's clock moves it). A test
  /// names its own.
  final Duration Function() _clock;
  static final Stopwatch _running = Stopwatch()..start();
  static Duration _monotonic() => _running.elapsed;

  final QrWalletSync sync;

  /// The nodes to pick from: one on the wallet's own machine, the seeds, the opted-in nodes.
  final List<QrNodeAddress> Function() nodes;
  final Future<QrWalletSource> Function(QrNodeAddress address) connect;

  /// Writes the wallet's state into the wallet file.
  final Future<void> Function(Map<String, Object?> state) save;

  /// The same, given the state as text ([QrStateText]): the app gives it, and [save] is not called then. The
  /// text is made in turns of the thread ([QrWalletSync.breath] between them), never in one go.
  final Future<void> Function(QrStateText state)? saveText;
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
  // Something the wallet file must have is not in it: the next round at the tip saves.
  bool _unsavedNow = false;
  set _unsaved(bool v) {
    _unsavedNow = v;
    _lateSave = null;
  }

  // The last save begun, while nothing has changed since it began: when one that took longer than
  // [saveWait] lands, the file has everything.
  Object? _lateSave;

  // Whether the next round is to save. Not while a save is still out that has everything: a wallet whose
  // save takes longer than a round would begin another at every round, for as long as it is open.
  bool get _toSave => _unsavedNow && _lateSave == null;

  /// How long a save is waited for. A hand-in goes on without it then, and a round with its follow; a
  /// save that is still out is made again at a later round only when it fails or something has changed.
  static const Duration saveWait = Duration(seconds: 2);

  /// Keep the selected node until the wallet is closed. A hiccup dials it again.
  final bool hold;
  int _hiccups = 0;

  /// Where the wallet stands. At the tip from the moment a follow has read its node's tip block and
  /// the ledger is not below a tip known by its work ([_worked]). It stays so while a later follow runs
  /// that reads on along the same chain by at most one range ([qrWalletRange]): the figures then go
  /// block by block, with the ledger, from the tip read last to the new one. However such a follow ends
  /// (it failed, its link dropped), if it leaves the ledger below the tip the node told or one known by
  /// its work, the wallet is syncing from there, through every redial, until a follow reaches its node's
  /// tip with no higher one known ([_followEnded]). A follow that takes the ledger back for another
  /// branch makes it so at once ([_onBack]). So everything that waits for the tip (every figure, a send,
  /// a lock, a claim, a vote, a goal's step) waits then too. A link that drops before the node told of a
  /// new tip changes nothing by itself. It changes in [_set] only, which tells the listeners.
  QrWalletPhase get phase => _phase;
  QrWalletPhase _phase = QrWalletPhase.starting;

  // From the moment a follow took the ledger back for another branch until a follow reaches the tip.
  // The ledger may lack blocks the wallet has read before, so it is no word on what the chain has
  // taken or spent. [_shortOfTip] does not say that: a catch-up read in part lacks nothing read before.
  // Nor does it cover a heavier branch that is not longer, or the time the follow still runs.
  // A wallet opened in the middle of a reading again (QrWalletSync.shortOfLeft) starts as one
  // whose branch is not read: nothing is judged from a chain that is short of the one it had.
  late bool _branchUnread = sync.shortOfLeft;

  // From the end of a follow that left the ledger below the tip known until a follow reaches it.
  bool _shortOfTip = false;

  /// True while the ledger is known not to be a tip's: it was taken back for another branch, or a
  /// follow ended below the tip known, and no follow has reached the tip since. No lock goes on its
  /// clock. It is false in a wallet just opened and in the middle of a long read: what may be shown is
  /// for [phase] to say.
  bool get belowTip => _branchUnread || _shortOfTip;

  // The tips known by their work, by height, and when a follow last found each: the highest header a
  // node served whose work this wallet hashed and found good (QrSyncResult.worked). That work is real
  // whoever served it and whatever that node does next, so no fault of a node ends a record. For a node
  // on the user's own machine, which is trusted for the work, it is the highest header that passed the
  // other checks. A tip a node only told is none, nor is a public node's header that was not hashed.
  // A record ends only when a follow of any node reaches its height, when the wallet goes over to a
  // heavier branch (that branch's own is kept), and when nothing at or above it was served for
  // [qrKnownTipHold].
  final Map<int, Duration> _worked = {};

  // What a follow that ended with `r` says of those.
  void _noteWork(QrSyncResult r) {
    if (r.fork != null) _worked.clear();
    if (r.worked > 0) _worked[r.worked] = _clock();
  }

  // A follow is over: the one place that says whether the wallet is at the tip. `reached`: it read
  // the tip block of its node. A tip the node only told counts against a follow that did not get
  // there; one known by its work counts against every follow, of any node.
  void _followEnded({required bool reached}) {
    final height = sync.ledger.height;
    final now = _clock();
    _worked.removeWhere((h, at) => now - at >= qrKnownTipHold || (reached && h <= height));
    final known = _worked.keys.fold(0, max);
    // A ledger whose blocks were not all tried with every key of the wallet (a wallet file of
    // before every key was tried, QrWalletLedger.codesWhole) is not the tip's: a note of the
    // wallet may be in a block it read. The next follow reads the chain again.
    // Nor is one that reads its chain again and has not yet read a chain with the work of the
    // one it had (QrWalletSync.shortOfLeft): the node may be behind.
    final short = !sync.ledger.codesWhole || sync.shortOfLeft || height < (reached ? known : max(known, nodeTip ?? 0));
    // Not while the chain read again is short of the one the wallet had: the blocks that say
    // what became of a record may not be read yet, on a node that is behind or a lighter branch.
    if (reached && !sync.shortOfLeft) _branchUnread = false;
    _moveGoalHold();
    // Before the listeners are told: what the blocks read have settled is kept no longer.
    _prune();
    if (reached && !short) _pruneUnread();
    if (short) {
      _shortOfTip = true;
      if (reached || phase == QrWalletPhase.atTip) _set(QrWalletPhase.syncing);
    } else if (reached) {
      _shortOfTip = false;
      _readingAgain = false;
      _set(QrWalletPhase.atTip);
    }
  }

  /// Whether the wallet reads its chain again from the first block, or is about to: from the
  /// moment a key is to be tried that the blocks read were not tried with, until it stands at the
  /// tip again.
  bool get readingAgain => _readingAgain || !sync.ledger.codesWhole || sync.shortOfLeft;
  bool _readingAgain = false;

  // A wallet whose blocks were not all tried with every key (QrWalletLedger.codesWhole: a
  // wallet file of before every key was tried on every block) reads its chain again from the
  // start, with a node to read from at hand. What is on its way, the votes and what the wallet
  // goes on with by itself stay as they are: the blocks read again say what became of them, as
  // after a move to another branch.
  void _readAgain() {
    if (sync.ledger.codesWhole) return;
    _readingAgain = true;
    sync.startAgain();
    // The wallet file is written once the follow is over, also when it ends at the height the
    // file already names: the file then says which keys its blocks were tried with.
    _unsaved = true;
    _onBack();
  }

  /// The private codes changed (Closure: one made or entered): the wallet file is saved. Every
  /// key was tried on every block already, so nothing is read again for it.
  Future<void> codesChanged() => saveState();

  // The follow took the ledger back: told to the listeners before any block is read again.
  void _onBack() {
    _branchUnread = true;
    _set(QrWalletPhase.syncing);
  }

  /// The node followed, and its tip when last asked.
  QrNodeAddress? node;
  int? nodeTip;

  /// Why the last node left was left.
  String? lastFault;

  QrPickedNode? _picked;
  final Map<QrNodeAddress, DateTime> _faults = {};
  bool _busy = false;

  /// A hand-in is waiting for its node's answer on [_picked]'s link: that link is not hung up
  /// under it ([resume] leaves it to [_redialAfterSubmit]).
  bool _submitting = false;
  bool _redialAfterSubmit = false;

  /// The node to dial first the next time a link is dialled: the one held before [resume] hung
  /// its link up. Asked alone first, so coming back to the front does not ring every node.
  QrNodeAddress? _prefer;
  Timer? _timer;

  /// Strictly what a send can use now (Technical Paper section 9; Owner ruling C-1223 P8): the
  /// chain's sum at the node's tip, less the notes a send, a lock or a Reserve action on its
  /// way holds, the very notes the builders leave out. Null when that is not known.
  BigInt? get spendable => phase == QrWalletPhase.atTip ? sync.ledger.spendableLess(_keptNow) : null;

  // The places of the coins the goal's last step merged and still waits for ([QrCoinGoal.waiting]),
  // once a block holds them: kept for the goal through the anchor and the drawn wait, until its
  // next step takes them. Nothing else the wallet builds spends them (a second Send or Lock in
  // that wait would spend what the goal is about to, and the goal could then pay or lock a second
  // time), and Spendable leaves them out as it does a note on its way (C-1223 P8).
  Set<int> get _goalKept => {for (final n in _goalNotes) n.position};

  // Those coins themselves. Looked up by commitment (QrWalletLedger.notesOf), not by a walk over
  // every note: the goal's list and [_goalOwn] are read as they stand at each call.
  List<QrOwnNote> get _goalNotes {
    final g = _goal;
    if (g == null || g.waiting.isEmpty || _goalOwn) return const [];
    return [
      for (final cm in g.waiting.toSet())
        for (final n in sync.ledger.notesOf(cm))
          if (n.spentAt == null) n,
    ];
  }

  // True while the goal itself looks at the coins and builds from them ([_asGoal]): its own
  // coins are not kept from it.
  bool _goalOwn = false;
  T _asGoal<T>(T Function() build) {
    _goalOwn = true;
    try {
      return build();
    } finally {
      _goalOwn = false;
    }
  }

  /// What the goal keeps for its next step, in units: its merged coins a block holds. Part of
  /// no figure (not Spendable: C-1223 P8); the goal line says it ([qrCoinGoalLine]).
  BigInt get coinKept => _goalNotes.fold(BigInt.zero, (s, n) => s + n.value);

  /// The blocks that hold coins the goal keeps: the waiting table says of these that they are
  /// kept for the merging, not that they will be Spendable.
  Set<int> get coinKeptBlocks => {for (final n in _goalNotes) n.height};

  /// What the goal keeps of the coin each block holds, by block: a block or the Anchoring line
  /// that holds kept and free coin tells the two apart with it.
  Map<int, BigInt> get coinKeptByBlock {
    final by = <int, BigInt>{};
    for (final n in _goalNotes) {
      by[n.height] = (by[n.height] ?? BigInt.zero) + n.value;
    }
    return by;
  }

  /// Whether the goal's coins fall short for now and it waits for coin of the wallet's own that
  /// is on its way ([qrMinableMost] blocks, or as long as a transaction of its own is): no step goes "in the next block" then.
  bool get coinWaitsForCoin => _goal != null && (_shortAt != null || (_goal!.readyAt != null && coinShortNow && _coinsComing));

  // The coins of the goal's next step are held for its merges, which are being built.
  bool _stepBuilding = false;

  /// Whether the coins fall short of what the goal is for, as they stand now. Once the wait for its last
  /// step is over, those its next look can use; until then every coin of the wallet's, in a block or
  /// coming back from a transaction on its way. False while a step is being built. One sum, no plan: it
  /// is read at every draw.
  bool get coinShortNow {
    final g = _goal;
    if (g == null || _stepBuilding) return false;
    final least = g.kind == 'send' ? g.amount! + g.fee : g.need;
    if (g.readyAt != null) return _asGoal(_coinsNow).fold(BigInt.zero, (s, c) => s + c.value) < least;
    final held = _heldNow;
    var all = pendingChange;
    for (final n in sync.ledger.notes) {
      if (n.spentAt == null && !held.contains(n.position) && qrSameBytes(n.asset, qrSheAsset)) all += n.value;
    }
    return all < least;
  }

  // Whether the coins of `coins` pay what the goal is for, with no more merging: the check a step makes
  // of them ([_goalStep]).
  static bool _pays(QrCoinGoal g, List<QrCoin> coins) =>
      g.kind == 'send' ? qrSplitPay(coins, g.amount!, g.fee) != null : qrChooseCoins(coins, g.need) != null;

  /// Whether the goal's next look at the coins finds that they pay for it, as far as is known now: of
  /// the coins it can use then, those the wallet can use already, and, while the last step is on its
  /// way, that step's merged coins and what the anchor that will hold them holds. A merged coin no block
  /// holds counts only while a block can still bring it in time for that look. Only then does the
  /// goal line name a block for the send or lock.
  bool get coinPaysNext => _paysNext(unmined: _stepInTime);

  // As [coinPaysNext]; `unmined`: with the merged coins no block holds yet.
  bool _paysNext({required bool unmined}) {
    final g = _goal;
    if (g == null || _stepBuilding) return false;
    if (g.readyAt != null) return _pays(g, _asGoal(_coinsNow));
    final next = coinNextAt;
    if (next == null) return false;
    final held = _heldNow;
    // Places below 0 stand for the merged coins no block holds yet.
    var place = 0;
    return _pays(g, [
      if (unmined)
        for (final t in handedTxs)
          if (t.notes.any((cm) => g.waiting.contains(qrHexOf(cm)))) (position: --place, value: t.change),
      for (final n in sync.ledger.notes)
        if (n.spentAt == null && n.height <= next - qrAnchorMinDepth && n.value > BigInt.zero && !held.contains(n.position) && qrSameBytes(n.asset, qrSheAsset))
          (position: n.position, value: n.value),
    ]);
  }

  /// The first block the goal's next step can go in, as far as is known now: the one drawn for it, or the
  /// first its merged coins can be spent in, which is later than planned ([QrCoinGoal.nextAt]) when a
  /// block took them later.
  int? get coinNextAt {
    final g = _goal, planned = _goal?.nextAt;
    if (g?.readyAt != null || planned == null) return g?.readyAt;
    return [
      for (final cm in g!.waiting)
        for (final n in sync.ledger.notesOf(cm)) qrSpendableFrom(n.height, step: qrAnchorStep, minDepth: qrAnchorMinDepth),
    ].fold<int>(planned, max);
  }

  // Whether a coin the next block makes can be spent by the block the goal's next look is planned for.
  bool get _stepInTime {
    final next = _goal?.nextAt;
    return next != null && qrSpendableFrom(sync.ledger.height + 1, step: qrAnchorStep, minDepth: qrAnchorMinDepth) <= next;
  }

  /// Whether a merge of the goal's step is in no block, too late for the block the next look was planned
  /// for ([QrCoinGoal.nextAt]): no block is named for what follows it.
  bool get coinStepLate {
    final g = _goal;
    return g != null && !_stepBuilding && g.readyAt == null && g.nextAt != null && !_stepInTime && g.waiting.any((cm) => sync.ledger.notesOf(cm).isEmpty);
  }

  /// Of a step that is late ([coinStepLate]): whether a block holds some of its merges.
  bool get coinStepPartLate => coinStepLate && _goal!.waiting.any((cm) => sync.ledger.notesOf(cm).isNotEmpty);

  // Never more steps than planned and two, those made again counted: a goal that does not come closer
  // is given up.
  static bool _lastTry(QrCoinGoal g) => g.step + g.remade >= g.steps + 2;

  /// Whether the goal has had its last step, and the coins do not pay for it at its next look
  /// ([_paysNext], with the merged coins no block holds yet, however late they are): unless more coin
  /// comes, that look ends it.
  bool get coinTriesOver {
    final g = _goal;
    return g != null && !_stepBuilding && _lastTry(g) && !_paysNext(unmined: true);
  }

  // What every build but the goal's own leaves out: the notes on their way and the goal's coins.
  Set<int> get _keptNow => {..._heldNow, ..._goalKept};

  // The places of the coins held now: those of every transaction that may still land, and those of the
  // merges of the goal's step that are about to be built.
  Set<int> get _heldNow => {for (final t in _with(_Fate.held)) ...t.spent, for (final u in _unreadHeld) ..._coinsOf(u), ..._stepCoins};

  // The records that do not read ([_Unread]), and those of them that may still land.
  final List<_Unread> _unread = [];
  Iterable<_Unread> get _unreadHeld => _unread.where((u) => _branchUnread || (!_unreadLanded(u) && !_unreadOver(u)));
  bool _unreadLanded(_Unread u) => u.digest != null && sync.ledger.landings.any((l) => l.digest != null && qrHexOf(l.digest!) == u.digest);
  bool _unreadOver(_Unread u) => u.at != null && sync.ledger.height > u.at! && sync.ledger.height > _lastOfUnread(u).block;

  // The last block that can hold it: as a spend built at the latest it can have been, or as a claim of mined
  // credit, when there is credit it can be a claim of.
  ({int block, bool settled}) _lastOfUnread(_Unread u) {
    final ledger = sync.ledger, spend = ledger.lastMinable(QrAnchorHold(at: u.at!, anchor: u.anchor, size: u.size));
    if (!ledger.claimableShares.any((s) => u.had(s.height))) return spend;
    final claim = ledger.lastMinable(QrAnchorHold(at: u.at!, claim: true, size: u.credits));
    return claim.block > spend.block ? claim : spend;
  }

  Iterable<int> _coinsOf(_Unread u) => [
        for (final n in sync.ledger.notes)
          if (n.spentAt == null && u.had(n.height)) n.position,
      ];
  Iterable<int> _sharesOf(_Unread u) => [
        for (final s in sync.ledger.claimableShares)
          if (u.had(s.height)) s.position,
      ];
  bool _unreadLock(int lock) => _unreadHeld.any((u) => sync.ledger.locks.live.any((l) => l.position == lock && u.had(l.height)));

  // At the tip: from where one counts whose height is not known yet, and one that is over is kept no longer.
  void _pruneUnread() {
    if (_unread.isEmpty) return;
    final ledger = sync.ledger;
    for (final u in _unread) {
      if (u.at != null) continue;
      // A clock that was ahead then holds nothing longer once it is right.
      final now = sync.nowMs();
      if (u.since case final then? when now < then) {
        u.since = now;
        _unsaved = true;
      }
      // A node may be behind the block it was built at: a block made since the record was found is not.
      final time = sync.timeMsAt(ledger.height);
      if (u.since != null && (time == null || time < u.since!)) continue;
      // The anchor and its size are kept: the ledger has the sizes of its newest anchors only.
      final hold = ledger.filled(QrAnchorHold(at: ledger.height));
      u
        ..at = ledger.height
        ..credits = ledger.claimTree.size
        ..anchor = hold.anchor
        ..size = hold.size;
      _unsaved = true;
    }
    final over = _unread.where(_unreadOver).toList();
    if (over.isEmpty) return;
    for (final u in over) {
      // The billing asks for a payment by its id ([paymentOver]).
      if (!_unreadLanded(u)) _payOver(u.digest);
      _unread.remove(u);
    }
    _moves += 1;
    _unsaved = true;
  }

  final Set<int> _stepCoins = {};

  // Whether no block can hold a transaction built under `hold` any more.
  bool _over(QrAnchorHold hold) => sync.ledger.height > sync.ledger.lastMinable(hold).block;

  // Whether no block can hold `t` any more, nor any other hand-in of the same action that a node was given.
  bool _past(QrHandedTx t) => _holdsOf(t).every(_over);

  Iterable<QrAnchorHold> _holdsOf(QrHandedTx t) => [
        t.hold,
        for (final h in t._trace.also)
          if (!h.ungiven)
            if (h.hold case final hold?) sync.ledger.filled(hold),
      ];

  /// The last block that can hold `t`, or another hand-in of the same action, as far as the blocks read tell
  /// (QrWalletLedger.lastMinable).
  ({int block, bool settled}) lastBlockOf(QrHandedTx t) =>
      _holdsOf(t).map(sync.ledger.lastMinable).reduce((a, b) => b.block > a.block ? b : a);

  /// Whether the block the goal's step is waited for up to ([QrCoinGoal.heldUntil]) moves no more.
  bool get coinHoldSettled => _goal?.hold == null || sync.ledger.lastMinable(_goal!.hold!).settled;

  // The block the goal's step is waited for up to, as the blocks read since tell it. Not while another
  // branch is still being read.
  void _moveGoalHold() {
    final g = _goal;
    if (g?.hold == null || _branchUnread) return;
    g!.heldUntil = sync.ledger.lastMinable(g.hold!).block;
  }

  // Every transaction the wallet built that may matter still, oldest first: in the wallet file from just
  // before its hand-in, and kept until no block can hold it ([_prune]). What is held and what is said are
  // read from these and from the ledger as it stands ([_judged]), and kept nowhere else: a change of
  // branch that takes a landed one back holds its coins again, and one that brings one said not to have
  // gone shows it as gone, by itself.
  final List<QrHandedTx> _records = [];

  // Moves with every change of [_records] that bears on their fates.
  int _moves = 0;
  Map<_TxTrace, _Fate> _fates = const {};
  (int, int, int, int)? _judgedAt;

  // What the chain says of each record. While another branch is being read the ledger is no word of the
  // chain's ([_branchUnread]): what was known before stands, and what was not known is held.
  Map<_TxTrace, _Fate> get _judged {
    final ledger = sync.ledger;
    final at = (ledger.revision, ledger.shareRevision, ledger.height, _branchUnread ? -1 - _moves : _moves);
    if (_judgedAt == at) return _fates;
    final before = _fates;
    final fates = {for (final t in _records) t._trace: _branchUnread ? (before[t._trace] ?? _Fate.held) : _look(t)};
    _judgedAt = at;
    return _fates = fates;
  }

  _Fate _look(QrHandedTx t) {
    final ledger = sync.ledger;
    // On a branch whose claim tree of that size is another no block can take the claim, whatever the height
    // of the branch and though the claim is still being proved.
    final dead = t.shares.isNotEmpty && !ledger.claimRootStands(t.hold);
    if (ledger.height < t.at) return dead && ledger.claimTree.size >= t.hold.size! ? _Fate.over : _Fate.held;
    final shown = {
      for (final cm in t.notes)
        if (ledger.notesOf(qrHexOf(cm)).isNotEmpty) qrHexOf(cm),
    };
    if (shown.isNotEmpty) return t._trace.otherLanded(shown, qrHexOf(t.notes.last)) ? _Fate.replaced : _Fate.landed;
    if (t.spent.any(ledger.spentPlaces.contains)) return _Fate.lost;
    if (t.lock != null && !ledger.locks.live.any((l) => l.position == t.lock)) return _Fate.lost;
    if (t.shares.isNotEmpty) {
      if (dead) return _Fate.over;
      final left = {for (final s in ledger.claimableShares) s.position};
      if (!t.shares.every(left.contains)) return _Fate.lost;
    }
    // One still being proved is held however long that takes: its own hand-in says what becomes of it.
    if (t.state != QrHandedState.building && _past(t)) return _Fate.over;
    return _Fate.held;
  }

  _Fate _fateOf(QrHandedTx t) => _judged[t._trace] ?? _Fate.held;
  Iterable<QrHandedTx> _with(_Fate fate) {
    final fates = _judged;
    return _records.where((t) => fates[t._trace] == fate);
  }

  // Did it end without landing?
  bool _notGone(QrHandedTx t) => t.state != QrHandedState.building && const {_Fate.lost, _Fate.replaced, _Fate.over}.contains(_fateOf(t));

  // Records whose last minable block has gone by with one more are kept no longer, but for those the
  // wallet still has something to say of. In a block, that block is settled; not in one, it never will be.
  void _prune() {
    // Judged at the end of every follow, so what is known stands when a later one goes back ([_judged]).
    if (_branchUnread || _judged.isEmpty) return;
    // Before its bytes and its record go.
    _records.where(_past).forEach(_notePayment);
    bool past(QrHandedTx t) => t.state != QrHandedState.building && sync.ledger.height >= t.at && _past(t);
    // A fault with nothing left to say, for good.
    if (_faultTxs.isNotEmpty && coinFault == null && _records.where((t) => _faultTxs.contains(qrHexOf(t.digest))).every(past)) _setFault(null);
    // Its bytes stay until no block can hold it: a change of branch can take back one that landed, or the
    // transaction that spent its coin.
    final settled = [
      for (final t in _records)
        if (t._trace.bytes != null && past(t)) t,
    ];
    if (settled.isNotEmpty) {
      _unsaved = true;
      unawaited(_forget(settled));
    }
    final said = {for (final t in lapsedTxs) t._trace};
    final before = _records.length;
    _records.removeWhere((t) => past(t) && !said.contains(t._trace) && t._trace.unsent == null && !_faultTxs.contains(qrHexOf(t.digest)));
    if (_records.length == before) return;
    _moves += 1;
    _unsaved = true;
    _nameClaimSizes();
  }

  // The ledger keeps the claim tree's root of every size a record names (QrWalletLedger.claimSizesNamed).
  void _nameClaimSizes() => sync.ledger.claimSizesNamed = {
        for (final t in _records)
          if (t.hold.claim)
            if (t.hold.size case final size?) size,
      };

  int _indexOf(QrHandedTx record) => _records.indexWhere((t) => identical(t._trace, record._trace));

  void _add(QrHandedTx record) {
    _records.add(record);
    _moves += 1;
    _nameClaimSizes();
    notifyListeners();
  }

  // From here a node may have `records`: they are in the wallet file before the first is handed in, so
  // a wallet closed at any moment after opens with their coins held. A file that cannot be written, or
  // does not answer ([saveWait]), does not stop the hand-in: the wallet saves again at the next round.
  // With an [outbox] it does: the bytes of each (`items`, as they go on the wire) are on disk first, then
  // the wallet file that names them, and when either fails nothing is handed in (qr_wallet_file).
  Future<void> _keepOut(List<QrHandedTx> records, List<Map<String, Object?>> items) async {
    if (outbox case final box?) return _file(box, records, items);
    if (_disposed || records.every((r) => r._trace.out)) return;
    for (final r in records) {
      r._trace.out = true;
    }
    await _saveKept();
  }

  Future<void> _file(QrOutbox box, List<QrHandedTx> records, List<Map<String, Object?>> items) async {
    if (_disposed) throw QrError('qr_send_unreached');
    try {
      final hashes = [
        for (final (i, r) in records.indexed) await box.write(qrHexOf(r.digest), qrWireEncode(items[i])),
      ];
      for (final (i, r) in records.indexed) {
        r._trace
          ..bytes = hashes[i]
          ..node = _nameOf(_picked?.address)
          ..out = true;
        // The file says of a payment that no node has it, up to its hand-in ([_noteGiven]).
        if (r._trace.payment) r._trace.sent = false;
        // A vote of a press: what is left of the press may be cast by itself from here.
        _votes[r._trace.lockId]?.asked = false;
      }
      await _saveSure();
    } catch (_) {
      await _forget(records);
      throw QrError('qr_wallet_file');
    }
  }

  // The payment `r` is about to be handed in for the first time, on a link that is held for it: the wallet
  // file says first that a node may have it. A file that can not be written, or does not answer in time, hands
  // nothing in: opened again, the wallet would take a payment a node has for one none has. Any save up to the
  // end of the hand-in says the same ([_TxTrace.giving]): one may fall between this and the bytes.
  Future<void> _noteGiven(QrHandedTx r) async {
    final x = r._trace;
    if (!x.payment || x.bytes == null || x.sent != false) return;
    x.giving = true;
    try {
      await _within(_saveSure(), saveWait);
    } catch (_) {
      x.giving = false;
      _unsaved = true;
      throw QrError('qr_wallet_file');
    }
  }

  // Save the wallet and wait for it however long it takes; it throws when the save did not land.
  Future<void> _saveSure() async {
    _unsaved = false;
    try {
      await saveState();
    } catch (e) {
      _saveOver(e);
      rethrow;
    }
    _savedAt = DateTime.now();
    _saveOver(null);
  }

  // The bytes of `records` are not needed any more. A wallet that is closed deletes nothing: its file still
  // names them, and the wallet opened on it does.
  Future<void> _forget(List<QrHandedTx> records) async {
    final box = outbox;
    if (box == null || _disposed) return;
    for (final r in records) {
      r._trace.bytes = null;
    }
    for (final r in records) {
      try {
        await box.delete(qrHexOf(r.digest));
      } catch (_) {
        // What stays is cleared at the next start ([_sweep]).
      }
    }
  }

  // The bytes no transaction needs, left by a wallet closed between two writes: cleared once.
  bool _swept = false;
  void _sweep() {
    final box = outbox;
    if (box == null || _swept) return;
    _swept = true;
    unawaited(box.keepOnly({
      for (final t in _records)
        for (final r in [t, ?t._trace.earlier])
          if (r._trace.bytes != null || r.state == QrHandedState.building) qrHexOf(r.digest),
      for (final u in _unread)
        if (u.digest case final id?) id,
    }).catchError((Object _) {}));
  }

  static String? _nameOf(QrNodeAddress? a) => a == null ? null : '${a.host}:${a.port}';

  // `r` is being put on the link to `node` (the one followed when not given), with no wait after this.
  void _marked(QrHandedTx r, {QrNodeAddress? node}) {
    final x = r._trace;
    _unseen.remove(x.leaf);
    x.sent = true;
    if (x.bytes == null) return;
    x
      ..node = _nameOf(node ?? _picked?.address) ?? x.node
      ..triedAt = sync.ledger.height
      ..tries += 1;
    _againAt = _clock() + qrAgainPace;
  }

  // Whether `r`, whose hand-in ended with `e` and with no doubt whether a node answered, is kept, and what the
  // node said: handed in again ([_handInAgain]), or, `refused` for good, only held until the chain settles
  // it; null when it is neither. An action made again is kept, in place of the hand-in before it, only when it
  // is to be handed in again: refused for good, or not reached a node, that one stands ([_drop]).
  // `unreached`: also when no node was there. Without its bytes nothing is handed in again, so any refusal is
  // for good.
  ({String? said, String? refused})? _keptAs(QrHandedTx r, Object e, {bool unreached = true}) {
    final boxed = r._trace.bytes != null;
    if (r._trace.earlier != null) {
      return boxed && !_disposed && e is QrError && _refusalOf(e) != null && qrHandInWord(_refusalOf(e)) == QrHandInWord.later ? (said: 'later', refused: null) : null;
    }
    // Closed: the wallet file names it, and it goes when the wallet is opened again.
    if (_disposed) return boxed ? (said: null, refused: null) : null;
    if (e is! QrError) return null;
    if (e.reason == 'qr_send_unreached' || e.reason == 'qr_send_no_node') return unreached && boxed ? (said: null, refused: null) : null;
    final reason = _refusalOf(e);
    if (reason == null) return null;
    if (!boxed) return (said: null, refused: _shortReason(reason));
    return switch (qrHandInWord(reason)) {
      QrHandInWord.has => (said: 'has', refused: null),
      QrHandInWord.later => (said: 'later', refused: null),
      QrHandInWord.never => (said: null, refused: _shortReason(reason)),
    };
  }

  // The reason a node gave for not taking a transaction, when that is what ended its hand-in.
  static String? _refusalOf(Object? e) {
    if (e is! QrError) return null;
    final cut = e.reason.indexOf('_refused:');
    return cut < 0 ? null : e.reason.substring(cut + '_refused:'.length);
  }

  // What the hand-in of `r`, which is not kept ([_keptAs]), ended with. Once it was put on a link to a node it may
  // land, whatever ended it: that is no answer. The one place that says so, for a transaction by itself and for a
  // part of a send. Of an action made again the one before it says so too ([_drop]).
  static Object _endOf(QrHandedTx r, Object e) =>
      !qrMayHaveLanded(e) && r._trace.sent == true && r._trace.earlier == null ? QrError('qr_wallet_answer') : e;

  // A node's reason as the wallet keeps it: one line, and not longer than the wallet file reads back.
  static String _shortReason(String? reason) {
    final line = (reason ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (line.isEmpty) return 'unknown';
    return line.length <= 200 ? line : line.substring(0, 200);
  }

  // `r` stays on its way with no yes of a node's ([_keptAs]).
  void _keep(QrHandedTx r, String? said, {String? refused}) {
    final i = _indexOf(r);
    _overtaken(r);
    r._trace
      ..out = false
      ..giving = false
      ..said = said
      ..refused = refused;
    if (said == 'has') r._trace.okAt = sync.ledger.height;
    r._trace.sent ??= _disposed ? null : false;
    if (i >= 0) _records[i] = _records[i]._unanswered();
    _moves += 1;
    _unsaved = true;
    _endUngiven();
    notifyListeners();
  }

  // The hand-in before `r` of the same action is not made again any more: `r` is in its place, and is the one
  // handed in again. The two spend the same lock and coin. So the bytes of that one serve nothing more and go; it
  // is held, and known when it lands, by what `r` keeps of it ([_TxTrace.also]).
  void _overtaken(QrHandedTx r) {
    if (r._trace.earlier case final before? when outbox != null) unawaited(_forget([before]));
    r._trace.earlier = null;
  }

  // The hand-in of `records` ended, or they were not handed in at all; `why` is what ended it. With no
  // answer ([qrMayHaveLanded]) the node may have the transaction: it is kept as one that may still land,
  // and one the wallet knows it made ([QrCoinGoal.others]). Otherwise no node was given it: its record goes,
  // and what it spends is free. The hand-in of the same action before it stands again ([_TxTrace.earlier]):
  // as one the node has, when that is why this one was refused ([_hasEarlier]), and with this one beside it
  // when a node was given this one ([QrHandedTx._beside]).
  // The answer: whether the wallet file may still have a record that is gone.
  bool _drop(List<QrHandedTx> records, {Object? why}) {
    final open = why != null && qrMayHaveLanded(why);
    var filed = false;
    for (final r in records) {
      final i = _indexOf(r), earlier = r._trace.earlier;
      if (open) {
        _overtaken(r);
        r._trace.out = false;
        // It was handed in: the wallet file is to know.
        if (r._trace.bytes != null) _unsaved = true;
        if (i >= 0) _records[i] = _records[i]._unanswered();
        continue;
      }
      r._trace.earlier = null;
      filed = filed || r._trace.out;
      r._trace.out = false;
      if (i >= 0 && earlier != null) {
        final named = _hasEarlier(why);
        if (named) earlier._trace.named = true;
        final both = r._trace.sent == true ? earlier._beside(r, switch (_refusalOf(why)) { final String said => _shortReason(said), null => null }) : earlier;
        _records[i] = named ? both._taken(sync.ledger.height) : both;
      } else if (i >= 0) {
        _records.removeAt(i);
      }
      _unnoteOut(r);
    }
    _unshow();
    _moves += 1;
    if (filed) _unsaved = true;
    notifyListeners();
    return filed;
  }

  // Whether a hand-in was refused because the node, or the chain, has a transaction that spends the same
  // lock or the same coin: of an action made again, its earlier hand-in.
  //   mempool_conflict  in the node's mempool
  //   stem_conflict     with the node, not in its mempool yet
  //   replace_named     named by the node's tip, for the next block
  //   lock_spent        in a block: the lock
  //   double_spend      in a block: the coin
  static bool _hasEarlier(Object? why) =>
      why is QrError &&
      const {'mempool_conflict', 'stem_conflict', 'replace_named', 'lock_spent', 'double_spend'}.any((said) => why.reason == 'qr_reserve_refused:$said');

  // As [_drop], and the wallet file is told at once of a record that is gone: opened again, the wallet
  // would hold the coins of what no node ever had.
  // Its bytes go first: a wallet closed in between does not hand it in again.
  Future<void> _letGo(List<QrHandedTx> records, {Object? why}) async {
    final filed = _drop(records, why: why);
    if (outbox != null && (why == null || !qrMayHaveLanded(why))) {
      // The file may still say that it is being made ([unfinished]).
      _unsaved = true;
      await _forget(records);
    }
    if (filed && !_disposed) await _saveKept();
  }

  // The transactions the wallet built as its file has them. One the file says was still being made was
  // handed to no node: it holds nothing, and a goal does not wait for it. The answer: whether one of those
  // was the send or lock the wallet made by itself ([coinEnding]).
  bool _restoreHanded(Object? saved) {
    var ending = false;
    if (saved == null) return ending;
    final unmade = <String>{};
    // A list that does not read may have held any record.
    for (final j in saved is List ? saved : [null]) {
      final read = qrSealHolds(j) ? QrHandedTx._fromJson(j) : null;
      if (read != null && (j as Map)['making'] == 1) {
        ending = ending || read._trace.ending;
        unmade.addAll(read.notes.map(qrHexOf));
        continue;
      }
      if (read == null) {
        _unread.add(_Unread.kept(j) ?? _Unread(since: sync.nowMs(), digest: _Unread.idOf(j)));
        continue;
      }
      // Without a store there are no bytes to hand in.
      if (outbox == null) read._trace.bytes = null;
      if (_records.any((t) => qrSameBytes(t.digest, read.digest))) continue;
      final size = read.hold.size, root = (j as Map)['treeNow'];
      if (read.hold.claim && size != null && root is String && RegExp(r'^[0-9a-f]{96}$').hasMatch(root)) sync.ledger.knowClaimRoot(size, root);
      // A ledger that has not read up to where it was built has no tree to fill its hold in from yet.
      _records.add(read._as(read.state, read.handedAt, hold: sync.ledger.height < read.hold.at ? read.hold : sync.ledger.filled(read.hold)));
    }
    _keepLostVotes();
    _moves += 1;
    _nameClaimSizes();
    final g = _goal;
    if (g != null && g.waiting.any(unmade.contains)) {
      g.waiting = [for (final cm in g.waiting) if (!unmade.contains(cm)) cm];
      g.unanswered = [for (final cm in g.unanswered) if (!unmade.contains(cm)) cm];
      // Nothing of the step went: the step is still to be made.
      if (g.waiting.isEmpty) {
        g
          ..step = max(0, g.step - 1)
          ..nextAt = null
          ..readyAt = null
          ..hold = null
          ..heldUntil = null;
      }
    }
    return ending;
  }

  // A vote handed in, and the wallet closed before its answer: it is kept as one with no answer is ([_castQueued]),
  // so what becomes of it, and of what was to follow it, is said ([voteFaults]). Of one a node refused the hold
  // line says it.
  void _keepLostVotes() {
    for (final t in _records) {
      final x = t._trace, id = x.lockId, act = x.act?.split(':'), epoch = t.hold.voteIn;
      if (t.kind != 'vote' || t.state != QrHandedState.unanswered || x.told || x.refused != null || id == null || act == null || epoch == null) continue;
      final k = _liveLock(id);
      if (k == null || k.position != t.lock) continue;
      final byte = qrReserveChoices.indexOf(act.first), second = act.last == '1';
      x.told = true;
      if (_lost.any((v) => v.isFor(id, epoch + 1, byte, second))) continue;
      _lost.add(_LostVote(
          lock: id, ballot: epoch + 1, byte: byte, second: second, sent: true, was: _castOn(k, epoch + 1)[second ? 1 : 0], leaf: k.position,
          replaced: x.lastChoice != act.first, hold: t.hold));
    }
  }

  // ---- Not finished ([QrUnfinished]) ----

  static const int _leftMost = 8;
  final List<QrUnfinished> _left = [];

  /// What the user asked for that did not go, though the wallet had it in hand: closed while it was proved,
  /// or a lock no node was given before its terms moved. It stands until it is dismissed ([dismissUnfinished])
  /// or the user asks for such a one anew.
  List<QrUnfinished> get unfinished => List.unmodifiable(_left);

  /// The user has read [unfinished]: of `kinds`, or all of them.
  Future<void> dismissUnfinished({Set<String>? kinds}) async {
    final before = _left.length;
    _left.removeWhere((u) => kinds == null || kinds.contains(u.kind));
    if (_left.length == before) return;
    _unsaved = true;
    notifyListeners();
    await _saveKept();
  }

  // The digests (hex) of the payments of [send] that did not go and of which no record is left: those no node
  // had, and those no block took or whose coin another transaction spent, whose record ([didNotGo]) goes once
  // the user sends anew. The newest, in the wallet file. Never one for a node's refusal alone.
  static const int _paidLapsedMost = 8;
  final List<String> _paidLapsed = [];
  void _payOver(String? tx) {
    if (tx == null || _paidLapsed.contains(tx)) return;
    if (_paidLapsed.length >= _paidLapsedMost) _paidLapsed.removeAt(0);
    _paidLapsed.add(tx);
  }

  // `t` is a payment of [send] that did not go: its digest is kept, for its record may not be.
  void _notePayment(QrHandedTx t) {
    if (!t._trace.payment || !_notGone(t)) return;
    final tx = qrHexOf(t.digest);
    if (_paidLapsed.contains(tx)) return;
    _payOver(tx);
    _unsaved = true;
  }

  /// Whether the payment of [send] named `tx` (its digest, hex) did not go though it was kept: no block took it
  /// and none can any more, or the wallet was closed before any node could have it. Another branch may hold one
  /// that lapsed: false all the same once a block read holds it, or while the wallet knows it may still land.
  /// False away from the tip.
  bool paymentOver(String tx) =>
      phase == QrWalletPhase.atTip &&
      _paidLapsed.contains(tx) &&
      !handedTxs.any((t) => qrHexOf(t.digest) == tx) &&
      !sync.ledger.landings.any((l) => l.digest != null && qrHexOf(l.digest!) == tx);

  /// Whether a payment of [send] may still land: until that is settled no other is to be made by itself.
  bool get paymentOpen => handedTxs.any((t) => t._trace.payment) || _unreadHeld.isNotEmpty;

  /// Whether that is only because a record in the wallet file does not read: nobody knows then what it was of.
  bool get recordUnread => _unreadHeld.isNotEmpty && !handedTxs.any((t) => t._trace.payment);

  /// Whether mined credit is held for such a record.
  bool get creditUnread => _unreadHeld.any((u) => _sharesOf(u).isNotEmpty);

  /// What a payment built now would be held under, for one a wallet file names with no hold: that one
  /// was not built later, so once no block can take this none can take that. Null away from the tip.
  Map<String, Object?>? get paymentHoldNow => phase == QrWalletPhase.atTip ? sync.ledger.spendHold().toJson() : null;

  /// Whether no block can take a payment built under `hold` ([paymentHoldNow]), and `more` blocks have come
  /// since the last one that could. Null when `hold` does not read, and false away from the tip.
  bool? paymentHoldOver(Object? hold, {int more = 0}) {
    final h = QrAnchorHold.fromJson(hold);
    if (h == null) return null;
    return phase == QrWalletPhase.atTip && sync.ledger.height > sync.ledger.lastMinable(h).block + more;
  }

  /// What the blocks this wallet has read say of the payment whose opening a wallet file has in `receipt` (its
  /// value, and rho of the note it pays) with its transaction not named. Null while that is not
  /// known: away from the tip, while its coins are still looked for, a part at each call, or when they are not
  /// among this wallet's.
  QrOpeningFate? openingFate(Object? receipt) => switch (_opening(receipt)) { (final coins, final value)? => coins.fate(value), _ => null };

  /// Whether a block this wallet has read has that payment, and to `payCode` ([QrOpeningCoins.paid]). False while
  /// that is not known.
  bool openingPaid(Object? receipt, String payCode) {
    if (_opening(receipt) case (final coins, final value)?) {
      try {
        return coins.paid(value, qrHexBytes((receipt! as Map)['r'], 32), qrDecodePayCode(payCode).addr);
      } on QrError {
        return false;
      }
    }
    return false;
  }

  (QrOpeningCoins, BigInt)? _opening(Object? receipt) {
    if (phase != QrWalletPhase.atTip || receipt is! Map) return null;
    final value = receipt['value'], rho = receipt['rho'];
    if (value is! int || rho is! String || !RegExp(r'^[0-9a-f]{96}$').hasMatch(rho)) return null;
    var coins = _openings[rho];
    if (coins == null || coins.stale) coins = _openings[rho] = QrOpeningCoins(sync.ledger, qrHexBytes(rho));
    coins.look(500);
    return (coins, BigInt.from(value));
  }

  final Map<String, QrOpeningCoins> _openings = {};

  // Such a one is asked for anew: what was not finished is no news. Whether anything changed.
  bool _tellLeft(Set<String> kinds, {bool payment = false}) {
    final before = _left.length;
    _left.removeWhere((u) => u.payment == payment && kinds.contains(u.kind));
    if (_left.length == before) return false;
    _unsaved = true;
    return true;
  }

  // What is being made now, as the wallet file names it until its bytes are on disk: closed before that,
  // the wallet says so when it is opened. A send in parts is one. Not a merge, which pays nothing out, nor
  // a vote the wallet casts by itself (its queue does so again), nor an action whose hand-in before, the
  // same, may still land.
  List<QrUnfinished> get _making {
    if (outbox == null) return const [];
    final groups = <String>{};
    return [
      for (final t in _records)
        if (_saidIfClosed(t))
          if (t._trace.group == null || groups.add(t._trace.group!))
            QrUnfinished(
              kind: t.kind,
              amount: t._trace.whole ?? (t.mint > BigInt.zero ? t.mint : t.amount),
              at: t._trace.began ??= DateTime.now().millisecondsSinceEpoch,
              payment: t._trace.payment,
              tx: t._trace.payment ? qrHexOf(t.digest) : null,
            ),
    ];
  }

  // Whether `t` is being made and is said not to be finished when the wallet is closed now.
  bool _saidIfClosed(QrHandedTx t) {
    final x = t._trace, before = x.earlier;
    if (t.state != QrHandedState.building || (x.bytes != null && x.out) || t.kind == 'merge') return false;
    // The hand-in before it is the same action: it stands then. But for a vote with another choice.
    if (before != null && (x.act == null || x.act == before._trace.act)) return false;
    return t.kind != 'vote' || (_votes[x.lockId]?.asked ?? true);
  }

  /// Whether something is being proved that does not go when the wallet is closed now, which the wallet then
  /// says ([unfinished]). Not a merge nor a vote the wallet casts by itself: it makes those again.
  bool get provesAsked => _records.any(_saidIfClosed);

  // Before the first proof of `records`: the wallet file says that they are being made. The goal's own were
  // saved as that already ([_goalToEnd]).
  Future<void> _noteMaking(List<QrHandedTx> records) async {
    if (outbox == null || records.every((r) => r._trace.out) || _making.isEmpty) return;
    await _saveKept();
  }

  /// The transactions on their way, oldest first: being sent (held, no node's answer yet), waiting
  /// for a block (taken by a node), and handed in with no answer (it may still land). Part of no
  /// figure. See [QrHandedTx].
  List<QrHandedTx> get handedTxs => List.unmodifiable(_with(_Fate.held));

  /// The transactions a node took that no block read holds yet, oldest first: the Shearview
  /// History rows "waiting for block" (C-1269).
  List<QrHandedTx> get waitingTxs => List.unmodifiable(handedTxs.where((t) => t.state == QrHandedState.waiting));

  /// The change of the transactions on their way ([handedTxs]), in units: what comes back from the
  /// notes they spend. Never in Spendable, Pending or any other figure (C-519): the line under
  /// them only (qr_pending_change.dart).
  BigInt get pendingChange => handedTxs.fold(BigInt.zero, (sum, t) => sum + t.change);

  /// How many of [handedTxs] bring change back.
  int get pendingChangeCount => handedTxs.where((t) => t.change > BigInt.zero).length;

  /// How many of the transactions the wallet built are over because a block spent what they spend and
  /// holds none of their notes (another transaction of the same coin, from another device of this
  /// seed). It should stay 0; it is said, not hidden.
  int get waitingLost => _with(_Fate.lost).length;

  /// The sends, locks and Reserve actions that did not go: no block took them and none can any more
  /// ([lastBlockOf]), or another transaction spent what they spend. It is what the wallet says was not
  /// sent, made or cast ([qrHoldLine]), until the user asks for such a one again. Those a goal's end
  /// speaks of are not among them ([coinFault] says it). Part of no figure.
  List<QrHandedTx> get lapsedTxs {
    final said = coinFault == null ? const <String>{} : _faultTxs;
    return List.unmodifiable(_records.where((t) =>
        !t._trace.told &&
        const {'send', 'lock', 'vote', 'claim', 'withdraw'}.contains(t.kind) &&
        _notGone(t) &&
        !_voteStands(t) &&
        !said.contains(qrHexOf(t.digest))));
  }

  /// Whether the wallet has the transaction named `tx` (its digest, hex) among those that did not go: no
  /// block it has read holds it and none can any more. False away from the tip.
  bool didNotGo(String tx) => phase == QrWalletPhase.atTip && _records.any((t) => _notGone(t) && qrHexOf(t.digest) == tx);

  // Of a vote that did not go: whether there is nothing to tell the user all the same. The wallet still
  // looks after that very vote ([_votes]), the chain shows it cast by another hand-in, or its lock is gone.
  bool _voteStands(QrHandedTx t) {
    final id = t._trace.lockId, act = t._trace.lastAct, choice = t._trace.lastChoice, epoch = t.hold.voteIn;
    if (id == null || act == null || epoch == null) return false;
    final q = _votes[id];
    if (q != null && q.ballot == epoch + 1 && q.choice == choice) return true;
    // Made since, and in this ballot: its own record says what becomes of it.
    if (_records.skip(_indexOf(t) + 1).any((u) => u._trace.lockId == id && u.hold.voteIn == epoch && u._trace.lastChoice == choice)) return true;
    final k = _liveLock(id);
    if (k == null) return _fateOf(t) != _Fate.lost;
    final cast = _castOn(k, epoch + 1), byte = qrReserveChoices.indexOf(choice!);
    // One that never left the wallet: with which of the lock's tags is not known.
    return choice == act.split(':').first ? cast[act.endsWith(':1') ? 1 : 0] == byte : cast.contains(byte);
  }

  QrOwnLock? _liveLock(String id) => sync.ledger.locks.live.where((l) => qrHexOf(l.id) == id).firstOrNull;

  /// The transactions handed in with no answer that a block may still hold, oldest first, but for the
  /// merges of the goal's step, which the goal line speaks of ([QrCoinGoal.waiting]), and the claims of
  /// mined credit, which the line under Claimable speaks of ([qrClaimingLine]).
  /// Of an action being made again it is the hand-in before, until the new one has its answer.
  List<QrHandedTx> get unansweredTxs => [
        for (final t in handedTxs)
          if ((t.state == QrHandedState.unanswered ? t : t._trace.earlier) case final open?)
            if (open.kind != 'mined' && !open.notes.any((cm) => _goal?.waiting.contains(qrHexOf(cm)) ?? false)) open,
      ];

  // The sends that stopped at one of their parts, each as the parts the wallet handed in: one line says
  // what went and what did not ([qrHoldLine]). Not one a goal's end speaks of.
  List<List<QrHandedTx>> get _cutSends {
    final fault = coinFault;
    final said = fault != null && (fault.startsWith('qr_goal_partial:') || fault.startsWith('qr_goal_lapsed:')) ? _faultTxs : const <String>{};
    final by = <String, List<QrHandedTx>>{};
    for (final t in _records) {
      if (t._trace.unsent != null) (by[t._trace.group!] ??= []).add(t);
    }
    return [
      for (final parts in by.values)
        if (!parts.any((t) => said.contains(qrHexOf(t.digest)))) parts,
    ];
  }

  // The user asks for one of `kinds` anew: what became of those before is read. Whether anything changed.
  bool _tellEnded(Set<String> kinds) {
    var changed = false;
    for (final t in _records) {
      if (!kinds.contains(t.kind)) continue;
      _notePayment(t);
      if (t._trace.cut.isNotEmpty) {
        t._trace.cut = const [];
        changed = true;
      }
      if (!t._trace.told && _notGone(t)) {
        t._trace.told = true;
        changed = true;
      }
    }
    if (changed) _unsaved = true;
    return changed;
  }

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

  // Every wait of the controller that a clock ends, and what ends it. [dispose] cancels them all and ends
  // each wait there and then, so none outlives the wallet and nothing hangs on one.
  final Map<Timer, void Function()> _waits = {};

  Timer _timed(Duration wait, void Function() end) {
    late final Timer timer;
    timer = Timer(wait, () {
      _waits.remove(timer);
      end();
    });
    _waits[timer] = end;
    return timer;
  }

  // Wait `wait`, or until the wallet is closed.
  Future<void> _pause(Duration wait) {
    if (_disposed) return Future<void>.value();
    final over = Completer<void>();
    _timed(wait, over.complete);
    return over.future;
  }

  // What `work` comes to, waited for no longer than `limit`, nor past the closing of the wallet: `over`
  // then, or a TimeoutException; and qr_wallet_closed, not that a node is slow, when the wallet was closed.
  // `work` itself goes on.
  Future<T> _within<T>(Future<T> work, Duration limit, {T Function()? over}) {
    final done = Completer<T>();
    void end() {
      if (done.isCompleted) return;
      if (over == null) {
        done.completeError(_disposed ? QrError('qr_wallet_closed') : TimeoutException('Future not completed', limit));
      } else {
        done.complete(over());
      }
    }

    final timer = _disposed ? null : _timed(limit, end);
    void stop() {
      timer?.cancel();
      _waits.remove(timer);
    }

    unawaited(work.then<void>((value) {
      stop();
      if (!done.isCompleted) done.complete(value);
    }, onError: (Object error, StackTrace trace) {
      stop();
      if (!done.isCompleted) done.completeError(error, trace);
    }));
    if (timer == null) end();
    return done.future;
  }

  // A wallet that is closed has nobody left to tell.
  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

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
      link = await _within(dialing, pickTimeout);
    } catch (_) {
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
      waited = await incoming.tick(sync.ledger, link,
          own: [
            for (final t in _records) ...[t.digest, for (final h in t._trace.also) qrHexBytes(h.digest)],
          ],
          atTip: () => phase == QrWalletPhase.atTip);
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
    if (_asking != null || _disposed) return null;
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

  // The node took it: from being sent to waiting for a block, and the screen is told. What it holds, and
  // until when, stays as the build set it: its anchor does not move with the hand-in.
  void _taken(QrHandedTx record) {
    _overtaken(record);
    record._trace.out = false;
    if (record._trace.bytes != null) {
      record._trace
        ..said = null
        ..okAt = sync.ledger.height;
    }
    _unsaved = true;
    final i = _indexOf(record);
    if (i >= 0) _records[i] = _records[i]._taken(sync.ledger.height);
    _moves += 1;
    notifyListeners();
  }

  /// SHE with nine confirmations waiting for an anchor, and SHE short of nine; null when not known.
  BigInt? get anchoring => phase == QrWalletPhase.atTip ? sync.ledger.anchoring : null;
  BigInt? get pending => phase == QrWalletPhase.atTip ? sync.ledger.pending : null;

  /// Mined credits this wallet can claim, only once the follow has reached the node's tip.
  BigInt? get claimable => phase == QrWalletPhase.atTip ? sync.ledger.claimable : null;

  void _set(QrWalletPhase p) {
    _phase = p;
    notifyListeners();
  }

  // No node answers: said as it is, until a round reaches one. Every round dials again, also a node put
  // aside for a fault when no other answers ([_dial]).
  void _noNode() {
    _hiccups = 0;
    node = null;
    nodeTip = null;
    _set(QrWalletPhase.noNode);
  }

  bool _faulty(QrNodeAddress a) {
    final at = _faults[a];
    if (at == null) return false;
    if (DateTime.now().difference(at) < faultHold) return true;
    _faults.remove(a);
    return false;
  }

  // Hang the link up; the next dial asks the node held first, alone ([_dial]): a dropped link, a
  // hand-in that got no answer and coming back to the front all dial the same node again, and
  // none of them rings every node.
  void _redial() {
    final p = _picked;
    _prefer = p?.address ?? _prefer;
    _picked = null;
    p?.source.close('reconnect');
  }

  // The node on this machine was left during a reading again because it does not serve the old
  // blocks: kept with the chain read, so it also holds after the wallet was closed (QrWalletSync.publicAsk).
  bool get _ownLacks => sync.publicAsk != 0;

  /// The last round ended with no node held: none answered, or each was left.
  bool stalled = false;

  // A node on this machine answered the last dial of it but is behind the wallet ([_dialOwn]).
  bool _ownBehind = false;

  // A node on this machine answered a dial in this round, whatever came of it since.
  bool _ownAnswered = false;

  /// The wallet checks its older blocks again, the node on this machine does not hold them, and
  /// the user has not yet said that they may be read from a public node ([allowPublicCheck]).
  /// Until then no public node is dialled, and the wallet shows no figure.
  ///
  /// Also while the check is not done and a node on this machine runs but can not serve it just
  /// now (it is behind, takes the connection and opens no link, or was left for a fault): the
  /// wallet waits for that node, goes on by itself when it serves, and the public node is
  /// offered meanwhile. Of that nothing is kept in the wallet file: a wallet opened again finds
  /// it anew.
  bool get askPublicCheck => sync.publicAsk == 1 || (_waitOwn && _mayWait);

  /// The words on the home page while [askPublicCheck].
  String get publicCheckQuestion => sync.publicAsk == 1 ? kQrAskPublicCheck : (_waitBehind ? kQrOfferPublicBehind : kQrOfferPublicNotReady);

  // The older blocks are not all checked, or the wallet is below the chain it had read.
  bool get _checkOpen => !sync.ledger.codesWhole || sync.shortOfLeft;

  // The one condition under which the wallet waits for the node on this machine: the check is
  // open and nothing was asked or answered yet. The dial sets the wait by it and the offer is
  // shown by it, so that neither outlives the other.
  bool get _mayWait => sync.publicAsk == 0 && _checkOpen;

  // The check is open, nothing was asked or answered, and a node on this machine runs but gave
  // no link to read on in the last dial ([_dialNode]); whether because it is behind. It stays so
  // while that node is dialled again and gives nothing new, so the offer does not go and come
  // back: it ends when the node serves what the check needs ([_onRead]), at the user's yes, and
  // when the check is done. A dial of that node that is refused does not end it ([_dialNode]).
  bool _waitOwn = false;
  bool _waitBehind = false;

  // Something on this machine took a connection of this round at a node's address: a link came
  // of the dial, or it ended in any way but a connection that was refused (qrNoConnection).
  bool _ownRuns = false;

  // A node on this machine was read from in this round and left because it has fewer blocks
  // than the chain the wallet had: it is behind, though no dial passed it over.
  bool _ownLeftBehind = false;

  /// The user's yes to [askPublicCheck]: the older blocks are read from a public node, once;
  /// the wallet then goes back to the node on its own machine.
  Future<void> allowPublicCheck() async {
    if (!askPublicCheck || _disposed) return;
    sync.publicAsk = 2;
    _waitOwn = false;
    // What the own node was left for is answered by the press: no round has ended since.
    lastFault = null;
    stalled = false;
    notifyListeners();
    // A save that does not land is said and tried again like any other; the yes stands meanwhile.
    await _saveKept();
    if (!_disposed) unawaited(round(timed: false));
  }

  // Hang up every link to the node: the one followed on and the one asked on for what waits.
  void _hangUpAll() {
    _closeWaitLink('reconnect');
    _redial();
  }

  // The nodes left for a fault in this round: not dialled again in it.
  final Set<QrNodeAddress> _leftNow = {};

  // The nodes put aside for a fault, but for those, the one put aside longest ago first.
  List<QrNodeAddress> get _aside => [
        for (final a in nodes())
          if (_faulty(a) && !_leftNow.contains(a)) a,
      ]..sort((a, b) => _faults[a]!.compareTo(_faults[b]!));

  void _leave(String reason) {
    final p = _picked;
    if (p != null) {
      _faults[p.address] = DateTime.now();
      _leftNow.add(p.address);
      p.source.close('left');
    }
    if (p != null && _waitFor == p.address) _closeWaitLink('left');
    _picked = null;
    node = null;
    lastFault = reason;
  }

  /// Ask every node again, the ones left for a fault included.
  void forgetFaults() => _faults.clear();

  static bool _droppedLink(String? reason) =>
      reason == 'qr_wallet_timeout' || reason == 'sync_node' || (reason != null && qrTransientDrop(QrError(reason)));

  /// Back at the front after an idle spell or a minimise (P4). The system may have dropped the
  /// links while the app slept, without a word: every node is asked again, the links are hung up
  /// (a read stuck on a dead one fails at once, and its round dials again, the node held before
  /// first), and the follow runs now, not at the next tick. A hand-in waiting for its answer
  /// keeps its link until the answer comes (the node may hold that transaction already): the
  /// link is hung up then. The next part of a send whose link was hung up dials again itself.
  Future<void> resume() async {
    if (_disposed) return;
    forgetFaults();
    _hiccups = 0;
    _closeWaitLink('resume');
    if (_submitting) {
      _redialAfterSubmit = true;
    } else {
      _redial();
    }
    while ((_busy || _readBeside) && !_disposed) {
      await _pause(const Duration(milliseconds: 20));
    }
    if (_disposed) return;
    await round(timed: false);
  }

  /// One round: follow the best placed node to its tip, or the next best when it fails; then, at
  /// the tip, ask what waits there ([incoming]), outside the follow.
  ///
  /// `timed` is false for a round something other than the clock asked for (the window got the
  /// focus back, [resume]): it is not one of the quiet rounds the wallet's own merging counts,
  /// and it starts no merge of the wallet's own, so a merge never comes at the moment the user
  /// comes back.
  Future<void> round({bool timed = true}) async {
    final (:ask, :save) = await _follow();
    // After the follow, with the link free: a hand-in does not wait for the wallet file.
    if (save) await _saveKept();
    if (_disposed) return;
    _dropDone();
    // What no block holds yet, first of all: it was asked for before anything the round makes.
    if (phase == QrWalletPhase.atTip) {
      _sweep();
      await _handInAgain();
      if (_disposed) return;
    }
    // The votes the wallet was asked for and can cast now (vote). After the read, with the link
    // free: a hand-in waits for a read in flight.
    if (phase == QrWalletPhase.atTip) {
      _dropLandedMerges();
      _judgeLostVotes();
      _dropShown();
      await _castQueued();
    }
    // Coin control: the next step of a merging goal, or the wallet's own merging once it has
    // been quiet a while (qr_coin_plan.dart). After the votes, with the link free.
    if (phase == QrWalletPhase.atTip) {
      if (timed) _quiet += 1;
      await _coinWork(own: timed);
    }
    // The ask this round started, if it started one; it holds nothing the follow or a send needs.
    if (ask != null) await ask;
  }

  // The public node held when the wallet moved over to a node on the user's own machine.
  QrNodeAddress? _publicHeld;

  // The node the user chose while another was being dialled: dialled next. And what ends that dial.
  QrNodeAddress? _chosen;
  bool _dialling = false;
  Completer<Never> _anew = Completer<Never>();

  /// The user chose the node `first`. A dial in flight, which may wait long for a busy node, ends at once,
  /// and `first` is dialled. A link that is open stays.
  void dialAnew(QrNodeAddress first) {
    if (_disposed || !_dialling) return;
    _faults.remove(first);
    _chosen = first;
    if (!_anew.isCompleted) _anew.completeError(QrError('qr_other_node'));
  }

  // As [_within], for a dial.
  Future<T> _dialWithin<T>(Future<T> work, Duration limit) => _within(Future.any<T>([work, _anew.future]), limit);

  // Is the dial over whatever a node answers: the wallet closed, or another node chosen?
  bool get _dialOver => _disposed || _chosen != null;

  // A node on the user's own machine that may be taken: the one held (`prefer`) asked first, then
  // the others. One that is behind what the wallet has read is passed over (an own node still
  // reading the chain would show an old tip as the tip and refuse the wallet's sends), but for
  // the check of the older blocks: while that is open it is read from as far as it has blocks
  // the check has not read, and its tip is never shown as the tip. No own node is taken but
  // through here.
  Future<QrPickedNode?> _dialOwn(List<QrNodeAddress> open, QrNodeAddress? prefer) async {
    final own = [
      if (prefer != null && prefer.ownMachine && open.contains(prefer)) prefer,
      for (final a in open)
        if (a.ownMachine && a != prefer) a,
    ];
    for (final a in own) {
      // Whether nothing took the connection. The app's dial ends only when the whole handshake
      // of the link is done: a node that is busy, full or hung takes the connection and opens
      // no link, and is a node that runs all the same.
      var refused = false;
      Future<QrWalletSource> taken(QrNodeAddress to) async {
        try {
          return await connect(to);
        } catch (error) {
          refused = qrNoConnection(error);
          rethrow;
        }
      }

      final mine = await qrPickWalletNode([a], taken, timeout: pickTimeout, start: sync.genesis.timeMs, within: _dialWithin);
      if (_dialOver) {
        mine?.source.close(_disposed ? 'closed' : 'other_node');
        return null;
      }
      if (!refused) _ownRuns = true;
      if (mine == null) continue;
      _ownAnswered = true;
      if (mine.status.height >= sync.stoodAt) return mine;
      // Behind the wallet, it is still the node the older blocks are checked on while it has one
      // the wallet has not read in that check: before the check began every block is such a one.
      if (!sync.ledger.codesWhole || (sync.shortOfLeft && mine.status.height > sync.ledger.height)) return mine;
      _ownBehind = true;
      mine.source.close('behind');
    }
    return null;
  }

  // Dial a node: one on the user's own machine first (dialling it tells nobody anything, and a
  // wallet that took a public node while its own was still starting moves over to its own); then
  // the public node held before, alone, when it is still one to ask; else the best placed of the
  // public ones (qrPickWalletNode). One put aside for a fault ([_faults]) is passed over while another
  // answers; when none does, those are asked too, the one put aside longest ago first: with one public
  // node every round dials it. Once the wallet is closed, or the user chose another node ([dialAnew]),
  // nothing more is dialled: such a dial says nothing of the node.
  Future<QrPickedNode?> _dial() async {
    _dialling = true;
    try {
      return await _dialNode();
    } finally {
      _dialling = false;
    }
  }

  Future<QrPickedNode?> _dialNode() async {
    _anew = Completer<Never>()..future.ignore();
    final prefer = _chosen ?? _prefer;
    _chosen = null;
    _prefer = null;
    final open = [for (final a in nodes()) if (!_faulty(a)) a];
    // The public node to ask alone: the one held, or, when the own node the wallet had moved to is
    // gone or at fault, the one held before that. Never every public node at once while it answers.
    final back = _publicHeld;
    final held = prefer != null && !prefer.ownMachine && open.contains(prefer) ? prefer : (back != null && open.contains(back) ? back : null);
    _ownBehind = false;
    var mine = await _dialOwn(open, prefer);
    // While nothing may go to a public node, the node on this machine is asked every round,
    // also when it was just left for a fault: the dial tells nobody anything.
    if (mine == null && !_dialOver && (_ownLacks || _checkOpen) && sync.publicAsk != 2) {
      mine = await _dialOwn([for (final a in _aside) if (a.ownMachine) a], null);
    }
    if (mine != null) {
      if (held != null) _publicHeld = held;
      return mine;
    }
    if (_dialOver) return null;
    // The check is open and nothing was asked yet: while a node of the user's runs on this
    // machine, nothing of the check goes to a public node. The wallet waits for its own node
    // and offers the public one ([askPublicCheck]). With no node on this machine at all the
    // wallet is where one without a node of its own is. But a node it waits for already is
    // still waited for when a dial of it is refused (it was stopped, or is starting again):
    // the screen says that the wallet waits, and the offer is there for the user who does not.
    final wait = _mayWait && (_ownRuns || _waitOwn);
    final behind = _ownBehind || _ownLeftBehind;
    if (wait != _waitOwn || (wait && _waitBehind != behind)) {
      _waitOwn = wait;
      _waitBehind = behind;
      notifyListeners();
    }
    // The user is asked first ([askPublicCheck]): no public node is dialled.
    if (askPublicCheck) return null;
    // On its way back to its own node after the old blocks were read from a public one: while
    // that node runs (it answered a dial of this round: it is behind, or was left for a fault
    // since), it is waited for, and nothing goes to a public node. When no node answers on this
    // machine at all, the wallet is where one without a node of its own is, and goes on as that
    // one does. That holds too for something on this machine that takes the connection and never
    // answers as a node: the check is done, there is no offer to show any more, and a wallet that
    // waited for it would show no sum for as long as it stayed so (as 11.3.0).
    if (sync.publicAsk == 3) {
      if (_ownBehind || _ownAnswered) return null;
      sync.publicAsk = 0;
      _unsaved = true;
    }
    if (held != null) {
      final again = await qrPickWalletNode([held], connect, timeout: pickTimeout, start: sync.genesis.timeMs, within: _dialWithin);
      if (again != null) return again;
      if (_dialOver) return null;
    }
    final public = [
      for (final a in open)
        if (!a.ownMachine) a,
    ];
    var any = await qrPickWalletNode(public, connect, timeout: pickTimeout, start: sync.genesis.timeMs, within: _dialWithin);
    for (final a in _aside) {
      if (any != null || _dialOver) break;
      any = a.ownMachine ? await _dialOwn([a], null) : await qrPickWalletNode([a], connect, timeout: pickTimeout, start: sync.genesis.timeMs, within: _dialWithin);
    }
    // No node answered (no network): nothing says the one held is gone, so it is still the one
    // asked first when the network is back.
    if (any == null) _prefer = prefer != null && open.contains(prefer) ? prefer : held;
    return any;
  }

  // A round ended with the link to the node on this machine dropped, every time it was dialled
  // again, while the older blocks are checked or the user's yes still lasts (the app holds its
  // node, so a dropped link is dialled again and the node is not left). It is put aside as a
  // node at fault.
  // Nothing asked yet: the wallet offers the public node ([askPublicCheck]). The node is dialled
  // again every round all the same ([_dialNode]) and read from as soon as it serves: then the
  // offer goes ([_onRead]).
  // After the user's yes: the next dial passes it by and asks the public node, as the user
  // said. The yes is in the wallet file and this mark is not, so the mark is made anew by every
  // round that ends so: after a restart, after coming back to the front, after its time is up.
  // The yes lasts until the public node's tip ([QrWalletSync.publicAsk] 2), which is past the
  // height the wallet had, where the check itself is done: the node is passed by for as long
  // as the yes lasts.
  // With nothing to check and nothing answered the node is held as it always was: not put
  // aside, nothing said.
  void _offerForDropped(QrNodeAddress? own) {
    if (own == null || !(_checkOpen || sync.publicAsk == 2)) return;
    _faults[own] = DateTime.now();
    // Only while nothing was asked is there something to say: after the yes the wallet goes on.
    if (sync.publicAsk != 0) return;
    lastFault = 'sync_node';
    if (_waitOwn && !_waitBehind) return;
    _waitOwn = true;
    _waitBehind = false;
    notifyListeners();
  }

  // Whether a follow is reading on the waiting link ([_followBeside]): one reads at a time.
  bool _readBeside = false;

  // How often the node has answered on the link of such a follow ([_waitingLinkTo]).
  int _besideAnswers = 0;

  /// Once a hand-in is over, how long the read beside it may go without an answer. The link would be given up only
  /// after a minute ([qrWalletIdleTimeout]), and no other follow begins while that one is out.
  static const Duration besideStill = Duration(seconds: 3);

  bool _besideWatched = false;

  // The hand-in is over and the read beside it is not: it goes on as long as its node answers. A link gone silent is
  // closed, which ends that read, and the ordinary follow takes over on the other link.
  Future<void> _watchBeside() async {
    if (_besideWatched) return;
    _besideWatched = true;
    try {
      while (_readBeside && !_disposed) {
        final seen = _besideAnswers;
        await _pause(besideStill);
        if (_readBeside && !_disposed && _besideAnswers == seen) return _closeWaitLink('beside_still');
      }
    } finally {
      _besideWatched = false;
    }
  }

  // Whether the last such follow broke off, which is then why the wallet is below the tip: it is tried again.
  bool _besideFell = false;

  // The follow while the node followed checks a hand-in, which can take a minute: on the link that asks the
  // same node what waits for a block, open beside the other as long as the wallet is at the tip. No further
  // link, and the asks are the ones of every follow. Only for a wallet at the tip with nothing else to settle:
  // the rest, and whatever goes wrong here, is for the follow after the hand-in, which holds it against no node.
  Future<({Future<void>? ask, bool save})> _followBeside() async {
    const none = (ask: null, save: false);
    final picked = _picked;
    if (!_submitting || _asking != null || _disposed || picked == null) return none;
    if (((phase != QrWalletPhase.atTip || belowTip) && !_besideFell) || readingAgain || sync.publicAsk != 0) return none;
    _readBeside = true;
    final over = Completer<void>();
    // Nothing else asks on that link meanwhile.
    _asking = over.future;
    final before = sync.ledger.height;
    try {
      final link = await _waitingLinkTo(picked);
      if (link == null || _disposed) return none;
      final tip = (await _within(link.hello(), pickTimeout)).height;
      if (_disposed) return none;
      nodeTip = tip;
      // As the ordinary follow: more than one range behind, no figure is the tip's until it is reached.
      if (tip - before > qrWalletRange) _set(QrWalletPhase.syncing);
      final r = await sync.follow(_Answered(link, () => _besideAnswers += 1), work: picked.work(), onRead: _onRead, onBack: _onBack);
      if (_disposed) return none;
      _noteWork(r);
      _followEnded(reached: r.ok);
      _besideFell = !r.ok;
      if (r.ok) {
        _missedLook = false;
      } else {
        _closeWaitLink('beside');
      }
      return (ask: null, save: sync.ledger.height != before || r.fork != null || _toSave);
    } catch (_) {
      if (_disposed) return none;
      _closeWaitLink('beside');
      _besideFell = true;
      _followEnded(reached: false);
      return none;
    } finally {
      _asking = null;
      over.complete();
      _readBeside = false;
      if (_missedLook && !_busy && _timer != null && !_disposed) unawaited(round(timed: false));
    }
  }

  // The follow; at the tip, the ask of what waits it started (not part of the busy section), and whether the
  // wallet file is to be written now.
  Future<({Future<void>? ask, bool save})> _follow() async {
    const none = (ask: null, save: false);
    if (_readBeside) return none;
    if (_busy) {
      _missedLook = true;
      return _followBeside();
    }
    _busy = true;
    _missedLook = false;
    _besideFell = false;
    _leftNow.clear();
    // A link to a node on this machine held from the round before is one that answered.
    _ownAnswered = _picked?.address.ownMachine == true;
    _ownRuns = _ownAnswered;
    _ownLeftBehind = false;
    try {
      // Whether a node answered a dial of this round, or the link held was still there.
      var reached = false;
      // The node on this machine whose link dropped in this round while it is held ([hold])
      // and nothing is asked just now (mark 0 or 2). What follows from it is decided when the
      // round ends ([_offerForDropped]).
      QrNodeAddress? dropped;
      // At most one try per node in a round.
      for (var left = nodes().length + 1; left > 0; left--) {
        if (_disposed) return none;
        var picked = _picked;
        if (picked == null) {
          picked = await _dial();
          if (_disposed) {
            picked?.source.close('closed');
            return none;
          }
          if (picked == null) {
            // The user chose another node: no try of this round's.
            if (_chosen != null) {
              left += 1;
              continue;
            }
            // The user is asked before a public node is read from, or the wallet waits for its
            // own node to catch up on its way back to it: that is no node at fault.
            if (askPublicCheck || sync.publicAsk == 3) {
              _hiccups = 0;
              _set(QrWalletPhase.syncing);
              return (ask: null, save: _toSave);
            }
            if (hold && nodes().isNotEmpty) {
              _hiccups += 1;
              if (_hiccups <= 3) continue;
            }
            // That no node answers is not said in a round one did.
            if (reached) break;
            _noNode();
            return none;
          }
          _picked = picked;
          node = picked.address;
          // A node is held again: no line says any more that none is.
          stalled = false;
        }
        reached = true;
        final before = sync.ledger.height;
        try {
          final tip = (await _within(picked.source.hello(), pickTimeout)).height;
          nodeTip = tip;
          if (phase != QrWalletPhase.atTip || tip - before > qrWalletRange) _set(QrWalletPhase.syncing);
          // A wallet file of before every key was tried on every block: read again from the
          // start, on this link, which was dialled for it (such a file is found when the
          // wallet opens, before any link). The node is asked what a first read asks.
          _readAgain();
          final again = readingAgain;
          final r = await sync.follow(picked.source, work: picked.work(), onRead: _onRead, onBack: _onBack);
          _noteWork(r);
          if (r.ok) {
            _hiccups = 0;
            _faults.remove(picked.address);
            // At the tip as soon as the tip block is read: the figures are the chain's from here,
            // and they do not wait for the wallet file.
            _followEnded(reached: true);
            // A reading again is saved when it ends, also at the height it began at, and when a
            // save on its way took the mark: the file then says the reading is done.
            final save = sync.ledger.height != before || r.fork != null || _toSave || again;
            // The old blocks came from another node because the one on this machine does not
            // serve them (one that joined the chain later): the wallet goes back to its own,
            // which serves the tip, before anything more is asked or handed in.
            if (_ownLacks && phase == QrWalletPhase.atTip) {
              _unsaved = true;
              if (picked.address.ownMachine || sync.publicAsk == 3) {
                // On its own node again (or on one the user chose since): nothing is pending.
                sync.publicAsk = 0;
              } else {
                // Whole, on the public node: the mark stays, in the file too, until the wallet
                // is on its own node. This link is hung up before anything more is asked or
                // handed in on it, and the own node is dialled in this round.
                sync.publicAsk = 3;
                _faults.removeWhere((a, _) => a.ownMachine);
                _hangUpAll();
                _prefer = null;
                node = null;
                nodeTip = null;
                left += 1;
                continue;
              }
            }
            // The node has less than the chain the wallet had read (it is behind, or on a
            // lighter branch): it is left like a node at fault, and the next one is asked.
            if (sync.shortOfLeft) {
              // Written when something was read, not at every round on a node that stays behind.
              if (sync.ledger.height != before || r.fork != null) _unsaved = true;
              if (picked.address.ownMachine) _ownLeftBehind = true;
              _leave('node_behind');
              _set(QrWalletPhase.syncing);
              continue;
            }
            // What waits for a block in the node's open mempool: one ask a round, on a link of its
            // own to this node (C-1275), outside the busy section. A failed answer dials that link
            // again next round; it holds nothing against the node.
            return (ask: phase == QrWalletPhase.atTip ? _startAsk(picked) : null, save: save);
          }
          // A node that stopped in the middle of an answer (qr_wallet_client.dart
          // qrWalletIdleTimeout), or a link that dropped in the middle of a read (closed, reset,
          // gone: sync_node is the follow's word for a node that went away), as a system does
          // to an app left idle or minimised: with the node held, a hiccup like any other
          // dropped link. It is dialled again; it is not left for [faultHold].
          if (hold && _droppedLink(r.reason)) throw TimeoutException(r.reason);
          _followEnded(reached: false);
          // The chain read again so far is a branch the wallet can not leave by going back, it
          // is short of the chain the wallet had, and this node's chain has more work by headers
          // that were checked (QrWalletSync.follow): the reading starts once more, on this node.
          if (r.reason == 'reorg_start_again') {
            sync.startAgain();
            _worked.clear();
            _unsaved = true;
            _onBack();
            left += 1;
            continue;
          }
          // The node on this machine does not serve the old blocks (it joined the chain later):
          // once they are read from another node the wallet comes back to it.
          // Also on the way back ([QrWalletSync.publicAsk] 3): an own node that does not serve the
          // blocks the wallet needs next is not one to wait for. The user is asked, as before.
          if (picked.address.ownMachine && (r.reason ?? '').startsWith('scan_unserved') && ((again && sync.publicAsk == 0) || sync.publicAsk == 3)) {
            sync.publicAsk = 1;
            _unsaved = true;
          }
          _leave(r.reason ?? 'sync_failed');
        } catch (error) {
          if (_disposed) return none;
          _followEnded(reached: false);
          if (hold && qrTransientDrop(error)) {
            _redial();
            _hiccups += 1;
            // The node on this machine dropped the link and nothing is asked just now: when the
            // round ends so, the wallet offers the public node while the older blocks are still
            // to check or, for as long as the user's yes lasts, passes the node by
            // ([_offerForDropped]).
            if (picked.address.ownMachine && (sync.publicAsk == 0 || sync.publicAsk == 2)) dropped = picked.address;
            if (_hiccups <= 3) continue;
            _hiccups = 0;
            _set(QrWalletPhase.syncing);
            _offerForDropped(dropped);
            return none;
          }
          _leave('sync_node');
        }
        _set(QrWalletPhase.syncing);
      }
      _offerForDropped(dropped);
      if ((hold || reached) && phase != QrWalletPhase.atTip) {
        _hiccups = 0;
        // Syncing is said of a node that is read from: with none reached there is nothing to wait for.
        if (reached) {
          _set(QrWalletPhase.syncing);
        } else {
          _noNode();
        }
      }
      // What was read from a node that was left (one behind the chain the wallet had) is written.
      return (ask: null, save: _toSave);
    } finally {
      _busy = false;
      stalled = _picked == null;
    }
  }

  // ---- Handed in again (qr_outbox.dart; Owner, 22 Dec 2026) ----

  bool _againBusy = false;
  Timer? _againTimer;

  // The wallet's clock from which the next one may go, after any hand-in; and how often in a row a node
  // asked the wallet to wait.
  Duration _againAt = Duration.zero;
  int _againSlow = 0;

  // Whether the terms a lock was asked for on have moved: it is not handed in any more.
  // Of a withdrawal: a period has ended whose return the lock has not claimed, which it would give up.
  bool _termsMoved(QrHandedTx t) => switch (t.kind) {
        'lock' => t._trace.unlock != null && sync.ledger.locks.nextLockUnlock != t._trace.unlock,
        'withdraw' => _givesUpReturn(t.lock),
        _ => false,
      };

  // Whether a withdrawal of the lock at the tree place `lock` would give up the return of an ended period: a
  // withdrawal ends the lock, and the chain does not refuse it for that.
  bool _givesUpReturn(int? lock) => sync.ledger.locks.live.any((l) => l.position == lock && sync.ledger.locks.claimDue(l));

  // Whether `t` is to be handed in again now, but for the pace: it may still land, and no node was given it
  // yet, or none answered, or one that has not taken it may now, a block on; one that a node says it has,
  // only every [qrAgainBlocks] blocks. After no answer it is tried once more at the same block.
  bool _due(QrHandedTx t) {
    final x = t._trace, height = sync.ledger.height;
    if (x.bytes == null || t.state == QrHandedState.building || _fateOf(t) != _Fate.held || _over(t.hold) || _termsMoved(t)) return false;
    if (x.unwished || x.refused != null) return false;
    if (_asksPayable(t) && payable?.call(qrHexOf(t.digest)) != true) return false;
    final tried = x.triedAt;
    if (x.okAt case final has?) return height - max(has, tried ?? 0) >= qrAgainBlocks;
    return tried == null || height > tried || (x.said == null && x.tries < 2);
  }

  // Whether [payable] is asked before `t` is handed in.
  bool _asksPayable(QrHandedTx t) => payable != null && t._trace.payment && t._trace.sent == false;

  // Whether the user, or the wallet, is making a transaction now: that one goes first.
  bool get _makingOne => _records.any((t) => t.state == QrHandedState.building);

  // Hand in again the oldest transaction that is due ([_due]), with the bytes it was first made of: one at a
  // time, [qrAgainPace] after any other hand-in. Nothing is proved here, and a failure is no news: it is
  // tried again. While the wallet follows by itself ([start]) the next one goes as soon as the pace lets it.
  Future<void> _handInAgain() async {
    final box = outbox;
    if (box == null || _againBusy || _disposed || _picked == null || phase != QrWalletPhase.atTip || belowTip || _makingOne) return;
    _againBusy = true;
    try {
      // A lock no node has seen, whose terms have moved, is not made: its coins are free. Nor is a withdrawal
      // that would now give up a return: its lock is free, to claim first.
      final moved = _records.where((t) => t._trace.bytes != null && t._trace.sent == false && _fateOf(t) == _Fate.held && _termsMoved(t)).toList();
      for (final t in moved) {
        await _endMoved(t);
      }
      // Nor is a payment no node has seen, when what it was made for is gone.
      final off = _records.where((t) => _asksPayable(t) && t.state != QrHandedState.building && payable?.call(qrHexOf(t.digest)) == false).toList();
      for (final t in off) {
        _payOver(qrHexOf(t.digest));
        await _letGo([t]);
        await _saveKept();
      }
      if (_disposed) return;
      final t = _records.where(_due).firstOrNull;
      if (t == null || _clock() < _againAt) return;
      final Uint8List? bytes;
      try {
        bytes = await box.read(qrHexOf(t.digest), t._trace.bytes!);
      } catch (_) {
        _againAt = _clock() + qrAgainPace;
        return;
      }
      if (_disposed) return;
      final item = bytes == null ? null : _itemOf(bytes);
      if (item == null) {
        // Missing or damaged: it is one with no answer that can not be handed in again.
        _unsaved = true;
        await _forget([t]);
        notifyListeners();
        return;
      }
      await _sendAgain(t, item);
    } catch (_) {
      // The next round looks again.
    } finally {
      _againBusy = false;
      if (!_disposed && _timer != null && _againTimer == null && _records.any(_due)) {
        final left = _againAt - _clock();
        _againTimer = _timed(left < const Duration(seconds: 1) ? const Duration(seconds: 1) : left, () {
          _againTimer = null;
          if (_timer != null) unawaited(_handInAgain());
        });
      }
    }
  }

  static Map<String, Object?>? _itemOf(Uint8List bytes) {
    try {
      final item = qrWireDecode(bytes);
      return item is Map<String, Object?> ? item : null;
    } on QrError {
      return null;
    }
  }

  Future<void> _sendAgain(QrHandedTx t, Map<String, Object?> item) async {
    final x = t._trace;
    // The last word before it goes: nothing has settled it since, and the user makes none meanwhile.
    void ask() {
      final i = _indexOf(t);
      if (i < 0 || _makingOne || belowTip || !_due(_records[i])) throw const _NotNow();
    }

    void last(QrNodeAddress? node) {
      ask();
      _marked(t, node: node);
    }

    final QrSubmitAnswer said;
    try {
      said = await _handInTo(t, item, ask, last);
    } on _NotNow {
      return;
    } catch (e) {
      if (_disposed) return;
      // No answer, or no node that takes any.
      _againAt = _clock() + qrAgainPace;
      if (qrMayHaveLanded(e)) x.said = null;
      _unsaved = true;
      notifyListeners();
      return;
    } finally {
      if (x.giving) {
        x.giving = false;
        _unsaved = true;
      }
    }
    if (_disposed) return;
    _unsaved = true;
    if (said.reason != 'wallet_submit_rate') _againSlow = 0;
    if (said.ok) {
      _takenAgain(t);
      return;
    }
    switch (qrHandInWord(said.reason)) {
      case QrHandInWord.has:
        x
          ..said = 'has'
          ..okAt = sync.ledger.height;
      case QrHandInWord.later:
        x.said = 'later';
        if (said.reason == 'wallet_submit_rate') {
          // Not of the transaction: it goes again once the node lets the wallet, each time later.
          if (_againSlow < 5) _againSlow += 1;
          _againAt = _clock() + qrAgainPace * (1 << _againSlow);
          x.triedAt = null;
        } else {
          // Whatever a node said before, this one does not have it.
          x.okAt = null;
          // Nor is it said any more of a vote that a node has it, for having refused a later one.
          if (x.named) {
            x.named = false;
            final i = _indexOf(t);
            if (i >= 0) _records[i] = _records[i]._unanswered();
            _moves += 1;
          }
          // Nor of the send or lock the wallet made by itself after merging.
          if (_doneTxs.contains(qrHexOf(t.digest))) {
            _doneTxs.clear();
            coinDone = null;
          }
        }
      case QrHandInWord.never:
        await _refusedAgain(t, _shortReason(said.reason));
        return;
    }
    notifyListeners();
  }

  // Hand `item` of `t` to the node that had it, on a link of its own when the wallet follows another now;
  // to the one it follows when that node is not among the known ones any more, is at fault, or was gone for
  // [qrAgainAway]. `last` is told which node.
  Future<QrSubmitAnswer> _handInTo(QrHandedTx t, Map<String, Object?> item, void Function() ask, void Function(QrNodeAddress? node) last) async {
    final x = t._trace;
    // As at its first hand-in: asked before the wallet file says that a node may have it.
    Future<void> noted() async {
      ask();
      await _noteGiven(t);
    }

    final had = x.node == null || x.node == _nameOf(_picked?.address) ? null : nodes().where((a) => _nameOf(a) == x.node).firstOrNull;
    final gone = x.away;
    if (had == null || _faulty(had) || (gone != null && _clock() - gone >= qrAgainAway)) {
      final said = await _handIn(item, qrAgainTimeout, last: () => last(_picked?.address), ready: x.payment ? noted : null, again: true);
      x.away = null;
      return said;
    }
    Never away() {
      x.away ??= _clock();
      _againAt = _clock() + qrAgainPace;
      throw const _NotNow();
    }

    final dialing = connect(had);
    final QrWalletSource link;
    try {
      link = await _within(dialing, pickTimeout);
    } catch (_) {
      // The dial may still open later: hang that link up, or the node holds it for nothing.
      unawaited(dialing.then((s) => s.close('late'), onError: (_) {}));
      away();
    }
    try {
      if (link is! QrWalletSubmitter) away();
      if (x.payment) await noted();
      if (_disposed || phase != QrWalletPhase.atTip) throw const _NotNow();
      last(had);
      final said = await _within((link as QrWalletSubmitter).submit(item), qrAgainTimeout);
      x.away = null;
      return said;
    } catch (e) {
      if (e is! _NotNow) x.away ??= _clock();
      rethrow;
    } finally {
      link.close('done');
    }
  }

  // A node says yes to `t`, handed in again: it is on its way like any other, and what was said of it for
  // want of an answer is over.
  void _takenAgain(QrHandedTx t) {
    final i = _indexOf(t), x = t._trace;
    x
      ..said = null
      ..okAt = sync.ledger.height;
    if (i < 0) return;
    if (_records[i].state != QrHandedState.waiting) _taken(_records[i]);
    final made = {for (final cm in t.notes) qrHexOf(cm)};
    _goal?.unanswered.removeWhere(made.contains);
    if (t.kind == 'vote') _lost.removeWhere((v) => _isVote(v, t));
    if ((_fault?.startsWith('qr_goal_unknown:') ?? false) && _faultTxs.contains(qrHexOf(t.digest))) _setFault(null);
    notifyListeners();
  }

  // Whether `v` is of the very vote `t`: its lock, its ballot, its tag and its choice.
  static bool _isVote(_LostVote v, QrHandedTx t) =>
      v.lock == t._trace.lockId && v.ballot == (t.hold.voteIn ?? -2) + 1 && t._trace.act == '${qrReserveChoices[v.byte]}:${v.second ? 1 : 0}';

  // `t`, handed in again, is refused for good. What has left the wallet stays held until the chain settles it:
  // `t` is held as before, up to its own last block, with its bytes, and is only not handed in any more. Of a
  // send in parts, nothing that follows goes by itself either, as when a part is refused at its first hand-in:
  // those no node was given, for sure, end, and that is said with the parts that went or may land
  // ([_TxTrace.unsent]); one of which that is not known (the wallet was closed as it went) is held up to its last
  // block.
  Future<void> _refusedAgain(QrHandedTx t, String why) async {
    final x = t._trace, i = _indexOf(t);
    if (i < 0) return;
    x
      ..refused = why
      ..said = null
      ..named = false
      ..okAt = null;
    // Whatever a node said before, it is no longer said that a node has it.
    _records[i] = _records[i]._unanswered();
    final over = [
      for (final r in _records)
        if (x.group != null && r._trace.group == x.group && r._trace.bytes != null && r._trace.sent == false) r,
    ];
    if (over.isNotEmpty) {
      final cut = <_NotSent>[for (final r in over) (amount: r.amount, why: null, told: false)];
      for (final r in _records) {
        if (r._trace.group == x.group && !over.contains(r)) r._trace.cut = [...r._trace.cut, ...cut];
      }
      _drop(over);
    }
    for (final r in _records.skip(_indexOf(t) + 1)) {
      if (x.group != null && r._trace.group == x.group && r.state == QrHandedState.unanswered && r._trace.okAt == null) r._trace.unwished = true;
    }
    final digests = {qrHexOf(t.digest), for (final r in over) qrHexOf(r.digest)};
    if (_faultTxs.any(digests.contains)) _setFault(null);
    if (_doneTxs.any(digests.contains)) {
      _doneTxs.clear();
      coinDone = null;
    }
    final g = _goal;
    for (final cm in t.notes.map(qrHexOf)) {
      if (g != null && g.waiting.contains(cm) && !g.unanswered.contains(cm)) g.unanswered.add(cm);
    }
    _moves += 1;
    _unsaved = true;
    notifyListeners();
    await _forget(over);
    await _saveKept();
  }

  // The lock `t`, which no node was given, for sure, can not be handed in any more, for its terms have moved:
  // its coins are free, its bytes go, and that is said ([unfinished]).
  Future<void> _endMoved(QrHandedTx t) async {
    if (_faultTxs.contains(qrHexOf(t.digest))) _setFault(null);
    _drop([t]);
    await _forget([t]);
    if (_left.length >= _leftMost) _left.removeAt(0);
    _left.add(QrUnfinished(kind: t.kind, amount: t.amount, at: DateTime.now().millisecondsSinceEpoch, why: t.kind == 'withdraw' ? 'qr_reserve_claim_first' : 'qr_lock_terms_moved'));
    _unsaved = true;
    notifyListeners();
    await _saveKept();
  }

  // The hand-in before `t` of the same action, as the wallet had it then: it spends the same leaf and the
  // same coin. It has no bytes any more, so it is held up to its own last block and not handed in again. Null
  // when there was none, or no block can hold it: its last one has gone by, or no node was ever given it.
  QrHandedTx? _handInBefore(QrHandedTx t) {
    final x = t._trace;
    var n = x.also.length;
    while (n > 0 && x.also[n - 1].ungiven) {
      n -= 1;
    }
    final notes = t.notes.length - 1 - (x.also.length - n);
    if (t.lock == null || n == 0 || notes < 1) return null;
    final first = x.also[n - 1], hold = sync.ledger.filled(first.hold ?? t.hold);
    if (_over(hold)) return null;
    return QrHandedTx(
      kind: t.kind,
      amount: t.amount,
      fee: t.fee,
      change: t.change,
      mint: t.mint,
      notes: t.notes.sublist(0, notes),
      digest: qrHexBytes(first.digest),
      spent: t.spent,
      lock: t.lock,
      at: first.at ?? t.at,
      state: QrHandedState.unanswered,
      handedAt: first.at ?? t.handedAt,
      hold: hold,
      shares: t.shares,
    ).._trace = (_TxTrace()
      ..told = x.told
      ..wish = x.wish
      ..act = first.act
      ..lockId = x.lockId
      ..refused = first.refused
      ..also = [for (final h in x.also.take(n - 1)) _kindred(h, later: false)]);
  }

  // The votes that no node was ever given and that are not what the user wants any more: they are not handed
  // in, so they can not land. Each ends, and what it spends is free. Asked whenever one of the two comes to be
  // so: at a press ([vote]), and when a hand-in ends with no node reached ([_keep]).
  void _endUngiven() {
    bool ends(QrHandedTx r) => r.kind == 'vote' && r._trace.unwished && r._trace.sent == false && r.state != QrHandedState.building;
    final over = <QrHandedTx>[];
    for (final t in List.of(_records)) {
      if (ends(t)) {
        over.add(t);
        if (_handInBefore(t) case final given?) _records[_indexOf(t)] = given;
      } else if (t._trace.earlier case final before? when ends(before)) {
        // It does not stand again when `t` does not go; the one before it that a node was given does.
        over.add(before);
        t._trace.earlier = _handInBefore(before);
      }
    }
    if (over.isEmpty) return;
    _drop(over);
    // Nor may it still land, but for another hand-in of the same vote: one being proved is not handed in yet.
    final open = [
      for (final t in _records)
        for (final r in [t, ?t._trace.earlier])
          if (r.state != QrHandedState.building) r,
    ];
    _lost.removeWhere((v) => over.any((t) => _isVote(v, t)) && !open.any((t) => _isVote(v, t)));
    _unsaved = true;
    // The wallet file first: opened again on one that names it, the wallet would hold its coin.
    unawaited(_saveKept().then((_) => _forget(over)));
  }

  // Save the wallet; a save that does not land is kept as [saveFault] and tried again. It is waited for
  // no longer than [saveWait]: one still out then may land late, and is made again at a later round when
  // it fails, or when something has changed since ([_toSave]). A wallet that is closed starts no save.
  Future<void> _saveKept() async {
    if (_disposed) return;
    _unsaved = false;
    // Any change from here on takes the mark away ([_unsaved]): this save may not have it.
    final mark = _lateSave = Object();
    const waiting = Object();
    final saving = saveState().then<Object?>((_) => null, onError: (Object e) => e);
    // The one just asked for, when it stands behind another ([saveState]).
    final behind = _saveNext;
    final end = await _within<Object?>(saving, saveWait, over: () => waiting);
    _savedAt = DateTime.now();
    if (!identical(end, waiting)) return _saveOver(end);
    _unsavedNow = true;
    // It waited its time behind one that does not answer: it is begun now.
    if (behind != null && identical(behind, _saveNext) && !_disposed) _saveWaiting();
    unawaited(saving.then((end) {
      if (!identical(_lateSave, mark)) return;
      if (end == null) _unsaved = false;
      _saveOver(end);
    }));
  }

  void _saveOver(Object? error) {
    if (error != null) _unsaved = true;
    final was = saveFault;
    saveFault = error == null ? null : (sessionSaveMetOther(error) ? kQrSaveMetOther : 'wallet_file');
    if (!_disposed && (error != null || was != null)) notifyListeners();
  }

  // A range of blocks was read on the way to the tip: the screen shows the new height, and the
  // wallet is saved when the last save is [progressSave] old.
  Future<void> _onRead() async {
    // The node on this machine serves the old blocks after all: nothing is asked any more.
    if (sync.publicAsk == 1 && _picked?.address.ownMachine == true) {
      sync.publicAsk = 0;
      _unsaved = true;
    }
    // The node on this machine, waited for, serves blocks again and is not behind the chain the
    // wallet had: the offer goes. One that is still behind stays the node waited for.
    if (_waitOwn && _picked?.address.ownMachine == true && (nodeTip ?? 0) >= sync.stoodAt) _waitOwn = false;
    _moveGoalHold();
    notifyListeners();
    if (DateTime.now().difference(_savedAt) >= progressSave) await _saveKept();
  }

  /// Send `amount` to `to` with levy `fee` on the network `book`: built from the wallet's own
  /// notes (qr_spend.dart), proved by `prove` (the prover's input file in, the proof out), and
  /// handed to the node the wallet follows. [beforeHandIn], when given, is called with the
  /// proved send just before it is handed in; if it throws, nothing is handed in, the notes are
  /// free again and its error comes back. [last] is asked once more, when the link is this hand-in's
  /// alone and nothing is waited for before the bytes leave: what it throws hands nothing in either, and
  /// the bytes kept on disk are deleted. The built send is the answer. Refused with a
  /// QrError: qr_send_not_at_tip, the builder's and the prover's own reasons,
  /// qr_send_no_node (the node takes no sends), qr_refused_held (a node refused it for good:
  /// it is held).
  ///
  /// A send two coins cannot pay is not built: the wallet starts merging coins for it
  /// ([coinGoal], kind 'coins') and refuses it with qr_spend_merging; asked again once the
  /// merging is done, it goes as one transaction. (The Privacy VPN pays this way: one
  /// transaction, whose payee note it keeps.) Only coins too small to be worth merging, or too
  /// few, still refuse it with qr_spend_many_notes or qr_spend_funds.
  ///
  /// No node reached at all is qr_send_no_node here too, not qr_send_unreached as everywhere else:
  /// in both nothing was handed in, and it is the reason the Privacy VPN's billing takes a spend
  /// back on (qr_privacy_vpn_billing.dart, whose bytes name the vortice key).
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
    void Function()? last,
  }) async {
    if (phase != QrWalletPhase.atTip || _picked == null) throw QrError('qr_send_not_at_tip');
    _quiet = 0;
    final ({QrBuiltSpend made, QrHandedTx record}) built;
    try {
      built = _buildSpend(to: to, amount: amount, fee: fee, book: book, memo: memo, random: random);
      built.record._trace.payment = true;
      _tellLeft(const {'send'}, payment: true);
      _noteOut(built.record);
      // The payment the coins were merged for goes now: that it can go is no news any more, and
      // neither is trouble an earlier merging for such a payment had. The user's own send or
      // lock is not touched: its news stays until they ask again ([_asked]).
      final own = _faultOf?.kind == 'coins';
      if (coinDone == 'coins' || own) {
        if (coinDone == 'coins') coinDone = null;
        if (own) _setFault(null);
        notifyListeners();
      }
    } on QrError catch (e) {
      // While a goal merges (its coins on their way, or kept for its next step), what is left
      // may not even cover the amount: that is the merging still going on, not a wallet short
      // of funds.
      if (_goal != null && e.reason == 'qr_spend_funds' && _goal!.waiting.isNotEmpty) throw QrError('qr_spend_merging');
      if (e.reason != 'qr_spend_many_notes') rethrow;
      if (_goal != null) throw QrError('qr_spend_merging');
      final first = qrMergeStep(_coinsNow(), amount + fee, fee, target: 2);
      if (first == null || first.pairs.isEmpty) rethrow;
      final goal = QrCoinGoal(kind: 'coins', need: amount + fee, fee: fee, steps: first.steps);
      await _asNoNode(_startGoal(goal, book, prove));
      _goalAnswer(goal);
      throw QrError('qr_spend_merging');
    }
    // Kept when no node was there, it would go later though its owner was told that nothing left the wallet,
    // and paid again: it is let go then, as when the wallet file can not be written.
    return _asNoNode(_sendOne(built, prove: prove, answerTimeout: answerTimeout, before: beforeHandIn, last: last, keepUnreached: false), file: outbox != null);
  }

  static Future<T> _asNoNode<T>(Future<T> f, {bool file = false}) async {
    try {
      return await f;
    } on QrError catch (e) {
      if (e.reason == 'qr_send_unreached' || (file && e.reason == 'qr_wallet_file')) throw QrError('qr_send_no_node');
      rethrow;
    }
  }

  /// A send from the Send form: as [send] when two coins pay it. Else it goes in up to
  /// [qrPayMaxTxs] transactions in the same block (qr_coin_plan.dart qrSplitPay), each paying the
  /// payee a note; all are built and proved before the first is handed in. When even that cannot
  /// pay it, the wallet merges coins first ([coinGoal], kind 'send') and sends it by itself once
  /// they are merged: the answer then has no transaction and says it is merging. Refused as [send]
  /// is, with qr_send_unreached when no node could be dialled at all, qr_spend_funds when the
  /// coins do not cover it, qr_coins_busy while the wallet
  /// already merges for another goal or for a send it will make by itself (a second send then
  /// could pay the same payee twice), and `qr_pay_partial:<units sent>:<reason>` when the node took
  /// some of the transactions and not the rest.
  Future<QrPayResult> pay({
    required QrPayCode to,
    required BigInt amount,
    required BigInt fee,
    required Uint8List book,
    required Future<Uint8List> Function(Map<String, Object?> inputs) prove,
    Uint8List? memo,
    Duration answerTimeout = const Duration(seconds: 60),
  }) async {
    if (phase != QrWalletPhase.atTip || _picked == null) throw QrError('qr_send_not_at_tip');
    if (amount <= BigInt.zero) throw QrError('qr_spend_amount');
    if (fee <= BigInt.zero) throw QrError('qr_spend_fee');
    // The wallet is about to send by itself, or is doing so now: no second send beside it until
    // that one has gone or the user stops the merging.
    if (_goal?.kind == 'send' || (_ending?.startsWith('send:') ?? false)) throw QrError('qr_coins_busy');
    _quiet = 0;
    final coins = _coinsNow();
    final parts = qrSplitPay(coins, amount, fee);
    if (parts == null) {
      if (coins.fold(BigInt.zero, (s, c) => s + c.value) < amount + fee) throw QrError('qr_spend_funds');
      if (_goal != null) throw QrError('qr_coins_busy');
      final need = amount + fee * BigInt.from(qrPayMaxTxs);
      // Spendable covers the amount and one levy, but not the levies of the transactions it
      // takes: that is what to say, not that the coins are too small.
      if (qrMergeReach(coins, fee, target: 2 * qrPayMaxTxs) < need) throw QrError('qr_spend_levies');
      final first = qrMergeStep(coins, need, fee, target: 2 * qrPayMaxTxs);
      if (first == null || first.pairs.isEmpty) throw QrError('qr_spend_many_notes');
      final goal = QrCoinGoal(
          kind: 'send', need: need, fee: fee, steps: first.steps, amount: amount, to: qrEncodePayCode(to), memo: memo);
      await _startGoal(goal, book, prove, asked: true);
      _goalAnswer(goal);
      return const QrPayResult([], merging: true);
    }
    final built = _buildParts(parts, to: to, fee: fee, book: book, memo: memo);
    _asked();
    for (final b in built) {
      _noteOut(b.record);
    }
    return QrPayResult(await _sendBuilt(built, prove: prove, answerTimeout: answerTimeout));
  }

  // A send (from the Send form, [pay]) or a lock the user asked for was taken, for building or
  // for merging first: what the last goal ended in is no longer the news ([coinFault] would go
  // on telling the user to send again what they just sent). Only the user's own asking clears
  // it, and only what stood when they asked: not a payment the wallet makes by itself ([send],
  // the Privacy VPN's top-up), and not a goal that waited behind the one that ended.
  // `fault`, `done`: which of the two is answered by it.
  void _asked({bool fault = true, bool done = true}) {
    final f = fault && _fault != null, d = done && coinDone != null, l = _tellEnded(const {'send', 'lock'}), u = _tellLeft(const {'send', 'lock'});
    if (!f && !d && !l && !u) return;
    if (f) _setFault(null);
    if (d) {
      coinDone = null;
      _doneTxs.clear();
    }
    notifyListeners();
  }

  // The transactions of one send, built: their coins are held from here. No wait in it, so what
  // chose the coins and this build see the same wallet.
  List<({QrBuiltSpend made, QrHandedTx record})> _buildParts(List<QrPayPart> parts,
      {required QrPayCode to, required BigInt fee, required Uint8List book, Uint8List? memo}) {
    final built = <({QrBuiltSpend made, QrHandedTx record})>[];
    try {
      for (var i = 0; i < parts.length; i++) {
        built.add(_buildSpend(to: to, amount: parts[i].amount, fee: fee, book: book, memo: i == 0 ? memo : null, positions: parts[i].positions));
      }
    } catch (_) {
      _drop([for (final b in built) b.record]);
      rethrow;
    }
    if (built.length > 1) {
      final group = qrHexOf(built.first.record.digest);
      final whole = parts.fold(BigInt.zero, (s, p) => s + p.amount);
      for (final b in built) {
        b.record._trace
          ..group = group
          ..whole = whole;
      }
    }
    return built;
  }

  // Prove and hand in the built transactions of one send: all proved before the first is handed
  // in, so a proof that fails sends nothing. A hand-in the node refuses for good stops there: that
  // part is held ([qrHandInRefused]), and the rest, which no node was given, are let go. The parts that went, or may have,
  // keep what of the send did not ([_TxTrace.unsent]). With an [outbox] nothing else ends it so:
  // a part with no answer, or that no node takes now, and the parts after it are kept, and go by themselves
  // in their order ([_handInAgain]). The send is then qr_kept ([qrHandInKept]).
  Future<List<QrBuiltSpend>> _sendBuilt(List<({QrBuiltSpend made, QrHandedTx record})> built,
      {required Future<Uint8List> Function(Map<String, Object?> inputs) prove, required Duration answerTimeout}) async {
    if (built.length == 1) return [await _sendOne(built.single, prove: prove, answerTimeout: answerTimeout, paced: true)];
    final items = <Map<String, Object?>>[];
    try {
      await _noteMaking([for (final b in built) b.record]);
      for (final b in built) {
        items.add(b.made.wireItem(await prove(b.made.circuit)));
      }
      await _keepOut([for (final b in built) b.record], items);
    } catch (_) {
      await _letGo([for (final b in built) b.record]);
      rethrow;
    }
    final sent = <QrBuiltSpend>[];
    for (var i = 0; i < built.length; i++) {
      final b = built[i];
      try {
        final said = await _handInPaced(items[i], answerTimeout, last: () => _marked(b.record));
        if (!said.ok) throw QrError('qr_send_refused:${said.reason}');
        _taken(b.record);
        sent.add(b.made);
      } catch (e) {
        final may = qrMayHaveLanded(e), kept = _keptAs(b.record, e);
        if (kept?.refused == null && (kept != null || (outbox != null && may))) {
          _keep(b.record, kept?.said);
          for (final b in built.skip(i + 1)) {
            _keep(b.record, null);
          }
          throw QrError(qrHandInKept);
        }
        final end = kept != null ? QrError(qrHandInRefused) : _endOf(b.record, e);
        final gave = qrMayHaveLanded(end);
        // How many of them went, or may have.
        final went = gave ? i + 1 : i;
        final cut = <_NotSent>[
          for (final b in built.skip(went)) (amount: b.made.amount, why: null, told: true),
        ];
        for (final b in built.take(went)) {
          b.record._trace.cut = cut;
        }
        if (kept != null) {
          _keep(b.record, null, refused: kept.refused);
        } else if (gave) {
          _drop([b.record], why: end);
        }
        await _letGo([for (final b in built.skip(went)) b.record]);
        if (_toSave) await _saveKept();
        if (sent.isNotEmpty) throw QrError('qr_pay_partial:${sent.fold(BigInt.zero, (s, m) => s + m.amount)}:${_handInReason(end)}');
        if (identical(end, e)) rethrow;
        throw end;
      }
    }
    return sent;
  }

  // Build one spend from the wallet's coins (or the coins at `positions`) and hold them: out of
  // Spendable from here (C-1223 P8), its change the pending-change line from the same moment. A
  // merge ('merge') pays the wallet itself: nothing leaves it, and all it spends comes back.
  ({QrBuiltSpend made, QrHandedTx record}) _buildSpend({
    required QrPayCode to,
    required BigInt amount,
    required BigInt fee,
    required Uint8List book,
    Uint8List? memo,
    QrSpendRandom? random,
    List<int>? positions,
    String kind = 'send',
    bool own = false,
  }) {
    final ledger = sync.ledger;
    final made = qrBuildSpend(
        ledger: ledger, to: to, amount: amount, fee: fee, book: book, positions: positions, exclude: _keptNow, memo: memo, random: random);
    final merge = kind == 'merge';
    // The send on its way, from the build: its second output is the change, sealed to this
    // wallet; a merge's first output is the merged coin, its own too.
    final record = QrHandedTx(
      kind: kind,
      amount: merge ? BigInt.zero : made.amount,
      fee: made.fee,
      change: merge ? made.amount + made.change : made.change,
      mint: BigInt.zero,
      notes: merge ? [made.cms[0]] : [made.cms[1]],
      digest: qrItemDigest(made.wireItem(Uint8List(0)), book),
      spent: [for (final n in made.spent) n.position],
      lock: null,
      at: ledger.height,
      state: QrHandedState.building,
      handedAt: ledger.height,
      hold: ledger.spendHold(),
    ).._trace.own = own;
    // Held from here, so a second send asked for while this one is proved takes other notes,
    // and out of Spendable from here: the screen is told at once (C-1223 P8).
    _add(record);
    return (made: made, record: record);
  }

  // Why a hand-in did not go, as a reason ([qrHandInWhy] words it).
  static String _handInReason(Object e) {
    if (e is QrError) return e.reason;
    if (e is TimeoutException) return 'qr_send_timeout';
    return qrMayHaveLanded(e) ? 'qr_wallet_closed' : 'qr_send_failed';
  }

  // Prove a transaction the wallet built and hand it in: the one way for all of them but the parts of one
  // send ([_sendBuilt]). `before` comes after the proof and before the wallet file has the record;
  // `last` as in [_handIn]; `paced` as [_handInPaced]; `refused` heads the node's reason; `keepUnreached` as
  // `unreached` of [_keptAs]. One that is kept to be handed in again is qr_kept ([qrHandInKept]), and one a
  // node refused for good, which is held, qr_refused_held ([qrHandInRefused]).
  Future<void> _proveAndHandIn(
    QrHandedTx record, {
    required Future<Uint8List> Function() prove,
    required Map<String, Object?> Function(Uint8List proof) item,
    required String refused,
    required Duration answerTimeout,
    Future<void> Function()? before,
    void Function()? last,
    bool paced = false,
    bool keepUnreached = true,
  }) async {
    void go() {
      if (last != null) last();
      _marked(record);
    }

    // Asked before the wallet file says that a node may have it, and again as it goes: one that is not to go
    // is never said to have gone.
    Future<void> noted() async {
      if (last != null) last();
      await _noteGiven(record);
    }

    var out = false;
    try {
      // Built and held; its save is not begun in the same turn of the screen's thread.
      if (sync.breath case final breath?) await breath();
      await _noteMaking([record]);
      final proof = await prove();
      if (before != null) await before();
      final wire = item(proof);
      await _keepOut([record], [wire]);
      out = true;
      final said = paced ? await _handInPaced(wire, answerTimeout, last: go) : await _handIn(wire, answerTimeout, last: go, ready: record._trace.payment ? noted : null);
      if (!said.ok) throw QrError('$refused:${said.reason}');
      _taken(record);
    } catch (e) {
      final may = qrMayHaveLanded(e), kept = out && !may ? _keptAs(record, e, unreached: keepUnreached) : null;
      if (kept != null) {
        _keep(record, kept.said, refused: kept.refused);
        if (kept.refused != null) {
          await _saveKept();
          throw QrError(qrHandInRefused);
        }
        // A vote no node was given, with another choice pressed since: it is over ([_endUngiven]).
        throw QrError(_indexOf(record) < 0 ? 'qr_send_unreached' : qrHandInKept);
      }
      final end = _endOf(record, e);
      await _letGo([record], why: out ? end : null);
      if (identical(end, e)) rethrow;
      throw end;
    }
  }

  // One spend. `before`: the caller's last word before the node sees it (the Privacy VPN keeps the
  // payment first).
  Future<QrBuiltSpend> _sendOne(({QrBuiltSpend made, QrHandedTx record}) b,
      {required Future<Uint8List> Function(Map<String, Object?> inputs) prove,
      required Duration answerTimeout,
      Future<void> Function(QrBuiltSpend made)? before,
      void Function()? last,
      bool paced = false,
      bool keepUnreached = true}) async {
    await _proveAndHandIn(b.record,
        prove: () => prove(b.made.circuit),
        item: b.made.wireItem,
        refused: 'qr_send_refused',
        answerTimeout: answerTimeout,
        before: before == null ? null : () => before(b.made),
        last: last,
        paced: paced,
        keepUnreached: keepUnreached);
    return b.made;
  }

  /// How many times a hand-in the node asks to wait for is tried again: the node lets one in
  /// every 10 s once a link's burst is used (sentinel/src/wallet_service.js WALLET_SUBMIT).
  static const int submitTries = 6;

  // A hand-in of one of several the wallet sends in a row: when the node says to wait
  // (wallet_submit_rate), it waits [submitWait] and tries again, [submitTries] times at most.
  Future<QrSubmitAnswer> _handInPaced(Map<String, Object?> item, Duration answerTimeout, {void Function()? last}) async {
    var said = await _handIn(item, answerTimeout, last: last);
    for (var i = 0; i < submitTries && !said.ok && said.reason == 'wallet_submit_rate' && !_disposed; i++) {
      await _pause(submitWait);
      if (_disposed) break;
      said = await _handIn(item, answerTimeout, last: last);
    }
    return said;
  }

  // ---- Coin control (qr_coin_plan.dart; Owner rulings of 21 Dec 2026) ----

  QrCoinGoal? _goal;
  Uint8List? _goalBook;
  Future<Uint8List> Function(Map<String, Object?> inputs)? _goalProve;
  bool _coinBusy = false;

  /// Rounds at the tip since the user last asked the wallet for a transaction.
  int _quiet = 0;

  /// What the wallet is merging coins for, or null.
  QrCoinGoal? get coinGoal => _goal;

  /// Why the last merging the wallet did for a goal was given up, or why the send or lock it
  /// made by itself at the goal's end did not go as asked; null otherwise. It stands until the
  /// user asks for a send or a lock again ([_asked]): a later goal that ends well does not take
  /// it away, and [coinDone] then stands beside it.
  ///
  /// Where it speaks of a transaction with no answer it goes by what the chain says of that one now: it
  /// may still land, it went, or it did not and can not any more.
  String? get coinFault {
    final raw = _fault;
    if (raw == null || _faultTxs.isEmpty) return raw;
    final txs = [
      for (final t in _records)
        if (_faultTxs.contains(qrHexOf(t.digest))) t,
    ];
    if (txs.isEmpty) return raw;
    // Closed in the middle: its transactions say themselves what became of them ([qrHoldLine]), once
    // none of them is open.
    if (raw.startsWith('qr_goal_closed:')) return txs.any((t) => _fateOf(t) == _Fate.held) ? raw : null;
    final open = txs.where((t) => t.state == QrHandedState.unanswered).firstOrNull;
    final fate = open == null ? null : _fateOf(open);
    final parts = raw.split(':');
    if (raw.startsWith('qr_goal_unknown:') && open != null) {
      if (fate == _Fate.held) return raw;
      if (fate != _Fate.landed) return 'qr_goal_lapsed:${parts[1]}';
      return open._trace.unsent == null ? null : 'qr_goal_partial:${open.amount}:$_stoppedWhy';
    }
    if (raw.startsWith('qr_merge_failed:') && open != null) {
      if (fate == _Fate.held) return raw;
      return 'qr_merge_failed:${fate == _Fate.landed ? _mergeLandedWhy : _lapsedWhy}';
    }
    if (raw.startsWith('qr_goal_partial:')) {
      var sent = BigInt.parse(parts[1]);
      var why = parts.sublist(2).join(':');
      for (final t in txs) {
        if (!identical(t, open) && _notGone(t)) sent -= t.amount;
      }
      if (open != null && fate == _Fate.landed) {
        sent += open.amount;
        why = _stoppedWhy;
      } else if (open != null && fate != _Fate.held) {
        why = _lapsedWhy;
      }
      final whole = txs.first._trace.whole;
      if (whole != null && sent >= whole) return null;
      return sent <= BigInt.zero && fate != _Fate.held ? 'qr_goal_lapsed:send' : 'qr_goal_partial:$sent:$why';
    }
    return raw;
  }

  // The fault as it was when the goal ended.
  String? _fault;

  // The goal it speaks of; null for one of before the wallet was opened.
  QrCoinGoal? _faultOf;

  // The digests (hex) of the transactions it speaks of that went or may have.
  Set<String> _faultTxs = const {};

  void _setFault(String? reason, {QrCoinGoal? of, Set<String> txs = const {}}) {
    _fault = reason;
    _faultOf = of;
    _faultTxs = {
      for (final t in _records)
        if (txs.contains(qrHexOf(t.digest))) qrHexOf(t.digest),
    };
  }

  // In a fault, in place of the reason a transaction got no answer: no block took it in time; a send
  // stopped at that part, which a block has since taken; a merge a block has since taken.
  static const String _lapsedWhy = 'qr_lapsed';
  static const String _stoppedWhy = 'qr_part_stopped';
  static const String _mergeLandedWhy = 'qr_merge_landed';

  /// Whether [coinFault] is of a merging for a payment (a 'coins' goal, the Privacy VPN's top-up), and
  /// not of a send or lock of the user's own: it is no news while a new merging for a payment runs.
  bool get coinFaultOfPayment => coinFault != null && _faultOf?.kind == 'coins';

  // The last goal that ended with a fault, and that fault: the answer to the form that asked for
  // that goal ([_goalAnswer]), whatever [coinFault] shows.
  ({QrCoinGoal goal, String reason})? _endedAs;

  // `goal` went wrong with `reason`. The merging for a payment the user did not ask for at a form
  // ('coins': the Privacy VPN's top-up) does not put its own trouble in place of the news of the
  // user's own send or lock.
  // `txs`: its transactions (digests, hex).
  void _noteFault(String reason, QrCoinGoal? goal, {Set<String> txs = const {}}) {
    if (goal != null) _endedAs = (goal: goal, reason: reason);
    if (goal?.kind == 'coins' && coinFault != null && _faultOf?.kind != 'coins') return;
    _setFault(reason, of: goal, txs: txs);
  }

  // `goal` ended well: trouble of its own on the way there is over; an older goal's stays said.
  void _clearFaultOf(QrCoinGoal goal) {
    if (identical(_faultOf, goal)) _setFault(null);
  }

  /// What the last goal ended in when it ended well: 'send:<units>' or 'lock:<locks>' once the
  /// wallet handed its own send or lock in, 'coins' once two coins can pay. Null otherwise, and
  /// again from the next send or lock the user asks for, once the chain shows that send or lock
  /// in a block, or ('coins') once the payment has been asked for again.
  String? coinDone;

  // The digests (hex) of the transactions [coinDone] speaks of.
  final Set<String> _doneTxs = {};

  // The send or lock the wallet made by itself is in a block, or was let go: the line that says
  // the node has it has said its piece.
  void _dropDone() {
    if (coinDone == null || _doneTxs.isEmpty) return;
    if (handedTxs.any((t) => _doneTxs.contains(qrHexOf(t.digest)))) return;
    _doneTxs.clear();
    coinDone = null;
    notifyListeners();
  }

  // A merge that got no answer is in a block: it has its answer.
  void _dropLandedMerges() {
    final g = _goal;
    if (g == null || g.unanswered.isEmpty) return;
    final before = g.unanswered.length;
    g.unanswered.removeWhere((cm) => sync.ledger.notesOf(cm).isNotEmpty);
    if (g.unanswered.length == before) return;
    _unsaved = true;
    notifyListeners();
  }

  /// Whether the goal's step has a merge that was handed in with no answer and that no block read
  /// holds: the step may not be on its way.
  bool get coinStepUnanswered => _goal?.unanswered.any((cm) => sync.ledger.notesOf(cm).isEmpty) ?? false;

  /// How such a merge stands that may still land, at the tip and away from it: a node refused it
  /// ('refused'), the wallet hands it in again by itself, its bytes being on disk ([outbox]; 'resent'), or the
  /// node did not answer ('silent', also of one the wallet has no record of). Null when none may still land.
  String? get coinStepOpen {
    final open = _goal?.unanswered.where((cm) => sync.ledger.notesOf(cm).isEmpty).toSet() ?? const <String>{};
    if (open.isEmpty) return null;
    bool of(QrHandedTx t) => t.notes.any((cm) => open.contains(qrHexOf(cm)));
    final held = _with(_Fate.held).where(of);
    if (held.any((t) => t._trace.refused != null)) return 'refused';
    if (held.any((t) => t._trace.bytes != null)) return 'resent';
    if (held.isNotEmpty) return 'silent';
    // With no record of it, by the goal's own: until the wait for the step is over, or no block can take it.
    final g = _goal!, hold = g.hold;
    final over = g.readyAt != null || (hold != null && sync.ledger.height > sync.ledger.lastMinable(hold).block);
    return over || _records.any(of) ? null : 'silent';
  }

  // Once the wait for the goal's last step is over: how many of its merges are in no block. They are not
  // on their way any more, and are made again.
  int get _mergesLost {
    final g = _goal;
    return g == null || g.readyAt == null ? 0 : g.waiting.where((cm) => sync.ledger.notesOf(cm).isEmpty).length;
  }

  /// Whether the wait for the goal's last step is over with none of its merges in a block.
  bool get coinStepLapsed => _mergesLost > 0 && _mergesLost == _goal!.waiting.length;

  /// Whether that wait is over with some of its merges in a block and some in none.
  bool get coinStepPartLost => _mergesLost > 0 && _mergesLost < _goal!.waiting.length;

  /// The send ('send:<units>') or lock ('lock:<locks>') the wallet is making by itself right now,
  /// at a goal's end: built, being proved and handed in. Null otherwise. While it is set a second
  /// send (or lock) is refused as while the goal merged; it is in the wallet file, so a wallet
  /// closed in the middle says so when opened again and does not make it a second time.
  String? get coinEnding => _ending;
  String? _ending;

  /// True while the merges of a goal's step are being proved and handed in: the step is not on
  /// its way yet.
  bool get coinProving => _proving;
  bool _proving = false;

  /// The coins a transaction can use now, as the plan sees them: unspent SHE notes of some value
  /// that the newest anchor holds, that nothing on its way holds and that no goal keeps.
  List<QrCoin> _coinsNow() {
    final ledger = sync.ledger;
    final frontier = ledger.spendAnchor;
    if (frontier == null) return const [];
    final held = _keptNow;
    return [
      for (final n in ledger.notes)
        if (n.spentAt == null && n.position < frontier.size && n.value > BigInt.zero && !held.contains(n.position) && qrSameBytes(n.asset, qrSheAsset))
          (position: n.position, value: n.value),
    ];
  }

  // The first step of a goal, under the same guard as a round's coin work: a round that comes
  // while it is proved takes no second step at once (it would see the coins this one holds as
  // gone, and give the goal up). Nothing a goal step calls comes back here: the send or lock at
  // a goal's end is built by the step itself and starts no goal, so this wait is never for the
  // guard its own caller holds.
  // `asked`: the user asked for it (the Send form, Vortex): what the last goal ended in is cleared
  // once this one is not refused as busy ([_asked]), and only what stood when they asked: an
  // ending that came while this waited for the guard is news the user has not seen.
  //
  // The goal's start height and the transactions known not to be its doing are taken together,
  // after that wait and with no wait between them: a send that lands in the wait is in one or
  // the other, never in neither. Neither is taken from a ledger that is taken back for another
  // branch: the goal waits for that to be over, and is refused when the wallet is not at the tip
  // after its wait.
  Future<void> _startGoal(QrCoinGoal goal, Uint8List book, Future<Uint8List> Function(Map<String, Object?> inputs) prove, {bool asked = false}) async {
    final fault = _fault, done = coinDone;
    while ((_coinBusy || sync.woundBack) && !_disposed) {
      await _pause(const Duration(milliseconds: 20));
    }
    if (_goal != null) throw QrError('qr_coins_busy');
    if (_disposed || phase != QrWalletPhase.atTip) throw QrError(goal.kind == 'lock' ? 'qr_lock_not_at_tip' : 'qr_send_not_at_tip');
    if (asked) _asked(fault: _fault == fault, done: coinDone == done);
    _coinBusy = true;
    _goal = goal;
    _goalBook = book;
    _goalProve = prove;
    // The sends and locks already with a node, or being proved, are the user's own and not this
    // goal's: when they land above the goal's height they are not taken for its amount. Nor are
    // those already in a block, when a change of branch mines them again above it: the chain
    // itself names them (whatever took coin out of the wallet before the goal began is not the
    // goal's), as far back as the wallet can change branch.
    final from = goal.from = sync.ledger.height;
    goal.others.addAll({
      for (final t in _records)
        if (t.kind == 'send' || t.kind == 'lock') qrHexOf(t.digest),
      ..._outAbove(from - sync.reorgMaxDepth - 1).keys.where((name) => name.isNotEmpty),
    });
    _shortAt = null;
    try {
      await _goalStep(first: true);
      // Trouble an earlier merging for such a payment had is no news once a new one runs.
      if (goal.kind == 'coins' && identical(_goal, goal) && coinFaultOfPayment) {
        _clearFaultOf(_faultOf!);
        notifyListeners();
      }
    } catch (_) {
      // Nothing of the first step was taken: there is no goal. A merge that got no answer may have
      // been taken: its coin is waited for, and the goal stands ([_goalStep]).
      if (identical(_goal, goal) && goal.waiting.isEmpty) {
        _goal = null;
        notifyListeners();
        await _saveKept();
      }
      rethrow;
    } finally {
      _coinBusy = false;
    }
  }

  // After the first step of `goal`: a goal the step gave up at once is answered with its own
  // fault, not with "merging" (the wallet as it was after the wait for the guard may not be the
  // one the goal was planned on), and never with an older goal's ([coinFault]).
  void _goalAnswer(QrCoinGoal goal) {
    final ended = _endedAs;
    if (ended != null && identical(ended.goal, goal) && !identical(_goal, goal)) throw QrError(ended.reason);
  }

  // The goal is given up, for `reason` ([coinFault]).
  Future<void> _endGoal(String reason, {Set<String> txs = const {}}) async {
    _noteFault(reason, _goal, txs: txs);
    _goal = null;
    notifyListeners();
    await _saveKept();
  }

  /// Give up merging for the goal. Merges the node has taken go on; a merge of the step in
  /// progress that is not handed in yet is let go. Every coin stays the wallet's.
  Future<void> cancelCoinGoal() async {
    final g = _goal;
    if (g == null) return;
    _goal = null;
    // Its merges no node has seen are not handed in by themselves any more.
    await _letGo([
      for (final t in _records)
        if (t.kind == 'merge' && t.state != QrHandedState.building && t._trace.bytes != null && t._trace.sent == false && t.notes.any((cm) => g.waiting.contains(qrHexOf(cm)))) t,
    ]);
    notifyListeners();
    // Always written: a save of the goal that is still on its way to the file (its first) does
    // not count as the file having it.
    await _saveKept();
  }

  String _goalSaved = '[null,null]';
  String get _goalMark => jsonEncode([_goal?.toJson(), _ending]);
  Future<void> _saveGoal() async {
    if (_goalMark == _goalSaved) return;
    await saveState();
  }

  // What left the wallet, in units, in the blocks above `from`, levies apart, transaction by
  // transaction (the ledger's landings): the coins it spent less the coins it made for the
  // wallet and its levy (a merge pays the wallet itself, so nothing leaves; a send or a lock
  // takes its amount out). A coin that only came in is no part of it, in the same block or not.
  // The transactions the wallet knows are not the goal's doing ([QrCoinGoal.others]) are left out.
  BigInt _outSince(QrCoinGoal g, int from) {
    final known = g.others.toSet();
    return _outAbove(from).entries.fold(BigInt.zero, (s, e) => known.contains(e.key) ? s : s + e.value);
  }

  // What each transaction in the blocks above `from` took out of the wallet, by its digest (hex);
  // those that took nothing out are left out, and the ones with no digest are counted together
  // under an empty name.
  Map<String, BigInt> _outAbove(int from) {
    final ledger = sync.ledger;
    final value = <int, BigInt>{
      for (final n in ledger.notes)
        if (qrSameBytes(n.asset, qrSheAsset)) n.position: n.value,
    };
    final out = <String, BigInt>{};
    for (final l in ledger.landings) {
      if (l.height <= from || l.spent.isEmpty) continue;
      var left = -(l.fee ?? BigInt.zero);
      for (final p in l.spent) {
        left += value[p] ?? BigInt.zero;
      }
      for (final p in l.made) {
        left -= value[p] ?? BigInt.zero;
      }
      if (left <= BigInt.zero) continue;
      final name = l.digest == null ? '' : qrHexOf(l.digest!);
      out[name] = (out[name] ?? BigInt.zero) + left;
    }
    return out;
  }

  // A send or lock of the user's own taken while a goal merges: what it takes out of the coins
  // is not the goal's doing ([_outSince]).
  void _noteOut(QrHandedTx record) {
    final g = _goal;
    if (g == null || g.from == null) return;
    g.others.add(qrHexOf(record.digest));
    _unsaved = true;
  }

  // A transaction let go (not proved, or refused): it is no longer one the wallet made.
  void _unnoteOut(QrHandedTx record) {
    if (_goal?.others.remove(qrHexOf(record.digest)) ?? false) _unsaved = true;
  }

  // Coins of the wallet's own that are on their way to being spendable: the change of a
  // transaction with a node, or a coin in a block that no anchor holds yet.
  int? _shortAt;
  bool get _coinsComing {
    final ledger = sync.ledger;
    if (handedTxs.any((t) => t.change > BigInt.zero)) return true;
    final size = ledger.spendAnchor?.size ?? 0;
    return ledger.notes.any((n) => n.spentAt == null && n.position >= size && n.value > BigInt.zero && qrSameBytes(n.asset, qrSheAsset));
  }

  // What went wrong with the send or lock a goal made by itself, as a fault of its own
  // ([qrCoinFaultLine]): never the catch-all of a merge that stopped, which would ask the user
  // to do again what may have gone already.
  //   qr_goal_partial:<units sent>:<reason>  the node took some transactions of the send
  //   qr_goal_unknown:<kind>                 handed in, no answer: it may still land
  //   qr_goal_lapsed:<kind>                  the same, once no block can hold it any more
  //   qr_goal_failed:<kind>:<reason>         not handed in at all (built or proved): nothing went
  String _goalEndFault(String kind, Object e) {
    // Some of it went: said first, whatever ended the rest (its own reason may be no answer).
    if (e is QrError && e.reason.startsWith('qr_pay_partial:')) return 'qr_goal_partial:${e.reason.substring('qr_pay_partial:'.length)}';
    // No answer to the hand-in: the node may hold the transaction.
    if (qrMayHaveLanded(e)) return 'qr_goal_unknown:$kind';
    if (e is! QrError) return 'qr_goal_failed:$kind:unknown';
    final r = e.reason;
    if (r == 'qr_lock_terms_moved') return r;
    return 'qr_goal_failed:$kind:$r';
  }

  // The goal's own send or lock, built and holding its coins, the goal already saved as done:
  // proved and handed in here. A failure is the goal's end fault; it is never thrown on.
  Future<void> _goalEnd(QrCoinGoal g, String done, List<QrHandedTx> records, Future<void> Function() go) async {
    final txs = {for (final r in records) qrHexOf(r.digest)};
    try {
      await go();
      _clearFaultOf(g);
      coinDone = done;
      _doneTxs
        ..clear()
        ..addAll(txs);
    } catch (e) {
      // Kept, to be handed in again by itself or only held: the hold line says where it stands ([qrHoldLine]).
      if (e is QrError && (e.reason == qrHandInKept || e.reason == qrHandInRefused)) {
        _clearFaultOf(g);
      } else {
        _noteFault(_goalEndFault(g.kind, e), g, txs: txs);
      }
    }
    // It has gone, or it has not and the line says which: no longer on its way out of the wallet.
    _ending = null;
    for (final r in records) {
      r._trace.ending = false;
    }
    notifyListeners();
    await _saveKept();
  }

  // The goal's own send or lock is built (its coins held): the goal is done, and saved as done
  // with what is being sent ([coinEnding]) before the first proof, so a wallet closed from here
  // on never makes it a second time. False when the wallet file did not take that: nothing is
  // proved then, what was built is let go, the goal stays and its next round tries again.
  // The save has the `records` too: from here on they are ones that may have gone ([_keepOut]).
  Future<bool> _goalToEnd(QrCoinGoal g, String ending, List<QrHandedTx> records) async {
    for (final r in records) {
      r._trace
        ..out = true
        ..ending = true;
    }
    final waiting = g.waiting, readyAt = g.readyAt;
    _goal = null;
    _ending = ending;
    g.waiting = [];
    g.readyAt = null;
    try {
      await _saveGoal();
    } catch (e) {
      _drop(records);
      _ending = null;
      if (_goal == null) {
        g.waiting = waiting;
        g.readyAt = readyAt;
        _goal = g;
      }
      _unsaved = true;
      saveFault = sessionSaveMetOther(e) ? kQrSaveMetOther : 'wallet_file';
      notifyListeners();
      return false;
    }
    notifyListeners();
    return true;
  }

  // One step of the goal: wait while the last step's merged coins are not spendable; else finish
  // it when the coins now can; else hand in the next step's merges, all for the next block.
  //
  // Between the look at the coins and the build that holds them there is no wait: a send, a lock
  // or a vote of the user's own cannot take a coin in between, and the terms of a lock are the
  // ones just checked.
  Future<void> _goalStep({bool first = false}) async {
    final g = _goal;
    if (g == null) return;
    final book = _goalBook ?? voteBook, prove = _goalProve ?? voteProve;
    if (book == null || prove == null) return;
    final ledger = sync.ledger;
    // The chain shows, since the goal was asked for, as much leaving the wallet as the goal was
    // to send or lock, beside what the user sent or locked meanwhile: it has been done (this wallet file is an older copy put
    // back, or another device of this seed did it). It goes no further by itself.
    final from = g.from;
    if (from != null && _outSince(g, from) >= (g.kind == 'send' ? g.amount! : g.need - g.fee)) {
      await _endGoal('qr_coins_moved');
      return;
    }
    // A lock whose terms have moved can never be handed in on the terms asked for (the epoch a
    // lock unlocks at never comes down): no more merges are paid for it.
    if (g.kind == 'lock' && g.unlock != null && ledger.locks.nextLockUnlock != g.unlock) {
      await _endGoal('qr_lock_terms_moved');
      return;
    }
    if (g.waiting.isNotEmpty) {
      final frontier = ledger.spendAnchor;
      final size = frontier?.size ?? 0;
      final mine = {for (final n in ledger.notes) qrHexOf(n.cm): n};
      // A merged coin something else spent (a wallet put back from a copy made before the goal's
      // own later steps or its end went): what the goal was for may have gone already, so it
      // goes no further by itself. Every saved copy of a goal names the coins of the step it was
      // saved in (they are written before the step's first proof), so a copy of any age is caught.
      if (g.waiting.any((cm) => mine[cm]?.spentAt != null)) {
        await _endGoal('qr_coins_moved');
        return;
      }
      final ready = g.waiting.every((cm) => mine[cm] != null && mine[cm]!.position < size);
      if (!ready && ledger.height <= (g.heldUntil ?? 0)) return;
      // Held by an anchor, or never taken into a block and given up: either way the next step
      // waits a drawn 1 to qrVoteSpreadBlocks blocks more, so it goes neither in the very block
      // the merged coins can first be spent in nor at a fixed distance from a merge that failed.
      final drawn = g.readyAt == null;
      final at = g.readyAt ??= ledger.height + 2 + _pick(qrVoteSpreadBlocks);
      if (ledger.height + 1 < at) {
        if (drawn) {
          notifyListeners();
          await _saveKept();
        }
        return;
      }
      // The merged coins stay the goal's ([QrCoinGoal.waiting]) until its end or its next step
      // is built from them: nothing else takes one in between.
    }
    // The goal's own look at the coins, its own included.
    final coins = _asGoal(_coinsNow);
    switch (g.kind) {
      case 'lock':
        if (qrChooseCoins(coins, g.need) != null) {
          final unlock = g.unlock ?? ledger.locks.nextLockUnlock;
          final ({QrBuiltLock made, QrHandedTx record}) b;
          try {
            b = _asGoal(() => _buildLock(locks: g.locks!, unit: g.unit!, fee: g.fee, book: book));
          } catch (e) {
            await _endGoal('qr_goal_failed:lock:${e is QrError ? e.reason : 'unknown'}');
            return;
          }
          if (!await _goalToEnd(g, 'lock:${g.locks}', [b.record])) return;
          await _goalEnd(g, 'lock:${g.locks}', [b.record], () => _sendLock(b, prove: prove, unlock: unlock, answerTimeout: const Duration(seconds: 60)));
          return;
        }
      case 'send':
        final parts = qrSplitPay(coins, g.amount!, g.fee);
        if (parts != null) {
          final List<({QrBuiltSpend made, QrHandedTx record})> built;
          try {
            built = _asGoal(() => _buildParts(parts, to: qrDecodePayCode(g.to!), fee: g.fee, book: book, memo: g.memo));
          } catch (e) {
            await _endGoal('qr_goal_failed:send:${e is QrError ? e.reason : 'unknown'}');
            return;
          }
          final records = [for (final b in built) b.record];
          if (!await _goalToEnd(g, 'send:${g.amount}', records)) return;
          await _goalEnd(g, 'send:${g.amount}', records, () => _sendBuilt(built, prove: prove, answerTimeout: const Duration(seconds: 60)));
          return;
        }
      case 'coins':
        if (qrChooseCoins(coins, g.need) != null) {
          _goal = null;
          _clearFaultOf(g);
          // Nor is trouble an earlier merging for such a payment had news any more: it can go now.
          if (_faultOf?.kind == 'coins') _clearFaultOf(_faultOf!);
          // Not in place of the line that the node has the user's own send or lock.
          coinDone ??= 'coins';
          notifyListeners();
          await _saveKept();
          return;
        }
    }
    final step = qrMergeStep(coins, g.need, g.fee, target: g.kind == 'send' ? 2 * qrPayMaxTxs : 2);
    // The coins fall short now, but coin of the wallet's own is on its way back (the change of a
    // vote or a small send made while the goal waited, a coin no anchor holds yet): the goal
    // waits for it, and is not given up over coins that cover it a few blocks on.
    if (step == null && !first && _coinsComing) {
      // Not for ever: a wallet that always has coin arriving (a miner's) would never be told. As long
      // as a transaction of its own can hold its coins, which come back when no block takes it.
      final told = _shortAt != null;
      final since = _shortAt ??= ledger.height;
      if (ledger.height - since <= qrMinableMost || handedTxs.any((t) => t.change > BigInt.zero)) {
        if (!told) notifyListeners();
        return;
      }
    }
    _shortAt = null;
    if (step == null || step.pairs.isEmpty || _lastTry(g)) {
      await _endGoal(step == null ? 'qr_coins_short' : 'qr_coins_stuck');
      return;
    }
    // Every merge of the step is built first (its coins held), and the step is saved with the
    // merged coins it will make before the first proof: a copy of the wallet file taken at any
    // moment of the step names coins the goal's own later history spends, and a wallet stopped
    // in the middle of the step opens on this step, not on the one before it.
    final built = <({QrBuiltSpend made, QrHandedTx record})>[];
    // The pairs are of the coins just looked at ([_coinsNow]: none of them held by a transaction
    // on its way, C-1223 P8). Every coin of every pair is held at once, with no wait after that
    // look; the merges are then built a few at a time with the screen let draw in between (a
    // step can be of very many), each pair's hold handed over to its merge as it is built.
    _stepBuilding = true;
    _stepCoins.addAll(step.pairs.expand((p) => p));
    void letGo() {
      _stepCoins.clear();
      _stepBuilding = false;
      _drop([for (final b in built) b.record]);
    }

    try {
      for (var i = 0; i < step.pairs.length; i++) {
        final p = step.pairs[i];
        if (i > 0 && i % 2 == 0) {
          await _pause(Duration.zero);
          // Stop merging pressed meanwhile, or the wallet closed: nothing of the step is proved.
          if (_disposed || !identical(_goal, g)) {
            letGo();
            return;
          }
          // Another branch is being read: nothing is built from a part of it. The goal stands, and
          // its next round at the tip makes the step.
          if (_branchUnread) {
            letGo();
            _unsaved = true;
            return;
          }
        }
        _stepCoins.removeAll(p);
        built.add(_asGoal(() => _buildMerge(p, g.fee, book)));
      }
    } catch (e) {
      letGo();
      if (first) rethrow;
      await _endGoal(_mergeFault(e));
      return;
    }
    // A merge of the step before it is in no block: this is that step again.
    final again = _mergesLost > 0;
    final before = (step: g.step, remade: g.remade, waiting: g.waiting, unanswered: g.unanswered, nextAt: g.nextAt, hold: g.hold, readyAt: g.readyAt);
    if (again) {
      g.remade += 1;
    } else {
      g.step += 1;
    }
    g.waiting = [for (final b in built) qrHexOf(b.made.cms[0])];
    g.unanswered = [];
    g.readyAt = null;
    _stepBuilding = false;
    g.nextAt = qrSpendableFrom(ledger.height + 1, step: qrAnchorStep, minDepth: qrAnchorMinDepth);
    // Waited for until none of its merges can be mined: the last one built has the newest anchor.
    g.hold = built.last.record.hold;
    _moveGoalHold();
    // This save has the merges too, and what they hold ([_keepOut]).
    for (final b in built) {
      b.record._trace.out = true;
    }
    try {
      await saveState();
    } catch (e) {
      // The wallet file did not take the step: nothing of it is proved or handed in, its coins
      // are free again, and the goal stands where it stood. The next round tries again.
      letGo();
      g.step = before.step;
      g.remade = before.remade;
      g.waiting = before.waiting;
      g.unanswered = before.unanswered;
      g.nextAt = before.nextAt;
      g.hold = before.hold;
      _moveGoalHold();
      g.readyAt = before.readyAt;
      _unsaved = true;
      saveFault = sessionSaveMetOther(e) ? kQrSaveMetOther : 'wallet_file';
      notifyListeners();
      if (first) throw QrError('qr_wallet_file');
      return;
    }
    _proving = true;
    notifyListeners();
    Object? fault;
    var taken = 0;
    // The first step of a goal: a merge of it was handed in and got no answer.
    var unanswered = false;
    try {
      for (final b in built) {
        final cm = qrHexOf(b.made.cms[0]);
        // Stop merging was pressed, or a merge before this one failed: what is not handed in yet
        // is let go, and the step waits only for what the node took.
        if (fault != null || !identical(_goal, g)) {
          _drop([b.record]);
          g.waiting.remove(cm);
          continue;
        }
        try {
          // Stop merging pressed while this merge was proved, or while it waited for the link or
          // for the node's pace: it is not handed in either.
          await _sendOne(b, prove: prove, answerTimeout: const Duration(seconds: 60), paced: true, last: () {
            if (!identical(_goal, g)) throw QrError('qr_coins_stopped');
          });
          taken += 1;
        } catch (e) {
          fault = e;
          // The node may have it: the goal the user has just asked for waits for its coin as for
          // one the node took, and goes on without it if no block brings it.
          // One whose bytes are on disk is handed in again by itself: any step waits for it.
          if ((first || outbox != null) && qrMayHaveLanded(e)) {
            unanswered = true;
            g.unanswered = [cm];
          } else {
            g.waiting.remove(cm);
          }
        }
      }
    } finally {
      _proving = false;
    }
    // Stopped meanwhile: what was taken stays the wallet's, and the file is told once more (the
    // stop may have come while the step's own save was still being written).
    if (!identical(_goal, g)) {
      notifyListeners();
      await _saveKept();
      return;
    }
    if (taken == 0 && !unanswered) {
      // Nothing of the step was taken. Merges pay nothing out, so nothing has left the wallet;
      // the goal ends here with that said, and is not proved again round after round.
      g.step = before.step;
      g.remade = before.remade;
      g.nextAt = null;
      g.hold = null;
      g.heldUntil = null;
      if (first) throw fault!;
      await _endGoal(_mergeFault(fault!), txs: {for (final b in built) qrHexOf(b.record.digest)});
      return;
    }
    // The merged coins can be spent some blocks after the one that holds the merges, which is after
    // the block the node took the step at, not the one its proofs began at. (It stays as it was while
    // another branch is still being read: the ledger's height is no tip's then.) How long the step is
    // waited for goes by the anchor of the build, whenever the node took it.
    if (!_branchUnread) {
      g.nextAt = qrSpendableFrom(sync.ledger.height + 1, step: qrAnchorStep, minDepth: qrAnchorMinDepth);
    }
    notifyListeners();
    await _saveKept();
    // The form that asked for the send or lock is told: its merging may be on its way, and the
    // send or lock itself was not handed in. A payment asked for again later (the Privacy VPN's)
    // is still merging, and is told that.
    if (first && unanswered && g.kind != 'coins') throw QrError(qrMergeUnanswered);
  }

  String _mergeFault(Object e) => 'qr_merge_failed:${_handInReason(e)}';

  // Build the merge of two coins into one, sealed to this wallet's own main code; its coins are
  // held from here. `alone`: made by the wallet itself, with no goal ([selfMerging]).
  ({QrBuiltSpend made, QrHandedTx record}) _buildMerge(List<int> pair, BigInt fee, Uint8List book, {bool alone = false}) {
    final values = {for (final n in sync.ledger.notes) n.position: n.value};
    final sum = values[pair[0]]! + values[pair[1]]!;
    final own = qrMainPayCode(sync.ledger.keys, addressIndex: 0);
    return _buildSpend(to: own, amount: sum - fee, fee: fee, book: book, positions: pair, kind: 'merge', own: alone);
  }

  // The quiet rounds the next merge of the wallet's own waits for: drawn, from
  // [backgroundIdleRounds] to twice that, so the node the wallet follows cannot tell a merge of
  // its own by when it comes.
  int? _quietAt;

  // How many merges of the wallet's own in a row the node did not take: each doubles the quiet
  // wait before the next (up to 32 times), so a node that takes none is not asked, and a proof
  // not built, round after round.
  int _mergeRefusals = 0;

  // What the wallet merges by itself, at the tip, quiet for a drawn number of rounds, with
  // nothing of its own on its way (qr_coin_plan.dart qrBackgroundMerges): one merge at a time,
  // never a burst of them, and the next one once it has landed and the wallet was quiet again.
  Future<void> _backgroundStep() async {
    if (_quiet < backgroundIdleRounds || handedTxs.isNotEmpty) return;
    final book = voteBook, prove = voteProve;
    if (book == null || prove == null) return;
    final pairs = qrBackgroundMerges(_coinsNow(), qrMergeLevy);
    if (pairs.isEmpty) return;
    // Drawn only when there is a merge to make: a wallet with nothing to merge draws nothing.
    final at = _quietAt ??= (backgroundIdleRounds + _pick(backgroundIdleRounds + 1)) << (_mergeRefusals < 5 ? _mergeRefusals : 5);
    if (_quiet < at) return;
    try {
      await _sendOne(_buildMerge(pairs.first, qrMergeLevy, book, alone: true), prove: prove, answerTimeout: const Duration(seconds: 60), paced: true);
      _mergeRefusals = 0;
    } catch (_) {
      // Not taken: the wallet is quiet again from here, for a fresh and longer drawn wait.
      _mergeRefusals += 1;
    }
    _quiet = 0;
    _quietAt = null;
  }

  // The coin work of a round at the tip, never two at once: the goal's next step, or merging by
  // itself. A failure here is said ([coinFault]), never thrown out of the round.
  Future<void> _coinWork({bool own = true}) async {
    if (_coinBusy || _disposed || phase != QrWalletPhase.atTip || _picked == null) return;
    _coinBusy = true;
    final goal = _goal;
    try {
      if (goal != null) {
        await _goalStep();
      } else if (own && _ending == null) {
        await _backgroundStep();
      }
    } catch (e) {
      _noteFault(e is QrError ? e.reason : 'qr_coins_failed', goal);
      notifyListeners();
    } finally {
      _coinBusy = false;
    }
  }

  /// Hand one transaction item to the node the wallet follows. One request at a time on the
  /// link: it waits for a read in flight, and holds the next back.
  ///
  /// `last` is the caller's last word, called once the link is this hand-in's alone, with no
  /// wait between it and the hand-in: what it throws hands nothing in (a lock whose terms a
  /// block read in the wait has moved; a merge whose goal was stopped in the wait).
  ///
  /// No node to dial at all is qr_send_unreached, for every caller; a node that takes no
  /// transactions is qr_send_no_node. In both nothing was handed in.
  ///
  /// `ready` is waited for once the link is held, before `last`: when it throws nothing is handed in either.
  ///
  /// `again`: a hand-in made again by itself ([_sendAgain]). Any other one that comes while its answer is
  /// waited for ends that wait at once: it counts as one with no answer, and goes again later at its pace
  /// (C-744: a send of the user's is with the node within 10 s).
  Future<QrSubmitAnswer> _handIn(Map<String, Object?> item, Duration answerTimeout, {void Function()? last, Future<void> Function()? ready, bool again = false}) async {
    // Nor while blocks the node has told of are being read beside the hand-in before it: what is looked at last
    // (`last`) is the chain's as those blocks leave it. That read ends, or is ended ([_watchBeside]).
    while ((_busy || (_readBeside && (nodeTip ?? 0) > sync.ledger.height)) && !_disposed) {
      final cut = _cut;
      if (!again && cut != null && !cut.isCompleted) cut.completeError(TimeoutException('given up for another hand-in'));
      await _pause(const Duration(milliseconds: 20));
    }
    // Closed meanwhile: nothing is handed in.
    if (_disposed) throw QrError('qr_send_unreached');
    _busy = true;
    try {
      // A link hung up since the last part of this send ([resume]): dialled again here, the node
      // held before first.
      if (_picked == null) {
        var again = await _dial();
        // Another node chosen meanwhile ([dialAnew]): that one is dialled for it.
        while (again == null && _chosen != null && !_disposed) {
          again = await _dial();
        }
        if (_disposed) {
          again?.source.close('closed');
        } else if (again != null) {
          _picked = again;
          node = again.address;
        }
      }
      final source = _picked?.source;
      if (source == null) throw QrError('qr_send_unreached');
      if (source is! QrWalletSubmitter) throw QrError('qr_send_no_node');
      if (ready != null) {
        await ready();
        // Closed, or the link hung up, meanwhile.
        if (_disposed || !identical(_picked?.source, source)) throw QrError('qr_send_unreached');
      }
      if (last != null) last();
      _submitting = true;
      final said = (source as QrWalletSubmitter).submit(item);
      if (!again) return await _within(said, answerTimeout);
      final cut = _cut = Completer<Never>()..future.ignore();
      return await _within(Future.any<QrSubmitAnswer>([said, cut.future]), answerTimeout);
    } on TimeoutException {
      // The node may still answer. On this link its late answer would be read as the answer to
      // the next request, so the link is closed: the next round dials again, this node first.
      _prefer = _picked?.address ?? _prefer;
      _picked?.source.close('submit_timeout');
      _picked = null;
      rethrow;
    } finally {
      _cut = null;
      _submitting = false;
      if (_redialAfterSubmit) {
        // Back at the front while this answer was awaited: the link is hung up now (resume).
        _redialAfterSubmit = false;
        _redial();
      }
      _busy = false;
      if (_readBeside) unawaited(_watchBeside());
      // A round came by while the link was this hand-in's and read nothing: a block may be waiting since. It is
      // looked for now, not at the next round.
      if (_missedLook && !_readBeside && _timer != null && !_disposed) unawaited(round(timed: false));
    }
  }

  // Whether a round found the link in use and read nothing.
  bool _missedLook = false;

  // What ends the wait for the answer to a hand-in made again, while there is one.
  Completer<Never>? _cut;

  // The places in the claim tree of the shares held for claims that may still land.
  Set<int> get _sharesHeld => {for (final t in _with(_Fate.held)) ...t.shares, for (final u in _unreadHeld) ..._sharesOf(u)};

  /// What a claim asked for now would collect: Claimable less the shares of claims already on
  /// their way. Null when Claimable is not known. It only says whether there is something left
  /// to ask for; the figure the wallet shows is [claimable], the chain's.
  BigInt? get claimableLeft {
    if (phase != QrWalletPhase.atTip) return null;
    final held = _sharesHeld;
    var sum = BigInt.zero;
    for (final s in sync.ledger.claimableShares) {
      if (!held.contains(s.position)) sum += s.amount;
    }
    return sum;
  }

  /// The shares a claim asked for now would take, by their places among the credits: the oldest
  /// not on their way, up to 26 (as qr_claim_build.dart picks them). None while not at the tip.
  List<int> get claimNext => _claimNext(const {});

  List<int> _claimNext(Set<int> leftOut) {
    if (phase != QrWalletPhase.atTip) return const [];
    final held = _sharesHeld;
    return [
      for (final s in sync.ledger.claimableShares)
        if (!held.contains(s.position) && !leftOut.contains(s.position)) s.position,
    ].take(qrClaimSlots).toList();
  }

  /// Claim mined credit with levy `fee` on the network `book`: built from the wallet's own
  /// credited shares (qr_claim_build.dart; its oldest, up to 26, unless `positions` names them),
  /// proved by `prove`, and handed to the node the wallet follows. The built claim is the
  /// answer. Refused with a QrError: qr_claim_not_at_tip, the builder's and the prover's own
  /// reasons, qr_send_no_node (the node takes none), qr_send_unreached (no node could be dialled), and once it
  /// has left the wallet qr_kept ([qrHandInKept]) or, when a node refused it for good, qr_refused_held
  /// ([qrHandInRefused]): its shares are held then.
  Future<QrBuiltClaim> claim({
    required BigInt fee,
    required Uint8List book,
    required Future<Uint8List> Function(Map<String, Object?> inputs) prove,
    List<int>? positions,
    QrClaimRandom? random,
    Duration answerTimeout = const Duration(seconds: 60),
    bool paced = false,
  }) async {
    if (phase != QrWalletPhase.atTip || _picked == null) throw QrError('qr_claim_not_at_tip');
    final ledger = sync.ledger;
    final made = qrBuildClaim(ledger: ledger, fee: fee, book: book, positions: positions, exclude: _sharesHeld, random: random);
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
      // The claim tree as the last block left it (QrWalletLedger.claimAnchorPaths).
      hold: ledger.claimHold(),
      shares: [for (final s in made.claimed) s.position],
    );
    _tellLeft(const {'mined'});
    // Held from here, so a second claim asked for while this one is proved takes other shares.
    _add(record);
    await _proveAndHandIn(record, prove: () => prove(made.circuit), item: made.wireItem, refused: 'qr_claim_refused', answerTimeout: answerTimeout, paced: paced);
    return made;
  }

  /// Claim all of Claimable from one tap (Owner report and ruling, 21 Dec 2026): as many claims
  /// as the shares not on their way need, 26 shares each, one after another, all for the next
  /// block (claims spend no coin and may name any of the last 73 claim roots). A hand-in the node
  /// asks to wait for is tried again after the wait. `onEach` is told before each claim how many
  /// are done and how many there are. The claims handed in are the answer; when the first one
  /// fails its error comes back, and when a later one fails the ones taken stand and the error is
  /// [claimFault]. A claim whose proof could not be built was never handed in: its shares are left out of this run
  /// and the run goes on with the next ones, unless [kQrClaimProofFaults] fail one after another. [stopClaims] ends
  /// the run once the claim in progress is done.
  Future<List<QrBuiltClaim>> claimAll({
    required BigInt fee,
    required Uint8List book,
    required Future<Uint8List> Function(Map<String, Object?> inputs) prove,
    void Function(int done, int all)? onEach,
    Duration answerTimeout = const Duration(seconds: 60),
  }) async {
    if (phase != QrWalletPhase.atTip || _picked == null) throw QrError('qr_claim_not_at_tip');
    // One run at a time: a second one would claim beside the first, and take back a Stop.
    if (_claimRuns > 0) return const [];
    claimFault = null;
    claimsHeld = false;
    final held = _sharesHeld;
    final shares = sync.ledger.claimableShares.where((s) => !held.contains(s.position)).length;
    final all = (shares + qrClaimSlots - 1) ~/ qrClaimSlots;
    final made = <QrBuiltClaim>[];
    final leftOut = <int>{};
    (Object, StackTrace)? first;
    var failed = 0, inRow = 0;
    _claimsStop = false;
    _claimRuns += 1;
    claimsMade = 0;
    claimProgress = (done: 0, all: all);
    notifyListeners();
    try {
      while (!_disposed && !_claimsStop && made.length + failed < all) {
        // The end of one claim and the building of the next are not one turn of the screen's thread.
        if (made.length + failed > 0) await sync.breath?.call();
        if (_disposed || _claimsStop) break;
        // Below the tip nothing is to be claimed just now, which is not that nothing is left.
        if (!await _claimAtTip()) {
          if (!_disposed && !_claimsStop) claimFault = qrClaimBehind;
          break;
        }
        final next = _claimNext(leftOut);
        if (next.isEmpty) break;
        claimProgress = (done: made.length + failed, all: all);
        onEach?.call(made.length + failed, all);
        var unproved = false;
        Future<Uint8List> tried(Map<String, Object?> inputs) async {
          try {
            return await prove(inputs);
          } catch (_) {
            unproved = true;
            rethrow;
          }
        }

        try {
          made.add(await claim(fee: fee, book: book, prove: tried, positions: next, answerTimeout: answerTimeout, paced: true));
          claimsMade = made.length;
          inRow = 0;
        } catch (e, trace) {
          first ??= (e, trace);
          claimFault = e is QrError ? e.reason : (e is TimeoutException ? 'qr_claim_timeout' : (qrMayHaveLanded(e) ? 'qr_wallet_closed' : 'qr_claim_failed'));
          if (!unproved) {
            first = (e, trace);
            break;
          }
          leftOut.addAll(next);
          failed += 1;
          inRow += 1;
          if (inRow >= kQrClaimProofFaults) break;
        }
      }
    } finally {
      _claimRuns -= 1;
      _claimsStop = false;
      claimProgress = null;
      notifyListeners();
    }
    if (made.isEmpty && first != null) Error.throwWithStackTrace(first.$1, first.$2);
    return made;
  }

  /// End the claims of [claimAll] once the one in progress is done: it is proved, handed in and kept as any other,
  /// and no other is begun. The wallet's own claims (qr_auto_claim.dart) are held back too, until a claim is asked
  /// for again or the wallet is opened again (Owner ruling, 30 Dec 2026): nothing of it is in the wallet file.
  void stopClaims() {
    if (_claimRuns == 0 || _claimsStop) return;
    _claimsStop = true;
    claimsHeld = true;
    notifyListeners();
  }

  /// Whether [stopClaims] was asked and the claim in progress is not done yet.
  bool get claimsStopping => _claimsStop;
  bool _claimsStop = false;
  int _claimRuns = 0;

  /// Whether Stop holds the wallet's own claims back ([stopClaims]).
  bool claimsHeld = false;

  /// Whether a [claimAll] is on, whoever began it, and how far it is.
  bool get claimsRunning => _claimRuns > 0;
  ({int done, int all})? claimProgress;

  /// How many claims the last [claimAll] handed in.
  int claimsMade = 0;

  /// How long a run of claims waits for the tip when the wallet fell below it, before it ends with [qrClaimBehind].
  @visibleForTesting
  static Duration claimTipWait = const Duration(minutes: 1);

  // Whether the wallet is at the tip, or is there again within [claimTipWait]; not once the run was told to stop.
  Future<bool> _claimAtTip() async {
    final waited = Stopwatch()..start();
    while (phase != QrWalletPhase.atTip && waited.elapsed < claimTipWait && !_disposed && !_claimsStop) {
      await _pause(const Duration(milliseconds: 100));
    }
    return phase == QrWalletPhase.atTip && !_disposed && !_claimsStop;
  }

  /// Why the last claim of a [claimAll] after the first did not go, or null.
  String? claimFault;

  /// What the claims on their way bring: their notes, the credit less the levy. Part of no chain
  /// figure: the Claimable figure leaves their shares out and the line under it
  /// says this (Owner ruling, 21 Dec 2026).
  /// Only the claims handed in: a claim whose proof is still being built is not claimed yet
  /// ([claimBuilding]).
  BigInt get claimingNow => handedTxs.where((t) => t.kind == 'mined' && t.state != QrHandedState.building).fold(BigInt.zero, (s, t) => s + t.amount);

  /// What the claims whose proofs are being built bring; their shares are out of Claimable
  /// already.
  BigInt get claimBuilding => handedTxs.where((t) => t.kind == 'mined' && t.state == QrHandedState.building).fold(BigInt.zero, (s, t) => s + t.amount);

  /// The merges of the wallet's own on their way (two coins each): the ones it made with no goal,
  /// never a goal's merges, whether the goal still runs or was stopped.
  int get selfMerging => handedTxs.where((t) => t.kind == 'merge' && t._trace.own).length;

  /// How many transactions a send of `amount` with levy `fee` a transaction takes now, or null
  /// when the coins cannot pay it without merging first (qr_coin_plan.dart qrSplitPay).
  int? payTxs(BigInt amount, BigInt fee) {
    if (phase != QrWalletPhase.atTip || amount <= BigInt.zero) return null;
    return qrSplitPay(_coinsNow(), amount, fee)?.length;
  }

  /// How many merges a send of `amount` with levy `fee` that the coins cannot pay now
  /// ([payTxs] null) takes before it can go, or null when the plan has none (the coins do not
  /// cover it and its levies, or are too small to be worth merging).
  int? payMerges(BigInt amount, BigInt fee) {
    if (phase != QrWalletPhase.atTip || amount <= BigInt.zero) return null;
    final step = qrMergeStep(_coinsNow(), amount + fee * BigInt.from(qrPayMaxTxs), fee, target: 2 * qrPayMaxTxs);
    return step == null || step.merges == 0 ? null : step.merges;
  }

  /// What this wallet has locked, as the chain has it; null when not known.
  BigInt? get locked => phase == QrWalletPhase.atTip ? sync.ledger.locked : null;

  // The transaction that holds the lock at tree place `lock`, or null.
  QrHandedTx? _holderOf(int lock) => _with(_Fate.held).where((t) => t.lock == lock).firstOrNull;

  // Whether an action `mode` can be made again in place of `before`: the same action, handed in with no
  // answer. It spends the same lock leaf and the same coin, so one of the two at most can land.
  static bool _again(QrHandedTx before, String mode) => before.state == QrHandedState.unanswered && before.kind == mode;

  /// The wallet's live locks no action of which is on its way, nor may still land; none while it is not
  /// at the tip.
  List<QrOwnLock> get locksFree => _locksWhere((held) => held == null);

  /// The locks an action `mode` ('claim', 'vote' or 'withdraw') can be asked for with: [locksFree], and
  /// those whose last such action got no answer, which is then made again ([reserve]).
  List<QrOwnLock> locksFor(String mode) => _locksWhere((held) => held == null || _again(held, mode));

  List<QrOwnLock> _locksWhere(bool Function(QrHandedTx? held) can) {
    if (phase != QrWalletPhase.atTip) return const [];
    return [
      for (final l in sync.ledger.locks.live)
        if (!_unreadLock(l.position) && can(_holderOf(l.position))) l,
    ];
  }

  /// Lock `locks` locks of unit `unit` (0 is pi SHE, 1 is 5.17 SHE) with levy `fee` on the
  /// network `book`: one lock transaction, built from the wallet's own coins
  /// (qr_reserve_build.dart), proved by `prove`, and handed to the node the wallet follows.
  /// Refused with a QrError: qr_lock_not_at_tip, the builder's and the prover's own reasons,
  /// qr_send_no_node (the node takes none), qr_send_unreached (no node could be dialled), and once it has left
  /// the wallet qr_kept ([qrHandInKept]) or, when a node refused it for good, qr_refused_held
  /// ([qrHandInRefused]): its coins are held then.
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
    // The wallet is about to hand a lock in by itself: no second lock beside it until that one
    // has gone or the user stops the merging.
    if (_goal?.kind == 'lock' || (_ending?.startsWith('lock:') ?? false)) throw QrError('qr_coins_busy');
    final ledger = sync.ledger;
    _quiet = 0;
    // The terms the user pressed Lock on (the lock lands two blocks on at the soonest).
    final unlock = ledger.locks.nextLockUnlock;
    final ({QrBuiltLock made, QrHandedTx record}) b;
    try {
      b = _buildLock(locks: locks, unit: unit, fee: fee, book: book, random: random);
      _asked();
      _noteOut(b.record);
    } on QrError catch (e) {
      // Two coins cannot carry it: the wallet merges coins for it, step by step, and hands the
      // lock in by itself once two can ([coinGoal]); the answer says it is merging.
      if (e.reason != 'qr_lock_many_notes') rethrow;
      if (_goal != null) throw QrError('qr_coins_busy');
      final need = qrLockUnits[unit] * BigInt.from(locks) + fee;
      final first = qrMergeStep(_coinsNow(), need, fee, target: 2);
      if (first == null || first.pairs.isEmpty) rethrow;
      final goal = QrCoinGoal(kind: 'lock', need: need, fee: fee, steps: first.steps, locks: locks, unit: unit, unlock: unlock);
      await _startGoal(goal, book, prove, asked: true);
      _goalAnswer(goal);
      throw QrError('qr_lock_merging');
    }
    return _sendLock(b, prove: prove, unlock: unlock, answerTimeout: answerTimeout);
  }

  // Build one lock transaction from the wallet's coins and hold them. No wait in it; it starts
  // no goal (qr_lock_many_notes comes back as it is).
  ({QrBuiltLock made, QrHandedTx record}) _buildLock({required int locks, required int unit, required BigInt fee, required Uint8List book, QrLockRandom? random}) {
    final ledger = sync.ledger;
    final made = qrBuildLock(ledger: ledger, locks: locks, unit: unit, fee: fee, book: book, exclude: _keptNow, random: random);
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
      hold: ledger.spendHold(),
    );
    _add(record);
    return (made: made, record: record);
  }

  // Prove a built lock and hand it in, on the terms it was asked for: `unlock` is the epoch it
  // unlocks at as it stood then. Blocks read while the proof was built may have moved the terms
  // (a lock that would now open the next epoch unlocks an epoch later): such a lock is not
  // handed in, its coins are free again, and the refusal is qr_lock_terms_moved. When the link to
  // the node dropped with the chain read in part, the tip's terms are not known: it is not handed in
  // either, and the refusal is qr_lock_not_at_tip.
  Future<QrBuiltLock> _sendLock(({QrBuiltLock made, QrHandedTx record}) b,
      {required Future<Uint8List> Function(Map<String, Object?> inputs) prove, required int unlock, required Duration answerTimeout}) async {
    final made = b.made;
    b.record._trace.unlock = unlock;
    void terms() {
      if (belowTip) throw QrError('qr_lock_not_at_tip');
      if (sync.ledger.locks.nextLockUnlock != unlock) throw QrError('qr_lock_terms_moved');
    }

    // Not while the ledger is below the tip known: its clock is not the tip's, and the look below
    // comes once the follow is over. And once more when the link is this hand-in's alone: a block read
    // while it waited for the link moves the terms as one read while the proof was built does.
    await _proveAndHandIn(b.record, prove: () => prove(made.circuit), item: made.wireItem, refused: 'qr_lock_refused', answerTimeout: answerTimeout,
        before: () async {
          if (!belowTip) terms();
        },
        last: terms);
    return made;
  }

  /// One action of the wallet's lock at tree place `lock` with levy `fee` on the network `book`:
  /// mode 'withdraw', 'claim' or 'vote' (with its `choice`, and `second` for the second tag of a
  /// lock of 5.17 SHE). A vote mints nothing, so the wallet carries in its smallest coin that
  /// covers the levy. Built (qr_reserve_build.dart), proved by `prove`, and handed to the node.
  /// Refused with a QrError: qr_reserve_not_at_tip, qr_reserve_on_the_way (an action of this
  /// lock is with a node already), qr_reserve_no_coin (a vote, and no coin to pay its levy), the
  /// builder's and the prover's own reasons, qr_send_no_node, qr_send_unreached (no node could be
  /// dialled), and once it has left the wallet qr_kept ([qrHandInKept]) or, when a node refused it for good,
  /// qr_refused_held ([qrHandInRefused]); of an action made again qr_reserve_refused:<the node's reason>, for the
  /// one before it stands: either may land, and what they spend is held.
  ///
  /// The same action asked for again while the last one of this lock got no answer is built anew from the
  /// same lock leaf and the same coin (the wallet keeps no proof), and takes its place: no node sees
  /// the coin or the lock beside a second one of another spend that could land too, and whichever of the
  /// two lands is known ([QrHandedTx.notes]), and what it was. When the new one does not go, the one before
  /// stands.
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
    final before = _holderOf(lock);
    if (_unreadLock(lock) || (before != null && !_again(before, mode))) throw QrError('qr_reserve_on_the_way');
    // A withdrawal ends the lock: the locked return of an ended period it has not claimed
    // would be given up for good. The wallet claims first, whatever asks for the withdrawal.
    // It is looked at again right before the withdrawal goes: a period may end while it is proved, or
    // while it waits behind another hand-in.
    void whole() {
      if (belowTip) throw QrError('qr_reserve_not_at_tip');
      if (_givesUpReturn(lock)) throw QrError('qr_reserve_claim_first');
    }

    if (mode == 'withdraw' && _givesUpReturn(lock)) throw QrError('qr_reserve_claim_first');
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

      // Never a coin a goal keeps for its next step, nor one on its way.
      final kept = _keptNow;
      final usable = [
        for (final n in ledger.notes)
          if (frontier != null && n.spentAt == null && n.position < frontier.size && isShe(n.asset) && !kept.contains(n.position) && n.value >= fee) n,
      ]..sort((a, b) => a.value.compareTo(b.value));
      input = before?.spent.firstOrNull ?? usable.firstOrNull?.position;
      if (input == null) throw QrError('qr_reserve_no_coin');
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
      notes: [...?before?.notes, Uint8List.fromList((made.circuit['cm'] as List).cast<int>())],
      digest: qrItemDigest(made.wireItem(Uint8List(0)), book),
      spent: [if (made.input case final coin?) coin.position],
      lock: lock,
      at: ledger.height,
      state: QrHandedState.building,
      handedAt: ledger.height,
      // The lock and the coin are under the trees of the same height, and a block must know both.
      hold: ledger.spendHold(mode: mode),
    );
    final k = ledger.locks.live.where((l) => l.position == lock).firstOrNull;
    // A vote of a lock with two ballot tags: its leaf ([_shown]).
    final leaf = mode == 'vote' && k != null && k.value == qrLockUnits[1] && record.hold.voteIn != null ? qrHexOf(k.rho) : null;
    if (mode == 'vote') {
      record._trace
        ..act = '$choice:${second ? 1 : 0}'
        ..lockId = k == null ? null : qrHexOf(k.id)
        ..leaf = leaf;
    }
    // The user's own asking: what became of the last such action is read. (A vote may be the wallet's own
    // doing, from its queue: [vote] says it.)
    if (mode != 'vote') {
      _tellEnded({mode});
      _tellLeft({mode});
    }
    if (before == null) {
      _add(record);
    } else {
      // The wallet file has the one before: from here it has this one in its place, never neither. With an
      // [outbox] it has the one before until the bytes of this one are on disk ([_handedJson]).
      record._trace
        ..out = outbox == null
        ..earlier = before
        ..also = [for (final h in before._trace.also) _kindred(h, later: false), before._handIn];
      _records[_indexOf(before)] = record;
      _moves += 1;
      _unsaved = true;
      notifyListeners();
      // The very vote that stands already, asked for again: closed while this one is proved, that one goes
      // again and the rest of the press is cast by itself. So the file has both before the proof: that the
      // vote is wanted, and the press as a queued one.
      final same = mode == 'vote' && record._trace.act == before._trace.act;
      if (same) _votes[record._trace.lockId]?.asked = false;
      if (outbox == null || same) await _saveKept();
    }
    await _proveAndHandIn(record,
        prove: () => prove(made.circuit),
        item: made.wireItem,
        refused: 'qr_reserve_refused',
        answerTimeout: answerTimeout,
        before: leaf == null ? null : () => _noteShown(leaf, record.hold.voteIn! + 1, second, filed: before != null && outbox == null),
        last: mode == 'withdraw' ? whole : null);
    return made;
  }

  // The ballot tag each leaf of a lock of 5.17 SHE was last shown with to a node on a ballot (true: the
  // lock's second tag), by the leaf's rho (hex), which the wallet file names the leaf by already. A node
  // that saw both tags beside one leaf would know the lock's size and that its two votes are one lock's.
  // Unknown after a restore from the seed: the key's own order then decides (qrVoteSecondFirst).
  final Map<String, ({int ballot, bool second})> _shown = {};

  // Of the leaves in [_shown] whose tag no node has seen, for sure: what was there before. In memory only.
  final Map<String, ({int ballot, bool second})?> _unseen = {};

  // No vote is on its way that would show the tag of such a leaf: nothing was shown beside it.
  void _unshow() {
    if (_unseen.isEmpty) return;
    final held = {
      for (final t in _records)
        for (final r in [t, ?t._trace.earlier]) r._trace.leaf,
    };
    for (final leaf in [for (final l in _unseen.keys) if (!held.contains(l)) l]) {
      final was = _unseen.remove(leaf);
      if (was == null) {
        _shown.remove(leaf);
      } else {
        _shown[leaf] = was;
      }
      _unsaved = true;
    }
  }

  // The vote is about to be handed in: the wallet file has its tag before a node does. `filed`: the vote is
  // in the file already, in the place of the one before it, and no save follows by itself ([_keepOut]).
  Future<void> _noteShown(String leaf, int ballot, bool second, {required bool filed}) async {
    final now = (ballot: ballot, second: second);
    if (_shown[leaf] == now) return;
    if (!_unseen.containsKey(leaf)) _unseen[leaf] = _shown[leaf];
    _shown[leaf] = now;
    _unsaved = true;
    if (filed && !_disposed) await _saveKept();
  }

  // Those of a ballot that is over are kept no longer.
  void _dropShown() {
    final before = _shown.length, ve = sync.ledger.locks.voteEpoch;
    if (ve == null) return;
    _shown.removeWhere((_, e) => e.ballot != ve + 1);
    if (_shown.length != before) _unsaved = true;
  }

  void _restoreShown(Object? saved) {
    if (saved is! List) return;
    for (final e in saved) {
      if (e is! Map) continue;
      final leaf = e['leaf'], ballot = e['ballot'], second = e['second'];
      if (leaf is! String || !RegExp(r'^[0-9a-f]{96}$').hasMatch(leaf) || ballot is! int || ballot < 1 || (second != 0 && second != 1)) continue;
      _shown[leaf] = (ballot: ballot, second: second == 1);
    }
  }

  // The votes still to cast, by lock id: what one press of Vote asked for and the chain does
  // not show yet. They are part of the wallet state (_state), so a wallet closed before its
  // second vote went casts it after it is opened again.
  final Map<String, _QueuedVote> _votes = {};
  bool _casting = false;

  // The votes that are not over beside those ([_LostVote]).
  final List<_LostVote> _lost = [];

  // As the wallet file holds them, in one list: a vote to cast names its `tags`; a record of one with
  // no answer, or given up with one, names its tag as `second` and has no `tags`, so a wallet of before
  // the records leaves it out as no vote.
  List<Map<String, Object?>> _votesJson() => [
        for (final e in _votes.entries)
          // Not one whose first vote is being proved: that is said instead ([unfinished]).
          if (outbox == null || !e.value.asked)
          {
            'lock': e.key,
            'choice': e.value.choice,
            'tags': [for (final second in e.value.tags) second ? 1 : 0],
            'ballot': e.value.ballot,
            if (e.value.epoch != null) 'epoch': e.value.epoch,
            'fee': e.value.fee.toString(),
          },
        for (final v in _lost)
          {
            'lock': v.lock,
            'choice': qrReserveChoices[v.byte],
            'ballot': v.ballot,
            'second': v.second ? 1 : 0,
            'sent': v.sent ? 1 : 0,
            'was': v.was,
            'leaf': v.leaf,
            if (v.replaced) 'replaced': 1,
            if (v.hold != null) 'hold': v.hold!.toJson(),
          },
      ];

  /// The wallet state as the wallet file holds it: the chain the wallet has read, the votes it is
  /// still to cast, and those that got no answer.
  Map<String, Object?> _state() => {...sync.toJson(), ..._beside()};

  // What the wallet file holds beside the chain read.
  Map<String, Object?> _beside() => {
        if (_votes.isNotEmpty || _lost.isNotEmpty) 'votes': _votesJson(),
        if (_goal != null) 'coinGoal': _goal!.toJson(),
        if (_ending != null) 'coinEnding': _ending,
        if (_handedJson case final list when list.isNotEmpty) 'handed': list,
        if ([..._left, ..._making] case final list when list.isNotEmpty) 'unfinished': [for (final u in list) u.toJson()],
        if (_paidLapsed.isNotEmpty) 'paymentsLapsed': List.of(_paidLapsed),
        if (_shown.isNotEmpty)
          'shownTags': [
            for (final e in _shown.entries) {'leaf': e.key, 'ballot': e.value.ballot, 'second': e.value.second ? 1 : 0},
          ],
      };

  // The transactions a node has, or may have: not one that is still being proved, but the hand-in before it
  // when it is an action made again. One saved before its proof (a goal's) says so while its bytes are not
  // on disk: a wallet opened then knows that no node has it.
  List<Map<String, Object?>> get _handedJson => [
        for (final t in _records)
          if (t.state != QrHandedState.building || t._trace.out)
            _filed(t, making: outbox != null && t.state == QrHandedState.building && t._trace.bytes == null)
          else if (t._trace.earlier case final before? when outbox != null)
            _filed(before),
        for (final u in _unread) u.toJson(),
      ];

  Map<String, Object?> _filed(QrHandedTx t, {bool making = false}) => qrSealed({
        ...t._toJson(),
        if (making) 'making': 1,
        if (_treeNow(t.hold) case final root?) 'treeNow': root,
      });

  // The root of the claim tree the chain has now in place of the one a claim names, when it is another: the
  // ledger's own state does not hold it, and a wallet opened again would hold the claim's shares.
  String? _treeNow(QrAnchorHold hold) {
    final size = hold.size;
    final here = hold.root != null && size != null ? sync.ledger.claimRootAt(size) : null;
    return here == hold.root ? null : here;
  }

  // The votes as the wallet file last got them.
  String _votesSaved = '[]';

  /// Save the wallet. Every save goes through here, whatever asked for it: a save of the chain
  /// state alone would write the votes still to cast out of the wallet file. A wallet that is closed
  /// writes nothing any more (another window may have its file): the save fails.
  ///
  /// One save at a time: whatever asks while one is out shares the one after it, whose state is taken when
  /// it begins, so it has what every one of them asked for. Only behind a save that does not answer in
  /// [saveWait] is the next one not held up for longer than that ([_saveKept]).
  Future<void> saveState() {
    if (_disposed) return Future.error(QrError('qr_wallet_file'));
    if (_saveOut == null) return _saveNow();
    return (_saveNext ??= Completer<void>()).future;
  }

  /// Once no save of this wallet is out or waiting: what an app that is closed waits for.
  Future<void> savesLanded() async {
    while (_saveOut != null) {
      await _writing.then<void>((_) {}, onError: (_) {});
    }
  }

  Future<void> _writing = Future<void>.value();

  // What goes to the session with the first state that holds what it belongs to ([importMinedShares]): that one,
  // or a later one handed over before it.
  final List<({int from, void Function() give})> _withSave = [];

  /// How long the state is written as text before a frame is let through, for a test of what happens between.
  @visibleForTesting
  static Duration debugSaveTurn = const Duration(milliseconds: 4);

  // The states taken to be written as text, the newest one handed over, and its save.
  int _writes = 0, _given = 0;
  Future<void> _giving = Future<void>.value();

  // The save that is out, and the one that waits for it.
  Object? _saveOut;
  Completer<void>? _saveNext;

  Future<void> _saveNow() {
    final mark = _saveOut = Object();
    return _writing = _write(mark);
  }

  Future<void> _write(Object mark) async {
    try {
      final votes = jsonEncode(_votesJson());
      final goal = _goalMark;
      final asText = saveText;
      final n = ++_writes;
      void hand() {
        final now = [for (final w in _withSave) if (w.from <= n) w];
        _withSave.removeWhere(now.contains);
        for (final w in now) {
          w.give();
        }
      }

      if (asText == null) {
        hand();
        await save(_state());
      } else {
        // The state is taken here, before the first wait. A wallet that closes takes no more turns: the state
        // is handed over before anything else runs.
        final breath = sync.breath ?? () => Future<void>.delayed(Duration.zero);
        final text = await qrTextInTurns(sync.text(_beside()), turn: debugSaveTurn, breath: () => _disposed ? Future<void>.value() : breath());
        // A later state may have overtaken this one (a save that did not answer in time does not hold the next one
        // up): it holds all this one does, and is never written over by it.
        if (n > _given) {
          _given = n;
          hand();
          _giving = asText(text);
        }
        await _giving;
      }
      _votesSaved = votes;
      _goalSaved = goal;
    } finally {
      if (identical(_saveOut, mark)) {
        _saveOut = null;
        _saveWaiting();
      }
    }
  }

  void _saveWaiting() {
    final next = _saveNext;
    if (next == null) return;
    _saveNext = null;
    next.complete(_saveNow());
  }

  // A page from the pool's box (256 shares, some 48 KB) is checked at once. A file picked by hand may hold every
  // share a miner ever found: 200,000 of them held the window for 1.7 seconds.
  static const int _sharesHere = 1 << 16;

  // Its own function, so that the worker is given these two and nothing of the wallet.
  static Future<QrCheckedShares> _checkSharesOff(Uint8List cks, String text) =>
      Isolate.run(() => qrCheckMinedShares(cks, text), debugName: 'mined-shares');

  /// Take the miner's shares file in (QrWalletLedger.importMinedShares) and save the wallet.
  /// `withSave` is called right before the first state that holds them is handed over to be saved.
  Future<void> importMinedShares(String text, {void Function()? withSave}) async {
    if (text.length <= _sharesHere) {
      sync.ledger.importMinedShares(text);
    } else {
      final checked = await _checkSharesOff(qrClaimKeySecret(sync.ledger.keys.sk), text);
      if (_disposed) throw StateError('wallet_closed');
      sync.ledger.takeMinedShares(checked);
    }
    if (withSave != null) _withSave.add((from: _writes + 1, give: withSave));
    try {
      await saveState();
    } catch (_) {
      // The ledger has them and the file does not: the next round saves again.
      if (!_disposed) _unsaved = true;
      rethrow;
    }
    // Claimable may have changed: whoever shows it, or claims by itself (qr_auto_claim.dart), is
    // told, once the shares are in the saved wallet.
    notifyListeners();
  }

  Future<void> _saveVotes() async {
    if (_disposed || jsonEncode(_votesJson()) == _votesSaved) return;
    await saveState();
  }

  // Read the votes back from the wallet state. An entry that is not a vote is left out: the
  // chain decides at the cast whether the lock is held and the ballot open.
  void _restoreVotes(Object? saved) {
    if (saved is! List) return;
    final lockId = RegExp(r'^[0-9a-f]{96}$');
    for (final e in saved) {
      if (e is! Map) continue;
      if (e['tags'] == null) {
        _restoreLostVote(e);
        continue;
      }
      final id = e['lock'], choice = e['choice'], tags = e['tags'], ballot = e['ballot'], fee = e['fee'];
      if (id is! String || !lockId.hasMatch(id) || choice is! String || ballot is! int || tags is! List || fee is! String) continue;
      final byte = qrReserveChoices.indexOf(choice);
      final levy = BigInt.tryParse(fee);
      if (byte < 1 || ballot < 1 || levy == null || levy < BigInt.zero) continue;
      if (tags.length > 2 || tags.any((t) => t != 0 && t != 1) || (tags.length == 2 && tags[0] == tags[1])) continue;
      _votes[id] = _QueuedVote(choice, byte, [for (final t in tags) t == 1], ballot, e['epoch'] is int ? e['epoch'] as int : null, levy, null, null);
    }
    _votesSaved = jsonEncode(_votesJson());
  }

  void _restoreLostVote(Map<Object?, Object?> e) {
    final id = e['lock'], choice = e['choice'], ballot = e['ballot'], second = e['second'], sent = e['sent'], was = e['was'], leaf = e['leaf'];
    if (id is! String || !RegExp(r'^[0-9a-f]{96}$').hasMatch(id) || choice is! String || ballot is! int || ballot < 1) return;
    final byte = qrReserveChoices.indexOf(choice);
    if (byte < 1 || (second != 0 && second != 1) || (sent != 0 && sent != 1)) return;
    if (was is! int || was < 0 || was >= qrReserveChoices.length || leaf is! int || leaf < 0) return;
    if (_lost.any((v) => v.isFor(id, ballot, byte, second == 1))) return;
    final hold = QrAnchorHold.fromJson(e['hold']);
    _lost.add(_LostVote(
        lock: id, ballot: ballot, byte: byte, second: second == 1, sent: sent == 1, was: was, leaf: leaf, replaced: e['replaced'] == 1,
        hold: hold == null ? null : sync.ledger.filled(hold)));
  }

  // A vote of the wallet's was not cast when its ballot closed, and why one it never handed in was
  // given up: each stands until Vote is pressed again.
  bool _voteClosed = false;
  String? _voteGivenUp;

  // The ballot in which it is too late for the other vote of a lock that shows one ([_owedTags]), and the
  // choice of both.
  ({int ballot, String choice})? _voteLate;

  /// The choice of the vote given up for 'qr_vote_too_late' ([voteFaults]).
  String? get voteLateChoice => _voteLate?.choice;

  /// Why votes the wallet was to cast by itself were given up, each reason once, the one that may still
  /// change first; empty when none was.
  ///   qr_vote_unanswered    handed in with no answer and not tried any more: it may still land (not of
  ///                         one in whose place the user keeps the choice the chain shows)
  ///   qr_vote_dropped       given up with such a vote, never handed in: not cast, to be asked for again
  ///   qr_vote_too_late      the other vote of a lock can not follow any more in this ballot: not cast
  ///   qr_vote_ballot_closed not cast when its ballot closed, or the epoch it was asked for in ended
  ///   anything else         the builder's, the prover's or the node's own reason: it was not sent
  List<String> get voteFaults => [
        if (_lost.any((v) => v.sent && !_stillQueued(v) && !_nodeHas(v) && !_keptOver(v) && !_untaken(v))) 'qr_vote_unanswered',
        if (_lost.any((v) => !v.sent && !_stillQueued(v))) 'qr_vote_dropped',
        if (_voteLate case final late? when !_ballotClosed(late.ballot)) 'qr_vote_too_late',
        if (_voteClosed || (_voteLate != null && _ballotClosed(_voteLate!.ballot))) 'qr_vote_ballot_closed',
        if (_voteGivenUp case final why?) why,
      ];

  /// The first of [voteFaults], or null.
  String? get voteFault {
    final all = voteFaults;
    return all.isEmpty ? null : all.first;
  }

  // Is this very vote (its tag and its choice) one the wallet still tries to cast?
  bool _stillQueued(_LostVote v) {
    final q = _votes[v.lock];
    return q != null && q.ballot == v.ballot && q.byte == v.byte && q.tags.contains(v.second);
  }

  // Did the user press Vote since to keep the choice the chain shows? The wallet looks after that one, and
  // there is nothing to press for: that this vote may still land the hold line says.
  bool _keptOver(_LostVote v) {
    final q = _votes[v.lock];
    return v.replaced && q != null && q.ballot == v.ballot && q.tags.isEmpty;
  }

  // Is its hand-in one the wallet makes again by itself, that no node was given yet or that the last one asked
  // did not take? "The node did not answer" is not so then, and the hold line says how it stands.
  bool _untaken(_LostVote v) => handedTxs.any((t) =>
      t.kind == 'vote' &&
      t.state == QrHandedState.unanswered &&
      (t._trace.refused != null || (t._trace.bytes != null && (t._trace.sent != true || t._trace.said != null))) &&
      _isVote(v, t));

  // Did the node say that it has a vote of this lock, when it refused one after this one? Which of the
  // hand-ins before the refused one it has is not said, so it is said of each: [_TxTrace.also].
  bool _nodeHas(_LostVote v) {
    final act = '${qrReserveChoices[v.byte]}:${v.second ? 1 : 0}';
    return _namedVotes.any((t) => t._trace.lockId == v.lock && (t._trace.act == act || t._trace.also.any((h) => h.act == act)));
  }

  // The votes a node said it has already, that may still land.
  Iterable<QrHandedTx> get _namedVotes => handedTxs.where((t) => t.kind == 'vote' && t._trace.named);

  /// Whether an action `mode` ('claim', 'vote' or 'withdraw') of `lock` was handed in with no answer and may
  /// still land.
  bool mayLand(String mode, QrOwnLock lock) => unansweredTxs.any((t) => t.kind == mode && t.lock == lock.position);

  /// Whether a vote `choice` asked for with the lock `lock` (its id) on `ballot` is over: the chain shows
  /// it cast with every tag of the lock, the lock is gone, or the ballot has closed. False while the
  /// wallet is not at the tip.
  bool voteOver(Uint8List lock, int ballot, String choice) {
    if (phase != QrWalletPhase.atTip) return false;
    if (_ballotClosed(ballot)) return true;
    final found = sync.ledger.locks.live.where((l) => qrSameBytes(l.id, lock));
    if (found.isEmpty) return true;
    final byte = qrReserveChoices.indexOf(choice);
    final cast = _castOn(found.first, ballot);
    return cast[0] == byte && (found.first.value != qrLockUnits[1] || cast[1] == byte);
  }

  // Is no vote taken on `ballot` now? So it is too while an epoch waits for its first lock.
  bool _ballotClosed(int ballot) {
    final ve = sync.ledger.locks.voteEpoch;
    return ve == null || ballot != ve + 1;
  }

  // What the chain shows cast by lock `k` on `ballot`, under its first and its second tag.
  static List<int> _castOn(QrOwnLock k, int ballot) => k.ballot == ballot ? k.cast : const [0, 0];

  // Each record of a vote is looked at by itself, at the tip: once the chain holds that vote, or its
  // lock is gone, there is nothing left to say of it; once its ballot has closed without it, or no block
  // can hold it any more, it was not cast. One handed in may still land in the last block of its ballot,
  // and in the pause before an epoch: it is not said not to be cast while its hold stands.
  void _judgeLostVotes() {
    if (_lost.isEmpty) return;
    final live = {for (final l in sync.ledger.locks.live) qrHexOf(l.id): l};
    final all = List.of(_lost);
    var changed = false;
    for (final (i, v) in all.indexed) {
      final k = live[v.lock];
      final shown = k == null ? v.byte : _castOn(k, v.ballot)[v.second ? 1 : 0];
      if (k == null || shown == v.byte) {
        _lost.remove(v);
      } else if (_ballotClosed(v.ballot) && !(v.sent && v.hold != null && k.position == v.leaf && !_over(v.hold!))) {
        _lost.remove(v);
        // Unless another choice took its place before the ballot closed, pressed here or cast elsewhere.
        if (!v.replaced && (shown == v.was || _earlier(all, i, shown))) _voteClosed = true;
      } else if (shown != v.was && !_earlier(all, i, shown)) {
        // Another vote stands in its place: a later choice.
        _lost.remove(v);
      } else if (shown != v.was || (v.sent && (k.position != v.leaf || (v.hold != null && _over(v.hold!))))) {
        // The lock has acted since: with an earlier hand-in of the same tag that got no answer, or
        // with something else. Or no block took it in time. This one can land no more, and was not cast.
        // When the user has pressed another choice since, there is nothing left to say of it.
        if (v.replaced) {
          _lost.remove(v);
        } else {
          v
            ..sent = false
            ..was = shown
            ..leaf = k.position;
        }
      } else {
        continue;
      }
      changed = true;
    }
    if (!changed) return;
    _unsaved = true;
    notifyListeners();
  }

  // Is what the chain shows (`shown`) an earlier hand-in with no answer than the record `all[i]`, for
  // the same tag?
  static bool _earlier(List<_LostVote> all, int i, int shown) =>
      all.take(i).any((o) => o.isFor(all[i].lock, all[i].ballot, shown, all[i].second));

  /// The votes the wallet will cast by itself: each waits for the chain to hold the vote before
  /// it, for the wait drawn for it, and for a coin to pay its levy.
  int get votesQueued => _votes.values.fold(0, (n, q) => n + q.tags.length);

  /// How many of [votesQueued] were handed in and got no answer: they may still land. Such a vote
  /// is handed in again in a later round while the chain does not show it.
  int get votesUnanswered => _lost.where((v) => v.sent && _stillQueued(v) && !_nodeHas(v)).length;

  /// Those of [votesUnanswered] no node has said yes to, though none left one without an answer either.
  int get votesUntaken => _lost.where((v) => v.sent && _stillQueued(v) && !_nodeHas(v) && _untaken(v)).length;

  /// The votes of [votesQueued] that wait for an earlier vote of their lock the node has already, with that
  /// earlier one: no other is shown to a node until it is in a block, or can land no more.
  List<({int votes, QrHandedTx first})> get votesBehind => [
        for (final t in _namedVotes)
          if (_votes[t._trace.lockId]?.tags.length case final n? when n > 0) (votes: n, first: t),
      ];

  /// For a test: the queued votes now name a ballot that is not the open one.
  @visibleForTesting
  void closeBallotForTest() {
    for (final id in _votes.keys.toList()) {
      final q = _votes[id]!;
      _votes[id] = _QueuedVote(q.choice, q.byte, q.tags, q.ballot - 1, q.epoch, q.fee, q.book, q.prove);
    }
  }

  /// Whether the chain shows `choice` cast with one ballot tag of `lock`, and it is too late in this ballot for
  /// the other vote of the lock to follow ([_owedTags]): a press of it has nothing to cast.
  bool voteTooLate(QrOwnLock lock, String choice) {
    final ve = sync.ledger.locks.voteEpoch, byte = qrReserveChoices.indexOf(choice);
    return ve != null && byte >= 1 && _asks(lock, ve + 1, byte).tooLate;
  }

  /// How many votes a press of `choice` asks of `lock` now, or null when there is nothing to press for: no
  /// vote is taken, the choice stands and nothing may land over it, or the wallet looks after it already.
  /// 0: the chain shows the choice, and an earlier vote of another one with no answer may still land over
  /// it; pressed, the wallet casts the choice again when that happens. By the rule of the queue ([_asks]).
  int? votesAsked(QrOwnLock lock, String choice) {
    final ve = sync.ledger.locks.voteEpoch, byte = qrReserveChoices.indexOf(choice);
    if (ve == null || byte < 1) return null;
    final asks = _asks(lock, ve + 1, byte), q = _votes[qrHexOf(lock.id)];
    if (q != null && (q.choice == choice || (q.tags.isNotEmpty && !asks.open))) return null;
    return asks.tags.isEmpty && !asks.open ? null : asks.tags.length;
  }

  /// The locks whose choice the chain shows and the wallet still looks after: an earlier vote of another
  /// choice may land over it.
  int get votesKept => _votes.values.where((q) => q.tags.isEmpty).length;

  /// Vote `choice` ('up', 'hold' or 'down') with the lock at `lock`: with every ballot tag of it
  /// the chain does not show cast that way on the ballot now open. A lock of pi SHE has one tag
  /// and a lock of 5.17 SHE two (ruling C-1125), and a vote shows one tag, so the larger lock
  /// casts two votes. Both are taken from this one call. Which tag goes first is fixed for the
  /// whole ballot by the wallet's own key (qrVoteSecondFirst), but that a leaf of the lock shown with one
  /// tag is shown with that one again while it is owed; nobody else can tell it. The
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
    // What was given up before is asked for again here, or was the user's to read. That an earlier
    // hand-in may still land is not forgotten: it holds whatever becomes of this press.
    _voteClosed = false;
    _voteGivenUp = null;
    _voteLate = null;
    _lost.removeWhere((v) => v.lock == id && !v.sent);
    // The bytes of a vote of another choice are not handed in again from here: they are not what the user
    // wants. A node may have them, so what they spend stays held.
    for (final t in _records) {
      if (t.kind != 'vote' || t._trace.lockId != id) continue;
      for (final r in [t, ?t._trace.earlier]) {
        if (r._trace.lastChoice != choice) {
          r._trace.wish = choice;
          _unsaved = true;
        }
        final other = r._trace.act?.split(':').first != choice;
        if (r._trace.unwished == other) continue;
        r._trace.unwished = other;
        _unsaved = true;
      }
    }
    _endUngiven();
    _tellEnded(const {'vote'});
    _tellLeft(const {'vote'});
    // The choice pressed now is the last one, also when it was pressed before another: its records take
    // the newest place ([_judgeLostVotes] goes by the order), and those of another choice are replaced.
    final same = _lost.where((v) => v.lock == id && v.byte == byte).toList();
    _lost
      ..removeWhere(same.contains)
      ..addAll(same);
    for (final v in _lost) {
      if (v.lock == id) v.replaced = v.byte != byte;
    }
    // The first goes now: no wait is drawn for it.
    final q = _votes[id] = _QueuedVote(choice, byte, const [], ve + 1, locks.nextEpoch, fee, book, prove)
      ..readyAt = sync.ledger.height
      ..drawnFor = k.position
      ..asked = true;
    if (!_owing(id, q)) {
      notifyListeners();
      if (_toSave) await _saveKept();
      await _saveVotes();
      return 0;
    }
    return _castQueued(only: id, faults: true);
  }

  // The votes of `byte` on `ballot` that the lock `k` still owes, in the order they go: for each of its tags,
  // whether that choice is neither what the chain shows nor what a node took and may still land. The one the
  // lock's leaf was last shown with goes first ([_shown]), also when only the other is owed: beside that
  // leaf a second tag would tell the node the lock's size and tie its two votes together. The chain takes a
  // tag again with the choice it shows (crypto/qr/ledger.js), and the other one goes from the new leaf, for
  // one levy more. Not while a node has a vote of this leaf: that one makes the new leaf. When the leaf's
  // tag is not known, with both owed, the one the wallet's key puts first goes first (qrVoteSecondFirst).
  // `tooLate`: the other one can not follow any more in this ballot ([qrVoteCanFollow]), so the one shown is not
  // cast again to make way for it either: that levy would buy nothing.
  ({List<bool> tags, bool tooLate}) _owedTags(QrOwnLock k, int ballot, int byte) {
    final shown = _castOn(k, ballot), out = _holderOf(k.position);
    final taken = out != null && out.state == QrHandedState.waiting && !out._trace.named && out.hold.voteIn == ballot - 1 ? out._trace.act : null;
    int stands(bool second) => taken != null && taken.endsWith(second ? ':1' : ':0') ? qrReserveChoices.indexOf(taken.split(':').first) : shown[second ? 1 : 0];
    final owed = [
      for (final second in [false, if (k.value == qrLockUnits[1]) true])
        if (stands(second) != byte) second,
    ];
    final before = _shown[qrHexOf(k.rho)], known = before != null && before.ballot == ballot ? before.second : null;
    if (owed.length == 1 && taken == null && known != null && known != owed.single) {
      final end = _ballotClosed(ballot) ? null : sync.ledger.locks.lastVoteBlock(ballot - 1);
      if (end != null && !qrVoteCanFollow(sync.ledger.height, end)) return (tags: const [], tooLate: true);
      return (tags: [known, owed.single], tooLate: false);
    }
    if (owed.length < 2) return (tags: owed, tooLate: false);
    final keys = sync.ledger.keys;
    final secondFirst = known ?? qrVoteSecondFirst(sk: keys.sk, nk: keys.nk, id: k.id, epoch: ballot);
    return (tags: [secondFirst, !secondFirst], tooLate: false);
  }

  // What the choice `byte` on `ballot` still asks of the lock `k`: the votes owed, and whether an earlier vote
  // of another choice may still land over it.
  ({List<bool> tags, bool open, bool tooLate}) _asks(QrOwnLock k, int ballot, int byte) {
    final act = _holderOf(k.position)?._trace.act;
    final (:tags, :tooLate) = _owedTags(k, ballot, byte);
    return (tags: tags, open: act != null && act.split(':').first != qrReserveChoices[byte], tooLate: tooLate);
  }

  // Bring what is owed of the votes `q` of the lock `id` up to the chain. False when the lock is gone, or
  // nothing is owed and no earlier vote of another choice may still land over it: `q` is then forgotten.
  bool _owing(String id, _QueuedVote q) {
    final k = _liveLock(id);
    if (k != null) {
      // What is still to cast is counted from the ledger as it stands, also below the tip.
      final asks = _asks(k, q.ballot, q.byte);
      q.tags = asks.tags;
      if (asks.tooLate) _voteLate = (ballot: q.ballot, choice: q.choice);
      if (asks.tags.isNotEmpty || asks.open) return true;
    }
    // Only the tip says that a lock is gone or that nothing is owed: a ledger that is short of
    // it (the chain read again, a branch not yet read) may not have reached the lock's block,
    // or the block of a vote. The vote stays queued.
    if (phase != QrWalletPhase.atTip) return true;
    if (identical(_votes[id], q)) _votes.remove(id);
    return false;
  }

  // A reason a queued vote keeps waiting for, and is tried again at a later round.
  static bool _voteWaits(Object e) {
    // Handed in with no answer: if it landed the chain shows it, and it is not cast again.
    if (qrMayHaveLanded(e)) return true;
    // The node or the chain has the vote before this one: that one is waited for, and the rest of the
    // press stays queued.
    if (_hasEarlier(e)) return true;
    if (e is! QrError) return false;
    const waits = {
      'qr_reserve_no_coin', 'qr_reserve_on_the_way', 'qr_reserve_not_at_tip', 'qr_reserve_no_anchor', 'qr_reserve_unanchored',
      'qr_reserve_refused:wallet_submit_rate', 'qr_reserve_refused:reserve_clock', 'qr_send_no_node', 'qr_send_unreached',
    };
    return waits.contains(e.reason);
  }

  // Cast the queued votes that can go now. `faults`: a fault that ends a vote is thrown to the
  // caller (the press that asked for it); otherwise it is kept in voteFault.
  Future<int> _castQueued({String? only, bool faults = false}) async {
    if (_casting) {
      // The wallet is casting another vote: the press is kept as a vote the wallet casts by itself, in the
      // wallet file from now on, so it is cast also when the wallet is closed first.
      if (_votes[only] case final q?) {
        q.asked = false;
        _unsaved = true;
        notifyListeners();
        await _saveKept();
      }
      return 0;
    }
    if (_votes.isEmpty) return 0;
    _casting = true;
    var sent = 0;
    try {
      for (final id in _votes.keys.toList()) {
        if (only != null && id != only) continue;
        final q = _votes[id];
        if (q == null || phase != QrWalletPhase.atTip) continue;
        final ledger = sync.ledger;
        final locks = ledger.locks;
        // What the chain shows cast is done, whoever sent it. Before the look at the ballot: a vote
        // that landed is cast, though the wallet reads its block only after the ballot closed.
        if (!_owing(id, q)) continue;
        final k = _liveLock(id)!;
        final cast = _castOn(k, q.ballot);
        // The ballot the rest was asked for has closed, or its epoch is over (also when no round came
        // while the next one waited for its first lock: the vote would go in that one's first blocks):
        // that is said (voteFault), for it was asked for and did not go. Not of one handed in with no
        // answer: it may still land, and [_lost] says so.
        if (_ballotClosed(q.ballot) || locks.nextEpoch > (q.epoch ??= locks.nextEpoch)) {
          _votes.remove(id);
          if (faults) throw QrError('qr_vote_ballot_closed');
          if (q.tags.any((tag) => !_lost.any((v) => v.sent && v.isFor(id, q.ballot, q.byte, tag)))) _voteClosed = true;
          continue;
        }
        if (q.tags.isEmpty) continue;
        final anchor = locks.anchor;
        final holder = _holderOf(k.position);
        if (_unreadLock(k.position) || (holder != null && !_again(holder, 'vote')) || anchor == null || k.position >= anchor.size) continue;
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
        // A vote with no answer holds the lock: until that is settled only the ballot tag it showed is
        // shown beside that lock, whatever is cast with it, also when the choice pressed since owes the
        // other tag alone. Two tags would tell the node the lock's size and tie its two votes together.
        final tried = holder?._trace.second;
        if (tried != null && !q.tags.contains(tried)) continue;
        final second = tried ?? q.tags.first;
        // The chain shows this one cast already, and it goes only to make the way for the other tag
        // ([_owedTags]): not while the vote before it is not settled, which may make the new leaf by itself,
        // and not before Spendable covers the levies of both.
        if (cast[second ? 1 : 0] == q.byte && (holder != null || (spendable ?? BigInt.zero) < q.fee * BigInt.from(q.tags.length))) continue;
        // That very vote may still land and its bytes are on disk: they are handed in again, and none is
        // proved anew by itself while they can ([_handInAgain]), nor while one a node refused may still land. A
        // press of the user's is a new one.
        // The same of one kept beside another hand-in of the lock.
        if (!faults && holder != null && _outAlready(holder._trace, '${q.choice}:${second ? 1 : 0}')) continue;
        try {
          await reserve(mode: 'vote', lock: k.position, choice: q.choice, second: second, fee: q.fee, book: book, prove: prove);
          sent += 1;
          // The node has it now: an earlier hand-in of it has its answer.
          _lost.removeWhere((v) => v.isFor(id, q.ballot, q.byte, second));
          q.readyAt = null;
          // The ledger went below the lock's block while the vote was proved (a change of branch):
          // it can not say what is left, and the vote just taken is no longer one to cast.
          if (phase != QrWalletPhase.atTip && _liveLock(id) == null) q.tags = [for (final t in q.tags) if (t != second) t];
          _owing(id, q);
        } catch (e) {
          _LostVote record(bool tag, {required bool sent, QrAnchorHold? hold}) => _LostVote(
              lock: id, ballot: q.ballot, byte: q.byte, second: tag, sent: sent, was: cast[tag ? 1 : 0], leaf: k.position,
              // Another choice may have been pressed while this one was being handed in.
              replaced: (_votes[id]?.byte ?? q.byte) != q.byte,
              hold: hold);
          if (qrMayHaveLanded(e)) {
            // What becomes of it is said here ([voteFaults]), not as of a transaction beside it.
            final out = _holderOf(k.position)?.._trace.told = true;
            // Last in the order: it is the newest of this lock's hand-ins. One of it that may still
            // land is kept as it is, in the place the press gave it ([vote]).
            final open = _lost.where((v) => v.sent && v.isFor(id, q.ballot, q.byte, second)).firstOrNull;
            if (open == null) {
              _lost
                ..removeWhere((v) => v.isFor(id, q.ballot, q.byte, second))
                ..add(record(second, sent: true, hold: out?.hold));
            } else if (out != null) {
              open.hold = out.hold;
            }
          }
          // Refused, with an earlier hand-in of this lock that stands: this one has left the wallet too, and
          // may land as long as it can.
          final given = e is QrError && e.reason.startsWith('qr_reserve_refused:') ? _holderOf(k.position)?._trace.also.lastOrNull?.hold : null;
          final known = _lost.where((v) => v.sent && v.isFor(id, q.ballot, q.byte, second)).firstOrNull;
          if (given != null) known?.hold = given;
          if (_voteWaits(e)) continue;
          if (given != null && known == null) _lost.add(record(second, sent: true, hold: given));
          // Another press since: that one is what the wallet looks after now.
          if (!identical(_votes[id], q)) {
            if (faults) rethrow;
            continue;
          }
          _votes.remove(id);
          // An earlier hand-in for this lock got no answer: that one may still land, whatever ended
          // this try, and what was to follow it is said to be given up.
          if (_lost.any((v) => v.lock == id && v.ballot == q.ballot)) {
            for (final tag in q.tags) {
              if (!_lost.any((v) => v.isFor(id, q.ballot, q.byte, tag))) _lost.add(record(tag, sent: false));
            }
            if (faults) rethrow;
            continue;
          }
          if (faults) rethrow;
          _voteGivenUp = e is QrError ? e.reason : 'unknown';
        }
      }
    } finally {
      _casting = false;
      for (final q in _votes.values) {
        q.asked = false;
      }
      try {
        await _saveVotes();
      } finally {
        notifyListeners();
      }
    }
    return sent;
  }

  // Whether the vote `act` has left the wallet as `x`, or as a hand-in kept with it, and the wallet makes no other
  // of it by itself while that one may land: it hands the bytes in again, or a node has refused it.
  bool _outAlready(_TxTrace x, String act) =>
      (x.act == act && (x.bytes != null || x.refused != null)) ||
      x.also.any((h) => h.act == act && h.refused != null && !h.ungiven && !(h.hold != null && _over(sync.ledger.filled(h.hold!))));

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
    // A save that waits for the one that is out was asked for while the wallet was open: the file gets it.
    _saveWaiting();
    _disposed = true;
    stop();
    final waits = Map.of(_waits);
    _waits.clear();
    for (final timer in waits.keys) {
      timer.cancel();
    }
    for (final end in waits.values) {
      end();
    }
    _votes.clear();
    _lost.clear();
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
const kQrAnchoringHelp = 'Nine confirmations reached. A coin is Spendable once an anchor holds it: anchors come every 8 blocks and count from 9 blocks deep.';

/// The Anchoring line under Spendable, or null when nothing waits for an anchor or it is not known.
String? qrAnchoringLine(QrWalletController c) {
  final v = c.anchoring;
  if (v == null || v == BigInt.zero) return null;
  // Every coin under Anchoring waits for the same anchor: the one multiple of 8 between its
  // ninth confirmation and the tip (qrBlocksUntilHeld).
  // Coin the goal keeps is not Spendable when its anchor comes: the line says so when all of it
  // is such coin, and counts only the rest down to Spendable otherwise.
  final kept = c.coinKeptByBlock;
  final rows = [
    for (final e in c.sync.ledger.waitingByBlock)
      if (e.confirmations >= qrAnchorMinDepth) e,
  ];
  int most(Iterable<int> blocks) => blocks.fold<int>(0, (a, b) => a > b ? a : b);
  // A block's coin is free where the goal keeps less than all of it.
  final free = rows.where((e) => (kept[e.height] ?? BigInt.zero) < e.value);
  final keptSum = rows.fold(BigInt.zero, (s, e) => s + (kept[e.height] ?? BigInt.zero));
  if (free.isEmpty && rows.isNotEmpty) return 'Anchoring  ${sheText(v)} SHE · ${qrKeptInLine(most(rows.map((e) => e.blocksLeft)))}';
  final some = keptSum > BigInt.zero ? '${sheText(keptSum)} SHE kept for the merging · the rest ' : '';
  return 'Anchoring  ${sheText(v)} SHE · $some${qrSpendableInLine(most(free.map((e) => e.blocksLeft)))}';
}

/// The countdown of one block's waiting coin: kept for the merging when the goal keeps all of it,
/// Spendable when it keeps none, and both, with the amount kept, when it keeps a part.
String qrWaitingLeftLine(BigInt value, BigInt kept, int blocks) {
  if (kept <= BigInt.zero) return qrSpendableInLine(blocks);
  if (kept >= value) return qrKeptInLine(blocks);
  return '${sheText(kept)} SHE kept for the merging · the rest ${qrSpendableInLine(blocks)}';
}

/// The exact countdown of a coin on its way: the blocks left until it is Spendable.
String qrSpendableInLine(int blocks) => blocks <= 1 ? 'Spendable in 1 block' : 'Spendable in $blocks blocks';

/// The same countdown for a coin the wallet merged for a send or lock it is still merging for
/// ([QrWalletController.coinKeptBlocks]): it is kept for that, and is not Spendable in between.
String qrKeptInLine(int blocks) => blocks <= 1 ? 'Kept for the merging · ready in 1 block' : 'Kept for the merging · ready in $blocks blocks';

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

/// Claimable, under Spendable: a number only at the node's tip. It leaves out the shares of claims
/// on their way, from the moment the wallet holds them (Owner ruling, 21 Dec 2026, as C-1223 P8
/// does for Spendable): a tap on Claim moves it at once, and [qrClaimingLine] says where it went.
String qrClaimableFigure(QrWalletController c) {
  if (c.phase == QrWalletPhase.noNode) return kQrSpendableNoNode;
  final v = c.claimableLeft;
  if (v == null) return kQrSpendableSyncing;
  return '${sheText(v)} SHE';
}

/// The line under Claimable while claims are on their way: what they bring, and of one the node did not
/// answer for that it may still land, and until when. Null when none is.
/// Pending stays the chain's (C-519): the claimed coins are Pending once their block comes.
String? qrClaimingLine(QrWalletController c) {
  if (c.phase != QrWalletPhase.atTip) return null;
  final open = [
    for (final t in c.handedTxs)
      if (t.kind == 'mined' && t.state == QrHandedState.unanswered) t,
  ];
  final taken = open.fold(c.claimingNow, (s, t) => s - t.amount), b = c.claimBuilding;
  final said = [
    if (taken > BigInt.zero) qrClaimedLine(taken),
    for (final t in open) '${_openWords(c, t, 'a claim of ${sheText(t.amount)} SHE')} ${_mayLandUntil(c, t, 'its credit is not in Claimable')}',
    if (b > BigInt.zero) qrClaimBuildingLine(b),
  ];
  return said.isEmpty ? null : said.join(' ');
}

String qrClaimedLine(BigInt units) => 'Claimed ${sheText(units)} SHE, waiting for a block.';

String qrClaimBuildingLine(BigInt units) => 'Claiming ${sheText(units)} SHE: building the proof on this device.';

/// What the home card says while the wallet merges coins by itself (no goal): why Spendable went
/// down with nothing sent. Null when it does not.
String? qrSelfMergeLine(QrWalletController c) {
  // One merge of its own at a time ([QrWalletController._backgroundStep]).
  if (c.phase != QrWalletPhase.atTip || c.selfMerging == 0) return null;
  return 'The wallet is merging two of your coins into one, so later sends and locks take fewer transactions. Nothing leaves the wallet but the levy; the merged coin is Spendable once an anchor holds it.';
}

/// What the wallet says while it merges coins for a send or a lock (qr_coin_plan.dart), why it
/// gave the merging up, or that the send or lock it was merging for has gone; null when it has
/// nothing of that to say. The wait is the chain's: a merged coin can be spent once an anchor
/// holds it, 9 to 16 blocks of about 90 s after its block.
String? qrCoinGoalLine(QrWalletController c) {
  final g = c.coinGoal;
  if (g == null) {
    // What went wrong and is not answered yet first, then what another goal is doing or has done.
    // That a merging for a payment is done ('coins') is not joined to it: beside a send of the
    // user's own that may still land, "this payment can go now" would read as that send.
    final fault = c.coinFault;
    final done = fault != null && c.coinDone == 'coins' ? null : c.coinDone;
    final said = [
      if (fault != null) qrCoinFaultLine(fault),
      if (c.coinEnding case final ending?) qrCoinEndingLine(ending) else if (done != null) qrCoinDoneLine(done),
    ];
    return said.isEmpty ? null : said.join(' ');
  }
  // What an earlier goal ended in is still the news while a goal that waited behind it runs. Trouble of
  // an earlier merging for a payment is no news while this one runs. Beside the news of the user's own
  // send or lock a merging for a payment ('coins') is not named, as its end is not above: "this payment"
  // would read as the send of the user's own that may still land.
  final fault = c.coinFault;
  final news = fault == null || (g.kind == 'coins' && c.coinFaultOfPayment) ? '' : qrCoinFaultLine(fault);
  final before = news.isEmpty ? '' : '$news ';
  final unnamed = news.isNotEmpty && g.kind == 'coins';
  // Off the tip nothing is read from the ledger: no amount, no block and no count of minutes.
  if (c.phase != QrWalletPhase.atTip) {
    final merging = switch (g.kind) {
      _ when unnamed => 'Another merging runs.',
      'lock' => 'Merging your coins for ${g.locks == 1 ? 'this lock' : 'these locks'}.',
      'send' => 'Merging your coins for your send.',
      _ => 'Merging your coins for this payment.',
    };
    final lost = switch (c.coinStepOpen) {
      null => '',
      'refused' => ' A node refused its last step, and that may still land.',
      'resent' => ' No node has said yes to its last step yet, and that may still land.',
      _ => ' The node did not answer its last step, and that may still land.',
    };
    return '$before$merging$lost It goes on by itself once the wallet is at the tip. Keep the wallet open; if it is closed, the merging goes on when it is opened again.';
  }
  // The merged coins the goal keeps are in no figure: said here, with the amount.
  final kept = c.coinKept;
  if (unnamed) {
    return kept > BigInt.zero ? '$news ${sheText(kept)} SHE of merged coin is kept by another merging that still runs, and is not in Spendable. Keep the wallet open.' : news;
  }
  final what = switch (g.kind) {
    'lock' => g.locks == 1 ? 'this lock' : 'these locks',
    'send' => 'your send of ${sheText(g.amount!)} SHE',
    _ => 'this payment',
  };
  final next = c.coinNextAt;
  // Never past the plan, though a goal can take a step more than was planned for it.
  if (g.waiting.isEmpty || next == null) return '${before}Merging your coins for $what: step ${g.step + 1} of ${max(g.steps, g.step + 1)}.';
  final step = 'step ${g.step} of ${max(g.steps, g.step)}';
  // From here on, in the order of what is so now: being proved; a merge with no answer inside its hold;
  // the goal short of coin and waiting for the wallet's own; a step no block held, or held in part; and
  // the step on its way or landed.
  // Its merges are being proved: the node has none of them yet.
  if (c.coinProving) {
    return '${before}Merging your coins for $what: the merges of $step are being proved on this device. Keep the wallet open.';
  }
  final keeps = kept > BigInt.zero ? ' ${sheText(kept)} SHE of merged coin is kept for it, and is not in Spendable.' : '';
  final after = switch (g.kind) {
    'lock' => 'The wallet hands the lock in by itself once the coins are merged.',
    'send' => 'The wallet sends it by itself once the coins are merged.',
    _ => 'The payment can go once the coins are merged.',
  };
  const open = 'Keep the wallet open; if it is closed before then, it goes on when opened again.';
  // Why the goal will end where it stands, when it will: said in place of any promise of a step or a
  // block below.
  final ends = c.coinShortNow
      ? 'The coins that are left do not cover $what.'
      : c.coinTriesOver
          ? 'The wallet tries no further step: if your coins still cannot carry it in a few blocks, the merging ends and nothing is sent or locked.'
          : null;
  final wait = ends == null ? 'It may still land; if no block holds it by block ${g.heldUntil}${c.coinHoldSettled ? '' : ' (or later, while the chain has no other transactions)'}, the wallet makes it again. $after' : 'It may still land. $ends';
  // A merge of the step got no answer and no block holds it: the step may not be on its way, and no
  // block is promised for what follows it. It is waited for up to [QrCoinGoal.heldUntil].
  if (c.coinStepOpen case final open? when g.readyAt == null) {
    final gone = switch (open) {
      'refused' => 'a node refused $step.',
      'resent' => 'no node has said yes to $step yet, and the wallet hands it in again by itself.',
      _ => 'the node did not answer $step.',
    };
    return '${before}Merging your coins for $what: $gone $wait$keeps $open';
  }
  // The coins fall short for now and coin of the wallet's own is on its way: no block is promised.
  if (c.coinWaitsForCoin) {
    return '${before}Merging your coins for $what: waiting for coin of your own that is on its way (change, or a coin no anchor holds yet). It goes on by itself when that coin is here.$keeps $open';
  }
  // The node took the step, and the block it was planned for goes by without it.
  if (c.coinStepLate) {
    final gone = c.coinStepPartLate ? 'a part of $step is in a block, and no block holds the rest yet.' : 'no block holds $step yet.';
    return '${before}Merging your coins for $what: $gone $wait$keeps $open';
  }
  // The wait for the step is over and no block holds it, or the rest of it.
  if (c.coinStepPartLost) {
    return '${before}Merging your coins for $what: a part of $step is in a block, and no block holds the rest. ${ends ?? 'The wallet makes the rest again by itself in a few blocks. $after'}$keeps $open';
  }
  if (c.coinStepLapsed) {
    final gone = c.coinStepUnanswered ? 'no node said yes to $step, and no block holds it.' : 'no block holds $step.';
    return '${before}Merging your coins for $what: $gone ${ends ?? 'The wallet makes it again by itself in a few blocks. $after'}$keeps $open';
  }
  if (ends != null) {
    return '${before}Merging your coins for $what: $step is ${g.readyAt == null ? 'on its way' : 'done'}. $ends$keeps $open';
  }
  // Before an anchor holds the merged coins, the first block they can be spent in; once one
  // does, the block the drawn wait ends at.
  final blocks = next - (c.sync.ledger.height + 1);
  final when = blocks <= 0
      ? 'in the next block'
      : '${g.readyAt == null ? 'from' : 'at'} block $next, in about ${(blocks * 3 + 1) ~/ 2} minutes';
  // A block is named for the send or lock only when the coins pay for it then. When they do not and the
  // plan has no step left, another step follows, and no block is named.
  final then = c.coinPaysNext
      ? (g.kind == 'coins' ? 'The payment can go $when.' : (g.kind == 'lock' ? 'The wallet hands the lock in by itself $when.' : 'The wallet sends it by itself $when.'))
      : (g.step < g.steps ? 'The next step goes by itself $when.' : 'The wallet goes on by itself.');
  return '${before}Merging your coins for $what: $step is on its way. $then$keeps $open';
}

/// Whether a lock that votes in the next block after `tip` can vote again on the ballot whose last block is
/// `end`: an anchor must hold it first, the wallet then waits a block or more, and a node takes a vote only
/// while two blocks of the ballot are left.
bool qrVoteCanFollow(int tip, int end) => tip + 1 + qrBlocksUntilHeld(tip + 1, tip + 1) + 1 <= end - 2;

/// What is said of the queued votes that wait for an earlier vote the node has already
/// ([QrWalletController.votesBehind]), and how many they are; null when there is none. Away from the tip
/// it names no block and no minutes.
({int votes, String line})? qrVotesBehind(QrWalletController c) {
  final behind = c.votesBehind;
  if (behind.isEmpty) return null;
  final locks = c.sync.ledger.locks;
  String lineOf(QrHandedTx first) {
    const has = 'The node already has an earlier vote with this lock.';
    const casts = 'The wallet casts what is still missing of your vote by itself once that one is in a block';
    if (c.phase != QrWalletPhase.atTip) return '$has What becomes of what is still missing of your vote is known once the wallet is at the tip again.';
    final (:block, :left, :later) = _lastOf(c, first);
    final when = '$block${left <= 0 ? '' : ', in about ${(left * 3 + 1) ~/ 2} minutes$later'}';
    // That it can land no more is known a block after `block`, and a node takes a vote only while two blocks
    // of the ballot are left (qrVoteWaitLine).
    final end = first.hold.voteIn == null ? null : locks.lastVoteBlock(first.hold.voteIn!);
    final tooLate = end != null && block + 3 > end;
    if (end != null && !qrVoteCanFollow(c.sync.ledger.height, end)) {
      return '$has It may land up to block $when, and then the ballot shows its choice: it is too late in this ballot to cast another after it. '
          '${tooLate ? 'What is still missing of your vote is not cast in this ballot.' : 'If no block holds it by then, the wallet casts what is still missing of your vote by itself, while this ballot takes votes.'}';
    }
    if (tooLate) {
      return '$has It may land up to block $when. That is too late for another in this ballot: if no block holds it by then, what is still missing of your vote is not cast in this ballot. '
          '$casts, while this ballot takes votes.';
    }
    return '$has $casts, or can land no more: that is after block $when. It does so only while this ballot takes votes.';
  }

  return (votes: behind.fold(0, (n, b) => n + b.votes), line: [for (final b in behind) lineOf(b.first)].join(' '));
}

// Where `t` (`what`), which no node has said yes to, stands with the nodes: without its bytes the wallet can
// only wait; with them it hands it in again by itself (qr_outbox.dart).
String _openWords(QrWalletController c, QrHandedTx t, String what) {
  final x = t._trace;
  if (x.refused case final why?) {
    // Of a lock's action another can be asked for: it spends the same lock, so one of the two at most lands.
    return 'A node refused $what ($why). It has left this wallet all the same${t.lock == null ? ', so do not ask for it again until this is settled' : ''}.';
  }
  if (x.bytes == null) return 'The node did not answer for $what.';
  if (x.said == 'has') return 'The node already has a transaction that spends what $what spends: the blocks will show which one went.';
  if (c._termsMoved(t) && t.kind == 'withdraw') return 'No node has said yes to $what, and it would now give up the locked return of an ended period: the wallet does not hand it in again.';
  if (c._termsMoved(t)) return 'No node has said yes to $what, and its terms have moved: the wallet does not hand it in again.';
  if (x.unwished) {
    final why = t.kind == 'vote' ? 'you have pressed another choice since' : 'a node refused an earlier part';
    return 'No node has said yes to $what, and $why: the wallet does not hand it in again.';
  }
  if (x.said == 'later') return 'The node has not taken $what yet. The wallet hands it in again by itself.';
  if (x.sent != true) return 'On its way: $what. It is being sent: the wallet hands it in by itself, so do not ask for it again.';
  return 'The node did not answer for $what. The wallet hands it in again by itself.';
}

/// What the wallet says of what the user asked for that did not go ([QrWalletController.unfinished]), of
/// `kinds` when given; null when there is nothing. Away from the tip it gives no amount. Part of no figure.
String? qrUnfinishedLine(QrWalletController c, {Set<String>? kinds}) {
  final tip = c.phase == QrWalletPhase.atTip;
  String what(QrUnfinished u) {
    final amount = tip && u.amount > BigInt.zero ? ' of ${sheText(u.amount)} SHE' : '';
    return switch (u.kind) {
      'send' when u.payment => 'a payment$amount',
      'vote' => 'a vote',
      'claim' => 'a stake claim$amount',
      'withdraw' => 'a withdrawal$amount',
      'mined' => 'a claim$amount',
      _ => 'a ${u.kind}$amount',
    };
  }

  // Auto-pay and the wallet's own claiming make theirs again (qr_privacy_vpn_billing.dart, qr_auto_claim.dart).
  String after(QrUnfinished u) => switch (u.kind) {
        'send' when u.payment => 'It was not sent. While auto-pay is on, the wallet makes the payment again by itself.',
        'mined' => 'It was not sent. If this wallet claims by itself, it does so again; if not, press Claim again.',
        _ => 'It was not sent, and nothing is sent by itself. Ask for it again if you still want it.',
      };
  final said = [
    for (final u in c.unfinished)
      if (kinds == null || kinds.contains(u.kind))
        switch (u.why) {
          null => 'Not finished: the wallet was closed while it was making ${what(u)}. ${after(u)}',
          'qr_lock_terms_moved' => 'Not finished: the terms of ${what(u)} moved before a node had it. ${after(u)}',
          'qr_reserve_claim_first' => kQrWithdrawNotSent,
          _ => 'Not finished: ${what(u)} was not handed in. ${after(u)}',
        },
  ];
  return said.isEmpty ? null : said.join(' ');
}

// Until when `t`, handed in with no answer, may still land; `held` says what is kept until then.
String _mayLandUntil(QrWalletController c, QrHandedTx t, String held) {
  if (c.phase != QrWalletPhase.atTip) return 'It may still land, and $held until that is settled.';
  final (:block, :left, :later) = _lastOf(c, t);
  if (left <= 0) return 'It may still land, up to block $block: the next block settles it.';
  return 'It may still land until block $block, in about ${(left * 3 + 1) ~/ 2} minutes$later, and $held until then.';
}

// The last block that can hold `t`, the blocks left to it, and that it moves on while the chain adds no
// note.
({int block, int left, String later}) _lastOf(QrWalletController c, QrHandedTx t) {
  final last = c.lastBlockOf(t);
  return (block: last.block, left: last.block - c.sync.ledger.height, later: last.settled ? '' : ', or later while the chain has no other transactions');
}

/// What the wallet says of the sends, locks, merges and Reserve actions that were handed in with no
/// answer (each may still land, until when), of those that did not go ([QrWalletController.lapsedTxs]),
/// and of a send that went only in part; null when there is none. It is said that one was not sent only
/// once it can not land any more. Away from the tip it gives no amount, no block and no minutes. Part of
/// no figure.
String? qrHoldLine(QrWalletController c) {
  final cut = c._cutSends;
  final parts = {for (final send in cut) ...send.map((t) => t.digest)};
  final open = c.unansweredTxs.where((t) => !parts.contains(t.digest)), over = c.lapsedTxs.where((t) => !parts.contains(t.digest));
  final tip = c.phase == QrWalletPhase.atTip;
  String what(QrHandedTx t) => switch (t.kind) {
        'merge' => 'a merge of your coins',
        'claim' => 'a stake claim',
        'withdraw' => 'a withdrawal',
        'vote' => 'a vote',
        final kind when !tip => t._trace.whole == null ? 'a $kind' : 'a part of a $kind',
        final kind => t._trace.whole == null ? 'a $kind of ${sheText(t.amount)} SHE' : 'a part, ${sheText(t.amount)} SHE, of your $kind of ${sheText(t._trace.whole!)} SHE',
      };
  String not(QrHandedTx t) => switch (t.kind) { 'send' => 'sent', 'vote' => 'cast', _ => 'made' };
  // What it holds: coins, a lock, or both.
  String its(QrHandedTx t) => t.lock == null ? 'its coins' : (t.spent.isEmpty ? 'its lock' : 'its coin and its lock');
  String held(QrHandedTx t) => t.lock == null
      ? 'its coins are not in Spendable'
      : (t.spent.isEmpty ? 'its lock is kept for it' : 'its coin is not in Spendable');
  String ended(QrHandedTx t) {
    if (c._fateOf(t) == _Fate.replaced) {
      const said = 'An earlier vote of yours with the same lock is in a block: your last vote was not cast';
      final locks = c.sync.ledger.locks, epoch = t.hold.voteIn;
      if (epoch != null && locks.voteEpoch == epoch) return '$said. If you still want it, press Vote again while this ballot is open.';
      return epoch != null && locks.lastVoteBlock(epoch) != null ? '$said in its ballot, which has closed.' : '$said.';
    }
    if (c._fateOf(t) == _Fate.lost) {
      return 'Another transaction spent what ${what(t)} was to spend: it was not ${not(t)}. What is left of ${its(t)} is free again.';
    }
    return 'No block took ${what(t)}, and none can any more: it was not ${not(t)}. ${its(t).replaceFirst('its', 'Its')} ${t.spent.isEmpty ? 'is' : 'are'} free again.';
  }

  final said = [
    for (final send in cut) _cutSendLine(c, send),
    for (final t in open) '${_openWords(c, t, what(t))} ${_mayLandUntil(c, t, held(t))}',
    for (final t in over) ended(t),
    // Two that say the same are said once.
    ...{for (final u in c._unreadHeld) _unreadLine(c, u, tip: tip)},
  ];
  return said.isEmpty ? null : said.join(' ');
}

// Of a record that does not read: that all is held for it, and until when.
String _unreadLine(QrWalletController c, _Unread u, {required bool tip}) {
  final last = tip && u.at != null ? c._lastOfUnread(u) : null;
  final until = last == null ? 'that is settled' : 'block ${last.block}${last.settled ? '' : ', or later while the chain has no other transactions'}';
  return 'The wallet can not read its own record of a transaction it had on its way, nor what it spends. It may still land, and no coin, lock or mined credit the wallet had then is used until $until.';
}

// A send that stopped at one of its parts: what is in a block, what waits for one, what may still land,
// and what was not sent.
String _cutSendLine(QrWalletController c, List<QrHandedTx> parts) {
  BigInt sum(bool Function(QrHandedTx t) of) => parts.where(of).fold(BigInt.zero, (s, t) => s + t.amount);
  bool on(QrHandedTx t) => c._fateOf(t) == _Fate.held;
  final landed = sum((t) => c._fateOf(t) == _Fate.landed), waits = sum((t) => on(t) && t.state != QrHandedState.unanswered);
  final open = parts.where((t) => on(t) && t.state == QrHandedState.unanswered);
  final whole = parts.first._trace.whole!, cut = parts.first._trace.cut;
  // A part whose hand-in got no answer, and not one no node was given yet, or did not take.
  bool silent(QrHandedTx t) => t._trace.refused == null && (t._trace.bytes == null || (t._trace.sent == true && t._trace.said == null));
  if (c.phase != QrWalletPhase.atTip) {
    final rest = open.isEmpty
        ? ''
        : (open.any(silent)
            ? ' The node did not answer for one part, and it may still land.'
            : open.any((t) => t._trace.refused != null)
                ? ' A node refused one part, and it may still land.'
                : (open.every((t) => t._trace.unwished)
                    ? ' No node has said yes to one part, and it may still land.'
                    : ' No node has said yes to one part yet: the wallet hands it in again by itself, and it may still land.'));
    final why = {
      for (final p in cut)
        if (p.why != null && !p.told) ' Of a part, ${qrHandInWhy(p.why!)}.',
    }.join();
    return 'A send of yours went only in part: the rest was not sent.$why$rest';
  }
  // What was not sent, each part once and by what became of it: the total is the sum of these, whatever they
  // are. A part that ended before the user last asked for a send was read then.
  final not = <String, BigInt>{};
  void add(String why, BigInt amount) => not[why] = (not[why] ?? BigInt.zero) + amount;
  for (final p in cut) {
    add(p.why == null ? 'it was not handed in' : qrHandInWhy(p.why!), p.amount);
  }
  for (final t in parts) {
    if (t._trace.told || !c._notGone(t)) continue;
    add(c._fateOf(t) == _Fate.over ? 'no block took it, and none can any more' : 'another transaction spent its coins', t.amount);
  }
  final total = not.values.fold(BigInt.zero, (s, v) => s + v);
  // The form has said why each part whose record is gone did not go.
  final known = cut.every((p) => p.told);
  if (known && landed + waits == BigInt.zero && open.isEmpty && total == whole) {
    return 'No block took any of your send of ${sheText(whole)} SHE, and none can any more: it was not sent. Its coins are free again.';
  }
  final went = [
    if (landed > BigInt.zero) '${sheText(landed)} SHE is in a block',
    if (waits > BigInt.zero) '${sheText(waits)} SHE waits for a block',
    for (final t in open)
      if (_lastOf(c, t) case (:final block, :final left, :final later))
        '${_partWords(t._trace, '${sheText(t.amount)} SHE')}, which may still land until block $block${left <= 0 ? '' : ', in about ${(left * 3 + 1) ~/ 2} minutes$later'}'
            '${t._trace.bytes == null || t._trace.said == 'has' || t._trace.refused != null || t._trace.unwished ? '' : ' (the wallet hands it in again by itself)'}',
  ];
  final why = known
      ? ''
      : (not.length == 1 ? ' (${not.keys.single})' : ': ${not.entries.map((e) => '${sheText(e.value)} SHE (${e.key})').join(', ')}');
  return 'Of your send of ${sheText(whole)} SHE, ${[...went, '${sheText(total)} SHE was not sent$why'].join('; ')}.';
}

// As [_openWords], of a part of a send (`what`), for a line that goes on after it.
String _partWords(_TxTrace x, String what) {
  if (x.refused case final why?) return 'a node refused $what ($why)';
  if (x.bytes != null && x.said == 'has') return 'the node already has a transaction that spends the coins of $what';
  return x.bytes == null || (x.sent == true && x.said == null) ? 'the node did not answer for $what' : 'no node has taken $what yet';
}

/// The transactions one line of a form speaks of: those the wallet made from the moment the form asked for
/// something. By them the form lets its line go once it says too much: "the node has it" of one that was
/// not sent, or "it may still land" of one that is settled.
class QrLineTxs {
  /// From now on, those of `kinds`.
  QrLineTxs(QrWalletController c, this.kinds)
      : _before = {for (final t in c._records) t.digest},
        _besideBefore = _besides(c).toSet(),
        _namedBefore = {for (final t in c._records) if (t._trace.named) t.digest};
  final Set<String> kinds;
  final Set<Uint8List> _before;
  Set<Uint8List> _mine = const {};

  // The hand-ins (digests, hex) kept beside an earlier one of the same action that stands ([QrHandedTx._beside]).
  // One made for this line is no record of its own: the line is then of the record it is kept with.
  final Set<String> _besideBefore;
  static Iterable<String> _besides(QrWalletController c) => c._records.expand(_besideOf);
  static Iterable<String> _besideOf(QrHandedTx t) => [for (final h in t._trace.also) if (h.later) h.digest];

  // The earlier hand-ins the node refused one of them for: "wait until its block shows" is of these.
  final Set<Uint8List> _namedBefore;
  Set<Uint8List> _named = const {};

  // The lock (its place in the lock tree) the last of them was refused for, because the node or the chain
  // has an earlier transaction with it: one of this wallet's, or of another device with the same seed.
  int? _behind;

  // As that action would be held if it were built when the line was said: the earlier one was not built later,
  // so once no block can hold this no block can hold that one.
  QrAnchorHold? _behindHold;

  /// Whether one of them was handed in with no answer.
  bool get held => _held;
  bool _held = false;

  /// What of a send of theirs that stopped at one of its parts was not sent; null when none did.
  BigInt? unsent(QrWalletController c) => c._records.where((t) => _mine.contains(t.digest)).map((t) => t._trace.unsent).nonNulls.firstOrNull;

  /// The form has its answer: the line is of what was made up to here. `behind`: the lock whose earlier
  /// transaction the line says to wait for, when it does.
  void done(QrWalletController c, {QrOwnLock? behind}) {
    _behind = behind?.position;
    _behindHold = behind == null ? null : c.sync.ledger.spendHold(mode: kinds.first);
    _mine = {
      for (final t in c._records)
        if (kinds.contains(t.kind) && (!_before.contains(t.digest) || _besideOf(t).any((h) => !_besideBefore.contains(h)))) t.digest,
    };
    _named = {
      for (final t in c._records)
        if (kinds.contains(t.kind) && t._trace.named && !_namedBefore.contains(t.digest)) t.digest,
    };
    _held = c._records.any(_open);
    _refused = {
      for (final t in c._records)
        if (t._trace.refused != null) t.digest,
    };
  }

  bool _open(QrHandedTx t) => _mine.contains(t.digest) && t.state == QrHandedState.unanswered;

  /// Whether one of them did not go, and can not any more.
  bool notGone(QrWalletController c) => c._records.any((t) => _mine.contains(t.digest) && c._notGone(t));

  // Whether a node has refused one of them since the line was said, or one that a node had is with none now: it
  // was handed in again, and not taken.
  bool _refusedSince(QrWalletController c) => c._records.any((t) =>
      _mine.contains(t.digest) &&
      (t._trace.refused != null
          ? !_refused.contains(t.digest)
          : t.state == QrHandedState.waiting && !t._trace.named && t._trace.said == 'later' && t._trace.okAt == null));
  Set<Uint8List> _refused = const {};

  /// Whether the line is over: [notGone], a node refused one since or has it no more, none of those with no
  /// answer may still land, the earlier hand-in the node refused one for has landed or can land no more, or a
  /// node did not take it when it was handed in again (it is named no more, as in [qrVotesBehind] and the hold), or
  /// the chain shows that lock acted on, whoever did it, or no block can hold what the node had of it then.
  bool over(QrWalletController c) =>
      notGone(c) ||
      _refusedSince(c) ||
      (_held && !c.handedTxs.any(_open)) ||
      (_named.isNotEmpty && !c.handedTxs.any((t) => _named.contains(t.digest) && t._trace.named)) ||
      (_behind != null &&
          c.phase == QrWalletPhase.atTip &&
          (!c.sync.ledger.locks.live.any((l) => l.position == _behind) || c._over(_behindHold!)));
}

/// What the wallet says while the send or lock it merged coins for is proved and handed in
/// ([QrWalletController.coinEnding]).
String qrCoinEndingLine(String ending) {
  if (ending.startsWith('lock:')) {
    final what = ending == 'lock:1' ? 'your lock' : 'your locks';
    return 'The merging is done: the wallet is handing $what in by itself now. Keep the wallet open until this line says the node has it.';
  }
  final units = BigInt.tryParse(ending.substring(ending.indexOf(':') + 1));
  final what = units == null ? 'your send' : 'your send of ${sheText(units)} SHE';
  return 'The merging is done: the wallet is sending $what by itself now. Keep the wallet open until this line says the node has it.';
}

/// What the wallet says once the send or lock it merged coins for has gone ([QrWalletController.coinDone]).
String qrCoinDoneLine(String done) {
  if (done.startsWith('send:')) {
    final units = BigInt.tryParse(done.substring(5));
    final what = units == null ? 'your send' : 'your send of ${sheText(units)} SHE';
    return 'The merging is done and the wallet sent $what by itself. The node has it. Spendable changes when the chain shows it in a block.';
  }
  if (done.startsWith('lock:')) {
    final what = done == 'lock:1' ? 'your lock' : 'your locks';
    return 'The merging is done and the wallet handed $what in by itself. The node has it.';
  }
  return 'The merging is done: this payment can go now.';
}

/// Why a transaction the wallet handed in did not go, in words: `why` is a QrError reason.
String qrHandInWhy(String why) {
  if (why == qrHandInKept) return 'no node has taken it yet (the wallet hands it in again by itself)';
  if (why == qrHandInRefused) return 'a node refused it';
  if (why == 'qr_send_timeout' || why == 'qr_wallet_timeout') return 'the node did not answer in time';
  if (why == 'qr_send_unreached') return 'no node could be reached';
  if (why == QrWalletController._lapsedWhy) return 'no block took it, and none can any more';
  if (why == QrWalletController._stoppedWhy) return 'no node said yes to one part, and the wallet stopped there; a block has that part since';
  if (why == 'unknown' || why == 'qr_send_failed') return 'it failed on this device';
  if (why == 'qr_wallet_file') return 'the wallet file could not be written';
  if (why == 'qr_lock_not_at_tip') return 'the wallet was still reading the chain';
  if (why == 'qr_send_no_node') return 'the node takes no sends';
  if (qrMayHaveLanded(QrError(why))) return 'the link to the node dropped';
  if (why.startsWith('qr_prover_')) return 'the proof could not be built on this device';
  return 'it could not be built: $why';
}

/// Of a send in parts: what became of the part whose hand-in ended with no answer, for `why`
/// ([qrMayHaveLanded]), and of the parts after it.
String qrPartUnanswered(String why) => why == qrHandInRefused
    ? 'A node refused the next part, which has left this wallet all the same and may still land; nothing after it was sent.'
    : 'For the next part ${qrHandInWhy(why)}, so it may still land; nothing after it was sent.';

/// The answer to a send or lock whose first merge was handed in and got no answer: the goal stands,
/// as after any first step, and the forms treat it as one that is merging.
const String qrMergeUnanswered = 'qr_merge_unanswered';

/// The reason in words, for whoever words a reason. The forms do not show it: while that step has
/// no answer the goal line under them says so ([qrCoinGoalLine]).
const String kQrMergeUnanswered = 'No node said yes to the first merging step. That step may still land. What you asked for was not sent or locked: '
    'the wallet does that by itself once the coins are merged, or press Stop merging to call it off.';

/// True for a reason [qrCoinFaultLine] words: the end of a goal or of its merging, or its first
/// merge with no answer.
bool qrIsCoinFault(String reason) =>
    reason.startsWith('qr_goal_') || reason.startsWith('qr_merge_failed:') || const {'qr_coins_short', 'qr_coins_stuck', 'qr_coins_moved', qrMergeUnanswered}.contains(reason);

/// Why the wallet gave up merging coins for a goal, or what became of the send or lock it made
/// by itself at the goal's end. No line here asks the user to do again what may have gone: only
/// a line for something that certainly did not go says the coins are ready for it.
String qrCoinFaultLine(String reason) {
  switch (reason) {
    case qrMergeUnanswered:
      return kQrMergeUnanswered;
    case 'qr_coins_short':
      return 'The merging stopped: the coins no longer cover it. Nothing more was sent.';
    case 'qr_coins_stuck':
      return 'The merging stopped: it took more steps than planned. Every merged coin stays yours.';
    case 'qr_coins_moved':
      return 'The merging stopped: another transaction spent a merged coin. Nothing more was sent by itself; check History before you send or lock again.';
    case 'qr_lock_terms_moved':
      return 'The merging stopped: a lock now would unlock in a later epoch than when you pressed Lock. Nothing was locked, and every merged coin stays yours: press Lock again to lock on the new terms.';
  }
  if (reason.startsWith('qr_goal_closed:')) {
    final lock = reason.startsWith('qr_goal_closed:lock');
    return 'The wallet was closed while it was ${lock ? 'handing your lock in' : 'sending your send'} by itself after merging. '
        'It was not made again when the wallet opened. It may have gone: check History before you ${lock ? 'lock' : 'send'} again.';
  }
  final parts = reason.split(':');
  final kind = parts.length > 1 ? parts[1] : '';
  final what = kind == 'lock' ? 'lock' : 'send';
  final rest = parts.length > 2 ? parts.sublist(2).join(':') : 'unknown';
  if (reason.startsWith('qr_goal_partial:')) {
    final sent = BigInt.tryParse(kind);
    final went = sent == null ? 'Only part' : 'Only ${sheText(sent)} SHE';
    if (qrMayHaveLanded(QrError(rest))) {
      return 'The merging is done, but your send went only in part. $went of it surely went to the node. ${qrPartUnanswered(rest)} Check History before you send the rest.';
    }
    return 'The merging is done, but your send went only in part. $went of it went to the node; the rest was not sent (${qrHandInWhy(rest)}). Check History before you send the rest.';
  }
  if (reason.startsWith('qr_goal_unknown:')) {
    return 'The merging is done and the wallet handed your $what in, but the node did not answer. It may still land: check History before you $what again.';
  }
  if (reason.startsWith('qr_goal_lapsed:')) {
    return kind == 'lock'
        ? 'The merging is done, but no block took your lock, and none can any more. Nothing was locked. Your merged coins are ready: press Lock again.'
        : 'The merging is done, but no block took your send, and none can any more. Nothing of it went. Your merged coins are ready: send it again from the Send form.';
  }
  if (reason.startsWith('qr_goal_failed:')) {
    return kind == 'lock'
        ? 'The merging is done, but your lock was not handed in (${qrHandInWhy(rest)}). Nothing was locked. Your merged coins are ready: press Lock again.'
        : 'The merging is done, but your send was not handed in (${qrHandInWhy(rest)}). Nothing of it went. Your merged coins are ready: send it again from the Send form.';
  }
  if (reason.startsWith('qr_merge_failed:')) {
    final why = reason.substring('qr_merge_failed:'.length);
    if (qrMayHaveLanded(QrError(why))) {
      final one = why == qrHandInRefused ? 'a node refused one merge, which may still land all the same' : 'for one merge ${qrHandInWhy(why)}, so it may still land';
      return 'The merging stopped: $one. A merge pays nothing out, so nothing but its levy can leave the wallet; what you asked for was not sent or locked.';
    }
    if (why == QrWalletController._mergeLandedWhy) {
      return 'The merging stopped: no node said yes to one merge, which a block has taken since. A merge pays nothing out, so nothing but its levy has left the wallet; what you asked for was not sent or locked.';
    }
    return 'The merging stopped: a merge did not go (${qrHandInWhy(why)}). A merge pays nothing out, so nothing has left the wallet; what you asked for was not sent or locked.';
  }
  return 'The merging stopped ($reason). Check History before you send or lock again.';
}
