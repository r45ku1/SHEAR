// The shared vector of note delivery and she1 payment codes (owner rulings C-1068, C-1069), made by
// crypto/qr/note_seal.js and crypto/qr/pay_code.js with fixed randomness. Checked against them by
// crypto/qr_note_seal_vectors.test.js; the wallet's native library (crypto/native/qr/wallet) and
// its Dart binding make and open the same bytes.
// Run it to write the file again after a change: node crypto/vectors/qr_note_seal.mjs
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { deliveryKeys, sealNote, openNote, noteSealKey } from '../qr/note_seal.js';
import { encodePayCode, payCodeFingerprint, payCodeQrText } from '../qr/pay_code.js';
import { encodeClaimTag } from '../qr/claim_tag_text.js';
import { claimKeySecret, claimKeyTag } from '../qr/dins.js';
import { spendSecret, nullifierKey, diversifier, ownerTag } from '../qr/note.js';
import { SHE_ASSET, assetTag } from '../qr/params.js';

const hex = (b) => Buffer.from(b).toString('hex');
const run = (n, seed) => Buffer.from(Array.from({ length: n }, (_, i) => (seed + 13 * i) & 0xff));

export function qrNoteSealVectors() {
  const seeds = [run(32, 0x01), run(32, 0xa7)];
  const keys = [];
  for (const seed of seeds) {
    for (const index of [0, 1]) {
      const k = deliveryKeys(seed, index);
      keys.push({ seed: hex(seed), index, xSecret: hex(k.xSecret), xPublic: hex(k.xPublic), hqcPublic: hex(k.hqcPublic), hqcSecret: hex(k.hqcSecret) });
    }
  }
  const to = deliveryKeys(seeds[0], 0);
  const memos = [Buffer.alloc(0), Buffer.from('rent for December'), run(255, 0x5c)];
  const seals = memos.map((memo, i) => {
    const note = { value: [0n, 144000n * 100000000n, (1n << 64n) - 1n][i], asset: i === 2 ? assetTag('X') : SHE_ASSET, d: run(48, 0x20 + i), r: run(32, 0x40 + i), memo };
    const rand = { eph: run(32, 0x60 + i), m: run(16, 0x70 + i), salt: run(16, 0x80 + i) };
    const ct = sealNote({ to, ...note, rand });
    const k = noteSealKey(to, ct);
    if (!openNote(to, ct)) throw new Error('vector does not open');
    return {
      to: 0, value: note.value.toString(), asset: hex(note.asset), d: hex(note.d), r: hex(note.r), memo: hex(memo),
      eph: hex(rand.eph), m: hex(rand.m), salt: hex(rand.salt), key: hex(k.key), ct: hex(ct),
    };
  });
  // Opened by nobody: another wallet, another index; and a memo slot not in its one form.
  const strangers = [2, 1];
  const bent = [
    Buffer.concat([Buffer.from([2]), Buffer.from('hi'), Buffer.from([1]), Buffer.alloc(252)]),
    Buffer.concat([Buffer.from([0]), Buffer.from([5]), Buffer.alloc(254)]),
  ].map((slot, i) => hex(sealNote({ to, value: 5n, asset: SHE_ASSET, d: run(48, 0x90), r: run(32, 0x91), rand: { eph: run(32, 0xa0 + i), m: run(16, 0xb0), salt: run(16, 0xc0) }, rawSlot: slot })));

  const codes = seeds.flatMap((seed) => [0, 7].map((index) => {
    const nk = nullifierKey(spendSecret(seed));
    const d = diversifier(seed, index);
    const k = deliveryKeys(seed, 0);
    const text = encodePayCode({ addr: ownerTag(nk, d), d, xPublic: k.xPublic, hqcPublic: k.hqcPublic });
    return { seed: hex(seed), index, addr: hex(ownerTag(nk, d)), d: hex(d), text, qr: payCodeQrText(text), fingerprint: payCodeFingerprint(text) };
  }));

  // shc1 claim tags (R172): what a wallet shows for mining and a node takes with --claim-key.
  const claimTags = seeds.flatMap((seed) => [0, 3].map((index) => {
    const tag = claimKeyTag(claimKeySecret(spendSecret(seed), index));
    return { seed: hex(seed), index, tag: hex(tag), text: encodeClaimTag(tag) };
  }));

  return {
    about: 'Shared vector of note delivery (C-1069) and she1 payment codes (C-1068): made by crypto/vectors/qr_note_seal.mjs from crypto/qr, checked by crypto/qr_note_seal_vectors.test.js, crypto/native/qr/wallet and wallet/test/qr_note_seal_vector_test.dart.',
    keys, seals, strangers, bent, codes, claimTags,
  };
}

export const VECTOR_FILE = path.join(path.dirname(fileURLToPath(import.meta.url)), 'qr_note_seal.json');

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  fs.writeFileSync(VECTOR_FILE, `${JSON.stringify(qrNoteSealVectors(), null, 1)}\n`);
  console.log(`wrote ${path.relative(process.cwd(), VECTOR_FILE)}`);
}
