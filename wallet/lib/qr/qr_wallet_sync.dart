// The wallet follows a node (PL-7 B). It reads from the best placed node: one on its own machine
// first (that node checked the work itself, so it is trusted), else the one that answers soonest.
// Range by range, it checks the node's headers onto the chain it holds (link, time and bits on
// every header; work on all of them or a secret 1-in-32 sample plus the last 32 below the tip,
// qr_header_check.dart), then reads those blocks into its ledger (qr_wallet_ledger.dart), to the
// node's tip.
//
// When the node's chain leaves the wallet's below its tip, the wallet goes over only to a branch
// whose checked headers have more work than its own above the fork, and no deeper than a node
// goes back (node.js REORG_MAX_DEPTH): back to a saved state at or below the fork, the blocks the
// two chains share read again, then the branch. Until the branch it has read is heavier than what
// it left, any failure puts it back exactly as it was. A node that fails or lies ends the follow
// with a reason; what was read before stays.
import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'qr_block.dart';
import 'qr_header_check.dart';
import 'qr_keys.dart';
import 'qr_private_codes.dart';
import 'qr_reserve.dart';
import 'qr_state_text.dart';
import 'qr_suite.dart';
import 'qr_wallet_client.dart';
import 'qr_wallet_ledger.dart';

/// How far below its tip a wallet goes back for a heavier branch: as far as a node does
/// (node.js REORG_MAX_DEPTH = PROOF_PRUNE_DEPTH).
const int qrReorgMaxDepth = 1000;

/// What a follow did: its height after, on a move to another branch the height both share, and how far
/// the work of the node's headers is known to be good.
class QrSyncResult {
  const QrSyncResult._(this.ok, this.reason, this.height, this.fork, this.worked);
  final bool ok;
  final String? reason;
  final int height;
  final int? fork;

  /// The highest header above the wallet's own chain that the node served in this follow, on a chain
  /// to go over to or read on along, whose work was hashed here and found good, or, from a node on the
  /// user's own machine (it checked the work itself), that passed every other check; 0 when none.
  /// It is said however the follow ended: a later header may have been refused, and the blocks may not
  /// have been read. None is said of a chain that is not the release checkpoint's.
  final int worked;
}

class _Held {
  const _Held(this.point, this.header, this.work);
  final QrChainPoint point;
  final Uint8List? header;

  /// The work of the chain from genesis up to here.
  final BigInt work;

  // As [QrWalletSync.toJson] has it.
  String textAt(int h) =>
      '{"h":$h,"id":"${qrHexOf(point.id)}","bits":${point.bits},"timeMs":"${point.timeMs}","header":${header == null ? 'null' : '"${qrHexOf(header!)}"'},"work":"$work"}';
}

// The header check asks for a hash the follow has not waited for yet ([QrWalletSync.hashOff]).
class _HashWanted {
  _HashWanted(this.header);
  final Uint8List header;
}

class QrWalletSync {
  QrWalletSync({required this.ledger, required this.genesis, required this.hash, required this.nowMs, this.reorgMaxDepth = qrReorgMaxDepth, this.checkpoint}) {
    if (ledger.height != 0) throw QrError('qr_sync_ledger');
    _held[0] = _Held(genesis, null, BigInt.zero);
    _snaps[0] = ledger.snapshot(light: true);
  }

  QrWalletSync._resumed(this.ledger, this.genesis, this.hash, this.nowMs, this.reorgMaxDepth, this.checkpoint);

  /// The same wallet with this hash and this clock: one opened off the UI isolate gets the app's here. The one
  /// it is made from is not used any more.
  QrWalletSync withHost({required Uint8List? Function(Uint8List header) hash, required BigInt Function() nowMs}) =>
      QrWalletSync._resumed(ledger, genesis, hash, nowMs, reorgMaxDepth, checkpoint)
        .._held.addAll(_held)
        .._snaps.addAll(_snaps)
        .._left = _left
        ..publicAsk = publicAsk;

