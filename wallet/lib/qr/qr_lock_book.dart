// The wallet's copy of the chain's lock tree, and its own locks in it (order C-1141).
//
// Every block's lock leaves are public: a lock transaction's 16 slots, each as its first leaf
// with the terms of its block, and the one leaf a claim or a vote puts back (ledger.js). The
// wallet appends them in the chain's order and reads a block only when they make the lock root
// the block names (qr_scan.dart scan_lock_root). The terms come from the Reserve clock, which
// the wallet follows too: an epoch starts where the chain starts it.
//
// A lock is this wallet's when its commitment is the one this wallet's key makes at that place:
// the unit, the wallet's own address, the slot's public rho and the wallet's blinding for that
// rho (qr_reserve.dart qrLockBlind). So a wallet that reads the chain with its seed alone finds
// every lock it made, and follows each through its claims and votes to its withdrawal.
//
// The same pass reads every block's votes and lock counts for the ballot counts the Vortex
// screen shows (qr_ballot_tally.dart, Owner order C-1270): every vote is public in its block.
import 'dart:convert';
import 'dart:typed_data';

import 'qr_ballot_tally.dart';
import 'qr_block.dart';
import 'qr_keys.dart';
import 'qr_reserve.dart';
import 'qr_state_text.dart';
import 'qr_suite.dart';
import 'qr_tree.dart';
import 'qr_wallet_ledger.dart' show qrAnchorStep, qrAnchorMaxDepth, qrNewestAnchor;

/// One state of a lock of this wallet: a leaf of the lock tree and what it commits to.
class QrOwnLock {
  QrOwnLock({
    required this.height,
    required this.position,
    required this.value,
    required this.d,
    required this.rho,
    required this.r,
    required this.id,
    required this.unlock,
    required this.next,
    required this.nf,
    this.ballot,
    List<int>? cast,
  }) : cast = List.unmodifiable(cast ?? const [0, 0]);

  /// The block that put this leaf in the tree, and its place there.
  final int height;
  final int position;
  final BigInt value;
  final Uint8List d;
  final Uint8List rho;
  final Uint8List r;

  /// The lock's id: the commitment it was first made with.
  final Uint8List id;

  /// The first epoch it may be withdrawn in, and the next period it may claim.
  final int unlock;
  final int next;
  final Uint8List nf;

  /// The ballot this lock last voted on (the epoch its votes name), and what it cast there under
  /// its first and its second tag: 0 none, 1 up, 2 hold, 3 down. Read from the chain: a vote's
  /// core shows its tag and its choice.
  final int? ballot;
  final List<int> cast;

  /// The block that spent this leaf (a claim, a vote or a withdrawal), or null.
  int? spentAt;

  /// The place in that block of the Reserve action that spent it; null while it is live, and for
  /// a lock a wallet file written before the place was kept names as spent.
  int? spentIn;

  Uint8List leaf(Uint8List nk) => qrLockLeaf(qrLockCommit(value: value, addr: qrOwnerTag(nk, d), rho: rho, r: r), id, unlock, next);

  Map<String, Object?> toJson() => {
        'height': height,
        'position': position,
        'value': value.toString(),
        'd': qrHexOf(d),
        'rho': qrHexOf(rho),
        'r': qrHexOf(r),
        'id': qrHexOf(id),
        'unlock': unlock,
        'next': next,
        'ballot': ballot,
        'cast': cast,
        'spentAt': spentAt,
      };
}

/// The lock book at one height, to go back to (a reorg) or to save.
class QrLockBookSnapshot {
  QrLockBookSnapshot._(this.height, this._tree, this._locks, this._spentAt, this._spentIn, this._starts, this._frontiers, this._ballots, {this.lockCount});
  final int height;

  /// Set in the light form alone: how many states of its own locks the wallet had. The book goes
  /// back to it by cutting its own list, so the form holds no lock and no path.
  final int? lockCount;
  bool get light => lockCount != null;
  final QrTreeSnapshot _tree;
  final List<QrOwnLock> _locks;
  final List<int?> _spentAt;
  final List<int?> _spentIn;
  final List<int> _starts;
  final Map<int, QrTreeFrontier> _frontiers;

