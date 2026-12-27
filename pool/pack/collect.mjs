#!/usr/bin/env node
// Shear pool pack: the exact list of files the pool loads, and nothing else.
//
// It walks the static imports from pool/src/main.js, file by file, and adds what the code loads
// at run time by name: the supply worker (pool/src/shear_supply.js starts it from a URL beside
// itself), the two native modules (crypto/shear_hash.js and crypto/qr/hqc.js load them beside
// themselves), the proof verifier program, which the launcher names (bin/), and the pages the
// web server in front of the pool serves (pool/public/).
//
// The developer book's kit (crypto/qr/dev_kit.js) is in the program: the pool's boot imports it
// for shear-regtest-q1, and it opens no public book. It refuses (exit 1, naming each) a walk
// that reaches the test kit (anything under crypto/qr_dev/), an npm module or any other
// specifier that is not relative or node:, a file that is not there, a dynamic import whose
// name is computed, and a file outside the tree.
//
//   node pool/pack/collect.mjs [<repo root>] [--exe]
//
// prints one line per file: "<kind>\t<path>", kind js, addon, page or bin, paths relative to
// the root with forward slashes. --exe names the verifier with .exe (the Windows pack).
import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs';
import { dirname, isAbsolute, join, relative, resolve, sep } from 'node:path';
import { fileURLToPath } from 'node:url';

export const ENTRY = 'pool/src/main.js';
export const PAGES = 'pool/public';
export const VERIFIER = 'bin/shear-qr-binius-spend';
const TEST_KIT = 'crypto/qr_dev/';

export class CollectRefused extends Error {
  constructor(problems) {
    super(`collect refused:\n  ${problems.join('\n  ')}`);
    this.problems = problems;
  }
}

const posix = (p) => p.split(sep).join('/');
const isComment = (line) => /^\s*(\/\/|\/\*|\*)/.test(line);