  /// A wallet as the wallet file holds it ([toJson]), for the wallet of `keys` on the chain of
  /// `genesis`. Refused: another chain, or one whose block at the checkpoint height is not
  /// the checkpoint's (qr_state_chain), a note that is not this wallet's own
  /// (qr_state_note), a path that does not reach the root (qr_state_tree), the genesis note's
  /// holder with a file from before the wallet knew that note (qr_state_genesis), anything else
  /// (qr_state_shape). The wallet then reads the chain again from the start.
  factory QrWalletSync.resume(
    Map<String, dynamic> j, {
    required QrWalletKeys keys,
    required QrChainPoint genesis,
    required Uint8List? Function(Uint8List header) hash,
    required BigInt Function() nowMs,
    int reorgMaxDepth = qrReorgMaxDepth,
    QrReserveNet reserve = qrReserveRegtest,
    QrCheckpoint? checkpoint,
    Uint8List? genesisNote,
    BigInt? genesisValue,
    Uint8List? book,
  }) {
    try {
      if (j['v'] != 1) throw QrError('qr_state_shape');
      if (!_same(qrHexBytes(j['chain'], 48), genesis.id)) throw QrError('qr_state_chain');
      if (j['genesisTimeMs'] != genesis.timeMs.toString()) throw QrError('qr_state_chain');
      final QrPrivateCodes codes;
      try {
        codes = QrPrivateCodes.decode(qrHexBytes(j['codes']));
      } on QrError {
        throw QrError('qr_state_shape');
      }
      // The ledger is made as a new wallet's is (the genesis note known), so it can read the
      // chain again from the start ([startAgain]); the saved state then takes its place.
      final ledger = QrWalletLedger(keys: keys, codes: codes, genesisNote: genesisNote, genesisValue: genesisValue, reserve: reserve, book: book)
        ..restore(QrLedgerSnapshot.fromJson(j['ledger'], keys))
        ..triedFrom(j['tried']);
      final left = _leftFrom(j['left']);
      final ask = j['publicAsk'];
      // The holder of the genesis note holds it in every state (C-1237). A file written before
      // the wallet knew the note has no word on whether it was spent since, so it is not
      // patched: it is refused, and the chain is read again from the start with the note known.
      // A note at height 0 is the note the network pins, and no other; a network with no
      // genesis note has none.
      final atGenesis = ledger.notes.where((n) => n.height == 0).toList();
      if (atGenesis.any((n) => genesisNote == null || !_same(n.cm, genesisNote))) throw QrError('qr_state_note');
      if (genesisNote != null && atGenesis.isEmpty && qrOwnGenesisNote(keys, genesisNote, genesisValue) != null) {
        throw QrError('qr_state_genesis');
      }
      final sync = QrWalletSync._resumed(ledger, genesis, hash, nowMs, reorgMaxDepth, checkpoint);
      final held = j['held'];
      final snaps = j['snaps'];
      if (held is! List || snaps is! Map) throw QrError('qr_state_shape');
      for (final raw in held) {
        if (raw is! Map) throw QrError('qr_state_shape');
        final h = raw['h'], bits = raw['bits'], time = raw['timeMs'], work = raw['work'];
        if (h is! int || h < 0 || h > ledger.height || bits is! int || time is! String || work is! String) throw QrError('qr_state_shape');
        final header = raw['header'] == null ? null : qrHexBytes(raw['header'], qrHeaderLen);
        final id = qrHexBytes(raw['id'], 48);
        if (h == 0 ? (header != null || !_same(id, genesis.id)) : (header == null || !_same(qrHeaderId(header), id))) throw QrError('qr_state_shape');
        final timeMs = BigInt.tryParse(time), sum = BigInt.tryParse(work);
        if (timeMs == null || sum == null || sum.isNegative) throw QrError('qr_state_shape');
        sync._held[h] = _Held(QrChainPoint(id: id, height: h, bits: bits, timeMs: timeMs), header, sum);
      }
      // The chain it holds runs without a gap up to its tip, each header on the one before.
      final heights = sync._held.keys.where((h) => h != 0).toList()..sort();
      if (!sync._held.containsKey(ledger.height) || (heights.isNotEmpty && heights.last != ledger.height)) throw QrError('qr_state_shape');
      for (var i = 1; i < heights.length; i++) {
        final h = heights[i];
        if (heights[i - 1] != h - 1 || !_same(qrDecodeHeader(sync._held[h]!.header!).prev, sync._held[h - 1]!.point.id)) throw QrError('qr_state_shape');
      }
      // A saved chain with another block at the checkpoint height is another chain.
      final pinned = checkpoint == null ? null : sync._held[checkpoint.height];
      if (pinned != null && !_same(pinned.point.id, checkpoint!.id)) throw QrError('qr_state_chain');
      for (final e in snaps.entries) {
        final h = int.tryParse('${e.key}');
        if (h == null || '$h' != e.key || h > ledger.height || h % qrWalletRange != 0) throw QrError('qr_state_shape');
        final snap = QrLedgerSnapshot.fromJson(e.value, keys);
        if (snap.height != h) throw QrError('qr_state_shape');
        // It holds the genesis note as the ledger does: no block delivers that note again. A state
        // without its notes has the ledger's own.
        if (snap.holdsNotes) {
          final zero = snap.notesAtGenesis;
          if (zero.any((n) => genesisNote == null || !_same(n.cm, genesisNote))) throw QrError('qr_state_note');
          if (zero.isEmpty != atGenesis.isEmpty) throw QrError('qr_state_shape');
        }
        // A state to go back to is an earlier block of the chain the ledger holds, kept light
        // (a file that still has one whole is read, and written light from then on).
        final kept = ledger.lightenOwn(snap);
        if (!ledger.holds(kept)) throw QrError('qr_state_shape');
        ledger.proveTrees(kept);
        sync._snaps[h] = kept;
      }
      sync._left = left;
      ledger.keepClaimRuns();
      sync.publicAsk = ask == 1 || ask == 2 || ask == 3 ? ask as int : 0;
      return sync;
    } on QrError catch (e) {
      if (e.reason.startsWith('qr_state_')) rethrow;
      throw QrError('qr_state_shape');
    } catch (_) {
      throw QrError('qr_state_shape');
    }
  }

