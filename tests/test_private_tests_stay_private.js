// A private test (a file whose name ends in .private.test.js or _private_test.dart) runs in every
// private run and is never published. What is published goes out three ways, and each has its
// check: the source by its tag (scripts/release/no-private-files.sh:
// tests/test_release_verify.js), the pool's own tree (pool/tree/make_tree.py:
// pool/tests/test_pool_tree.js), and the packs. This file holds the packs and the places that are
// taken whole: no private test lies in a folder a pack or the pool's tree takes whole, none is
// named in a list of files to take, and no code that is no test names one, in a comment either
// (the Sentinel's pack takes what its code imports).
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync, statSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..');
const PRIVATE = /(\.private\.test\.js|_private_test\.dart)$/i;
// (`ephemeral`, `.symlinks` and `Pods` are what a wallet build leaves: links into the package
// cache among them. A link whose target is gone holds no file.)
const SKIP = new Set(['.git', 'node_modules', 'target', 'build', '.dart_tool', '.home', 'binius64-s128', 'ephemeral', '.symlinks', 'Pods']);
function files(dir, out = []) {
  for (const name of readdirSync(join(ROOT, dir))) {
    if (SKIP.has(name)) continue;
    const rel = dir === '' ? name : `${dir}/${name}`;
    const st = statSync(join(ROOT, rel), { throwIfNoEntry: false });
    if (st === undefined) continue;
    if (st.isDirectory()) files(rel, out);
    else out.push(rel);
  }
  return out;
}
const all = files('');
// Folders taken whole by a pack or by the pool's tree, or shipped as they are.
const WHOLE = ['pool/', 'sentinel/pack/', 'sentinel/src/', 'sentinel/bin/', 'sheark-miner/pack/', 'sheark-miner/src/', 'wallet/lib/', 'wallet/assets/', 'wallet/android/', 'wallet/ios/', 'wallet/linux/', 'wallet/macos/', 'wallet/windows/', 'wallet/web/', 'site/', 'docs/', 'explorer/', 'mempool/', 'vortices/'];

// The private tests among `paths` that lie in a folder taken whole.
const inWhole = (paths) => paths.filter((f) => PRIVATE.test(f) && WHOLE.some((d) => f.startsWith(d)));

test('the rule knows its endings and the folders that are taken whole', () => {
  for (const yes of ['crypto/a.private.test.js', 'wallet/test/a_private_test.dart', 'crypto/A.Private.Test.JS']) assert.ok(PRIVATE.test(yes), yes);
  for (const no of ['crypto/a.test.js', 'crypto/private.test.js', 'wallet/test/a_test.dart', 'docs/private.md']) assert.equal(PRIVATE.test(no), false, no);
  assert.deepEqual(inWhole(['pool/tests/a.private.test.js', 'wallet/lib/a_private_test.dart', 'sentinel/src/a.private.test.js', 'crypto/a.private.test.js', 'wallet/test/a_private_test.dart', 'pool/tests/a.test.js']),
    ['pool/tests/a.private.test.js', 'wallet/lib/a_private_test.dart', 'sentinel/src/a.private.test.js']);
});

test('no private test lies in a folder that a pack or the pool\'s tree takes whole', () => {
  assert.ok(all.length > 1000, 'the tree is read');
  assert.deepEqual(inWhole(all), []);
});

test('no list of files to take names a private test, and no code that is no test names one, in a comment either', () => {
  const lists = all.filter((f) => /(^|\/)(TREE\.json|live-files\.txt|pubspec\.yaml|package\.json|MANIFEST[^/]*|[^/]*\.lst)$/.test(f));
  assert.ok(lists.includes('pool/tree/TREE.json') && lists.includes('wallet/pubspec.yaml'));
  const named = (f) => /\.private\.test\.js|_private_test\.dart/i.test(readFileSync(join(ROOT, f), 'utf8'));
  assert.deepEqual(lists.filter(named), []);
  const code = all.filter((f) => /\.(js|mjs|cjs|dart|py|sh)$/.test(f) && !PRIVATE.test(f) && !/(^|\/)tests?\//.test(f) && !/\.test\.(js|mjs)$/.test(f) && f !== 'scripts/release/no-private-files.sh' && f !== 'pool/tree/make_tree.py');
  assert.ok(code.length > 100);
  assert.deepEqual(code.filter(named), []);
});

// A private test must run in every private run, and `npm test` and the gates take a file only
// by its name. So each private test's name fits one of the patterns of the test line in
// package.json, read from that file itself. (Of JavaScript tests: no line of package.json runs
// a wallet's *_private_test.dart, and this case says nothing of one.) The tree that is
// published holds no private test, so the rule is first shown on made-up names.
test('every private test has a name that the test line of package.json runs', () => {
  const line = JSON.parse(readFileSync(join(ROOT, 'package.json'), 'utf8')).scripts.test;
  const patterns = line.split(/\s+/).filter((w) => /^[^-].*\.js$/.test(w));
  assert.ok(patterns.length >= 5 && patterns.includes('tests/test_*.js') && patterns.includes('crypto/*.test.js'), 'the patterns are read');
  const plain = (s) => s.replace(/[.+?^${}()|[\]\\]/g, '\\$&');
  const runs = (f) => patterns.some((p) => new RegExp(`^${p.split('*').map(plain).join('[^/]*')}$`).test(f));
  assert.ok(runs('tests/test_a.private.test.js') && runs('crypto/a.private.test.js'));
  for (const no of ['tests/a.private.test.js', 'tests/sub/test_a.private.test.js', 'crypto/qr/a.private.test.js']) assert.equal(runs(no), false, no);
  assert.deepEqual(all.filter((f) => /\.private\.test\.js$/i.test(f) && !runs(f)), []);
});
