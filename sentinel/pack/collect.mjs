#!/usr/bin/env node
// Shear Sentinel pack: the exact list of files the programs load, and nothing else. The pack
// carries two programs on one runtime: the node (sentinel/bin/shear-sentinel.js) and the miner
// ShearK-Miner (sheark-miner/quill/main.js), which mines on the node's miner port.
//
// It walks the static imports from both entries, file by file, and adds what
// the code loads at run time by name: the two native modules (crypto/shear_hash.js and
// crypto/qr/hqc.js load them beside themselves), the files the program reads beside itself
// (sentinel/package.json, config/public_hosts.json) and the proof verifier program, which
// sentinel/src/sentinel.js looks for in sentinel/bin first (verifierPlaces).
//
// It refuses (exit 1, naming each) a walk that reaches the developer kit (crypto/qr/dev_kit.js,
// anything under crypto/qr_dev/, or a file that imports dev_kit), an npm module or any other
// specifier that is not relative or node:, a file that is not there, a dynamic import whose
// name is computed, and a file outside the tree.
//
//   node sentinel/pack/collect.mjs [<repo root>] [--exe]
//
// prints one line per file: "<kind>\t<path>", kind js, addon, data or bin, paths relative to
// the root with forward slashes. --exe names the verifier with .exe (the Windows pack).
import { existsSync, readFileSync, statSync } from 'node:fs';
import { dirname, isAbsolute, join, relative, resolve, sep } from 'node:path';
import { fileURLToPath } from 'node:url';

export const ENTRY = 'sentinel/bin/shear-sentinel.js';
export const MINER_ENTRY = 'sheark-miner/quill/main.js';
export const ENTRIES = Object.freeze([ENTRY, MINER_ENTRY]);
// Read beside the program: --version reads the package file, a start reads the seeds.
export const DATA = Object.freeze(['config/public_hosts.json']);
export const VERIFIER = 'sentinel/bin/shear-qr-binius-spend';
const DEV_KIT = 'crypto/qr/dev_kit.js';
const DEV_DIR = 'crypto/qr_dev/';

export class CollectRefused extends Error {
  constructor(problems) {
    super(`collect refused:\n  ${problems.join('\n  ')}`);
    this.problems = problems;
  }
}

const posix = (p) => p.split(sep).join('/');
const isComment = (line) => /^\s*(\/\/|\/\*|\*)/.test(line);

// The specifiers one file names: { imports: [spec], addons: [spec], data: [spec], computed }.
// Static imports and re-exports start a line, as they do in this tree; a statement that runs
// over several lines is read to its `from '...'`.
export function specifiersOf(text) {
  const lines = text.split(/\r?\n/);
  const imports = [];
  const addons = [];
  const data = [];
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
      (m[2].endsWith('.node') ? addons : data).push(m[2]);
    }
    for (const m of line.matchAll(/new URL\(\s*(['"])([^'"]+)\1\s*,\s*import\.meta\.url\s*\)/g)) {
      (m[2].endsWith('.node') ? addons : data).push(m[2]);
    }
  }
  return { imports, addons, data, computed };
}

// root: the repository (or a pack) to walk. entries: the programs to walk from; with the miner
// alone (the miner pack's own list) the node's seeds and verifier are not named. Returns { js, addons, data, bin }, each a sorted
// list of root-relative paths; throws CollectRefused listing every problem.
export function collect(root, { exe = false, entries = ENTRIES } = {}) {
  const top = resolve(root);
  const problems = [];
  const js = new Set();
  const addons = new Set();
  const node = entries.includes(ENTRY);
  const data = new Set(node ? DATA : []);
  const inTree = (abs) => {
    const rel = relative(top, abs);
    return rel !== '' && !rel.startsWith('..') && !isAbsolute(rel) ? posix(rel) : null;
  };
  const devKit = (rel) => rel === DEV_KIT || rel.startsWith(DEV_DIR);
  const todo = [...entries];
  while (todo.length > 0) {
    const rel = todo.pop();
    if (js.has(rel)) continue;
    js.add(rel);
    if (devKit(rel)) {
      problems.push(`${rel}: the developer kit is never in the program`);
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
    for (const spec of found.imports) {
      if (spec.startsWith('node:')) continue;
      if (/dev_kit/.test(spec)) {
        problems.push(`${rel}: imports the developer kit (${spec})`);
        continue;
      }
      if (!spec.startsWith('./') && !spec.startsWith('../')) {
        problems.push(`${rel}: imports "${spec}", which is not a relative file or a node: builtin (an npm module is never in the program)`);
        continue;
      }
      const to = inTree(resolve(here, spec));
      if (to === null) {
        problems.push(`${rel}: imports ${spec}, outside the tree`);
        continue;
      }
      if (!/\.m?js$/.test(to)) {
        problems.push(`${rel}: imports ${spec}, which is not a .js file`);
        continue;
      }
      if (devKit(to)) {
        problems.push(`${rel}: imports the developer kit (${to})`);
        continue;
      }
      todo.push(to);
    }
    for (const [kind, list] of [['addon', found.addons], ['data', found.data]]) {
      for (const spec of list) {
        const to = inTree(resolve(here, spec));
        if (to === null) {
          problems.push(`${rel}: loads ${spec}, outside the tree`);
          continue;
        }
        (kind === 'addon' ? addons : data).add(to);
      }
    }
  }
  if (problems.length > 0) throw new CollectRefused(problems.sort());
  const sorted = (s) => [...s].sort();
  return { js: sorted(js), addons: sorted(addons), data: sorted(data), bin: node ? [`${VERIFIER}${exe ? '.exe' : ''}`] : [] };
}

export function listing(found) {
  const out = [];
  for (const kind of ['js', 'addon', 'data', 'bin']) {
    for (const p of found[kind === 'addon' ? 'addons' : kind]) out.push(`${kind}\t${p}`);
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
