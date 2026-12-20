// What two nodes say to each other, as bytes (QR-DESIGN section 34). One form for each value,
// read strictly: bytes that are not exactly what this node would have written for some value
// are refused (`qr_wire`) before anything else looks at them. Not a consensus encoding: no
// hash covers it.
//
//   0x00 null   0x01 false   0x02 true
//   0x03 a number: 8 bytes, big-endian, at most 2^53 - 1
//   0x04 a whole number: 1 length byte (0 to 32), then that many bytes, big-endian, no leading zero
//   0x05 bytes: 4 length bytes, then the bytes
//   0x06 a list: 4 count bytes, then the values
//   0x07 a record: 1 count byte, then for each key, in ascending order and none twice, 1 length
//        byte, the key (1 to 32 of a-z A-Z 0-9), and its value
export const WIRE = Object.freeze({ maxDepth: 8, maxValues: 1 << 20, maxWhole: 32 });

const KEY = /^[a-zA-Z0-9]{1,32}$/;
const MAX_WHOLE = (1n << BigInt(8 * WIRE.maxWhole)) - 1n;

function write(v, out, depth, seen) {
  const bad = () => new Error('qr_wire_value');
  if (v === null) return void out.push(Buffer.from([0x00]));
  if (v === false) return void out.push(Buffer.from([0x01]));
  if (v === true) return void out.push(Buffer.from([0x02]));
  if (typeof v === 'number') {
    if (!Number.isSafeInteger(v) || v < 0) throw bad();
    const b = Buffer.alloc(9);
    b[0] = 0x03;
    b.writeBigUInt64BE(BigInt(v), 1);
    return void out.push(b);
  }
  if (typeof v === 'bigint') {
    if (v < 0n || v > MAX_WHOLE) throw bad();
    let hex = v === 0n ? '' : v.toString(16);
    if (hex.length % 2) hex = `0${hex}`;
    return void out.push(Buffer.from([0x04, hex.length / 2]), Buffer.from(hex, 'hex'));
  }
  if (Buffer.isBuffer(v)) {
    const head = Buffer.alloc(5);
    head[0] = 0x05;
    head.writeUInt32BE(v.length, 1);
    return void out.push(head, v);
  }
  if (v === undefined || typeof v !== 'object' || depth >= WIRE.maxDepth || seen.has(v)) throw bad();
  seen.add(v);
  if (Array.isArray(v)) {
    const head = Buffer.alloc(5);
    head[0] = 0x06;
    head.writeUInt32BE(v.length, 1);
    out.push(head);
    for (let i = 0; i < v.length; i++) {
      if (!Object.hasOwn(v, i)) throw bad();
      write(v[i], out, depth + 1, seen);
    }
  } else {
    if (Object.getPrototypeOf(v) !== Object.prototype) throw bad();
    const keys = Object.keys(v).sort();
    if (keys.length > 255 || keys.some((k) => !KEY.test(k))) throw bad();
    out.push(Buffer.from([0x07, keys.length]));
    for (const k of keys) {
      out.push(Buffer.from([k.length]), Buffer.from(k, 'latin1'));
      write(v[k], out, depth + 1, seen);
    }
  }
  seen.delete(v);
  return undefined;
}

export function wireEncode(value) {
  const out = [];
  write(value, out, 0, new Set());
  return Buffer.concat(out);
}

// How many bytes wireEncode gives for a value, without making them.
export function wireSize(value) {
  const out = [];
  write(value, out, 0, new Set());
  return out.reduce((n, b) => n + b.length, 0);
}

export function wireDecode(bytes, { maxValues = WIRE.maxValues } = {}) {
  const bad = () => new Error('qr_wire');
  if (!Buffer.isBuffer(bytes)) throw bad();
  let at = 0;
  let values = 0;
  const need = (n) => {
    if (at + n > bytes.length) throw bad();
    at += n;
    return at - n;
  };
  const read = (depth) => {
    values += 1;
    if (values > maxValues) throw bad();
    const tag = bytes[need(1)];
    if (tag === 0x00) return null;
    if (tag === 0x01) return false;
    if (tag === 0x02) return true;
    if (tag === 0x03) {
      const n = bytes.readBigUInt64BE(need(8));
      if (n > BigInt(Number.MAX_SAFE_INTEGER)) throw bad();
      return Number(n);
    }
    if (tag === 0x04) {
      const len = bytes[need(1)];
      if (len > WIRE.maxWhole) throw bad();
      const from = need(len);
      if (len > 0 && bytes[from] === 0) throw bad();
      return len === 0 ? 0n : BigInt(`0x${bytes.toString('hex', from, from + len)}`);
    }
    if (tag === 0x05) {
      const len = bytes.readUInt32BE(need(4));
      const from = need(len);
      return Buffer.from(bytes.subarray(from, from + len));
    }
    if (tag === 0x06) {
      if (depth >= WIRE.maxDepth) throw bad();
      const count = bytes.readUInt32BE(need(4));
      // Every value is at least one byte: a count above what is left is not there.
      if (count > bytes.length - at) throw bad();
      const list = [];
      for (let i = 0; i < count; i++) list.push(read(depth + 1));
      return list;
    }
    if (tag === 0x07) {
      if (depth >= WIRE.maxDepth) throw bad();
      const count = bytes[need(1)];
      const record = {};
      let last = '';
      for (let i = 0; i < count; i++) {
        const len = bytes[need(1)];
        const from = need(len);
        const key = bytes.toString('latin1', from, from + len);
        if (!KEY.test(key) || (i > 0 && !(key > last))) throw bad();
        last = key;
        record[key] = read(depth + 1);
      }
      return record;
    }
    throw bad();
  };
  const value = read(0);
  if (at !== bytes.length) throw bad();
  return value;
}
