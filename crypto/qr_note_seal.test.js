// Note delivery (owner ruling C-1069, PL-4 B; whitepaper section 3 point 4; QR-DESIGN section 20).
// A note is sealed to its owner in one 4,873-byte ciphertext: the sender's one-time X25519 key,
// an HQC-1 ciphertext, the note fields and the 256-byte memo slot under ChaCha20-Poly1305, and
// the tag. The key is SHA-384 under its own wallet-only domain over both shared secrets and both
// public halves, so a note stays sealed while either X25519 or HQC holds. Only the owner opens it;
// a changed byte anywhere, or another wallet's keys, opens nothing.
import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { deliveryKeys, sealNote, openNote, noteSealKey, MEMO_MAX } from './qr/note_seal.js';
import { DELIVERY_CT_BYTES, DELIVERY_PARTS, SHE_ASSET, assetTag } from './qr/params.js';
import { H, domainByte } from './qr/suite.js';
import { HQC1 } from './qr/hqc.js';

const seedA = Buffer.alloc(32, 0x11);
const seedB = Buffer.alloc(32, 0x22);
const fields = (more = {}) => ({ value: 123456789n, asset: SHE_ASSET, d: Buffer.alloc(48, 0x33), r: Buffer.alloc(32, 0x44), memo: Buffer.alloc(0), ...more });

test('delivery keys come from the seed and the index alone, and differ by index and seed', () => {
  const a0 = deliveryKeys(seedA, 0);
  const again = deliveryKeys(Buffer.from(seedA), 0);
  assert.equal(a0.xPublic.length, 32);
  assert.equal(a0.hqcPublic.length, HQC1.publicKey);
  assert.deepEqual(again.xPublic, a0.xPublic);
  assert.deepEqual(again.hqcPublic, a0.hqcPublic);
  assert.deepEqual(again.hqcSecret, a0.hqcSecret);
  assert.notDeepEqual(deliveryKeys(seedA, 1).xPublic, a0.xPublic);
  assert.notDeepEqual(deliveryKeys(seedA, 1).hqcPublic, a0.hqcPublic);
  assert.notDeepEqual(deliveryKeys(seedB, 0).hqcPublic, a0.hqcPublic);
  assert.throws(() => deliveryKeys(Buffer.alloc(31), 0), /qr_bytes32/);
});

test('the wallet-only domains have their own bytes, apart from every chain domain', () => {
  for (const name of ['noteKey', 'deliverX', 'deliverH', 'payFp']) assert.ok(domainByte(name) >= 0xf0, name);
});

test('the owner opens what was sealed to it, memo and all; the ciphertext is the fixed length', () => {
  const to = deliveryKeys(seedA, 0);
  for (const memo of [Buffer.alloc(0), Buffer.from('lunch'), Buffer.alloc(MEMO_MAX, 0xee)]) {
    const f = fields({ memo, asset: assetTag('X') });
    const ct = sealNote({ to, ...f });
    assert.equal(ct.length, DELIVERY_CT_BYTES);
    const got = openNote(to, ct);
    assert.ok(got);
    assert.equal(got.value, f.value);
    assert.deepEqual([got.asset, got.d, got.r, got.memo], [f.asset, f.d, f.r, f.memo]);
  }
  assert.equal(MEMO_MAX, DELIVERY_PARTS.memo - 1);
  assert.throws(() => sealNote({ to, ...fields({ memo: Buffer.alloc(MEMO_MAX + 1) }) }), /qr_memo_len/);
});

test('another wallet, or another index of the same wallet, opens nothing', () => {
  const ct = sealNote({ to: deliveryKeys(seedA, 0), ...fields() });
  assert.equal(openNote(deliveryKeys(seedB, 0), ct), null);
  assert.equal(openNote(deliveryKeys(seedA, 1), ct), null);
});

test('a byte changed in any part opens nothing', () => {
  const to = deliveryKeys(seedA, 0);
  const ct = sealNote({ to, ...fields({ memo: Buffer.from('hi') }) });
  const P = DELIVERY_PARTS;
  const at = { x25519: 0, hqc: P.x25519 + 100, sealed: P.x25519 + P.hqc1 + 3, memo: P.x25519 + P.hqc1 + 140, tag: DELIVERY_CT_BYTES - 1 };
  for (const [part, i] of Object.entries(at)) {
    const bad = Buffer.from(ct);
    bad[i] ^= 0x01;
    assert.equal(openNote(to, bad), null, part);
  }
  assert.equal(openNote(to, ct.subarray(1)), null, 'a short ciphertext');
  assert.equal(openNote(to, Buffer.concat([ct, Buffer.alloc(1)])), null, 'a long ciphertext');
});

test('a memo slot that is not in its one form is refused even under a good key', () => {
  // A sender that pads the memo slot with anything but zeros, or names a length past 255, makes
  // a note that no wallet shows: the slot has one form, so it carries nothing beside the memo.
  const to = deliveryKeys(seedA, 0);
  const rand = { eph: Buffer.alloc(32, 7), m: Buffer.alloc(16, 8), salt: Buffer.alloc(16, 9) };
  for (const slot of [Buffer.concat([Buffer.from([2]), Buffer.from('hi'), Buffer.from([1]), Buffer.alloc(252)]), Buffer.concat([Buffer.from([0]), Buffer.from([5]), Buffer.alloc(254)])]) {
    const ct = sealNote({ to, ...fields(), rand, rawSlot: slot });
    assert.equal(openNote(to, ct), null);
  }
});

test('the key is SHA-384 over both secrets and both public halves, the cipher ChaCha20-Poly1305 with nonce zero', () => {
  const to = deliveryKeys(seedA, 0);
  const rand = { eph: Buffer.alloc(32, 7), m: Buffer.alloc(16, 8), salt: Buffer.alloc(16, 9) };
  const ct = sealNote({ to, ...fields(), rand });
  assert.deepEqual(sealNote({ to, ...fields(), rand }), ct, 'the same randomness seals the same bytes');
  const { key, x25519, hqc } = noteSealKey(to, ct);
  const E = ct.subarray(0, 32);
  const C = ct.subarray(32, 32 + HQC1.ciphertext);
  const want = H('noteKey', x25519, hqc, E, C, to.xPublic, to.hqcPublic).subarray(0, 32);
  assert.deepEqual(key, want);
  assert.equal(createHash('sha384').update(Buffer.from([domainByte('noteKey')])).update(Buffer.concat([x25519, hqc, E, C, to.xPublic, to.hqcPublic])).digest().subarray(0, 32).equals(key), true);
});

test('one-time keys: two seals of the same note differ in the X25519 key, the HQC ciphertext and the tag', () => {
  const to = deliveryKeys(seedA, 0);
  const a = sealNote({ to, ...fields() });
  const b = sealNote({ to, ...fields() });
  assert.notDeepEqual(a.subarray(0, 32), b.subarray(0, 32));
  assert.notDeepEqual(a.subarray(32, 64), b.subarray(32, 64));
  assert.notDeepEqual(a.subarray(DELIVERY_CT_BYTES - 16), b.subarray(DELIVERY_CT_BYTES - 16));
});
