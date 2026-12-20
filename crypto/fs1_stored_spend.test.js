import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import test from 'node:test';
import { fs1NativeLoaded, fs1Verify } from './native_admit.js';

// R07 (PA P3-1, CA P2-2). The R07 patch (PA9-01) adds constraints to the FCMP
// statement: every coordinate of a vector commitment that no constraint names
// must be zero. Its own tests run inside the vendored crate, built for tests.
// A build without the patch still proves and verifies its own proofs, so
// nothing outside that crate failed if the patch was lost, for example at a
// repin, or if a shipped build left the pass out.
//
// This verifies a stored spend with the built node addon, which is a normal
// (non-test) build of the vendored crates. The spend was proven with the
// patch. A verifier whose statement lacks the zero constraints builds another
// statement and refuses it, so this fails on any addon that lost the patch.
//
// The vector is shear-fs1/vectors/spend_r07.txt. The Rust test
// `a_fresh_spend_in_the_rows_of_the_stored_vector` (shear-fs1 src/spend.rs)
// writes a fresh one in the same rows, and
// `the_stored_r07_spend_verifies` checks the stored one in Rust.
//
// It is not skipped when the addon is missing: an unbuilt addon is a failure.

const here = path.dirname(fileURLToPath(import.meta.url));
const vectorPath = path.join(
  here,
  'native',
  'vendor',
  'monero-oxide-77788c3',
  'shear-fs1',
  'vectors',
  'spend_r07.txt',
);

function storedSpend() {
  const rows = new Map();
  for (const line of readFileSync(vectorPath, 'utf8').split('\n')) {
    if (!line || line.startsWith('#')) continue;
    const [key, value] = line.trim().split('\t');
    rows.set(key, value);
  }
  for (const key of ['fs1', 'records', 'root', 'digest', 'anchor']) {
    assert.ok(rows.has(key), `the vector has a ${key} row`);
  }
  return {
    fs1: Buffer.from(rows.get('fs1'), 'hex'),
    records: Buffer.from(rows.get('records'), 'hex'),
    root: Buffer.from(rows.get('root'), 'hex'),
    digest: Buffer.from(rows.get('digest'), 'hex'),
    anchor: Number(rows.get('anchor')),
  };
}

// `0xf1 || layers || n || root(32)`, then the FCMP proof.
const SPEND_HEAD = 35;

// The stored vector is a pin (Supply S-6, signed with the R07 pin change). A
// proof made again on a tree without the patch would verify on that tree and
// keep every other check here green; its bytes would not be these.
const SPEND_R07_SHA256 = '7e4ba53c2c9fa0b985ed593455e850c2036a8d1b40f4e46b5b4bdfb270509cab';

test('the stored spend vector is the pinned file', () => {
  const got = createHash('sha256').update(readFileSync(vectorPath)).digest('hex');
  assert.equal(got, SPEND_R07_SHA256, 'spend_r07.txt changed: that is a pin change, not a regeneration');
});

test('the built addon accepts the stored spend proven with the R07 patch', () => {
  assert.ok(fs1NativeLoaded(), 'the FS-1 addon is built');
  const spend = storedSpend();
  assert.equal(spend.root.length, 32);
  assert.equal(spend.digest.length, 32);
  assert.equal(spend.records.length % 321, 0);
  assert.ok(spend.fs1.length > SPEND_HEAD + 64);
  assert.equal(fs1Verify(spend), true);
});

test('the stored spend is refused when its proof, statement or message differs', () => {
  assert.ok(fs1NativeLoaded(), 'the FS-1 addon is built');
  const spend = storedSpend();
  // So that the acceptance above is not empty: one bit of the membership proof
  for (const at of [SPEND_HEAD, SPEND_HEAD + 40, spend.fs1.length - 1]) {
    const fs1 = Buffer.from(spend.fs1);
    fs1[at] ^= 1;
    assert.equal(fs1Verify({ ...spend, fs1 }), false, `fs1 byte ${at}`);
  }
  const digest = Buffer.from(spend.digest);
  digest[0] ^= 1;
  assert.equal(fs1Verify({ ...spend, digest }), false, 'another body digest');
  assert.equal(fs1Verify({ ...spend, anchor: spend.anchor + 8 }), false, 'another anchor');
});
