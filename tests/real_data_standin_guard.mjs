/**
 * Source scan for stand-in proof of work on the CI test roots.
 *
 * Roots match tests/ci_shard.js and `npm test`: crypto/*.test.js,
 * node/tests, pool/tests, miner/tests, sheark-miner/tests, tests/, plus
 * every JS file under those trees (helpers next to the tests) and
 * wallet/test (fixtures included). A relative import of another test
 * helper (a path under tests/, test/, or fixtures/) is scanned too.
 *
 * Production modules a test imports are out of scope. node/src/store.js,
 * node/src/chain.js, node/src/rpc.js, node/src/p2p_ipc.js, pool/src/pool.js,
 * and crypto/share_batch.js name these APIs because they implement them.
 * The call sits in the test, which is scanned. Those modules are on the
 * deny-list or are the implementation, and this guard does not pin them.
 *
 * Names are assembled so this file does not itself contain them.
 * Comments are ignored. A name in a string still counts. Concatenated
 * names and computed keys are not counted (a later row).
 */
import fs from 'node:fs';
import path from 'node:path';

const SKIP = new Set(['node_modules', '.git', 'build', 'coverage', 'target', '.dart_tool']);

const TREE_ROOTS = [
  'node/tests',
  'pool/tests',
  'miner/tests',
  'sheark-miner/tests',
  'tests',
  'wallet/test',
];

function kindTable() {
  return [
    ['trust' + 'BlockHash', new RegExp('\\b' + 'trust' + 'BlockHash' + '\\b', 'g')],
    ['trust' + 'Ingest', new RegExp('\\b' + 'trust' + 'Ingest' + '\\b', 'g')],
    ['easy' + 'Pow', new RegExp('\\b' + 'easy' + 'Pow' + '(?:Hash)?' + '\\b', 'g')],
    ['remember' + 'LiveSharePow', new RegExp('\\b' + 'remember' + 'LiveSharePow' + '\\b', 'g')],
    ['trusted' + 'True', new RegExp('\\b' + 'trusted' + '\\s*:\\s*' + 'true' + '\\b', 'g')],
    ['trusted' + 'HeaderHashes', new RegExp('\\b' + 'trusted' + 'HeaderHashes' + '\\b', 'g')],
    ['trusted' + 'PowHash', new RegExp('\\b' + 'trusted' + 'PowHash' + '\\b', 'g')],
    ['stand' + 'InHash', new RegExp('\\b' + 'stand' + 'InHash' + '\\b', 'g')],
    ['skip' + 'SharePow', new RegExp('\\b' + 'skip' + 'SharePow' + '\\b', 'g')],
  ];
}

export const STANDIN_KINDS = kindTable().map(([name]) => name);

function blankComments(src) {
  const out = src.split('');
  for (let i = 0; i < src.length; i += 1) {
    const c = src[i];
    if (c === '"' || c === "'" || c === '`') {
      for (i += 1; i < src.length && src[i] !== c; i += 1) if (src[i] === '\\') i += 1;
      continue;
    }
    if (c === '/' && src[i + 1] === '/') {
      for (; i < src.length && src[i] !== '\n'; i += 1) out[i] = ' ';
      continue;
    }
    if (c === '/' && src[i + 1] === '*') {
      const end = src.indexOf('*/', i + 2);
      const stop = end < 0 ? src.length : end + 2;
      for (; i < stop; i += 1) if (src[i] !== '\n') out[i] = ' ';
      i -= 1;
    }
  }
  return out.join('');
}

export function standinCounts(src) {
  const code = blankComments(src);
  const counts = {};
  for (const [name, re] of kindTable()) {
    const n = [...code.matchAll(re)].length;
    if (n) counts[name] = n;
  }
  return counts;
}

function walk(absDir, relDir, out) {
  let entries;
  try { entries = fs.readdirSync(absDir, { withFileTypes: true }); } catch { return; }
  for (const ent of entries) {
    if (SKIP.has(ent.name)) continue;
    const rel = `${relDir}/${ent.name}`;
    const abs = path.join(absDir, ent.name);
    if (ent.isDirectory()) walk(abs, rel, out);
    else if (/\.(?:js|mjs|cjs)$/.test(ent.name)) out.push(rel);
  }
}

/** A test helper path. Production sources (node/src, pool/src, crypto modules) are not helpers. */
export function isHelperPath(rel) {
  if (TREE_ROOTS.some((d) => rel === d || rel.startsWith(`${d}/`))) return true;
  if (/^crypto\/[^/]+\.test\.js$/.test(rel)) return true;
  return /(?:^|\/)(?:tests|test|fixtures)\//.test(rel);
}

