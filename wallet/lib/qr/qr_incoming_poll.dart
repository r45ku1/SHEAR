// What waits for a block, read from the followed node (Owner order C-1275). Once a sync round,
// after the follow, the wallet asks the node for what its open mempool holds, on a link of its own
// to that node (sentinel/src/wallet_service.js getWaiting):
//
//   getWaiting {}   -> waiting { tip, items } for each page, then waitingEnd { tip, count, gone }
//
// The request names nothing of the wallet. The node lists the transactions best rate first, each
// in the wire form a block body carries it in with its proof dropped ({ kind, core, cts }), within
// what one fresh block holds; on one link it sends each transaction once (PROT P2-1): an answer
// holds only what that link was not sent yet, and its end names (`gone`, their digests) what the
// link was sent that is listed no more. Asked again with nothing changed, the node sends the end
// alone, one short frame. Two links of the same asks get the same bytes; a link dialled again
// starts from nothing and is sent all of it. The wallet keeps its view of the link to match
// ([QrIncomingPoll]): what was opened stays opened while it is listed (and is opened again here,
// from the bytes the view keeps, when the scan slots change: no network event), and a link that breaks the
// rule (a transaction sent twice, a digest named gone it never sent, more than a fresh block
// holds) is lying: nothing is shown and the link is dialled again.
//
// The wallet trial-decrypts every note of what is new as it reads a block (qr_wallet_ledger.dart
// addBlock: the delivery keys its private codes name, a note counts only when it is the very note
// the commitment names, with the rho the transaction gives it), off the UI isolate, where the
// digest that names each transaction is made too; and keeps what it finds for itself as
// [QrIncomingWaiting] (qr_incoming_waiting.dart): wallet memory, no note of the ledger, no figure.
// The work on the UI isolate is one step for each transaction new or gone: none in a round with
// nothing new. A transaction that is the wallet's own is no payment in: one that spends a note of
// this wallet (a send; its change is the pending-change line, qr_pending_change.dart), one the
// wallet handed in itself (QrWalletController.handedTxs: a send, a lock transaction, a Reserve
// action, a mined claim), and, for another device of the same seed that has no record of the
// hand-in, a Reserve action of one of the seed's own locks (it shows that lock's nullifier) or a
// mined claim of the seed's own credit (it shows the claim nullifier of a share the wallet holds).
// A mined claim of credit whose shares file this device never read cannot be told from a miner's
// claim paid to this wallet: nothing in it names whose credit it is but that file's secrets.
import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'qr_block.dart';
import 'qr_incoming_waiting.dart';
import 'qr_keys.dart';
import 'qr_note_seal.dart' show QrDeliveryKeys, qrDeliveryKeys, qrOpenNote;
import 'qr_scan.dart' show qrNoteCounts;
import 'qr_suite.dart';
import 'qr_wallet_ledger.dart';
import 'qr_wire.dart';

/// The kinds of message (wallet_service.js WALLET_MSG).
abstract final class QrWaitingMsg {
  static const int getWaiting = 10;
  static const int waiting = 11;
  static const int waitingEnd = 12;
}

/// The most transactions one answer lists: as many as a fresh block's list may name
/// (block.js MAX_NEXT_ITEMS: a fresh block's bytes over one delivery ciphertext).
const int qrWaitingMaxItems = (48 * 1024 * 1024) ~/ qrDeliveryCtBytes;