  /// The ballot counts at this block; null for a wallet file written before they were kept.
  final QrBallotTallySnapshot? _ballots;

  /// The same state in its light form (a state kept to go back to): how many locks, and not the
  /// locks, and its ballot counts light. Only for a book that gives the locks back ([QrLockBook.gives]).
  QrLockBookSnapshot lighten() => light
      ? this
      : QrLockBookSnapshot._(height, _tree.bare(), const [], const [], const [], _starts, _frontiers, _ballots?.lighten(), lockCount: _locks.length);

  /// The same state with its locks, its ballot counts in their light form.
  QrLockBookSnapshot lightBallots() => QrLockBookSnapshot._(height, _tree, _locks, _spentAt, _spentIn, _starts, _frontiers, _ballots?.lighten(), lockCount: lockCount);

  Map<String, Object?> toJson() => {
        'height': height,
        'tree': _tree.toJson(),
        'starts': _starts,
        'frontiers': {for (final e in _frontiers.entries) '${e.key}': e.value.toJson()},
        if (light) 'lockCount': lockCount else 'locks': [
          for (var i = 0; i < _locks.length; i++)
            (_locks[i].toJson()
              ..['spentAt'] = _spentAt[i]
              ..addAll({if (_spentIn[i] != null) 'spentIn': _spentIn[i]})),
        ],
        if (_ballots != null) 'ballot': _ballots.toJson(),
      };

  /// [toJson] as pieces of text.
  Iterable<String> text() => qrTextObject([
        ('height', '$height'),
        ('tree', _tree.text()),
        ('starts', jsonEncode(_starts)),
        ('frontiers', qrTextObject(_frontiers.entries.map((e) => ('${e.key}', e.value.text)))),
        if (light)
          ('lockCount', '$lockCount')
        else
          (
            'locks',
            qrTextList(Iterable.generate(
                _locks.length,
                (i) => jsonEncode(_locks[i].toJson()
                  ..['spentAt'] = _spentAt[i]
                  ..addAll({if (_spentIn[i] != null) 'spentIn': _spentIn[i]})))),
          ),
        if (_ballots != null) ('ballot', jsonEncode(_ballots.toJson())),
      ]);

