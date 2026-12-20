// What waits for a block, read from the followed node (Owner order C-1275). Once a sync tick,
// after the follow and on the same link, the wallet asks the node for what its open mempool holds
// (sentinel/src/wallet_service.js getWaiting):
//
//   getWaiting {}   -> waiting { tip, items } for each page, then waitingEnd { tip, count }
//
// The request names nothing of the wallet, and the node answers the same to every wallet: the
// transactions best rate first, each in the wire form a block body carries it in with its proof
// dropped ({ kind, core, cts }), within what one fresh block holds. The wallet trial-decrypts
// every note there as it reads a block (qr_wallet_ledger.dart addBlock: the delivery keys its
// private codes name, a note counts only when it is the very note the commitment names, with the
// rho the transaction gives it), off the UI isolate, and keeps what it finds for itself as
// [QrIncomingWaiting] (qr_incoming_waiting.dart): wallet memory, no note of the ledger, no figure.
// A transaction that spends a note of this wallet, or that the wallet handed in itself, is its own
// send and no payment in (its change is the pending-change line, qr_pending_change.dart). Each
// transaction is opened once: what an earlier tick opened is kept while the node still lists it.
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

// The most ciphertexts one item carries (wallet_service.js ITEM_CTS_MAX).
const int _ctsMax = 64;

Uint8List qrWalletGetWaiting() => qrWireEncode({'t': QrWaitingMsg.getWaiting});

