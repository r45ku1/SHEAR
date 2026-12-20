import assert from 'node:assert/strict';
import { readFileSync, readdirSync, statSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import test from 'node:test';
import * as asert from './asert.js';
import { fs1GeneratorsDigest, fs1NativeLoaded } from './native_admit.js';

// R07 (D7). The FS-1 generator set is part of the law: a node built with
// other generators must not handshake. The digest in the consensus
// fingerprint is the one the Rust crate recomputes and pins in its vector.

const here = path.dirname(fileURLToPath(import.meta.url));
const vector = readFileSync(
  path.join(here, 'native', 'vendor', 'monero-oxide-77788c3', 'shear-fs1', 'vectors', 'generators.txt'),
  'utf8',
);

function vectorDigest() {
  for (const line of vector.split('\n')) {
    const [key, value] = line.trim().split(/\s+/);
    if (key === 'digest') return value;
  }
  return null;
}

test('the consensus fingerprint names the pinned FS-1 generator digest', () => {
  const digest = vectorDigest();
  assert.match(String(digest), /^[0-9a-f]{128}$/);
  assert.equal(asert.ADMIT_GEN_DIGEST, digest);
  for (const magic of [asert.MAGIC_TESTNET, 'shear-v1']) {
    const tokens = asert.consensusFingerprint(magic).split(':');
    assert.equal(tokens.filter((t) => t.startsWith('ADMIT_GEN=')).length, 1, magic);
    assert.ok(tokens.includes(`ADMIT_GEN=${digest}`), magic);
  }
});

// Supply S-3. The vector is the source of a value in the consensus fingerprint,
// so it must not say that the set is not a consensus set.
test('the generator vector does not deny being the consensus set', () => {
  assert.doesNotMatch(vector, /Not a ratified consensus set/);
  assert.match(vector, /^# Status: .*ADMIT_GEN/m);
});

// Supply S-3, the rest. The same claim was made in other tracked sources: the
// shear-fs1 crate (comments, its Cargo description, the fs1_generators tool
// and its script), docs/ and specs/. Some said the set was pending
// ratification and not a consensus set, others that it was ratified. What
// this tree can show is that the set's digest is the ADMIT_GEN token of the
// consensus fingerprint, so no source under those folders speaks of
// ratification either way. The walk finds a new place as well as the old ones.
function textFiles(dir) {
  const out = [];
  for (const name of readdirSync(dir)) {
    if (name === 'target' || name === 'node_modules' || name.startsWith('.')) continue;
    const abs = path.join(dir, name);
    if (statSync(abs).isDirectory()) out.push(...textFiles(abs));
    else if (/\.(md|txt|rs|toml|sh)$/.test(name)) out.push(abs);
  }
  return out;
}

test('no source of the FS-1 generator set speaks of ratification', () => {
  const repo = path.join(here, '..');
  const roots = [
    path.join(here, 'native', 'vendor', 'monero-oxide-77788c3', 'shear-fs1'),
    path.join(repo, 'docs'),
    path.join(repo, 'specs'),
  ];
  const hits = [];
  for (const root of roots) {
    for (const file of textFiles(root)) {
      const lines = readFileSync(file, 'utf8').split('\n');
      lines.forEach((line, i) => {
        if (/ratif/i.test(line)) hits.push(`${path.relative(repo, file).split(path.sep).join('/')}:${i + 1}`);
      });
    }
  }
  assert.deepEqual(hits, []);
});

// Supply S-2. The token above is a literal compared with a text file. This asks
// the built addon for the digest of the generators it proves and verifies
// with, which it hashes from those points, and compares that with the token.
// A node built with other generators fails here. It is not skipped when the
// addon is missing: an unbuilt addon is a failure, not a pass.
test('the built addon uses the generators the consensus fingerprint names', () => {
  assert.ok(fs1NativeLoaded(), 'the FS-1 addon is built');
  const digest = fs1GeneratorsDigest();
  assert.ok(Buffer.isBuffer(digest), 'the addon reports its generator digest');
  assert.equal(digest.length, 64);
  assert.equal(digest.toString('hex'), asert.ADMIT_GEN_DIGEST);
  assert.equal(digest.toString('hex'), vectorDigest());
});
