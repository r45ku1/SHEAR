import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { hashLaneAsked, hashLaneBackend } from './hash_lane.js';
import { hashHeaderOffLoop, p2pHashCap, P2P_VERIFY_CAP } from './hash_offloop.js';
import { shearHash } from './shear_hash.js';

// The setter's name, built so this file never names it itself.
const SET = ['setHash', 'Backend'].join('');

const SKIP_DIRS = new Set(['node_modules', '.git', 'build', '.dart_tool', 'target', 'ephemeral', 'coverage']);

/** Every .js, .mjs and .cjs file under `root`, as root-relative paths with / separators. */
function jsFiles(root, dir = '', out = []) {
  let entries;
  try { entries = fs.readdirSync(path.join(root, dir), { withFileTypes: true }); } catch { return out; }
  for (const e of entries) {
    if (SKIP_DIRS.has(e.name)) continue;
    const rel = dir ? `${dir}/${e.name}` : e.name;
    if (e.isDirectory()) jsFiles(root, rel, out);
    else if (/\.(?:js|mjs|cjs)$/.test(e.name)) out.push(rel);
  }
  return out;
}

/** The source with // and block comments blanked (same length, newlines kept); strings kept. */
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

function lineAt(src, index) {
  return src.slice(0, index).split('\n').length;
}

/**
 * Every place under `root` that can set the process-wide hash backend outside
 * the allow-list, and every listed file whose setter use differs from its
 * entry. Fail-closed: any mention of the setter in code (a call, a reference
 * passed on, an alias, a re-export) in a file that is not listed is a fault, and
 * so is a whole-module import of shear_hash.js or a raw addon backend(x)
 * anywhere but shear_hash.js. Comments do not count; strings do.
 */
