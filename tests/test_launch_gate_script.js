// The launch gate script (scripts/launch_gate.sh) and its lists, read and run with stand-in
// stages: every stage is there, in order; the first red stops it, under `set -e` too; a tree
// that is not clean is refused; it names no folder of a machine and no host address; and its
// lists cannot leave out a test file that `npm test` runs.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

import { root, hostAddressLines, homePathLines } from './host_addresses.js';
import { STAGES, EXCLUDE, excludeRows, stageFiles, trackedFiles, matches } from './launch_gate/gate_lists.js';

const SCRIPT = 'scripts/launch_gate.sh';
const text = readFileSync(join(root, SCRIPT), 'utf8');
const ORDER = ['head', 'verifier', 'native', 'js', 'pool', 'wallet', 'regtest', 'e2e'];

// Source the script, put stand-ins over what `stand` names, run `body`; under `set -e` when asked.
function harness(stand, body, { errexit = false } = {}) {
  const lines = [
    errexit ? 'set -e' : '',
    `source ${JSON.stringify(join(root, SCRIPT))}`,
    ...Object.entries(stand).map(([name, fn]) => `${name}() { ${fn}; }`),
    body,
  ];
  return spawnSync('bash', ['-c', lines.join('\n')], { cwd: root, encoding: 'utf8', timeout: 60_000 });
}

const greenStages = Object.fromEntries(ORDER.map((s) => [`stage_${s}`, `echo "ran ${s}"`]));
// git as a clean tree at one head.
const cleanGit = { git: 'case "$*" in *rev-parse*) echo 1111111111111111111111111111111111111111 ;; *) : ;; esac', gate_settings: 'return 0' };

test('the script is plain bash with LF line ends, and runnable', () => {
  assert.ok(text.startsWith('#!/usr/bin/env bash\n'));
  assert.ok(!text.includes('\r'));
  const mode = spawnSync('git', ['ls-files', '-s', SCRIPT], { cwd: root, encoding: 'utf8', timeout: 60_000 });
  if (mode.stdout !== '') assert.match(mode.stdout, /^100755 /, 'tracked as runnable');
  const syntax = spawnSync('bash', ['-n', join(root, SCRIPT)], { encoding: 'utf8', timeout: 60_000 });
  assert.equal(syntax.status, 0, syntax.stderr);
});

test('every stage is there, in order, and the gate runs them in that order', () => {
  const listed = text.match(/^GATE_STAGES=\(([^)]*)\)$/m);
  assert.ok(listed, 'GATE_STAGES names the stages');
  assert.deepEqual(listed[1].trim().split(/\s+/), ORDER);
  let at = 0;
  for (const s of ORDER) {
    const i = text.indexOf(`\nstage_${s}() {`);
    assert.ok(i > at, `stage_${s} is defined after the stage before it`);
    at = i;
  }
  const r = harness({ ...cleanGit, ...greenStages }, 'gate_main');
  assert.equal(r.status, 0, r.stdout + r.stderr);
  const ran = r.stdout.split('\n').filter((l) => l.startsWith('ran ')).map((l) => l.slice(4));
  assert.deepEqual(ran, ORDER);
  assert.match(r.stdout, /\nLAUNCH_GATE_GREEN head=1111111111111111111111111111111111111111\n$/);
  // What each stage runs: the regtest e2e and this gate's e2e, the wallet suite by its script.
  assert.match(text, /stage_wallet\(\) \{[\s\S]*?bash tool\/wallet_suite\.sh/);
  assert.match(text, /stage_regtest\(\) \{ gate_node_files regtest; \}/);
  assert.match(text, /stage_e2e\(\) \{ gate_node_files e2e && gate_pool_pack_leg; \}/);
  assert.deepEqual(STAGES.regtest, ['crypto/native/qr/binius-spend/regtest_e2e.test.mjs']);
  assert.deepEqual(STAGES.e2e, ['tests/launch_gate/launch_gate_e2e.test.js']);
});