/// The most bytes of cores and ciphertexts that what one link lists may come to, at any time and
/// so in any one answer: a fresh block's bytes (params.js MAX_FRESH_BLOCK_BYTES = 48 MiB =
/// 50,331,648 bytes). An honest node lists transactions whose block bytes sum to at most that
/// (wallet_service.js WALLET_WAITING.bytes), and a transaction's block bytes are its core, its
/// ciphertexts and its proof (ledger.js blockBytes: txBytes, lockTxBytes, batchBytes,
/// claimTxBytes, reserveTxBytes), so its core and ciphertexts alone are less: what an honest node
/// lists on a link is within this bound. The smallest item the chain has is a Reserve action of
/// 359 + 4,873 = 5,232 bytes, so no more than 9,620 items fit and the item bound above is never
/// the one reached first. While one answer is read the wallet holds the new items' bytes (at most
/// this) and a copy for the trial decryption. What it keeps after, for each item the link still
/// lists, is its kind, core and ciphertexts, a copy of their own (PA P2-1, round 2: so that a change
/// of the scan slots opens them again here and asks the node nothing): at most this bound in all,
/// 48 MiB, with a small map for each of at most [qrWaitingMaxItems] items, and nothing once the
/// node names an item gone, the link is let go, or the wallet locks.
const int qrWaitingMaxBytes = 48 * 1024 * 1024;

// A batch holds 2 to 8 spends (crypto/qr/batch.js QBATCH_MIN, QBATCH_MAX).
const int _batchMin = 2;
const int _batchMax = 8;

// The ciphertexts an item of `kind` whose core is `core` bytes carries, or null when no item of the
// chain has that kind with that core: a spend and a lock transaction 2, a claim and a Reserve
// action 1, a batch of n spends 2n (at most 16). Each core is exactly its kind's (block.js
// blockBody, tx.js QTX_CORE_LEN, lock.js QLOCK_CORE_LEN, dins.js QCLAIM_CORE_LEN, reserve_tx.js
// QRESERVE_CORE_LEN).
int? _ctsOf(int kind, int core) {
  switch (kind) {
    case qrKindSpend:
      return core == qrTxCoreLen ? 2 : null;
    case qrKindLock:
      return core == qrLockCoreLen ? 2 : null;
    case qrKindClaim:
      return core == qrClaimCoreLen ? 1 : null;
    case qrKindReserve:
      return core == qrReserveCoreLen ? 1 : null;
    case qrKindBatch:
      final n = core ~/ qrTxCoreLen;
      return core % qrTxCoreLen == 0 && n >= _batchMin && n <= _batchMax ? 2 * n : null;
    default:
      return null;
  }
}

Uint8List qrWalletGetWaiting() => qrWireEncode({'t': QrWaitingMsg.getWaiting});

/// What a node's open mempool holds that the link was not sent yet, as it answered: its tip when
/// asked, the items, and the digests of what it sent the link before that is listed no more.
class QrWaitingAnswer {
  const QrWaitingAnswer(this.tip, this.items, {this.gone = const []});
  final int tip;
  final List<Map<String, Object?>> items;
  final List<Uint8List> gone;
}

/// A node that lists what waits for a block: a QrWalletSession, or a test's own.
abstract interface class QrWaitingSource {
  Future<QrWaitingAnswer> waiting();
}

Never _wrong() => throw QrError('qr_wallet_answer');

Map<String, Object?> _shaped(Object? v, List<String> keys) {
  if (v is! Map<String, Object?>) _wrong();
  final got = v.keys.toList()..sort();
  final want = [...keys]..sort();
  if (got.length != want.length) _wrong();
  for (var i = 0; i < got.length; i++) {
    if (got[i] != want[i]) _wrong();
  }
  return v;
}

// The bytes an item's core and ciphertexts come to, once it is read as [_item] reads it.
int _bytesOf(Map<String, Object?> item) => (item['core'] as Uint8List).length + (item['cts'] as List).length * qrDeliveryCtBytes;

// One item as a waiting page carries it: a kind of the chain, a core exactly that kind's, as many
// whole ciphertexts as the kind carries, and no proof.
Map<String, Object?> _item(Object? raw) {
  final item = _shaped(raw, ['core', 'cts', 'kind']);
  final kind = item['kind'], core = item['core'], cts = item['cts'];
  if (kind is! int || core is! Uint8List || cts is! List) _wrong();
  final count = _ctsOf(kind, core.length);
  if (count == null || cts.length != count) _wrong();
  if (cts.any((c) => c is! Uint8List || c.length != qrDeliveryCtBytes)) _wrong();
  return item;
}