  /// The wallet file's form of this wallet on the new chain: its private codes, its ledger, the
  /// chain it holds and its saved states.
  Map<String, Object?> toJson() => {
        'v': 1,
        'chain': qrHexOf(genesis.id),
        // A developer chain is its genesis id and its start time: every regtest chain has the same id.
        'genesisTimeMs': genesis.timeMs.toString(),
        'codes': qrHexOf(ledger.codes.encode()),
        // The private code slots tried on every block read (QrWalletLedger.codesWhole). A wallet
        // from before this was kept does not read it, and a file without it is read again.
        if (ledger.triedJson case final tried?) 'tried': tried,
        // While the chain is read again: how far the wallet had read before ([shortOfLeft]).
        if (shortOfLeft) 'left': {'h': _left!.height, 'work': _left!.work.toString()},
        if (publicAsk != 0) 'publicAsk': publicAsk,
        'ledger': ledger.snapshot().toJson(),
        'held': [
          for (final e in _held.entries)
            {
              'h': e.key,
              'id': qrHexOf(e.value.point.id),
              'bits': e.value.point.bits,
              'timeMs': e.value.point.timeMs.toString(),
              'header': e.value.header == null ? null : qrHexOf(e.value.header!),
              'work': e.value.work.toString(),
            },
        ],
        'snaps': {for (final e in _snaps.entries) '${e.key}': e.value.toJson()},
      };

  /// [toJson] with the fields of `more` after it, as pieces of text. The state is taken now, whatever the
  /// wallet reads while the pieces are made.
  Iterable<String> text([Map<String, Object?> more = const {}]) {
    final now = ledger.toWrite(), held = _held.entries.toList(), snaps = _snaps.entries.toList();
    return qrTextObject([
      ('v', '1'),
      ('chain', '"${qrHexOf(genesis.id)}"'),
      ('genesisTimeMs', '"${genesis.timeMs}"'),
      ('codes', '"${qrHexOf(ledger.codes.encode())}"'),
      if (ledger.triedJson case final tried?) ('tried', jsonEncode(tried)),
      if (shortOfLeft) ('left', jsonEncode({'h': _left!.height, 'work': _left!.work.toString()})),
      if (publicAsk != 0) ('publicAsk', '$publicAsk'),
      ('ledger', now.text(ledger.creditTexts)),
      ('held', qrTextList(held.map((e) => e.value.textAt(e.key)))),
      ('snaps', qrTextObject(snaps.map((e) => ('${e.key}', e.value.text())))),
      // Written now: a list in them may be the wallet's own.
      for (final e in more.entries) (e.key, jsonEncode(e.value)),
    ]);
  }

  final QrWalletLedger ledger;
  final QrChainPoint genesis;

  /// ShearHash-v3 of a 128-byte header (shear_v3_ffi.dart shearV3Native).
  final Uint8List? Function(Uint8List header) hash;

