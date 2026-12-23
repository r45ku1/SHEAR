// Automatic coin choice on a chain whose every transaction is 2 inputs and 2 outputs
// (crypto/qr/tx.js), where a new note is spendable only once an anchor 9 to 16 blocks on holds
// it (crypto/qr/ledger.js anchorHeights). Owner rulings of 21 Dec 2026 (card mainnet-wallet-ux):
//
// - A send that two coins cannot pay is paid in up to [qrPayMaxTxs] transactions that all go in
//   the next block: no wait, the payee gets one note per transaction.
// - Only when that cannot pay it, or for a lock (one transaction must carry the whole lock), the
//   wallet merges coins two into one first, as many merges at once as the next step needs, and
//   waits for an anchor to hold the merged coins before the next step.
// - While the wallet is open at the tip and holds more than [qrBackgroundKeep] coins it merges
//   its smallest coins, so a lock seldom has to wait.
//
// Nothing here builds, proves or sends: it is the plan, from the coins' places and values only.
// The coins given are the ones a send may use now (unspent, SHE, held by the newest anchor, not
// held by a transaction on its way).
import 'dart:math';

/// A coin as the plan sees it: its place in the note tree and its value in units.
typedef QrCoin = ({int position, BigInt value});

/// The most transactions one send is paid in: the node takes a burst of 4 hand-ins on one link
/// before it asks the wallet to wait (sentinel/src/wallet_service.js WALLET_SUBMIT.burst).
const int qrPayMaxTxs = 4;

/// Background merging keeps the wallet at this many coins or fewer (Owner ruling, 21 Dec 2026).
const int qrBackgroundKeep = 8;

/// A merge is worth its levy only when the levy is at most a thousandth of what it merges.
const int qrMergeLevyShare = 1000;

/// The levy of a merge the wallet makes by itself: the levy of every send the forms make
/// (qr_send_panel.dart kQrSendLevy).
final BigInt qrMergeLevy = BigInt.from(1000);

/// Rounds at the tip (one every 10 s) with nothing asked of the wallet before it merges by
/// itself: five minutes at least; the controller draws the wait from this to twice this.
const int qrBackgroundIdleRounds = 30;

/// One transaction of a send: the coins it spends, what it pays the payee, and its change.
class QrPayPart {
  const QrPayPart(this.positions, this.amount, this.change);
  final List<int> positions;
  final BigInt amount;
  final BigInt change;

  @override
  String toString() => 'QrPayPart($positions, $amount, $change)';
}

/// One step of merging: the pairs of coins to merge now (all in the next block), how many
/// steps there are in all from here, this one counted, and how many merges in all.
class QrMergeStep {
  const QrMergeStep(this.pairs, this.steps, {this.merges = 0});
  final List<List<int>> pairs;
  final int steps;

  /// Every merge the goal takes from here, over all its steps: each pays one levy.
  final int merges;
}

final Random _secure = Random.secure();

/// A number from 0 up to, not including, `max` that nobody else can guess (`max` at least 1).
BigInt qrSecureBelow(BigInt max) {
  if (max <= BigInt.one) return BigInt.zero;
  // Sixteen bits more than `max` has: the fold to the range is then as good as even.
  final bytes = (max.bitLength + 16 + 7) ~/ 8;
  var r = BigInt.zero;
  for (var i = 0; i < bytes; i++) {
    r = (r << 8) | BigInt.from(_secure.nextInt(256));
  }
  return r % max;
}

/// The coins one transaction of `need` (amount and levy) spends: the smallest single coin that
/// covers it, else the two coins that cover it with the least change. Null when two coins cannot.
List<int>? qrChooseCoins(List<QrCoin> coins, BigInt need) {
  final sorted = List<QrCoin>.of(coins)..sort((a, b) => a.value.compareTo(b.value));
  for (final c in sorted) {
    if (c.value >= need) return [c.position];
  }
  // The pair of least sum that covers it, in one pass from both ends (n log n for the sort):
  // for the smallest coin i that some coin j pairs with, the smallest such j; then the next i.
  // Ties go as a scan from the smallest coin would take them: the smallest i, then its smallest j.
  List<int>? best;
  BigInt? least;
  var bestI = -1;
  var i = 0, j = sorted.length - 1;
  while (i < j) {
    final sum = sorted[i].value + sorted[j].value;
    if (sum < need) {
      i++;
      continue;
    }
    if (least == null || sum < least || (sum == least && i == bestI)) {
      least = sum;
      bestI = i;
      best = [sorted[i].position, sorted[j].position];
    }
    j--;
  }
  return best;
}

BigInt _sum(Iterable<QrCoin> coins) => coins.fold(BigInt.zero, (s, c) => s + c.value);

