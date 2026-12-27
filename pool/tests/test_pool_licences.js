// The pool's licence record (docs/licensing-audit.md) says what the pool process loads and
// under which licence, and every licence text it names is in LICENSES/. The pool has no npm
// dependency. The testnet repo's shear_licence.test.js held a sentence of the C-975 record,
// that the HQC crate "is not linked into this pool process"; since the peer link and note
// sealing use HQC-1 (crypto/qr/link.js, note_seal.js), the pool loads shearhqc.node, so that
// sentence and its test are gone.
import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { poolTreeRoot } from './support/pool_tree_root.js';

// (The pool's own tree: this folder's root in that tree, the tree put together in the whole repository.)
const repo = poolTreeRoot();
const read = (rel) => readFileSync(join(repo, rel), 'utf8');

test('the pool licence record names the three natives the pool loads, each with its licence', () => {
  const text = read('docs/licensing-audit.md');
  const section = text.slice(text.indexOf('## What the pool process loads'));
  assert.ok(text.includes('## What the pool process loads'));
  for (const name of ['shearhash.node', 'shearhqc.node', 'shear-qr-binius-spend']) assert.match(section, new RegExp(name.replace('.', '\\.')));
  assert.match(section, /HQC-1[^\n]*MIT OR Apache-2\.0[^\n]*loaded by the pool process/);
  assert.match(section, /RandomX[^\n]*BSD-3-Clause/);
  assert.doesNotMatch(text, /not linked into this pool process/);
});

test('the four Binius64 patches the record names are the ones the build applies', () => {
  const text = read('docs/licensing-audit.md');
  const fetch = read('crypto/native/qr/binius-spend/fetch-binius64.sh');
  for (const p of ['binius64-128bit.patch', 'binius64-digest48.patch', 'binius64-baseline.patch', 'binius64-queries.patch']) {
    assert.match(text, new RegExp(p.replace(/\./g, '\\.')), p);
    assert.match(fetch, new RegExp(`^apply ${p.replace(/\./g, '\\.')}$`, 'm'), p);
    assert.ok(existsSync(join(repo, 'crypto/native/qr/binius-spend', p)), p);
  }
});

test('every licence text the record names is in LICENSES/', () => {
  const text = read('docs/licensing-audit.md');
  const named = [...text.matchAll(/`(LICENSES\/[^`]+)`/g)].map((m) => m[1]);
  assert.ok(named.length >= 6);
  for (const rel of named) assert.ok(existsSync(join(repo, rel)), rel);
});

test('the licence inventory names no person but the holders a licence names', () => {
  // notices.py renders each component's status into a public licensing table, so no text of the
  // inventory says who in the project decides: a decision waits for "the owner". Only the
  // copyright holders, which a licence asks to be named, may name a person.
  const text = read('scripts/licenses/components.json');
  const strings = [];
  const walk = (v, key) => {
    if (Array.isArray(v)) for (const x of v) walk(x, key);
    else if (v && typeof v === 'object') for (const [k, x] of Object.entries(v)) walk(x, k);
    else if (typeof v === 'string' && key !== 'holders') strings.push([key, v]);
  };
  walk(JSON.parse(text), '');
  assert.ok(strings.length > 100);
  for (const [key, s] of strings) {
    // Whose GO, sign-off or decision: never a name.
    assert.doesNotMatch(s, /\b[A-Z][\w-]*'s (GO|sign-off|sign off|say|approval|decision|call)\b/, `${key}: names who decides`);
    for (const m of s.matchAll(/\bGO\b/g)) assert.match(s.slice(0, m.index), /the owner's $/, `${key}: a GO is the owner's`);
    assert.doesNotMatch(s, /[\w.+-]+@[\w-]+\.[a-z]/i, `${key}: an email address`);
  }
  // The operator's own words, where the caller names them (the release builds' deny file).
  const deny = process.env.SHEAR_PACK_DENY;
  if (deny && existsSync(deny)) {
    const lower = text.toLowerCase();
    const words = readFileSync(deny, 'utf8').split('\n').map((w) => w.trim()).filter((w) => w && !w.startsWith('#'));
    assert.equal(words.filter((w) => lower.includes(w.toLowerCase())).length, 0, 'a word of the deny file is in components.json');
  }
});

test('the pool has no npm dependency', () => {
  const pkg = JSON.parse(read('package.json'));
  assert.equal(pkg.name, 'shear-pool');
  for (const k of ['dependencies', 'devDependencies', 'optionalDependencies', 'peerDependencies']) assert.equal(pkg[k], undefined, k);
  const lock = JSON.parse(read('package-lock.json'));
  assert.equal(lock.name, 'shear-pool');
  assert.deepEqual(Object.keys(lock.packages ?? {}).filter((k) => k !== ''), []);
});