  /// The same hash, run off this isolate (qr_hash_off_ui.dart): when set, the follow waits for
  /// each header's hash here and [hash] is not called, so a range of headers does not hold the
  /// screen for the time its hashes take. Null: [hash] is called where the follow runs.
  Future<Uint8List?> Function(Uint8List header)? hashOff;

  /// A turn of the event loop, waited for between two blocks of a range: the app gives a wait of
  /// no time, so a frame is drawn between them. Null: the blocks of a range are read in one go, as
  /// they always are in a change of branch until the new one is read past the chain left.
  Future<void> Function()? breath;

  /// The keys of the wallet tried on a block's notes, run off this isolate (qr_open_off_ui.dart):
  /// when set, the follow waits for it before each block that holds a note, and the ledger reads
  /// the block with what it found. Null: the keys are tried where the follow runs. As with
  /// [breath], not in a change of branch until the new one is read past the chain left.
  Future<QrBlockOpened> Function(QrOpenJob job)? openOff;
  final BigInt Function() nowMs;
  final int reorgMaxDepth;

  /// The release checkpoint of this chain, or null. A node's chain whose block at that height
  /// has another id is not followed (qr_wallet_checkpoint), on a first sync and on a move to
  /// another branch alike: its headers are refused before any of its blocks is read.
  final QrCheckpoint? checkpoint;

  // The chain the ledger holds, as far back as a move to another branch can reach.
  final Map<int, _Held> _held = {};

  /// The time of the block at `height` of the chain the wallet holds, or null when that block
  /// is deeper than the wallet keeps headers for.
  BigInt? timeMsAt(int height) => _held[height]?.point.timeMs;
  // Saved ledger states every range (16 blocks), the same reach.
  final SplayTreeMap<int, QrLedgerSnapshot> _snaps = SplayTreeMap();

  // While the wallet is moving to another branch and has not yet read past its old chain's
  // work: the way back.
  ({QrLedgerSnapshot ledger, Map<int, _Held> held, SplayTreeMap<int, QrLedgerSnapshot> snaps, int until})? _undo;

  // In a follow that has gone back for another branch: the height both chains share. Null again
  // once that follow is over, however it ended.
  int? _movedAt;

  /// True from the moment a follow takes the ledger back to go over to another branch until that
  /// follow is over, whether it reached the tip, failed or put the ledger back as it was. The
  /// ledger is below the tip the wallet stood at then, or on a branch still being read: what it
  /// holds is no figure of a tip, and says nothing of what the chain has taken or not.
  bool get woundBack => _movedAt != null;

  // [QrSyncResult.worked] of the follow that runs, so far.
  int _worked = 0;

  QrSyncResult _fail(String reason, [int? fork]) => QrSyncResult._(false, reason, ledger.height, fork, _worked);

  // The chain the wallet had read when it began to read again ([startAgain]): its height and
  // its work from the first block. Kept in the wallet file while the reading is short of it.
  ({int height, BigInt work})? _left;

  /// Whether the wallet reads its chain again and has not yet read a chain with the work of the
  /// one it had. Until then no block it stands at is the tip: a node that is behind, or on a
  /// lighter branch, would else pass for the tip, which it could not for the wallet that knew
  /// its chain. A heavier branch than the one left ends it like the chain left itself.
  bool get shortOfLeft => _left != null && (_held[ledger.height]?.work ?? BigInt.zero) < _left!.work;

  /// The height a node must have to be read from: the ledger's, or while [shortOfLeft] that of
  /// the chain left (the blocks read so far are of a chain with less work, whatever its height).
  int get stoodAt => shortOfLeft ? _left!.height : ledger.height;

  /// The reading again and a node on the user's own machine that does not serve the old blocks
  /// (it joined the chain later): 0, no such node was met; 1, one was, and the user has not
  /// said that the old blocks may be read from a public node; 2, the user has said so; 3, the
  /// old blocks are read, and the wallet is on its way back to its own node. Kept in the
  /// wallet file until the wallet is on its own node again (QrWalletController), and in no
  /// backup: it is about this device and its node, and the yes was given here.
  int publicAsk = 0;

  static ({int height, BigInt work})? _leftFrom(Object? saved) {
    if (saved == null) return null;
    if (saved is! Map) throw QrError('qr_state_shape');
    final h = saved['h'], work = saved['work'];
    final sum = work is String ? BigInt.tryParse(work) : null;
    if (h is! int || h < 0 || sum == null || sum.isNegative) throw QrError('qr_state_shape');
    return (height: h, work: sum);
  }

