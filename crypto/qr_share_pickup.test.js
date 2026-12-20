// Share pickup (crypto/qr/share_pickup.js, Owner ruling C-1174): a miner seals each share's
// secret to the wallet's pickup key; only that wallet opens it.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { randomBytes } from 'node:crypto';
import { shareCommit } from './qr/dins.js';
import { deliveryKeys, openNote, sealNote } from './qr/note_seal.js';
import { DELIVERY_CT_BYTES } from './qr/params.js';
import {
  PICKUP_INDEX, PICKUP_MARK, PICKUP_KEY_BYTES, PICKUP_RECEIPT_BYTES, PICKUP_SESSION_BYTES,
  pickupKeys, encodePickupKey, decodePickupKey, pickupSession, openPickupSession, sealReceipt, openReceipt, receiptSid,
} from './qr/share_pickup.js';
import { pickupVectors } from './vectors/qr_share_pickup.mjs';

const seed = randomBytes(32);
const keys = pickupKeys(seed);

test('the pickup key is a delivery key pair of its own, and its text holds the two public keys alone', () => {
  assert.equal(PICKUP_INDEX, 0x504b5550);
  assert.deepEqual(keys, deliveryKeys(seed, PICKUP_INDEX));
  for (const i of [0, 1, 2, 8]) assert.ok(!deliveryKeys(seed, i).xPublic.equals(keys.xPublic));
  const text = encodePickupKey(keys);
  assert.match(text, /^shp1[0-9a-z]+$/);
  assert.equal(PICKUP_KEY_BYTES, 2274);
  const back = decodePickupKey(text);
  assert.deepEqual(Object.keys(back), ['xPublic', 'hqcPublic']);
  assert.ok(back.xPublic.equals(keys.xPublic) && back.hqcPublic.equals(keys.hqcPublic));
  const at = 40;
  const other = `${text.slice(0, at)}${text[at] === 'q' ? 'p' : 'q'}${text.slice(at + 1)}`;
  assert.throws(() => decodePickupKey(other));
  assert.throws(() => decodePickupKey(`she${text.slice(3)}`));
  assert.throws(() => decodePickupKey('shp1qqqq'));
});

test('a session header opens to its key for the wallet it was sealed to, and for nobody else', () => {
  const session = pickupSession(decodePickupKey(encodePickupKey(keys)));
  assert.equal(session.header.length, PICKUP_SESSION_BYTES);
  assert.equal(PICKUP_SESSION_BYTES, DELIVERY_CT_BYTES);
  assert.ok(session.sid.equals(session.header.subarray(0, 16)));
  assert.ok(openPickupSession(keys, session.header).equals(session.key));
  assert.equal(openPickupSession(pickupKeys(randomBytes(32)), session.header), null);
  assert.equal(openPickupSession(deliveryKeys(seed, 0), session.header), null);
  const bent = Buffer.from(session.header);
  bent[bent.length - 20] ^= 1;
  assert.equal(openPickupSession(keys, bent), null);
  assert.equal(openPickupSession(keys, session.header.subarray(1)), null);
  // The header is a sealed note that is no note: value 0 and the mark for its asset.
  const o = openNote(keys, session.header);
  assert.equal(o.value, 0n);
  assert.ok(o.asset.equals(PICKUP_MARK));
  assert.equal(PICKUP_MARK.toString('latin1').replace(/\0+$/, ''), 'shear-pickup-session-v1');
  // A real note sealed to the pickup key is no session.
  for (const part of [{ value: 1n }, { asset: Buffer.alloc(48, 7) }, { d: Buffer.alloc(48, 1) }, { memo: Buffer.from('x') }]) {
    const note = sealNote({ to: keys, value: 0n, asset: PICKUP_MARK, d: Buffer.alloc(48), r: randomBytes(32), ...part });
    assert.equal(openPickupSession(keys, note), null);
  }
});

test('a receipt opens to the secret and commitment under its session key only, whole and in its place', () => {
  const session = pickupSession(keys);
  const tag = randomBytes(48);
  const s = randomBytes(32);
  const commitment = shareCommit(tag, s);
  const receipt = sealReceipt({ key: session.key, sid: session.sid, seq: 7, s, commitment });
  assert.equal(receipt.length, PICKUP_RECEIPT_BYTES);
  assert.equal(PICKUP_RECEIPT_BYTES, 120);
  assert.ok(receiptSid(receipt).equals(session.sid));
  assert.equal(receipt.readBigUInt64LE(16), 7n);
  // Nothing of the secret or the commitment is in the clear.
  assert.equal(receipt.indexOf(s), -1);
  assert.equal(receipt.indexOf(commitment), -1);
  assert.equal(receipt.indexOf(commitment.subarray(0, 8)), -1);
  const o = openReceipt({ key: session.key, receipt });
  assert.equal(o.seq, 7n);
  assert.ok(o.s.equals(s) && o.commitment.equals(commitment));
  assert.equal(openReceipt({ key: randomBytes(32), receipt }), null);
  for (const at of [0, 15, 16, 23, 24, 60, 119]) {
    const bent = Buffer.from(receipt);
    bent[at] ^= 1;
    assert.equal(openReceipt({ key: session.key, receipt: bent }), null, `byte ${at}`);
  }
  assert.equal(openReceipt({ key: session.key, receipt: receipt.subarray(0, 119) }), null);
  assert.equal(receiptSid(Buffer.alloc(119)), null);
  // Two shares of one session never share a nonce: the counter is the nonce.
  const again = sealReceipt({ key: session.key, sid: session.sid, seq: 8, s, commitment });
  assert.ok(!again.subarray(24).equals(receipt.subarray(24)));
  assert.throws(() => sealReceipt({ key: session.key, sid: session.sid, seq: -1, s, commitment }), /qr_pickup_seq/);
  assert.throws(() => sealReceipt({ key: session.key, sid: session.sid, seq: 1.5, s, commitment }), /qr_pickup_seq/);
  assert.throws(() => sealReceipt({ key: session.key, sid: session.sid, seq: 0, s: s.subarray(1), commitment }), /qr_pickup_secret/);
});

test('the known answers hold, and open with the keys of their seed', () => {
  const made = pickupVectors();
  const file = JSON.parse(readFileSync(new URL('./vectors/qr_share_pickup.json', import.meta.url), 'utf8'));
  assert.deepEqual(file, made);
  const own = pickupKeys(Buffer.from(file.seed, 'hex'));
  assert.equal(encodePickupKey(own), file.pickupKey);
  const key = openPickupSession(own, Buffer.from(file.header, 'hex'));
  assert.equal(key.toString('hex'), file.rand.key);
  assert.equal(file.sid, file.header.slice(0, 32));
  assert.equal(file.receipts.length, 3);
  for (const r of file.receipts) {
    const o = openReceipt({ key, receipt: Buffer.from(r.receipt, 'hex') });
    assert.equal(o.seq.toString(), r.seq);
    assert.equal(o.s.toString('hex'), r.s);
    assert.equal(o.commitment.toString('hex'), r.commitment);
    assert.ok(shareCommit(Buffer.from(file.claimTag, 'hex'), o.s).equals(o.commitment));
  }
});