/// How a send of `amount` with levy `fee` a transaction is paid now: one transaction when two
/// coins pay it, else the fewest transactions up to `maxTxs`: the first each spend two of the
/// largest coins, the last the fewest that cover the rest, and the change each leaves is drawn
/// (`draw`, a number below its argument; the wallet's own secure draw when not given), so each
/// leaves change (none pays two coins whole) and what the parts pay does not follow the sizes of
/// the sender's coins. Null when `maxTxs` transactions cannot pay it from these coins.
List<QrPayPart>? qrSplitPay(List<QrCoin> coins, BigInt amount, BigInt fee, {int maxTxs = qrPayMaxTxs, BigInt Function(BigInt max)? draw}) {
  if (amount <= BigInt.zero || fee <= BigInt.zero) return null;
  final byValue = {for (final c in coins) c.position: c.value};
  QrPayPart last(List<int> positions, BigInt pay) {
    final total = positions.fold(BigInt.zero, (s, p) => s + byValue[p]!);
    return QrPayPart(positions, pay, total - pay - fee);
  }

  final one = qrChooseCoins(coins, amount + fee);
  if (one != null) return [last(one, amount)];
  final desc = List<QrCoin>.of(coins)..sort((a, b) => b.value.compareTo(a.value));
  for (var k = 2; k <= maxTxs && 2 * (k - 1) < desc.length; k++) {
    final parts = <QrPayPart>[];
    var paid = BigInt.zero;
    var ok = true;
    for (var i = 0; i < k - 1; i++) {
      final a = desc[2 * i], b = desc[2 * i + 1];
      final pay = a.value + b.value - fee;
      if (pay <= BigInt.zero) {
        ok = false;
        break;
      }
      parts.add(QrPayPart([a.position, b.position], pay, BigInt.zero));
      paid += pay;
    }
    if (!ok || paid >= amount) continue;
    final rest = amount - paid;
    final tail = qrChooseCoins(desc.sublist(2 * (k - 1)), rest + fee);
    if (tail == null) continue;
    return _spread([...parts, last(tail, rest)], amount, byValue, fee, draw ?? qrSecureBelow);
  }
  return null;
}

// The coins of a split send are chosen above; the change each part leaves is drawn here. Paid in
// proportion to what each part can pay, the parts would tell the payee the ratio of the sender's
// coin sums (with equal coins, the coin size). So the slack, what the coins hold over the amount
// and the levies, is dealt out as change part by part: each part's change is drawn from one unit
// up to all but one unit of what the part holds, within what leaves every later part room for
// the same, and the last part takes the rest. A part that paid two coins whole would tell the
// payee their sum: none does when there is a unit of slack a part.
List<QrPayPart> _spread(List<QrPayPart> parts, BigInt amount, Map<int, BigInt> byValue, BigInt fee, BigInt Function(BigInt max) draw) {
  final k = parts.length;
  final caps = [for (final p in parts) p.positions.fold(BigInt.zero, (s, q) => s + byValue[q]!) - fee];
  final total = caps.fold(BigInt.zero, (s, c) => s + c);
  var slack = total - amount;
  // Under one unit of slack a part, or a part that could pay nothing: no room to leave change in each.
  if (slack < BigInt.from(k) || caps.any((c) => c < BigInt.two) || amount < BigInt.from(k)) return parts;
  // What the parts after i can take as change at most: all but one unit of each.
  final after = List<BigInt>.filled(k + 1, BigInt.zero);
  for (var i = k - 1; i >= 0; i--) {
    after[i] = after[i + 1] + caps[i] - BigInt.one;
  }
  // Dealt evenly: k-1 different cuts of the slack, drawn alike, and the pieces between them are
  // the changes, so no part's change is on average smaller than another's (a draw part by part
  // leaves the later parts a half, a quarter, an eighth, and the largest part then sits close
  // to the sum of its coins). When the cuts do not come out different, or a piece is not below
  // what its part holds, the parts are drawn one by one as below.
  final even = _cuts(k, slack, draw);
  if (even != null && [for (var i = 0; i < k; i++) even[i] < caps[i]].every((ok) => ok)) {
    return [for (var i = 0; i < k; i++) QrPayPart(parts[i].positions, caps[i] - even[i], even[i])];
  }
  final out = <QrPayPart>[];
  for (var i = 0; i < k; i++) {
    final BigInt change;
    if (i == k - 1) {
      change = slack;
    } else {
      var low = slack - after[i + 1];
      if (low < BigInt.one) low = BigInt.one;
      var high = slack - BigInt.from(k - 1 - i);
      if (caps[i] - BigInt.one < high) high = caps[i] - BigInt.one;
      if (high < low) return parts;
      final drawn = draw(high - low + BigInt.one);
      if (drawn < BigInt.zero || drawn > high - low) return parts;
      change = low + drawn;
    }
    if (change < BigInt.one || change >= caps[i]) return parts;
    out.add(QrPayPart(parts[i].positions, caps[i] - change, change));
    slack -= change;
  }
  return out;
}