  /// Read the chain again from the start: the ledger back before block 1 (QrWalletLedger
  /// .startAgain), and nothing held of the chain but its genesis. For a wallet whose blocks were
  /// not all tried with every key it is to try (QrWalletLedger.codesWhole). Not during a follow.
  void startAgain() {
    _undo = null;
    final was = _held[ledger.height];
    if (was != null && was.work > (_left?.work ?? BigInt.zero)) _left = (height: ledger.height, work: was.work);
    ledger.startAgain();
    _held
      ..clear()
      ..[0] = _Held(genesis, null, BigInt.zero);
    _snaps
      ..clear()
      ..[0] = ledger.snapshot(light: true);
  }

  // Put the wallet back as it was before a move it did not finish. True when it did.
  bool _abort() {
    final u = _undo;
    if (u == null) return false;
    _undo = null;
    ledger.restore(u.ledger);
    _held
      ..clear()
      ..addAll(u.held);
    _snaps
      ..clear()
      ..addAll(u.snaps);
    return true;
  }

  /// Follow `node` to its tip. `onRead` is called each time a range of blocks has been read
  /// into the ledger and the wallet stands on one chain (not while it is going over to another
  /// branch and may still turn back): the state is whole there, and [toJson] may be saved.
  /// `onBack` is called once the ledger is taken back for another branch, before the first wait
  /// after it: from there on it is not the ledger of a tip, until a follow reaches one.
  Future<QrSyncResult> follow(QrWalletSource node, {required QrWorkPolicy work, Future<void> Function()? onRead, void Function()? onBack}) async {
    _undo = null;
    _movedAt = null;
    _worked = 0;
    try {
      return await _follow(node, work, onRead, onBack);
    } on QrError catch (e) {
      return _fail(e.reason, _abort() ? null : _movedAt);
    } catch (e) {
      // The node went away or did not answer. Past the old chain's work there is no way back:
      // the wallet stands on the branch it went over to, and says from where.
      return _fail('sync_node', _abort() ? null : _movedAt);
    } finally {
      _movedAt = null;
    }
  }

