// The pack builds, by the round-9 lanes: no line a build prints names its work or pack folder
// (the notices line, the staged-tree check, the Binius64 patch checks), and a failed step's log
// is kept outside the pack folder, so the pack folder never holds a log to ship. Each case runs
// a piece of a script on its own; no pack and no native code is built.
import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs, { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { poolTreeRoot } from './support/pool_tree_root.js';

// Every child a test starts is bounded (tests/test_no_blocking_wait.js): a call that names no
// time of its own ends after ten minutes.
const runSync = (cmd, args = [], opts = {}) => spawnSync(cmd, args, { timeout: 600_000, ...opts });

// (The pool's own tree: this folder's root in that tree, the tree put together in the whole repository.)
const repo = poolTreeRoot();
const pack = join(repo, 'pool/pack');
const posix = process.platform !== 'win32';
const python = posix ? 'python3' : 'python';
// A folder whose path holds a word no line may print.
const scratch = () => realpathSync(mkdtempSync(join(tmpdir(), 'pack-r9-homeword-')));
const BUILDS = ['build_linux.sh', 'build_windows.sh', 'build_macos.sh'];

test('notices_no_path: notices.py pool-pack names the notices file it wrote by its base name, not its path', () => {
  const work = scratch();
  try {
    const out = join(work, 'pack-out', '.linux-build.X', 'THIRD_PARTY_NOTICES.txt');
    // pool_components (cargo metadata and the Binius64 tree) is stubbed: only the line is read.
    const code = [
      'import sys',
      `sys.path.insert(0, ${JSON.stringify(join(repo, 'scripts/licenses'))})`,
      'import notices',
      'notices.pool_components = lambda manifest, target: ([], [])',
      'notices.render_notices = lambda comps, for_wallet: "notices\\n"',
      'sys.exit(notices.pool_pack_main([sys.argv[1], "--target", "x86_64-unknown-linux-gnu"]))',
    ].join('\n');
    const r = runSync(python, ['-c', code, out], { encoding: 'utf8', cwd: repo });
    assert.equal(r.status, 0, r.stdout + r.stderr);
    assert.equal(readFileSync(out, 'utf8'), 'notices\n');
    const all = r.stdout + r.stderr;
    assert.equal(all.includes(work), false, all);
    assert.doesNotMatch(all, /homeword|pack-out/, all);
    assert.match(r.stdout, /^wrote THIRD_PARTY_NOTICES\.txt 0 components$/m);
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});

test('staged_tree_no_path: a staged tree that does not walk to the pool\'s list stops the build with a fixed line, no path', { skip: !posix }, () => {
  for (const build of ['build_linux.sh', 'build_windows.sh']) {
    const text = readFileSync(join(pack, build), 'utf8');
    const lines = text.split('\n').filter((l) => /\bcmp\b/.test(l) && !/^\s*#/.test(l));
    assert.equal(lines.length, 1, `${build}: one cmp line`);
    const work = scratch();
    try {
      const wk = join(work, 'out', '.build.X');
      mkdirSync(wk, { recursive: true });
      writeFileSync(join(wk, 'collect.txt'), 'bin\tbin/x\njs\tpool/src/main.js\n');
      const run = (staged) => {
        writeFileSync(join(wk, 'staged.txt'), staged);
        return runSync('bash', ['-c', `set -euo pipefail\nWORK="$1"\nLIST="$WORK/collect.txt"\n${lines[0]}\necho after`, 'x', wk], { encoding: 'utf8' });
      };
      const same = run('js\tpool/src/main.js\n');
      assert.equal(same.status, 0, `${build}: ${same.stdout}${same.stderr}`);
      assert.match(same.stdout, /^after$/m);
      const differ = run('js\tpool/src/other.js\n');
      assert.notEqual(differ.status, 0, build);
      const all = differ.stdout + differ.stderr;
      assert.equal(all.includes(work), false, `${build}: ${all}`);
      assert.doesNotMatch(all, /homeword|staged\.txt|^after$/m, `${build}: ${all}`);
      assert.match(differ.stderr, /^the staged tree does not walk to the pool's list of files$/m, build);
    } finally {
      rmSync(work, { recursive: true, force: true });
    }
  }
});

test('binius_check_no_path: the Binius64 patch checks name the tree they refuse by its base name', { skip: !posix }, () => {
  const dir = join(repo, 'crypto/native/qr/binius-spend');
  const cases = [
    ['check-binius64-baseline.sh', 'crates/field/src/arch/x86_64/m128.rs', '_mm_shuffle_epi8(a, b)\n'],
    ['check-binius64-queries.sh', 'crates/iop/src/fri/common.rs', 'let n = x.log2();\n'],
  ];
  for (const [script, rel, left] of cases) {
    const work = scratch();
    try {
      const tree = join(work, 'binius64-tree');
      const run = () => runSync('sh', [join(dir, script), tree], { encoding: 'utf8' });
      const refused = (r, why) => {
        assert.equal(r.status, 1, `${script} ${why}: ${r.stdout}${r.stderr}`);
        const all = r.stdout + r.stderr;
        assert.equal(all.includes(work), false, `${script} ${why}: ${all}`);
        assert.doesNotMatch(all, /homeword/, `${script} ${why}`);
        assert.match(r.stderr, /^binius64-tree: the [a-z ]+ patch is not applied \(/m, `${script} ${why}`);
      };
      // No tree at all, the file with an instruction the patch takes out, and the file without
      // the lines it puts in.
      refused(run(), 'no file');
      mkdirSync(dirname(join(tree, rel)), { recursive: true });
      writeFileSync(join(tree, rel), left);
      refused(run(), 'left');
      writeFileSync(join(tree, rel), '// nothing\n');
      refused(run(), 'missing');
    } finally {
      rmSync(work, { recursive: true, force: true });
    }
  }
});

// The lines of a build that set up its step logs and logged() itself.
function logSetup(text) {
  const m = text.match(/^LOGS_SHOWN=[\s\S]*?^logged\(\) \{\n[\s\S]*?\n\}$/m) ?? text.match(/^logged\(\) \{\n[\s\S]*?\n\}$/m);
  return m ? m[0] : null;
}

test('build_logs_outside_out: a failed step\'s log is kept outside the pack folder, and a build leaves no log of an earlier one there', { skip: !posix }, () => {
  for (const build of BUILDS) {
    const setup = logSetup(readFileSync(join(pack, build), 'utf8'));
    assert.ok(setup, `${build}: logged()`);
    const work = scratch();
    try {
      const root = join(work, 'checkout');
      const out = join(root, 'release-out');
      const wk = join(out, '.build.X');
      mkdirSync(wk, { recursive: true });
      // A failed step of an earlier build (another platform's, or this script's older form)
      // left its log beside the packs.
      mkdirSync(join(out, '.build-logs'));
      writeFileSync(join(out, '.build-logs', 'hqc-lib.log'), `gcc -I${work}/x\n`);
      const run = (cmd) => runSync('bash', ['-c', `set -euo pipefail\nROOT="$1"\nOUT="$2"\nWORK="$3"\n${setup}\n${cmd}\necho after`, 'x', root, out, wk], { encoding: 'utf8' });
      const ok = run(`logged verifier sh -c 'echo "Compiling x v0.1.0 ($PWD/crate)"'`);
      assert.equal(ok.status, 0, `${build}: ${ok.stdout}${ok.stderr}`);
      assert.match(ok.stdout, /^building verifier$/m);
      assert.equal((ok.stdout + ok.stderr).includes(work), false, build);
      assert.equal(existsSync(join(out, '.build-logs')), false, `${build}: an earlier build's log is left in the pack folder`);
      // A step that fails: the build stops, and its log is kept, but not in the pack folder.
      const bad = run(`logged hqc-lib sh -c 'echo "make: Entering directory $PWD"; echo "gcc -I${work}/x" >&2; exit 3'`);
      assert.notEqual(bad.status, 0, build);
      const all = bad.stdout + bad.stderr;
      assert.equal(all.includes(work), false, `${build}: ${all}`);
      assert.doesNotMatch(all, /Entering directory|^after$/m, build);
      const said = bad.stderr.match(/^hqc-lib failed: its output is in (release-logs\/[a-z]+\/hqc-lib\.log) in the checkout$/m);
      assert.ok(said, `${build}: ${bad.stderr}`);
      assert.match(readFileSync(join(root, said[1]), 'utf8'), /gcc -I/);
      const inOut = [];
      const walk = (d) => {
        for (const e of readdirSync(d, { withFileTypes: true })) {
          if (e.isDirectory()) walk(join(d, e.name));
          else if (d !== wk && e.name.endsWith('.log')) inOut.push(join(d, e.name));
        }
      };
      walk(out);
      assert.deepEqual(inOut, [], `${build}: a log in the pack folder`);
      // A pack folder that holds the logs' folder, or one inside it, is refused before any step.
      for (const [o, why] of [[root, 'the checkout'], [join(root, 'release-logs', 'x'), 'inside the logs']]) {
        mkdirSync(o, { recursive: true });
        const r = runSync('bash', ['-c', `set -euo pipefail\nROOT="$1"\nOUT="$2"\nWORK="$3"\n${setup}\necho after`, 'x', root, o, wk], { encoding: 'utf8' });
        assert.notEqual(r.status, 0, `${build} ${why}`);
        assert.doesNotMatch(r.stdout, /^after$/m, `${build} ${why}`);
        assert.equal((r.stdout + r.stderr).includes(work), false, `${build} ${why}`);
      }
    } finally {
      rmSync(work, { recursive: true, force: true });
    }
  }
});

test('the three builds keep their step logs alike, each in its own folder of release-logs', () => {
  const shown = new Set();
  const bodies = new Set();
  for (const build of BUILDS) {
    const text = readFileSync(join(pack, build), 'utf8');
    const setup = logSetup(text);
    assert.ok(setup && setup.startsWith('LOGS_SHOWN='), `${build}: the logs' folder is set before logged()`);
    const m = setup.match(/^LOGS_SHOWN=(release-logs\/[a-z]+)$/m);
    assert.ok(m, build);
    shown.add(m[1]);
    bodies.add(setup.replace(/^LOGS_SHOWN=.*$/m, ''));
    // Nothing of a build writes a log into the pack folder.
    assert.doesNotMatch(text.replace(/#[^\n]*/g, ''), /\$\{OUT\}\/\.build-logs\/|\$\{OUT\}\/[^"\s]*\.log/, build);
  }
  assert.equal(shown.size, 3, [...shown].join(' '));
  assert.equal(bodies.size, 1, 'the same lines in each build');
});

test('fetch_no_path: the Binius64 fetch applies its patches from their text, so a patch that does not apply is named by its file name, no path', () => {
  const src = readFileSync(join(repo, 'crypto/native/qr/binius-spend/fetch-binius64.sh'), 'utf8');
  // git names a patch file it cannot apply by the path it was given: one read from its input
  // is <stdin>, and the script names it by its file name alone.
  assert.doesNotMatch(src, /git -C "\$DIR" apply "\$HERE/);
  const applies = src.match(/^[^#\n]*\bapply\b.*$/gm) ?? [];
  assert.ok(applies.length >= 1, 'it applies its patches');
  for (const line of src.split('\n').filter((l) => /^\s*grep /.test(l) || /\[ "\$\(grep/.test(l))) assert.match(line, /2>\/dev\/null/, `a grep that names a path on a missing file: ${line}`);
  for (const p of ['binius64-128bit.patch', 'binius64-digest48.patch', 'binius64-baseline.patch', 'binius64-queries.patch']) assert.match(src, new RegExp(`patch ${p.replace(/[.]/g, '\\.')}\\b|${p.replace(/[.]/g, '\\.')}`));
  assert.match(src, /does not apply/);
});

// A PE32+ file whose import table names these DLLs (what release_notices.py pe_imports reads).
function peStub(dlls) {
  const b = Buffer.alloc(0x400);
  b.write('MZ', 0, 'latin1');
  const pe = 0x40;
  b.writeUInt32LE(pe, 0x3c);
  b.write('PE\0\0', pe, 'latin1');
  b.writeUInt16LE(1, pe + 6);
  const optSize = 0xf0;
  b.writeUInt16LE(optSize, pe + 20);
  const opt = pe + 24;
  b.writeUInt16LE(0x20b, opt);
  // One section: RVA 0x1000 at file offset 0x200, 0x200 long.
  const sect = opt + optSize;
  b.writeUInt32LE(0x200, sect + 8);
  b.writeUInt32LE(0x1000, sect + 12);
  b.writeUInt32LE(0x200, sect + 16);
  b.writeUInt32LE(0x200, sect + 20);
  if (dlls.length === 0) return b;
  b.writeUInt32LE(0x1000, opt + 112 + 8);
  let name = 0x100;
  dlls.forEach((dll, i) => {
    b.writeUInt32LE(0x1000 + name, 0x200 + 20 * i + 12);
    b.write(`${dll}\0`, 0x200 + name, 'latin1');
    name += dll.length + 1;
  });
  return b;
}

// The lines of a build that run one command, its continuation lines joined.
function commandLines(text, re) {
  return text.replace(/\\\n\s*/g, ' ').split('\n').filter((l) => re.test(l) && !/^\s*#/.test(l));
}

// Round 10 (PA P3-2): the Windows build passed ${WORK}/ paths to the runtime check, so a binary
// that still needs a MinGW runtime DLL was named by the whole work-folder path.
test('windows_runtime_no_path: the Windows runtime check names a binary by a path in the work folder or the checkout, never the machine path', { skip: !posix }, () => {
  const text = readFileSync(join(pack, 'build_windows.sh'), 'utf8');
  const lines = commandLines(text, /release_notices\.py"? no-mingw-runtime /);
  assert.ok(lines.length >= 1, 'the build checks its binaries');
  // All three of them.
  const named = lines.join('\n');
  for (const b of ['shearhash.node', 'shearhqc.node', '"${VERIFIER}"']) assert.ok(named.includes(b), b);
  const work = scratch();
  try {
    // The checkout, with the repository's scripts, and the build's work folder in the pack folder.
    const root = join(work, 'checkout');
    const wk = join(root, 'release-out', '.win-build.X');
    mkdirSync(join(wk, 'addons'), { recursive: true });
    const { symlinkSync } = fs;
    symlinkSync(join(repo, 'scripts'), join(root, 'scripts'));
    const verifier = 'crypto/native/qr/binius-spend/target/x86_64-pc-windows-gnu/release/shear-qr-binius-spend.exe';
    mkdirSync(dirname(join(root, verifier)), { recursive: true });
    const run = (hash, hqc, ver) => {
      writeFileSync(join(wk, 'addons', 'shearhash.node'), peStub(hash));
      writeFileSync(join(wk, 'addons', 'shearhqc.node'), peStub(hqc));
      writeFileSync(join(root, verifier), peStub(ver));
      return runSync('bash', ['-c', `set -euo pipefail\nROOT="$1"\nWORK="$2"\nVERIFIER="$3"\ncd "$ROOT"\n${lines.join('\n')}\necho after`, 'x', root, wk, verifier], { encoding: 'utf8' });
    };
    const ok = run(['KERNEL32.dll'], [], ['KERNEL32.dll', 'ws2_32.dll']);
    assert.equal(ok.status, 0, ok.stdout + ok.stderr);
    assert.match(ok.stdout, /^after$/m);
    for (const [hash, hqc, ver, named] of [
      [['libgcc_s_seh-1.dll'], [], [], /addons\/shearhash\.node imports libgcc_s_seh-1\.dll/],
      [[], ['libwinpthread-1.dll'], [], /addons\/shearhqc\.node imports libwinpthread-1\.dll/],
      [[], [], ['libstdc++-6.dll'], /shear-qr-binius-spend\.exe imports libstdc\+\+-6\.dll/],
    ]) {
      const r = run(hash, hqc, ver);
      assert.notEqual(r.status, 0, `${named}: ${r.stdout}${r.stderr}`);
      const all = r.stdout + r.stderr;
      assert.match(r.stderr, named, all);
      assert.equal(all.includes(work), false, all);
      assert.doesNotMatch(all, /homeword|win-build|release-out|^after$/m, all);
    }
    // (No absolute work path is passed at all.)
    for (const l of lines) assert.doesNotMatch(l, /\$\{WORK\}\//, `an absolute work path is passed: ${l}`);
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});

// Round 10 (PA P3-3): static_libgcc printed the compiler's libgcc_eh.a path, and its compiler's
// own path, when the unwinder was missing.
test('static_libgcc_no_path: a missing static unwinder is named by its base name and the compiler\'s, no path', { skip: !posix }, () => {
  const work = scratch();
  try {
    const tc = join(work, 'toolchain', 'bin');
    mkdirSync(tc, { recursive: true });
    const cc = join(tc, 'x86_64-linux-gnu-gcc');
    const run = (said) => {
      writeFileSync(cc, `#!/bin/sh\necho "${said}"\n`, { mode: 0o755 });
      return runSync('bash', ['-c', `set -euo pipefail\n. "$1"\nstatic_libgcc "$2"\necho after`, 'x', join(pack, 'static_libgcc.sh'), join(work, 'out')], { encoding: 'utf8', env: { PATH: process.env.PATH, CC: cc } });
    };
    for (const [said, line] of [
      [join(work, 'toolchain', 'lib', 'gcc', 'libgcc_eh.a'), /^static_libgcc: libgcc_eh\.a is missing \(the compiler x86_64-linux-gnu-gcc names one that is not there\)$/m],
      ['libgcc_eh.a', /^static_libgcc: x86_64-linux-gnu-gcc has no static unwinder \(libgcc_eh\.a\)$/m],
    ]) {
      const r = run(said);
      assert.notEqual(r.status, 0, said);
      const all = r.stdout + r.stderr;
      assert.equal(all.includes(work), false, all);
      assert.doesNotMatch(all, /homeword|toolchain|^after$/m, all);
      assert.match(r.stderr, line, r.stderr);
    }
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});

// Round 10 (PA P3-3): a fetch that failed printed git's own line, which names a local mirror's
// path (BINIUS64_SRC). The script is run from a copy in a scratch folder, so the tree it makes
// beside itself is the scratch folder's, never the checkout's.
test('fetch_binius64_no_path: the Binius64 fetch names no machine path when the fetch fails', { skip: !posix }, () => {
  const work = scratch();
  try {
    const here = join(work, 'spend');
    mkdirSync(here);
    fs.copyFileSync(join(repo, 'crypto/native/qr/binius-spend/fetch-binius64.sh'), join(here, 'fetch-binius64.sh'));
    const mirror = join(work, 'mirrors', 'binius64');
    const r = runSync('sh', [join(here, 'fetch-binius64.sh')], {
      encoding: 'utf8',
      env: { PATH: process.env.PATH, HOME: work, GIT_CONFIG_NOSYSTEM: '1', GIT_TERMINAL_PROMPT: '0', BINIUS64_SRC: mirror },
    });
    assert.notEqual(r.status, 0, r.stdout + r.stderr);
    const all = r.stdout + r.stderr;
    assert.equal(all.includes(work), false, all);
    assert.doesNotMatch(all, /homeword|mirrors|fatal:/, all);
    assert.match(r.stderr, /^binius64: the pin could not be fetched$/m, r.stderr);
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});
