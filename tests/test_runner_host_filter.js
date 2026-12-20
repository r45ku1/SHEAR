/**
 * Round 46 (FUX P3-3, P3-4): the device and desktop runners print ssh, scp and drive-log lines
 * into run reports that are quoted in logs and PR bodies. Those lines name hosts by address
 * ("Connection closed by <addr> port 22"). The c1120 Android walk runner printed its scp and
 * ssh errors unfiltered, and the filter itself (three copies) had no test.
 *
 * There is no PowerShell on the test host, so the patterns are read out of the one shared
 * filter (wallet/integration_test/run_host_filter.ps1) and applied here with the same flags
 * PowerShell's -replace uses (case-insensitive, every match). This file holds no pattern of
 * the filter itself. Then every runner is checked to use that file, to define no copy of its
 * own, and to capture what each ssh or scp call says (2>&1) so it reaches the filter instead
 * of the console.
 *
 * r46c FUX P3-2: the runners printed the drive-log lines they pick out (FAIL, NOTE, summary and
 * step lines) as they came; a step that threw names the node it could not reach by address.
 * r46c FUX P3-3: the filter hid addresses only. A failed scp or git fetch names the operator's
 * remote folder, and a report quoted in logs must carry no machine path.
 *
 * r46d:
 *  - PA46d-2 / PSA46d-H1 / FUX46d P3-4: the path rules stopped at a space in a folder name and
 *    left a share path and a file URL whole; the old catch-all looked for a drive letter, which
 *    the filter had already taken, so it could not see a leaked tail.
 *  - PA46d-3 / PSA46d-H2 / FUX46d P3-2: the runners' own lines printed operator-given paths
 *    (-ShotDir, -Flutter) and other values past the filter.
 *  - FUX46d P3-3: the Linux runners printed the whole flutter output with no filter and were
 *    not in this test. Every run_*.ps1 and run_*.sh in the folder is now found and checked.
 *  - PA NIT-1: a failure names the line as it is in the file (comment lines are blanked, not
 *    dropped, before lines are counted).
 *
 * r46e:
 *  - CA P3-1 / PA46e-2 / PSA46e-H1 / FUX46e P3-2: an error nothing handled ended a PowerShell
 *    runner with PowerShell's own error view (the message, which may name a path, and "At <full
 *    script path>:<line>"), past the filter; a native command's unredirected stderr went
 *    straight to the console; in the shell runners mkdir's errors and bash's own "<script
 *    path>: line N" lines went to stderr as they came.
 *  - PA46e-3: a path glued to a compiler flag (-I/a/b) was left whole, and a path ending in a
 *    separator kept its last folder.
 *  - PSA46e-H2: a share written with forward slashes (//server/share/x.git) was left whole.
 *  - FUX46e P3-1 / PSA46e-3: nothing ran run_host_filter.sh; it was only read as text. It is now
 *    run with bash on every sample line and compared with the JavaScript reading of the rules.
 *    The Linux walk runner is run too, in a folder of its own with stand-in tools.
 *  - FUX N-1: the Linux walk turned every exit code into 6 when the filter failed.
 *  - A URL of a scheme other than http(s) (ssh://host/srv/..., git://, rsync://) kept the host's
 *    folders; a parameter typed [int] or [switch] was refused by PowerShell itself, in its own
 *    error view, before the runner's trap existed.
 *
 * r46f:
 *  - PA46f-3 / CA46f-2: ANY declared parameter given no value ("-Serial" as the last word,
 *    typed or not) is refused by PowerShell's binder before the script's first statement, in
 *    its own error view, with the script's full path (the account name in it). No trap can
 *    see that. A runner declares no parameters: its options are read from $args by
 *    Read-RunnerOptions (run_host_filter.ps1) after the trap is set.
 *  - PSA46f-H1: node/tests/e2e/windows/run_money_flow_windows_node.ps1 was outside the folder
 *    this test read: node --test wrote straight to the console, no filter, no trap, typed
 *    parameters. Runners are now found in the whole repo (every run_*.ps1 and run_*.sh outside
 *    node_modules and build folders), and each is held to the same rules.
 *
 * A host NAME inside a URL (https://example.org/...) is left as it is, by design: the filter
 * covers addresses, machine paths and secrets, and a name is hidden only before "port".
 */
import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
// The folder of the shared filter, repo-relative, and on this machine.
const HOME = 'wallet/integration_test';
const dir = path.join(root, ...HOME.split('/'));
const FILTER = path.join(dir, 'run_host_filter.ps1');
const SH_FILTER = 'run_host_filter.sh';
// r46f PSA46f-H1: every runner in the REPO, found by name (run_*.ps1, run_*.sh), so a new one
// anywhere is checked without a list to update. The walk reads the folders as they are on disk
// (a file not yet committed is found too) and leaves out what is not source: dot folders,
// node_modules, build output (build*, target, dist*, out, ephemeral, scratch), and the
// Binius64 tree crypto/native/qr/binius-spend/fetch-binius64.sh fetches for the build
// (binius64-s128, ignored by git: someone else's code, not ours). A runner is named by its
// repo-relative path with forward slashes. The filter files themselves (run_host_filter.*)
// are not runners.
const NOT_SOURCE = /^(?:\..*|node_modules|build(?:-.*)?|target|dist(?:-.*)?|out|ephemeral|scratch|__pycache__|binius64-s128)$/;
function findRunners(at = '') {
  const found = [];
  for (const e of fs.readdirSync(path.join(root, ...at.split('/').filter(Boolean)), { withFileTypes: true })) {
    const rel = at ? `${at}/${e.name}` : e.name;
    if (e.isDirectory()) {
      if (!NOT_SOURCE.test(e.name)) found.push(...findRunners(rel));
    } else if (e.isFile() && /^run_.+\.(ps1|sh)$/.test(e.name) && !/^run_host_filter\./.test(e.name)) {
      found.push(rel);
    }
  }
  return found;
}
const FOUND = findRunners().sort();
const PS_RUNNERS = FOUND.filter((f) => f.endsWith('.ps1'));
const SH_RUNNERS = FOUND.filter((f) => f.endsWith('.sh'));
const MODULES = ['money_flow_android_tunnel.ps1'];
const WALK_PS = `${HOME}/run_c1120_android_walk.ps1`;
const ANDROID_PS = `${HOME}/run_money_flow_android.ps1`;
const WINDOWS_PS = `${HOME}/run_money_flow_windows.ps1`;
const NODE_LEG_PS = 'node/tests/e2e/windows/run_money_flow_windows_node.ps1';

/** [f] on this machine: a runner by its repo-relative path, a filter or module file by its name in HOME. */
const fileOf = (f) => path.join(root, ...(f.includes('/') ? f : `${HOME}/${f}`).split('/'));
const baseOf = (f) => f.slice(f.lastIndexOf('/') + 1);
/** The filter as the PowerShell runner [f] must name it: by a path relative to its own folder. */
const filterFrom = (f) => {
  const up = path.posix.relative(path.posix.dirname(f), HOME);
  return `${up ? `${up}/` : ''}run_host_filter.ps1`.split('/').join('\\');
};

/** The lines of [f] with their true file line numbers; a comment line is kept as an empty line. */
const numbered = (f) =>
  fs.readFileSync(fileOf(f), 'utf8')
    .split(/\r?\n/)
    .map((l, i) => ({ l: l.trimStart().startsWith('#') ? '' : l, n: i + 1 }));

const code = (f) => numbered(f).map(({ l }) => l).join('\n');

/** The body of `function <name>(...) { ... }` in [src], by brace count. */
function functionBody(src, name) {
  const at = src.search(new RegExp(`^function ${name}\\b`, 'm'));
  assert.ok(at >= 0, `function ${name} not found`);
  let i = src.indexOf('{', src.indexOf(')', at));
  let depth = 0;
  for (let j = i; j < src.length; j++) {
    if (src[j] === '{') depth++;
    else if (src[j] === '}' && --depth === 0) return src.slice(i + 1, j);
  }
  throw new Error(`function ${name} has no end`);
}

/** The -replace rules of Hide-HostAddress, in order, as written in the .ps1 and as JavaScript. */
function hideSteps() {
  const body = functionBody(code('run_host_filter.ps1'), 'Hide-HostAddress');
  const steps = [...body.matchAll(/-replace\s+'((?:[^']|'')*)',\s*'((?:[^']|'')*)'/g)].map((m) => ({
    src: m[1],
    to: m[2],
    re: new RegExp(m[1].replace(/''/g, "'"), 'gi'),
    out: m[2].replace(/''/g, "'"),
  }));
  assert.ok(steps.length >= 3, 'the filter hides a named host, IPv4 and IPv6');
  assert.equal(steps.length, (body.match(/-replace\b/g) || []).length, 'every -replace of the filter is read here');
  return steps;
}

/** [steps] as PowerShell runs them: each -replace in order, case-insensitive, global. */
const apply = (steps) => (s) => steps.reduce((t, { re, out }) => t.replace(re, out), s);
const hideHostAddress = () => apply(hideSteps());

// What an address looks like to the reader of a report (documentation ranges used as samples).
const IPV4 = /\b\d{1,3}(\.\d{1,3}){3}\b/;
const IPV6 = /\b[0-9a-f]{1,4}(:[0-9a-f]{0,4}){2,7}\b/i;

