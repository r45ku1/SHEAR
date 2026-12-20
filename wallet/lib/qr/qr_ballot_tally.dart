// The Reserve ballot as the chain counts it, from the blocks the wallet reads (Owner order
// C-1270). Every vote is public in its block: a Reserve transaction of mode vote shows its
// ballot tag and its choice, never its lock or its holder (crypto/qr/reserve_tx.js); the
// Technical Paper, section 11, lists the live Reserve lock counts and the weighted ballot totals
// among what is visible to everyone. So the wallet adds up the same counts the chain does
// (crypto/qr/ledger.js commitBlock and ballotCount) as it reads each block: in the one pass that
// reads the block's lock leaves (qr_lock_book.dart), never again later, and never on the screen.
//
// The ballots, as ledger.js keeps them. The open one: the ballot of the epoch the next block is
// in, or of the epoch that waits for its first lock. And from the first block of the vote cutoff
// to the end of the epoch, the next epoch's, which the votes cast inside the cutoff count for.
// Each ballot tag counts once, with its last choice (a lock may cast up to eight ballots under a
// tag in an epoch). A ballot's bound is the votes of the locks live at any point it is open: a
// π lock one, a 5.17σ lock two (params.js RESERVE_LOCK_VOTES).
//
// A count is shown only when the wallet read every block since its ballot opened (C-519: no
// figure while a book is partial). A wallet file written before the counts were kept, or a state
// gone back to that the wallet cannot match with its own copy of the votes, has its ballots
// marked not read: no count of them is shown, and the next ballot, which the wallet reads from
// its start, is shown in full.
//
// The wallet file. A whole state lists the votes of each ballot (tag, choice, block). A light
// state, one kept to go back to on a reorg, writes only how many there were: it is an earlier
// block of the same chain, so those are the first of the votes the ledger's own state lists, and
// a file does not grow with the square of the chain (the ledger's light states, as for its
// credits). In memory every state keeps its votes, and goes back exactly.
import 'dart:typed_data';

import 'qr_block.dart' show qrKindLock, qrKindReserve, qrLockCoreLen, qrReserveCoreLen;
import 'qr_reserve.dart';
import 'qr_suite.dart';

/// The ballot's choices in the order the screen shows them. The chain's choice byte is the
/// place here + 1: 1 up, 2 hold, 3 down (reserve_tx.js).
const List<String> qrBallotOptions = ['up', 'hold', 'down'];

/// One ballot as the wallet has read it, at the block it has read to.
class QrBallotView {
  const QrBallotView({required this.epoch, required this.height, required this.read, required this.counts, required this.live});

  /// The epoch whose ballot this is. A vote on it names epoch + 1, the epoch its result takes
  /// effect in.
  final int epoch;

  /// The last block read.
  final int height;

  /// Whether the wallet read every block since this ballot opened. Only then are its counts known.
  final bool read;

  /// The votes on each choice, in the order of [qrBallotOptions]; null when not read.
  final List<int>? counts;

  /// The votes the locks live at any point the ballot was open hold, the most it can count;
  /// null when the wallet has not read how many locks are live.
  final int? live;

  /// The votes cast on the ballot, or null when not read.
  int? get cast => counts?.fold<int>(0, (s, n) => s + n);
}

/// One vote in the chain's order, newest first: a state kept to go back to holds the newest it
/// had, and shares the rest with every later one.
class _Vote {
  _Vote(this.tag, this.choice, this.height, this.prev) : n = (prev?.n ?? 0) + 1;
  final String tag;
  final int choice;
  final int height;
  final _Vote? prev;

  /// How many votes up to this one.
  final int n;
}

class _Ballot {
  _Ballot(this.epoch, this.live, this.read, this.head) {
    for (var v = head; v != null; v = v.prev) {
      if (!_last.containsKey(v.tag)) _last[v.tag] = v.choice;
    }
    for (final c in _last.values) {
      counts[c - 1] += 1;
    }
  }

  final int epoch;
  int? live;
  bool read;
  _Vote? head;

  // Each tag's last choice, and the counts they make.
  final Map<String, int> _last = {};
  final List<int> counts = [0, 0, 0];

  void add(String tag, int choice, int height) {
    final was = _last[tag];
    if (was != null) counts[was - 1] -= 1;
    counts[choice - 1] += 1;
    _last[tag] = choice;
    head = _Vote(tag, choice, height, head);
  }