  Future<QrSyncResult> _follow(QrWalletSource node, QrWorkPolicy work, Future<void> Function()? onRead, void Function()? onBack) async {
    final status = await node.hello();
    // Another chain of the same genesis id (a regtest chain of another start time).
    if (status.start != genesis.timeMs) throw QrError('qr_wallet_chain');
    final tip = status.height;
    final mine = ledger.height;
    if (tip == 0) return QrSyncResult._(true, null, mine, null, 0);
    final cache = <int, List<Uint8List>>{};
    Future<List<Uint8List>> headersAt(int from) async => cache[from] ??= await node.headers(from);

    // The highest height both chains hold: from the range that holds the lower of the two tips,
    // back range by range while the node's chain differs from the first header of a range.
    var from = qrWalletRangeStart(mine == 0 ? 1 : (mine < tip ? mine : tip));
    var differs = false;
    late final int fork;
    for (;;) {
      // Below what the wallet still holds of its chain (a node whose tip lies that far down).
      if (shortOfLeft && from <= mine && !_held.containsKey(from)) return _heavierFromFirst(headersAt, work, tip);
      final hs = await headersAt(from);
      if (hs.isEmpty) throw QrError('sync_headers');
      int? off;
      for (var i = 0; i < hs.length && from + i <= mine; i++) {
        if (!_same(qrHeaderId(hs[i]), _held[from + i]!.point.id)) {
          off = from + i;
          break;
        }
      }
      if (off == null) {
        final last = from + hs.length - 1;
        fork = last < mine ? last : mine;
        break;
      }
      differs = true;
      if (off > from || from == 1) {
        fork = off - 1;
        break;
      }
      if (mine - (from - 1) > reorgMaxDepth) return shortOfLeft ? _heavierFromFirst(headersAt, work, tip) : _fail('reorg_too_deep');
      from -= qrWalletRange;
    }
    if (!differs && tip <= mine) return QrSyncResult._(true, null, mine, null, 0);
    if (mine - fork > reorgMaxDepth) return shortOfLeft ? _heavierFromFirst(headersAt, work, tip) : _fail('reorg_too_deep');

    // The node's headers above the fork, checked onto it range by range. On another branch,
    // blocks are read only once its headers have more work than the wallet's above the fork.
    final base = _held[fork]!;
    final run = QrHeaderRun(base.point);
    final over = fork < mine;
    final ours = _held[mine]!.work - base.work;
    var heavier = !over;
    var read = fork;
    _Held atRun(int h) {
      final i = h - base.point.height - 1;
      return _Held(run.chain[i], run.headers[i], base.work + run.cum[i]);
    }

    QrSyncResult stop(String reason) => _abort() ? _fail(reason) : _fail(reason, over && read > fork ? fork : null);

    var next = fork + 1;
    while (next <= tip) {
      final start = qrWalletRangeStart(next);
      final hs = await headersAt(start);
      if (next - start >= hs.length) return stop('sync_headers');
      final part = hs.sublist(next - start);
      final QrHeaderVerdict verdict;
      try {
        verdict = await _checkHeaders(run, part, work);
      } finally {
        // What was found good counts, also when a later header of the range is refused or its hash throws.
        if (run.work > ours) _worked = work.trustsNode ? run.tip.height : run.worked;
      }
      if (!verdict.ok) return stop(verdict.reason!);
      final cp = checkpoint;
      if (cp != null) {
        final i = cp.height - base.point.height - 1;
        if (i >= 0 && i < run.chain.length && !_same(run.chain[i].id, cp.id)) {
          // The wallet never goes over to that chain, whatever its work: it is no tip to be below.
          _worked = 0;
          return stop('qr_wallet_checkpoint');
        }
      }
      next += part.length;
      if (!heavier && run.work <= ours) continue;
      if (!heavier) {
        heavier = true;
        // Back to a saved state at or below the fork, keeping the way back until the branch
        // read so far is heavier than the chain left.
        final back = _snaps.lastKeyBefore(fork + 1);
        // No saved state at or below the fork: as deep as the wallet can go back.
        if (back == null) return _fail(shortOfLeft ? 'reorg_start_again' : 'reorg_too_deep');
        _movedAt = fork;
        final old = Map.of(_held);
        _undo = (ledger: ledger.snapshot(), held: old, snaps: SplayTreeMap.of(_snaps), until: run.tip.height);
        ledger.restore(_snaps[back]!);
        _held.removeWhere((h, _) => h > back);
        _snaps.removeWhere((h, _) => h > back);
        onBack?.call();
        // The blocks both chains share, again.
        final shared = await _read(node, back + 1, fork, (h) => old[h]!);
        if (shared != null) return stop(shared);
      }
      final got = await _read(node, read + 1, run.tip.height, atRun);
      read = ledger.height;
      if (got != null) return stop(got);
      final u = _undo;
      if (u != null && ledger.height >= u.until) _undo = null;
      if (_undo == null && onRead != null) await onRead();
    }
    if (!heavier) return _fail('sync_not_heavier');
    return QrSyncResult._(true, null, ledger.height, over ? fork : null, _worked);
  }

  // qrCheckHeaders of `part` onto `run`. With [hashOff] the check stops at each header whose
  // hash it wants, the hash is waited for off this isolate, and the check goes on from that
  // header: the same headers are hashed, in the same order, as when [hash] is called in place,
  // and a header refused before its hash costs none.
  // The chain is read again and is short of the one the wallet had, and the node's chain parts
  // from the part read deeper than the wallet can go back. That part is given up only for a
  // chain that has more work than it, by the node's headers from the first block, checked here
  // as on any first read: then the reading starts once more (QrWalletController), and nothing is
  // changed here. Headers that do not check, or a chain of no more work, drop nothing.
  Future<QrSyncResult> _heavierFromFirst(Future<List<Uint8List>> Function(int from) headersAt, QrWorkPolicy work, int tip) async {
    final base = _held[0]!;
    final run = QrHeaderRun(base.point);
    final ours = _held[ledger.height]!.work;
    // First with no hash: each header on its parent, its time and its bits by the chain's own
    // rule, as for a node whose work is taken on trust. A chain that does not hold together is
    // refused at its first bad header, and one that holds together can not be longer than its
    // times allow; one that does not even claim more work costs no hash at all.
    final claim = QrHeaderRun(base.point);
    for (var next = 1; next <= tip && claim.work <= ours;) {
      final start = qrWalletRangeStart(next);
      final hs = await headersAt(start);
      if (next - start >= hs.length) return _fail('sync_headers');
      final part = hs.sublist(next - start);
      final verdict = qrCheckHeaders(claim, part, genesis: genesis, nowMs: nowMs(), work: QrWorkPolicy.trustedNode(), hash: hash);
      if (!verdict.ok) return _fail(verdict.reason!);
      next += part.length;
    }
    final claimed = claim.work;
    if (claimed <= ours) return QrSyncResult._(true, null, ledger.height, null, 0);
    for (var next = 1; next <= tip;) {
      final start = qrWalletRangeStart(next);
      final hs = await headersAt(start);
      if (next - start >= hs.length) return _fail('sync_headers');
      final part = hs.sublist(next - start);
      final verdict = await _checkHeaders(run, part, work);
      if (!verdict.ok) return _fail(verdict.reason!);
      final cp = checkpoint;
      if (cp != null && cp.height >= next && cp.height < next + part.length && !_same(run.chain[cp.height - 1].id, cp.id)) return _fail('qr_wallet_checkpoint');
      if (run.work > ours) return _fail('reorg_start_again');
      next += part.length;
    }
    return QrSyncResult._(true, null, ledger.height, null, 0);
  }

