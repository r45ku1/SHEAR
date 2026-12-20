// Note delivery: sealing a note to its owner and opening it (owner ruling C-1069, PL-4 B;
// whitepaper section 3 point 4; docs/qr/QR-DESIGN.md section 20). Wallet code: the coin rules fix
// only the ciphertext's length and never open it.
//
// A ciphertext is, in order: the sender's one-time X25519 key (32), the HQC-1 ciphertext (4,433),
// the sealed note fields (value 8, asset 48, diversifier 48, blind r 32), the sealed 256-byte memo
// slot (a length byte, the memo, zeros to the end) and the 16-byte tag. The key is the first 32
// bytes of SHA-384 under the wallet-only domain noteKey over the X25519 secret, the HQC secret,
// the one-time key, the HQC ciphertext and the owner's two public keys, so the note stays sealed
// while either X25519 or HQC holds. The cipher is ChaCha20-Poly1305 with nonce zero: every key is
// used once. Opening tries the wallet's keys; a ciphertext for anyone else, or changed anywhere,
// opens to nothing (null), and so does a memo slot that is not in its one form.
import { createCipheriv, createDecipheriv, createPrivateKey, createPublicKey, diffieHellman, randomBytes } from 'node:crypto';
import { H, need32, need48, u32le, u64le } from './suite.js';
import { DELIVERY_CT_BYTES, DELIVERY_PARTS, MEMO_SLOT_BYTES } from './params.js';
import { HQC1, hqcKeygenFrom, hqcEncapsFrom, hqcDecaps } from './hqc.js';

export const MEMO_MAX = MEMO_SLOT_BYTES - 1;
const X = 32;
const SEALED = DELIVERY_PARTS.value + DELIVERY_PARTS.asset + DELIVERY_PARTS.d + DELIVERY_PARTS.r + MEMO_SLOT_BYTES;
const TAG = DELIVERY_PARTS.tag;
const NONCE = Buffer.alloc(12);
const X25519_PKCS8 = Buffer.from('302e020100300506032b656e04220420', 'hex');
const X25519_SPKI = Buffer.from('302a300506032b656e032100', 'hex');

const xPrivate = (raw) => createPrivateKey({ key: Buffer.concat([X25519_PKCS8, raw]), format: 'der', type: 'pkcs8' });
const xPublicOf = (priv) => createPublicKey(priv).export({ format: 'der', type: 'spki' }).subarray(X25519_SPKI.length);
function xShared(privRaw, peerRaw) {
  const secret = diffieHellman({ privateKey: xPrivate(privRaw), publicKey: createPublicKey({ key: Buffer.concat([X25519_SPKI, peerRaw]), format: 'der', type: 'spki' }) });
  if (secret.length !== X || secret.every((b) => b === 0)) throw new Error('qr_note_x25519');
  return secret;
}

// The delivery key pair of one index of a wallet, from its seed alone: an X25519 pair and an
// HQC-1 pair. Restoring the seed gives the same keys.
export function deliveryKeys(seed, index = 0) {
  need32(seed, 'seed');
  const i = u32le(index, 'delivery_index');
  const xSecret = H('deliverX', seed, i).subarray(0, X);
  const hqcSeed = H('deliverH', seed, i).subarray(0, 32);
  try {
    const { publicKey, secretKey } = hqcKeygenFrom(hqcSeed);
    return { index, xSecret, xPublic: xPublicOf(xPrivate(xSecret)), hqcPublic: publicKey, hqcSecret: secretKey };
  } finally {
    hqcSeed.fill(0);
  }
}

function keyFrom({ x25519, hqc, E, C, xPublic, hqcPublic }) {
  return H('noteKey', x25519, hqc, E, C, xPublic, hqcPublic).subarray(0, 32);
}

function memoSlot(memo) {
  if (!Buffer.isBuffer(memo) || memo.length > MEMO_MAX) throw new Error('qr_memo_len');
  const slot = Buffer.alloc(MEMO_SLOT_BYTES);
  slot[0] = memo.length;
  memo.copy(slot, 1);
  return slot;
}

