// Epoch-end relock ("Lock full funds"). The chain has no lock funded from the
// vault, so a relock is two chain actions by this wallet:
//   1. withdraw the matured leaves (the Withdraw path, postMaturedWithdraws);
//   2. lock again, funded only from the notes those withdraws paid out, once
//      they are spendable, and from the change of these same locks.
// Spendable never funds a relock lock. The signed intent is kept on disk
// beside the vote plan until it is done, so a restart never turns it into a
// Spendable-funded lock. The lock names its notes (postReserveDeposit
// onlyInputs): the pick, the pads and the cover check keep to them.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'shear_ledger.dart' show ShearLedger, noteFree, noteNanosExact;
import 'shear_levy.dart' show builtLockFeeNanos;
import 'shear_reserve.dart' show kPiSheNanos, postReserveDeposit, reserveLockLeaves, ReserveDepositResult, ShearReserve;
import 'shear_vote_plan.dart' show saveWalletVotePlan;

/// The relock file, in the vote plan's app-private folder.
const kRelockPlanName = 'relock-plan.json';

const kRelockNoneMatured = 'No matured locks to lock again. Nothing was signed.';

const kRelockSignTitle = 'Sign Reserve relock';

const kRelockLockLater = 'The locks are signed once the withdrawn coins are confirmed.';

const kRelockNotSaved = 'The relock could not be saved on this device. Nothing was signed.';

String _locksWord(int n) => n == 1 ? 'lock' : 'locks';

/// The withdrawn coins of [matured] leaves pay no new lock and its fee.
String relockNoCoverCopy(int matured) =>
    'The withdrawn coins of $matured matured ${_locksWord(matured)} cannot cover a new lock and its fee. Nothing was signed.';

/// The sign dialog. The fees are the real ones, already formatted.
String relockSignCopy({
  required int matured,
  required int locks,
  required String withdrawFee,
  required String lockFee,
}) {
  final rest = locks < matured
      ? 'The withdrawn coins cover $locks of $matured locks after the lock fees. The rest stays Spendable.'
      : 'The withdrawn coins cover all $matured locks after the lock fees.';
  return 'Withdraw $matured matured ${_locksWord(matured)} from The Reserve, then lock again from the withdrawn coins only.\n'
      'Withdraw fee $withdrawFee SHE each, from Continuum spendable. Lock fee $lockFee SHE each, from the withdrawn coins.\n'
      '$rest\n'
      '$kRelockLockLater';
}

/// Lock leaves of this wallet whose latest epoch is behind [currentEpoch]:
/// the leaves a withdraw retires now. Spendable is not counted.
int relockMaturedLeaves(List<Map<String, dynamic>> notes, int currentEpoch) =>
    _maturedLeaves(notes, currentEpoch).length;

List<Map<String, Object?>> _maturedLeaves(List<Map<String, dynamic>> notes, int currentEpoch) {
  if (currentEpoch <= 0) return const [];
  final live = [
    for (final n in notes)
      if (n['spent'] != true && n['reorged'] != true) n,
  ];
  final leaves = reserveLockLeaves(live);
  if (leaves == null) return const [];
  final out = <Map<String, Object?>>[];
  for (final leaf in leaves) {
    final epochs = leaf['epochs'];
    if (epochs is! List) continue;
    int? latest;
    for (final raw in epochs) {
      final epoch = raw is int ? raw : (raw is num ? raw.toInt() : null);
      if (epoch == null) continue;
      if (latest == null || epoch > latest) latest = epoch;
    }
    if (latest != null && latest < currentEpoch) out.add(leaf);
  }
  return out;
}

/// The principal the relock's first withdraw posts. A withdraw run posts one
/// portal with all of its matured leaves (postMaturedWithdraws), and which
/// portal's slot comes first is not known here, so this is the largest
/// portal's matured principal. A leaf naming neither portal nor lock index
/// counts alone. The arrival stub is read with the tranche book at the post.
int relockFirstWithdrawNanos(List<Map<String, dynamic>> notes, int currentEpoch) {
  final byPortal = <String, int>{};
  var n = 0;
  for (final leaf in _maturedLeaves(notes, currentEpoch)) {
    final pid = leaf['portalId'];
    final idx = leaf['lockIndex'];
    final key = pid is String && pid.isNotEmpty
        ? 'p:${pid.toLowerCase()}'
        : (idx is int ? 'i:$idx' : 'n:${n++}');
    final each = leaf['amount'];
    byPortal[key] = (byPortal[key] ?? 0) + (each is int && each > 0 ? each : 0);
  }
  var most = 0;
  for (final v in byPortal.values) {
    if (v > most) most = v;
  }
  return most;
}

