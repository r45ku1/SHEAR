// Quantum-resistant node: how a node writes its state and its blocks to disk and reads them
// back (docs/qr/QR-DESIGN.md section 30). One encoding for every value a node keeps: byte
// strings, whole numbers of any size, maps and sets in their order, lists and plain records.
// What is read back is equal to what was written and shares nothing with it. Text, not a
// consensus encoding: nothing in a block or a hash depends on it.
import { createHash } from 'node:crypto';

function pack(v, path) {
  if (v === null || typeof v === 'string' || typeof v === 'boolean') return v;
  if (typeof v === 'number') {
    if (!Number.isFinite(v)) throw new Error(`qr_state_number:${path}`);
    return v;
  }
  if (typeof v === 'bigint') return { $n: v.toString() };
  if (Buffer.isBuffer(v)) return { $b: v.toString('hex') };
  if (Array.isArray(v)) {
    const out = [];
    // A list with a gap is not a list this encoding knows.
    for (let i = 0; i < v.length; i++) {
      if (!Object.hasOwn(v, i)) throw new Error(`qr_state_gap:${path}`);
      out.push(pack(v[i], `${path}[${i}]`));
    }
    return out;
  }
  if (v instanceof Map) return { $m: [...v].map(([k, x], i) => [pack(k, `${path}<${i}>`), pack(x, `${path}<${i}>`)]) };
  if (v instanceof Set) return { $s: [...v].map((x, i) => pack(x, `${path}{${i}}`)) };
  if (typeof v === 'object' && Object.getPrototypeOf(v) === Object.prototype) {
    const out = {};
    for (const [k, x] of Object.entries(v)) {
      if (x === undefined) continue;
      out[k] = pack(x, `${path}.${k}`);
    }
    return { $o: out };
  }
  throw new Error(`qr_state_type:${path}`);
}

function unpack(v) {
  if (v === null || typeof v !== 'object') return v;
  if (Array.isArray(v)) return v.map(unpack);
  const keys = Object.keys(v);
  if (keys.length !== 1) throw new Error('qr_state_form');
  const [k] = keys;
  if (k === '$n') return BigInt(v.$n);
  if (k === '$b') return Buffer.from(v.$b, 'hex');
  if (k === '$m') return new Map(v.$m.map(([a, b]) => [unpack(a), unpack(b)]));
  if (k === '$s') return new Set(v.$s.map(unpack));
  if (k === '$o') return Object.fromEntries(Object.entries(v.$o).map(([name, x]) => [name, unpack(x)]));
  throw new Error('qr_state_form');
}

// A value as bytes, and back.
export function encodeState(value) {
  return Buffer.from(JSON.stringify(pack(value, '')), 'utf8');
}
export function decodeState(bytes) {
  if (!Buffer.isBuffer(bytes)) throw new Error('qr_state_bytes');
  let parsed;
  try {
    parsed = JSON.parse(bytes.toString('utf8'));
  } catch {
    throw new Error('qr_state_form');
  }
  return unpack(parsed);
}

// A file's contents: one line naming what it is and the SHA-256 of what follows, then the
// encoded value. A file that was cut short or changed does not read back: sealed() throws.
export function seal(kind, value) {
  const body = encodeState(value);
  const head = JSON.stringify({ quill: kind, bytes: body.length, sha256: createHash('sha256').update(body).digest('hex') });
  return Buffer.concat([Buffer.from(`${head}\n`, 'utf8'), body]);
}
export function sealed(kind, bytes) {
  if (!Buffer.isBuffer(bytes)) throw new Error('qr_state_bytes');
  const cut = bytes.indexOf(0x0a);
  if (cut < 0) throw new Error('qr_state_seal');
  let head;
  try {
    head = JSON.parse(bytes.subarray(0, cut).toString('utf8'));
  } catch {
    throw new Error('qr_state_seal');
  }
  const body = bytes.subarray(cut + 1);
  if (head === null || typeof head !== 'object' || head.quill !== kind || head.bytes !== body.length) throw new Error('qr_state_seal');
  if (createHash('sha256').update(body).digest('hex') !== head.sha256) throw new Error('qr_state_seal');
  return decodeState(body);
}