  _Kept keep() => _Kept(epoch, live, read, head, null);
}

/// A ballot as a state to go back to holds it: its votes, or, read from a wallet file's earlier
/// state, only how many (`n`).
class _Kept {
  const _Kept(this.epoch, this.live, this.read, this.head, this.n);
  final int epoch;
  final int? live;
  final bool read;
  final _Vote? head;
  final int? n;

  int get count => n ?? head?.n ?? 0;
}

const int _lockStep = 0, _withdrawStep = 1, _voteStep = 2;

class _Step {
  const _Step(this.kind, this.unit, this.locks, this.tag, this.choice, this.num);
  final int kind;
  final int unit;
  final int locks;
  final String? tag;
  final int choice;
  final int num;
}

/// What a block does to the ballots, worked out with nothing changed.
class QrBallotPlan {
  QrBallotPlan._(this.height, this.cutoff, this.nextEpoch, this.begins, this._steps);
  final int height;

  /// Whether the block is in the vote cutoff: its votes count for the next epoch's ballot.
  final bool cutoff;

  /// The epoch of the ballot the cutoff opens.
  final int nextEpoch;

  /// The epoch that begins after this block, when the block ends one; else null.
  final int? begins;
  final List<_Step> _steps;
}

/// The ballots of the chain as the wallet reads it, block by block.
class QrBallotTally {
  QrBallotTally(this.net);

  final QrReserveNet net;

  /// The last block read.
  int height = 0;

  // The live locks of each unit, or null when the wallet did not read them from block 1.
  List<int>? _units = [0, 0];
  // No lock exists before the first block, so epoch 0 opens with none.
  _Ballot _open = _Ballot(0, 0, true, null);
  _Ballot? _next;
  QrBallotView? _view;

  int? get _liveVotes {
    final u = _units;
    if (u == null) return null;
    var votes = 0;
    for (var i = 0; i < u.length; i++) {
      votes += u[i] * qrLockVotes[i];
    }
    return votes;
  }

  /// What the block at `height` (the next one) does to the ballots, from its items as a
  /// scan-only body has them. `before`: the Reserve epoch as the block finds it; `start`: where
  /// the epoch the block is in starts (null while one waits and this block holds no lock).
  /// Changes nothing.
  QrBallotPlan plan(int height, List<Object?> items, ({int epoch, int? start, bool waiting}) before, int? start) {
    if (height != this.height + 1) throw QrError('qr_ledger_height');
    final cutoff = !before.waiting && this.height - before.start! >= net.voteBlocks;
    final begins = start != null && height == start + net.epochBlocks ? before.epoch + 1 : null;
    final steps = <_Step>[];
    const tail = 4 + 7 * qrDigestLen;
    for (final raw in items) {
      if (raw is! Map) throw QrError('qr_body_item');
      final core = raw['core'];
      if (core is! Uint8List) throw QrError('qr_body_item');
      if (raw['kind'] == qrKindLock) {
        if (core.length != qrLockCoreLen) throw QrError('qr_tx_core_len');
        final unit = core[qrLockCoreLen - 1];
        if (unit >= qrLockVotes.length) throw QrError('qr_lock_unit');
        steps.add(_Step(_lockStep, unit, core[qrLockCoreLen - 2], null, 0, 0));
      } else if (raw['kind'] == qrKindReserve) {
        if (core.length != qrReserveCoreLen) throw QrError('qr_tx_core_len');
        final mode = core[tail + 16];
        if (mode == 1) {
          // A withdrawal shows its unit.
          final unit = core[tail + 17];
          if (unit >= qrLockVotes.length) throw QrError('qr_lock_unit');
          steps.add(_Step(_withdrawStep, unit, 1, null, 0, 0));
        } else if (mode == 3) {
          // A vote shows its tag, its choice, and the number of the epoch its ballot's result
          // takes effect in.
          final choice = core[tail + 18];
          if (choice < 1 || choice > qrBallotOptions.length) throw QrError('qr_reserve_ballot');
          var num = 0;
          for (var i = 7; i >= 0; i--) {
            num = (num << 8) | core[tail + 8 + i];
          }
          final tag = qrHexOf(Uint8List.sublistView(core, 4 + 6 * qrDigestLen, 4 + 7 * qrDigestLen));
          steps.add(_Step(_voteStep, 0, 0, tag, choice, num));
        }
      }
    }
    return QrBallotPlan._(height, cutoff, before.epoch + 1, begins, steps);
  }

