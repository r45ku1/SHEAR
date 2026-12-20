import 'dart:math';

// Birth height and whether a restored wallet has mined (paper section 9).
// The answers stay on the device. No request carries them.

/// Birth height question. A block height. Blank means the user does not know it.
const String kRestoreBirthPrompt =
    'birth height (a block height; leave blank if you do not know it)';

/// Mined-credit question. The answer is saved in the wallet's sealed
/// session file on this device. The ledger's follow state does not carry it.
/// A restore that answers no skips mining credit. The scan start does not move.
const String kRestoreMinedPrompt = 'has this wallet mined?';

/// Shown when the birth answer is not a block height.
const String kBirthHeightRefusal = 'birth height must be a block height';

/// Shown while a birth above the tip is read from the chain start instead.
const String kBirthAboveTipNotice =
    'birth height is above the verified tip; scanning from height 1';

/// The chain's first block. An unknown birth scans from here.
const int kChainStartHeight = 1;

/// The largest birth height taken: 2^32. No chain reaches it (at one block
/// a second it is over a century away), and one draw covers at most 2^32
/// heights. Anything above it is not a block height.
const int kMaxBirthHeight = 4294967296;

/// The two restore answers. [birthHeight] null means the user does not know it.
class RestoreAnswers {
  const RestoreAnswers({required this.birthHeight, required this.hasMined});

  final int? birthHeight;
  final bool hasMined;

  /// True when the birth height was left unknown.
  bool get scanStartIsChainStart => birthHeight == null;
}

/// A whole block height from 1 to [kMaxBirthHeight], or null when the answer
/// is blank.
///
/// A date is refused. It is never read as a height. A number too large to be
/// a block height is refused with the same text, whatever its length (one
/// past 2^63-1 does not reach the integer parser).
int? parseBirthHeight(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return null;
  if (_dateShape(s)) throw const FormatException(kBirthHeightRefusal);
  if (!RegExp(r'^[1-9][0-9]*$').hasMatch(s)) {
    throw const FormatException(kBirthHeightRefusal);
  }
  // 2^32 has ten digits: a longer answer is out of range without parsing it.
  if (s.length > 10) throw const FormatException(kBirthHeightRefusal);
  final height = int.parse(s);
  if (height > kMaxBirthHeight) throw const FormatException(kBirthHeightRefusal);
  return height;
}

bool _dateShape(String s) {
  if (RegExp(r'^\d{4}-\d{2}-\d{2}').hasMatch(s)) return true;
  if (RegExp(r'^\d{1,2}/\d{1,2}/\d{2,4}$').hasMatch(s)) return true;
  if (RegExp(r'^\d{1,2}\.\d{1,2}\.\d{4}$').hasMatch(s)) return true;
  if (RegExp(r'^[A-Za-z]{3,9}\s+\d{4}$').hasMatch(s)) return true;
  if (RegExp(r'^\d{1,2}\s+[A-Za-z]{3,9}\s+\d{4}$').hasMatch(s)) return true;
  return false;
}

/// Where a restore's body scan starts.
///
/// Unknown is [kChainStartHeight]. A known [birthHeight] is drawn once, uniformly,
/// from [kChainStartHeight] up to but not including that height. The default
/// generator is the secure one. A supplied [random] is for tests.
///
/// A birth below 1 or above [kMaxBirthHeight] is refused. [bookTip] is the
/// chain's tip when the caller knows it (0: not known). A birth above it has
/// no block to start below, so nothing is drawn and the scan starts at the
/// chain start.
int lightScanStart({int? birthHeight, Random? random, int bookTip = 0}) {
  if (birthHeight == null) return kChainStartHeight;
  if (birthHeight < 1 || birthHeight > kMaxBirthHeight) throw ArgumentError(kBirthHeightRefusal);
  if (birthHeight == kChainStartHeight) return kChainStartHeight;
  if (bookTip >= 1 && birthHeight > bookTip) return kChainStartHeight;
  final draw = random ?? Random.secure();
  return kChainStartHeight + draw.nextInt(birthHeight - 1);
}