// Seal a note to `to` ({ xPublic, hqcPublic }, from the owner's payment code). rand is for the
// known-answer tests only ({ eph, m, salt }); a send leaves it out and draws from the system.
// rawSlot is for the tests of the memo slot's one form only.
export function sealNote({ to, value, asset, d, r, memo = Buffer.alloc(0), rand, rawSlot }) {
  if (!to || !Buffer.isBuffer(to.xPublic) || to.xPublic.length !== X || !Buffer.isBuffer(to.hqcPublic) || to.hqcPublic.length !== HQC1.publicKey) throw new Error('qr_note_to');
  const slot = rawSlot ?? memoSlot(memo);
  if (slot.length !== MEMO_SLOT_BYTES) throw new Error('qr_memo_len');
  const plain = Buffer.concat([u64le(value, 'value'), need48(asset, 'asset'), need48(d, 'd'), need32(r, 'r'), slot]);
  const eph = rand?.eph ?? randomBytes(X);
  const m = rand?.m ?? randomBytes(16);
  const salt = rand?.salt ?? randomBytes(16);
  let x25519;
  let hqc;
  try {
    const E = xPublicOf(xPrivate(eph));
    x25519 = xShared(eph, to.xPublic);
    const { ciphertext: C, secret } = hqcEncapsFrom(to.hqcPublic, m, salt);
    hqc = secret;
    const key = keyFrom({ x25519, hqc, E, C, xPublic: to.xPublic, hqcPublic: to.hqcPublic });
    const c = createCipheriv('chacha20-poly1305', key, NONCE, { authTagLength: TAG });
    const sealed = Buffer.concat([c.update(plain), c.final()]);
    key.fill(0);
    const ct = Buffer.concat([E, C, sealed, c.getAuthTag()]);
    if (ct.length !== DELIVERY_CT_BYTES) throw new Error('qr_note_ct_len');
    return ct;
  } finally {
    if (!rand) {
      eph.fill(0);
      m.fill(0);
    }
    x25519?.fill(0);
    hqc?.fill(0);
    plain.fill(0);
  }
}

// The key a ciphertext opens with under `keys` (one delivery key pair of the wallet), and the two
// secrets it came from. For the known-answer test; a wallet calls openNote.
export function noteSealKey(keys, ct) {
  const E = ct.subarray(0, X);
  const C = ct.subarray(X, X + HQC1.ciphertext);
  const x25519 = xShared(keys.xSecret, E);
  const hqc = hqcDecaps(keys.hqcSecret, C);
  return { key: keyFrom({ x25519, hqc, E, C, xPublic: keys.xPublic, hqcPublic: keys.hqcPublic }), x25519, hqc };
}

// Open a ciphertext with one delivery key pair: { value, asset, d, r, memo } or null.
export function openNote(keys, ct) {
  if (!Buffer.isBuffer(ct) || ct.length !== DELIVERY_CT_BYTES) return null;
  let k;
  try {
    k = noteSealKey(keys, ct);
  } catch {
    return null;
  }
  const body = ct.subarray(X + HQC1.ciphertext, DELIVERY_CT_BYTES - TAG);
  let plain;
  try {
    const dc = createDecipheriv('chacha20-poly1305', k.key, NONCE, { authTagLength: TAG });
    dc.setAuthTag(ct.subarray(DELIVERY_CT_BYTES - TAG));
    plain = Buffer.concat([dc.update(body), dc.final()]);
  } catch {
    return null;
  } finally {
    k.key.fill(0);
    k.x25519.fill(0);
    k.hqc.fill(0);
  }
  if (plain.length !== SEALED) return null;
  const slot = plain.subarray(SEALED - MEMO_SLOT_BYTES);
  const len = slot[0];
  if (len > MEMO_MAX || slot.subarray(1 + len).some((b) => b !== 0)) return null;
  let at = 0;
  const take = (n) => Buffer.from(plain.subarray(at, (at += n)));
  const value = take(8).readBigUInt64LE(0);
  const out = { value, asset: take(48), d: take(48), r: take(32), memo: Buffer.from(slot.subarray(1, 1 + len)) };
  plain.fill(0);
  return out;
}