for (const errexit of [false, true]) {
  test(`the first red stage stops the gate${errexit ? ' under set -e' : ''}: nothing after it runs`, () => {
    for (const red of ['head', 'native', 'wallet', 'e2e']) {
      const r = harness({ ...cleanGit, ...greenStages, [`stage_${red}`]: `echo "ran ${red}"; false` }, 'gate_main; echo "after main $?"', { errexit });
      const ran = r.stdout.split('\n').filter((l) => l.startsWith('ran ')).map((l) => l.slice(4));
      assert.deepEqual(ran, ORDER.slice(0, ORDER.indexOf(red) + 1), `${red}: ${r.stdout}`);
      assert.match(r.stdout, new RegExp(`\\nLAUNCH_GATE_RED ${red}\\n`));
      assert.doesNotMatch(r.stdout, /LAUNCH_GATE_GREEN/);
      if (errexit) assert.notEqual(r.status, 0);
      else assert.match(r.stdout, /after main 1\n$/);
    }
    // Run as a program, a red stage ends it non-zero.
    const prog = harness({ ...cleanGit, ...greenStages, stage_js: 'false' }, 'gate_main; exit $?', { errexit });
    assert.equal(prog.status, 1);
  });
}

test('the pool pack leg is skipped, saying so, with no pack; with one it wants a kept pool, then runs held 2, restart, held 2 in order and stops at a red', () => {
  const none = harness({}, 'unset LAUNCH_GATE_POOL_PACK; gate_pool_pack_leg; echo "rc $?"');
  assert.match(none.stdout, /pool pack leg skipped: LAUNCH_GATE_POOL_PACK is not set/);
  assert.match(none.stdout, /rc 0\n$/);
  const body = text.slice(text.indexOf('gate_pool_pack_leg() {'), text.indexOf('\nstage_e2e()'));
  const steps = [...body.matchAll(/scripts\/pool_gate\.sh (keep|held|restart) "\$work"( 2 20)?/g)].map((m) => `${m[1]}${m[2] ?? ''}`);
  assert.deepEqual(steps, ['held 2 20', 'restart', 'held 2 20']);
  const missing = harness({}, 'LAUNCH_GATE_POOL_PACK=/nonexistent-pack-folder gate_pool_pack_leg; echo "rc $?"');
  assert.match(missing.stdout, /LAUNCH_GATE_POOL_PACK names no folder/);
  assert.match(missing.stdout, /rc 1\n$/);
  // A folder that is there and holds no kept pool: red, with the way to keep one, and no call made.
  const empty = mkdtempSync(join(tmpdir(), 'gate-leg-'));
  try {
    const none2 = harness({ bash: 'echo "called $*"' }, `LAUNCH_GATE_POOL_PACK=${JSON.stringify(empty)} gate_pool_pack_leg; echo "rc $?"`);
    assert.match(none2.stdout, /pool pack leg: no pool is kept in the work folder \(scripts\/pool_gate\.sh with --keep starts one\)/);
    assert.doesNotMatch(none2.stdout, /called/);
    assert.match(none2.stdout, /rc 1\n$/);
    // With a kept pool's record the three calls go out in order, and the first red ends the leg.
    writeFileSync(join(empty, 'pool.pid'), '1 1\n');
    const all = harness({ bash: 'echo "called $*"' }, `LAUNCH_GATE_POOL_PACK=${JSON.stringify(empty)} gate_pool_pack_leg; echo "rc $?"`);
    assert.deepEqual(all.stdout.split('\n').filter((l) => l.startsWith('called ')).map((l) => l.replace(empty, 'W')), ['called scripts/pool_gate.sh held W 2 20', 'called scripts/pool_gate.sh restart W', 'called scripts/pool_gate.sh held W 2 20']);
    assert.match(all.stdout, /rc 0\n$/);
    const red = harness({ bash: 'echo "called $*"; case "$*" in *restart*) return 1 ;; esac' }, `LAUNCH_GATE_POOL_PACK=${JSON.stringify(empty)} gate_pool_pack_leg; echo "rc $?"`);
    assert.equal(red.stdout.split('\n').filter((l) => l.startsWith('called ')).length, 2);
    assert.match(red.stdout, /pool pack leg red: restart/);
    assert.match(red.stdout, /rc 1\n$/);
  } finally {
    rmSync(empty, { recursive: true, force: true });
  }
});

