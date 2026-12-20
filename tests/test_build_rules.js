/**
 * Build rules that a clean clone cannot show broken.
 *
 * librandomx.a is shared by the miner, the node hash addon and the node pack.
 * A tree built before a RandomX source gained a symbol kept the old archive
 * and failed to link (randomx_get_cache_memory, 28 Nov). Every builder asks
 * cmake on every build: cmake knows the archive's sources and leaves it
 * untouched when none changed. These cases run make in dry-run mode against
 * an archive that already exists and is newer than every source, the state a
 * prerequisite list calls up to date.
 *
 * A miner object, and the node hash addon, is rebuilt when any file it
 * includes changes, and a binary that links the archive names it as a
 * prerequisite. The compiler's own dependency list is the truth (cc -MM):
 * the miner objects are built once in a scratch copy of the miner and make is
 * asked, file by file, whether the object would be rebuilt (make -q -W), so
 * the check fails on a missing prerequisite whether or not the run tree holds
 * built objects. The addon compiles its sources straight into one file, so
 * its rule is read from make's own database (make -p).
 *
 * A test that mines names its backend. jit-full takes the large pages and one
 * such miner runs per host, so a file that asks for it is listed here.
 */
import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const read = (rel) => fs.readFileSync(path.join(root, rel), 'utf8');

function dryRun(dir, args) {
  const got = spawnSync('make', ['-n', '-C', path.join(root, dir), ...args], { encoding: 'utf8', timeout: 120_000 });
  assert.equal(got.status, 0, got.stderr || String(got.error || got.signal));
  return got.stdout;
}

/** A folder holding an archive newer than every source. */
function freshArchive() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'shear-rxlib-'));
  const lib = path.join(dir, 'librandomx.a');
  fs.writeFileSync(lib, '!<arch>\n');
  const soon = new Date(Date.now() + 3_600_000);
  fs.utimesSync(lib, soon, soon);
  return { dir, lib };
}

