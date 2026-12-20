// Tokens on the new chain: the creator phrase, the creator fingerprint, the token tag and the name
// rule of docs/qr/R09-QUILL-TOKEN-SPEC.md (sections 2.1 and 2.4; owner rulings C-951, C-958,
// C-959, C-997, C-998). The wallet's launchpad does all of this in its Rust core
// (crypto/native/qr/wallet/src/launchpad.rs, C-955); this module is the same rule in JavaScript,
// and crypto/vectors/qr_launchpad.json holds both to the same bytes. Hash-only (C-887): every
// digest is a SHA-384 domain of crypto/qr/suite.js.
//
// The creator phrase: 32 random bytes and one checksum byte, the first byte of
// H(creatorSum, bytes), read as 24 numbers of 11 bits (high bit first), each a word of Shear's own
// list (creator_words.txt: 2,048 plain words, each told apart from every other by its first four
// letters). The creator secret is the 32 bytes stretched: s = H(creatorKey, bytes), then
// s = H(creatorStretch, s || u32le(i)) for i = 1 .. CREATOR_STRETCH.
//
// A token's fingerprint is H(tokenFp, secret || len || name padded to 12) and its tag is
// H(asset, len || name || fingerprint): issuer-bound (SY-16 A), and never equal to an asset tag
// of params.js assetTag, whose input is a length byte and that many bytes.
import fs from 'node:fs';
import { H, need48, u32le } from './suite.js';
import { SHE_ASSET } from './params.js';

export const CREATOR_WORDS = Object.freeze(
  fs.readFileSync(new URL('./creator_words.txt', import.meta.url), 'utf8').split('\n').filter((w) => w.length > 0),
);
export const CREATOR_PHRASE_WORDS = 24;
export const CREATOR_STRETCH = 100_000;
export const TOKEN_NAME_MAX = 12;
export const TOKEN_NAME_MIN = 3;
export const TOKEN_DECIMALS_MAX = 18;
export const TOKEN_MAX_SUPPLY = (1n << 63n) - 1n;
export const TOKEN_RESERVED_NAMES = Object.freeze(['SHE', 'RHO']);

const PREFIX = new Map(CREATOR_WORDS.map((w, i) => [w.slice(0, 4), i]));

// The phrase of 32 bytes: 24 words, one space between them.
export function creatorPhrase(bytes) {
  if (!Buffer.isBuffer(bytes) || bytes.length !== 32) throw new Error('creator_entropy');
  const sum = H('creatorSum', bytes)[0];
  let acc = 0n;
  for (const b of [...bytes, sum]) acc = (acc << 8n) | BigInt(b);
  const words = [];
  for (let i = CREATOR_PHRASE_WORDS - 1; i >= 0; i--) words.push(CREATOR_WORDS[Number((acc >> BigInt(11 * i)) & 0x7ffn)]);
  return words.join(' ');
}

// The 32 bytes of a phrase, or a refusal: phrase_words (not 24 words), phrase_word (a word not of
// the list: a word is its first four letters, and any letters typed after them must be the
// word's), phrase_checksum. Small and capital letters are the same; space round words is dropped.
export function creatorPhraseBytes(text) {
  const words = String(text).toLowerCase().split(/\s+/).filter((w) => w.length > 0);
  if (words.length !== CREATOR_PHRASE_WORDS) throw new Error('phrase_words');
  let acc = 0n;
  for (const w of words) {
    const i = w.length >= 4 ? PREFIX.get(w.slice(0, 4)) : undefined;
    if (i === undefined || !CREATOR_WORDS[i].startsWith(w)) throw new Error('phrase_word');
    acc = (acc << 11n) | BigInt(i);
  }
  const out = Buffer.alloc(33);
  for (let i = 32; i >= 0; i--) {
    out[i] = Number(acc & 0xffn);
    acc >>= 8n;
  }
  const bytes = out.subarray(0, 32);
  if (H('creatorSum', bytes)[0] !== out[32]) throw new Error('phrase_checksum');
  return Buffer.from(bytes);
}

// The creator secret (48 bytes) of a phrase's 32 bytes.
export function creatorSecret(bytes) {
  if (!Buffer.isBuffer(bytes) || bytes.length !== 32) throw new Error('creator_entropy');
  let s = H('creatorKey', bytes);
  for (let i = 1; i <= CREATOR_STRETCH; i++) s = H('creatorStretch', s, u32le(i));
  return s;
}

// Why a name is not a token's name, or null: token_name (outside the closed alphabet, SY-23 A:
// A-Z, 0-9 and hyphens inside, 3 to 12 characters) or token_name_reserved (SHE, RHO; checked on
// the one stored form, after the alphabet, SY-28 A item 3).
export function tokenNameFault(name) {
  if (typeof name !== 'string' || !/^[A-Z0-9](?:[A-Z0-9-]{1,10})[A-Z0-9]$/.test(name)) return 'token_name';
  if (TOKEN_RESERVED_NAMES.includes(name)) return 'token_name_reserved';
  return null;
}

function nameField(name) {
  const fault = tokenNameFault(name);
  if (fault) throw new Error(fault);
  const text = Buffer.from(name, 'ascii');
  const padded = Buffer.alloc(1 + TOKEN_NAME_MAX);
  padded[0] = text.length;
  text.copy(padded, 1);
  return { text, padded };
}

export function tokenFingerprint(secret, name) {
  need48(secret, 'creator_secret');
  return H('tokenFp', secret, nameField(name).padded);
}

export function tokenTag(fingerprint, name) {
  need48(fingerprint, 'token_fp');
  const { text } = nameField(name);
  const tag = H('asset', Buffer.from([text.length]), text, fingerprint);
  // A token tag is never SHE's (VORTICE_NO_MINT): the layouts differ in length, so this holds by
  // construction; the check keeps it so.
  if (tag.equals(SHE_ASSET)) throw new Error('asset');
  return tag;
}
