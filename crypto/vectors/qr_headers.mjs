// Shared vector: how a light wallet checks the headers a node gives it (owner ruling PL-7 B). Made
// from crypto/qr itself: the node's own verdicts (QNode.checkHeaders) on a regtest chain and on
// headers with one thing changed, the difficulty rule (difficulty.js bitsAfter), a block's target
// work (share_dag.js blockWork) and the work test (meetsWork). Checked by
// crypto/qr_headers_vectors.test.js and by wallet/test/qr_header_check_test.dart, which must reach
// the same verdict, reason and height on every case.
//
// The chain is mined with the developer hash (dev_kit.js devShareHash: SHA-256 of the header), so
// the file is the same on any machine; the wallet's check takes the hash as a function, and the
// ShearHash-v3 library is checked against the chain's on its own.
// Run it to write the file again after a change: node crypto/vectors/qr_headers.mjs
import fs from 'node:fs';
import path from 'node:path';
import { createHash } from 'node:crypto';
import { fileURLToPath } from 'node:url';
import { devNode, honestNodeMiner, walletKeys } from '../qr/dev_kit.js';
import { bitsAfter, MIN_BITS, MAX_BITS } from '../qr/difficulty.js';
import { blockWork, meetsWork, HEADER_AHEAD_MS } from '../qr/share_dag.js';
import { headerId } from '../qr/block.js';

const hex = (b) => Buffer.from(b).toString('hex');
const run = (n, seed) => Buffer.from(Array.from({ length: n }, (_, i) => (seed + 13 * i) & 0xff));
const point = (p) => ({ id: hex(p.id), height: p.height, bits: p.bits, timeMs: String(p.timeMs) });
const LENGTH = 40;

function chain() {
  const { node, clock } = devNode();
  const miner = honestNodeMiner({ node, keys: walletKeys(run(32, 0x21)), clock });
  while (node.height < LENGTH) miner.mine();
  return { node, clock, headers: node.headers(1, LENGTH) };
}

// A header with one thing changed: (bytes) => changed copy.
const set = (at, write) => (h) => {
  const b = Buffer.from(h);
  write(b, at);
  return b;
};
// The header with the first nonce (its two low bytes) whose hash does, or does not, meet its work.
function nonceThat(node, header, meets) {
  const bits = header.readUInt32LE(108);
  for (let n = 0; n < 1 << 16; n++) {
    const b = Buffer.from(header);
    b.writeUInt16LE(n, 112);
    if (meetsWork(node.dag.shareHash(b), blockWork(bits)) === meets) return b;
  }
  throw new Error('qr_headers_vector_nonce');
}