describe('build rules', () => {
  it('the miner asks cmake for librandomx.a even when the archive looks fresh', () => {
    const a = freshArchive();
    try {
      const out = dryRun('sheark-miner', ['randomx', `RXBUILD=${a.dir}`]);
      assert.match(out, /randomx_build\.sh/, 'make randomx ran nothing against an existing archive');
    } finally {
      fs.rmSync(a.dir, { recursive: true, force: true });
    }
  });

  it('the node hash addon asks cmake for librandomx.a even when the archive looks fresh', () => {
    const a = freshArchive();
    try {
      const out = dryRun('crypto/native', [`RXLIB=${a.lib}`, a.lib]);
      assert.match(out, /randomx_build\.sh/, 'the addon build ran nothing against an existing archive');
    } finally {
      fs.rmSync(a.dir, { recursive: true, force: true });
    }
  });

  it('a miner object is rebuilt when any file it includes changes', { timeout: 600_000 }, () => {
    const work = fs.mkdtempSync(path.join(os.tmpdir(), 'shear-objdeps-'));
    try {
      // A scratch miner beside the real crypto and scripts trees, so the paths
      // the Makefile names resolve as they do in the repo.
      const miner = path.join(work, 'sheark-miner');
      fs.mkdirSync(path.join(miner, 'src'), { recursive: true });
      fs.copyFileSync(path.join(root, 'sheark-miner/Makefile'), path.join(miner, 'Makefile'));
      for (const n of fs.readdirSync(path.join(root, 'sheark-miner/src'))) {
        const from = path.join(root, 'sheark-miner/src', n);
        if (fs.statSync(from).isFile() && /\.(c|h|inc)$/.test(n)) fs.copyFileSync(from, path.join(miner, 'src', n));
      }
      fs.symlinkSync(path.join(root, 'crypto'), path.join(work, 'crypto'));
      fs.symlinkSync(path.join(root, 'scripts'), path.join(work, 'scripts'));
      // The scratch path, as the Makefile names it ($(RX) is the scratch crypto
      // link), so the compiler's list and make's files are the same strings.
      const rxSrc = path.join(work, 'crypto/randomx/src');
      const objects = ['src/shear_hash.o', 'src/sheark_miner.o', 'src/stratum_tls.o', 'src/cb_check.o', 'src/sha256.o', 'src/sha512.o'];
      const built = spawnSync('make', ['-C', miner, ...objects], { encoding: 'utf8', timeout: 540_000 });
      assert.equal(built.status, 0, `the scratch miner objects did not build: ${built.stderr}`);
      for (const obj of objects) {
        const srcRel = obj.replace(/\.o$/, '.c');
        const mm = spawnSync('cc', ['-MM', '-Isrc', `-I${rxSrc}`, srcRel], { cwd: miner, encoding: 'utf8', timeout: 120_000 });
        assert.equal(mm.status, 0, mm.stderr);
        const deps = mm.stdout.replace(/\\\n/g, ' ').split(':').slice(1).join(':').trim().split(/\s+/).filter(Boolean);
        assert.ok(deps.length >= 1, `${obj}: no dependency from the compiler`);
        const quiet = spawnSync('make', ['-q', '-C', miner, obj], { encoding: 'utf8', timeout: 120_000 });
        assert.equal(quiet.status, 0, `${obj} is not up to date right after its build: ${quiet.stdout}${quiet.stderr}`);
        for (const dep of deps) {
          const run = spawnSync('make', ['-q', '-C', miner, '-W', dep, obj], { encoding: 'utf8', timeout: 120_000 });
          assert.equal(run.status, 1, `a change of ${dep} (included by ${srcRel}) does not rebuild ${obj}`);
        }
      }
    } finally {
      fs.rmSync(work, { recursive: true, force: true });
    }
  });

  it('the node hash addon is rebuilt when any file its sources include changes', () => {
    const dir = path.join(root, 'crypto/native');
    const db = spawnSync('make', ['-p', '-n', '-C', dir, 'NODE_INC=/nonexistent-node-include', 'shearhash.node'], {
      encoding: 'utf8',
      timeout: 120_000,
    });
    const rule = db.stdout.split('\n').find((l) => /^shearhash\.node:/.test(l));
    assert.ok(rule, `no shearhash.node rule in the make database: ${db.stderr}`);
    const prereqs = new Set(rule.replace(/^shearhash\.node:\s*/, '').split(/\s+/).filter(Boolean).map((f) => path.resolve(dir, f)));
    const minerSrc = path.join(root, 'sheark-miner/src');
    const rxSrc = path.join(root, 'crypto/randomx/src');
    for (const src of [path.join(dir, 'shearhash.c'), path.join(minerSrc, 'shear_hash.c')]) {
      // -MG: node_api.h is not on this host's path for the check; it is not ours.
      const mm = spawnSync('cc', ['-MM', '-MG', `-I${minerSrc}`, `-I${rxSrc}`, src], { cwd: dir, encoding: 'utf8', timeout: 120_000 });
      assert.equal(mm.status, 0, mm.stderr);
      const deps = mm.stdout.replace(/\\\n/g, ' ').split(':').slice(1).join(':').trim().split(/\s+/).filter(Boolean);
      for (const dep of deps) {
        const abs = path.resolve(dir, dep);
        if (!abs.startsWith(root + path.sep) || !fs.existsSync(abs)) continue;
        assert.ok(prereqs.has(abs), `shearhash.node does not name ${path.relative(root, abs)} (included by ${path.relative(root, src)})`);
      }
    }
  });

  it('a binary that links librandomx.a names the archive as a prerequisite', () => {
    const cases = [
      { dir: 'sheark-miner', target: 'ShearK-Miner', lib: 'crypto/randomx/build/librandomx.a' },
      { dir: 'crypto/native', target: 'shearhash.node', lib: 'crypto/randomx/build/librandomx.a' },
    ];
    for (const c of cases) {
      const dir = path.join(root, c.dir);
      const db = spawnSync('make', ['-p', '-n', '-C', dir, 'NODE_INC=/nonexistent-node-include', c.target], {
        encoding: 'utf8',
        timeout: 120_000,
      });
      const rule = db.stdout.split('\n').find((l) => l.startsWith(`${c.target}:`));
      assert.ok(rule, `no ${c.target} rule in the make database: ${db.stderr}`);
      const prereqs = rule.slice(c.target.length + 1).split(/\s+/).filter(Boolean).map((f) => path.resolve(dir, f));
      assert.ok(prereqs.includes(path.join(root, c.lib)), `${c.dir} ${c.target} does not name ${c.lib}: ${rule}`);
    }
  });

  it('a test file that mines at jit-full is on the list', () => {
    const allowed = new Set([
      'node/tests/mine_worker.mjs',
      'node/tests/load_verify_pow_child.js',
      'pool/tests/seek_block_worker.mjs',
      'tests/test_build_rules.js',
      'crypto/hash_lane.test.js',
      'crypto/native_hash_threads.test.js',
      'crypto/shear_hash.test.js',
    ]);
    const found = [];
    for (const dir of ['node/tests', 'node/tests/support', 'pool/tests', 'tests', 'crypto']) {
      const abs = path.join(root, dir);
      if (!fs.existsSync(abs)) continue;
      for (const name of fs.readdirSync(abs)) {
        if (!/\.(js|mjs)$/.test(name)) continue;
        // Under crypto/ only the test files: the hash lane itself is product code.
        if (dir === 'crypto' && !/\.test\.js$/.test(name)) continue;
        const rel = `${dir}/${name}`;
        const text = fs.readFileSync(path.join(abs, name), 'utf8');
        if (!/mineHeaderParallel|setHashBackend/.test(text)) continue;
        if (/jit-full/.test(text) && !allowed.has(rel)) found.push(rel);
      }
    }
    assert.deepEqual(found, [], 'these files mine or set the backend and name jit-full; list them here with care, one jit-full miner runs per host');
    for (const rel of allowed) assert.ok(fs.existsSync(path.join(root, rel)), `${rel} is listed and is not a file`);
  });
});