/// What one relock lock takes from the coins it may use: one π, the lock
/// fee, and one unit (the seal refuses a zero change).
BigInt relockLockUnit([int? levyPerLock]) =>
    BigInt.from(kPiSheNanos) + BigInt.from(levyPerLock ?? builtLockFeeNanos()) + BigInt.one;

class RelockPlan {
  const RelockPlan({
    required this.matured,
    required this.locks,
    required this.proceedsNanos,
    required this.remainderNanos,
  });

  /// Matured leaves the relock withdraws.
  final int matured;

  /// Whole π locks the withdrawn coins pay, never more than [matured].
  final int locks;
  final BigInt proceedsNanos;

  /// What stays Spendable after the locks and their fees.
  final BigInt remainderNanos;
}

/// The relock from the withdrawn coins alone. The locks run one after the
/// other on the change of the last, so k locks need k times (π + fee) and
/// one unit of change left at the end.
RelockPlan planRelock({
  required int matured,
  required List<BigInt> proceeds,
  int? levyPerLock,
}) {
  final levy = levyPerLock ?? builtLockFeeNanos();
  final n = matured < 0 ? 0 : matured;
  var sum = BigInt.zero;
  for (final p in proceeds) {
    if (p > BigInt.zero) sum += p;
  }
  final each = BigInt.from(kPiSheNanos) + BigInt.from(levy);
  var locks = 0;
  if (n > 0 && sum > BigInt.zero && each > BigInt.zero) {
    final cover = (sum - BigInt.one) ~/ each;
    locks = cover > BigInt.from(n) ? n : cover.toInt();
  }
  return RelockPlan(
    matured: n,
    locks: locks,
    proceedsNanos: sum,
    remainderNanos: sum - BigInt.from(locks) * each,
  );
}

/// One withdraw this relock posted, and the payout note it left.
class RelockPayout {
  const RelockPayout({required this.tx, required this.commit, required this.nanos, required this.leaves});

  final String tx;

  /// The payout note's commit, 64 hex.
  final String commit;

  /// Principal and arrival stub, as the post settled them.
  final int nanos;

  /// Leaves the withdraw retired.
  final int leaves;

  Map<String, Object?> toJson() => {'tx': tx, 'commit': commit, 'nanos': nanos, 'leaves': leaves};
}

/// The signed relock, kept until it is done.
class RelockRecord {
  RelockRecord({
    required this.epoch,
    required this.matured,
    List<RelockPayout>? payouts,
    List<String>? changes,
    this.locked = 0,
  })  : payouts = payouts ?? <RelockPayout>[],
        changes = changes ?? <String>[];

  /// The chain epoch the relock was signed in.
  final int epoch;

  /// Matured leaves counted at signing.
  final int matured;
  final List<RelockPayout> payouts;

  /// Change of this relock's own locks: withdrawn coins, still the relock's.
  final List<String> changes;

  /// Relock locks posted.
  int locked;

  Map<String, Object?> toJson() => {
        'v': 1,
        'kind': 'relock',
        'epoch': epoch,
        'matured': matured,
        'payouts': [for (final p in payouts) p.toJson()],
        'changes': List<String>.of(changes),
        'locked': locked,
      };

