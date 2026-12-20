// Honest-builder check for the quantum-resistant coin rules: a test file may not hand-build a
// transaction. Honest tests use honestQTx; attack tests use attackQTx or attackWitness.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readdirSync, readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';

const here = dirname(fileURLToPath(import.meta.url));
const self = 'qr_honest_builder.test.js';

// A hand-built transaction names these fields as object keys, or encodes a literal object.
const HAND_BUILT = [
  /\bnfs\s*:/, /\bcms\s*:/, /\banchor\s*:/, /\bcts\s*:/, /encodeCore\(\s*\{/, /txDigest\(\s*\{/,
  /\blockCms\s*:/, /\bchangeCm\s*:/, /encodeLockCore\(\s*\{/, /lockTxDigest\(\s*\{/,
  /\btxs\s*:/, /batchDigest\(\s*\[\s*\{/,
  /encodeClaimCore\(\s*\{/, /claimTxDigest\(\s*\{/, /\bcommitment\s*:/,
  /\blockNf\s*:/, /\bnoteNf\s*:/, /\bnewLeaf\s*:/, /\blockAnchor\s*:/, /encodeReserveCore\(\s*\{/, /reserveTxDigest\(\s*\{/,
];

export function handBuiltLines(source) {
  return source.split('\n').filter((line) => HAND_BUILT.some((re) => re.test(line)));
}

test('no quantum-resistant test file hand-builds a transaction', () => {
  const files = readdirSync(here).filter((f) => /^qr_.*\.test\.js$/.test(f) && f !== self);
  assert.ok(files.includes('qr_rules.test.js'));
  for (const f of files) {
    assert.deepEqual(handBuiltLines(readFileSync(join(here, f), 'utf8')), [], `${f} hand-builds a transaction`);
  }
});

test('the check itself refuses a hand-built transaction', () => {
  assert.equal(handBuiltLines('const tx = { anchor: a, nfs: [x, y], cms: [c, d], fee: 1n };').length, 1);
  assert.equal(handBuiltLines('const core = encodeCore({ fee: 1n });').length, 1);
  assert.equal(handBuiltLines('const tx = { kind, lockCms: slots, changeCm: c, locks: 3 };').length, 1);
  assert.equal(handBuiltLines('const tx = { kind, mode, lockNf: a, noteNf: b, newLeaf: z, num: 1n };').length, 1);
  assert.equal(handBuiltLines("const t = honestQTx({ tree, inputs, outputs, fee: 100n });").length, 0);
});