export function qrHeadersVectors() {
  const { node, clock, headers } = chain();
  const nowMs = clock.ms;
  const whole = node.checkHeaders(headers, 0);
  if (!whole.ok) throw new Error(`qr_headers_vector_chain:${whole.reason}`);
  const at = 20;
  const parent = node.at(at - 1);
  const changes = [
    ['the previous block named wrongly', set(4, (b, i) => { b[i] ^= 1; })],
    ['a time no later than its parent', set(100, (b, i) => b.writeBigUInt64LE(parent.timeMs, i))],
    ['a time from the future', set(100, (b, i) => b.writeBigUInt64LE(nowMs + HEADER_AHEAD_MS + 1n, i))],
    ['other bits', set(108, (b, i) => b.writeUInt32LE(b.readUInt32LE(i) + 1, i))],
    ['not enough work', (h) => nonceThat(node, h, false)],
    ['another version', set(0, (b, i) => b.writeUInt32LE(2, i))],
    ['a reserved byte set', set(127, (b, i) => { b[i] = 1; })],
    ['one byte short', (h) => h.subarray(0, 127)],
  ];
  const cases = changes.map(([name, change]) => {
    const list = [...headers.slice(0, at - 1), change(headers[at - 1]), ...headers.slice(at)];
    const r = node.checkHeaders(list, 0);
    return { name, at, headers: list.map(hex), verdict: r.ok ? { ok: true, height: r.run.tip.height } : { ok: false, reason: r.reason, height: r.height } };
  });
  // The last header at the edge of the future margin, and just past it, with work that holds.
  for (const [name, ahead] of [['the last header just within the future margin', HEADER_AHEAD_MS], ['the last header just past the future margin', HEADER_AHEAD_MS + 1n]]) {
    const timed = set(100, (b, i) => b.writeBigUInt64LE(nowMs + ahead, i))(headers[LENGTH - 1]);
    const list = [...headers.slice(0, LENGTH - 1), nonceThat(node, timed, true)];
    const r = node.checkHeaders(list, 0);
    cases.push({ name, at: LENGTH, headers: list.map(hex), verdict: r.ok ? { ok: true, height: r.run.tip.height } : { ok: false, reason: r.reason, height: r.height } });
  }
  // A run that starts from a block the wallet already holds.
  const from = 10;
  const middle = node.checkHeaders(headers.slice(from), from);
  if (!middle.ok) throw new Error(`qr_headers_vector_middle:${middle.reason}`);

  // The difficulty rule: parents on, behind and ahead of the schedule, and past both bounds.
  const g = { bits: node.genesis.bits, timeMs: node.genesis.timeMs };
  const parents = [
    [0, 0n], [1, 90_000n], [1, 1n], [5, 450_000n], [5, 450_000n + 54_931n], [5, 450_000n - 54_932n],
    [100, 9_000_000n + 7_200_000n], [100, 9_000_000n - 7_200_000n], [3, 1n], [2_000, 1n],
    [1, 10n ** 12n], [7, 630_000n + 3_600_000n], [7, 630_000n - 3_600_000n], [1_000_000, 90_000_000_000n + 123_457n],
  ];
  const bitsCases = parents.map(([height, dt]) => {
    const p = { height, timeMs: g.timeMs + dt };
    return { height, timeMs: String(p.timeMs), bits: bitsAfter(g, p) };
  });
  const bitsList = [0, 1, 0x8000, 0xffff, 0x10000, MIN_BITS, MIN_BITS + 12_345, 0x00110000, 0x00115555, 20 * 65_536 + 65_535, MAX_BITS];
  const works = bitsList.map((bits) => ({ bits, work: String(blockWork(bits)) }));
  const hashes = Array.from({ length: 12 }, (_, i) => createHash('sha256').update(Buffer.from([i])).digest());
  hashes.push(Buffer.alloc(32, 0xff), Buffer.concat([Buffer.alloc(31), Buffer.from([1])]));
  const meets = [];
  for (const [i, hash] of hashes.entries()) {
    for (const bits of [MIN_BITS, 0x00060000, 0x00110000, 30 * 65_536]) {
      // The edge: the largest hash value that meets the work, and the one above it.
      meets.push({ hash: hex(hash), work: String(blockWork(bits)), meets: meetsWork(hash, blockWork(bits)) });
      if (i === 0) {
        const work = blockWork(bits);
        const space = 1n << 256n;
        const edge = (space - 1n) / work - (space % work === 0n ? 1n : 0n);
        for (const v of [edge, edge + 1n]) {
          const h = Buffer.from(v.toString(16).padStart(64, '0'), 'hex');
          meets.push({ hash: hex(h), work: String(work), meets: meetsWork(h, work) });
        }
      }
    }
  }

  return {
    about: 'How a light wallet checks headers (PL-7 B): made by crypto/vectors/qr_headers.mjs from crypto/qr (QNode.checkHeaders, bitsAfter, blockWork, meetsWork), checked by crypto/qr_headers_vectors.test.js and wallet/test/qr_header_check_test.dart. Work hash: SHA-256 of the header (devShareHash).',
    headerAheadMs: String(HEADER_AHEAD_MS),
    genesis: point(node.genesis),
    nowMs: String(nowMs),
    headers: headers.map(hex),
    ids: headers.map((h) => hex(headerId(h))),
    work: String(whole.run.work),
    cases,
    middle: { from: point(node.at(from)), count: headers.length - from, work: String(middle.run.work) },
    bitsCases, works, meets,
  };
}

export const VECTOR_FILE = path.join(path.dirname(fileURLToPath(import.meta.url)), 'qr_headers.json');

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  fs.writeFileSync(VECTOR_FILE, `${JSON.stringify(qrHeadersVectors(), null, 1)}\n`);
  console.log(`wrote ${path.relative(process.cwd(), VECTOR_FILE)}`);
}
