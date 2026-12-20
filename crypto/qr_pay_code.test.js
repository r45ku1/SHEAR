// she1 on the new chain (owner ruling C-1068, PL-3 B; R174 and the wallet side of R172): the
// whole payment code (version, owner tag, diversifier, X25519 key, HQC-1 key) in bech32m form,
// about 3,800 characters. It is copied, pasted and scanned, never typed. Its checksum refuses any
// changed character; its uppercase form is the QR form; a short fingerprint over every part is
// shown beside it.
import test from 'node:test';
import assert from 'node:assert/strict';
import { encodePayCode, decodePayCode, payCodeFingerprint, payCodeQrText, PAY_CODE_BYTES, PAY_CODE_VERSION } from './qr/pay_code.js';
import { deliveryKeys } from './qr/note_seal.js';
import { walletKeys } from './qr/tx_build.js';
import { HQC1 } from './qr/hqc.js';

const CHARSET = 'qpzry9x8gf2tvdw0s3jn54khce6mua7l';

function code(seedByte = 0x11, index = 0) {
  const seed = Buffer.alloc(32, seedByte);
  const keys = walletKeys(seed);
  const { d, addr } = keys.address(index);
  const { xPublic, hqcPublic } = deliveryKeys(seed, 0);
  return { addr, d, xPublic, hqcPublic };
}

test('a payment code is version, owner tag, diversifier and both public keys: 2,370 bytes, 3,802 characters', () => {
  assert.equal(PAY_CODE_VERSION, 1);
  assert.equal(PAY_CODE_BYTES, 1 + 48 + 48 + 32 + HQC1.publicKey);
  const c = code();
  const text = encodePayCode(c);
  assert.ok(text.startsWith('she1'));
  assert.equal(text.length, 3802);
  assert.equal(text, text.toLowerCase());
  const back = decodePayCode(text);
  for (const k of ['addr', 'd', 'xPublic', 'hqcPublic']) assert.deepEqual(back[k], c[k], k);
});

test('the QR form is the same code in upper case, and it decodes; a mixed case is refused', () => {
  const text = encodePayCode(code());
  const qr = payCodeQrText(text);
  assert.equal(qr, text.toUpperCase());
  assert.match(qr, /^[0-9A-Z]+$/, 'QR alphanumeric mode only');
  assert.deepEqual(decodePayCode(qr).hqcPublic, code().hqcPublic);
  assert.throws(() => decodePayCode(text.slice(0, 100) + text.slice(100).toUpperCase()), /qr_pay_code_case/);
  assert.equal(decodePayCode(`  ${text}\n`).d.length, 48, 'blank space round a pasted code is dropped');
});

test('any one changed character is refused, at every place of the code', () => {
  const text = encodePayCode(code());
  for (let i = 4; i < text.length; i++) {
    const other = CHARSET[(CHARSET.indexOf(text[i]) + 1 + (i % 31)) % 32];
    const bad = text.slice(0, i) + other + text.slice(i + 1);
    assert.throws(() => decodePayCode(bad), /qr_pay_code_checksum/, `place ${i}`);
  }
});

test('a dropped, added or swapped character, another prefix or a cut code is refused', () => {
  const text = encodePayCode(code());
  assert.throws(() => decodePayCode(text.slice(0, 500) + text.slice(501)), /qr_pay_code/);
  assert.throws(() => decodePayCode(text.slice(0, 500) + 'q' + text.slice(500)), /qr_pay_code/);
  assert.throws(() => decodePayCode(text.slice(0, -1)), /qr_pay_code/);
  assert.throws(() => decodePayCode(`shear1${text.slice(4)}`), /qr_pay_code_prefix/);
  assert.throws(() => decodePayCode(`ssa1${text.slice(4)}`), /qr_pay_code_prefix/);
  assert.throws(() => decodePayCode('she1qqqqqq'), /qr_pay_code/);
  assert.throws(() => decodePayCode(text.replace('1', 'b')), /qr_pay_code/);
});

test('a code of another version or length is refused even with a good checksum', () => {
  const c = code();
  assert.throws(() => decodePayCode(encodePayCode(c, { version: 2 })), /qr_pay_code_version/);
  assert.throws(() => encodePayCode({ ...c, d: Buffer.alloc(47) }), /qr_pay_code_part/);
  assert.throws(() => encodePayCode({ ...c, hqcPublic: Buffer.alloc(HQC1.publicKey - 1) }), /qr_pay_code_part/);
});

test('the fingerprint covers every part: change any one and it changes', () => {
  const c = code();
  const fp = payCodeFingerprint(encodePayCode(c));
  assert.match(fp, /^[0-9A-F]{4}( [0-9A-F]{4}){4}$/);
  assert.equal(payCodeFingerprint(payCodeQrText(encodePayCode(c))), fp);
  for (const k of ['addr', 'd', 'xPublic', 'hqcPublic']) {
    const other = { ...c, [k]: Buffer.from(c[k]) };
    other[k][other[k].length - 1] ^= 1;
    assert.notEqual(payCodeFingerprint(encodePayCode(other)), fp, k);
  }
  const second = code(0x11, 1);
  assert.notEqual(payCodeFingerprint(encodePayCode(second)), fp, 'another address of the same wallet');
});