/// Reads the frames of one getWaiting answer, strictly: pages of the one tip, each with at least
/// one item the chain could hold, then the end with that tip, the count of what came and the
/// digests of what is gone (whole, each once); no more than [qrWaitingMaxItems] items and
/// [qrWaitingMaxBytes] bytes, a page that would go past them refused before it is kept. Anything
/// else is qr_wallet_answer.
class QrWaitingReader {
  int? _tip;
  final List<Map<String, Object?>> _items = [];
  int _bytes = 0;
  bool _done = false;

  /// The answer once its end is read; null while pages come.
  QrWaitingAnswer? take(Uint8List frame) {
    if (_done) _wrong();
    final Object? v;
    try {
      v = qrWireDecode(frame);
    } on QrError {
      _wrong();
    }
    if (v is! Map<String, Object?>) _wrong();
    int tipOf(Object? t) {
      if (t is! int || t < 0 || (_tip != null && t != _tip)) _wrong();
      return _tip = t;
    }

    if (v['t'] == QrWaitingMsg.waiting) {
      final r = _shaped(v, ['items', 't', 'tip']);
      tipOf(r['tip']);
      final items = r['items'];
      if (items is! List || items.isEmpty || _items.length + items.length > qrWaitingMaxItems) _wrong();
      final page = <Map<String, Object?>>[];
      var bytes = _bytes;
      for (final raw in items) {
        final item = _item(raw);
        bytes += _bytesOf(item);
        if (bytes > qrWaitingMaxBytes) _wrong();
        page.add(item);
      }
      _items.addAll(page);
      _bytes = bytes;
      return null;
    }
    if (v['t'] == QrWaitingMsg.waitingEnd) {
      final r = _shaped(v, ['count', 'gone', 't', 'tip']);
      final tip = tipOf(r['tip']);
      if (r['count'] != _items.length) _wrong();
      final gone = r['gone'];
      if (gone is! List || gone.length > qrWaitingMaxItems) _wrong();
      final named = <String>{};
      for (final g in gone) {
        // Each whole, and each once (latin1 of the bytes: no hex made here).
        if (g is! Uint8List || g.length != qrDigestLen || !named.add(String.fromCharCodes(g))) _wrong();
      }
      _done = true;
      return QrWaitingAnswer(tip, List.unmodifiable(_items), gone: List.unmodifiable(gone.cast<Uint8List>()));
    }
    _wrong();
  }
}

/// A note of this wallet that one waiting transaction makes, as trial decryption opened it.
class QrWaitingOpened {
  const QrWaitingOpened(this.cm, this.value, this.asset, this.memo);
  final Uint8List cm;
  final BigInt value;
  final Uint8List asset;
  final Uint8List memo;
}

/// What the wallet read of one waiting transaction: the digest that names it (and its hex, the
/// key of the poll's view, made where the digest is made), its item kind, the note nullifiers it
/// spends, the other nullifiers it shows (a Reserve action's lock nullifier; a claim's claim
/// nullifiers, one a slot), and the notes it makes for this wallet (none for a transaction to
/// someone else, or one the chain could not read).
class QrWaitingSeen {
  QrWaitingSeen(this.digest, this.spent, this.notes, {String? key, this.kind = -1, this.marks = const []}) : key = key ?? qrHexOf(digest);
  final Uint8List digest;
  final String key;
  final int kind;
  final List<Uint8List> spent;
  final List<Uint8List> marks;
  final List<QrWaitingOpened> notes;
}

/// The work of one tick, sent off the UI isolate: the delivery keys of the slots the wallet's
/// private codes name for the next block, in the ledger's order, and its nullifier key (the
/// owner tag a note must name is made from it), the network's book and the items to open. Not
/// the seed: nothing that can spend goes to the other isolate.
class QrWaitingJob {
  const QrWaitingJob({required this.delivery, required this.nk, required this.book, required this.items});
  final List<QrDeliveryKeys> delivery;
  final Uint8List nk;
  final Uint8List book;
  final List<Map<String, Object?>> items;
}