  Future<QrHeaderVerdict> _checkHeaders(QrHeaderRun run, List<Uint8List> part, QrWorkPolicy work) async {
    final off = hashOff;
    if (off == null) return qrCheckHeaders(run, part, genesis: genesis, nowMs: nowMs(), work: work, hash: hash);
    final from = run.length;
    // One draw for each header: the check comes back to a header once its hash is here, and a
    // second draw there would let most sampled headers through with their work not judged.
    final drawn = <int, bool>{};
    Uint8List? hashed;
    Uint8List? digest;
    while (true) {
      try {
        return qrCheckHeaders(
          run,
          part.sublist(run.length - from),
          genesis: genesis,
          nowMs: nowMs(),
          work: work,
          checksWork: (height) => drawn[height] ??= work.checks(height),
          hash: (header) => identical(header, hashed) ? digest : throw _HashWanted(header),
        );
      } on _HashWanted catch (w) {
        hashed = w.header;
        digest = await off(w.header);
      }
    }
  }

  // Read blocks a to b (their checked headers from heldAt) into the ledger: null, or why not.
  // Between two blocks the event loop gets a turn ([breath]), so the screen is drawn between the
  // blocks of a range and not only after the last. Not in a change of branch: from the way back
  // until the new branch is read past the chain left, the blocks of a range are read in one go.
  Future<String?> _read(QrWalletSource node, int a, int b, _Held Function(int height) heldAt) async {
    var h = a;
    while (h <= b) {
      final at = h;
      final blocks = await node.scan(qrWalletRangeStart(h));
      for (final block in blocks) {
        if (block.height < h) continue;
        if (block.height > b) break;
        if (block.height != h) return 'sync_scan';
        if (block.reason != null) return 'scan_unserved:${block.reason}';
        final held = heldAt(h);
        QrBlockOpened? opened;
        final off = openOff;
        if (off != null && _undo == null) {
          final job = ledger.openJob(h, held.header!, block.served);
          if (job != null) {
            // A helper that fails is no fault of the node's: the keys are then tried in place.
            try {
              opened = await off(job);
            } catch (_) {
              opened = null;
            }
          }
        }
        final r = ledger.addBlock(h, held.header!, block.served, opened: opened);
        if (!r.ok) return r.reason;
        _keep(h, held);
        h++;
        // Not after the last: one new block at the tip is read without a wait.
        final turn = breath;
        if (turn != null && h <= b && _undo == null) await turn();
      }
      if (h == at) return 'sync_scan';
    }
    return null;
  }

  void _keep(int h, _Held held) {
    _held[h] = held;
    // Light: a state to go back to holds none of the lists that grow with the chain.
    if (h % qrWalletRange == 0) _snaps[h] = ledger.snapshot(light: true);
    final reach = h - reorgMaxDepth - qrWalletRange;
    _held.removeWhere((k, _) => k != 0 && k < reach);
    // Keep the newest saved state below the reach too, so any fork in reach has one.
    final floor = _snaps.lastKeyBefore(reach + 1);
    if (floor != null) _snaps.removeWhere((k, _) => k < floor);
    // A note spent before every state kept needs no path. The oldest kept is up to two ranges
    // deeper than a move can reach, and a note spent after it is unspent there, with its path
    // taken from this ledger's own.
    for (final n in ledger.notes) {
      if (n.spentAt != null && h - n.spentAt! > reorgMaxDepth + 2 * qrWalletRange && ledger.tree.marked.contains(n.position)) ledger.tree.unmark(n.position);
    }
  }
}