// The specifiers one file names: { imports: [spec], addons: [spec], urls: [spec], computed }.
// Static imports and re-exports start a line, as they do in this tree; a statement that runs
// over several lines is read to its `from '...'`.
export function specifiersOf(text) {
  const lines = text.split(/\r?\n/);
  const imports = [];
  const addons = [];
  const urls = [];
  let computed = 0;
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    if (isComment(line)) continue;
    const bare = /^import\s*(['"])([^'"]+)\1/.exec(line);
    if (bare) {
      imports.push(bare[2]);
      continue;
    }
    const opens = /^import[\s{*]/.test(line) || /^export\s*[{*]/.test(line);
    if (!opens) continue;
    let stmt = line;
    let j = i;
    for (;;) {
      const from = /\bfrom\s*(['"])([^'"]+)\1/.exec(stmt);
      if (from) {
        imports.push(from[2]);
        break;
      }
      // `export { a, b };` names no other file.
      if (/^export/.test(line) && /[;}]\s*$/.test(lines[j])) break;
      j += 1;
      if (j >= lines.length || j - i > 60) break;
      stmt += `\n${lines[j]}`;
    }
    i = j;
  }
  for (const line of lines) {
    if (isComment(line)) continue;
    for (const m of line.matchAll(/\bimport\s*\(\s*([^)]*)\)/g)) {
      const lit = /^(['"])([^'"]+)\1\s*$/.exec(m[1].trim());
      if (lit) imports.push(lit[2]);
      else computed += 1;
    }
    for (const m of line.matchAll(/createRequire\(\s*import\.meta\.url\s*\)\(\s*(['"])([^'"]+)\1\s*\)/g)) {
      if (m[2].endsWith('.node')) addons.push(m[2]);
      else urls.push(m[2]);
    }
    for (const m of line.matchAll(/new URL\(\s*(['"])([^'"]+)\1\s*,\s*import\.meta\.url\s*\)/g)) {
      if (m[2].endsWith('.node')) addons.push(m[2]);
      else urls.push(m[2]);
    }
  }
  return { imports, addons, urls, computed };
}

function filesUnder(top, rel) {
  const out = [];
  const walk = (r) => {
    for (const e of readdirSync(join(top, r), { withFileTypes: true })) {
      const next = `${r}/${e.name}`;
      if (e.isDirectory()) walk(next);
      else if (e.isFile()) out.push(next);
    }
  };
  if (existsSync(join(top, rel))) walk(rel);
  return out;
}

// root: the repository to walk. Returns { js, addons, pages, bin }, each a sorted list of
// root-relative paths; throws CollectRefused listing every problem.
export function collect(root, { exe = false } = {}) {
  const top = resolve(root);
  const problems = [];
  const js = new Set();
  const addons = new Set();
  const inTree = (abs) => {
    const rel = relative(top, abs);
    return rel !== '' && !rel.startsWith('..') && !isAbsolute(rel) ? posix(rel) : null;
  };
  const testKit = (rel) => rel.startsWith(TEST_KIT);
  const todo = [ENTRY];
  while (todo.length > 0) {
    const rel = todo.pop();
    if (js.has(rel)) continue;
    js.add(rel);
    if (testKit(rel)) {
      problems.push(`${rel}: the test kit is never in the program`);
      continue;
    }
    const abs = join(top, rel);
    if (!existsSync(abs) || !statSync(abs).isFile()) {
      problems.push(`${rel}: not found`);
      continue;
    }
    const here = dirname(abs);
    const found = specifiersOf(readFileSync(abs, 'utf8'));
    if (found.computed > 0) problems.push(`${rel}: a dynamic import with a computed name (the pack cannot know what it loads)`);
    for (const spec of [...found.imports, ...found.urls]) {
      if (spec.startsWith('node:')) continue;
      if (!spec.startsWith('./') && !spec.startsWith('../')) {
        problems.push(`${rel}: imports "${spec}", which is not a relative file or a node: builtin (an npm module is never in the program)`);
        continue;
      }
      const to = inTree(resolve(here, spec));
      if (to === null) {
        problems.push(`${rel}: loads ${spec}, outside the tree`);
        continue;
      }
      if (!/\.m?js$/.test(to)) {
        problems.push(`${rel}: loads ${spec}, which is not a .js file or a native module`);
        continue;
      }
      if (testKit(to)) {
        problems.push(`${rel}: imports the test kit (${to})`);
        continue;
      }
      todo.push(to);
    }
    for (const spec of found.addons) {
      const to = inTree(resolve(here, spec));
      if (to === null) problems.push(`${rel}: loads ${spec}, outside the tree`);
      else addons.add(to);
    }
  }
  const pages = filesUnder(top, PAGES);
  if (pages.length === 0) problems.push(`${PAGES}: no pages`);
  if (problems.length > 0) throw new CollectRefused(problems.sort());
  const sorted = (s) => [...s].sort();
  return { js: sorted(js), addons: sorted(addons), pages: sorted(pages), bin: [`${VERIFIER}${exe ? '.exe' : ''}`] };
}

export function listing(found) {
  const out = [];
  for (const [kind, key] of [['js', 'js'], ['addon', 'addons'], ['page', 'pages'], ['bin', 'bin']]) {
    for (const p of found[key]) out.push(`${kind}\t${p}`);
  }
  return out;
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const args = process.argv.slice(2);
  const exe = args.includes('--exe');
  const rest = args.filter((a) => a !== '--exe');
  if (rest.length > 1 || rest.some((a) => a.startsWith('--'))) {
    process.stderr.write('usage: collect.mjs [<repo root>] [--exe]\n');
    process.exit(2);
  }
  const root = rest[0] ?? join(dirname(fileURLToPath(import.meta.url)), '..', '..');
  try {
    process.stdout.write(`${listing(collect(root, { exe })).join('\n')}\n`);
  } catch (e) {
    if (!(e instanceof CollectRefused)) throw e;
    process.stderr.write(`${e.message}\n`);
    process.exit(1);
  }
}