/// Open each item of `job` as the ledger opens a block's notes, and name it by its digest. An item
/// whose notes the chain would not read is named and shows nothing; null for one that cannot be
/// named (no item the chain could hold: the node lied).
List<QrWaitingSeen?> qrScanWaiting(QrWaitingJob job) {
  final out = <QrWaitingSeen?>[];
  for (final item in job.items) {
    final Uint8List digest;
    try {
      digest = qrItemDigest(item, job.book);
    } on QrError {
      out.add(null);
      continue;
    }
    var spent = const <Uint8List>[];
    var marks = const <Uint8List>[];
    final opened = <QrWaitingOpened>[];
    try {
      final notes = qrPrunedTxNotes([item]).single;
      final spends = qrPrunedTxSpends([item]).single;
      if (spends.rhos.length != notes.length) throw QrError('qr_ledger_rhos');
      spent = spends.spent;
      final core = item['core'] as Uint8List;
      if (item['kind'] == qrKindReserve) {
        // The lock nullifier: the third digest of a Reserve core (block.js, reserve_tx.js).
        marks = [Uint8List.fromList(Uint8List.sublistView(core, 4 + 2 * qrDigestLen, 4 + 3 * qrDigestLen))];
      } else if (item['kind'] == qrKindClaim) {
        marks = qrPrunedClaimNullifiers([item]);
      }
      for (var k = 0; k < notes.length; k++) {
        for (final keys in job.delivery) {
          final got = qrOpenNote(keys, notes[k].ct);
          if (got == null) continue;
          if (!qrNoteCounts(notes[k].cm, value: got.value, asset: got.asset, addr: qrOwnerTag(job.nk, got.d), rho: spends.rhos[k], r: got.r)) continue;
          opened.add(QrWaitingOpened(notes[k].cm, got.value, got.asset, got.memo));
          break;
        }
      }
    } on QrError {
      // No transaction the chain reads: it shows nothing, and is still named for its link.
      spent = const [];
      marks = const [];
      opened.clear();
    }
    out.add(QrWaitingSeen(digest, spent, opened, key: qrHexOf(digest), kind: item['kind'] as int, marks: marks));
  }
  return out;
}

/// Runs a tick's trial decryption: off the UI isolate unless a test names its own.
typedef QrWaitingRun = Future<List<QrWaitingSeen?>> Function(QrWaitingJob job);

/// The default: a short-lived isolate that holds only the job.
Future<List<QrWaitingSeen?>> qrWaitingOffUi(QrWaitingJob job) => Isolate.run(() => qrScanWaiting(job), debugName: 'waiting-scan');

/// What one tick did: whether the node was asked, whether the link must be dialled again (its
/// answer failed, lied or came too late, or the wallet's own reading of it failed: what the
/// wallet holds of the link is then out of step with what the link was sent; nothing is held
/// against the node, for no figure rests on it), and whether what waits changed.
class QrIncomingTick {
  const QrIncomingTick({required this.asked, required this.failed, required this.changed});
  final bool asked;
  final bool failed;
  final bool changed;
}

// One transaction the link was sent and still lists: what the wallet read of it, its bytes, and
// the item as it was sent (its own copy of the kind, core and ciphertexts: no page is held for
// it), so that a change of the scan slots opens it again here and asks the node nothing (PA P2-1,
// round 2).
class _Held {
  const _Held(this.seen, this.bytes, this.item);
  final QrWaitingSeen seen;
  final int bytes;
  final Map<String, Object?> item;
}

// The kind, core and ciphertexts of an item as a waiting page carries it (as [_item] read it), in
// bytes of their own.
Map<String, Object?> _kept(Map<String, Object?> item) => <String, Object?>{
      'kind': item['kind'],
      'core': Uint8List.fromList(item['core'] as Uint8List),
      'cts': [for (final c in item['cts'] as List) Uint8List.fromList(c as Uint8List)],
    };