  /// Read back from [toJson] for the wallet of `keys`. What is not the form is qr_state_shape; a
  /// live lock that is not a leaf of the saved tree is qr_state_lock.
  factory QrLockBookSnapshot.fromJson(Object? j, QrWalletKeys keys) {
    if (j is! Map) throw QrError('qr_state_shape');
    // The light form: how many locks, and no list of them.
    final light = j.containsKey('lockCount');
    final lockCount = j['lockCount'];
    if (light && (lockCount is! int || lockCount < 0 || j.containsKey('locks'))) throw QrError('qr_state_shape');
    final height = j['height'], rawStarts = j['starts'], rawFrontiers = j['frontiers'], rawLocks = light ? const <Object?>[] : j['locks'];
    if (height is! int || height < 0 || rawStarts is! List || rawFrontiers is! Map || rawLocks is! List) throw QrError('qr_state_shape');
    final tree = QrTreeSnapshot.fromJson(j['tree']);
    final probe = QrNoteTree()..restore(tree);
    final starts = <int>[];
    for (final s in rawStarts) {
      if (s is! int || s < 0 || s > height || (starts.isNotEmpty && s <= starts.last)) throw QrError('qr_state_shape');
      starts.add(s);
    }
    if (starts.isEmpty || starts.first != 0) throw QrError('qr_state_shape');
    final frontiers = <int, QrTreeFrontier>{};
    for (final e in rawFrontiers.entries) {
      final at = int.tryParse('${e.key}');
      if (at == null || '$at' != e.key || at < 0 || at > height || at % qrAnchorStep != 0) throw QrError('qr_state_shape');
      final f = QrTreeFrontier.fromJson(e.value);
      if (f.size > probe.size) throw QrError('qr_state_shape');
      frontiers[at] = f;
    }
    final locks = <QrOwnLock>[];
    final spentAt = <int?>[];
    final spentIn = <int?>[];
    for (final raw in rawLocks) {
      if (raw is! Map) throw QrError('qr_state_shape');
      final h = raw['height'], pos = raw['position'], v = raw['value'], unlock = raw['unlock'], next = raw['next'], spent = raw['spentAt'];
      if (h is! int || pos is! int || v is! String || unlock is! int || next is! int || (spent != null && spent is! int)) throw QrError('qr_state_shape');
      final value = BigInt.tryParse(v);
      if (value == null || '$value' != v || !qrLockUnits.contains(value)) throw QrError('qr_state_shape');
      if (h < 1 || h > height || pos < 0 || pos >= probe.size || unlock < 1 || next < 0) throw QrError('qr_state_shape');
      if (spent != null && ((spent as int) <= h || spent > height)) throw QrError('qr_state_shape');
      // The place of the action that spent it: optional (a file written before it was kept).
      final place = raw['spentIn'];
      if (place != null && (place is! int || place < 0 || spent == null)) throw QrError('qr_state_shape');
      final ballot = raw['ballot'], cast = raw['cast'];
      if ((ballot != null && (ballot is! int || ballot < 1)) || cast is! List || cast.length != 2 || cast.any((x) => x is! int || x < 0 || x > 3)) throw QrError('qr_state_shape');
      final rho = qrHexBytes(raw['rho'], 48);
      final lock = QrOwnLock(
        height: h,
        position: pos,
        value: value,
        d: qrHexBytes(raw['d'], 48),
        rho: rho,
        r: qrHexBytes(raw['r'], 32),
        id: qrHexBytes(raw['id'], 48),
        unlock: unlock,
        next: next,
        nf: qrLockNullifier(keys.nk, rho),
        ballot: ballot as int?,
        cast: cast.cast<int>(),
      )
        ..spentAt = spent as int?
        ..spentIn = place as int?;
      // A live lock is the leaf its own fields, under this wallet's key, commit to.
      if (spent == null) {
        bool reaches;
        try {
          reaches = qrSameBytes(qrPathRoot(lock.leaf(keys.nk), pos, probe.path(pos)), probe.root());
        } catch (_) {
          reaches = false;
        }
        if (!reaches) throw QrError('qr_state_lock');
      }
      locks.add(lock);
      spentAt.add(lock.spentAt);
      spentIn.add(lock.spentIn);
    }
    // The ballot counts, when the file keeps them (optional: an older file loads without them).
    final rawBallot = j['ballot'];
    final ballots = rawBallot == null ? null : QrBallotTallySnapshot.fromJson(rawBallot, height);
    return QrLockBookSnapshot._(height, light ? tree.bare() : tree, locks, spentAt, spentIn, starts, frontiers, ballots, lockCount: lockCount as int?);
  }
}

/// What a block does to the lock tree, worked out with nothing changed.
class QrLockPlan {
  QrLockPlan._(this.height, this.leaves, this.marks, this.made, this.spent, this.spentIn, this.opens, this.ballot);
  final int height;
  final List<Uint8List> leaves;
  final Set<int> marks;
  final List<QrOwnLock> made;
  final List<QrOwnLock> spent;

  /// The place in the block of the Reserve action that spends each of [spent].
  final List<int> spentIn;
  final bool opens;

  /// What the block does to the ballot counts.
  final QrBallotPlan ballot;
}

class QrLockBook {
  QrLockBook(this.net) : ballots = QrBallotTally(net) {
    _frontiers[0] = _tree.frontier();
  }

  final QrReserveNet net;
  final QrNoteTree _tree = QrNoteTree();
  final List<QrOwnLock> _locks = [];
  final Map<String, QrOwnLock> _byNf = {};
  // Where each Reserve epoch starts: epoch 0 at block 0, every later one with the block that
  // holds the first lock deposit after the epoch before it ended (ledger.js).
  final List<int> _starts = [0];
  final Map<int, QrTreeFrontier> _frontiers = {};