// Sample folders only; no real machine path. Each row: the line, the line as the report must
// show it, and the folder names of its paths (none may stay in front of a separator).
const R = String.raw;
// r46c FUX P3-3: paths whose folder names are single words.
const PLAIN_PATHS = [
  ['scp: /srv/build/libs/libsodium.so: No such file or directory',
    'scp: <path>/libsodium.so: No such file or directory', ['srv', 'build', 'libs']],
  ["fatal: '/srv/build/repo.git' does not appear to be a git repository",
    "fatal: '<path>/repo.git' does not appear to be a git repository", ['srv', 'build']],
  ['alias:/srv/build/libs/libshear_admit.so: Permission denied',
    'alias:<path>/libshear_admit.so: Permission denied', ['srv', 'build', 'libs']],
  ['cp: cannot stat ~/work/out/app.apk', 'cp: cannot stat <path>/app.apk', ['work', 'out']],
  [R`CMake Error at D:\work\wallet\windows\CMakeLists.txt:12 (message):`,
    R`CMake Error at <path>\CMakeLists.txt:12 (message):`, ['work', 'wallet', 'windows']],
  ['scp: /home/user/build/libs/libsodium.so: No such file or directory (from 192.0.2.44)',
    'scp: <path>/libsodium.so: No such file or directory (from <host>)', ['home', 'user', 'build', 'libs']],
  ['rsync: change_dir "/var/tmp/run-7/libs" failed: No such file or directory (2)',
    'rsync: change_dir "<path>/libs" failed: No such file or directory (2)', ['var', 'tmp', 'run-7']],
  ['error: could not lock config file /srv/build/repo/.git/config: Permission denied',
    'error: could not lock config file <path>/config: Permission denied', ['srv', 'build', 'repo', '.git']],
  [R`C1120_WALK FAIL open: threw (PathNotFoundException: Cannot open file, path = 'C:\Users\tester\wallets\a.json')`,
    R`C1120_WALK FAIL open: threw (PathNotFoundException: Cannot open file, path = '<path>\a.json')`,
    ['Users', 'tester', 'wallets']],
  // Two paths on one line stay two; the words between them stay.
  ['cp /srv/a/x.txt to /srv/b/y.txt', 'cp <path>/x.txt to <path>/y.txt', ['srv', 'a', 'b']],
  [R`copy C:\work\a\x.txt to D:\work\b\y.txt`, R`copy <path>\x.txt to <path>\y.txt`, ['work', 'a', 'b']],
  ["'/srv/a/b.git' or '/srv/c/d.git'", "'<path>/b.git' or '<path>/d.git'", ['srv', 'a', 'c']],
  ['open /srv/build/a.txt failed, 3 inputs / 4 outputs', 'open <path>/a.txt failed, 3 inputs / 4 outputs', ['srv', 'build']],
];
// r46d PA46d-2 / PSA46d-H1 / FUX46d P3-4: a folder name with a space.
const SPACE_PATHS = [
  [R`C1120_WALK FAIL open: threw (PathNotFoundException: Cannot open file, path = 'C:\Users\Tester Two\wallets\a.json')`,
    R`C1120_WALK FAIL open: threw (PathNotFoundException: Cannot open file, path = '<path>\a.json')`,
    ['Users', 'Tester Two', 'Two', 'wallets']],
  ['scp: /home/tester two/build/libs/libsodium.so: No such file or directory',
    'scp: <path>/libsodium.so: No such file or directory', ['home', 'tester two', 'two', 'build', 'libs']],
  [R`CMake Error at C:\Program Files (x86)\Android\Sdk\CMakeLists.txt:12 (message):`,
    R`CMake Error at <path>\CMakeLists.txt:12 (message):`, ['Program Files (x86)', '(x86)', 'Android', 'Sdk']],
  [R`C1120_ANDROID screenshots 12 in C:\Users\Tester Two\walk shots`,
    R`C1120_ANDROID screenshots 12 in <path>\walk shots`, ['Users', 'Tester Two', 'Two']],
  [R`MONEY_FLOW_WINDOWS step 6 (not run): C:\Users\Tester Two\sdk\bin\flutter.bat drive --profile -d windows (mode bare)`,
    R`MONEY_FLOW_WINDOWS step 6 (not run): <path>\flutter.bat drive --profile -d windows (mode bare)`,
    ['Users', 'Tester Two', 'Two', 'sdk', 'bin']],
];
// r46d: a share path names a server; the old rules knew no such form.
const SHARE_PATHS = [
  [R`copy failed: \\buildhost\share\out\app.apk`, R`copy failed: <path>\app.apk`, ['buildhost', 'share', 'out']],
  [R`copy failed: \\build host\the share\out\app.apk (2 files)`, R`copy failed: <path>\app.apk (2 files)`,
    ['build host', 'host', 'the share', 'share', 'out']],
];
// r46d: a file URL (a Dart stack frame).
const FILE_URLS = [
  ['#0 main (file:///home/user/src/main.dart:12:3)', '#0 main (file://<path>/main.dart:12:3)', ['home', 'user', 'src']],
];
// r46d: a drive path with forward slashes (CMake writes them) or with doubled backslashes (JSON).
const DRIVE_FORMS = [
  ['CMake Error at C:/work/wallet/windows/CMakeLists.txt:12 (message):',
    'CMake Error at <path>/CMakeLists.txt:12 (message):', ['work', 'wallet', 'windows']],
  [R`{"path":"C:\\Users\\tester\\a.json"}`, R`{"path":"<path>\a.json"}`, ['Users', 'tester']],
];
// r46e PA46e-3: a path glued to a compiler or linker flag (ninja's FAILED line, which flutter
// prints whole and the Linux runners pipe whole; cl and clang on Windows). The flag stays.
const FLAG_PATHS = [
  ['FAILED: c++ -I/home/user/src/linux/flutter/ephemeral -c a.cc', 'FAILED: c++ -I<path>/ephemeral -c a.cc',
    ['home', 'user', 'src', 'linux', 'flutter']],
  ['/usr/bin/ld: cannot find -lsodium: searched -L/home/user/build/libs',
    '<path>/ld: cannot find -lsodium: searched -L<path>/libs', ['usr', 'bin', 'home', 'user', 'build']],
  // Two flags on one line stay two.
  ['c++ -I/home/user/inc -L/home/user/libs/x.a -c a.cc', 'c++ -I<path>/inc -L<path>/x.a -c a.cc', ['home', 'user', 'libs']],
  [R`cl /nologo /IC:\Users\tester\inc\x.h`, R`cl /nologo /I<path>\x.h`, ['Users', 'tester', 'inc']],
  [R`clang -IC:\Users\tester\inc\x.h -IC:/Users/tester/inc2/y.h -c a.cc`, R`clang -I<path>\x.h -I<path>/y.h -c a.cc`,
    ['Users', 'tester', 'inc', 'inc2']],
  // The = and : forms of the same lines (hidden before r46e too; kept so they stay so).
  ['ld: --sysroot=/home/user/sdk/root', 'ld: --sysroot=<path>/root', ['home', 'user', 'sdk']],
  ['a.o:/home/user/src/a.cc:12: undefined reference to main', 'a.o:<path>/a.cc:12: undefined reference to main',
    ['home', 'user', 'src']],
];
// r46e PA46e-3: a path that ends in a separator is all folders: none of them stays.
const FOLDER_PATHS = [
  ['cd: /home/user/', 'cd: <path>/', ['home', 'user']],
  ['cd: /home/user/: No such file or directory', 'cd: <path>/: No such file or directory', ['home', 'user']],
  [R`dir C:\Users\tester\ not found`, R`dir <path>\ not found`, ['Users', 'tester']],
  [R`{"dir":"C:\\Users\\tester\\"}`, R`{"dir":"<path>\"}`, ['Users', 'tester']],
  [R`copy failed: \\buildhost\share\out\ `.trimEnd(), R`copy failed: <path>\ `.trimEnd(), ['buildhost', 'share', 'out']],
];
// r46e PSA46e-H2: a share written with forward slashes, as git for Windows prints a UNC remote.
const SLASH_SHARES = [
  ["fatal: '//buildhost/share/repo.git' does not appear to be a git repository",
    "fatal: '<path>/repo.git' does not appear to be a git repository", ['buildhost', 'share']],
  ['c++ -I//buildhost/share/inc/x.h -c a.cc', 'c++ -I<path>/x.h -c a.cc', ['buildhost', 'share', 'inc']],
];
// r46e: a URL of any scheme but http, https and file names a folder on the host. The scheme
// and host part stay (an address in it is <host> by then), the folders go, as for
// user@host:/a/b (the last row, hidden before too). "ssh://user@<host>/srv/build/repo.git"
// kept /srv/build/, the "/" coming after a word character or ">".
const SCHEME_URLS = [
  ['git clone ssh://git@example.org/team/src/repo.git', 'git clone ssh://git@example.org<path>/repo.git', ['team', 'src']],
  ["fatal: 'ssh://user@203.0.113.7/srv/build/repo.git' does not appear to be a git repository",
    "fatal: 'ssh://user@<host><path>/repo.git' does not appear to be a git repository", ['srv', 'build']],
  ['ssh://user@203.0.113.7:2222/srv/build/repo.git: Connection refused', 'ssh://user@<host>:2222<path>/repo.git: Connection refused',
    ['srv', 'build']],
  ['fatal: unable to connect to git://buildhost/srv/git/repo.git', 'fatal: unable to connect to git://buildhost<path>/repo.git',
    ['srv', 'git']],
  ['rsync://buildhost/srv/out/libs/ failed', 'rsync://buildhost<path>/ failed', ['srv', 'out', 'libs']],
  ['git+ssh://git@example.org/srv/git/repo.git', 'git+ssh://git@example.org<path>/repo.git', ['srv', 'git']],
  ['scp: user@203.0.113.7:/srv/build/libs/libsodium.so: No such file', 'scp: user@<host>:<path>/libsodium.so: No such file',
    ['srv', 'build', 'libs']],
];
// r46e: a tool's own words around a quoted path stay, in both quote styles GNU coreutils
// prints: typographic quotes (U+2018, U+2019) in a UTF-8 locale, plain ' in the C locale.
// (Written by code point, so this file stays plain ASCII.)
const LQ = String.fromCharCode(0x2018);
const RQ = String.fromCharCode(0x2019);
const QUOTED_PATHS = [
  [`mkdir: cannot create directory ${LQ}/home/user/shots/a${RQ}: Not a directory`,
    `mkdir: cannot create directory ${LQ}<path>/a${RQ}: Not a directory`, ['home', 'user', 'shots']],
  ["mkdir: cannot create directory '/home/user/shots/a': Not a directory",
    "mkdir: cannot create directory '<path>/a': Not a directory", ['home', 'user', 'shots']],
];
const PATH_CASES = [...PLAIN_PATHS, ...SPACE_PATHS, ...SHARE_PATHS, ...FILE_URLS, ...DRIVE_FORMS,
  ...FLAG_PATHS, ...FOLDER_PATHS, ...SLASH_SHARES, ...SCHEME_URLS, ...QUOTED_PATHS];

// What ssh and scp print: each line names a host, by address or (before "port") by name.
const ADDRESS_LINES = [
  'ssh: connect to host 203.0.113.7 port 22: Connection timed out',
  'Connection closed by 198.51.100.9 port 22',
  'Connection reset by 2001:db8::5 port 22',
  'ssh: connect to host 2001:DB8:0:1::9 port 2222: Network is unreachable',
  'kex_exchange_identification: Connection closed by remote host pool.example.net port 22',
  'scp: /home/user/build/libs/libsodium.so: No such file or directory (from 192.0.2.44)',
  'Warning: Permanently added 203.0.113.250 (ED25519) to the list of known hosts.',
];
// Not machine paths, and no address: a wallet API route, a URL, a repo-relative file, a count,
// a runner's own words, and what the filter itself wrote (a line may pass through it twice).
const SAME_LINES = [
  'copy failed: Permission denied (publickey).',
  'Flutter 3.44.6 on Gradle 8.7',
  'MONEY_FLOW send POST /api/wallet/send answered 200',
  'see https://example.org/docs/run for the steps',
  'wallet/integration_test/money_flow_test.dart: 12/27 passed',
  'flow send: 3 inputs / 4 outputs',
  'MONEY_FLOW_WINDOWS step 5: the node answers /stats through the tunnel',
  'MONEY_FLOW_ANDROID step 7: APK holds lib/arm64-v8a/libsodium.so (120 bytes)',
  R`MONEY_FLOW_ANDROID REFUSED: gradle build failed (rc 1; wallet\build\money-flow-android\gradle.log)`,
  R`http://<host>/docs/run and <path>/x.txt and <path>\y.txt`,
  // r46e: flags with no path glued to them, and a relative path after one.
  'flutter drive --no-pub --profile -d linux --driver=test_driver/integration_test.dart --target=integration_test/money_flow_gui_test.dart',
  'gradlew app:assembleProfile -Ptarget=integration_test/money_flow_gui_test.dart -x buildShearAdmitSo',
  'package:shear_wallet/src/ledger.dart 12:3  main',
  // r46e: URL and remote forms that keep their path. An http(s) URL keeps its route (a web
  // route is not a machine folder; its two slashes are not a share). A remote path with no
  // leading slash is relative, as wallet/integration_test/x.dart is. One file name is no folder.
  'GET https://example.org/api/wallet/send answered 200',
  'git@example.org:team/repo.git',
  'git clone ssh://git@example.org/repo.git',
  // r46f PSA46f-H1: the node leg's own lines go through the filter now and stay readable.
  'start: node --test --test-concurrency=1 --test-reporter=spec node/tests/real_path/money_flow_regtest.js (MONEY_FLOW_MODE=solo, cap 4 h, floor 1536 MB)',
  'prereq present: crypto/native/admit/target/.../release/shear_admit.dll',
  'run time: 754 s',
  'peak memory used: 9000 MB of 16000 MB; lowest free: 7000 MB (floor 1536 MB)',
  'MONEY_FLOW_WINDOWS_NODE REFUSED: -MaxHours needs a value',
];
// r46f PSA46f-H1: what node --test prints for a failing test on Windows: a stack frame that
// names the test file by a file URL or by its drive path, the account name in both.
const NODE_STACK = [
  ['    at TestContext.<anonymous> (file:///C:/Users/tester/work tree/node/tests/real_path/money_flow_regtest.js:12:5)',
    '    at TestContext.<anonymous> (file:///C:<path>/money_flow_regtest.js:12:5)', ['Users', 'tester', 'work tree', 'tree', 'node', 'tests', 'real_path']],
  [R`    at run (C:\Users\tester\tree\node\tests\real_path\money_flow_regtest.js:12:5)`,
    R`    at run (<path>\money_flow_regtest.js:12:5)`, ['Users', 'tester', 'tree', 'node', 'tests', 'real_path']],
];
// r46e PSA46e-H2: a URL keeps its scheme and route; an address in it is hidden by the host rule.
const URL_LINES = [
  ["fatal: unable to access 'https://203.0.113.7/team/repo.git/': Failed to connect",
    "fatal: unable to access 'https://<host>/team/repo.git/': Failed to connect"],
  ['GET http://198.51.100.9:8080/stats answered 200', 'GET http://<host>:8080/stats answered 200'],
  ['see https://example.org/docs/run for the steps', 'see https://example.org/docs/run for the steps'],
];