/// The payments in that wait for a block in the followed node's open mempool, as the last tick
/// read them. One tick a sync round (QrWalletController round), on the link it asks on.
class QrIncomingPoll {
  QrIncomingPoll({QrWaitingRun? run}) : _run = run ?? qrWaitingOffUi;
  final QrWaitingRun _run;

  List<QrIncomingWaiting> _waiting = const [];

  // The link the view is of, and the link last found lying (it is not asked again).
  Object? _link;
  Object? _broken;
  // What the link was sent and still lists, by digest (hex), in the order sent; and their bytes.
  final Map<String, _Held> _view = {};
  int _viewBytes = 0;
  // Those of [_view] that make a note for this wallet.
  final Map<String, QrWaitingSeen> _forMe = {};
  String _slots = '';
  // Bumped when the view is let go: an answer to an ask made before is not taken in.
  int _gen = 0;
  // The delivery keys of each slot, made once (as the ledger keeps its own), wiped on clear.
  final Map<int, QrDeliveryKeys> _delivery = {};
  bool _busy = false;

  /// The node's tip when it last answered, or null.
  int? tip;

  /// How many times a node was asked.
  int asks = 0;

  /// How many transactions were trial-decrypted: each once while its link lists it.
  int opened = 0;

  /// The steps the last tick took on the UI isolate: one for each transaction new or gone.
  int uiItems = 0;

  /// Why the last tick found nothing to show, or null.
  String? fault;

  /// What the last answer held for this wallet, landed or not.
  List<QrIncomingWaiting> get all => _waiting;

  /// What of it no block read into `ledger` holds yet (qrIncomingVisible): what the Continuum
  /// line and the History rows show.
  List<QrIncomingWaiting> visible(QrWalletLedger ledger) => qrIncomingVisible(ledger, _waiting);

  void _letGo() {
    _view.clear();
    _viewBytes = 0;
    _forMe.clear();
    _slots = '';
    _link = null;
    _gen += 1;
  }

  /// Forget everything: the wallet locks, or follows another chain.
  void clear() {
    _letGo();
    _broken = null;
    _waiting = const [];
    for (final k in _delivery.values) {
      k.wipe();
    }
    _delivery.clear();
    tip = null;
  }

  bool _set(List<QrIncomingWaiting> next) {
    String sig(List<QrIncomingWaiting> l) => [for (final w in l) '${qrHexOf(w.digest)}.${qrHexOf(w.cm)}'].join(',');
    final changed = sig(next) != sig(_waiting);
    _waiting = List.unmodifiable(next);
    return changed;
  }

  /// The link could not be asked (it could not be dialled): nothing of it is kept or shown, and
  /// the next round dials again.
  QrIncomingTick drop(String reason) {
    _letGo();
    fault = reason;
    return QrIncomingTick(asked: false, failed: true, changed: _set(const []));
  }

  // The link is to be dialled again: nothing of it is kept or shown.
  QrIncomingTick _broke(Object source, String reason) {
    _letGo();
    _broken = source;
    fault = reason;
    return QrIncomingTick(asked: true, failed: true, changed: _set(const []));
  }

  static const QrIncomingTick _stale = QrIncomingTick(asked: true, failed: false, changed: false);