  /// The chain's Reserve ballots, counted from every vote of every block read.
  final QrBallotTally ballots;

  /// The last block read.
  int height = 0;

  /// The leaves in the lock tree.
  int get size => _tree.size;

  /// Every state of this wallet's locks that a block has spent (by a stake claim, a vote or a
  /// withdrawal), with the block and the place of the action that spent it.
  List<QrOwnLock> get spent => [
        for (final l in _locks)
          if (l.spentAt != null) l,
      ];

  /// This wallet's locks as they stand, in tree order.
  List<QrOwnLock> get live => [
        for (final l in _locks)
          if (l.spentAt == null) l,
      ]..sort((a, b) => a.position.compareTo(b.position));

  /// The Reserve epoch as the next block finds it: running, or the one that waits for its first
  /// lock deposit (start null).
  ({int epoch, int? start, bool waiting}) get epoch {
    final e = _starts.length - 1;
    final s = _starts[e];
    if (height < s + net.epochBlocks) return (epoch: e, start: s, waiting: false);
    return (epoch: e + 1, start: null, waiting: true);
  }

  /// The epoch the next block is in, or the one that waits.
  int get nextEpoch => epoch.epoch;

  /// The epoch a lock offered now unlocks at, as [plan] gives it. A block holds only what its
  /// parent named, so a lock handed in at this tip lands in the block after next at the soonest:
  /// the terms are that block's. A lock that opens a waiting epoch counts from its own block;
  /// and when the running epoch ends with the next block, the lock lands past its end, opens the
  /// next epoch and unlocks an epoch later.
  int get nextLockUnlock {
    final e = epoch;
    if (e.waiting) return qrLockTerms(e.epoch, 1, net).unlock;
    final at = height + 2 - e.start!;
    if (at > net.epochBlocks) return qrLockTerms(e.epoch + 1, 1, net).unlock;
    return qrLockTerms(e.epoch, at, net).unlock;
  }

  /// How many more blocks the running epoch has; null while an epoch waits.
  int? get epochBlocksLeft {
    final e = epoch;
    if (e.waiting) return null;
    return net.epochBlocks - (height - e.start!);
  }

  /// The ballot a vote in the next block counts on, as counted so far.
  QrBallotView get ballotView => ballots.view(epoch);

  /// The epoch whose ballot a vote in the next block counts for, or null while an epoch waits
  /// (no vote is taken then). A vote names this epoch + 1.
  int? get voteEpoch {
    final e = epoch;
    if (e.waiting) return null;
    return height - e.start! >= net.voteBlocks ? e.epoch + 1 : e.epoch;
  }

  /// The last block that takes a vote for the ballot of `epoch`: its cutoff. Null while that epoch has
  /// not begun: the ballot then goes on into it, whenever it does.
  int? lastVoteBlock(int epoch) => epoch >= 0 && epoch < _starts.length ? _starts[epoch] + net.voteBlocks : null;

  /// The last block of `epoch`, and so the last that takes a withdrawal naming it; null while that epoch
  /// has not begun.
  int? lastBlockOf(int epoch) => epoch >= 0 && epoch < _starts.length ? _starts[epoch] + net.epochBlocks : null;

  /// How many more blocks the ballot now open takes votes for without a break; null while an
  /// epoch waits.
  /// Up to the vote cutoff of the epoch the ballot's first part runs in, and from there to
  /// the epoch's end: the ballot that opens at the cutoff goes on in the next epoch, and that
  /// epoch first waits for a lock.
  int? get voteBlocksLeft {
    final e = epoch;
    if (e.waiting) return null;
    final at = height - e.start!;
    return at < net.voteBlocks ? net.voteBlocks - at : net.epochBlocks - at;
  }

  /// The last period of `epoch` that ended before the next block, as a claim names it; null when
  /// none has.
  int? lastEndedPeriod(int epoch) {
    if (epoch < 0 || epoch >= _starts.length) return null;
    final ended = (height - _starts[epoch]) ~/ net.periodBlocks;
    final n = ended > qrReservePeriods ? qrReservePeriods : ended;
    return n == 0 ? null : epoch * qrReservePeriods + n - 1;
  }

