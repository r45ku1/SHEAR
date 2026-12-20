// The token launchpad's rules in JavaScript (crypto/qr/token.js; R167, docs/qr/R09-QUILL-TOKEN-SPEC.md
// sections 2.1, 2.4 and 2.7) and the shared vector the wallet's Rust core and the wallet check.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { randomBytes } from 'node:crypto';
import { assetTag, SHE_ASSET } from './qr/params.js';
import {
  CREATOR_WORDS,
  CREATOR_STRETCH,
  TOKEN_MAX_SUPPLY,
  creatorPhrase,
  creatorPhraseBytes,
  creatorSecret,
  tokenFingerprint,
  tokenNameFault,
  tokenTag,
} from './qr/token.js';
import { qrLaunchpadText, qrLaunchpadVectors } from './vectors/qr_launchpad.mjs';

test('the vector files are what crypto/vectors/qr_launchpad.mjs makes', () => {
  const v = qrLaunchpadVectors();
  const onDisk = JSON.parse(fs.readFileSync(new URL('./vectors/qr_launchpad.json', import.meta.url), 'utf8'));
  assert.deepEqual(onDisk, JSON.parse(JSON.stringify(v)));
  assert.equal(fs.readFileSync(new URL('./vectors/qr_launchpad.txt', import.meta.url), 'utf8'), qrLaunchpadText(v));
});

test("Shear's own word list: 2,048 plain words, a-z, 4 to 8 letters, in order, told apart by four letters (SY-24 A)", () => {
  assert.equal(CREATOR_WORDS.length, 2048);
  for (const w of CREATOR_WORDS) assert.match(w, /^[a-z]{4,8}$/);
  assert.deepEqual([...CREATOR_WORDS].sort(), CREATOR_WORDS);
  assert.equal(new Set(CREATOR_WORDS.map((w) => w.slice(0, 4))).size, 2048);
  // One word a line, LF only, nothing else in the file.
  const text = fs.readFileSync(new URL('./qr/creator_words.txt', import.meta.url), 'utf8');
  assert.equal(text, `${CREATOR_WORDS.join('\n')}\n`);
});

test('a phrase is 24 words and gives back its 32 bytes; a changed word is refused by the checksum', () => {
  for (let i = 0; i < 64; i++) {
    const b = randomBytes(32);
    const phrase = creatorPhrase(b);
    assert.equal(phrase.split(' ').length, 24);
    assert.deepEqual(creatorPhraseBytes(phrase), b);
    assert.deepEqual(creatorPhraseBytes(phrase.toUpperCase()), b);
    assert.deepEqual(creatorPhraseBytes(phrase.split(' ').map((w) => w.slice(0, 4)).join('\n')), b);
  }
  // Every single-word change of one phrase: the checksum byte catches all but about 1 in 256.
  const words = creatorPhrase(Buffer.alloc(32, 0x21)).split(' ');
  let caught = 0;
  let tried = 0;
  for (let k = 0; k < 2048; k += 7) {
    if (CREATOR_WORDS[k] === words[5]) continue;
    const changed = [...words];
    changed[5] = CREATOR_WORDS[k];
    tried += 1;
    try {
      creatorPhraseBytes(changed.join(' '));
    } catch (e) {
      assert.equal(e.message, 'phrase_checksum');
      caught += 1;
    }
  }
  assert.ok(caught >= tried - 6, `${caught} of ${tried}`);
  assert.throws(() => creatorPhrase(Buffer.alloc(31)), /creator_entropy/);
});

test('the creator secret is the stretch of the 32 bytes: 48 bytes, not the bytes, and each phrase its own', () => {
  assert.equal(CREATOR_STRETCH, 100_000);
  const a = creatorSecret(Buffer.alloc(32));
  const b = creatorSecret(Buffer.alloc(32, 1));
  assert.equal(a.length, 48);
  assert.notDeepEqual(a, b);
});

test('the name rule: closed alphabet, 3 to 12, hyphens inside, SHE and RHO reserved after the alphabet (SY-23 A, SY-28 A)', () => {
  for (const ok of ['A-B', 'TOKEN1', 'ABCDEFGHIJKL', '123', 'A--B']) assert.equal(tokenNameFault(ok), null, ok);
  for (const reserved of ['SHE', 'RHO']) assert.equal(tokenNameFault(reserved), 'token_name_reserved');
  for (const bad of ['she', 'Rho', 'AB', 'ABCDEFGHIJKLM', '-AB', 'AB-', 'A B', 'A_B', '\u00c0BC', 'SH\u0395', '', 'SHE ']) {
    assert.equal(tokenNameFault(bad), 'token_name', JSON.stringify(bad));
  }
  assert.equal(tokenNameFault(7), 'token_name');
});

test('a token tag is bound to its creator, never SHE, and never an asset tag of a bare name (SY-16 A, VORTICE_NO_MINT)', () => {
  const s1 = creatorSecret(Buffer.alloc(32, 3));
  const s2 = creatorSecret(Buffer.alloc(32, 4));
  const f1 = tokenFingerprint(s1, 'GOLD');
  const f2 = tokenFingerprint(s2, 'GOLD');
  assert.notDeepEqual(f1, f2);
  // One creator's tokens have unrelated fingerprints (R09 2.4).
  assert.notDeepEqual(tokenFingerprint(s1, 'SILVER'), f1);
  const t1 = tokenTag(f1, 'GOLD');
  assert.notDeepEqual(t1, tokenTag(f2, 'GOLD'));
  assert.notDeepEqual(t1, SHE_ASSET);
  assert.notDeepEqual(t1, assetTag('GOLD'));
  assert.throws(() => tokenFingerprint(s1, 'SHE'), /token_name_reserved/);
  assert.throws(() => tokenTag(f1, 'she'), /token_name/);
  assert.throws(() => tokenFingerprint(Buffer.alloc(32), 'GOLD'), /qr_bytes48/);
  assert.equal(TOKEN_MAX_SUPPLY, 9223372036854775807n);
});
