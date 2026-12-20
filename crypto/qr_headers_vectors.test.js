// The header-check vector (crypto/vectors/qr_headers.json, PL-7 B) says what crypto/qr says now.
// The chain in it was mined with fresh share secrets, so it is not made again byte for byte;
// every verdict, id, work and bits figure in it is checked against the node's rules instead.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { VECTOR_FILE } from './vectors/qr_headers.mjs';
import { devNode } from './qr/dev_kit.js';
import { bitsAfter } from './qr/difficulty.js';
import { blockWork, meetsWork, HEADER_AHEAD_MS } from './qr/share_dag.js';
import { headerId } from './qr/block.js';

const v = JSON.parse(fs.readFileSync(VECTOR_FILE, 'utf8'));
const buf = (h) => Buffer.from(h, 'hex');
const verdict = (r) => (r.ok ? { ok: true, height: r.run.tip.height } : { ok: false, reason: r.reason, height: r.height });

test('the chain, every changed header and the run from the middle get the node\'s verdicts', () => {
  const genesisTimeMs = BigInt(v.genesis.timeMs);
  const { node, clock } = devNode({ genesisTimeMs });
  clock.ms = BigInt(v.nowMs);
  assert.equal(v.headerAheadMs, String(HEADER_AHEAD_MS));
  assert.deepEqual({ id: node.genesis.id.toString('hex'), height: 0, bits: node.genesis.bits, timeMs: String(node.genesis.timeMs) }, v.genesis);
  const headers = v.headers.map(buf);
  assert.deepEqual(headers.map((h) => headerId(h).toString('hex')), v.ids);
  const whole = node.checkHeaders(headers, 0);
  assert.ok(whole.ok, whole.reason);
  assert.equal(String(whole.run.work), v.work);
  const from = whole.run.chain[v.middle.from.height - 1];
  assert.deepEqual({ id: from.id.toString('hex'), height: from.height, bits: from.bits, timeMs: String(from.timeMs) }, v.middle.from);
  assert.equal(String(whole.run.cum.at(-1) - whole.run.cum[v.middle.from.height - 1]), v.middle.work);
  assert.equal(v.middle.count, headers.length - v.middle.from.height);
  const reasons = new Set();
  for (const c of v.cases) {
    assert.deepEqual(verdict(node.checkHeaders(c.headers.map(buf), 0)), c.verdict, c.name);
    if (!c.verdict.ok) reasons.add(c.verdict.reason);
  }
  for (const r of ['header_prev', 'share_time', 'block_time_ahead', 'share_bits', 'block_work', 'malformed:qr_header_version', 'malformed:qr_header_reserved', 'malformed:qr_header_len']) assert.ok(reasons.has(r), r);
  assert.deepEqual(v.cases.find((c) => c.name === 'the last header just within the future margin').verdict, { ok: true, height: headers.length });
  assert.deepEqual(v.cases.find((c) => c.name === 'the last header just past the future margin').verdict, { ok: false, reason: 'block_time_ahead', height: headers.length });
});

test('the difficulty rule, block work and the work test agree with the chain', () => {
  const g = { bits: v.genesis.bits, timeMs: BigInt(v.genesis.timeMs) };
  for (const c of v.bitsCases) assert.equal(bitsAfter(g, { height: c.height, timeMs: BigInt(c.timeMs) }), c.bits);
  assert.ok(new Set(v.bitsCases.map((c) => c.bits)).size >= 8);
  for (const c of v.works) assert.equal(String(blockWork(c.bits)), c.work);
  for (const c of v.meets) assert.equal(meetsWork(buf(c.hash), BigInt(c.work)), c.meets);
  assert.ok(v.meets.some((c) => c.meets) && v.meets.some((c) => !c.meets));
});