  /// Has this lock a period that ended before the next block and that it has not claimed? A
  /// withdrawal ends the lock, and the locked return of such a period with it.
  bool claimDue(QrOwnLock lock) {
    final ended = lastEndedPeriod(lock.next ~/ qrReservePeriods);
    return ended != null && ended >= lock.next;
  }

  /// The rate of `epoch` in basis points; null until that epoch has begun (unknown is not 0).
  /// Every epoch's rate is the network's initial rate, carried forward (reserve.js).
  int? rateBps(int epoch) => epoch >= 0 && epoch < _starts.length ? net.rateBps : null;

  /// The lock tree as the newest anchor the next block may use has it, or null.
  QrTreeFrontier? get anchor {
    final h = qrNewestAnchor(height + 1);
    return h == null ? null : _frontiers[h];
  }

  /// The size of the lock tree at each anchor height kept, as far back as an anchor reaches.
  Map<int, int> get anchorSizes => {for (final e in _frontiers.entries) e.key: e.value.size};

  Uint8List rootAt(QrTreeFrontier f) => _tree.rootAt(f);
  List<Uint8List> pathAt(int position, QrTreeFrontier f) => _tree.pathAt(position, f);

  static Uint8List _part(Uint8List core, int i) => Uint8List.sublistView(core, 4 + qrDigestLen * i, 4 + qrDigestLen * (i + 1));

