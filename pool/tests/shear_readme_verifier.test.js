// pool/README.md's run lines under the one verifier rule (sentinel/src/verifier_place.js): a program
// SHEAR_QR_VERIFIER names is that program or none (the pool exits 1 and prints verifier_missing),
// never another in its place. A documented line, run from the repository root as the README says,
// names no verifier (the pool then takes the one in sentinel/bin, then the source tree's build) or
// names one of the places the rule looks in. A bare program name is resolved at the root, where no
// verifier is, so that line exits verifier_missing whatever the tree has built.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { findVerifier, verifierPlaces } from '../../sentinel/src/verifier_place.js';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..', '..');
const README = readFileSync(join(ROOT, 'pool', 'README.md'), 'utf8');

// The lines inside code fences that start the pool.
function runLines(text) {
  const out = [];
  let fenced = false;
  for (const line of text.split('\n')) {
    if (line.startsWith('```')) {
      fenced = !fenced;
      continue;
    }
    if (fenced && /\bnode pool\/src\/main\.js\b/.test(line)) out.push(line);
  }
  return out;
}

const settingsOf = (line) => Object.fromEntries([...line.matchAll(/\b(SHEAR_[A-Z_]+)=(\S+)/g)].map((m) => [m[1], m[2]]));

test('every pool run line in pool/README.md finds its verifier under the shared rule, run from the repository root', () => {
  const lines = runLines(README);
  assert.ok(lines.length >= 4, `the README's run lines: ${lines.length}`);
  // Every place the rule looks in is built, and nothing else is there.
  const places = verifierPlaces(join(ROOT, 'sentinel', 'src'));
  const built = (p) => places.includes(p);
  process.chdir(ROOT);
  for (const line of lines) {
    const named = settingsOf(line).SHEAR_QR_VERIFIER ?? null;
    assert.notEqual(findVerifier({ named, exists: built }), null,
      `${line}\nnames the verifier ${named}: from the repository root that is no place the rule looks in, so the pool exits verifier_missing even where the tree holds the program`);
  }
});

test('the README says the rule: a named verifier or none, verifier_missing, and where it looks with none named', () => {
  assert.match(README, /`SHEAR_QR_VERIFIER`/);
  assert.match(README, /verifier_missing/);
  assert.match(README, /`sentinel\/bin`/);
  assert.match(README, /`crypto\/native\/qr\/binius-spend\/target\/release`/);
});
