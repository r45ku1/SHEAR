import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import test from 'node:test';

// R07. ADMIT_PIN.json names the git tree of each vendored crate. Nothing
// checked that field, so it could go stale without a red. This reads the tree
// git itself holds for each crate directory at HEAD and compares.

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.join(here, '..');
const vendorRel = 'crypto/native/vendor/monero-oxide-77788c3';
const pin = JSON.parse(readFileSync(path.join(root, vendorRel, 'ADMIT_PIN.json'), 'utf8'));

function treeOf(rel) {
  return execFileSync('git', ['rev-parse', `HEAD:${rel}`], { cwd: root, encoding: 'utf8', timeout: 30_000 }).trim();
}

test('the pinned git tree of every vendored crate is the tree in this checkout', () => {
  const crates = Object.keys(pin.trees || {});
  assert.deepEqual(crates.sort(), ['divisors', 'fcmps', 'generalized-bulletproofs', 'helioselene']);
  for (const crate of crates) {
    assert.match(String(pin.trees[crate]), /^[0-9a-f]{40}$/, crate);
    assert.equal(treeOf(`${vendorRel}/${crate}`), pin.trees[crate], crate);
  }
});
