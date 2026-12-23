// Share pickup: a miner that runs away from its wallet seals what the wallet needs to claim a
// share (the share's secret and its commitment) to the wallet's pickup key and leaves it at the
// pool, and the wallet fetches and opens it (Owner ruling C-1174). Wallet and miner code: no
// coin rule reads any of it, and a pool keeps it without being able to open it.
//
// Nothing new is made here. The pickup key is one delivery key pair of the wallet (note_seal.js:
// X25519 and HQC-1), at an index of its own, so it is no part of any payment code. A miner run
// opens one session: it draws a session key and seals it to the pickup key as the blind of a
// note that is no note (value 0, the asset bytes PICKUP_MARK), with sealNote as it stands. That
// sealed header is 4,873 bytes, sent once. Each share's receipt is then 120 bytes: the session
// id, a counter, and the secret and commitment under ChaCha20-Poly1305 with the session key,
// the counter as the nonce and the session id and counter as the data bound to it.
//
//   pickup key text  bech32m, prefix shp: 0x01, X25519 public (32), HQC-1 public (2,241)
//   session header   sealNote({ to, value 0, asset PICKUP_MARK, d 48 zeros, r key, memo none })
//   session id       the first 16 bytes of the header
//   receipt          sid (16) | seq, little-endian (8) | sealed secret (32) and commitment (48),
//                    with the 16-byte tag; nonce: 4 zeros | seq; bound data: sid | seq
import { createCipheriv, createDecipheriv, randomBytes } from 'node:crypto';
import { bech32mEncode, bech32mDecode } from './bech32m.js';
import { HQC1 } from './hqc.js';
import { DELIVERY_CT_BYTES } from './params.js';
import { deliveryKeys, sealNote, openNote } from './note_seal.js';

// The delivery index kept for pickup ('PKUP'); payment codes use 0 and the few after it.
export const PICKUP_INDEX = 0x504b5550;
export const PICKUP_KEY_HRP = 'shp';
export const PICKUP_KEY_VERSION = 1;
export const PICKUP_KEY_BYTES = 1 + 32 + HQC1.publicKey;
export const PICKUP_MARK = Buffer.alloc(48);
PICKUP_MARK.write('shear-pickup-session-v1', 'ascii');
export const PICKUP_SESSION_BYTES = DELIVERY_CT_BYTES;
export const PICKUP_SID_BYTES = 16;
const SEQ = 8;
const PLAIN = 32 + 48;
const TAG = 16;
export const PICKUP_RECEIPT_BYTES = PICKUP_SID_BYTES + SEQ + PLAIN + TAG;
const ZERO48 = Buffer.alloc(48);

const bytesOf = (v, n, what) => {
  if (!Buffer.isBuffer(v) || v.length !== n) throw new Error(`qr_pickup_${what}`);
  return v;
};
function seqBytes(seq) {
  const n = typeof seq === 'bigint' ? seq : Number.isSafeInteger(seq) ? BigInt(seq) : -1n;
  if (n < 0n || n > 0xffffffffffffffffn) throw new Error('qr_pickup_seq');
  const b = Buffer.alloc(SEQ);
  b.writeBigUInt64LE(n);
  return b;
}

// The wallet's pickup key pair, from its seed alone.
export function pickupKeys(seed) {
  return deliveryKeys(seed, PICKUP_INDEX);
}

// The pickup key as text: its two public keys and nothing else of the wallet.
export function encodePickupKey({ xPublic, hqcPublic }) {
  return bech32mEncode(PICKUP_KEY_HRP, Buffer.concat([Buffer.from([PICKUP_KEY_VERSION]), bytesOf(xPublic, 32, 'key'), bytesOf(hqcPublic, HQC1.publicKey, 'key')]));
}

