// she1 on the new chain: the payment code (owner ruling C-1068, PL-3 B; R174; the wallet side of
// R172). A payer needs the owner tag and diversifier of the address and the owner's two delivery
// keys, so the code is all of them: version 1, owner tag (48), diversifier (48), X25519 key (32),
// HQC-1 key (2,241), 2,370 bytes in bech32m form with the prefix she: 3,802 characters. It is
// copied, pasted and scanned, never typed. The bech32m checksum is computed over the whole string,
// as for a short one: any one changed character is refused at any length (a single error can
// never be a multiple of the checksum's generator). Standard bech32m stops at 90 characters, so
// this is a Shear form; general bech32 tools refuse it. The QR form is the code in upper case
// (alphanumeric mode); the fingerprint shown beside it is a hash of the whole code.
import { H } from './suite.js';
import { bech32mEncode, bech32mDecode } from './bech32m.js';
import { HQC1 } from './hqc.js';

export const PAY_CODE_VERSION = 1;
export const PAY_CODE_HRP = 'she';
const PARTS = [['addr', 48], ['d', 48], ['xPublic', 32], ['hqcPublic', HQC1.publicKey]];
export const PAY_CODE_BYTES = 1 + PARTS.reduce((n, [, len]) => n + len, 0);
export function encodePayCode(parts, { version = PAY_CODE_VERSION } = {}) {
  const bytes = [Buffer.from([version])];
  for (const [name, len] of PARTS) {
    const p = parts?.[name];
    if (!Buffer.isBuffer(p) || p.length !== len) throw new Error(`qr_pay_code_part:${name}`);
    bytes.push(p);
  }
  return bech32mEncode(PAY_CODE_HRP, Buffer.concat(bytes));
}

// The code's bytes, from its text in either case (not mixed); blank space round it is dropped.
function codeBytes(text) {
  const bytes = bech32mDecode(PAY_CODE_HRP, text, 'qr_pay_code');
  if (bytes.length !== PAY_CODE_BYTES) throw new Error('qr_pay_code_length');
  if (bytes[0] !== PAY_CODE_VERSION) throw new Error('qr_pay_code_version');
  return bytes;
}

export function decodePayCode(text) {
  const bytes = codeBytes(text);
  const out = { version: bytes[0] };
  let at = 1;
  for (const [name, len] of PARTS) out[name] = Buffer.from(bytes.subarray(at, (at += len)));
  return out;
}

export function payCodeQrText(text) {
  codeBytes(text);
  return text.trim().toUpperCase();
}

// Twenty hex digits in five groups of four, over every byte of the code.
export function payCodeFingerprint(text) {
  const fp = H('payFp', codeBytes(text)).subarray(0, 10).toString('hex').toUpperCase();
  return fp.match(/.{4}/g).join(' ');
}