/// What a node's open mempool holds, as it answered: its tip when asked, and the items.
class QrWaitingAnswer {
  const QrWaitingAnswer(this.tip, this.items);
  final int tip;
  final List<Map<String, Object?>> items;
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

// One item as a waiting page carries it: a kind, a core, its whole ciphertexts, and no proof.
Map<String, Object?> _item(Object? raw) {
  final item = _shaped(raw, ['core', 'cts', 'kind']);
  final kind = item['kind'], core = item['core'], cts = item['cts'];
  if (kind is! int || kind < 0 || kind > 255 || core is! Uint8List || cts is! List || cts.isEmpty || cts.length > _ctsMax) _wrong();
  if (cts.any((c) => c is! Uint8List || c.length != qrDeliveryCtBytes)) _wrong();
  return item;
}

/// Reads the frames of one getWaiting answer, strictly: pages of the one tip, each with at least
/// one item, then the end with that tip and the count of what came; no more than
/// [qrWaitingMaxItems]. Anything else is qr_wallet_answer.
class QrWaitingReader {
  int? _tip;
  final List<Map<String, Object?>> _items = [];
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
      for (final raw in items) {
        _items.add(_item(raw));
      }
      return null;
    }
    if (v['t'] == QrWaitingMsg.waitingEnd) {
      final r = _shaped(v, ['count', 't', 'tip']);
      final tip = tipOf(r['tip']);
      if (r['count'] != _items.length) _wrong();
      _done = true;
      return QrWaitingAnswer(tip, List.unmodifiable(_items));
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

/// What the wallet read of one waiting transaction: the digest that names it, the note nullifiers
/// it spends, and the notes it makes for this wallet (none for a transaction to someone else).
class QrWaitingSeen {
  const QrWaitingSeen(this.digest, this.spent, this.notes);
  final Uint8List digest;
  final List<Uint8List> spent;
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

/// Open each item of `job` as the ledger opens a block's notes; null for an item that is no
/// transaction the chain reads (it is shown nothing).
List<QrWaitingSeen?> qrScanWaiting(QrWaitingJob job) {
  final out = <QrWaitingSeen?>[];
  for (final item in job.items) {
    try {
      final notes = qrPrunedTxNotes([item]).single;
      final spends = qrPrunedTxSpends([item]).single;
      if (spends.rhos.length != notes.length) throw QrError('qr_ledger_rhos');
      final digest = qrItemDigest(item, job.book);
      final opened = <QrWaitingOpened>[];
      for (var k = 0; k < notes.length; k++) {
        for (final keys in job.delivery) {
          final got = qrOpenNote(keys, notes[k].ct);
          if (got == null) continue;
          if (!qrNoteCounts(notes[k].cm, value: got.value, asset: got.asset, addr: qrOwnerTag(job.nk, got.d), rho: spends.rhos[k], r: got.r)) continue;
          opened.add(QrWaitingOpened(notes[k].cm, got.value, got.asset, got.memo));
          break;
        }
      }
      out.add(QrWaitingSeen(digest, spends.spent, opened));
    } on QrError {
      out.add(null);
    }
  }
  return out;
}

/// Runs a tick's trial decryption: off the UI isolate unless a test names its own.
typedef QrWaitingRun = Future<List<QrWaitingSeen?>> Function(QrWaitingJob job);

/// The default: a short-lived isolate that holds only the job.
Future<List<QrWaitingSeen?>> qrWaitingOffUi(QrWaitingJob job) => Isolate.run(() => qrScanWaiting(job), debugName: 'waiting-scan');

/// What one tick did: whether the node was asked, whether its answer failed (the link is then
/// dialled again; nothing is held against the node, for no figure rests on it), and whether what
/// waits changed.
class QrIncomingTick {
  const QrIncomingTick({required this.asked, required this.failed, required this.changed});
  final bool asked;
  final bool failed;
  final bool changed;
}

// An item's place in what was opened: its core and the start of each ciphertext (the sender's
// key share). The digest itself is made off the UI isolate.
String _key(Map<String, Object?> item) {
  final b = StringBuffer('${item['kind']}.')..write(qrHexOf(item['core'] as Uint8List));
  for (final c in (item['cts'] as List).cast<Uint8List>()) {
    b
      ..write('.')
      ..write(qrHexOf(Uint8List.sublistView(c, 0, 32)));
  }
  return b.toString();
}

/// The payments in that wait for a block in the followed node's open mempool, as the last tick
/// read them. One tick a sync round (QrWalletController round), on the link the follow used.
class QrIncomingPoll {
  QrIncomingPoll({QrWaitingRun? run}) : _run = run ?? qrWaitingOffUi;
  final QrWaitingRun _run;

  List<QrIncomingWaiting> _waiting = const [];
  final Map<String, QrWaitingSeen?> _seen = {};
  String _slots = '';
  // The delivery keys of each slot, made once (as the ledger keeps its own), wiped on clear.
  final Map<int, QrDeliveryKeys> _delivery = {};
  bool _busy = false;

  /// The node's tip when it last answered, or null.
  int? tip;

  /// How many times a node was asked.
  int asks = 0;

  /// How many transactions were trial-decrypted: each once while it waits.
  int opened = 0;

  /// Why the last tick found nothing to show, or null.
  String? fault;

  /// What the last answer held for this wallet, landed or not.
  List<QrIncomingWaiting> get all => _waiting;

  /// What of it no block read into `ledger` holds yet (qrIncomingVisible): what the Continuum
  /// line and the History rows show.
  List<QrIncomingWaiting> visible(QrWalletLedger ledger) => qrIncomingVisible(ledger, _waiting);

  /// Forget everything: the wallet locks, or follows another chain.
  void clear() {
    _waiting = const [];
    _seen.clear();
    _slots = '';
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

  /// Ask `source` (the node the follow used) what waits, and read it for this wallet. `own`: the
  /// digests of the transactions this wallet handed in (QrWalletController.handedTxs).
  Future<QrIncomingTick> tick(QrWalletLedger ledger, Object? source, {Iterable<Uint8List> own = const []}) async {
    final book = ledger.book;
    if (_busy) return const QrIncomingTick(asked: false, failed: false, changed: false);
    if (source is! QrWaitingSource || book == null) {
      fault = source is QrWaitingSource ? 'no_book' : null;
      return QrIncomingTick(asked: false, failed: false, changed: _set(const []));
    }
    _busy = true;
    try {
      final QrWaitingAnswer answer;
      try {
        asks += 1;
        answer = await source.waiting();
      } catch (e) {
        fault = e is QrError ? e.reason : 'waiting_node';
        return QrIncomingTick(asked: true, failed: true, changed: _set(const []));
      }
      final height = ledger.height;
      final slots = ledger.codes.scanSlots(height + 1);
      final slotKey = slots.join(',');
      if (slotKey != _slots) {
        _seen.clear();
        _slots = slotKey;
      }
      final keys = [for (final item in answer.items) _key(item)];
      final fresh = <int>[];
      final asking = <String>{};
      for (var i = 0; i < keys.length; i++) {
        if (!_seen.containsKey(keys[i]) && asking.add(keys[i])) fresh.add(i);
      }
      if (fresh.isNotEmpty) {
        final List<QrWaitingSeen?> got;
        try {
          final delivery = [for (final s in slots) _delivery.putIfAbsent(s, () => qrDeliveryKeys(ledger.keys.seed, s))];
          got = await _run(QrWaitingJob(delivery: delivery, nk: ledger.keys.nk, book: book, items: [for (final i in fresh) answer.items[i]]));
          if (got.length != fresh.length) throw QrError('qr_waiting_scan');
          opened += fresh.length;
        } catch (e) {
          // The wallet's own work failed: nothing is shown, and the node is not at fault.
          fault = e is QrError ? e.reason : 'waiting_scan';
          return QrIncomingTick(asked: true, failed: false, changed: _set(const []));
        }
        for (var k = 0; k < fresh.length; k++) {
          _seen[keys[fresh[k]]] = got[k];
        }
      }
      final listed = keys.toSet();
      _seen.removeWhere((k, _) => !listed.contains(k));
      // The wallet's own sends: they spend a note of this wallet, or the wallet handed them in.
      final mine = {for (final n in ledger.notes) qrHexOf(n.nf)};
      final handed = {for (final d in own) qrHexOf(d)};
      final first = {for (final w in _waiting) qrHexOf(w.cm): w.seenAt};
      final next = <QrIncomingWaiting>[];
      final cms = <String>{};
      for (final k in keys) {
        final s = _seen[k];
        if (s == null || s.notes.isEmpty) continue;
        if (handed.contains(qrHexOf(s.digest)) || s.spent.any((nf) => mine.contains(qrHexOf(nf)))) continue;
        for (final n in s.notes) {
          final cm = qrHexOf(n.cm);
          if (!cms.add(cm)) continue;
          next.add(QrIncomingWaiting(amount: n.value, asset: n.asset, digest: s.digest, cm: n.cm, memo: n.memo, seenAt: first[cm] ?? height));
        }
      }
      tip = answer.tip;
      fault = null;
      return QrIncomingTick(asked: true, failed: false, changed: _set(next));
    } finally {
      _busy = false;
    }
  }
}