// A skeptic's find (C-1): the leg called `pool_gate.sh keep <work>`, a command that script does not
// have, so with a pack named the leg was red at its first step and proved nothing.
test('every call the pool pack leg makes is one scripts/pool_gate.sh takes: none is answered with its usage', { skip: process.platform === 'win32' }, () => {
  const body = text.slice(text.indexOf('gate_pool_pack_leg() {'), text.indexOf('\nstage_e2e()'));
  const calls = [...body.matchAll(/bash scripts\/pool_gate\.sh ([^)]+)\)/g)].map((m) => m[1].trim());
  assert.ok(calls.length >= 3, 'control: the calls were found');
  const work = mkdtempSync(join(tmpdir(), 'gate-leg-'));
  try {
    for (const call of calls) {
      const args = call.split(' ').map((w) => (w === '"$work"' ? work : w));
      const r = spawnSync('bash', [join(root, 'scripts/pool_gate.sh'), ...args], { cwd: root, encoding: 'utf8', timeout: 60_000, env: { PATH: process.env.PATH, HOME: work } });
      const last = JSON.parse(r.stdout.trim().split('\n').pop());
      assert.notEqual(last.reason, 'usage', `pool_gate.sh ${call}`);
      assert.notEqual(r.status, 2, `pool_gate.sh ${call}`);
      // (No pool is kept in this folder: each call says so, by its own step.)
      assert.deepEqual([last.pool_gate, last.step], ['fail', args[0]], `pool_gate.sh ${call}`);
    }
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});

test('C-1275: the files of the waiting order are in the gate: the js stage is red when the Sentinel file is not in its list, or the wallet file is gone or left out of the wallet suite', () => {
  const js = 'sentinel/tests/test_sentinel_wallet_waiting.js';
  const dart = 'test/qr_incoming_waiting_test.dart';
  assert.match(text, /^stage_js\(\) \{ gate_waiting_files && gate_node_files js; \}$/m);
  // A stand-in tree (GATE_ROOT): the wallet file there or not, the wallet suite's exclude list
  // or none; `node` gives the js list.
  const run = ({ list, file = true, exclude = null }) => harness({ node: `printf '%s\\n' ${list.map((x) => JSON.stringify(x)).join(' ')}` }, [
    'r=$(mktemp -d "${TMPDIR:?}/lg-waiting-XXXXXX") || exit 9',
    'mkdir -p "$r/wallet/test"',
    file ? `: > "$r/wallet/${dart}"` : '',
    exclude === null ? '' : `printf '%s\\n' ${exclude.map((x) => JSON.stringify(x)).join(' ')} > "$r/wallet/test/suite_exclude.txt"`,
    'GATE_ROOT=$r gate_waiting_files; rc=$?; rm -rf "$r"; echo "rc $rc"',
  ].join('\n'));
  const green = run({ list: ['a.js', js, 'b.js'], exclude: ['# a note', `# ${dart} (a comment names it)`, 'test/other_test.dart a reason'] });
  assert.match(green.stdout, new RegExp(`LAUNCH_GATE waiting: ${js} and wallet/${dart} are in the gate\\nrc 0\\n$`), green.stdout + green.stderr);
  const noJs = run({ list: ['a.js', `${js}.old`] });
  assert.match(noJs.stdout, new RegExp(`LAUNCH_GATE waiting: ${js} is not in the js stage\\nrc 1\\n$`), noJs.stdout + noJs.stderr);
  const noDart = run({ list: [js], file: false });
  assert.match(noDart.stdout, new RegExp(`LAUNCH_GATE waiting: wallet/${dart} is missing\\nrc 1\\n$`), noDart.stdout + noDart.stderr);
  for (const row of [`${dart} a reason`, `  ${dart}`]) {
    const out = run({ list: [js], exclude: ['# a note', row] });
    assert.match(out.stdout, new RegExp(`LAUNCH_GATE waiting: wallet/${dart} is excluded from the wallet suite\\nrc 1\\n$`), `${row}: ${out.stdout}${out.stderr}`);
  }
  // Red there, the js list is not run; green, it is.
  const stopped = harness({ gate_waiting_files: 'return 1', gate_node_files: 'echo "ran list $1"' }, 'stage_js; echo "rc $?"');
  assert.match(stopped.stdout, /^rc 1\n$/);
  const ran = harness({ gate_waiting_files: 'return 0', gate_node_files: 'echo "ran list $1"' }, 'stage_js; echo "rc $?"');
  assert.match(ran.stdout, /^ran list js\nrc 0\n$/);
  // And in this tree both are in.
  const here = harness({}, 'gate_waiting_files; echo "rc $?"');
  assert.match(here.stdout, /are in the gate\nrc 0\n$/, here.stdout + here.stderr);
  // The order is named among the stages.
  assert.match(text, /C-1275 \(a payment in shows at once, waiting for its block\)/);
});

