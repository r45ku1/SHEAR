// The note delivery and payment code vector is what crypto/qr makes. A change that moves any of
// these bytes writes crypto/vectors/qr_note_seal.json again in the same commit
// (node crypto/vectors/qr_note_seal.mjs); the wallet's native library and its Dart binding are
// checked against the same file.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { qrNoteSealVectors, VECTOR_FILE } from './vectors/qr_note_seal.mjs';
import { deliveryKeys, openNote } from './qr/note_seal.js';

test('the note delivery vector file is what crypto/qr makes', () => {
  const onDisk = JSON.parse(fs.readFileSync(VECTOR_FILE, 'utf8'));
  assert.deepEqual(onDisk, JSON.parse(JSON.stringify(qrNoteSealVectors())));
});

test('the vector\'s strangers and bent memo slots open nothing', () => {
  const v = JSON.parse(fs.readFileSync(VECTOR_FILE, 'utf8'));
  const keyOf = (k) => ({ xSecret: Buffer.from(k.xSecret, 'hex'), xPublic: Buffer.from(k.xPublic, 'hex'), hqcPublic: Buffer.from(k.hqcPublic, 'hex'), hqcSecret: Buffer.from(k.hqcSecret, 'hex') });
  for (const s of v.seals) {
    assert.ok(openNote(keyOf(v.keys[s.to]), Buffer.from(s.ct, 'hex')));
    for (const i of v.strangers) assert.equal(openNote(keyOf(v.keys[i]), Buffer.from(s.ct, 'hex')), null);
  }
  for (const ct of v.bent) assert.equal(openNote(keyOf(v.keys[0]), Buffer.from(ct, 'hex')), null);
  assert.deepEqual(keyOf(v.keys[0]).xPublic, deliveryKeys(Buffer.from(v.keys[0].seed, 'hex'), 0).xPublic);
});
