// The claim key tag as text (owner ruling C-1068 PL-3 B; R172 on the node): a miner gives its node
// the tag its wallet shows, in bech32m form with the prefix shc, 87 characters. The checksum
// refuses a mistyped tag, so a node never mines to a tag no wallet holds.
import test from 'node:test';
import assert from 'node:assert/strict';
import { encodeClaimTag, decodeClaimTag, CLAIM_TAG_HRP } from './qr/claim_tag_text.js';
import { claimKeySecret, claimKeyTag } from './qr/dins.js';
import { walletKeys } from './qr/tx_build.js';

const CHARSET = 'qpzry9x8gf2tvdw0s3jn54khce6mua7l';
const tag = claimKeyTag(claimKeySecret(walletKeys(Buffer.alloc(32, 9)).sk, 0));

test('a claim tag is shc1 and 87 characters, and reads back to the same 48 bytes', () => {
  assert.equal(CLAIM_TAG_HRP, 'shc');
  const text = encodeClaimTag(tag);
  assert.match(text, /^shc1[qpzry9x8gf2tvdw0s3jn54khce6mua7l]{83}$/);
  assert.deepEqual(decodeClaimTag(text), tag);
  assert.deepEqual(decodeClaimTag(text.toUpperCase()), tag);
  assert.deepEqual(decodeClaimTag(` ${text}\n`), tag);
});

test('any one changed character, a mixed case, another prefix, a cut or the hex form is refused', () => {
  const text = encodeClaimTag(tag);
  for (let i = 4; i < text.length; i++) {
    const bad = text.slice(0, i) + CHARSET[(CHARSET.indexOf(text[i]) + 1 + (i % 31)) % 32] + text.slice(i + 1);
    assert.throws(() => decodeClaimTag(bad), /qr_claim_tag_checksum/, `place ${i}`);
  }
  assert.throws(() => decodeClaimTag(text.slice(0, 40) + text.slice(40).toUpperCase()), /qr_claim_tag_case/);
  for (const other of ['she1', 'shear1', 'ssa1']) assert.throws(() => decodeClaimTag(other + text.slice(4)), /qr_claim_tag_prefix/);
  assert.throws(() => decodeClaimTag(text.slice(0, -1)), /qr_claim_tag/);
  assert.throws(() => decodeClaimTag(tag.toString('hex')), /qr_claim_tag/);
});

test('a tag of the wrong length, or all zero, is neither written nor read', () => {
  assert.throws(() => encodeClaimTag(Buffer.alloc(47, 1)), /qr_claim_tag_length/);
  assert.throws(() => encodeClaimTag(Buffer.alloc(48)), /qr_claim_tag_zero/);
});
