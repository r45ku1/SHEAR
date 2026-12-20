// The claim key tag as text (owner ruling C-1068, PL-3 B; R172; crypto/qr/claim_tag_text.js): the
// 48-byte tag a miner's node mines to, in bech32m form with the prefix shc, 87 characters. The
// wallet shows it for mining; a node takes it with --claim-key and refuses a mistyped one.
import 'dart:typed_data';

import 'qr_bech32m.dart';
import 'qr_suite.dart';

const String qrClaimTagHrp = 'shc';

String qrEncodeClaimTag(Uint8List tag) {
  if (tag.length != qrDigestLen) throw QrError('qr_claim_tag_length');
  if (tag.every((b) => b == 0)) throw QrError('qr_claim_tag_zero');
  return qrBech32mEncode(qrClaimTagHrp, tag);
}

Uint8List qrDecodeClaimTag(String text) {
  final tag = qrBech32mDecode(qrClaimTagHrp, text, 'qr_claim_tag');
  if (tag.length != qrDigestLen) throw QrError('qr_claim_tag_length');
  if (tag.every((b) => b == 0)) throw QrError('qr_claim_tag_zero');
  return tag;
}