test('the wallet stage runs flutter test with --no-pub: its packages come once, from the lock file, before the suite, which is run as it is', () => {
  // A stand-in tree with a stand-in wallet suite (it runs `flutter test` by PATH, as
  // tool/wallet_suite.sh does), and a stand-in flutter, named otherwise, that says how it is run.
  const r = harness({}, [
    'r=$(mktemp -d "${TMPDIR:?}/lg-nopub-XXXXXX") || exit 9',
    'mkdir -p "$r/wallet/tool" "$r/bin" "$r/logs"',
    `printf '%s\\n' '#!/usr/bin/env bash' 'echo "real flutter: $*"' > "$r/bin/flutter-pinned"`,
    'chmod +x "$r/bin/flutter-pinned"',
    `printf '%s\\n' 'flutter test -j 1 -r expanded test/a_test.dart' 'flutter --version' > "$r/wallet/tool/wallet_suite.sh"`,
    'GATE_ROOT=$r GATE_LOGS=$r/logs LAUNCH_GATE_FLUTTER=$r/bin/flutter-pinned stage_wallet; rc=$?',
    'echo "rc $rc"',
    'echo "pub: $(cat "$r/logs/wallet-pub-get.log")"',
    // The wrapper is outside the tree, and passes anything but `test` on as it is.
    'ls "$r/wallet"',
    'rm -rf "$r"',
  ].join('\n'));
  const said = r.stdout.split('\n').filter((l) => l.startsWith('real flutter: ') || l.startsWith('LAUNCH_GATE wallet: packages'));
  assert.deepEqual(said, ['LAUNCH_GATE wallet: packages from the lock file (flutter pub get --enforce-lockfile), then flutter test --no-pub', 'real flutter: test --no-pub -j 1 -r expanded test/a_test.dart', 'real flutter: --version'], r.stdout + r.stderr);
  assert.match(r.stdout, /\nrc 0\npub: real flutter: pub get --enforce-lockfile\ntool\n$/, r.stdout + r.stderr);
  // The suite script is not changed for it.
  assert.doesNotMatch(readFileSync(join(root, 'wallet/tool/wallet_suite.sh'), 'utf8'), /--no-pub/);
  // A pub get that fails stops the stage before the suite.
  const red = harness({}, [
    'r=$(mktemp -d "${TMPDIR:?}/lg-nopub-XXXXXX") || exit 9',
    'mkdir -p "$r/wallet/tool" "$r/bin" "$r/logs"',
    `printf '%s\\n' '#!/usr/bin/env bash' 'echo "real flutter: $*"' '[ "$1" != pub ]' > "$r/bin/flutter"`,
    'chmod +x "$r/bin/flutter"',
    `printf '%s\\n' 'echo "suite ran"' > "$r/wallet/tool/wallet_suite.sh"`,
    'GATE_ROOT=$r GATE_LOGS=$r/logs LAUNCH_GATE_FLUTTER=$r/bin/flutter stage_wallet; rc=$?',
    'rm -rf "$r"; echo "rc $rc"',
  ].join('\n'));
  assert.match(red.stdout, /LAUNCH_GATE wallet: flutter pub get --enforce-lockfile is red/);
  assert.doesNotMatch(red.stdout, /suite ran/);
  assert.match(red.stdout, /\nrc 1\n$/);
});

test('wrong settings stop the gate before any stage', () => {
  const r = spawnSync('bash', [join(root, SCRIPT)], { cwd: root, encoding: 'utf8', timeout: 60_000, env: { PATH: process.env.PATH, TMPDIR: process.env.TMPDIR ?? '' } });
  assert.equal(r.status, 1);
  assert.match(r.stdout, /setting QUILL_BINIUS_BIN is not set/);
  assert.match(r.stdout, /\nLAUNCH_GATE_RED settings\n$/);
  assert.doesNotMatch(r.stdout, /stage head start/);
});