  /// What the block at `height` (the next one) does to the lock tree, from its items as a
  /// scan-only body has them (each already read as one the chain reads). Changes nothing.
  QrLockPlan plan(int height, List<Object?> items, QrWalletKeys keys) {
    if (height != this.height + 1) throw QrError('qr_ledger_height');
    final own = keys.address(0);
    final before = epoch;
    final hasLock = items.any((i) => i is Map && i['kind'] == qrKindLock);
    final opens = before.waiting && hasLock;
    final start = opens ? this.height : before.start;
    final terms = start == null ? null : qrLockTerms(before.epoch, height - start, net);
    final leaves = <Uint8List>[];
    final marks = <int>{};
    final made = <QrOwnLock>[];
    final spent = <QrOwnLock>[];
    final spentIn = <int>[];
    final shown = <String>{};
    final base = _tree.size;
    for (var at = 0; at < items.length; at++) {
      final raw = items[at];
      if (raw is! Map) throw QrError('qr_body_item');
      final core = raw['core'];
      if (core is! Uint8List) throw QrError('qr_body_item');
      if (raw['kind'] == qrKindLock) {
        if (core.length != qrLockCoreLen) throw QrError('qr_tx_core_len');
        if (terms == null) throw QrError('qr_lock_terms');
        final nf0 = _part(core, 1), nf1 = _part(core, 2);
        final locks = core[qrLockCoreLen - 2];
        final unit = core[qrLockCoreLen - 1];
        if (unit >= qrLockUnits.length) throw QrError('qr_lock_unit');
        for (var j = 0; j < qrLockSlotCount; j++) {
          final cm = _part(core, 3 + j);
          if (j < locks) {
            final rho = qrLockOutputRho(nf0, nf1, j);
            final r = qrLockBlind(keys.nk, rho);
            if (!_byNf.containsKey(qrHexOf(qrLockNullifier(keys.nk, rho))) && qrSameBytes(qrLockCommit(value: qrLockUnits[unit], addr: own.addr, rho: rho, r: r), cm)) {
              marks.add(leaves.length);
              made.add(QrOwnLock(
                height: height,
                position: base + leaves.length,
                value: qrLockUnits[unit],
                d: own.d,
                rho: rho,
                r: r,
                id: Uint8List.fromList(cm),
                unlock: terms.unlock,
                next: terms.next,
                nf: qrLockNullifier(keys.nk, rho),
              ));
            }
          }
          leaves.add(qrLockLeaf(cm, cm, terms.unlock, terms.next));
        }
      } else if (raw['kind'] == qrKindReserve) {
        if (core.length != qrReserveCoreLen) throw QrError('qr_tx_core_len');
        final mode = core[4 + 7 * qrDigestLen + 16];
        final lockNf = _part(core, 2), noteNf = _part(core, 3);
        final old = _byNf[qrHexOf(lockNf)];
        // A lock leaf is spent once (crypto/qr/ledger.js lock_spent): a block that shows one twice is refused,
        // whoever's it is; of one an earlier block spent nothing is counted again (QrWalletLedger.addBlock).
        if (!shown.add(qrHexOf(lockNf))) throw QrError('qr_shown_again');
        if (old != null && old.spentAt == null) {
          spent.add(old);
          spentIn.add(at);
        }
        if (mode == 1) continue;
        final newLeaf = Uint8List.fromList(_part(core, 4));
        if (old != null && old.spentAt == null) {
          // The lock goes back under a fresh commitment: this wallet's own when it made the action.
          final rho = qrReserveRho(lockNf, noteNf, 0);
          final r = qrLockBlind(keys.nk, rho);
          final next = mode == 2 ? old.next + 1 : old.next;
          var ballot = old.ballot;
          var cast = old.cast;
          // A vote puts the lock back unlocking in the epoch its ballot takes effect in (C-1223 P2).
          var unlock = old.unlock;
          if (mode == 3) {
            // A vote: which of the lock's two tags it shows, and the choice, on the ballot it names.
            const tail = 4 + 7 * qrDigestLen;
            var num = 0;
            for (var i = 7; i >= 0; i--) {
              num = (num << 8) | core[tail + 8 + i];
            }
            final tag = _part(core, 6);
            final which = qrSameBytes(tag, qrBallotTag(keys.sk, old.id, num)) ? 0 : (qrSameBytes(tag, qrBallotTag(keys.sk, old.id, num, second: true)) ? 1 : -1);
            cast = old.ballot == num ? List<int>.of(old.cast) : [0, 0];
            ballot = num;
            unlock = num;
            if (which >= 0) cast[which] = core[tail + 18];
          }
          final moved = QrOwnLock(
            height: height,
            position: base + leaves.length,
            value: old.value,
            d: old.d,
            rho: rho,
            r: r,
            id: old.id,
            unlock: unlock,
            next: next,
            nf: qrLockNullifier(keys.nk, rho),
            ballot: ballot,
            cast: cast,
          );
          if (qrSameBytes(moved.leaf(keys.nk), newLeaf)) {
            marks.add(leaves.length);
            made.add(moved);
          }
        }
        leaves.add(newLeaf);
      }
    }
    return QrLockPlan._(height, leaves, marks, made, spent, spentIn, opens, ballots.plan(height, items, before, start));
  }

  /// The lock root after the block of `plan`.
  Uint8List rootWith(QrLockPlan plan) => _tree.rootWith(plan.leaves);

  /// Take the block of `plan`: the block held, and nothing can fail here.
  void apply(QrLockPlan plan) {
    if (plan.height != height + 1) throw QrError('qr_ledger_height');
    for (var i = 0; i < plan.leaves.length; i++) {
      _tree.append(plan.leaves[i], mark: plan.marks.contains(i));
    }
    for (var i = 0; i < plan.spent.length; i++) {
      plan.spent[i]
        ..spentAt = plan.height
        ..spentIn = plan.spentIn[i];
    }
    for (final l in plan.made) {
      _locks.add(l);
      _byNf[qrHexOf(l.nf)] = l;
    }
    if (plan.opens) _starts.add(height);
    ballots.apply(plan.ballot);
    height = plan.height;
    if (height % qrAnchorStep == 0) {
      _frontiers[height] = _tree.frontier();
      _frontiers.removeWhere((h, _) => h != 0 && height - h > qrAnchorMaxDepth + qrAnchorStep);
    }
  }

