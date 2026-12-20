/**
 * FS-1 native glue. Consensus verify is the native addon, not a JS second verifier.
 * Missing addon → verify returns false (never throws).
 */
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
import path from 'node:path';

const require = createRequire(import.meta.url);
const dir = path.dirname(fileURLToPath(import.meta.url));

let native = null;
let nativeLoadError = '';

function noteNativeLoadFailure(reason) {
  native = null;
  // The detailed reason stays on nativeLoadError. Its text can name a filesystem path, so it is not written.
  nativeLoadError = String(reason || 'unknown');
}

const admitDisabled = String(process.env.SHEAR_ADMIT_DISABLE || '').trim() === '1';
if (admitDisabled) {
  noteNativeLoadFailure('SHEAR_ADMIT_DISABLE=1');
} else {
  try {
    native = require(path.join(dir, 'native', 'shearadmit.node'));
  } catch (err) {
    const code = err && err.code ? `${err.code}: ` : '';
    const msg = err && err.message ? err.message : String(err);
    noteNativeLoadFailure(`${code}${msg}`);
  }
}

export function nativeLoadErrorText() {
  return nativeLoadError;
}

/** Fixed code for range warnings. The stored loader text can name a path, so it is not this. */
export function nativeRangeUnavailableCode() {
  return nativeLoadError ? 'native-range-unavailable' : '';
}

export function nativeLoaded() {
  return !!native;
}

function as32(x) {
  if (x == null) return null;
  const b = Buffer.isBuffer(x) ? x : Buffer.from(x);
  if (b.length !== 32) return null;
  return b;
}

export function noteH() {
  if (!native) return null;
  return Buffer.from(native.noteH());
}

/** A safe integer, or the decimal text of any u64. Never Number() on a big digit string. */
export function rangeAmountArg(v) {
  if (typeof v === 'bigint') {
    if (v < 0n || v > 0xffffffffffffffffn) return null;
    return v.toString();
  }
  if (typeof v === 'number') {
    if (!Number.isSafeInteger(v) || v < 0) return null;
    return v;
  }
  if (typeof v === 'string' && /^[0-9]+$/.test(v)) return v;
  return null;
}

export function nativeProveRange(v, r, hedge = null) {
  if (!native) return null;
  const arg = rangeAmountArg(v);
  if (arg == null) return null;
  try {
    const o = hedge && hedge.length === 32
      ? native.proveRange(arg, as32(r), as32(hedge))
      : native.proveRange(arg, as32(r));
    return o && o.length ? Buffer.from(o) : null;
  } catch {
    return null;
  }
}

export function nativeVerifyRange(c, proof) {
  if (!native) return false;
  try {
    const pr = Buffer.isBuffer(proof) ? proof : (proof ? Buffer.from(proof) : Buffer.alloc(0));
    return !!native.verifyRange(as32(c), pr);
  } catch {
    return false;
  }
}

/** True when the addon carries the FS-1 spend. */
export function fs1NativeLoaded() {
  return !!(native && typeof native.fs1Verify === 'function' && typeof native.fs1TreeNew === 'function');
}

export function fs1BlobCap(n) {
  if (!fs1NativeLoaded()) return 0;
  try {
    return Number(native.fs1BlobCap(n >>> 0)) || 0;
  } catch {
    return 0;
  }
}

export function fs1RecordBytes() {
  if (!fs1NativeLoaded()) return 0;
  return Number(native.fs1RecordBytes()) || 0;
}

/**
 * The digest (64 bytes) of the FS-1 generator set the loaded addon proves and
 * verifies with, hashed by the addon from the points it uses. Null when the
 * addon is not loaded or does not carry the export.
 */
export function fs1GeneratorsDigest() {
  if (!fs1NativeLoaded() || typeof native.fs1GeneratorsDigest !== 'function') return null;
  try {
    const o = native.fs1GeneratorsDigest();
    return o && o.length === 64 ? Buffer.from(o) : null;
  } catch {
    return null;
  }
}

/** FS-1 root of a note buffer (64 bytes per note). Null when a note is not a leaf. */
export function fs1RootOf(notes) {
  if (!fs1NativeLoaded()) return null;
  try {
    const o = native.fs1Root(Buffer.from(notes));
    return o && o.length === 32 ? Buffer.from(o) : null;
  } catch {
    return null;
  }
}

/** A native FS-1 tree. The addon frees it with the returned object. */
export function fs1TreeNew() {
  if (!fs1NativeLoaded()) return null;
  try {
    return native.fs1TreeNew();
  } catch {
    return null;
  }
}

export function fs1TreeLen(h) {
  return Number(native.fs1TreeLen(h));
}

export function fs1TreeAppend(h, notes) {
  try {
    return !!native.fs1TreeAppend(h, Buffer.from(notes));
  } catch {
    return false;
  }
}

export function fs1TreeTruncate(h, len) {
  try {
    return !!native.fs1TreeTruncate(h, len);
  } catch {
    return false;
  }
}

export function fs1TreeRoot(h) {
  try {
    const o = native.fs1TreeRoot(h);
    return o && o.length === 32 ? Buffer.from(o) : null;
  } catch {
    return null;
  }
}

/** Prove a spend against a tree handle. `xs` is one 32-byte admit scalar per index. */
export function fs1Prove(h, { indices, xs, digest, anchor, threads = 0 }) {
  if (!fs1NativeLoaded() || !h) return null;
  try {
    const o = native.fs1Prove(h, indices.map(Number), Buffer.concat(xs.map((x) => as32(x))), as32(digest), Number(anchor), threads >>> 0);
    if (!o || o === false) return null;
    return { fs1: Buffer.from(o.fs1), records: Buffer.from(o.records), t: Buffer.from(o.t) };
  } catch {
    return null;
  }
}

/** Consensus verify of one FS-1 spend. False when the addon is missing. */
export function fs1Verify({ fs1, records, root, digest, anchor }) {
  if (!fs1NativeLoaded()) return false;
  try {
    return !!native.fs1Verify(Buffer.from(fs1), Buffer.from(records), as32(root), as32(digest), Number(anchor));
  } catch {
    return false;
  }
}

/**
 * Claim spend. The published record tag is one-time. `nullBases` is one
 * 32-byte epoch base per input. `link` is 96 bytes per input.
 */
export function fs1ProveUnlinked(h, { indices, xs, digest, anchor, threads = 0, nullBases }) {
  if (!fs1NativeLoaded() || !h) return null;
  try {
    const bases = Buffer.isBuffer(nullBases) ? nullBases : Buffer.from(nullBases);
    const o = native.fs1ProveUnlinked(
      h,
      indices.map(Number),
      Buffer.concat(xs.map((x) => as32(x))),
      as32(digest),
      Number(anchor),
      threads >>> 0,
      bases,
    );
    if (!o || o === false) return null;
    return {
      fs1: Buffer.from(o.fs1),
      records: Buffer.from(o.records),
      t: Buffer.from(o.t),
      link: Buffer.from(o.link),
    };
  } catch {
    return null;
  }
}

/** Verify a claim spend whose tag is not the stable FS-1 spend tag. */
export function fs1VerifyUnlinked({ fs1, records, link, root, digest, anchor, nullBases }) {
  if (!fs1NativeLoaded()) return false;
  try {
    return !!native.fs1VerifyUnlinked(
      Buffer.from(fs1),
      Buffer.from(records),
      Buffer.from(link),
      as32(root),
      as32(digest),
      Number(anchor),
      Buffer.isBuffer(nullBases) ? nullBases : Buffer.from(nullBases),
    );
  } catch {
    return false;
  }
}