/** What of a path [out] still shows: nothing, when the folder part is hidden whole. */
function pathLeaks(out, folders) {
  const left = [];
  for (const name of folders) {
    if (out.includes(`${name}/`) || out.includes(`${name}\\`)) left.push(`the folder "${name}"`);
  }
  // No drive letter is needed for these: they look at what stands after <path>.
  if (/<path>[\\/][^\\/<]*[\\/](?=\S)/.test(out)) left.push('folders after <path>');
  // r46e: and a last folder kept in front of a path's closing separator ("<path>/jo/").
  if (/<path>[\\/][^\\/<\s]+[\\/](?!\S)/.test(out)) left.push('a last folder after <path>');
  if (/(^|[^\w\\])[a-z]:[\\/]/i.test(out)) left.push('a drive letter');
  if (/\\\\/.test(out)) left.push('a share or doubled-backslash prefix');
  return left;
}

/** A PowerShell command's first argument as written: fixed words ('...', or "..." with no $), or a value. */
function carriesValue(arg) {
  const a = arg.trimStart();
  if (a.startsWith("'")) {
    let j = 1;
    while (j < a.length && (a[j] !== "'" || a[j + 1] === "'")) j += a[j] === "'" ? 2 : 1;
    return /^\s*\+/.test(a.slice(j + 1));
  }
  if (a.startsWith('"')) {
    let j = 1;
    while (j < a.length && a[j] !== '"') j += a[j] === '`' ? 2 : 1;
    return a.slice(1, j).includes('$');
  }
  return true;
}

/**
 * Every line of the PowerShell runner [f] that prints a value past the filter. A runner prints
 * through Write-Output / Write-Host, directly or in a one-line function of its own (Write-Step,
 * Stop-Run, Stop-Walk). Such a function must pass its text through Hide-HostAddress; a direct
 * print that carries a value must be `Write-Output (Hide-HostAddress "...")`. Fixed words need
 * no filter.
 * r46f: the node leg prints with [Console]::Out.WriteLine( (its functions return values, so
 * they cannot write to the pipeline). That call is a print like the two cmdlets, in a function
 * of the runner's own (Say) or directly; the console's error stream is held to the same rule.
 */