// k pieces of `slack`, each of one unit or more, from k-1 different cuts drawn in 1..slack-1;
// null when the draws do not give k-1 different cuts.
List<BigInt>? _cuts(int k, BigInt slack, BigInt Function(BigInt max) draw) {
  final room = slack - BigInt.one;
  if (k < 2 || room < BigInt.from(k - 1)) return null;
  final cuts = <BigInt>{};
  for (var tries = 0; cuts.length < k - 1 && tries < 8 * k; tries++) {
    final d = draw(room);
    if (d < BigInt.zero || d >= room) return null;
    cuts.add(d + BigInt.one);
  }
  if (cuts.length < k - 1) return null;
  final sorted = cuts.toList()..sort();
  final out = <BigInt>[];
  var prev = BigInt.zero;
  for (final c in sorted) {
    out.add(c - prev);
    prev = c;
  }
  out.add(slack - prev);
  return out;
}

/// The most a goal can have from these coins once merged down to `target` coins with levy `fee`
/// a merge: every coin worth more than a levy, less the levies of the merges.
BigInt qrMergeReach(List<QrCoin> coins, BigInt fee, {required int target}) {
  final kept = [for (final c in coins) if (c.value > fee) c];
  final merges = kept.length > target ? kept.length - target : 0;
  return _sum(kept) - fee * BigInt.from(merges);
}

/// The merges a goal of `need` that must end in at most `target` coins asks for now, with levy
/// `fee` a merge: the fewest of the largest coins whose value, less the levies of the merges that
/// bring them down to `target` coins, covers `need`; of those, the smallest merged in pairs, as
/// many pairs as bring the count down fastest without going under `target`. Null when these
/// coins cannot cover `need` at all, or the merges' levies would be more than a thousandth of
/// `need` (coins too small to be worth merging). No pairs when `target` coins already do.
QrMergeStep? qrMergeStep(List<QrCoin> coins, BigInt need, BigInt fee, {required int target}) {
  if (target < 2 || need <= BigInt.zero || fee <= BigInt.zero) return null;
  // A coin worth no more than a merge's levy is never merged: it would cost more than it brings.
  final desc = [for (final c in coins) if (c.value > fee) c]..sort((a, b) => b.value.compareTo(a.value));
  // The sum of the n largest, kept as n grows: summed anew for each n, a wallet of 20,000 coins
  // froze its screen for seconds at every round of a goal.
  var sum = BigInt.zero;
  for (var n = 1; n <= desc.length; n++) {
    sum += desc[n - 1].value;
    final merges = n > target ? n - target : 0;
    if (sum - fee * BigInt.from(merges) < need) continue;
    if (merges == 0) return const QrMergeStep([], 0);
    if (fee * BigInt.from(merges) * BigInt.from(qrMergeLevyShare) > need) return null;
    final now = (n ~/ 2) < merges ? n ~/ 2 : merges;
    // The smallest of the chosen first: desc[n - 1] is the smallest.
    final pairs = [
      for (var i = 0; i < now; i++) [desc[n - 1 - 2 * i].position, desc[n - 2 - 2 * i].position],
    ];
    return QrMergeStep(pairs, qrMergeSteps(n, target), merges: merges);
  }
  return null;
}

/// How many steps of merging bring `count` coins down to `target`: each step merges as many
/// pairs at once as it can without going under `target`.
int qrMergeSteps(int count, int target) {
  var m = count;
  var steps = 0;
  while (m > target) {
    final now = (m ~/ 2) < (m - target) ? m ~/ 2 : m - target;
    m -= now;
    steps += 1;
  }
  return steps;
}

/// The merges the wallet makes by itself now: none while it holds [keep] coins or fewer; else its
/// smallest coins in pairs, as many as bring it to `keep`, leaving out any pair whose levy is more
/// than a thousandth of what it merges, and never so many that less than half of the coins'
/// value stays free to send while the merges wait for their anchor.
List<List<int>> qrBackgroundMerges(List<QrCoin> coins, BigInt fee, {int keep = qrBackgroundKeep}) {
  if (coins.length <= keep || fee <= BigInt.zero) return const [];
  final asc = List<QrCoin>.of(coins)..sort((a, b) => a.value.compareTo(b.value));
  final total = _sum(asc);
  final want = (asc.length ~/ 2) < (asc.length - keep) ? asc.length ~/ 2 : asc.length - keep;
  final pairs = <List<int>>[];
  var held = BigInt.zero;
  for (var i = 0; i < want; i++) {
    final a = asc[2 * i], b = asc[2 * i + 1];
    final sum = a.value + b.value;
    if (fee * BigInt.from(qrMergeLevyShare) > sum) continue;
    if ((held + sum) * BigInt.two > total) break;
    held += sum;
    pairs.add([a.position, b.position]);
  }
  return pairs;
}

/// The first block a coin made in the block at `landed` can be spent in: the first anchor height
/// at or above it (a multiple of the anchor step) and then the anchor's least depth.
int qrSpendableFrom(int landed, {int step = 8, int minDepth = 9}) => ((landed + step - 1) ~/ step) * step + minDepth;