  /// Null for anything not written by [toJson].
  static RelockRecord? fromJson(Object? raw) {
    if (raw is! Map || raw['kind'] != 'relock' || raw['v'] != 1) return null;
    final epoch = raw['epoch'];
    final matured = raw['matured'];
    final locked = raw['locked'];
    final payouts = raw['payouts'];
    final changes = raw['changes'];
    if (epoch is! int || matured is! int || matured < 1 || locked is! int || locked < 0) return null;
    if (payouts is! List || changes is! List) return null;
    final outPayouts = <RelockPayout>[];
    for (final row in payouts) {
      if (row is! Map) return null;
      final tx = row['tx'];
      final commit = _hex64(row['commit']);
      final nanos = row['nanos'];
      final leaves = row['leaves'];
      if (tx is! String || commit == null || nanos is! int || nanos < 0 || leaves is! int || leaves < 0) return null;
      outPayouts.add(RelockPayout(tx: tx, commit: commit, nanos: nanos, leaves: leaves));
    }
    final outChanges = <String>[];
    for (final row in changes) {
      final commit = _hex64(row);
      if (commit == null) return null;
      outChanges.add(commit);
    }
    return RelockRecord(epoch: epoch, matured: matured, payouts: outPayouts, changes: outChanges, locked: locked);
  }

  /// Records a posted withdraw by the payout note it left in [notes] (kind
  /// withdraw, payoutOf the tx id). False when no such note is in the book.
  bool notePayout(List<Map<String, dynamic>> notes, String txId, {required int principal, required int payout}) {
    for (final n in notes) {
      if ((n['kind'] ?? '').toString() != 'withdraw') continue;
      if ((n['payoutOf'] ?? '').toString() != txId) continue;
      final commit = _hex64(n['commit']);
      if (commit == null) continue;
      if (payouts.any((p) => p.commit == commit)) return true;
      payouts.add(RelockPayout(
        tx: txId,
        commit: commit,
        nanos: payout,
        leaves: principal ~/ kPiSheNanos,
      ));
      return true;
    }
    return false;
  }
}

String relockPath(String dir) => '$dir${Platform.pathSeparator}$kRelockPlanName';

/// Saved the way the vote plan is (owner-only file, atomic replace).
void saveRelockRecord(String dir, RelockRecord record) =>
    saveWalletVotePlan(dir, record.toJson(), replace: true, name: kRelockPlanName);

RelockRecord? loadRelockRecord(String dir) {
  final path = relockPath(dir);
  if (FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.file) return null;
  try {
    return RelockRecord.fromJson(jsonDecode(File(path).readAsStringSync()));
  } catch (_) {
    return null;
  }
}

void clearRelockRecord(String dir) {
  final file = File(relockPath(dir));
  if (FileSystemEntity.typeSync(file.path, followLinks: false) == FileSystemEntityType.file) {
    file.deleteSync();
  }
}

enum RelockStep { withdraw, lock, wait, done }

/// Where a relock stands against the book.
class RelockView {
  const RelockView({
    required this.matured,
    required this.withdrawn,
    required this.locked,
    required this.want,
    required this.readyNanos,
    required this.readyInputs,
    required this.next,
  });

  final int matured;

  /// Leaves retired by withdraws still in the book.
  final int withdrawn;
  final int locked;

  /// Locks the withdrawn coins pay ([planRelock]).
  final int want;

  /// The relock's own coins a lock may take now.
  final BigInt readyNanos;
  final List<String> readyInputs;
  final RelockStep next;
}

