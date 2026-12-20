// HQC-1 (the code-based half of the hybrid key exchange) as the node reaches it: the native
// module, checked against the official known-answer vectors of the HQC specification, all 100
// of them, and against what a key exchange needs of it.
import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash, randomBytes } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';

import { HQC1, hqcKeygen, hqcEncaps, hqcDecaps, hqcKeygenFrom, hqcEncapsFrom } from './qr/hqc.js';

const here = dirname(fileURLToPath(import.meta.url));

// The vectors file: blocks of `name = hex` lines, one block a vector.
function vectors() {
  const out = [];
  for (const line of readFileSync(join(here, 'native', 'qr', 'hqc', 'kat', 'hqc-1.rsp'), 'utf8').split('\n')) {
    const m = /^(count|seed|pk|sk|ct|ss) = ([0-9A-Fa-f]+)\s*$/.exec(line);
    if (!m) continue;
    if (m[1] === 'count') out.push({ count: Number(m[2]) });
    else out.at(-1)[m[1]] = Buffer.from(m[2], 'hex');
  }
  return out;
}

test('HQC-1 gives the official known answers: all 100 vectors, key pair, ciphertext and shared secret', () => {
  assert.deepEqual(HQC1, { publicKey: 2241, secretKey: 2321, ciphertext: 4433, sharedSecret: 32 });
  const all = vectors();
  assert.equal(all.length, 100);
  for (const v of all) {
    // The vectors draw their randomness from SHAKE256(seed, 0x00): 32 bytes for the key pair,
    // then the 16-byte message and the 16-byte salt of the encapsulation.
    const drawn = createHash('shake256', { outputLength: 64 }).update(v.seed).update(Buffer.from([0])).digest();
    const pair = hqcKeygenFrom(drawn.subarray(0, 32));
    assert.ok(pair.publicKey.equals(v.pk), `public key ${v.count}`);
    assert.ok(pair.secretKey.equals(v.sk), `secret key ${v.count}`);
    const sent = hqcEncapsFrom(pair.publicKey, drawn.subarray(32, 48), drawn.subarray(48, 64));
    assert.ok(sent.ciphertext.equals(v.ct), `ciphertext ${v.count}`);
    assert.ok(sent.secret.equals(v.ss), `shared secret ${v.count}`);
    assert.ok(hqcDecaps(pair.secretKey, v.ct).equals(v.ss), `opened ${v.count}`);
  }
});

test('HQC-1 as a key exchange uses fresh randomness, and a changed ciphertext opens to another secret', () => {
  const a = hqcKeygen();
  const b = hqcKeygen();
  assert.deepEqual([a.publicKey.length, a.secretKey.length], [HQC1.publicKey, HQC1.secretKey]);
  assert.equal(a.publicKey.equals(b.publicKey), false);
  const one = hqcEncaps(a.publicKey);
  const two = hqcEncaps(a.publicKey);
  assert.deepEqual([one.ciphertext.length, one.secret.length], [HQC1.ciphertext, HQC1.sharedSecret]);
  assert.equal(one.ciphertext.equals(two.ciphertext), false);
  assert.equal(one.secret.equals(two.secret), false);
  assert.ok(hqcDecaps(a.secretKey, one.ciphertext).equals(one.secret));
  assert.ok(hqcDecaps(a.secretKey, two.ciphertext).equals(two.secret));
  // Another key, or one changed bit anywhere in the ciphertext: a secret, but not that one.
  assert.equal(hqcDecaps(b.secretKey, one.ciphertext).equals(one.secret), false);
  for (const at of [0, 2000, HQC1.ciphertext - 1]) {
    const changed = Buffer.from(one.ciphertext);
    changed[at] ^= 1;
    const opened = hqcDecaps(a.secretKey, changed);
    assert.equal(opened.length, HQC1.sharedSecret);
    assert.equal(opened.equals(one.secret), false, `byte ${at}`);
  }
});

test('HQC-1 takes only whole keys, ciphertexts and randomness', () => {
  const a = hqcKeygen();
  const sent = hqcEncaps(a.publicKey);
  const short = (b) => b.subarray(1);
  const long = (b) => Buffer.concat([b, Buffer.alloc(1)]);
  for (const bend of [short, long, () => 'no', () => null]) {
    assert.throws(() => hqcKeygenFrom(bend(randomBytes(32))), /^Error: qr_hqc_len$/);
    assert.throws(() => hqcEncaps(bend(a.publicKey)), /^Error: qr_hqc_len$/);
    assert.throws(() => hqcEncapsFrom(a.publicKey, bend(randomBytes(16)), randomBytes(16)), /^Error: qr_hqc_len$/);
    assert.throws(() => hqcEncapsFrom(a.publicKey, randomBytes(16), bend(randomBytes(16))), /^Error: qr_hqc_len$/);
    assert.throws(() => hqcDecaps(bend(a.secretKey), sent.ciphertext), /^Error: qr_hqc_len$/);
    assert.throws(() => hqcDecaps(a.secretKey, bend(sent.ciphertext)), /^Error: qr_hqc_len$/);
  }
});