function backendGuardFaults(root, allow) {
  const faults = [];
  const seen = new Set();
  for (const rel of jsFiles(root)) {
    const src = blankComments(fs.readFileSync(path.join(root, rel), 'utf8'));
    const entry = allow[rel];
    if (rel !== 'crypto/shear_hash.js') {
      for (const m of src.matchAll(/(?:\.\s*backend|\[\s*['"`]backend['"`]\s*\])\s*\(\s*[^)\s]/g)) {
        faults.push(`${rel}:${lineAt(src, m.index)} sets the addon backend directly`);
      }
    }
    const opaque = [
      /\bimport\s*\*\s*as\s+[\w$]+\s+from\s*['"][^'"]*shear_hash(?:\.js)?['"]/g,
      /\bimport\s*\(\s*['"`][^'"`]*shear_hash/g,
      /\brequire\s*\(\s*['"`][^'"`]*shear_hash/g,
      /\bexport\s*\*\s*from\s*['"][^'"]*shear_hash(?:\.js)?['"]/g,
    ];
    for (const re of opaque) {
      for (const m of src.matchAll(re)) {
        if (!entry?.opaqueImport) faults.push(`${rel}:${lineAt(src, m.index)} imports shear_hash.js whole, so the setter can hide behind it`);
      }
    }
    const occ = [...src.matchAll(new RegExp(`\\b${SET}\\b`, 'g'))];
    if (!occ.length) continue;
    seen.add(rel);
    if (!entry) {
      faults.push(`${rel}:${lineAt(src, occ[0].index)} names the hash backend setter and is not on the allow-list`);
      continue;
    }
    const importAt = new Set();
    for (const m of src.matchAll(/\bimport\s*\{([^}]*)\}\s*from\s*['"]([^'"]+)['"]/g)) {
      if (!/shear_hash(?:\.js)?$/.test(m[2])) continue;
      const open = m.index + m[0].indexOf('{') + 1;
      for (const s of m[1].matchAll(new RegExp(`\\b${SET}\\b(\\s+as\\b)?`, 'g'))) {
        if (s[1]) faults.push(`${rel}:${lineAt(src, open + s.index)} renames the hash backend setter`);
        importAt.add(open + s.index);
      }
    }
    let calls = 0;
    let other = 0;
    for (const o of occ) {
      if (importAt.has(o.index)) continue;
      if (/^\s*\(/.test(src.slice(o.index + SET.length))) calls += 1;
      else other += 1;
    }
    if (calls !== entry.calls || other !== (entry.other || 0)) {
      faults.push(`${rel}: ${calls} setter call(s) and ${other} other mention(s), the allow-list says ${entry.calls} and ${entry.other || 0}`);
    }
  }
  for (const [rel, entry] of Object.entries(allow)) {
    if ((entry.calls || entry.other) && !seen.has(rel)) faults.push(`${rel}: on the allow-list but no longer names the setter (drop the entry)`);
  }
  return faults;
}

/**
 * Where the process-wide hash backend may be set, and how many times. Every
 * other file in the repo must not name the setter at all. Each entry sets the
 * backend for its own process (a test or tool process at top level, a child
 * process it spawns, or a main thread before it starts lanes), never on a
 * worker thread.
 */
const TOP = 'test process: sets its own backend once at top level, before it mines';
const ALLOW = {
  'crypto/shear_hash.js': { calls: 1, why: 'defines the setter; the one caller of the addon backend(x)' },
  'crypto/shear_hash.test.js': { calls: 9, why: 'tests the setter itself (the R46 zero-digest case pins interpreter on its own main thread; the JIT case sets jit and back to interpreter)' },
  'crypto/native_hash_threads.test.js': { calls: 2, why: 'test process: sets its own backend, not a worker thread' },
  'crypto/native_hash_full_batch.test.js': { calls: 2, why: 'two child processes, each pins one mode on its own main thread before it hashes' },
  'crypto/native_hash_search.test.js': { calls: 1, why: 'test process: pins the light mode on its main thread before a search' },
  'crypto/lanes_r1_cover.test.js': { calls: 1, why: 'test process: sets the mode under test on its main thread before a search' },
  'crypto/lanes_r1_defaults.test.js': { calls: 0, other: 2, why: 'reads the pool and Sentinel source text (two regexes that name the setter), sets nothing' },
  'crypto/lanes_r1_nonce.test.js': { calls: 1, why: 'test process: sets the fast mode once on its main thread before a search' },
  'sheark-miner/tests/lanes_r1_d5.mjs': { calls: 1, why: 'measuring tool process: sets the fast mode once on its main thread' },
  'crypto/hash_lane.js': { calls: 1, why: 'share-verify prime on the caller process: JIT light, interpreter if JIT cannot start, full dataset only on the opt-in' },
  'crypto/hash_offloop_child.js': { calls: 1, why: 'verify lane child process: sets light once for its own process' },
  'crypto/hash_offloop.test.js': { calls: 0, opaqueImport: true, why: 'dynamic import of shear_hash.js for shearHash only' },
  'node/tests/mine_worker.mjs': { calls: 1, why: 'startLanes on the main thread, before its lane workers start' },
  'node/tests/load_verify_pow_child.js': { calls: 1, why: 'spawned PoW child process' },
  'scripts/shipped_hash_vector.mjs': { calls: 1, why: 'vector script: pins the interpreter for its own process' },
  'wallet/tool/gen_walk_chain.mjs': { calls: 1, why: 'generator tool process' },
  'wallet/tool/gen_walk_chain_dart.mjs': { calls: 1, why: 'generator tool process' },
  'wallet/test/fixtures/gen_v3_header_vectors.mjs': { calls: 1, why: 'generator tool process (R40 Dart v3 vectors)' },
  'sheark-miner/tests/test_sha512_fips_v12.js': { calls: 1, why: 'test process: sets the interpreter inside its own case, main thread' },
  'tests/test_build_rules.js': { calls: 0, other: 1, why: 'reads test source text (a regex that names the setter), sets nothing' },
  'crypto/qr_pow.test.js': { calls: 15, other: 1, opaqueImport: true, why: 'QUILL test process, main thread, no worker thread: sets jit once at top level, and its backend cases switch to the other backend and back; it takes the setter from its whole import of shear_hash.js (the other mention)' },
  'crypto/native/qr/binius-spend/regtest_e2e.test.mjs': { calls: 1, why: 'QUILL test process: sets jit once on its main thread, before its regtest node hashes; no worker thread' },
  'crypto/qr_dev/time_hash_anew.mjs': { calls: 1, why: 'QUILL timing tool process: sets each backend in turn on its main thread to time a key set-up' },
  'crypto/qr_pow_later.test.js': { calls: 3, why: 'QUILL test process, main thread: sets jit once at top level, and one case switches to the other backend and back' },
  'crypto/qr_pow_ahead.test.js': { calls: 1, why: 'QUILL test process, main thread: sets jit once at top level; the addon batch threads it hashes on set nothing' },
  'pool/src/shear_boot.js': { calls: 1, why: 'pool process at boot, main thread: sets jit light once, in the one place a node of a real chain is made (mainnet, or a developer chain behind a Sentinel), before the pool checks a share' },
  'pool/tests/test_pool_deploy.js': { calls: 0, opaqueImport: true, why: 'dynamic import of shear_hash.js for hashBatchNowBytes only (the memory the hash threads hold)' },
  'sentinel/src/sentinel.js': { calls: 1, why: 'Sentinel process at start, main thread: sets jit light once for its own share and block checks' },
  'sheark-miner/quill/main.js': { calls: 1, why: 'QUILL miner process at start, main thread: sets jit once before it hashes batches on the addon threads' },
  'tests/launch_gate/stack.js': { calls: 1, why: 'launch-gate test process: puts its in-process nodes on jit once on its main thread (chainNode), before they hash; no worker thread imports it' },
};

/** A scratch repo tree holding `files` ({ relPath: source }), removed after `fn`. */
function withTree(files, fn) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'shear-guard-'));
  try {
    for (const [rel, src] of Object.entries(files)) {
      fs.mkdirSync(path.dirname(path.join(dir, rel)), { recursive: true });
      fs.writeFileSync(path.join(dir, rel), src);
    }
    return fn(dir);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
}

describe('hash lane', { timeout: 60_000 }, () => {
  it('defaults to jit light unless SHEAR_HASH_BACKEND is set', () => {
    assert.equal(hashLaneBackend({}), 'jit');
    assert.equal(hashLaneBackend({ SHEAR_HASH_BACKEND: '' }), 'jit');
    assert.equal(hashLaneBackend({ SHEAR_HASH_BACKEND: 'interpreter' }), 'interpreter');
    assert.notEqual(hashLaneBackend({}), 'jit-full');
  });

  // jit-full is for the miner only. A verify lane that took it from the env
  // built the 2 GiB dataset before its first answer (test_p2p's 4 s and 20 s
  // waits ran out under SHEAR_HASH_BACKEND=jit-full), and a host running its
  // miner jit-full held a second full dataset per lane.
  it('a verify lane hashes light even when SHEAR_HASH_BACKEND is jit-full', () => {
    assert.equal(hashLaneBackend({ SHEAR_HASH_BACKEND: 'jit-full' }), 'jit');
    assert.equal(hashLaneBackend({ SHEAR_HASH_BACKEND: ' jit-full ' }), 'jit');
    assert.equal(hashLaneBackend({ SHEAR_HASH_BACKEND: 'JIT-FULL' }), 'jit');
    assert.equal(hashLaneBackend({ SHEAR_HASH_BACKEND: 'full' }), 'jit');
    assert.equal(hashLaneBackend({ SHEAR_HASH_BACKEND: 'jit' }), 'jit');
    assert.equal(hashLaneBackend({ SHEAR_HASH_BACKEND: 'interpreter' }), 'interpreter');
    // The env is read trimmed and lower-cased on both answers.
    assert.equal(hashLaneBackend({ SHEAR_HASH_BACKEND: ' INTERPRETER ' }), 'interpreter');
    assert.equal(hashLaneAsked({ SHEAR_HASH_BACKEND: ' JIT-FULL\n' }), 'jit-full');
    assert.equal(hashLaneAsked({}), '');
  });

  // The start row reports the backend the addon has in effect after the set,
  // not the name the lane computed: a lane whose set did not take says so.
  it('the lane start row names the backend in effect', () => {
    const src = fs.readFileSync(new URL('./hash_offloop_child.js', import.meta.url), 'utf8');
    assert.match(src, new RegExp(`const inEffect = ${SET}\\(laneBackend\\)`), 'the lane does not read back the backend it set');
    assert.match(src, /backend: inEffect/, 'the start row reports the computed name, not the backend in effect');
  });

  it('a lane process started with SHEAR_HASH_BACKEND=jit-full never builds the dataset', async () => {
    const child = fileURLToPath(new URL('./hash_offloop_child.js', import.meta.url));
    const header = Buffer.alloc(128, 7);
    const env = { ...process.env, SHEAR_HASH_BACKEND: 'jit-full' };
    const p = spawn(process.execPath, [child], { env, stdio: ['pipe', 'pipe', 'pipe'] });
    let out = '';
    let err = '';
    p.stdout.on('data', (d) => { out += d; });
    p.stderr.on('data', (d) => { err += d; });
    const exited = new Promise((resolve) => p.on('close', resolve));
    p.stdin.write(`1\t${header.toString('hex')}\n`);
    const t0 = Date.now();
    while (!out.includes('\n') && Date.now() - t0 < 50_000) {
      await new Promise((r) => setTimeout(r, 50));
    }
    p.stdin.end();
    p.kill();
    await exited;
    const lane = err.split('\n').map((l) => { try { return JSON.parse(l); } catch { return null; } })
      .find((e) => e?.event === 'hash_lane');
    assert.equal(lane?.backend, 'jit', `lane said: ${err.slice(0, 400)}`);
    assert.equal(lane?.asked, 'jit-full', 'the lane names the backend it was asked for and did not use');
    assert.doesNotMatch(err, /2 GiB dataset/, 'the lane selected the full dataset');
    const [id, hex] = out.trim().split('\t');
    assert.equal(id, '1');
    assert.equal(hex, Buffer.from(shearHash(header)).toString('hex'), 'light lane gives the same digest');
  });

  it('two lanes return the header each was given', async () => {
    const h1 = Buffer.alloc(128, 3);
    const h2 = Buffer.alloc(128, 4);
    h2[112] = 9;
    const [a, b] = await Promise.all([hashHeaderOffLoop(h1), hashHeaderOffLoop(h2)]);
    assert.equal(Buffer.from(a).equals(shearHash(h1)), true);
    assert.equal(Buffer.from(b).equals(shearHash(h2)), true);
    assert.equal(p2pHashCap(), P2P_VERIFY_CAP);
    assert.equal(P2P_VERIFY_CAP, 2);
  });

  // The addon's backend is process-wide. A worker thread that sets it would
  // switch a jit-full miner in the same process to light and drop its dataset.
  // Verify lanes are child processes (hash_offloop_child.js), never threads.
  it('no worker-thread module sets the process-wide hash backend', () => {
    const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
    assert.deepEqual(backendGuardFaults(root, ALLOW), []);
  });

  // Each way a worker could still reach the setter is refused, fail-closed.
  it('the backend guard catches every route to the setter', () => {
    const imp = `import { ${SET} } from '../../crypto/shear_hash.js';`;
    const routes = {
      // A function handed over by reference, never called in the branch.
      byReference: { 'node/src/ref_worker.js': `import { parentPort } from 'node:worker_threads';\n${imp}\nfunction run() { ${SET}('jit'); }\nif (parentPort) setImmediate(run);\n` },
      // A braceless branch whose handler sets it after its first statement.
      bracelessHandler: { 'node/src/handler_worker.js': `import { parentPort } from 'node:worker_threads';\n${imp}\nif (parentPort) parentPort.on('message', () => { const a = 1; ${SET}('jit'); });\n` },
      // A worker that calls a function imported from another module.
      crossFile: {
        'node/src/prep.js': `${imp}\nexport function prep() { ${SET}('jit-full'); }\n`,
        'node/src/x_worker.js': "import { parentPort } from 'node:worker_threads';\nimport { prep } from './prep.js';\nif (parentPort) { prep(); }\n",
      },
      // A renamed import.
      alias: { 'node/src/alias_worker.js': `import { parentPort } from 'node:worker_threads';\nimport { ${SET} as sb } from '../../crypto/shear_hash.js';\nif (parentPort) { sb('jit'); }\n` },
      // A whole-module import, so the setter is reached by a computed name.
      // (The module name is split so this file's own source does not match.)
      namespace: { 'node/src/ns_worker.js': "import { parentPort } from 'node:worker_threads';\nimport * as sh from '../../crypto/shear_" + "hash.js';\nif (parentPort) { sh['setHash' + 'Backend']('jit'); }\n" },
      dynamicImport: { 'node/src/dyn_worker.js': "import { parentPort } from 'node:worker_threads';\nif (parentPort) { import('../../crypto/shear_" + "hash.js').then((sh) => sh['setHash' + 'Backend']('jit')); }\n" },
      // The addon's own setter, bypassing shear_hash.js.
      rawAddon: { 'node/src/raw_worker.js': "import { parentPort } from 'node:worker_threads';\nimport { createRequire } from 'node:module';\nconst a = createRequire(import.meta.url)('../../crypto/native/shearhash.node');\nif (parentPort) { a.back" + "end('jit'); }\n" },
    };
    const realSrc = (rel) => fs.readFileSync(new URL(`../${rel}`, import.meta.url), 'utf8');
    const expect = {
      byReference: 'node/src/ref_worker.js',
      bracelessHandler: 'node/src/handler_worker.js',
      crossFile: 'node/src/prep.js',
      alias: 'node/src/alias_worker.js',
      namespace: 'node/src/ns_worker.js',
      dynamicImport: 'node/src/dyn_worker.js',
      rawAddon: 'node/src/raw_worker.js',
    };
    const missed = [];
    for (const [name, files] of Object.entries(routes)) {
      const faults = withTree(files, (dir) => backendGuardFaults(dir, {}));
      if (!faults.some((f) => f.startsWith(expect[name]))) missed.push(name);
    }
    assert.deepEqual(missed, [], 'routes the guard let through');
    // A listed file that gains a second set (here in mine_worker's lane branch) is refused too.
    const mine = realSrc('node/tests/mine_worker.mjs');
    const mineMut = mine.replace(/if \(parentPort && workerData\?\.role === 'lane'\) \{/, (m) => `${m}\n  ${SET}('jit');`);
    assert.notEqual(mineMut, mine, 'mine_worker.mjs lane branch not found');
    const extra = withTree({ 'node/tests/mine_worker.mjs': mineMut }, (dir) => backendGuardFaults(dir, { 'node/tests/mine_worker.mjs': ALLOW['node/tests/mine_worker.mjs'] }));
    assert.ok(extra.some((f) => f.startsWith('node/tests/mine_worker.mjs')), 'a second set in a listed file passed');
    // A stale entry (the file no longer sets it) is refused, so the list stays exact.
    const stale = withTree({ 'node/src/quiet.js': 'export const x = 1;\n' }, (dir) => backendGuardFaults(dir, { 'node/src/quiet.js': { calls: 1 } }));
    assert.ok(stale.some((f) => f.startsWith('node/src/quiet.js')), 'a stale allow-list entry passed');
    // An honest file (reads shearHash only) is not refused.
    const honest = withTree({ 'node/src/reader.js': "import { shearHash } from '../../crypto/shear_hash.js';\nexport const h = (b) => shearHash(b);\n" }, (dir) => backendGuardFaults(dir, {}));
    assert.deepEqual(honest, []);
  });

  // mine_worker.mjs sets the backend once on the main thread before its lanes
  // start (workers never set it). Without that set the lanes hash on whatever
  // the process had, the interpreter by default, and no digest shows it.
  it('mine lanes run on the backend their caller asked for', async () => {
    const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
    const mineUrl = new URL('../node/tests/mine_worker.mjs', import.meta.url).href;
    const addonPath = path.join(root, 'crypto', 'native', 'shearhash.node');
    const script = [
      "import { createRequire } from 'node:module';",
      `import { mineHeaderParallel, closeMineWorkers } from ${JSON.stringify(mineUrl)};`,
      `const addon = createRequire(import.meta.url)(${JSON.stringify(addonPath)});`,
      'const before = addon.backend();',
      "await mineHeaderParallel(Buffer.alloc(128, 1), 1, 1, 1, 20_000, 0, 'jit');",
      'await closeMineWorkers();',
      'const after = addon.backend();',
      "await mineHeaderParallel(Buffer.alloc(128, 1), 1, 1, 1, 20_000, 0, 'interpreter');",
      'await closeMineWorkers();',
      'console.log(JSON.stringify({ before, after, asked: addon.backend() }));',
    ].join('\n');
    // A real .mjs file, not `--input-type=module -e`: mine_worker's lane
    // workers inherit execArgv, and --input-type is refused in a worker
    // (ERR_INPUT_TYPE_NOT_ALLOWED), so the lanes would never answer.
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'shear-hash-lane-'));
    const file = path.join(dir, 'mine_backend.mjs');
    fs.writeFileSync(file, script);
    let out = '';
    let err = '';
    let code;
    try {
      const p = spawn(process.execPath, [file], { stdio: ['ignore', 'pipe', 'pipe'] });
      p.stdout.on('data', (d) => { out += d; });
      p.stderr.on('data', (d) => { err += d; });
      code = await new Promise((resolve) => p.on('close', resolve));
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
    assert.equal(code, 0, err.slice(0, 400));
    const got = JSON.parse(out.trim().split('\n').pop());
    assert.equal(got.before, 'interpreter', 'the process starts on the interpreter');
    assert.equal(got.after, 'jit', 'mine lanes hashed on a backend nobody set');
    assert.equal(got.asked, 'interpreter', 'mine lanes ignored the backend their caller named');
  });

  // S8-2: a test that names no backend mines on the one its run asks for (SHEAR_TEST_HASH_BACKEND:
  // jit-full in the heavy runs), else jit, and its log names it: a run that asked jit-full and
  // mined on jit printed nothing that showed it.
  it('mine lanes with no backend named take the run\'s test backend and log it (S8-2)', async () => {
    const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
    const mineUrl = new URL('../node/tests/mine_worker.mjs', import.meta.url).href;
    const addonPath = path.join(root, 'crypto', 'native', 'shearhash.node');
    const script = [
      "import { createRequire } from 'node:module';",
      `import { mineHeaderParallel, closeMineWorkers } from ${JSON.stringify(mineUrl)};`,
      `const addon = createRequire(import.meta.url)(${JSON.stringify(addonPath)});`,
      'await mineHeaderParallel(Buffer.alloc(128, 1), 1, 1, 1, 20_000, 0);',
      'await closeMineWorkers();',
      'console.log(JSON.stringify({ ran: addon.backend() }));',
    ].join('\n');
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'shear-hash-lane-'));
    const file = path.join(dir, 'mine_default.mjs');
    fs.writeFileSync(file, script);
    let out = '';
    let err = '';
    let code;
    try {
      const env = { ...process.env, SHEAR_TEST_HASH_BACKEND: 'interpreter' };
      const p = spawn(process.execPath, [file], { stdio: ['ignore', 'pipe', 'pipe'], env });
      p.stdout.on('data', (d) => { out += d; });
      p.stderr.on('data', (d) => { err += d; });
      code = await new Promise((resolve) => p.on('close', resolve));
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
    assert.equal(code, 0, err.slice(0, 400));
    assert.equal(JSON.parse(out.trim().split('\n').pop()).ran, 'interpreter', 'the lanes ran on the test backend');
    const lines = err.split('\n').filter((l) => l.startsWith('{')).map((l) => JSON.parse(l));
    assert.deepEqual(lines.filter((e) => e.event === 'mine_lanes').map((e) => e.backend), ['interpreter'],
      `one mine_lanes line names the backend: ${err.slice(0, 400)}`);
  });

});