/// The next relock step. [maturedNow]: matured leaves still in the book
/// ([relockMaturedLeaves]). [usable]: the note law Spendable uses. Only the
/// payout notes of the relock's withdraws and the change of its own locks
/// are ever inputs; no other note is looked at.
RelockView relockViewOf(
  RelockRecord record,
  List<Map<String, dynamic>> notes, {
  required bool Function(Map<String, dynamic> note) usable,
  required int maturedNow,
  int? levyPerLock,
}) {
  final rows = <String, List<Map<String, dynamic>>>{};
  for (final n in notes) {
    final commit = _hex64(n['commit']);
    if (commit == null) continue;
    (rows[commit] ??= <Map<String, dynamic>>[]).add(n);
  }
  // A withdraw the chain dropped takes its payout note with it: its leaves
  // count as not withdrawn, so they are withdrawn again.
  final live = [for (final p in record.payouts) if (rows.containsKey(p.commit)) p];
  var withdrawn = 0;
  var inFlight = false;
  for (final p in live) {
    withdrawn += p.leaves;
    final mine = rows[p.commit]!;
    final mined = mine.any((n) => n['height'] is num && (n['height'] as num) >= 1);
    final unspent = mine.any((n) => n['spent'] != true);
    if (!mined && unspent) inFlight = true;
  }
  final allowed = <String>{for (final p in live) p.commit, ...record.changes};
  var ready = BigInt.zero;
  final readyInputs = <String>[];
  var pending = false;
  for (final commit in allowed) {
    final mine = rows[commit];
    if (mine == null) continue;
    var counted = false;
    for (final n in mine) {
      // A spent or held row is neither ready nor waiting; the note law
      // (usable) decides the rest.
      if (!noteFree(n)) continue;
      if (!usable(n)) {
        pending = true;
        continue;
      }
      if (counted) continue;
      final units = noteNanosExact(n);
      if (units == null || units <= BigInt.zero) continue;
      ready += units;
      readyInputs.add(commit);
      counted = true;
    }
  }
  final want = planRelock(
    matured: withdrawn < record.matured ? withdrawn : record.matured,
    proceeds: [for (final p in live) BigInt.from(p.nanos)],
    levyPerLock: levyPerLock,
  ).locks;
  RelockStep next;
  if (withdrawn < record.matured && maturedNow > 0) {
    next = inFlight ? RelockStep.wait : RelockStep.withdraw;
  } else if (record.locked >= want) {
    next = RelockStep.done;
  } else if (ready >= relockLockUnit(levyPerLock)) {
    next = RelockStep.lock;
  } else if (pending || inFlight) {
    next = RelockStep.wait;
  } else {
    next = RelockStep.done;
  }
  return RelockView(
    matured: record.matured,
    withdrawn: withdrawn,
    locked: record.locked,
    want: want,
    readyNanos: ready,
    readyInputs: readyInputs,
    next: next,
  );
}

String relockPendingCopy(RelockView view) =>
    'Relock pending: ${view.withdrawn} of ${view.matured} matured locks withdrawn, ${view.locked} locked again. '
    'The next step waits for confirmations.';

String relockDoneCopy(RelockView view) {
  if (view.locked < 1) return 'Relock done: no lock was made. The withdrawn coins stay Spendable.';
  if (view.locked < view.matured) {
    return 'Relock done: ${view.locked} of ${view.matured} locks locked again. The rest stays Spendable.';
  }
  return 'Relock done: ${view.locked} ${_locksWord(view.locked)} locked again.';
}

/// Step 2: one π lock funded only by [RelockView.readyInputs]. A posted lock
/// is counted, and its change is kept as the relock's own coin.
Future<ReserveDepositResult> postRelockLock(
  ShearLedger ledger, {
  required ShearReserve reserve,
  required RelockRecord record,
  required RelockView view,
  required String restFrame,
  String? paymentCode,
  required String dest,
  required int depth,
  Uint8List? spendSeed,
  bool local = false,
  bool publicIpConsent = false,
}) async {
  if (view.next != RelockStep.lock || view.readyInputs.isEmpty) {
    return const ReserveDepositResult(posted: false, remark: kRelockLockLater);
  }
  final before = ledger.lastSealedLock;
  final result = await postReserveDeposit(
    ledger: ledger,
    reserve: reserve,
    restFrame: restFrame,
    paymentCode: paymentCode,
    dest: dest,
    nanos: BigInt.from(kPiSheNanos),
    depth: depth,
    spendSeed: spendSeed,
    local: local,
    publicIpConsent: publicIpConsent,
    // Only the relock's own coins; no other note is picked, padded or moved.
    onlyInputs: view.readyInputs,
  );
  if (!result.posted) return result;
  record.locked += 1;
  final built = ledger.lastSealedLock;
  if (built != null && !identical(built, before)) {
    final change = built['change'];
    final commit = change is Map ? _hex64(change['commit']) : null;
    if (commit != null && !record.changes.contains(commit)) record.changes.add(commit);
  }
  return result;
}

String? _hex64(Object? raw) {
  if (raw is String) {
    final hex = raw.replaceFirst(RegExp(r'^0x'), '').toLowerCase();
    return RegExp(r'^[0-9a-f]{64}$').hasMatch(hex) ? hex : null;
  }
  if (raw is List<int> && raw.length == 32) {
    final out = StringBuffer();
    for (final b in raw) {
      out.write((b & 0xff).toRadixString(16).padLeft(2, '0'));
    }
    return out.toString();
  }
  return null;
}