export function decodePickupKey(text) {
  const bytes = bech32mDecode(PICKUP_KEY_HRP, text, 'qr_pickup_key');
  if (bytes.length !== PICKUP_KEY_BYTES) throw new Error('qr_pickup_key_length');
  if (bytes[0] !== PICKUP_KEY_VERSION) throw new Error('qr_pickup_key_version');
  return { xPublic: Buffer.from(bytes.subarray(1, 33)), hqcPublic: Buffer.from(bytes.subarray(33)) };
}

// Open a session to a pickup key: { key, header, sid }. The key stays with the miner, in
// memory; the header is what the wallet gets the key from. rand is for the known-answer test
// only ({ key, seal }: the session key and sealNote's own rand).
export function pickupSession(to, { rand } = {}) {
  const key = rand?.key ?? randomBytes(32);
  const header = sealNote({ to, value: 0n, asset: PICKUP_MARK, d: ZERO48, r: bytesOf(key, 32, 'session_key'), rand: rand?.seal });
  return { key, header, sid: Buffer.from(header.subarray(0, PICKUP_SID_BYTES)) };
}

// The session key of a header, with the wallet's pickup key pair; null for a header that is
// for another wallet, was changed anywhere, or is a real note and no session.
export function openPickupSession(keys, header) {
  if (!Buffer.isBuffer(header) || header.length !== PICKUP_SESSION_BYTES) return null;
  const o = openNote(keys, header);
  if (o === null) return null;
  if (o.value !== 0n || !o.asset.equals(PICKUP_MARK) || !o.d.equals(ZERO48) || o.memo.length !== 0) return null;
  return o.r;
}

const nonceOf = (seqLE) => Buffer.concat([Buffer.alloc(4), seqLE]);

// One share's receipt. seq: this session's counter; a number is never used twice under one key.
export function sealReceipt({ key, sid, seq, s, commitment }) {
  bytesOf(key, 32, 'session_key');
  bytesOf(sid, PICKUP_SID_BYTES, 'sid');
  const seqLE = seqBytes(seq);
  const head = Buffer.concat([sid, seqLE]);
  const c = createCipheriv('chacha20-poly1305', key, nonceOf(seqLE), { authTagLength: TAG });
  c.setAAD(head, { plaintextLength: PLAIN });
  const plain = Buffer.concat([bytesOf(s, 32, 'secret'), bytesOf(commitment, 48, 'commitment')]);
  const sealed = Buffer.concat([c.update(plain), c.final()]);
  plain.fill(0);
  return Buffer.concat([head, sealed, c.getAuthTag()]);
}

// The session id a receipt names, or null for bytes that are no receipt.
export function receiptSid(receipt) {
  if (!Buffer.isBuffer(receipt) || receipt.length !== PICKUP_RECEIPT_BYTES) return null;
  return Buffer.from(receipt.subarray(0, PICKUP_SID_BYTES));
}

// Open a receipt with its session's key: { seq, s, commitment }, or null.
export function openReceipt({ key, receipt }) {
  if (!Buffer.isBuffer(key) || key.length !== 32 || receiptSid(receipt) === null) return null;
  const head = receipt.subarray(0, PICKUP_SID_BYTES + SEQ);
  const seqLE = receipt.subarray(PICKUP_SID_BYTES, PICKUP_SID_BYTES + SEQ);
  let plain;
  try {
    const d = createDecipheriv('chacha20-poly1305', key, nonceOf(seqLE), { authTagLength: TAG });
    d.setAAD(head, { plaintextLength: PLAIN });
    d.setAuthTag(receipt.subarray(PICKUP_RECEIPT_BYTES - TAG));
    plain = Buffer.concat([d.update(receipt.subarray(PICKUP_SID_BYTES + SEQ, PICKUP_RECEIPT_BYTES - TAG)), d.final()]);
  } catch {
    return null;
  }
  const out = { seq: seqLE.readBigUInt64LE(0), s: Buffer.from(plain.subarray(0, 32)), commitment: Buffer.from(plain.subarray(32)) };
  plain.fill(0);
  return out;
}