  /// Take the block of `plan`: the block held, and nothing can fail here.
  void apply(QrBallotPlan p) {
    if (p.height != height + 1) throw QrError('qr_ledger_height');
    // The first block of the cutoff opens the next epoch's ballot on the locks live before it.
    if (p.cutoff && _next == null) _next = _Ballot(p.nextEpoch, _liveVotes, true, null);
    for (final s in p._steps) {
      switch (s.kind) {
        case _lockStep:
          // Every lock made may vote, from the epoch it is made in: each ballot open counts its votes.
          final votes = s.locks * qrLockVotes[s.unit];
          final made = _units;
          if (made != null) made[s.unit] += s.locks;
          _open.live = _open.live == null ? null : _open.live! + votes;
          final n = _next;
          if (n != null) n.live = n.live == null ? null : n.live! + votes;
        case _withdrawStep:
          // A ballot keeps its bound; the next one opens on the locks live then.
          final u = _units;
          if (u != null) {
            if (u[s.unit] < 1) {
              _units = null;
            } else {
              u[s.unit] -= 1;
            }
          }
        default:
          final b = p.cutoff ? _next! : _open;
          // A vote names the epoch after the one whose ballot it counts on. One that does not is
          // a clock that is not the chain's: that ballot's counts are not shown.
          if (s.num != b.epoch + 1) b.read = false;
          b.add(s.tag!, s.choice, p.height);
      }
    }
    // The epoch that ends: the next epoch's ballot, with the votes its cutoff cast, is the open
    // one from now. (A clock with no cutoff opens it here, on the locks live.)
    final begins = p.begins;
    if (begins != null) {
      _open = _next ?? _Ballot(begins, _liveVotes, true, null);
      _next = null;
    }
    height = p.height;
    _view = null;
  }

  /// The ballot a vote in the next block counts on, as read so far: the open one inside its vote
  /// window, the next epoch's inside the cutoff, and while an epoch waits for its first lock the
  /// one that waits with it. `clock`: the Reserve epoch as the next block finds it.
  QrBallotView view(({int epoch, int? start, bool waiting}) clock) {
    final kept = _view;
    if (kept != null) return kept;
    QrBallotView of(_Ballot b) => QrBallotView(epoch: b.epoch, height: height, read: b.read, counts: b.read ? List.unmodifiable(b.counts) : null, live: b.live);
    final QrBallotView v;
    final counts = clock.waiting ? _open.epoch : (height - clock.start! >= net.voteBlocks ? clock.epoch + 1 : clock.epoch);
    final n = _next;
    if (_open.epoch == counts) {
      v = of(_open);
    } else if (n != null && n.epoch == counts) {
      v = of(n);
    } else if (n == null && counts == _open.epoch + 1) {
      // The next block is the first of the cutoff: it opens this ballot, with no vote yet.
      v = QrBallotView(epoch: counts, height: height, read: true, counts: const [0, 0, 0], live: _liveVotes);
    } else {
      v = QrBallotView(epoch: counts, height: height, read: false, counts: null, live: null);
    }
    return _view = v;
  }

  /// The ballots at this block. `light`: a state kept to go back to, written with how many votes
  /// each ballot had rather than the votes.
  QrBallotTallySnapshot snapshot({bool light = false}) =>
      QrBallotTallySnapshot._(light, height, _units == null ? null : List.unmodifiable(_units!), _open.keep(), _next?.keep());

  /// Go back to a saved state. A ballot that state holds only the count of (a wallet file's
  /// earlier state) takes its votes from this tally's own copy of the same ballot: the first
  /// ones, up to that state's block. When they are not that many, the ballot is not read.
  void restore(QrBallotTallySnapshot s) {
    final mine = [_open, ?_next];
    _Ballot back(_Kept k) {
      final n = k.n;
      if (n == null) return _Ballot(k.epoch, k.live, k.read, k.head);
      _Ballot? same;
      for (final b in mine) {
        if (b.epoch == k.epoch) same = b;
      }
      var v = same?.head;
      while (v != null && v.height > s.height) {
        v = v.prev;
      }
      final ok = (v?.n ?? 0) == n && (same?.read ?? true);
      return _Ballot(k.epoch, k.live, k.read && ok, ok ? v : null);
    }

    final keptNext = s._next, keptUnits = s._units;
    final open = back(s._open);
    final next = keptNext == null ? null : back(keptNext);
    _open = open;
    _next = next;
    _units = keptUnits == null ? null : List.of(keptUnits);
    height = s.height;
    _view = null;
  }