test('a tree with a change or an untracked file is refused, and so is a head that moved', () => {
  const { stage_head: _own, ...others } = greenStages;
  // The script's own stage_head, with git saying the tree has a change and an untracked file.
  const dirty = harness({ ...others, gate_settings: 'return 0', git: 'case "$*" in *rev-parse*) echo 2222222222222222222222222222222222222222 ;; *status*) printf " M crypto/qr/ledger.js\\n?? stray.txt\\n" ;; esac' }, 'gate_main');
  assert.equal(dirty.status, 1, dirty.stdout);
  assert.match(dirty.stdout, /LAUNCH_GATE head=2222222222222222222222222222222222222222/);
  assert.match(dirty.stdout, /the tree is not clean: 2 changed or untracked paths/);
  assert.match(dirty.stdout, /\nLAUNCH_GATE_RED head\n$/);
  assert.doesNotMatch(dirty.stdout, /ran /);
  assert.match(text, /git -C "\$GATE_ROOT" status --porcelain --untracked-files=normal/);
  // The same stage on a clean tree passes.
  const clean = harness({ ...others, ...cleanGit }, 'stage_head; echo "head rc $?"');
  assert.match(clean.stdout, /head rc 0\n$/);
  // A stage that leaves the tree changed is red at that stage.
  const after = harness({ ...greenStages, gate_settings: 'return 0', stage_js: 'echo "ran js"; touched=1', git: 'case "$*" in *rev-parse*) echo 3333333333333333333333333333333333333333 ;; *status*) [ "$touched" = 1 ] && echo "?? left.log" ;; esac; return 0' }, 'touched=0; gate_main');
  assert.match(after.stdout, /\nLAUNCH_GATE_RED js\n$/, after.stdout);
  assert.doesNotMatch(after.stdout, /ran pool/);
  // A head that moves during the gate is red.
  const moved = harness({ ...greenStages, gate_settings: 'return 0', stage_native: 'echo "ran native"; heads=4444444444444444444444444444444444444444', git: 'case "$*" in *rev-parse*) echo "$heads" ;; esac; return 0' }, 'heads=3333333333333333333333333333333333333333; gate_main');
  assert.match(moved.stdout, /the head moved/);
  assert.match(moved.stdout, /\nLAUNCH_GATE_RED native\n$/);
});

test('the gate and its files name no folder of a machine and no host address', () => {
  for (const f of [SCRIPT, EXCLUDE, 'tests/launch_gate/gate_lists.js', 'tests/launch_gate/verifier_match.js', 'tests/launch_gate/stack.js', 'tests/launch_gate/wallet_layer.js', 'tests/launch_gate/rule.js', 'tests/launch_gate/launch_gate_e2e.test.js', 'wallet/e2e/launch_gate_wallet_test.dart']) {
    const body = readFileSync(join(root, f), 'utf8');
    assert.deepEqual(hostAddressLines(body), [], `${f}: no host address`);
    assert.deepEqual(homePathLines(body), [], `${f}: no home folder`);
    assert.doesNotMatch(body, /(^|[\s"'=:(])\/(root|home|Users|opt|srv|mnt|var|tmp)\//m, `${f}: no folder of a machine`);
    const dotted = body.replaceAll('127.0.0.1', '').match(/\b(?:[0-9]{1,3}\.){3}[0-9]{1,3}\b/);
    assert.equal(dotted, null, `${f}: no address but loopback`);
  }
});

test('the exclude rows name tracked files and give reasons', () => {
  const tracked = new Set(trackedFiles());
  const rows = excludeRows();
  for (const r of rows) {
    assert.ok(tracked.has(r.file) && existsSync(join(root, r.file)), `${EXCLUDE} names ${r.file}, which is not a tracked file`);
    assert.ok(r.reason.length >= 20, `${EXCLUDE}: the row for ${r.file} gives a reason`);
  }
  assert.equal(new Set(rows.map((r) => r.file)).size, rows.length, 'one row for each file');
});

test('every file npm test names is in a stage of the gate or left out by a row; no file is in two stages', () => {
  const pkg = JSON.parse(readFileSync(join(root, 'package.json'), 'utf8'));
  const globs = pkg.scripts.test.split(' ').filter((w) => /\.(m?js)$/.test(w) && w.includes('/'));
  assert.ok(globs.length >= 8, 'npm test names its file patterns');
  const files = trackedFiles();
  const named = files.filter((f) => globs.some((g) => matches(g, f)));
  const rows = excludeRows();
  const out = new Set(rows.map((r) => r.file));
  const seen = new Map();
  for (const s of Object.keys(STAGES)) {
    for (const f of stageFiles(s, { files, rows })) {
      assert.ok(!seen.has(f), `${f} is in stage ${seen.get(f)} and stage ${s}`);
      seen.set(f, s);
    }
  }
  const missing = named.filter((f) => !seen.has(f) && !out.has(f));
  assert.deepEqual(missing, [], 'files npm test runs that the gate would not');
  // The end-to-end runs are in their own stages, not in the JS list.
  assert.equal(seen.get('crypto/native/qr/binius-spend/regtest_e2e.test.mjs'), 'regtest');
  assert.equal(seen.get('tests/launch_gate/launch_gate_e2e.test.js'), 'e2e');
  assert.equal(seen.get('tests/test_launch_gate_script.js'), 'js');
  // An excluded row is never run.
  for (const f of out) assert.ok(!seen.has(f), `${f} is excluded and still in a stage`);
});