const PS_PRINT = /(?:\bWrite-(?:Output|Host)\s+|\[Console\]::(?:Out|Error)\.Write(?:Line)?\()/g;
function psPrintFaults(f) {
  const lines = numbered(f);
  const SINK = /^function\s+([\w-]+)\(\[string\]\$(\w+)[^)]*\)\s*\{(.*)\}\s*$/;
  const sinks = new Map();
  for (const { l } of lines) {
    const m = l.match(SINK);
    if (!m || !new RegExp(PS_PRINT.source).test(m[3])) continue;
    const uses = (m[3].match(new RegExp(`\\$${m[2]}\\b`, 'g')) || []).length;
    const hidden = (m[3].match(new RegExp(`Hide-HostAddress\\s+\\$${m[2]}\\b`, 'g')) || []).length;
    sinks.set(m[1], uses >= 1 && uses === hidden);
  }
  const faults = [];
  let checked = 0;
  for (const { l, n } of lines) {
    const def = l.match(SINK);
    if (def && sinks.has(def[1])) {
      checked++;
      if (!sinks.get(def[1])) faults.push(`${f}:${n} ${def[1]} prints its text as it came`);
      continue;
    }
    for (const m of l.matchAll(PS_PRINT)) {
      const arg = l.slice(m.index + m[0].length);
      if (!carriesValue(arg)) continue;
      checked++;
      if (!/^\(Hide-HostAddress\s+"/.test(arg)) faults.push(`${f}:${n} prints a value past the filter: ${l.trim()}`);
    }
    for (const [name, filtered] of sinks) {
      for (const m of l.matchAll(new RegExp(`(?<![\\w-])${name}\\s+`, 'g'))) {
        if (!carriesValue(l.slice(m.index + m[0].length))) continue;
        checked++;
        if (!filtered) faults.push(`${f}:${n} prints a value past the filter (${name}): ${l.trim()}`);
      }
    }
  }
  return { faults, checked, sinks };
}

/** [s] with each $( ... ) group as `$S`, so what a substitution runs is not read as the line's own words. */
function flattenSubst(s) {
  let out = '';
  for (let i = 0; i < s.length; i++) {
    if (s[i] === '$' && s[i + 1] === '(') {
      let depth = 0;
      let j = i + 1;
      for (; j < s.length; j++) {
        if (s[j] === '(') depth++;
        else if (s[j] === ')' && --depth === 0) break;
      }
      out += '$S';
      i = j;
    } else {
      out += s[i];
    }
  }
  return out;
}

/** [rest] up to the first `;` outside quotes: one shell command with its redirects and pipe. */
function shCommand(rest) {
  let q = '';
  for (let i = 0; i < rest.length; i++) {
    const c = rest[i];
    if (q) {
      if (c === '\\' && q === '"') i++;
      else if (c === q) q = '';
    } else if (c === '"' || c === "'") {
      q = c;
    } else if (c === ';') {
      return rest.slice(0, i);
    }
  }
  return rest;
}

/**
 * Every echo or printf of the shell runner [f] that prints a value ($...) to the report past
 * the filter. One written to a file (> file) is not a report line; fixed words need no filter.
 */
function shPrintFaults(f) {
  const faults = [];
  let checked = 0;
  for (const { l, n } of numbered(f)) {
    const flat = flattenSubst(l);
    for (const m of flat.matchAll(/(?:^|[\s;{(|&])(?:echo|printf)\s+/g)) {
      const cmd = shCommand(flat.slice(m.index + m[0].length));
      if (!cmd.includes('$')) continue;
      if (/\|\s*hide_host_address\b/.test(cmd)) { checked++; continue; }
      if (/(?:^|\s)>>?\s*[^&\s>]/.test(cmd)) continue;
      checked++;
      faults.push(`${f}:${n} prints a value past the filter: ${l.trim()}`);
    }
  }
  return { faults, checked };
}

/** The commands of the shell runner [f] with continuation lines joined; n is the first line. */
function shJoined(f) {
  const out = [];
  let cur = null;
  for (const { l, n } of numbered(f)) {
    const part = l.replace(/\\$/, '').trim();
    if (cur) cur.l += ` ${part}`;
    else cur = { l: part, n };
    if (!/\\$/.test(l)) {
      out.push(cur);
      cur = null;
    }
  }
  if (cur) out.push(cur);
  return out;
}

/** The word a PowerShell runner starts its own lines with, read from its Stop-Run / Stop-Walk. */
function psPrefix(f) {
  const m = code(f).match(/^function Stop-(?:Run|Walk)\(\[string\]\$why[^)]*\)\s*\{\s*Write-Output "([A-Z0-9_]+) REFUSED: \$\(Hide-HostAddress \$why\)"/m);
  assert.ok(m, `${f}: its Stop-Run or Stop-Walk line was not found`);
  return m[1];
}

/** bash and perl are on this host, or the case fails and says which is missing (never a skip). */
function needShellTools() {
  for (const tool of ['bash', 'perl']) {
    const r = spawnSync(tool, ['--version'], { encoding: 'utf8', timeout: 30000 });
    assert.ok(!r.error && r.status === 0,
      `${tool} is needed to run the shell filter and did not start on this host (${r.error ? r.error.code : `rc ${r.status}`})`);
  }
}

/**
 * The real shell filter (run_host_filter.sh in [from], sourced by bash) over [lines] on stdin.
 * [rules] names another rules file, set after the file is sourced.
 */
function shellFilter(lines, { from = dir, rules = '' } = {}) {
  needShellTools();
  const script = rules ? '. "$1" && RUN_HOST_FILTER_RULES="$2" && hide_host_address' : '. "$1" && hide_host_address';
  const r = spawnSync('bash', ['-c', script, 'bash', path.join(from, SH_FILTER), rules],
    { input: lines.map((l) => `${l}\n`).join(''), encoding: 'utf8', timeout: 60000 });
  assert.ok(!r.error, `bash did not run the shell filter: ${r.error && r.error.message}`);
  return r;
}

/**
 * A folder of its own for one run of a shell runner: copies of the shell runners, the shell
 * filter and its rules under wallet/integration_test, an empty walk test file, and bin/ for
 * stand-in tools (put first on PATH). Removed by the caller ([drop]).
 */
function runnerSandbox() {
  needShellTools();
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'runner-host-filter-'));
  const wallet = path.join(tmp, 'wallet');
  const here = path.join(wallet, 'integration_test');
  const bin = path.join(tmp, 'bin');
  fs.mkdirSync(here, { recursive: true });
  fs.mkdirSync(bin);
  fs.mkdirSync(path.join(tmp, 't'));
  // Each file at its own place in the copy (a runner by its repo-relative path).
  const inBox = (f) => path.join(tmp, ...(f.includes('/') ? f : `${HOME}/${f}`).split('/'));
  for (const f of [...SH_RUNNERS, SH_FILTER, 'run_host_filter.ps1']) {
    fs.mkdirSync(path.dirname(inBox(f)), { recursive: true });
    fs.copyFileSync(fileOf(f), inBox(f));
  }
  fs.writeFileSync(path.join(here, 'c1120_platform_walk_test.dart'), '');
  const tool = (name, body) => fs.writeFileSync(path.join(bin, name), `#!/usr/bin/env bash\n${body}\n`, { mode: 0o755 });
  const run = (f, args) => {
    const r = spawnSync('bash', [inBox(f), ...args], {
      cwd: wallet,
      env: { ...process.env, PATH: `${bin}${path.delimiter}${process.env.PATH}`, TMPDIR: path.join(tmp, 't'), LC_ALL: 'C' },
      encoding: 'utf8',
      timeout: 120000,
    });
    assert.ok(!r.error, `bash did not run ${f}: ${r.error && r.error.message}`);
    return r;
  };
  return { tmp, here, bin, tool, run, drop: () => fs.rmSync(tmp, { recursive: true, force: true }) };
}

describe('runner host filter', () => {
  it('the shared filter file exists', () => {
    assert.ok(fs.existsSync(FILTER), 'wallet/integration_test/run_host_filter.ps1 is missing');
  });

  // r46d FUX46d P3-3: the Linux runners were not in the list this test went through.
  // r46f PSA46f-H1: nor was the Windows node leg, which lives in another folder. The walk now
  // covers the repo; these are the runners it must find, and any other it finds is checked too.
  it('every runner in the repo is found and checked, PowerShell and shell, in any folder', () => {
    for (const f of [WALK_PS, ANDROID_PS, WINDOWS_PS, NODE_LEG_PS]) {
      assert.ok(PS_RUNNERS.includes(f), `${f} is not checked (found: ${PS_RUNNERS.join(', ')})`);
    }
    for (const f of [`${HOME}/run_c1120_linux_walk.sh`, `${HOME}/run_money_flow_linux.sh`]) {
      assert.ok(SH_RUNNERS.includes(f), `${f} is not checked (found: ${SH_RUNNERS.join(', ')})`);
    }
    assert.equal(PS_RUNNERS.length + SH_RUNNERS.length, FOUND.length);
    assert.ok(!FOUND.some((f) => /(^|\/)run_host_filter\./.test(f)), 'the filter files are not runners');
    // The walk leaves out only what is not source; a runner in a source folder of any name is found.
    for (const name of ['node_modules', '.git', 'build', 'build-win', 'target', 'dist', 'ephemeral']) {
      assert.match(name, NOT_SOURCE, `${name} is walked`);
    }
    for (const name of ['node', 'tests', 'e2e', 'windows', 'wallet', 'integration_test', 'scripts', 'deploy', 'builder', 'outbox']) {
      assert.doesNotMatch(name, NOT_SOURCE, `a runner under ${name}/ would not be found`);
    }
  });

  // r46d PA NIT-1: a message said :259 for a line that is :330 in the file.
  it('a failure names the line as it is in the file (comment lines are kept in the count)', () => {
    let afterComment = 0;
    for (const f of [...FOUND, ...MODULES, 'run_host_filter.ps1']) {
      const raw = fs.readFileSync(fileOf(f), 'utf8').split(/\r?\n/);
      let comments = 0;
      for (const { l, n } of numbered(f)) {
        if (!l) {
          if (raw[n - 1].trimStart().startsWith('#')) comments++;
          continue;
        }
        assert.equal(raw[n - 1], l, `${f}:${n} is not line ${n} of the file`);
        if (comments) afterComment++;
      }
      assert.equal(code(f).split('\n').length, raw.length, `${f}: the code view has the file's line count`);
    }
    assert.ok(afterComment > 0, 'no code line after a comment line was looked at');
  });

  it('hides every address form ssh and scp print, and keeps the rest of the line', () => {
    const hide = hideHostAddress();
    for (const line of ADDRESS_LINES) {
      const out = hide(line);
      assert.doesNotMatch(out, IPV4, `${out}`);
      assert.doesNotMatch(out, IPV6, `${out}`);
      assert.doesNotMatch(out, /pool\.example\.net/, `${out}`);
    }
    assert.equal(hide('Connection closed by 198.51.100.9 port 22'), 'Connection closed by <host> port 22');
    assert.equal(hide('copy failed: Permission denied (publickey).'), 'copy failed: Permission denied (publickey).',
      'a line with no address is unchanged');
    assert.equal(hide('Flutter 3.44.6 on Gradle 8.7'), 'Flutter 3.44.6 on Gradle 8.7', 'a version is not an address');
  });

  // r46c FUX P3-3.
  it('hides the folder of every absolute path (scp, git and build errors), and keeps the file name and the words', () => {
    const hide = hideHostAddress();
    for (const [line, want, folders] of PLAIN_PATHS) {
      const out = hide(line);
      assert.equal(out, want);
      assert.deepEqual(pathLeaks(out, folders), [], `left in: ${out}`);
      assert.doesNotMatch(out, IPV4, `${out}`);
    }
    // Not machine paths (SAME_LINES): a wallet API route, a URL, a repo-relative file, a
    // count, a runner's own words, flags, and what the filter itself wrote.
    for (const same of SAME_LINES) {
      assert.equal(hide(same), same);
    }
  });

  // r46e PA46e-3: "-I/home/<name>/..." came out unchanged (the letter before the slash is a
  // word character, which the rule took for a relative path such as a/b/c).
  it('r46e: a path glued to a compiler flag (-I/a/b, -L/a/b, /IX:\\a\\b) is hidden, and the flag stays', () => {
    const hide = hideHostAddress();
    for (const [line, want] of FLAG_PATHS) assert.equal(hide(line), want);
  });

  // r46e PA46e-3: "cd: /home/user/" came out as "cd: <path>/user/".
  it('r46e: a path that ends in a separator keeps none of its folders', () => {
    const hide = hideHostAddress();
    for (const [line, want, folders] of FOLDER_PATHS) {
      const out = hide(line);
      assert.equal(out, want);
      assert.deepEqual(pathLeaks(out, folders), [], `left in: ${out}`);
    }
  });

  // r46e PSA46e-H2: "//buildhost/share/repo.git" came out unchanged, server name included.
  it('r46e: a share written with forward slashes (//server/share/...) is hidden, server name included', () => {
    const hide = hideHostAddress();
    for (const [line, want] of SLASH_SHARES) assert.equal(hide(line), want);
  });

  it('r46e: a URL of a scheme other than http(s) (ssh://, git://, rsync://) keeps its scheme and host part and none of its folders', () => {
    const hide = hideHostAddress();
    for (const [line, want, folders] of SCHEME_URLS) {
      const out = hide(line);
      assert.equal(out, want);
      assert.deepEqual(pathLeaks(out, folders), [], `left in: ${out}`);
      assert.doesNotMatch(out, IPV4, `${out}`);
    }
  });

  it('r46e: an http(s) URL keeps its two slashes and its route, and an address in it is hidden by the host rule', () => {
    const hide = hideHostAddress();
    for (const [line, want] of URL_LINES) {
      const out = hide(line);
      assert.equal(out, want);
      assert.doesNotMatch(out, IPV4, `${out}`);
      assert.match(out, /https?:\/\/[^/]/, `the scheme and its two slashes stay: ${out}`);
    }
  });

  // r46d PA46d-2 / PSA46d-H1 / FUX46d P3-4: the rules stopped at the space, so the account
  // name and every folder after it stayed ("<path>\Tester Two\wallets\a.json").
  it('r46d: a folder name with a space is hidden with the rest of its path, drive and POSIX', () => {
    const hide = hideHostAddress();
    for (const [line, want] of SPACE_PATHS) assert.equal(hide(line), want);
  });

  it('r46d: a share path (\\\\server\\share\\...) is hidden, server name included', () => {
    const hide = hideHostAddress();
    for (const [line, want] of SHARE_PATHS) assert.equal(hide(line), want);
  });

  it('r46d: a file URL (file:///a/b/c.dart) hides its folders', () => {
    const hide = hideHostAddress();
    for (const [line, want] of FILE_URLS) assert.equal(hide(line), want);
  });

  // r46f PSA46f-H1: the node leg printed these as node wrote them.
  it('r46f: a stack frame of a failing node test (a Windows file URL, a drive path) keeps the file name and line, and no folder', () => {
    const hide = hideHostAddress();
    for (const [line, want, folders] of NODE_STACK) {
      const out = hide(line);
      assert.equal(out, want);
      assert.deepEqual(pathLeaks(out, folders), [], `left in: ${out}`);
      assert.equal(hide(out), out, 'a second pass changes it');
    }
  });

  it('r46d: a drive path with forward slashes or doubled backslashes is hidden, drive letter included', () => {
    const hide = hideHostAddress();
    for (const [line, want] of DRIVE_FORMS) assert.equal(hide(line), want);
  });

  // The old catch-all looked for "X:\folder\", but the drive letter is the first thing the
  // filter takes, so "<path>\Tester Two\wallets\a.json" passed it. This one looks at what is
  // left after <path> and for each folder name of the sample.
  it('r46d: no folder of any sample path is left in the filtered line (catch-all)', () => {
    const hide = hideHostAddress();
    const left = [];
    for (const [line, , folders] of PATH_CASES) {
      const out = hide(line);
      for (const what of pathLeaks(out, folders)) left.push(`${what} in: ${out}`);
    }
    assert.deepEqual(left, []);
  });

  it('r46d: a line the filter has been through is not changed by a second pass', () => {
    const hide = hideHostAddress();
    for (const [line] of PATH_CASES) assert.equal(hide(hide(line)), hide(line));
  });

  // r46d FUX R-2: the one path mutant changed only the /api/ exclusion. A path rule dropped
  // whole must fail the samples above; this shows they would.
  it('r46d: there is one path rule per separator, and the samples fail without either or both', () => {
    const steps = hideSteps();
    const rules = steps.filter(({ out }) => out.includes('<path>'));
    // r46e: $1 is the flag a path was glued to (-I, -L), kept in front of <path>; empty otherwise.
    assert.deepEqual(rules.map(({ out }) => out).sort(), ['$1<path>/', '$1<path>\\'], 'the path rules of the filter');
    for (const rule of rules) {
      const without = apply(steps.filter((s) => s !== rule));
      const missed = PATH_CASES.filter(([line, want]) => without(line) !== want);
      assert.ok(missed.length >= 5, `without the ${rule.out} rule only ${missed.length} samples fail`);
    }
    const none = apply(steps.filter((s) => !rules.includes(s)));
    for (const [line, want] of PATH_CASES) {
      assert.notEqual(none(line), want, `this sample passes with no path rule at all: ${line}`);
    }
  });

  it('the drive-log tail sends each line it keeps through Hide-HostAddress', () => {
    const body = functionBody(code('run_host_filter.ps1'), 'Get-NoSummaryTail');
    assert.match(body, /Hide-HostAddress\s+\$l\b/, 'every kept line is filtered');
    assert.match(body, /All tests passed\|Some tests failed/, 'a summary line means no tail');
  });

  for (const f of [...PS_RUNNERS, ...MODULES]) {
    it(`${f} keeps no copy of the filter of its own`, () => {
      const src = code(f);
      assert.doesNotMatch(src, /^function (Hide-HostAddress|Get-NoSummaryTail)\b/m, `${f} defines its own copy`);
      assert.doesNotMatch(src, /-replace\s+'\\b\\d\{1,3\}/, `${f} filters addresses by hand`);
    });
  }

  // r46f PA46f-3 / CA46f-2: the one reader of a runner's options. PowerShell is not on the test
  // host, so its rules are checked in its source, and its regexes on literal words (-match
  // ignores case, as the i flag here).
  const optionReader = () => functionBody(code('run_host_filter.ps1'), 'Read-RunnerOptions');
  const readerRules = () => {
    const found = [...optionReader().matchAll(/-(not)?match '((?:[^']|'')*)'/g)].map((m) => new RegExp(m[2].replace(/''/g, "'"), 'i'));
    assert.equal(found.length, 6, 'the regexes of Read-RunnerOptions: an option word, a word that is no value, true, false, a whole number, a number');
    const [option, noValue, yes, no, whole, number] = found;
    return { option, noValue, yes, no, whole, number };
  };

  it('r46f: Read-RunnerOptions is in the shared filter file, prints nothing and ends no run by itself', () => {
    const body = optionReader();
    assert.doesNotMatch(body, /Write-(?:Output|Host|Error|Warning)\b|\[Console\]|\bthrow\b|\bexit\b|Out-Host\b/,
      'the reader prints or ends the run itself: a fault is the runner\'s to refuse, through its filtered REFUSED line');
    assert.match(body, /^ {2}\$o = @\{ argFault = '' \}$/m, 'no fault is the empty string');
    assert.match(body, /^ {2}foreach \(\$k in @\(\$Spec\.Keys\)\) \{ \$o\[\$k\] = \$Spec\[\$k\] \}$/m, 'an option not given keeps its default');
    assert.match(body, /^ {2}return \$o$/m);
    // The first fault in command-line order is the one kept.
    assert.ok(body.includes("\n    if ($fault -and (-not $o['argFault'])) { $o['argFault'] = $fault }\n"), 'a later fault replaces the first');
  });

  it('r46f: an option is "-Name" for a whole name of the table, in any case; any other word is an unknown argument (nothing is positional)', () => {
    const body = optionReader();
    const { option } = readerRules();
    for (const [word, name, colon, value] of [
      ['-Serial', 'Serial', false, undefined],
      ['-serial', 'serial', false, undefined],
      ['-DryRun:', 'DryRun', true, ''],
      ['-DryRun:$false', 'DryRun', true, '$false'],
      ['-Mode:bare', 'Mode', true, 'bare'],
      [R`-ShotDir:C:\walk shots`, 'ShotDir', true, R`C:\walk shots`],
    ]) {
      const m = word.match(option);
      assert.ok(m, `${word} is not read as an option`);
      assert.deepEqual([m[1], Boolean(m[2]), m[3]], [name, colon, value], word);
    }
    for (const word of ['R58M', 'shots', '', '-', '--rpc', '-5', '-1x', '-Bob=ssa1x', ' -Serial', '-Dry Run', '/DryRun']) {
      assert.doesNotMatch(word, option, `"${word}" is read as an option`);
    }
    // The name is looked up whole (-eq ignores case): no short form, no prefix match.
    assert.ok(body.includes('\n      foreach ($k in @($Spec.Keys)) { if ($k -eq $word) { $name = $k } }\n'), 'the name is not compared whole with the table');
    assert.doesNotMatch(body, /-like\b|StartsWith|\.Contains\(/, 'a name is matched in part');
    assert.ok(body.includes('\n    if (-not $name) {\n      $fault = "unknown argument $a"\n    } elseif ($seen.ContainsKey($name)) {\n      $fault = "-$name is given twice"\n    } else {\n'),
      'a word that is no option of the table, or an option given twice, is not refused');
  });

  // The fault itself: "-Serial" as the last word, or followed by the next option. PowerShell
  // reported it with the script's full path; the reader says "-Serial needs a value".
  it('r46f: an option that is not a switch takes the next word as its value, and one with no value is a fault, never an error', () => {
    const body = optionReader();
    const { noValue } = readerRules();
    for (const word of ['-ShotDir', '-DryRun', '-x', '-Serial:R58M']) assert.match(word, noValue, `${word} would be taken as the value of the option before it`);
    // A negative number, an empty string and a plain word are values.
    for (const word of ['-5', '-.5', '', 'R58M', 'ssa1dest', R`C:\shots`, '.c1120test', '--', '-']) assert.doesNotMatch(word, noValue, `"${word}" is refused as a value`);
    assert.ok(body.includes("\n      $has = ($colon -and ($v -ne ''))\n" +
      '      if ($colon -and (-not $has) -and (($i + 1) -lt $list.Count)) { $i++; $v = "$($list[$i])"; $has = $true }\n' +
      "      if ((-not $colon) -and ($kind -isnot [bool]) -and (($i + 1) -lt $list.Count) -and (\"$($list[$i + 1])\" -notmatch '^-[A-Za-z]')) { $i++; $v = \"$($list[$i])\"; $has = $true }\n"),
    'how an option finds its value: after "-Name:", or the next word unless it starts like an option; never past the last word');
    assert.ok(body.includes('\n      } elseif (-not $has) {\n        $fault = "-$name needs a value"\n      } elseif ($kind -is [int]) {\n'),
      'an option with no value is not refused');
  });

  it('r46f: a switch is on by its name, and takes true, false, 1 or 0 (with or without $) after a colon; a number option takes digits only', () => {
    const body = optionReader();
    const { yes, no, whole, number } = readerRules();
    for (const v of ['true', 'True', '$true', '1']) { assert.match(v, yes, v); assert.doesNotMatch(v, no, v); }
    for (const v of ['false', 'False', '$false', '0']) { assert.match(v, no, v); assert.doesNotMatch(v, yes, v); }
    for (const v of ['', 'maybe', 'yes', 'no', '2', 'true ', '$$true', 'truefalse']) { assert.doesNotMatch(v, yes, v); assert.doesNotMatch(v, no, v); }
    assert.ok(body.includes('\n      if ($kind -is [bool]) {\n' +
      '        if (-not $has) { if ($colon) { $fault = "-$name is a switch" } else { $o[$name] = $true } }\n' +
      "        elseif ($v -match '^\\$?(true|1)$') { $o[$name] = $true }\n" +
      "        elseif ($v -match '^\\$?(false|0)$') { $o[$name] = $false }\n" +
      '        else { $fault = "-$name is a switch" }\n'), 'how a switch is read');
    for (const v of ['0', '60', '1536', '-1', '65535', '999999999']) assert.match(v, whole, v);
    for (const v of ['', 'abc', '1.5', '1e3', '0x10', '1 ', ' 1', '1234567890', '--1', '+1', '1,5']) assert.doesNotMatch(v, whole, `"${v}" is taken as a whole number`);
    for (const v of ['4', '0.5', '.5', '-1', '12.25']) assert.match(v, number, v);
    for (const v of ['', 'abc', '4.', '1e3', '1,5', '1.2.3', '0x10', '4 h']) assert.doesNotMatch(v, number, `"${v}" is taken as a number`);
    assert.ok(body.includes("\n        if ($v -match '^-?\\d{1,9}$') { $o[$name] = [int]$v } else { $o[$name] = 0; $fault = \"-$name is a whole number\" }\n"),
      'a whole-number option given other text is not refused (and 0)');
    assert.ok(body.includes("\n        if ($v -match '^-?(\\d{1,6}(\\.\\d{1,6})?|\\.\\d{1,6})$') { $o[$name] = [double]$v } else { $o[$name] = 0.0; $fault = \"-$name is a number\" }\n"),
      'a number option given other text is not refused');
    assert.ok(body.includes('\n      } else {\n        $o[$name] = $v\n      }\n'), 'text is taken as given');
  });

  // What each PowerShell runner takes, as its table names it: the names and defaults its
  // param block had before r46f (a switch is $false, a whole number has no quotes).
  const RUNNER_OPTIONS = {
    [WALK_PS]: ["Serial = ''", "ShotDir = ''", "Fetch = ''", "Branch = 'grok/combined-1120'", "LibsFrom = ''", "Suffix = '.c1120test'",
      "Flutter = 'flutter'", "Adb = 'adb'"],
    [ANDROID_PS]: ["Alias = 'shear-pool'", 'RemoteRpcPort = 0', 'RemoteProbePort = 0', "RemoteSeedPath = ''", "Bob = ''", "Mode = 'own-node'",
      "SendShe = '0.1'", "AliceSpendable = ''", "CheckpointB64 = ''", 'RefreshHz = 0', "Serial = ''", "Suffix = '.moneyflowtest'",
      "Flutter = 'flutter'", "Adb = ''", 'MinFreeMB = 1536', 'DriveLimitMin = 60', 'DebugBuild = $false', 'DryRun = $false', 'BuildOnly = $false'],
    [WINDOWS_PS]: ["Alias = 'shear-pool'", 'RemoteRpcPort = 0', 'RemoteProbePort = 0', "RemoteSeedPath = ''", "Bob = ''", "Mode = 'own-node'",
      "SendShe = '0.1'", "AliceSpendable = ''", "CheckpointB64 = ''", "Flutter = 'flutter'", 'MinFreeMB = 1536', 'DriveLimitMin = 60',
      "KeepLog = ''", 'DebugBuild = $false', 'DryRun = $false'],
    [NODE_LEG_PS]: ['DryRun = $false', 'AllowOtherHostForDryRun = $false', 'GuardSelfTest = $false', 'MaxHours = 4.0', 'MinFreeMB = 1536',
      "LogCopyDir = ''"],
  };
  // The fewest native calls (Invoke-Native) a runner must show for its stderr check to mean
  // something: five, or the number named here for a runner that has fewer.
  const NATIVE_CALLS_AT_LEAST = { [NODE_LEG_PS]: 1 };

  /** The lines of the PowerShell file [f] with a line that ends in a backtick joined to the next; n is the first line. */
  function psJoined(f) {
    const out = [];
    let cur = null;
    for (const { l, n } of numbered(f)) {
      const part = l.replace(/`$/, '');
      if (cur) cur.l += ` ${part.trim()}`;
      else cur = { l: part, n };
      if (!/`$/.test(l)) {
        out.push(cur);
        cur = null;
      }
    }
    if (cur) out.push(cur);
    return out;
  }

  // r46f PSA46f-H1: "Start-Process node --test ... -NoNewWindow -PassThru" hands the child this
  // console: what it writes is in the report as it came (a failing test's stack names its file
  // by full path). A child's output goes to files, or the child has a window of its own.
  for (const f of [...PS_RUNNERS, ...MODULES]) {
    it(`${f}: every process it starts writes to files (stdout and stderr both) or to a window of its own, never to this console`, () => {
      const src = code(f);
      for (const { l, n } of psJoined(f)) {
        if (!/\bStart-Process\b/.test(l)) continue;
        const splat = l.match(/\bStart-Process @(\w+)/);
        const toFiles = splat
          ? new RegExp(`\\$${splat[1]} = @\\{[^}]*\\bRedirectStandardOutput = [^}]*\\bRedirectStandardError = [^}]*\\}`).test(src)
          : /\s-RedirectStandardOutput\s+\S/.test(l) && /\s-RedirectStandardError\s+\S/.test(l);
        assert.ok(toFiles || /\s-WindowStyle Hidden\b/.test(l), `${f}:${n} starts a process that writes to the console unfiltered: ${l.trim()}`);
      }
    });
  }

  it('r46f: the runners start processes, so the check above looks at something', () => {
    const starts = [...PS_RUNNERS, ...MODULES].flatMap((f) => psJoined(f).filter(({ l }) => /\bStart-Process\b/.test(l)));
    assert.ok(starts.length >= 8, `only ${starts.length} Start-Process calls were found`);
    assert.ok(psJoined(NODE_LEG_PS).some(({ l }) => /\bStart-Process\b.*'--test'/.test(l)), 'the node leg starts node --test with Start-Process');
  });

  for (const f of PS_RUNNERS) {
    it(`${f} loads the shared filter`, () => {
      const src = code(f);
      const named = filterFrom(f).replace(/[\\.]/g, '\\$&');
      const direct = new RegExp(`\\.\\s+\\(Join-Path \\$PSScriptRoot '${named}'\\)`).test(src);
      const viaTunnel = /\.\s+\(Join-Path \$PSScriptRoot 'money_flow_android_tunnel\.ps1'\)/.test(src) &&
        /\.\s+\(Join-Path \$PSScriptRoot 'run_host_filter\.ps1'\)/.test(code('money_flow_android_tunnel.ps1'));
      assert.ok(direct || viaTunnel, `${f} does not dot-source run_host_filter.ps1`);
    });

    // r46c FUX P3-2: a drive-log line a runner picks out (Select-String, then $_.Line) is
    // printed only through the filter.
    it(`${f}: every drive-log line it prints goes through Hide-HostAddress`, () => {
      const lines = numbered(f).filter(({ l }) => /\$_\.Line\b/.test(l));
      // A runner with a drive log (it calls Get-NoSummaryTail) picks lines out of it.
      if (/\bGet-NoSummaryTail\b/.test(code(f))) assert.ok(lines.length >= 1, `${f} prints no picked drive-log line to check`);
      for (const { l, n } of lines) {
        assert.match(l, /ForEach-Object\s*\{\s*Hide-HostAddress\s+\$_\.Line\s*\}/, `${f}:${n} prints a drive-log line as it came`);
      }
    });

    // r46d PA46d-3 / PSA46d-H2 / FUX46d P3-2: the runners' own lines printed -ShotDir and
    // -Flutter (full local paths), -Serial (an address for adb over TCP), -Alias before it
    // was checked, and tools' answers as they came.
    it(`${f}: every line it prints that carries a value goes through Hide-HostAddress`, () => {
      const { faults, checked, sinks } = psPrintFaults(f);
      assert.ok(sinks.size >= 1, `${f} has no print function of its own to check`);
      assert.ok(checked >= 5, `${f}: only ${checked} print lines with a value were found`);
      assert.deepEqual(faults, []);
    });

    // r46b FUX46b-1: under Windows PowerShell 5.1, a 2>&1 stderr line is an ErrorRecord, and
    // Out-String prints it in the error view: an "At <script path>:<line>" line and a
    // CategoryInfo target cut to its last 15 characters, which can keep part of an address
    // the filter no longer sees whole. ForEach-Object { "$_" } keeps only each line's text.
    it(`${f}: ssh, scp and git transport words are kept as plain text per line, never through Out-String`, () => {
      const calls = numbered(f)
        .filter(({ l }) => /Invoke-Native\s*\{\s*&?\s*(ssh|scp|git\s+(fetch|clone|pull|push))\b.*2>&1/.test(l));
      // A runner that never names ssh or scp (the node leg: no host is contacted) has none.
      if (/\b(?:ssh|scp)\b/.test(code(f))) assert.ok(calls.length >= 1, `${f} has no captured ssh/scp call to check`);
      for (const { l, n } of calls) {
        assert.doesNotMatch(l, /\|\s*Out-String\b/, `${f}:${n} captures ssh/scp words through Out-String`);
        assert.match(l, /\|\s*ForEach-Object\s*\{\s*"\$_"\s*\}/, `${f}:${n} does not keep each line as plain text`);
      }
    });

    // r46b FUX46b-2: git fetch from an ssh remote prints ssh's own errors (with the host's
    // address), so a git transport call is held to the same rule as ssh and scp.
    it(`${f}: every ssh, scp or git transport call's words are captured, then printed only through Hide-HostAddress`, () => {
      const lines = numbered(f);
      const calls = lines
        .filter(({ l }) => /Invoke-Native\s*\{\s*&?\s*(ssh|scp|git\s+(fetch|clone|pull|push))\b/.test(l));
      for (const { l, n } of calls) {
        assert.match(l, /2>&1/, `${f}:${n} lets ssh/scp write to the console unfiltered`);
        const v = l.match(/^\s*(\$\w+)\s*=/);
        assert.ok(v, `${f}:${n} does not keep what ssh/scp said`);
        const later = lines.slice(n).map((x) => x.l).join('\n');
        // Shown as is, or as the lines of it that are not the expected answer ($said).
        const shown = new RegExp(`Hide-HostAddress\\s+\\(?\\${v[1]}\\b`).test(later) ||
          (new RegExp(`\\$said\\s*=\\s*\\(\\${v[1]}\\b`).test(later) && /Hide-HostAddress\s+\$said\b/.test(later));
        assert.ok(shown, `${f}:${n}: ${v[1]} is never shown through Hide-HostAddress`);
      }
    });

    // r46e CA P3-1 / PA46e-2 / PSA46e-H1 / FUX46e P3-2. Under $ErrorActionPreference = 'Stop'
    // an error nothing handles ends the script, and Windows PowerShell 5.1 then prints its own
    // error view: the message (Get-ChildItem names the folder it did not find) and
    // "At <full script path>:<line>". Nothing of that went through the filter.
    // r46f PA46f-3 / CA46f-2: and a param block is PowerShell's to check before the first
    // statement: ANY declared parameter given no value ("-Serial" as the last word, typed or
    // not) is reported in that same view, with the script's full path. A script-level param
    // block (and [CmdletBinding()]) can only stand before the first statement, so a runner
    // whose first statement is $ErrorActionPreference = 'Stop' declares none.
    it(`${f}: it declares no parameters, the filter is loaded before any other statement, and PowerShell is given nothing to report by itself`, () => {
      const lines = numbered(f).filter(({ l }) => l.trim());
      const src = code(f);
      assert.equal(lines[0].l, "$ErrorActionPreference = 'Stop'",
        `${f}:${lines[0].n} declares parameters (or runs something else first): one given no value is refused by PowerShell itself, with the script's full path, before any trap exists`);
      assert.doesNotMatch(src, /^param\b|\[CmdletBinding\b|\$PSBoundParameters\b/m, `${f} declares parameters for PowerShell to bind`);
      // A block comment would hide statements from every line rule of this test.
      assert.doesNotMatch(src, /<#|#>/, `${f} has a block comment: write its comments line by line`);
      const prefix = psPrefix(f);
      const loadAt = lines.findIndex(({ l }) => /Join-Path \$PSScriptRoot '[^']*run_host_filter\.ps1'/.test(l));
      assert.ok(loadAt >= 0, `${f} does not load run_host_filter.ps1 itself: an error before a module loads it has no filter`);
      // By a path relative to the script. A filter that does not load: fixed words, never
      // PowerShell's "The term '<full path>' ...".
      assert.equal(lines[loadAt].l,
        `try { . (Join-Path $PSScriptRoot '${filterFrom(f)}') } catch { Write-Output '${prefix} REFUSED: run_host_filter.ps1 did not load'; exit 2 }`,
        `${f}:${lines[loadAt].n} a filter file that does not load would be reported by PowerShell, with its full path`);
      assert.deepEqual(lines.slice(0, loadAt).map(({ l }) => l), ["$ErrorActionPreference = 'Stop'"],
        `${f} runs statements before the filter is loaded: an error in them is printed by PowerShell`);
    });

    // r46e: "-RemoteRpcPort abc" and "-DryRun:maybe" were PowerShell's to refuse.
    // r46f: so was "-Serial" with nothing after it. Every option is read by Read-RunnerOptions,
    // as the first statement after the trap, from a table of the names and defaults the
    // runner's param block had; a fault is refused through Stop-Run / Stop-Walk.
    it(`${f}: every option is read from $args by Read-RunnerOptions, right after the trap, and a fault is refused through its filtered REFUSED line`, () => {
      const src = code(f);
      const lines = numbered(f).filter(({ l }) => l.trim()).map(({ l }) => l);
      const trapAt = lines.findIndex((l) => l.startsWith('trap {'));
      assert.ok(trapAt >= 0, `${f} has no trap to refuse a bad argument through`);
      assert.equal(lines[trapAt + 1], '$opt = Read-RunnerOptions $args ([ordered]@{',
        `${f}: its options are not read by Read-RunnerOptions as the first statement after the trap`);
      const end = lines.indexOf('})', trapAt);
      assert.ok(end > trapAt + 1, `${f}: the end of its option table was not found`);
      const table = lines.slice(trapAt + 2, end);
      // One option a line: text ('...', nothing to expand), a whole number, a number, or a
      // switch, which is off unless given.
      for (const l of table) {
        assert.match(l, /^ {2}[A-Za-z][A-Za-z0-9]* = (?:'[^'$`]*'|\d{1,9}|\d{1,6}\.\d{1,6}|\$false)$/, `${f}: not an option with a default the reader knows: ${l.trim()}`);
      }
      const want = RUNNER_OPTIONS[f];
      assert.ok(want, `${f}: name the options this runner takes (RUNNER_OPTIONS), so a dropped or renamed one is seen`);
      assert.deepEqual(table.map((l) => l.trim()), want, `${f}: its options or their defaults are not the ones its command line had`);
      const names = table.map((l) => l.trim().split(' ')[0]);
      assert.ok(!names.some((n) => /^(?:argFault|opt|n|args)$/i.test(n)), `${f}: an option takes the name of a variable of the runner`);
      // Each becomes the variable of its name (and argFault with them), at once.
      assert.equal(lines[end + 1], 'foreach ($n in @($opt.Keys)) { Set-Variable -Name $n -Value $opt[$n] }',
        `${f}: the options read are not what the runner goes on with`);
      // Nothing else reads the command line: not $args again, not the invocation.
      assert.equal((src.match(/\$args\b/g) || []).length, 1, `${f} reads $args outside Read-RunnerOptions`);
      assert.doesNotMatch(src, /\$MyInvocation\b|\$PSCommandPath\b|\[Environment\]::(?:CommandLine|GetCommandLineArgs)/, `${f} reads its own invocation (a full script path)`);
      // The fault is refused by the runner's Stop function, which filters; nothing else
      // reads or sets it.
      const stop = /Stop-Walk/.test(src) ? 'Stop-Walk' : 'Stop-Run';
      const refuseAt = lines.findIndex((l) => l.trim() === `if ($argFault) { ${stop} $argFault }`);
      assert.ok(refuseAt > end + 1, `${f} never refuses a bad argument`);
      assert.equal(lines.filter((l) => /\$argFault\b/.test(l)).length, 1, `${f}: $argFault is read or set elsewhere than in its one refusal`);
      // Before the refusal nothing is started: no native call, no process, no file or folder
      // made, no host contacted.
      for (const l of lines.slice(end + 2, refuseAt)) {
        if (/^\s*function [\w-]+/.test(l)) continue;
        assert.doesNotMatch(l, /^\S.*(?:Invoke-Native|Start-Process|New-Item|Remove-Item|Set-Content|Push-Location|Invoke-WebRequest)\b/,
          `${f}: this runs before a bad argument is refused: ${l.trim()}`);
      }
    });

    it(`${f}: an error nothing handled ends the run with one REFUSED line through Hide-HostAddress, no position text`, () => {
      const prefix = psPrefix(f);
      const src = code(f);
      const shown = `Write-Output (Hide-HostAddress "${prefix} REFUSED: $($_.Exception.Message)")`;
      const trap = `trap { ${shown}; exit 2 }`;
      const lines = numbered(f).filter(({ l }) => l.trim());
      const loadAt = lines.findIndex(({ l }) => /Join-Path \$PSScriptRoot '[^']*run_host_filter\.ps1'/.test(l));
      assert.ok(loadAt >= 0, `${f} does not load run_host_filter.ps1 itself`);
      // The trap is the statement right after the filter is loaded, so Hide-HostAddress exists
      // whenever it runs. It prints the message only and ends the run as Stop-Run / Stop-Walk do.
      assert.equal(lines[loadAt + 1] && lines[loadAt + 1].l, trap,
        `${f} lets PowerShell print its own error view (the message unfiltered and "At <script path>:<line>") for an error nothing handled`);
      assert.deepEqual(src.match(/^\s*trap\b.*$/gm), [trap], `${f} has one trap, the filtered one`);
      // A main try with only a finally let the error out past its cleanup; with the catch, the
      // REFUSED line comes first and the finally still cleans up and prints RC 2.
      const mainTries = (src.match(/^try \{$/gm) || []).length;
      if (mainTries) {
        assert.equal(mainTries, 1, `${f} has one main try`);
        assert.ok(src.includes(`\n} catch {\n  $rc = 2\n  ${shown}\n} finally {\n`),
          `${f}: the main try has a finally and no catch that prints the error through Hide-HostAddress`);
      }
      // r46f PSA46f-H1: the same for a run that lives in a function (the node leg: its real run
      // returns the exit code, so the line goes out through the runner's own filtered print
      // function). A runner with a try/finally over several lines has exactly one such catch,
      // its run's; any other try/finally leaves the error to the trap.
      const { sinks } = psPrintFaults(f);
      const said = [...sinks].filter(([, filtered]) => filtered).map(([name]) => `${name} "${prefix} REFUSED: $($_.Exception.Message)"`);
      const caught = [...src.matchAll(/\n( *)\} catch \{\n\1 {2}\$(?:rc|code) = 2\n\1 {2}(.+)\n\1\} finally \{\n/g)]
        .filter((m) => m[2] === shown || (m[1] !== '' && said.includes(m[2])));
      assert.equal(caught.length, /^\s*\} finally \{$/m.test(src) ? 1 : 0,
        `${f}: its run has a finally and no catch that says the error through the filter (or more than one has)`);
      // No other line prints an error's text, and none its position or stack. A line may keep
      // the message in a variable: what is printed of it later is held to the print rule
      // (every printed value goes through Hide-HostAddress).
      const kept = /^(?:try \{ .* \} catch \{ )?\$[\w.]+ = [^;|]*\$_\.Exception\.Message[^;|]*?(?: \})?$/;
      for (const { l, n } of lines) {
        assert.doesNotMatch(l, /InvocationInfo|PositionMessage|ScriptStackTrace|ScriptLineNumber|\$Error\b|Out-String\b/,
          `${f}:${n} prints where an error happened (a full script path)`);
        if (/\$_\.Exception\b|\$PSItem\b/.test(l)) {
          const t = l.trim();
          assert.ok(t === trap || t === shown || said.includes(t) || kept.test(t), `${f}:${n} reads an error's text outside the filtered trap and catch: ${t}`);
        }
      }
    });

    // r46e (sweep): with 'Continue' (Invoke-Native), a native command's stderr that is not
    // redirected goes straight to the console: git names a lock file by its full path, adb a
    // TCP serial by its address, taskkill a process id, aapt2 the APK path.
    it(`${f}: every native call sends its stderr somewhere (captured, $null or a file), never to the console`, () => {
      const faults = [];
      let checked = 0;
      for (const { l, n } of numbered(f)) {
        const starts = [...l.matchAll(/Invoke-Native\s*\{/g)].map((m) => m.index);
        starts.forEach((at, i) => {
          checked++;
          const call = l.slice(at, i + 1 < starts.length ? starts[i + 1] : l.length);
          if (!/2>&1|2>\s*\$null|\*>\s*\S/.test(call)) faults.push(`${f}:${n} ${l.trim()}`);
        });
      }
      assert.ok(checked >= (NATIVE_CALLS_AT_LEAST[f] || 5), `${f}: only ${checked} native calls were found`);
      assert.deepEqual(faults, []);
    });

    // r46e PSA46e-H1: Get-ChildItem on an SDK with no build-tools folder threw, naming the
    // folder; the runner's own "aapt2 not found" refusal was never reached.
    it(`${f}: a missing Android SDK folder is the runner's own refusal, not a cmdlet error`, () => {
      const lines = numbered(f).filter(({ l }) => l.trim());
      lines.forEach(({ l, n }, i) => {
        if (!/Get-ChildItem\b.*build-tools/.test(l)) return;
        assert.match(l, /-ErrorAction SilentlyContinue\b/, `${f}:${n} throws, with the folder's full path, when the SDK has no build-tools`);
        assert.match(lines[i + 1].l, /^\s*if \(-not \$aapt\) \{ (?:Pop-Location; )?Stop-(?:Run|Walk) '[^'$]+' \}$/,
          `${f}:${lines[i + 1].n} the lookup is not followed by the runner's own refusal`);
      });
    });
  }

  // r46d FUX46d P3-3: the shell side. There is no second copy of the rules: the shell filter
  // reads them out of run_host_filter.ps1 with perl, and these cases check that reader.
  it('the shell filter exists, holds no pattern of its own and reads its rules from the one PowerShell filter', () => {
    assert.ok(fs.existsSync(path.join(dir, SH_FILTER)), `wallet/integration_test/${SH_FILTER} is missing`);
    const src = code(SH_FILTER);
    assert.match(src, /^hide_host_address\(\) \{$/m, 'the shell filter function');
    assert.match(src, /^export -f hide_host_address$/m, 'a bash -c child of a runner has the filter too');
    assert.match(src, /^RUN_HOST_FILTER_RULES="\$\(cd "\$\(dirname "\$\{BASH_SOURCE\[0\]\}"\)" && pwd\)\/run_host_filter\.ps1"$/m,
      'the rules are the .ps1 next to it');
    assert.match(src, /^export RUN_HOST_FILTER_RULES$/m);
    assert.match(src, /\bperl -e '/, 'perl applies the rules');
    assert.match(src, /' "\$RUN_HOST_FILTER_RULES"$/m, 'perl is given the rules file');
    assert.doesNotMatch(src, /<host>|<path>|\\d\{/, 'the shell filter carries a rule of its own');
    // As PowerShell's -replace: case-insensitive, every match, each rule in order, $1 kept.
    assert.match(src, /push @steps, \[qr\/\$re\/i, \$to\];/);
    assert.match(src, /\$line =~ s\{\$re\}\{.*\$r \}ge;/);
    assert.match(src, /die "[^"]*" unless @steps;/, 'no rules read is an error, never an unfiltered report');
  });

  it('the shell filter reads every rule of Hide-HostAddress, as this test reads them', () => {
    assert.ok(fs.existsSync(path.join(dir, SH_FILTER)), `wallet/integration_test/${SH_FILTER} is missing`);
    const src = code(SH_FILTER);
    assert.match(src, /if \(\$l =~ \/\^function Hide-HostAddress\\b\/\) \{ \$in = 1; next; \}/, 'it starts at the function');
    assert.match(src, /last if \$l =~ \/\^\\\}\/;/, 'and stops at its end');
    const reader = src.match(/while \(\$l =~ \/(-replace.+)\/g\) \{/);
    assert.ok(reader, 'the line that reads a -replace rule was not found');
    const body = functionBody(code('run_host_filter.ps1'), 'Hide-HostAddress');
    const read = [...body.matchAll(new RegExp(reader[1], 'g'))].map((m) => [m[1], m[2]]);
    assert.deepEqual(read, hideSteps().map(({ src: s, to }) => [s, to]));
  });

  // .NET, JavaScript and Perl must read each rule the same way.
  it('every rule uses only what the three regex engines share (fixed-width lookbehind, $1 at most)', () => {
    for (const { src, to } of hideSteps()) {
      const behinds = [...src.matchAll(/\(\?<[=!]((?:\[(?:\\.|[^\]\\])*\]|\\.|[^()\\[])*)\)/g)];
      assert.equal(behinds.length, (src.match(/\(\?</g) || []).length, `a lookbehind or named group this test cannot read: ${src}`);
      for (const b of behinds) {
        const inner = b[1].replace(/\[(?:\\.|[^\]\\])*\]/g, 'C').replace(/\\./g, 'E');
        assert.doesNotMatch(inner, /[*+?{|]/, `a lookbehind of varying width (Perl refuses it): ${b[0]}`);
      }
      assert.match(to, /^(?:[^$]|\$1)*$/, `a replacement the shell filter cannot write: ${to}`);
    }
  });

  // r46e FUX46e P3-1 / PSA46e-3: the cases above read run_host_filter.sh as text. Its print
  // line could write "\n" for every line, or its $1 fill be dropped, with every case green:
  // the Linux report was then empty lines, or "closed $1 <host>". This runs the file.
  it('r46e: the shell filter, run with bash, writes each sample line as the JavaScript reading of the rules does', () => {
    const lines = [...ADDRESS_LINES, ...PATH_CASES.map(([line]) => line), ...URL_LINES.map(([line]) => line), ...SAME_LINES];
    const r = shellFilter(lines);
    assert.equal(r.status, 0, `the shell filter ended with rc ${r.status}: ${r.stderr}`);
    const got = r.stdout.split('\n');
    assert.equal(got.pop(), '', 'the output ends with a newline');
    assert.equal(got.length, lines.length, 'one line out for each line in');
    const hide = hideHostAddress();
    lines.forEach((line, i) => assert.equal(got[i], hide(line), `line ${i + 1} of the shell filter's output, for: ${line}`));
    // And as the report must show them, so a fault both readings share is seen here too.
    for (const [line, want] of [...PATH_CASES, ...URL_LINES]) assert.equal(got[lines.indexOf(line)], want, `the shell filter on: ${line}`);
    for (const same of SAME_LINES) assert.equal(got[lines.indexOf(same)], same);
    assert.equal(got[lines.indexOf('Connection closed by 198.51.100.9 port 22')], 'Connection closed by <host> port 22');
    assert.equal(got[lines.indexOf('kex_exchange_identification: Connection closed by remote host pool.example.net port 22')],
      'kex_exchange_identification: Connection closed by remote host <host> port 22', 'the word before a named host ($1) stays');
    for (const out of got.slice(0, ADDRESS_LINES.length)) {
      assert.doesNotMatch(out, IPV4, `${out}`);
      assert.doesNotMatch(out, IPV6, `${out}`);
    }
  });

  it('r46e: the shell filter, run with bash, fails and writes nothing when its rules cannot be read', () => {
    const r = shellFilter(['Connection closed by 198.51.100.9 port 22'], { rules: path.join(dir, 'no-such-rules.ps1') });
    assert.notEqual(r.status, 0, 'a filter with no rules must not end with 0');
    assert.equal(r.stdout, '', 'a line went out unfiltered');
    assert.match(r.stderr, /hide_host_address: the rules file cannot be read/);
  });

  // r46e PA46e-2 / PSA46e-H1 (shell side): hide_stderr sends a shell's whole stderr through
  // the filter; flush_hidden_stderr, as the EXIT trap, waits for the last lines.
  it('r46e: hide_stderr, run with bash, filters what a shell writes to stderr, and the lines are out before the shell is gone', () => {
    assert.ok(fs.existsSync(path.join(dir, SH_FILTER)), `wallet/integration_test/${SH_FILTER} is missing`);
    const src = code(SH_FILTER);
    assert.match(src, /^hide_stderr\(\) \{\n {2}exec 2> >\(hide_host_address >&2\)\n {2}RUN_HOST_FILTER_ERR_PID=\$\{!:-\}\n\}$/m,
      'the shell filter has no hide_stderr: a runner cannot send its stderr through it');
    assert.match(src, /^flush_hidden_stderr\(\) \{\n/m, 'the shell filter has no flush_hidden_stderr');
    needShellTools();
    const script = '. "$1" && hide_stderr && trap flush_hidden_stderr EXIT && ' +
      'echo "mkdir: cannot create directory /home/user/shots/a: Permission denied" >&2; echo done; exit 3';
    const r = spawnSync('bash', ['-c', script, 'bash', path.join(dir, SH_FILTER)], { encoding: 'utf8', timeout: 60000 });
    assert.ok(!r.error, `bash did not run: ${r.error && r.error.message}`);
    assert.equal(r.stderr, 'mkdir: cannot create directory <path>/a: Permission denied\n');
    assert.equal(r.stdout, 'done\n');
    assert.equal(r.status, 3, 'the exit code is the shell\'s own');
  });

  for (const f of SH_RUNNERS) {
    it(`${f} loads the shared shell filter, keeps no copy of its own and checks for perl`, () => {
      const src = code(f);
      assert.match(src, /^\. "\$\(dirname "\$\{BASH_SOURCE\[0\]\}"\)\/run_host_filter\.sh"/m, `${f} does not source ${SH_FILTER}`);
      assert.match(src, /^command -v perl >\/dev\/null \|\| \{ echo "[^"$]*" >&2; exit 2; \}$/m, `${f} does not refuse to run without perl`);
      assert.doesNotMatch(src, /^\s*hide_host_address\(\)/m, `${f} defines its own copy`);
      assert.doesNotMatch(src, /<host>|<path>/, `${f} filters by hand`);
    });

    it(`${f}: the flutter output reaches the report only through hide_host_address, and the exit code stays flutter's`, () => {
      const runs = shJoined(f).filter(({ l }) => /\bflutter\s+(test|drive)\b/.test(l));
      assert.ok(runs.length >= 1, `${f} has no flutter test or drive call to check`);
      for (const { l, n } of runs) {
        assert.match(l, /\s2>&1 \| hide_host_address$/, `${f}:${n} prints flutter's output as it came`);
      }
      const src = code(f);
      const piped = (src.match(/\| hide_host_address\n\s*(?:local )?piped=\("\$\{PIPESTATUS\[@\]\}"\)/g) || []).length;
      assert.equal(piped, runs.length, `${f}: each flutter call's exit code is read from PIPESTATUS at once`);
      assert.match(src, /"\$\{piped\[1\]\}"/, `${f}: a filter that failed is not a green run`);
    });

    it(`${f}: every echo that carries a value goes through hide_host_address`, () => {
      const { faults, checked } = shPrintFaults(f);
      assert.ok(checked >= 4, `${f}: only ${checked} echo lines with a value were found`);
      assert.deepEqual(faults, []);
    });

    // r46e PA46e-2 / PSA46e-H1 (shell side): mkdir named the screenshot folder it could not
    // make, and bash names the script by its full path when an argument is missing; both went
    // to stderr as they came. A filter file that did not load was reported by bash, with the
    // script's folder.
    it(`${f}: stderr as a whole goes through the filter before the first argument is read, and a filter that does not load or run is said in fixed words`, () => {
      const lines = numbered(f).map(({ l }) => l).filter((l) => l.trim());
      const at = lines.findIndex((l) => l.startsWith('. '));
      assert.ok(at >= 0, `${f} sources no file`);
      assert.deepEqual(lines.slice(0, at), ['set -uo pipefail'], `${f} runs commands before the filter is loaded`);
      assert.deepEqual(lines.slice(at, at + 5), [
        '. "$(dirname "${BASH_SOURCE[0]}")/run_host_filter.sh" 2>/dev/null || { echo "run_host_filter.sh not found next to this script" >&2; exit 2; }',
        'command -v perl >/dev/null || { echo "perl missing (the report filter needs it)" >&2; exit 2; }',
        'echo ok | hide_host_address >/dev/null 2>&1 || { echo "the report filter does not run (run_host_filter.ps1 must be next to this script)" >&2; exit 2; }',
        'hide_stderr',
        'trap flush_hidden_stderr EXIT',
      ], `${f}: its commands' and bash's own stderr lines (mkdir, a missing argument) reach the report unfiltered`);
      const src = code(f);
      assert.doesNotMatch(src, /\bexec\s+\d*>/, `${f} takes a stream back from the filter`);
      // An EXIT trap set later replaces the one above: it must wait for the last lines itself.
      for (const [, name] of src.matchAll(/^trap (\S+) EXIT$/gm)) {
        if (name === 'flush_hidden_stderr') continue;
        const body = src.match(new RegExp(`^${name}\\(\\) \\{\\n([\\s\\S]*?)\\n\\}$`, 'm'));
        assert.ok(body && /(?:^|\n) {2}flush_hidden_stderr$/.test(body[1]),
          `${f}: the EXIT trap ${name} does not end with flush_hidden_stderr (the last stderr lines may be lost)`);
      }
      // A folder that cannot be made ends the run (it used to go on with no folder).
      for (const { l, n } of numbered(f)) {
        if (/^\s*(?:\w+=\$\()?(?:mkdir|mktemp)\b/.test(l)) assert.match(l, /\|\| \{ echo "[^"$]*" >&2; .*exit 2; \}$/, `${f}:${n} goes on when the folder cannot be made`);
      }
    });

    it(`${f}, run with an argument missing: bash's own error line reaches the report without the script's folder`, () => {
      needShellTools();
      const args = { [`${HOME}/run_c1120_linux_walk.sh`]: [], [`${HOME}/run_money_flow_linux.sh`]: ['--rpc'] }[f];
      assert.ok(args, `${f}: name the arguments that make bash report a missing one for this runner`);
      const opts = { cwd: os.tmpdir(), env: { ...process.env, LC_ALL: 'C' }, encoding: 'utf8', timeout: 60000 };
      const own = path.dirname(fileOf(f));
      const r = spawnSync('bash', [fileOf(f), ...args], { ...opts, timeout: 60_000 });
      assert.ok(!r.error, `bash did not run ${f}: ${r.error && r.error.message}`);
      const all = `${r.stdout}${r.stderr}`;
      assert.ok(!all.includes(own), `${f} printed its own folder: ${all.split(own).join('<the folder of the script>')}`);
      assert.match(r.stderr, new RegExp(`^<path>/${baseOf(f).replace(/\./g, '\\.')}: line \\d+: `, 'm'), `bash's line, with the script named by its file name only: ${r.stderr}`);
      assert.notEqual(r.status, 0);
      // Fixed words of the runner's own still arrive whole, with its exit code.
      const refused = spawnSync('bash', [fileOf(f), ...(args.length ? ['--display', 'nope'] : ['nope', 'shots'])], { ...opts, timeout: 60_000 });
      assert.ok(!refused.error, `bash did not run ${f}: ${refused.error && refused.error.message}`);
      assert.equal(refused.status, 2, `${f}: ${refused.stderr}`);
      assert.match(refused.stderr, args.length ? /^--display must be xvfb or current$/m : /^run from wallet\/ \(integration_test\/c1120_platform_walk_test\.dart not found\)$/m);
    });

    // r46e FUX N-1: run_c1120_linux_walk.sh returned 6 whenever the filter failed, so a walk
    // that flutter failed (1) read as "filter failed" only.
    it(`${f}: a filter that failed is said and turns a 0 into 6, and never replaces flutter's own exit code`, () => {
      const src = code(f);
      assert.doesNotMatch(src, /piped\[1\][^\n]*\|\|\s*(?:return|exit)\b/, `${f} ends with the filter's code whatever flutter's was`);
      assert.match(src, /rc=\$\{piped\[0\]\}\n(?:\s*\n)*\s*if \[ "\$\{piped\[1\]\}" != 0 \]; then\n\s*echo "[A-Z0-9_]+ the report filter failed: [^"$]*"\n\s*\[ "\$rc" = 0 \] && rc=6\n\s*fi\n/,
        `${f}: flutter's code is not kept when the filter fails`);
    });
  }

  // r46e: the Linux walk runner itself, run by bash in a folder of its own. xvfb-run (which
  // would start flutter) is a stand-in that prints what flutter might and ends with a code.
  const WALK = `${HOME}/run_c1120_linux_walk.sh`;

  // PA46e-2 / PSA46e-H1: "mkdir: cannot create directory '<operator folder>/shots'" went to
  // stderr as it came, and the walk went on with no screenshot dir.
  it(`r46e: ${WALK}, run: a screenshot dir that cannot be made is a refusal, and mkdir's words name no folder`, () => {
    const box = runnerSandbox();
    try {
      const ran = path.join(box.tmp, 'xvfb-ran');
      box.tool('xvfb-run', `echo ran > "${ran}"\nexit 0`);
      fs.writeFileSync(path.join(box.tmp, 'afile'), '');
      const r = box.run(WALK, ['stub', path.join(box.tmp, 'afile', 'shots')]);
      const all = `${r.stdout}${r.stderr}`;
      assert.ok(!all.includes(box.tmp), `mkdir's error reached the report with its folder: ${all.split(box.tmp).join('<the run folder>')}`);
      // mkdir's own line is in the report as mkdir wrote it. Some builds name the folder
      // ("cannot create directory '<folder>'": then it is <path>), some do not ("mkdir: Not a
      // directory"); QUOTED_PATHS holds the lines that name one, in both quote styles.
      const said = r.stderr.split('\n').filter((l) => l.startsWith('mkdir: '));
      assert.ok(said.length >= 1, `mkdir's own words are not in the report: ${r.stderr}`);
      for (const l of said) assert.ok(!l.includes('/') || l.includes('<path>/'), `mkdir's line names a folder: ${l}`);
      assert.match(r.stderr, /^the run folder or the screenshot dir cannot be made$/m);
      assert.equal(r.status, 2);
      assert.ok(!fs.existsSync(ran), 'the walk was started with no screenshot dir');
    } finally {
      box.drop();
    }
  });

  it(`r46e: ${WALK}, run: flutter's lines (stdout and stderr) reach the report filtered, and its exit code is the walk's`, () => {
    const box = runnerSandbox();
    try {
      box.tool('xvfb-run', 'echo "walk: wrote /home/user/shots/a.png"\necho "walk: cannot open /home/user/src/a.dart" >&2\nexit 3');
      const r = box.run(WALK, ['stub', path.join(box.tmp, 'shots')]);
      const all = `${r.stdout}${r.stderr}`;
      assert.match(r.stdout, /^C1120_VARIANT stub$/m, all.split(box.tmp).join('<the run folder>'));
      assert.match(r.stdout, /^walk: wrote <path>\/a\.png$/m);
      assert.match(r.stdout, /^walk: cannot open <path>\/a\.dart$/m);
      assert.match(r.stdout, /^C1120_VARIANT_RC stub 3$/m);
      assert.equal(r.status, 3, "flutter's exit code is the walk's");
      assert.ok(!all.includes('/home/user') && !all.includes(box.tmp), 'a folder reached the report');
    } finally {
      box.drop();
    }
  });

  // FUX N-1. The rules file goes away after the runner has checked its filter (the stand-in
  // chmod is the runner's last command before the walk), so the walk's own filter fails.
  it(`r46e: ${WALK}, run: a filter that fails during the walk is said, turns a 0 into 6, and leaves flutter's own code as it is`, () => {
    const lost = (flutterRc) => {
      const box = runnerSandbox();
      try {
        const rules = path.join(box.here, 'run_host_filter.ps1');
        box.tool('chmod', `rm -f "${rules}"\nexit 0`);
        box.tool('xvfb-run', `exit ${flutterRc}`);
        const r = box.run(WALK, ['stub', path.join(box.tmp, 'shots')]);
        assert.ok(!fs.existsSync(rules), 'the stand-in chmod did not run');
        assert.match(r.stdout, /^C1120_KEYRING_LEFT no$/m, `the walk did not run to its end: ${`${r.stdout}${r.stderr}`.split(box.tmp).join('<the run folder>')}`);
        return r;
      } finally {
        box.drop();
      }
    };
    const failed = lost(3);
    assert.equal(failed.status, 3, `flutter ended with 3 and the walk with ${failed.status}: the failed filter replaced flutter's own code`);
    assert.match(failed.stdout, /^C1120_WALK the report filter failed: lines of the test output may be missing$/m);
    const green = lost(0);
    assert.equal(green.status, 6, 'a walk whose filter failed is never green');
  });
});
