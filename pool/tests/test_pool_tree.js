// The pool's own tree is made from one commit by pool/tree/make_tree.py: the pool's folder whole,
// the files of the node's release named in pool/tree/TREE.json, and the pool's own files for
// outside its folder (pool/tree/root/) put at the root. That tree is what is tested as the pool,
// rehearsed and deployed, so the script is held to: the same commit gives the same tree, byte for
// byte, from the commit and never from the working folder; and it stops, leaving no tree, when a
// file of the live pool is neither taken nor named as dropped with its reason, when a named file
// is not as said, or when a script of the tree imports a file the tree does not hold.
// Each case runs the script on a small repository made here.
import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

// Every child a test starts is bounded (tests/test_no_blocking_wait.js): a call that names no
// time of its own ends after ten minutes.
const runSync = (cmd, args = [], opts = {}) => spawnSync(cmd, args, { timeout: 600_000, ...opts });

const HERE = dirname(fileURLToPath(import.meta.url));
const SCRIPT = join(HERE, '..', 'tree', 'make_tree.py');
const python = process.platform === 'win32' ? 'python' : 'python3';

const dirs = [];
test.afterEach(() => {
  for (const d of dirs.splice(0)) rmSync(d, { recursive: true, force: true });
});

const git = (cwd, ...args) => {
  const r = runSync('git', ['-c', 'user.name=t', '-c', 'user.email=t@invalid', '-c', 'core.autocrlf=false', '-c', 'commit.gpgsign=false', ...args], { cwd, encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  return r.stdout.trim();
};
// A repository with these files (path -> text), committed: { repo, commit }.
function repoOf(files) {
  const repo = mkdtempSync(join(tmpdir(), 'pool-tree-'));
  dirs.push(repo);
  git(repo, 'init', '-q');
  for (const [path, text] of Object.entries(files)) {
    mkdirSync(dirname(join(repo, path)), { recursive: true });
    writeFileSync(join(repo, path), text);
  }
  git(repo, 'add', '-A');
  git(repo, 'commit', '-q', '-m', 'a');
  return { repo, commit: git(repo, 'rev-parse', 'HEAD') };
}
const make = (repo, commit, name = 'out') => {
  const out = join(repo, '..', `${repo.split(/[\\/]/).pop()}-${name}`);
  dirs.push(out, `${out}.sums`);
  const r = runSync(python, [SCRIPT, commit, out], { cwd: repo, encoding: 'utf8' });
  return { out, code: r.status, said: r.stdout + r.stderr };
};
const plan = (paths, dropped = {}) => `${JSON.stringify({ paths, dropped })}\n`;
const GOOD = {
  'pool/src/main.js': "import '../../crypto/a.js';\nimport { b } from './b.js';\n",
  'pool/src/b.js': 'export const b = 1;\n',
  'pool/tree/TREE.json': plan(['crypto/a.js']),
  'pool/tree/live-files.txt': 'pool/src/main.js\ncrypto/a.js\npackage.json\n',
  'pool/tree/root/package.json': '{"name":"shear-pool"}\n',
  'crypto/a.js': 'export const a = 1;\n',
  'crypto/not_the_pools.js': 'export const n = 1;\n',
  'package.json': '{"name":"the-release"}\n',
};

test('the tree is the pool folder whole, the named files, and the pool\'s own root files in place of the release\'s', () => {
  const { repo, commit } = repoOf(GOOD);
  const made = make(repo, commit);
  assert.equal(made.code, 0, made.said);
  const has = (p) => existsSync(join(made.out, p));
  assert.deepEqual(['pool/src/main.js', 'pool/src/b.js', 'pool/tree/TREE.json', 'crypto/a.js', 'package.json'].map(has), [true, true, true, true, true]);
  assert.deepEqual(['crypto/not_the_pools.js', 'pool/tree/root/package.json', '.git'].map(has), [false, false, false]);
  assert.equal(readFileSync(join(made.out, 'package.json'), 'utf8'), '{"name":"shear-pool"}\n');
  const sums = readFileSync(`${made.out}.sums`, 'utf8').split('\n');
  assert.equal(sums[0], `commit ${commit}`);
  assert.deepEqual(sums.slice(1, -1).map((l) => l.split('  ')[2]), ['crypto/a.js', 'package.json', 'pool/src/b.js', 'pool/src/main.js', 'pool/tree/TREE.json', 'pool/tree/live-files.txt']);
});

test('the same commit gives the same tree twice, from the commit and not from the working folder', () => {
  const { repo, commit } = repoOf(GOOD);
  const one = make(repo, commit, 'one');
  // The working folder changes; the commit does not.
  writeFileSync(join(repo, 'pool/src/b.js'), 'export const b = 2;\n');
  writeFileSync(join(repo, 'pool/src/new.js'), 'export const c = 3;\n');
  const two = make(repo, commit, 'two');
  assert.deepEqual([one.code, two.code], [0, 0], one.said + two.said);
  assert.equal(readFileSync(`${one.out}.sums`, 'utf8'), readFileSync(`${two.out}.sums`, 'utf8'));
  assert.equal(readFileSync(join(two.out, 'pool/src/b.js'), 'utf8'), 'export const b = 1;\n');
  assert.equal(existsSync(join(two.out, 'pool/src/new.js')), false);
  // An out folder that is there is never written into.
  const again = make(repo, commit, 'two');
  assert.notEqual(again.code, 0);
  assert.match(again.said, /the out folder is there already/);
});

const stops = [
  ['a file of the live pool is neither taken nor named as dropped', { 'pool/tree/live-files.txt': 'pool/src/main.js\ncrypto/a.js\ncrypto/old.h\n' }, /neither taken nor named as dropped: crypto\/old\.h/],
  ['a file is dropped with no reason', { 'pool/tree/live-files.txt': 'crypto/old.h\n', 'pool/tree/TREE.json': plan(['crypto/a.js'], { 'crypto/old.h': '' }) }, /dropped with no reason: crypto\/old\.h/],
  ['a file is both taken and dropped', { 'pool/tree/TREE.json': plan(['crypto/a.js'], { 'crypto/a.js': 'a reason of some length' }) }, /both taken and dropped: crypto\/a\.js/],
  ['a file named as dropped is no file of the live pool', { 'pool/tree/TREE.json': plan(['crypto/a.js'], { 'crypto/never.h': 'a reason of some length' }) }, /no file of the live pool: crypto\/never\.h/],
  ['a named file is not in the commit', { 'pool/tree/TREE.json': plan(['crypto/a.js', 'crypto/gone.js']) }, /not in the commit: crypto\/gone\.js/],
  ['a script imports a file the tree does not hold', { 'pool/src/b.js': "export { n as b } from '../../crypto/not_the_pools.js';\n" }, /pool\/src\/b\.js imports \.\.\/\.\.\/crypto\/not_the_pools\.js, which the tree does not hold/],
  ['a script imports, by import(), a file the tree does not hold', { 'pool/src/b.js': "export const b = await import('./none.js');\n" }, /pool\/src\/b\.js imports \.\/none\.js/],
];
for (const [name, change, said] of stops) {
  test(`it stops and leaves no tree when ${name}`, () => {
    const { repo, commit } = repoOf({ ...GOOD, ...change });
    const made = make(repo, commit);
    assert.notEqual(made.code, 0, 'it stopped');
    assert.match(made.said, said);
    assert.deepEqual([existsSync(made.out), existsSync(`${made.out}.sums`)], [false, false]);
  });
}

test('a file dropped with its reason passes, and text inside a test\'s string is no import', () => {
  const { repo, commit } = repoOf({
    ...GOOD,
    'pool/tree/live-files.txt': 'pool/src/main.js\ncrypto/a.js\ncrypto/old.h\n',
    'pool/tree/TREE.json': plan(['crypto/a.js'], { 'crypto/old.h': 'No file of the pool reads it.' }),
    'pool/tests/t.js': "const text = \"import './a.js';\\nimport x from './gone.js';\\n\";\nexport default text;\n",
  });
  const made = make(repo, commit);
  assert.equal(made.code, 0, made.said);
  if (process.platform !== 'win32') assert.equal(statSync(join(made.out, 'pool/src/main.js')).mode & 0o777, 0o644);
});

test('a private test is never in the tree: one in the pool folder or named in paths stops the script, leaving no tree', () => {
  for (const [what, files] of [
    ['in the pool folder', { ...GOOD, 'pool/tests/x.private.test.js': '// private\n' }],
    ['a wallet one in the pool folder', { ...GOOD, 'pool/tests/x_private_test.dart': '// private\n' }],
    ['one named in capital letters', { ...GOOD, 'pool/tests/X.Private.Test.js': '// private\n' }],
    ['named in paths', { ...GOOD, 'crypto/y.private.test.js': '// private\n', 'pool/tree/TREE.json': plan(['crypto/a.js', 'crypto/y.private.test.js']) }],
  ]) {
    const { repo, commit } = repoOf(files);
    const made = make(repo, commit);
    assert.notEqual(made.code, 0, what);
    assert.match(made.said, /a private test is never in the tree: /, what);
    assert.equal(existsSync(made.out), false, what);
  }
  // One outside the pool folder that no path names is not the tree's: the tree is made without it.
  const { repo, commit } = repoOf({ ...GOOD, 'crypto/z.private.test.js': '// private\n' });
  const made = make(repo, commit);
  assert.equal(made.code, 0, made.said);
  assert.equal(existsSync(join(made.out, 'crypto/z.private.test.js')), false);
});
