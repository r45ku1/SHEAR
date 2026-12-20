// Build one lock-book share from a job. The caller passes the claim key's public tag
// and nothing of its secret. The share's own secret is written owner-only and flushed
// before the share bytes are handed to send. A job may be the native candidate or the
// JSON job the pool sends on login. A developer job is marked hash "dev". Any other
// job is hashed with ShearHash.
import { randomBytes } from 'node:crypto';
import { closeSync, fchmodSync, fsyncSync, openSync, writeSync } from 'node:fs';
import { join } from 'node:path';
import { QHEADER_VERSION, TEMPLATE_KEYS, bodyRootFrom, encodeHeader } from '../crypto/qr/block.js';
import { devShareHash } from '../crypto/qr/dev_kit.js';
import { shearHashPow } from '../crypto/qr/pow.js';
import { shareCommit } from '../crypto/qr/dins.js';
import { coinbaseDigest, encodeCoinbase, meetsWork, tierWork } from '../crypto/qr/share_dag.js';

const LOW_MASK = (1n << 56n) - 1n;
const U64_MAX = (1n << 64n) - 1n;

function flushSecret(dir, secret, name) {
  const secretFile = join(dir, name);
  const fd = openSync(secretFile, 'wx', 0o600);
  try {
    fchmodSync(fd, 0o600);
    writeSync(fd, secret);
    fsyncSync(fd);
  } finally {
    closeSync(fd);
  }
  const dirFd = openSync(dir, 'r');
  try {
    fsyncSync(dirFd);
  } finally {
    closeSync(dirFd);
  }
}

function copy48(v) {
  if (Buffer.isBuffer(v) && v.length === 48) return v;
  if (typeof v === 'string' && /^[0-9a-fA-F]{96}$/.test(v)) return Buffer.from(v, 'hex');
  return null;
}

function copyU64(v) {
  if (typeof v === 'bigint' && v >= 0n && v <= U64_MAX) return v;
  if (typeof v === 'number' && Number.isSafeInteger(v) && v >= 0) return BigInt(v);
  if (typeof v === 'string' && /^[0-9]+$/.test(v)) {
    const n = BigInt(v);
    if (n <= U64_MAX) return n;
  }
  return null;
}

function jobHash(job) {
  if (!job) throw new Error('shear_mine_hash');
  if (job.hash === 'dev') return devShareHash;
  if (job.hash === undefined || job.hash === 'shear') return shearHashPow;
  throw new Error('shear_mine_hash');
}

function jobToMine(job) {
  const prev = copy48(job.prev);
  const timeMs = copyU64(job.timeMs);
  if (!prev || timeMs === null || !job.template || typeof job.template !== 'object') {
    throw new Error('shear_mine_job');
  }
  const template = {};
  for (const key of TEMPLATE_KEYS) {
    const raw = job.template[key];
    const bytes = copy48(raw);
    if (bytes) {
      template[key] = bytes;
      continue;
    }
    const n = copyU64(raw);
    if (n !== null) {
      template[key] = n;
      continue;
    }
    throw new Error('shear_mine_job');
  }
  return { prev, timeMs, bits: job.bits, template };
}

export function mineShearShare({ job, tag, tier, feeBps, poolCommitment, dir, send }) {
  const hash = jobHash(job);
  const native = jobToMine(job);
  const secret = randomBytes(32);
  const commitment = shareCommit(tag, secret);
  flushSecret(dir, secret, `${commitment.toString('hex')}.secret`);
  const pool = feeBps === 0 ? Buffer.alloc(48) : poolCommitment;
  const coinbase = { commitment, tier, feeBps, poolCommitment: pool };
  const bodyRoot = bodyRootFrom({ ...native.template, coinbase: coinbaseDigest(coinbase) });
  let low = BigInt(`0x${randomBytes(7).toString('hex')}`);
  let header;
  for (;;) {
    header = encodeHeader({
      version: QHEADER_VERSION,
      prev: native.prev,
      bodyRoot,
      timeMs: native.timeMs,
      bits: native.bits,
      nonce: (BigInt(tier) << 56n) | low,
    });
    if (meetsWork(hash(header), tierWork(tier))) break;
    low = (low + 1n) & LOW_MASK;
  }
  const share = { header, coinbase, template: native.template };
  send(Buffer.concat([header, encodeCoinbase(coinbase)]));
  return share;
}
