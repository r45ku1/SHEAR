// The peer link vector is what crypto/qr/link.js makes. A change that moves any of these bytes
// writes crypto/vectors/qr_link.json again in the same commit (node crypto/vectors/qr_link.mjs);
// the wallet's end of the link (wallet/lib/qr/qr_link.dart) is checked against the same file.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { createDecipheriv } from 'node:crypto';

import { qrLinkVectors, VECTOR_FILE } from './vectors/qr_link.mjs';
import { LinkEnd, LINK, LINK_REPLY_BYTES } from './qr/link.js';
import { QR_REGTEST_BOOK } from './qr/params.js';

const v = JSON.parse(fs.readFileSync(VECTOR_FILE, 'utf8'));
const B = (h) => Buffer.from(h, 'hex');

test('the peer link vector file is what crypto/qr/link.js makes', () => {
  assert.deepEqual(v, JSON.parse(JSON.stringify(qrLinkVectors())));
});

test('the fixed randomness is gone once the vector is made: a fresh link draws its own', () => {
  qrLinkVectors();
  const a = new LinkEnd({ role: 'initiator', book: QR_REGTEST_BOOK }).start();
  const b = new LinkEnd({ role: 'initiator', book: QR_REGTEST_BOOK }).start();
  assert.equal(a.equals(b), false);
  assert.equal(a.toString('hex') === v.sessions[0].hello, false);
});

test('the recorded bytes open with the recorded keys: a frame is its length then its padded bytes, each sealed under the next counter', () => {
  // The counter is the last 8 bytes of the 12-byte nonce, big-endian; the confirmation takes
  // counters 0 and 1, the first frame after it 2 and 3.
  const open = (key, counter, sealed) => {
    const nonce = Buffer.alloc(12);
    nonce.writeBigUInt64BE(BigInt(counter), 4);
    const d = createDecipheriv('chacha20-poly1305', key, nonce, { authTagLength: 16 });
    d.setAuthTag(sealed.subarray(sealed.length - 16));
    return Buffer.concat([d.update(sealed.subarray(0, sealed.length - 16)), d.final()]);
  };
  for (const s of v.sessions) {
    const toR = B(s.parts.toResponder);
    const toI = B(s.parts.toInitiator);
    const session = B(s.parts.sessionId);
    const confirm = B(s.confirm);
    assert.equal(open(toR, 0, confirm.subarray(0, 20)).readUInt32BE(0), 48);
    const padded = open(toR, 1, confirm.subarray(20));
    assert.deepEqual([padded.length, padded.subarray(0, 48).equals(session), padded.subarray(48).every((b) => b === 0)], [LINK.minBucket, true, true]);
    const back = B(s.replyAndConfirm).subarray(LINK_REPLY_BYTES);
    assert.ok(open(toI, 1, back.subarray(20)).subarray(0, 48).equals(session));
    const first = s.steps.find((t) => t.by === 'initiator' && t.wire.hex);
    assert.equal(open(toR, 2, B(first.wire.hex).subarray(0, 20)).readUInt32BE(0) >>> 0, first.frame ? first.frame[0] : (8 | 0x80000000) >>> 0);
  }
});

test('the refusals are link.js\'s reasons, and every reason is one of the link\'s', () => {
  const reasons = new Set(v.bent.map((b) => b.reason));
  assert.deepEqual([...reasons].sort(), ['qr_link_auth', 'qr_link_book', 'qr_link_hello', 'qr_link_key', 'qr_link_magic', 'qr_link_version']);
  assert.deepEqual([v.bound.frames.length, v.bound.acks, v.bound.fault], [2, [7], 'qr_link_frame_size']);
});
