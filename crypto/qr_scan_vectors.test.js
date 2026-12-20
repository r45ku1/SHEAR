// The wallet block scan's shared vector (crypto/vectors/qr_scan.json) holds a regtest chain's
// bytes as a wallet gets them, and what the chain library says of them. The chain is made at
// random by the honest builders (crypto/vectors/qr_scan.mjs), so its bytes are not made again
// here: what is checked is that everything the file says of those bytes is what crypto/qr says
// of them now. A rule change that moves any of it must write the file again in the same commit
// (node crypto/vectors/qr_scan.mjs), and then wallet/test/qr_scan_vector_test.dart says whether
// the wallet still agrees.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { wireDecode } from './qr/wire.js';
import { headerId } from './qr/block.js';
import { CLAIM_SLOTS } from './qr/dins.js';
import { qrScanExpect, qrScanBytes, VECTOR_FILE } from './vectors/qr_scan.mjs';

const onDisk = JSON.parse(fs.readFileSync(VECTOR_FILE, 'utf8'));

test('everything the scan vector says of its bytes is what crypto/qr says of them now', () => {
  const now = qrScanExpect(qrScanBytes(onDisk));
  const said = ({ height, sizeBefore, kinds, notes, rootAfter, claimSizeBefore, credits, claimNullifiers, claimRootAfter }) => ({ height, sizeBefore, kinds, notes, rootAfter, claimSizeBefore, credits, claimNullifiers, claimRootAfter });
  assert.deepEqual(onDisk.blocks.map(said), now.blocks);
  assert.deepEqual(onDisk.refusals.map(({ name, reason, sizeBefore, rootBefore }) => ({ name, reason, sizeBefore, rootBefore })), now.refusals);
  assert.deepEqual(onDisk.junk.map(({ name, reason }) => ({ name, reason })), now.junk);
  assert.deepEqual(onDisk.noteCounts.cases.map(({ name, counts }) => ({ name, counts })), now.noteCounts);
});

test('the vector is one chain from block 1, and holds every kind a scan-only body carries', () => {
  const headers = onDisk.blocks.map((b) => Buffer.from(b.header, 'hex'));
  onDisk.blocks.forEach((b, i) => assert.equal(b.height, i + 1));
  for (let i = 1; i < headers.length; i++) assert.ok(headers[i].subarray(4, 52).equals(headerId(headers[i - 1])), `block ${i + 1} names block ${i}`);
  const kinds = new Set(onDisk.blocks.flatMap((b) => b.kinds));
  assert.deepEqual([...kinds].sort(), Object.values(onDisk.kinds).sort());
  assert.ok(onDisk.blocks.some((b) => b.kinds.length === 0), 'an empty block');
  assert.ok(onDisk.blocks.some((b) => b.kinds.filter((k) => k === onDisk.kinds.spend).length >= 2), 'a block of two plain spends');
  for (const b of onDisk.blocks) {
    const served = wireDecode(Buffer.from(b.served, 'hex'));
    assert.equal(served.ok, true);
    assert.equal(served.body.proofRoot.length, 48, 'a scan-only body keeps its proof root');
    assert.ok(served.body.items.every((item) => item.proof === undefined && item.cts.length > 0), 'no proof is sent, the ciphertexts are');
    assert.equal(Buffer.from(served.coinbase.commitment).length, 48, 'every block has its coinbase');
  }
  // Credits (a wallet finds its mined credit from them) and the nullifiers of the claims.
  assert.ok(onDisk.blocks.some((b) => b.credits.length > 0), 'a block with credits');
  const claims = onDisk.blocks.reduce((n, b) => n + b.kinds.filter((k) => k === onDisk.kinds.claim).length, 0);
  assert.equal(onDisk.blocks.reduce((n, b) => n + b.claimNullifiers.length, 0), CLAIM_SLOTS * claims, 'one nullifier a slot of each claim');
  const reasons = onDisk.refusals.map((r) => r.reason.split(':')[0]);
  for (const want of ['scan_shape', 'scan_header', 'scan_body', 'scan_note_root', 'scan_claim_root']) assert.ok(reasons.includes(want), want);
  assert.ok(onDisk.junk.length > 10 && onDisk.junk.every((j) => j.reason === 'qr_wire'));
  assert.deepEqual(onDisk.noteCounts.cases.map((c) => c.counts), [true, false, false, false, false, false]);
});