bool _same(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// A node a wallet can read from: a seed, an opted-in node (--wallet-listen), or one on the
/// wallet's own machine.
class QrNodeAddress {
  const QrNodeAddress(this.host, this.port, {this.ownMachine = false});
  final String host;
  final int port;
  final bool ownMachine;

  @override
  bool operator ==(Object other) => other is QrNodeAddress && other.host == host && other.port == port && other.ownMachine == ownMachine;

  @override
  int get hashCode => Object.hash(host, port, ownMachine);
}

/// How long a wallet waits for a node that is not on its own machine: the link's handshake and
/// the first answer, over the internet, from a phone, while the node may be busy with a block.
const Duration qrPublicPickTimeout = Duration(seconds: 25);

/// How long a wallet waits for a node's link to open, and for its first answer, where no longer wait is
/// given (Owner decision, 22 Dec 2026): a node that checks a proof answers nobody for 1 to 7 s, and may
/// have more than one to check.
const Duration qrNodeLinkWait = Duration(seconds: 15);

class QrPickedNode {
  const QrPickedNode(this.address, this.source, this.status, this.rtt);
  final QrNodeAddress address;
  final QrWalletSource source;
  final QrWalletStatus status;
  final Duration rtt;

  /// A node on the wallet's own machine checked the work itself.
  bool get trusted => address.ownMachine;

  /// The headers whose work the wallet hashes itself (PL-7 B).
  QrWorkPolicy work() => trusted ? QrWorkPolicy.trustedNode() : QrWorkPolicy.sample(tipHeight: status.height);
}

/// The best placed node of `nodes`: the first on the wallet's own machine that answers, else
/// the one that answers soonest; the others are closed. Null when none answers. With `start`,
/// a node on a chain of another start time is passed over like one that does not answer. `within`
/// waits for an answer up to a limit in place of Future.timeout (the wallet's own ends when it is closed).
Future<QrPickedNode?> qrPickWalletNode(
  List<QrNodeAddress> nodes,
  Future<QrWalletSource> Function(QrNodeAddress address) connect, {
  Duration timeout = qrNodeLinkWait,
  BigInt? start,
  Future<T> Function<T>(Future<T> work, Duration limit)? within,
}) async {
  Future<T> bound<T>(Future<T> work) => within == null ? work.timeout(timeout) : within(work, timeout);
  Future<QrPickedNode> ask(QrNodeAddress a, void Function(QrWalletSource s) opened) async {
    final watch = Stopwatch()..start();
    final dialing = connect(a);
    final QrWalletSource source;
    try {
      source = await bound(dialing);
    } catch (_) {
      // The dial may still open later (its wait was over, or the wallet was closed): hang that link up, or
      // the node holds it for nothing.
      unawaited(dialing.then((s) => s.close('late'), onError: (_) {}));
      rethrow;
    }
    opened(source);
    final status = await bound(source.hello());
    if (start != null && status.start != start) throw QrError('qr_wallet_chain');
    return QrPickedNode(a, source, status, watch.elapsed);
  }

  for (final a in nodes.where((a) => a.ownMachine)) {
    QrWalletSource? s;
    try {
      return await ask(a, (x) => s = x);
    } catch (_) {
      s?.close('no_answer');
    }
  }
  final others = nodes.where((a) => !a.ownMachine).toList();
  if (others.isEmpty) return null;
  final done = Completer<QrPickedNode?>();
  final opened = <QrWalletSource>[];
  var left = others.length;
  for (final a in others) {
    QrWalletSource? mine;
    unawaited(ask(a, (s) {
      mine = s;
      if (done.isCompleted) {
        s.close('not_picked');
      } else {
        opened.add(s);
      }
    }).then((p) {
      if (done.isCompleted) {
        p.source.close('not_picked');
        return;
      }
      done.complete(p);
      for (final s in opened) {
        if (!identical(s, p.source)) s.close('not_picked');
      }
    }, onError: (Object _) {
      mine?.close('no_answer');
      if (--left == 0 && !done.isCompleted) done.complete(null);
    }));
  }
  return done.future;
}