  /// Ask `source` (a link to the node the follow used) what waits, and read it for this wallet.
  /// `own`: the digests of the transactions this wallet handed in (QrWalletController.handedTxs).
  /// `timeout`: the most the whole answer may take; past it the link is to be dialled again.
  /// `atTip`: whether `ledger` is the tip's when the answer is here (always, when not given). What
  /// waits is told from the wallet's own by the notes the ledger holds, so an answer that comes
  /// while it is not the tip's is not judged: what the link listed is kept (the link does not send
  /// it again), what is shown stays as it was, and the next ask at the tip judges all of it.
  Future<QrIncomingTick> tick(QrWalletLedger ledger, Object? source,
      {Iterable<Uint8List> own = const [], Duration? timeout, bool Function()? atTip}) async {
    final book = ledger.book;
    if (_busy) return const QrIncomingTick(asked: false, failed: false, changed: false);
    if (source is! QrWaitingSource || book == null) {
      fault = source is QrWaitingSource ? 'no_book' : null;
      // What a link was sent is let go here; that link sends none of it again, so it is out of
      // step from now and is dialled again (one it was never asked on loses nothing).
      final outOfStep = source is QrWaitingSource && identical(source, _link) && _view.isNotEmpty;
      _letGo();
      if (outOfStep) _broken = source;
      return QrIncomingTick(asked: false, failed: outOfStep, changed: _set(const []));
    }
    if (identical(source, _broken)) {
      fault = 'waiting_link';
      return QrIncomingTick(asked: false, failed: true, changed: _set(const []));
    }
    if (!identical(source, _link)) {
      _letGo();
      _link = source;
    }
    final height = ledger.height;
    final slots = ledger.codes.scanSlots(height + 1);
    final slotKey = slots.join(',');
    _busy = true;
    final gen = _gen;
    try {
      if (slotKey != _slots) {
        // The scan slots changed (the wallet's first block is passed; an earlier wallet also
        // changed them when a private code was made or entered): what the link
        // was sent before was opened with other keys, and it is not sent again on this link. It
        // is opened again here, off the UI isolate, from the bytes the view keeps; the link is
        // kept and asked as ever (PA P2-1, round 2: a link closed and dialled again for this would
        // show the node, and any watcher, when this wallet made a private code).
        if (_view.isNotEmpty) {
          final held = _view.values.toList();
          final List<QrWaitingSeen?> again;
          try {
            final delivery = [for (final s in slots) _delivery.putIfAbsent(s, () => qrDeliveryKeys(ledger.keys.seed, s))];
            again = await _run(QrWaitingJob(delivery: delivery, nk: ledger.keys.nk, book: book, items: [for (final h in held) h.item]));
            if (again.length != held.length) throw QrError('qr_waiting_scan');
            for (var i = 0; i < held.length; i++) {
              if (again[i]?.key != held[i].seen.key) throw QrError('qr_waiting_scan');
            }
          } catch (e) {
            if (gen != _gen) return _stale;
            // The wallet's own work failed: the view stays as it was, opened with the slots before,
            // and the next tick opens it again. Nothing goes to the node for it.
            fault = e is QrError ? e.reason : 'waiting_scan';
            return const QrIncomingTick(asked: false, failed: false, changed: false);
          }
          if (gen != _gen) return _stale;
          _forMe.clear();
          for (var i = 0; i < held.length; i++) {
            final s = again[i]!;
            _view[s.key] = _Held(s, held[i].bytes, held[i].item);
            if (s.notes.isNotEmpty) _forMe[s.key] = s;
          }
          opened += held.length;
        }
        _slots = slotKey;
      }
      final QrWaitingAnswer answer;
      try {
        asks += 1;
        final asked = source.waiting();
        answer = await (timeout == null ? asked : asked.timeout(timeout));
      } catch (e) {
        if (gen != _gen) return _stale;
        return _broke(source, e is TimeoutException ? 'waiting_timeout' : e is QrError ? e.reason : 'waiting_node');
      }
      if (gen != _gen) return _stale;
      uiItems = 0;
      final steps = answer.gone.length + answer.items.length;
      // What is gone is what the link was sent and still listed, each once (the reader saw to that).
      final gone = <String>[];
      var bytes = _viewBytes;
      for (final g in answer.gone) {
        final k = qrHexOf(g);
        final held = _view[k];
        if (held == null) return _broke(source, 'qr_wallet_answer');
        gone.add(k);
        bytes -= held.bytes;
      }
      final sizes = [for (final item in answer.items) _bytesOf(item)];
      for (final n in sizes) {
        bytes += n;
      }
      if (_view.length - gone.length + answer.items.length > qrWaitingMaxItems || bytes > qrWaitingMaxBytes) return _broke(source, 'qr_wallet_answer');
      var got = const <QrWaitingSeen?>[];
      if (answer.items.isNotEmpty) {
        try {
          final delivery = [for (final s in slots) _delivery.putIfAbsent(s, () => qrDeliveryKeys(ledger.keys.seed, s))];
          got = await _run(QrWaitingJob(delivery: delivery, nk: ledger.keys.nk, book: book, items: answer.items));
          if (got.length != answer.items.length) throw QrError('qr_waiting_scan');
        } catch (e) {
          if (gen != _gen) return _stale;
          // The wallet's own work failed: the node is not at fault, but the link is not sent these
          // again, so it is dialled again.
          return _broke(source, e is QrError ? e.reason : 'waiting_scan');
        }
        if (gen != _gen) return _stale;
        opened += answer.items.length;
      }
      // Each new one is new to the link: not held, not named gone in this answer, not twice.
      final fresh = <String>{};
      final goneSet = gone.toSet();
      for (final s in got) {
        if (s == null || _view.containsKey(s.key) || goneSet.contains(s.key) || !fresh.add(s.key)) return _broke(source, 'qr_wallet_answer');
      }
      for (final k in gone) {
        _viewBytes -= _view.remove(k)!.bytes;
        _forMe.remove(k);
      }
      for (var i = 0; i < got.length; i++) {
        final s = got[i]!;
        _view[s.key] = _Held(s, sizes[i], _kept(answer.items[i]));
        _viewBytes += sizes[i];
        if (s.notes.isNotEmpty) _forMe[s.key] = s;
      }
      uiItems = steps;
      tip = answer.tip;
      fault = null;
      if (atTip != null && !atTip()) return const QrIncomingTick(asked: true, failed: false, changed: false);
      return QrIncomingTick(asked: true, failed: false, changed: _set(_shown(ledger, own, height)));
    } finally {
      _busy = false;
    }
  }

