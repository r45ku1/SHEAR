// One line of the miner's shares file (sentinel/src/solo.js shareRecord): the secret, the
// share commitment, the tier, the header id, and the block height. The wallet reads the file
// to know which credits it can claim. A line that is not that record is refused. A line with
// the secret and the commitment alone is taken too: the tier, the id and the height are not
// used by a claim.
import 'dart:convert';
import 'dart:typed_data';

import 'qr_suite.dart';

class QrMinedShare {
  QrMinedShare({required this.secret, required this.commitment, required this.tier, required this.id, required this.height});
  final Uint8List secret;
  final Uint8List commitment;
  final int tier;
  final Uint8List id;
  final int height;
}

/// Every non-blank line, or a refusal of the whole text (mined_share). Nothing is guessed.
List<QrMinedShare> qrMinedSharesFromText(String text) {
  final out = <QrMinedShare>[];
  for (final raw in const LineSplitter().convert(text)) {
    if (raw.trim().isEmpty) continue;
    Object? parsed;
    try {
      parsed = jsonDecode(raw);
    } catch (_) {
      throw QrError('mined_share');
    }
    if (parsed is! Map) throw QrError('mined_share');
    final keys = [for (final k in parsed.keys) '$k']..sort();
    // The short form: the secret and the commitment alone. It is all a claim needs, and all a
    // pool miner keeps of a share (sheark-miner/shear_mine.mjs: one secret under its commitment).
    if (keys.join(',') == 'commitment,s') {
      out.add(QrMinedShare(secret: _hex(parsed['s'], 32), commitment: _hex(parsed['commitment'], 48), tier: 0, id: Uint8List(48), height: 0));
      continue;
    }
    if (keys.join(',') != 'commitment,height,id,s,tier') throw QrError('mined_share');
    final tier = parsed['tier'];
    final height = parsed['height'];
    if (tier is! int || tier < 0 || height is! int || height < 0) throw QrError('mined_share');
    out.add(QrMinedShare(
      secret: _hex(parsed['s'], 32),
      commitment: _hex(parsed['commitment'], 48),
      tier: tier,
      id: _hex(parsed['id'], 48),
      height: height,
    ));
  }
  return out;
}

// Hex in its one form: lower case, no sign, the exact length.
Uint8List _hex(Object? v, int n) {
  try {
    return qrHexBytes(v, n);
  } on QrError {
    throw QrError('mined_share');
  }
}