  /// The lock book at this block. `light`: a state to go back to from a later block of this same
  /// chain; it holds none of the locks, only how many there were.
  QrLockBookSnapshot snapshot({bool light = false}) => light
      ? QrLockBookSnapshot._(height, _tree.bareNow(), const [], const [], const [], List.of(_starts), Map.of(_frontiers), ballots.snapshot(light: true), lockCount: _locks.length)
      : QrLockBookSnapshot._(
          height,
          _tree.snapshot(),
          List.of(_locks),
          [for (final l in _locks) l.spentAt],
          [for (final l in _locks) l.spentIn],
          List.of(_starts),
          Map.of(_frontiers),
          ballots.snapshot());

  /// Whether the lock tree of `s`, a state without its locks, is an earlier size of this book's: proved with the
  /// last of the locks that were live then ([QrNoteTree.standsOn]). True when there was none.
  bool standsOn(QrLockBookSnapshot s, Uint8List nk) {
    final live = _locksAt(s.height).where((l) => (l.spentAt == null || l.spentAt! > s.height) && _tree.keeps(l.position));
    if (live.isEmpty) return true;
    final last = live.reduce((a, b) => b.position > a.position ? b : a);
    return _tree.standsOn(s._tree, last.position, last.leaf(nk));
  }

  // This book's locks as its chain had them at block `h`: they stand in the order of their blocks.
  Iterable<QrOwnLock> _locksAt(int h) => _locks.takeWhile((l) => l.height <= h);

  /// Whether a light state is an earlier block of this book's chain, as far as the book can tell:
  /// as many locks up to that block, and the path kept of each that was live there. A state with
  /// its own locks always holds.
  bool holds(QrLockBookSnapshot s) {
    if (!s.light) return true;
    if (s.height > height || s._tree.size > _tree.size) return false;
    final then = _locksAt(s.height).toList();
    if (then.length != s.lockCount) return false;
    return then.every((l) => l.position < s._tree.size && ((l.spentAt != null && l.spentAt! <= s.height) || _tree.keeps(l.position)));
  }

  /// Whether going back to the light form of `s` gives the locks and the paths `s` has: the same
  /// locks, spent in the same blocks, and the same path of each that was live.
  bool gives(QrLockBookSnapshot s) {
    if (s.light) return holds(s);
    if (!holds(s.lighten())) return false;
    final then = _locksAt(s.height).toList();
    for (var i = 0; i < then.length; i++) {
      final a = then[i], b = s._locks[i];
      final spent = a.spentAt != null && a.spentAt! <= s.height ? a.spentAt : null;
      if (a.height != b.height || a.position != b.position || !qrSameBytes(a.nf, b.nf) || spent != s._spentAt[i]) return false;
      if (spent == null && !_tree.cutKeeps(a.position, s._tree)) return false;
    }
    return true;
  }

  /// Go back to a saved state. A light one is an earlier block of the chain this book has read
  /// (anything else is refused, qr_ledger_snapshot, with nothing changed): the locks made after
  /// that block go, and one spent after it is live again.
  void restore(QrLockBookSnapshot s) {
    if (!holds(s)) throw QrError('qr_ledger_snapshot');
    if (s.light) {
      _tree.cut(s._tree);
      _locks.removeRange(s.lockCount!, _locks.length);
      for (final l in _locks) {
        if (l.spentAt == null || l.spentAt! <= s.height) continue;
        l
          ..spentAt = null
          ..spentIn = null;
      }
    } else {
      _tree.restore(s._tree);
      _locks
        ..clear()
        ..addAll(s._locks);
      for (var i = 0; i < _locks.length; i++) {
        _locks[i]
          ..spentAt = s._spentAt[i]
          ..spentIn = s._spentIn[i];
      }
    }
    _byNf
      ..clear()
      ..addAll({for (final l in _locks) qrHexOf(l.nf): l});
    _starts
      ..clear()
      ..addAll(s._starts);
    _frontiers
      ..clear()
      ..addAll(s._frontiers);
    height = s.height;
    // A state from a file written before the counts were kept: the ballots open there, not read.
    final kept = s._ballots;
    if (kept != null) {
      ballots.restore(kept);
    } else {
      ballots.unread(height, epoch);
    }
  }
}