  // What of the view makes a note for this wallet and is no transaction of its own.
  List<QrIncomingWaiting> _shown(QrWalletLedger ledger, Iterable<Uint8List> own, int height) {
    if (_forMe.isEmpty) return const [];
    final handed = {for (final d in own) qrHexOf(d)};
    // The nullifiers that name the wallet's own: its notes, its live locks, the claim nullifiers of
    // the shares it holds (made only when a claim that opens to it waits).
    final mine = {for (final n in ledger.notes) qrHexOf(n.nf), for (final l in ledger.locks.live) qrHexOf(l.nf)};
    var claimsRead = false;
    void readClaims() {
      if (claimsRead) return;
      claimsRead = true;
      final cks = qrClaimKeySecret(ledger.keys.sk);
      for (final share in ledger.claimableShares) {
        final secret = ledger.shareSecret(share.commitment);
        if (secret != null) mine.add(qrHexOf(qrClaimNullifier(cks, secret)));
      }
    }

    final first = {for (final w in _waiting) qrHexOf(w.cm): w.seenAt};
    final next = <QrIncomingWaiting>[];
    final cms = <String>{};
    for (final s in _forMe.values) {
      if (handed.contains(s.key) || s.spent.any((nf) => mine.contains(qrHexOf(nf)))) continue;
      if (s.marks.isNotEmpty) {
        if (s.kind == qrKindClaim) readClaims();
        if (s.marks.any((nf) => mine.contains(qrHexOf(nf)))) continue;
      }
      for (final n in s.notes) {
        final cm = qrHexOf(n.cm);
        if (!cms.add(cm)) continue;
        next.add(QrIncomingWaiting(amount: n.value, asset: n.asset, digest: s.digest, cm: n.cm, memo: n.memo, seenAt: first[cm] ?? height));
      }
    }
    return next;
  }
}
