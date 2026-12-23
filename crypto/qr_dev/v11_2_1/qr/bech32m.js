// bech32m text for wallet-facing codes on the new chain (owner ruling C-1068): she1 payment codes
// (crypto/qr/pay_code.js) and shc1 claim tags (crypto/qr/claim_tag_text.js). The checksum is
// BIP-350's, computed over the whole string at any length: any one changed character is refused
// (a single error is never a multiple of the generator). Text is taken in one case, lower or upper
// (the QR form), with blank space round it dropped. Refusals name `what`: <what>_case, _prefix,
// _chars, _checksum, _padding.
const CHARSET = 'qpzry9x8gf2tvdw0s3jn54khce6mua7l';
const BECH32M = 0x2bc830a3;
const GEN = [0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3];

function polymod(values) {
  let chk = 1;
  for (const v of values) {
    const top = chk >>> 25;
    chk = (((chk & 0x1ffffff) << 5) ^ v) >>> 0;
    for (let i = 0; i < 5; i++) if ((top >>> i) & 1) chk = (chk ^ GEN[i]) >>> 0;
  }
  return chk;
}

const hrpExpand = (hrp) => [...[...hrp].map((c) => c.charCodeAt(0) >> 5), 0, ...[...hrp].map((c) => c.charCodeAt(0) & 31)];

function toWords(bytes) {
  const out = [];
  let acc = 0;
  let bits = 0;
  for (const b of bytes) {
    acc = (acc << 8) | b;
    bits += 8;
    while (bits >= 5) {
      bits -= 5;
      out.push((acc >> bits) & 31);
    }
    acc &= (1 << bits) - 1;
  }
  if (bits > 0) out.push((acc << (5 - bits)) & 31);
  return out;
}

function fromWords(words, what) {
  const out = [];
  let acc = 0;
  let bits = 0;
  for (const w of words) {
    acc = (acc << 5) | w;
    bits += 5;
    if (bits >= 8) {
      bits -= 8;
      out.push((acc >> bits) & 0xff);
    }
    acc &= (1 << bits) - 1;
  }
  if (bits >= 5 || acc !== 0) throw new Error(`${what}_padding`);
  return Buffer.from(out);
}

export function bech32mEncode(hrp, bytes) {
  const words = toWords(bytes);
  const mod = polymod([...hrpExpand(hrp), ...words, 0, 0, 0, 0, 0, 0]) ^ BECH32M;
  const check = Array.from({ length: 6 }, (_, i) => (mod >>> (5 * (5 - i))) & 31);
  return `${hrp}1${[...words, ...check].map((w) => CHARSET[w]).join('')}`;
}

export function bech32mDecode(hrp, text, what) {
  if (typeof text !== 'string') throw new Error(what);
  const t = text.trim();
  if (t !== t.toLowerCase() && t !== t.toUpperCase()) throw new Error(`${what}_case`);
  const s = t.toLowerCase();
  const one = s.lastIndexOf('1');
  if (one < 1 || s.slice(0, one) !== hrp) throw new Error(`${what}_prefix`);
  const words = [...s.slice(one + 1)].map((c) => CHARSET.indexOf(c));
  if (words.length < 6 || words.some((w) => w < 0)) throw new Error(`${what}_chars`);
  if (polymod([...hrpExpand(hrp), ...words]) !== BECH32M) throw new Error(`${what}_checksum`);
  return fromWords(words.slice(0, -6), what);
}
