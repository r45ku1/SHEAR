// The claim key tag as text (owner ruling C-1068, PL-3 B; R172): the 48-byte tag a miner's node
// mines to (crypto/qr/dins.js claimKeyTag), in bech32m form with the prefix shc: 87 characters.
// A wallet shows it for mining; a node takes it with --claim-key. The checksum refuses a mistyped
// tag, so a node never mines to a tag that no wallet holds. The tag is no secret and spends nothing.
import { bech32mEncode, bech32mDecode } from './bech32m.js';

export const CLAIM_TAG_HRP = 'shc';
const TAG_BYTES = 48;

export function encodeClaimTag(tag) {
  if (!Buffer.isBuffer(tag) || tag.length !== TAG_BYTES) throw new Error('qr_claim_tag_length');
  if (tag.every((b) => b === 0)) throw new Error('qr_claim_tag_zero');
  return bech32mEncode(CLAIM_TAG_HRP, tag);
}

export function decodeClaimTag(text) {
  const tag = bech32mDecode(CLAIM_TAG_HRP, text, 'qr_claim_tag');
  if (tag.length !== TAG_BYTES) throw new Error('qr_claim_tag_length');
  if (tag.every((b) => b === 0)) throw new Error('qr_claim_tag_zero');
  return tag;
}
