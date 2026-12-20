// The test files each stage of the launch gate (scripts/launch_gate.sh) runs, worked out from the
// tree at the moment it runs: the tracked files that match the stage's patterns, less the rows of
// scripts/launch_gate_exclude.txt, in C sort order. A list kept by hand goes stale as tests are
// added; this one cannot, and tests/test_launch_gate_script.js checks that every file `npm test`
// names is in a stage or excluded with a reason.
//
//   node tests/launch_gate/gate_lists.js <stage>     one file per line
import { spawnSync } from 'node:child_process';
import { existsSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

export const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..', '..');
export const EXCLUDE = 'scripts/launch_gate_exclude.txt';

// Each stage's patterns: `*` is any run of characters but `/`.
export const STAGES = Object.freeze({
  // The JS suite: the chain's code, the Sentinel node, the repo's own checks, the site.
  js: [
    'crypto/native/qr/binius-spend/circuit.test.mjs',
    'crypto/*.test.js',
    'sentinel/tests/test_*.js',
    'tests/test_*.js',
    'tests/forbid_privacy_regressions.js',
    'site/tests/test_*.js',
  ],
  // The pool and ShearK-Miner.
  pool: [
    'pool/tests/*.test.js',
    'pool/tests/test_*.js',
    'sheark-miner/tests/*.test.js',
    'sheark-miner/tests/test_*.js',
  ],
  // The end-to-end run of the chain with the real prover, in a stage of its own.
  regtest: ['crypto/native/qr/binius-spend/regtest_e2e.test.mjs'],
  // This gate's own end-to-end test.
  e2e: ['tests/launch_gate/launch_gate_e2e.test.js'],
});

const patternOf = (glob) => new RegExp(`^${glob.split('*').map((p) => p.replace(/[.+?^${}()|[\]\\]/g, '\\$&')).join('[^/]*')}$`);
export const matches = (glob, file) => patternOf(glob).test(file);

// The tree's files: tracked, and any new file git does not ignore (the gate refuses a tree with
// one, so at the gate they are the tracked files).
export function trackedFiles(root = ROOT) {
  const r = spawnSync('git', ['ls-files', '-z', '--cached', '--others', '--exclude-standard'], { cwd: root, encoding: 'utf8', timeout: 60_000, maxBuffer: 64 * 1024 * 1024 });
  if (r.status !== 0) throw new Error(`git ls-files: ${r.stderr || r.error?.message}`);
  return [...new Set(r.stdout.split('\0').filter(Boolean))];
}

// The rows of the exclude file: { file, reason }. A row is `<path> <reason>`; # starts a note.
export function excludeRows(root = ROOT) {
  const path = join(root, EXCLUDE);
  if (!existsSync(path)) return [];
  const rows = [];
  for (const raw of readFileSync(path, 'utf8').split('\n')) {
    const line = raw.trim();
    if (line === '' || line.startsWith('#')) continue;
    const at = line.indexOf(' ');
    rows.push({ file: at < 0 ? line : line.slice(0, at), reason: at < 0 ? '' : line.slice(at + 1).trim() });
  }
  return rows;
}

const cSort = (a, b) => (Buffer.compare(Buffer.from(a), Buffer.from(b)));

export function stageFiles(stage, { files = trackedFiles(), rows = excludeRows() } = {}) {
  const globs = STAGES[stage];
  if (globs === undefined) throw new Error(`no stage ${stage}: one of ${Object.keys(STAGES).join(', ')}`);
  const out = new Set(rows.map((r) => r.file));
  return files.filter((f) => !out.has(f) && globs.some((g) => matches(g, f))).sort(cSort);
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) {
  const rows = excludeRows();
  const bad = rows.filter((r) => r.reason === '' || !existsSync(join(ROOT, r.file)));
  if (bad.length > 0) {
    for (const r of bad) console.error(`${EXCLUDE}: the row for ${r.file} ${r.reason === '' ? 'has no reason' : 'names no file'}`);
    process.exitCode = 1;
  } else {
    const list = stageFiles(process.argv[2], { rows });
    if (list.length === 0) {
      console.error(`stage ${process.argv[2]} has no files`);
      process.exitCode = 1;
    } else {
      process.stdout.write(`${list.join('\n')}\n`);
    }
  }
}