  /// A state from a wallet file written before the counts were kept, at `height`: the ballots
  /// the clock says are open there, not read, and the live locks not known.
  void unread(int height, ({int epoch, int? start, bool waiting}) clock) {
    _units = null;
    _open = _Ballot(clock.epoch, null, false, null);
    // The cutoff's first block opened the next ballot when that block has been read.
    _next = !clock.waiting && height - 1 - clock.start! >= net.voteBlocks ? _Ballot(clock.epoch + 1, null, false, null) : null;
    this.height = height;
    _view = null;
  }
}

/// The ballots at one block, to go back to (a reorg) or to save.
class QrBallotTallySnapshot {
  QrBallotTallySnapshot._(this.light, this.height, this._units, this._open, this._next);

  /// Whether the wallet file's form of this state says how many votes each ballot had, not which.
  final bool light;
  final int height;
  final List<int>? _units;
  final _Kept _open;
  final _Kept? _next;

  /// The same state in its light form.
  QrBallotTallySnapshot lighten() => light ? this : QrBallotTallySnapshot._(true, height, _units, _open, _next);

  /// The wallet file's form, an optional part of the lock book's: each ballot's votes, or in the
  /// light form how many. A state read from a file is written as it was read.
  Map<String, Object?> toJson() {
    Map<String, Object?> one(_Kept k) {
      final listed = !light && k.n == null;
      final votes = <List<Object>>[];
      if (listed) {
        for (var v = k.head; v != null; v = v.prev) {
          votes.add([v.tag, v.choice, v.height]);
        }
      }
      return {
        'epoch': k.epoch,
        'live': k.live,
        'read': k.read,
        if (listed) 'votes': votes.reversed.toList() else 'n': k.count,
      };
    }

    final next = _next;
    return {
      'units': _units,
      'open': one(_open),
      'next': next == null ? null : one(next),
    };
  }

  /// Read back from [toJson], for a lock book at `height`. What is not the form is qr_state_shape.
  factory QrBallotTallySnapshot.fromJson(Object? j, int height) {
    Never shape() => throw QrError('qr_state_shape');
    if (j is! Map) shape();
    final rawUnits = j['units'];
    List<int>? units;
    if (rawUnits != null) {
      if (rawUnits is! List || rawUnits.length != qrLockVotes.length || rawUnits.any((x) => x is! int || x < 0)) shape();
      units = List.unmodifiable(rawUnits.cast<int>());
    }
    _Kept one(Object? b) {
      if (b is! Map) shape();
      final epoch = b['epoch'], live = b['live'], read = b['read'], votes = b['votes'], n = b['n'];
      if (epoch is! int || epoch < 0 || (live != null && (live is! int || live < 0)) || read is! bool) shape();
      if ((votes == null) == (n == null)) shape();
      if (n != null) {
        if (n is! int || n < 0) shape();
        return _Kept(epoch, live as int?, read, null, n);
      }
      if (votes is! List) shape();
      _Vote? head;
      for (final v in votes) {
        if (v is! List || v.length != 3) shape();
        final tag = v[0], choice = v[1], at = v[2];
        if (tag is! String || choice is! int || choice < 1 || choice > qrBallotOptions.length || at is! int || at < 1 || at > height) shape();
        if (head != null && at < head.height) shape();
        try {
          if (qrHexOf(qrHexBytes(tag, qrDigestLen)) != tag) shape();
        } on QrError {
          shape();
        }
        head = _Vote(tag, choice, at, head);
      }
      return _Kept(epoch, live as int?, read, head, null);
    }

    final open = one(j['open']);
    final rawNext = j['next'];
    final next = rawNext == null ? null : one(rawNext);
    if (next != null && next.epoch != open.epoch + 1) shape();
    return QrBallotTallySnapshot._(false, height, units, open, next);
  }
}