function relativeSpecs(src) {
  const code = blankComments(src);
  const specs = [];
  const re = /(?:\bfrom\s*|\bimport\s*|import\s*\(\s*)['"](\.[^'"]+)['"]/g;
  for (const m of code.matchAll(re)) specs.push(m[1]);
  return specs;
}

function resolveSpec(root, fromRel, spec) {
  const raw = spec.split('?')[0].split('#')[0];
  const base = path.posix.normalize(path.posix.join(path.posix.dirname(fromRel), raw));
  if (!base || base.startsWith('..') || base.startsWith('/')) return null;
  const cands = [base];
  if (!/\.(?:js|mjs|cjs)$/.test(base)) {
    cands.push(`${base}.js`, `${base}.mjs`, `${base}.cjs`, `${base}/index.js`, `${base}/index.mjs`);
  }
  for (const rel of cands) {
    const abs = path.join(root, rel);
    try {
      if (fs.existsSync(abs) && fs.statSync(abs).isFile()) return rel;
    } catch { /* unreadable */ }
  }
  return null;
}

/** CI test roots, their colocated helpers, wallet/test, and imported test helpers. */
export function guardedFiles(root) {
  const out = [];
  for (const dir of TREE_ROOTS) walk(path.join(root, dir), dir, out);
  const crypto = path.join(root, 'crypto');
  if (fs.existsSync(crypto)) {
    for (const name of fs.readdirSync(crypto)) {
      if (name.endsWith('.test.js')) out.push(`crypto/${name}`);
    }
  }
  const seen = new Set(out);
  const queue = [...out];
  while (queue.length) {
    const rel = queue.pop();
    let src;
    try { src = fs.readFileSync(path.join(root, rel), 'utf8'); } catch { continue; }
    for (const spec of relativeSpecs(src)) {
      const got = resolveSpec(root, rel, spec);
      if (!got || seen.has(got) || !isHelperPath(got)) continue;
      seen.add(got);
      queue.push(got);
      out.push(got);
    }
  }
  out.sort();
  return out;
}

function fmt(counts) {
  return Object.entries(counts).map(([k, n]) => `${k}=${n}`).join(', ');
}

/**
 * Faults against `debt` ({ rel: { why, ...counts } }).
 * A file with a stand-in and no row is a fault. A row whose counts differ
 * from the file is a fault, including a row whose stand-in is gone.
 */
export function guardFaults(root, debt) {
  const faults = [];
  const known = new Set(STANDIN_KINDS);
  const found = new Map();
  for (const rel of guardedFiles(root)) {
    let src;
    try { src = fs.readFileSync(path.join(root, rel), 'utf8'); } catch { continue; }
    const counts = standinCounts(src);
    if (Object.keys(counts).length) found.set(rel, counts);
  }
  for (const [rel, counts] of found) {
    if (!Object.prototype.hasOwnProperty.call(debt, rel)) {
      faults.push(`${rel} names a stand-in (${fmt(counts)}) and is not on the debt list`);
    }
  }
  for (const [rel, entry] of Object.entries(debt)) {
    if (!isHelperPath(rel)) {
      faults.push(`${rel} is outside the CI test roots`);
      continue;
    }
    if (!entry || typeof entry.why !== 'string' || !entry.why.trim()) {
      faults.push(`${rel} debt row needs a why`);
      continue;
    }
    const expect = {};
    for (const [k, v] of Object.entries(entry)) {
      if (k === 'why') continue;
      if (!known.has(k) || !Number.isInteger(v) || v < 1) {
        faults.push(`${rel} debt key ${k} is not a positive stand-in count`);
        continue;
      }
      expect[k] = v;
    }
    const abs = path.join(root, rel);
    if (!fs.existsSync(abs)) {
      faults.push(`${rel} is on the debt list but the file is gone`);
      continue;
    }
    const actual = standinCounts(fs.readFileSync(abs, 'utf8'));
    const keys = new Set([...Object.keys(expect), ...Object.keys(actual)]);
    for (const k of [...keys].sort()) {
      const a = actual[k] || 0;
      const e = expect[k] || 0;
      if (a !== e) faults.push(`${rel} ${k}: ${a} in the tree, debt says ${e}`);
    }
  }
  return faults.sort();
}
