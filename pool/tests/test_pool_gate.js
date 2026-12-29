// The pool's leg of the mainnet launch gate (scripts/pool_gate.sh): from the POOL tree at the
// head under test, the pool suite, the release check of the Linux pack, and the boot of that
// pack in front of the Sentinel node the gate names, up to a login that is given a job. Its
// last line says pass or fail for the gate's one script, with the verifier's hash for the match
// against the Sentinel pack's. With --keep the pool is left running for the gate's miner and
// wallet, and `stop` ends it, only when its PID file still names the pool the leg started.
// Here: what it refuses before it starts, the rules it keeps, and whole legs in a small tree of
// its own with a stand-in pool (a script that listens, answers the book and gives a job), since
// the real leg runs in the gate itself, on the built pack.
import test from 'node:test';
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { chmodSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, realpathSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { poolTreeRoot } from './support/pool_tree_root.js';

// Every child a test starts is bounded (tests/test_no_blocking_wait.js): a call that names no
// time of its own ends after ten minutes.
const runSync = (cmd, args = [], opts = {}) => spawnSync(cmd, args, { timeout: 600_000, ...opts });

// (The pool's own tree: this folder's root in that tree, the tree put together in the whole repository.)
const repo = poolTreeRoot();
const gate = join(repo, 'scripts/pool_gate.sh');
const posix = process.platform !== 'win32';
// A whole leg needs /proc, setsid, curl, python3 and tar, as on the gate's own host.
const has = (cmd) => runSync('sh', ['-c', `command -v ${cmd}`]).status === 0;
const linux = process.platform === 'linux' && ['setsid', 'curl', 'python3', 'tar', 'git', 'sha256sum'].every(has);

function last(out) {
  const lines = out.trim().split('\n');
  return JSON.parse(lines[lines.length - 1]);
}

const alive = (pid) => {
  try {
    process.kill(pid, 0);
  } catch {
    return false;
  }
  // A zombie is not alive.
  try {
    return !/^\d+ \(.*\) Z /.test(readFileSync(`/proc/${pid}/stat`, 'utf8'));
  } catch {
    return false;
  }
};

const sleepMs = (ms) => new Promise((r) => setTimeout(r, ms));

// A small POOL tree: what step 1 to 3 read, a suite of two passing files (and, when asked, a
// helper module that fails when it is run as a test file), and a pack_check that passes.
function fakeTree(root, { helper = false, leaveChain = false, failing = false } = {}) {
  const tree = join(root, 'tree');
  const put = (rel, text) => {
    mkdirSync(dirname(join(tree, rel)), { recursive: true });
    writeFileSync(join(tree, rel), text);
  };
  put('pool/src/main.js', '// the pool\n');
  put('pool/pack/pack_check.py', 'import sys\nsys.exit(0)\n');
  // With leaveChain, a suite file that leaves a chain in the verifier folder it is handed, as
  // a suite case that starts a pool with no folder of its own does.
  const chain = leaveChain ? "\n  const d = process.env.SHEAR_VERIFY_DIR;\n  if (d) { mkdirSync(d + '/chain', { recursive: true }); writeFileSync(d + '/chain/x', 'x'); }\n" : '';
  put('pool/tests/a.test.js', `import test from 'node:test';\nimport { mkdirSync, writeFileSync } from 'node:fs';\ntest('a', () => {${chain}});\n`);
  put('pool/tests/test_b.js', "import test from 'node:test';\ntest('b', () => {});\n");
  // With failing, a third suite file whose one case fails.
  if (failing) put('pool/tests/c.test.js', "import test from 'node:test';\ntest('c', () => { throw new Error('c fails'); });\n");
  if (helper) put('pool/tests/support_kit.js', "// A helper the test files import: it is no test file.\nprocess.exit(1);\n");
  const git = (...args) => assert.equal(runSync('git', ['-c', 'user.name=gate', '-c', 'user.email=gate@example.invalid', ...args], { cwd: tree }).status, 0, args.join(' '));
  git('init', '-q');
  git('add', '-A');
  git('commit', '-qm', 'tree');
  return tree;
}

// A Linux pack whose pool is a stand-in: the pack's real launcher, a runtime/node that is this
// node, and a pool/src/main.js that listens on SHEAR_STRATUM and answers SHEAR_STATS. It writes
// its PID to $HOME/fake-pool.pid (the leg sets HOME to its work folder).
function fakePack(root, cfg = {}) {
  const top = join(root, 'packsrc', 'shear-pool-1.0.0-linux-x64');
  mkdirSync(join(top, 'runtime'), { recursive: true });
  mkdirSync(join(top, 'bin'), { recursive: true });
  mkdirSync(join(top, 'pool/src'), { recursive: true });
  copyFileSync(join(repo, 'pool/pack/shear-pool'), join(top, 'shear-pool'));
  chmodSync(join(top, 'shear-pool'), 0o755);
  writeFileSync(join(top, 'runtime/PIN'), `${process.version}\n`);
  writeFileSync(join(top, 'runtime/node'), `#!/bin/sh\nexec '${process.execPath}' "$@"\n`);
  chmodSync(join(top, 'runtime/node'), 0o755);
  writeFileSync(join(top, 'bin/shear-qr-binius-spend'), 'verifier\n');
  const c = { book: 'shear-mainnet-q1', needProxy: false, syncing: false, slowStop: 0, crash: false, pending: 0, holdMs: 0, ...cfg };
  writeFileSync(join(top, 'pool/src/main.js'), `'use strict';
const cfg = ${JSON.stringify(c)};
const fs = require('node:fs');
const net = require('node:net');
const http = require('node:http');
const env = process.env;
fs.writeFileSync(env.HOME + '/fake-pool.pid', String(process.pid));
if (cfg.crash) {
  process.stderr.write('Error: cannot open ' + __filename + '\\n    at start (file://' + __dirname + '/x.js:1:1)\\n');
  process.exit(1);
}
const vd = env.SHEAR_VERIFY_DIR;
if (!vd || !fs.existsSync(vd) || fs.readdirSync(vd).length !== 0) {
  process.stderr.write('verify_dir_used\\n');
  process.exit(2);
}
const PROXY = /^PROXY TCP4 (\\d{1,3}\\.){3}\\d{1,3} (\\d{1,3}\\.){3}\\d{1,3} \\d{1,5} \\d{1,5}\\r$/;
let logins = 0;
const stratum = net.createServer((s) => {
  let b = '';
  let proxied = false;
  s.on('data', (d) => {
    b += d;
    let i;
    while ((i = b.indexOf('\\n')) >= 0) {
      const line = b.slice(0, i);
      b = b.slice(i + 1);
      if (line.startsWith('PROXY ')) {
        if (env.SHEAR_STRATUM_PROXY !== 'v1' || proxied || !PROXY.test(line)) { s.end('{"ok":false,"reason":"proxy_refused"}\\n'); return; }
        proxied = true;
        continue;
      }
      if (cfg.needProxy && (env.SHEAR_STRATUM_PROXY !== 'v1' || !proxied)) { s.end('{"ok":false,"reason":"proxy_refused"}\\n'); return; }
      if (env.SHEAR_STRATUM_PROXY === 'v1' && !proxied) { s.end('{"ok":false,"reason":"proxy_refused"}\\n'); return; }
      // (holdMs: the first login is held that long, as a pool behind its node holds one, and
      // then told that the pool is syncing; the next is given a job.)
      logins += 1;
      if (cfg.holdMs > 0 && logins === 1) { setTimeout(() => s.end('{"ok":false,"reason":"pool_syncing"}\\n'), cfg.holdMs); return; }
      s.end(cfg.syncing ? '{"ok":false,"reason":"pool_syncing"}\\n' : '{"ok":true,"job":{"id":"j"}}\\n');
      return;
    }
  });
  s.on('error', () => {});
});
const stats = http.createServer((q, r) => {
  if (q.url === '/api/mempool') return r.end(JSON.stringify({ ok: true, pending: cfg.pending, tip: 5, nodesOnline: 1 }));
  r.end(JSON.stringify({ book: cfg.book }));
});
const [, sp] = env.SHEAR_STATS.split(':');
stratum.listen(Number(env.SHEAR_STRATUM), '127.0.0.1', () => stats.listen(Number(sp), '127.0.0.1', () => {
  process.stdout.write(JSON.stringify({ event: 'listening', book: cfg.book, port: Number(env.SHEAR_STRATUM) }) + '\\n');
}));
process.once('SIGTERM', () => setTimeout(() => { stratum.close(); stats.close(); process.exit(0); }, cfg.slowStop));
`);
  const tar = join(root, 'shear-pool-1.0.0-linux-x64.tar.gz');
  assert.equal(runSync('tar', ['-czf', tar, '-C', join(root, 'packsrc'), 'shear-pool-1.0.0-linux-x64']).status, 0);
  return tar;
}

function legKit(cfg = {}, treeOpts = {}) {
  const root = mkdtempSync(join(tmpdir(), 'pool-gate-leg-'));
  const tree = fakeTree(root, treeOpts);
  const tar = fakePack(root, cfg);
  const deny = join(root, 'deny.txt');
  writeFileSync(deny, 'opword\n');
  const env = { PATH: process.env.PATH, HOME: root, SHEAR_PACK_DENY: deny };
  const run = (args, more = {}) => runSync('bash', [gate, ...args], { cwd: tree, encoding: 'utf8', env: { ...env, ...more }, timeout: 120000 });
  const poolPid = (work) => Number(readFileSync(join(work, 'fake-pool.pid'), 'utf8'));
  const done = () => {
    for (const d of readdirSync(root)) {
      const f = join(root, d, 'fake-pool.pid');
      if (existsSync(f)) {
        const pid = Number(readFileSync(f, 'utf8'));
        // Only a stand-in pool of this kit: its command line names this kit's folder.
        let cmd = '';
        try {
          cmd = readFileSync(`/proc/${pid}/cmdline`, 'utf8');
        } catch {}
        if (pid > 1 && alive(pid) && cmd.includes(root)) process.kill(pid, 'SIGKILL');
      }
    }
    rmSync(root, { recursive: true, force: true });
  };
  return { root, tree, tar, deny, env, run, poolPid, done };
}

const PATHISH = /\/(home|root|Users|tmp)\/|file:\/\//;

test('the gate leg is a bash script that parses, and is kept executable', { skip: !posix }, () => {
  assert.ok(statSync(gate).mode & 0o100, 'executable');
  const r = runSync('bash', ['-n', gate], { encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
});

test('the gate leg refuses, before it starts anything, what it cannot run on, and says so on its last line', { skip: !posix }, () => {
  const work = mkdtempSync(join(tmpdir(), 'pool-gate-'));
  try {
    const run = (args, env = {}) => runSync('bash', [gate, ...args], { cwd: repo, encoding: 'utf8', env: { PATH: process.env.PATH, HOME: work, ...env } });
    // No arguments: the usage, exit 2, and still one JSON object as the last line.
    const bare = run([]);
    assert.equal(bare.status, 2);
    assert.match(bare.stderr, /usage: scripts\/pool_gate\.sh <pool pack \.tar\.gz> <sentinel host:port> <work folder> \[--keep\]/);
    assert.deepEqual(last(bare.stdout), { pool_gate: 'fail', step: 'args', reason: 'usage' });
    assert.deepEqual(last(run(['stop']).stdout), { pool_gate: 'fail', step: 'args', reason: 'usage' });
    // An archive that is not there, a Sentinel that is not host:port, a port out of range, a
    // pack of another platform: refused at the arguments.
    const tar = join(work, 'shear-pool-11.2.0-linux-x64.tar.gz');
    writeFileSync(tar, 'x');
    const cases = [
      [[join(work, 'none.tar.gz'), '127.0.0.1:30303', join(work, 'w')], 'args'],
      [[tar, 'no-port', join(work, 'w')], 'args'],
      [[tar, '127.0.0.1:99999', join(work, 'w')], 'args'],
      [[tar, '127.0.0.1:65536', join(work, 'w')], 'args'],
      [[tar, '127.0.0.1:0', join(work, 'w')], 'args'],
      [[join(work, 'shear-pool-11.2.0-win-x64.zip'), '127.0.0.1:30303', join(work, 'w')], 'args'],
    ];
    // (No deny file: a case the arguments let through stops at the deny step, before any run.)
    for (const [args, step] of cases) {
      const r = run(args);
      assert.equal(r.status, 1, r.stdout + r.stderr);
      assert.equal(last(r.stdout).pool_gate, 'fail', args.join(' '));
      assert.equal(last(r.stdout).step, step, args.join(' '));
    }
    assert.equal(existsSync(join(work, 'w')), false, 'no work folder is made for a refused argument');
    // The highest port passes the arguments.
    assert.equal(last(run([tar, '127.0.0.1:65535', join(work, 'w')]).stdout).step, 'deny');
    // No operator words for the release check: refused before the suite runs.
    const r = run([tar, '127.0.0.1:30303', join(work, 'w')]);
    assert.equal(r.status, 1, r.stdout + r.stderr);
    assert.deepEqual(last(r.stdout), { pool_gate: 'fail', step: 'deny', reason: 'SHEAR_PACK_DENY names no file' });
    // `stop` with no pool of its own running says so.
    const s = run(['stop', join(work, 'w')]);
    assert.equal(s.status, 1);
    assert.deepEqual(last(s.stdout), { pool_gate: 'fail', step: 'stop', reason: 'no pool.pid in the work folder' });
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});

test('the gate leg keeps its runs in its work folder, stops only the pool it started, and names the verifier\'s hash', () => {
  const text = readFileSync(gate, 'utf8');
  // Every folder the pool and its tests use is in the work folder: no shared temp folder.
  assert.doesNotMatch(text, /(^|[^\w$}])\/tmp\b/m);
  assert.match(text, /TMPDIR="\$W\/tmp"/);
  // The suite reads none of the caller's pool settings (a developer-book pool the suite starts
  // as a process would follow a SHEAR_SENTINEL it was handed): every SHEAR_ name is taken out
  // of its environment but the hash backend's, and each Sentinel node it dials is its own
  // fixture's. It is handed no verifier folder, as under `npm test`: the boot has its own.
  assert.match(text, /compgen -e/);
  assert.match(text, /\^SHEAR_\(HASH_BACKEND\|TEST_HASH_BACKEND\)\$/);
  assert.match(text, /env \$\{UNSET\[@\]\+"\$\{UNSET\[@\]\}"\} TMPDIR="\$W\/tmp" node --test /);
  assert.match(text, /SHEAR_VERIFY_DIR="\$W\/boot\/verify"/);
  assert.doesNotMatch(text, /SHEAR_VERIFY_DIR="\$W\/verify"/);
  assert.doesNotMatch(text, /SHEAR_SENTINEL=127\.0\.0\.1:1/);
  // The release check runs with the operator's words.
  assert.match(text, /pool\/pack\/pack_check\.py check "\$PACK" --work "\$W\/check" --require-deny/);
  // A pool it started is stopped by the PID it recorded, never by name, and never by whatever
  // a PID file names: `stop` and the start check first confirm the PID is still that pool.
  assert.doesNotMatch(text, /pkill|killall/);
  assert.doesNotMatch(text, /kill [^\n]*\$\(cat /);
  assert.match(text, /ours "\$pid" "\$start"/);
  // A PID is a plain positive number before anything reads or signals it: never 0, -1 or a group.
  assert.match(text, /\[\[ "\$pid" =~ \^\[1-9\]\[0-9\]\*\$ \]\]/);
  assert.doesNotMatch(text, /kill [^\n]*-- -/);
  assert.match(text, /trap [^\n]* EXIT/);
  // The pool boots from the pack's own launcher, with nothing of the caller's environment,
  // behind the PROXY v1 line the unit's front sends.
  assert.match(text, /env -i PATH=\/usr\/bin:\/bin /);
  assert.match(text, /SHEAR_STRATUM_PROXY=v1/);
  assert.match(text, /"\$P\/shear-pool"/);
  // Its pass names the head, the pack's hash and the verifier's, for the match with the
  // Sentinel pack's; no PID.
  assert.match(text, /"pool_gate":"pass"/);
  for (const k of ['head', 'pack_sha256', 'verifier_sha256', 'stratum', 'stats']) assert.ok(text.includes(`"${k}"`), k);
  assert.doesNotMatch(text, /"pid"/);
});

test('ca_p3_4_work_in_tree: a work folder inside the tree, or the tree itself, is refused as an argument, by its real path, and none is made', { skip: !posix }, () => {
  // The leg writes its work folder's files, and a work folder in the tree would be changes to
  // the tree: the leg would make it, then fail at the tree step for the wrong reason.
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'pool-gate-in-')));
  try {
    const tree = fakeTree(root);
    const tar = join(root, 'shear-pool-11.2.0-linux-x64.tar.gz');
    writeFileSync(tar, 'x');
    const deny = join(root, 'deny.txt');
    writeFileSync(deny, 'opword\n');
    const run = (work) => runSync('bash', [gate, tar, '127.0.0.1:30303', work], { cwd: tree, encoding: 'utf8', env: { PATH: process.env.PATH, HOME: root, SHEAR_PACK_DENY: deny } });
    // A link outside the tree to a folder in it, and an empty folder in it (git shows none).
    mkdirSync(join(tree, 'pool', 'empty'));
    runSync('ln', ['-s', join(tree, 'pool'), join(root, 'to-pool')]);
    const cases = [
      ['a new folder in the tree', join(tree, 'gate-w'), join(tree, 'gate-w')],
      ['a new folder, named from the tree', 'gate-w2', join(tree, 'gate-w2')],
      ['a new folder below a new one', join(tree, 'a', 'b'), join(tree, 'a')],
      ['an empty folder in the tree', join(tree, 'pool', 'empty'), join(tree, 'pool', 'empty', '.pool-gate-work')],
      ['a new folder through a link to the tree', join(root, 'to-pool', 'gate-w3'), join(tree, 'pool', 'gate-w3')],
      ['the tree itself', tree, join(tree, '.pool-gate-work')],
      ['the tree, as .', '.', join(tree, '.pool-gate-work')],
    ];
    for (const [why, work, made] of cases) {
      const r = run(work);
      assert.equal(r.status, 1, `${why}: ${r.stdout}${r.stderr}`);
      assert.deepEqual(last(r.stdout), { pool_gate: 'fail', step: 'args', reason: 'the work folder is in the tree: name one outside it' }, why);
      assert.equal(existsSync(made), false, `${why}: ${made} was made`);
      assert.equal(runSync('git', ['status', '--porcelain'], { cwd: tree, encoding: 'utf8' }).stdout, '', `${why}: the tree is left as it was`);
    }
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test('every array the leg expands may be empty: it is expanded in the form bash before 4.4 takes under set -u', () => {
  // On bash 4.3, "${A[@]}" of an empty array under `set -u` stops the script ("unbound
  // variable") with no JSON line; ${A[@]+"${A[@]}"} gives nothing instead.
  const text = readFileSync(gate, 'utf8');
  assert.match(text, /^set -uo pipefail$/m);
  const safe = /\$\{(\w+)\[@\]\+"\$\{\1\[@\]\}"\}/g;
  assert.ok([...text.matchAll(safe)].length >= 1, 'the suite step expands UNSET');
  const left = [...text.replace(safe, '').matchAll(/\$\{!?\w+\[[@*]\]\}/g)].map((m) => m[0]);
  assert.deepEqual(left, []);
});

test('`held` refuses a count of 0: a count is 1 or more', { skip: !posix }, () => {
  const work = mkdtempSync(join(tmpdir(), 'pool-gate-'));
  try {
    for (const n of ['0', '00', '-1']) {
      const r = runSync('bash', [gate, 'held', work, n], { cwd: repo, encoding: 'utf8', env: { PATH: process.env.PATH, HOME: work } });
      assert.equal(r.status, 2, `held ${n}: ${r.stdout}${r.stderr}`);
      assert.match(r.stderr, /^usage: [\s\S]*^ +scripts\/pool_gate\.sh held <work folder> <count> \[seconds\]$/m);
      assert.deepEqual(last(r.stdout), { pool_gate: 'fail', step: 'args', reason: 'usage' });
    }
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});

// A shell with job control needs a terminal: bash with none turns it off ("no job control in
// this shell"). util-linux script(1) gives the leg one.
const hasScript = linux && has('script');

test('a leg run under job control records the pool\'s own PID, which leads its own session', { skip: !hasScript }, () => {
  // With job control on (bash -i, or set -m) a job leads its process group, so setsid forks and
  // $! names a process that exits at once.
  const k = legKit();
  const q = (a) => `'${a.replace(/'/g, "'\\''")}'`;
  const onTty = (args) => runSync('script', ['-qec', ['bash', '-m', gate, ...args].map(q).join(' '), '/dev/null'], { cwd: k.tree, encoding: 'utf8', env: k.env, timeout: 120000, stdio: ['ignore', 'pipe', 'pipe'] });
  const lastJson = (out) => JSON.parse(out.split(/\r?\n/).filter((l) => l.startsWith('{')).pop());
  try {
    const work = join(k.root, 'w');
    const r = onTty([k.tar, '127.0.0.1:30303', work, '--keep']);
    assert.equal(r.status, 0, r.stdout + r.stderr);
    assert.equal(lastJson(r.stdout).pool_gate, 'pass');
    const [pid] = readFileSync(join(work, 'pool.pid'), 'utf8').trim().split(' ').map(Number);
    assert.equal(pid, k.poolPid(work), 'pool.pid names the pool itself');
    assert.ok(alive(pid));
    const cmd = readFileSync(`/proc/${pid}/cmdline`, 'utf8');
    assert.ok(cmd.includes(`${realpathSync(work)}/pack/`), 'its command line is in the work folder\'s pack');
    const stat = readFileSync(`/proc/${pid}/stat`, 'utf8');
    assert.equal(Number(stat.slice(stat.lastIndexOf(')') + 2).split(' ')[3]), pid, 'it leads its own session');
    // `restart` under job control records the new pool too, and `stop` ends it.
    const again = onTty(['restart', work]);
    assert.equal(again.status, 0, again.stdout + again.stderr);
    assert.equal(lastJson(again.stdout).pool_gate, 'restarted');
    const [second] = readFileSync(join(work, 'pool.pid'), 'utf8').trim().split(' ').map(Number);
    assert.equal(second, k.poolPid(work));
    assert.notEqual(second, pid);
    assert.deepEqual(last(k.run(['stop', work]).stdout), { pool_gate: 'stopped' });
    assert.equal(alive(second), false);
  } finally {
    k.done();
  }
});

test('the gate\'s suite runs the files of `npm test`, with its per-test timeout', () => {
  const text = readFileSync(gate, 'utf8');
  const npm = JSON.parse(readFileSync(join(repo, 'package.json'), 'utf8')).scripts.test;
  const words = npm.split(/\s+/).filter((w) => w.startsWith('pool/tests/') || w.startsWith('--test-timeout=') || w === '--test-concurrency=1');
  assert.ok(words.some((w) => w.startsWith('--test-timeout=')), 'npm test names a timeout');
  const line = text.split('\n').find((l) => /node --test /.test(l));
  assert.ok(line, 'the gate runs node --test');
  for (const w of words) assert.ok(line.split(/\s+/).includes(w), w);
  assert.doesNotMatch(line, /pool\/tests\/\*\.js/);
});

test('the suite step runs with none of the caller\'s NODE_ settings: a skip pattern or a test context left in the shell cannot pass a failing suite', { skip: !linux }, () => {
  // NODE_OPTIONS=--test-skip-pattern=. skips every case in each file's own process, and the
  // file is then counted as passed; NODE_TEST_CONTEXT makes node --test run no file at all.
  // Either would turn a failing suite into `# fail 0` and a pass line.
  const k = legKit({}, { failing: true });
  try {
    for (const [i, more] of [{}, { NODE_OPTIONS: '--test-skip-pattern=.' }, { NODE_TEST_CONTEXT: 'child-v8' }].entries()) {
      const work = join(k.root, `w${i}`);
      const r = k.run([k.tar, '127.0.0.1:30303', work], more);
      const name = Object.keys(more)[0] ?? 'no NODE_ setting';
      assert.equal(r.status, 1, `${name}: ${r.stdout}${r.stderr}`);
      assert.equal(last(r.stdout).pool_gate, 'fail', name);
      assert.equal(last(r.stdout).step, 'suite', name);
      assert.match(readFileSync(join(work, 'suite.log'), 'utf8'), /^# fail 1$/m, name);
    }
  } finally {
    k.done();
  }
});

test('the gate leg names no address but loopback: the PROXY line\'s address is put together when it runs', () => {
  const text = readFileSync(gate, 'utf8');
  const lines = text.split('\n');
  // Line numbers only: an address itself is never printed.
  const v4 = lines.flatMap((l, i) => ([...l.matchAll(/(?<![\d.])\d{1,3}(?:\.\d{1,3}){3}(?![\d.])/g)].some((m) => m[0] !== '127.0.0.1') ? [i + 1] : []));
  assert.deepEqual(v4, [], 'IPv4 address lines');
  const v6 = lines.flatMap((l, i) => ([...l.matchAll(/(?<![\w:])(?:[0-9a-f]{0,4}:){2,7}[0-9a-f]{0,4}(?![\w:])/gi)].some((m) => m[0].includes('::') || m[0].split(':').length === 8) ? [i + 1] : []));
  assert.deepEqual(v6, [], 'IPv6 address lines');
  // The login still sends a PROXY v1 line that names a TCP4 address.
  assert.match(text, /"PROXY TCP4 " \+ /);
});

test('a leg passes in a tree whose tests sit beside a helper module, and runs only the test files', { skip: !linux }, () => {
  const k = legKit({}, { helper: true });
  try {
    const work = join(k.root, 'w');
    const r = k.run([k.tar, '127.0.0.1:30303', work]);
    assert.equal(r.status, 0, r.stdout + r.stderr);
    assert.equal(last(r.stdout).pool_gate, 'pass');
    assert.match(readFileSync(join(work, 'suite.log'), 'utf8'), /^# pass 2$/m);
  } finally {
    k.done();
  }
});

test('the gate\'s login goes through the pack\'s PROXY v1 reader, as behind the unit\'s front', { skip: !linux }, () => {
  const k = legKit({ needProxy: true });
  try {
    const r = k.run([k.tar, '127.0.0.1:30303', join(k.root, 'w')]);
    assert.equal(r.status, 0, r.stdout + r.stderr);
    assert.equal(last(r.stdout).pool_gate, 'pass');
  } finally {
    k.done();
  }
});

test('the gate\'s login waits as long as a miner does: a login the pool holds to the end of its hold is asked again, and the leg passes', { skip: !linux }, async () => {
  const { LOGIN_HOLD_MS } = await import('../src/shear_login.js');
  const { DIAL_MS } = await import('../../sheark-miner/quill/pool.js');
  // A pool that holds the first login a little longer than its hold, then says it is syncing.
  const k = legKit({ holdMs: LOGIN_HOLD_MS + 200 });
  try {
    const r = k.run([k.tar, '127.0.0.1:30303', join(k.root, 'w')]);
    assert.equal(r.status, 0, r.stdout + r.stderr);
    assert.equal(last(r.stdout).pool_gate, 'pass');
  } finally {
    k.done();
  }
  // And the wait in the script, against the pool's hold and the miner's own wait.
  const waits = [...readFileSync(gate, 'utf8').matchAll(/no_answer[^\n]*\), (\d+)\);/g)].map((m) => Number(m[1]));
  assert.deepEqual(waits, [DIAL_MS], 'the login of the gate waits as a miner does');
  assert.ok(waits[0] >= LOGIN_HOLD_MS + 5_000);
});

test('the login leg of the gate ends by the clock: ten minutes, however long each login is held', () => {
  const text = readFileSync(gate, 'utf8');
  assert.doesNotMatch(text, /for _ in \$\(seq 1 300\); do\n    ans=/);
  assert.match(text, /LOGIN_END=\$\(\( \$\(date \+%s\) \+ 600 \)\)\n  while \[ "\$\(date \+%s\)" -lt "\$LOGIN_END" \]; do\n    ans=/);
});

test('a pool that is syncing past the ten minutes fails the leg: its login is asked again until the bound, and no more', { skip: !linux }, () => {
  const k = legKit({ syncing: true });
  try {
    // A stand-in for `date`, first on the leg's PATH: each time it is asked it is 250 s later, so
    // the ten minutes are over at the third look after the start.
    const bin = join(k.root, 'bin');
    mkdirSync(bin);
    writeFileSync(join(bin, 'date'), '#!/bin/sh\nn=$(cat "$0.asked" 2>/dev/null || echo 0)\nn=$((n + 1))\necho "$n" > "$0.asked"\necho $((1800000000 + n * 250))\n');
    chmodSync(join(bin, 'date'), 0o755);
    const work = join(k.root, 'w');
    const r = k.run([k.tar, '127.0.0.1:30303', work], { PATH: `${bin}:${process.env.PATH}` });
    assert.equal(r.status, 1, r.stdout + r.stderr);
    assert.deepEqual(last(r.stdout), { pool_gate: 'fail', step: 'boot', reason: 'a login was not given a job: pool_syncing' });
    assert.equal(readFileSync(join(bin, 'date.asked'), 'utf8'), '4\n', 'the start, two looks within the ten minutes, one past them');
    assert.equal(alive(k.poolPid(work)), false, 'the pool is gone when the leg returns');
  } finally {
    k.done();
  }
});

test('a pool that never answers a login fails the leg: no_answer, once the login has waited its time', { skip: !linux }, () => {
  // (A minute: longer than the login of the gate waits.)
  const k = legKit({ holdMs: 60_000 });
  try {
    const work = join(k.root, 'w');
    const r = k.run([k.tar, '127.0.0.1:30303', work]);
    assert.equal(r.status, 1, r.stdout + r.stderr);
    assert.deepEqual(last(r.stdout), { pool_gate: 'fail', step: 'boot', reason: 'a login was not given a job: no_answer' });
    assert.equal(alive(k.poolPid(work)), false, 'the pool is gone when the leg returns');
  } finally {
    k.done();
  }
});

test('the boot starts on an empty verifier folder of its own, whatever the suite left', { skip: !linux }, () => {
  const k = legKit({}, { leaveChain: true });
  try {
    const work = join(k.root, 'w');
    const r = k.run([k.tar, '127.0.0.1:30303', work]);
    assert.equal(r.status, 0, r.stdout + r.stderr);
    assert.equal(last(r.stdout).pool_gate, 'pass');
  } finally {
    k.done();
  }
});

test('the fail line holds no path when the pool dies with one on its error output', { skip: !linux }, () => {
  const k = legKit({ crash: true });
  try {
    const r = k.run([k.tar, '127.0.0.1:30303', join(k.root, 'w')]);
    assert.equal(r.status, 1, r.stdout + r.stderr);
    const end = last(r.stdout);
    assert.equal(end.pool_gate, 'fail');
    assert.equal(end.step, 'boot');
    const line = r.stdout.trim().split('\n').pop();
    assert.doesNotMatch(line, PATHISH);
    assert.equal(line.includes(k.root), false, 'no work path');
    assert.equal(line.includes(tmpdir()), false, 'no machine path');
  } finally {
    k.done();
  }
});

test('a failed boot leaves no pool: the leg waits for the pool it started to exit', { skip: !linux }, () => {
  const k = legKit({ book: 'shear-regtest-q1', slowStop: 1500 });
  try {
    const work = join(k.root, 'w');
    const r = k.run([k.tar, '127.0.0.1:30303', work]);
    assert.equal(r.status, 1, r.stdout + r.stderr);
    assert.equal(last(r.stdout).step, 'boot');
    assert.equal(alive(k.poolPid(work)), false, 'the pool is gone when the leg returns');
    assert.equal(existsSync(join(work, 'pool.pid')), false);
  } finally {
    k.done();
  }
});

test('an interrupted leg stops and waits for its pool, and its last line says so', { skip: !linux }, async () => {
  const k = legKit({ syncing: true, slowStop: 1000 });
  try {
    const work = join(k.root, 'w');
    const child = spawn('bash', [gate, k.tar, '127.0.0.1:30303', work], { cwd: k.tree, env: k.env, stdio: ['ignore', 'pipe', 'pipe'] });
    let out = '';
    child.stdout.on('data', (d) => { out += d; });
    child.stderr.on('data', () => {});
    const exited = new Promise((r) => child.on('exit', (code, signal) => r({ code, signal })));
    // Wait until the pool listens and the leg is in its login loop.
    for (let i = 0; i < 200 && !(existsSync(join(work, 'pool.out')) && readFileSync(join(work, 'pool.out'), 'utf8').includes('listening')); i++) await sleepMs(100);
    await sleepMs(1500);
    const pid = k.poolPid(work);
    assert.ok(alive(pid), 'the pool runs');
    child.kill('SIGTERM');
    const end = await exited;
    assert.equal(end.code, 1, JSON.stringify(end) + out);
    assert.equal(last(out).pool_gate, 'fail');
    assert.equal(alive(pid), false, 'the pool is gone when the leg returns');
    assert.equal(existsSync(join(work, 'pool.pid')), false);
  } finally {
    k.done();
  }
});

test('a kept pool is named without a PID, and `stop` ends it by the work folder alone', { skip: !linux }, () => {
  const k = legKit();
  try {
    const work = join(k.root, 'w');
    const r = k.run([k.tar, '127.0.0.1:30303', work, '--keep']);
    assert.equal(r.status, 0, r.stdout + r.stderr);
    const end = last(r.stdout);
    assert.equal(end.pool_gate, 'pass');
    assert.equal('pid' in end, false, 'no PID in the pass line');
    assert.doesNotMatch(r.stdout.trim().split('\n').pop(), /"pid"/);
    const pid = k.poolPid(work);
    assert.ok(alive(pid));
    // A second leg on that folder is refused while its pool runs.
    const again = k.run([k.tar, '127.0.0.1:30303', work]);
    assert.equal(again.status, 1);
    assert.equal(last(again.stdout).step, 'args');
    assert.ok(alive(pid));
    const s = k.run(['stop', work]);
    assert.equal(s.status, 0, s.stdout + s.stderr);
    assert.deepEqual(last(s.stdout), { pool_gate: 'stopped' });
    assert.equal(alive(pid), false);
    assert.equal(existsSync(join(work, 'pool.pid')), false);
  } finally {
    k.done();
  }
});

// For the gate's live check that a pool started again holds the open transactions of its
// Sentinel node before their first block: `restart` starts the kept pool again, from the same
// unpacked pack on the same ports, and `held` reads what it holds.
test('`restart` starts a kept pool again on the same ports, from the same pack, and it is given work again', { skip: !linux }, () => {
  const k = legKit();
  try {
    const work = join(k.root, 'w');
    const r = k.run([k.tar, '127.0.0.1:30303', work, '--keep']);
    assert.equal(r.status, 0, r.stdout + r.stderr);
    const kept = last(r.stdout);
    const first = k.poolPid(work);
    const again = k.run(['restart', work]);
    assert.equal(again.status, 0, again.stdout + again.stderr);
    assert.deepEqual(last(again.stdout), { pool_gate: 'restarted', stratum: kept.stratum, stats: kept.stats });
    assert.doesNotMatch(again.stdout + again.stderr, PATHISH);
    const second = k.poolPid(work);
    assert.notEqual(second, first);
    assert.equal(alive(first), false, 'the first pool is gone');
    assert.ok(alive(second));
    const [pid] = readFileSync(join(work, 'pool.pid'), 'utf8').trim().split(' ');
    assert.equal(Number(pid), second);
    // It is the leg's pool: `stop` ends it.
    const s = k.run(['stop', work]);
    assert.deepEqual(last(s.stdout), { pool_gate: 'stopped' });
    assert.equal(alive(second), false);
  } finally {
    k.done();
  }
});

test('`restart` and `held` refuse a work folder whose pool is not running, and signal nothing', { skip: !linux }, () => {
  const k = legKit();
  try {
    const work = join(k.root, 'w');
    const none = k.run(['restart', join(k.root, 'nowhere')]);
    assert.equal(none.status, 1);
    assert.equal(last(none.stdout).step, 'restart');
    const r = k.run([k.tar, '127.0.0.1:30303', work, '--keep']);
    assert.equal(r.status, 0, r.stdout + r.stderr);
    const pid = k.poolPid(work);
    assert.deepEqual(last(k.run(['stop', work]).stdout), { pool_gate: 'stopped' });
    for (const args of [['restart', work], ['held', work, '1']]) {
      const x = k.run(args);
      assert.equal(x.status, 1, x.stdout + x.stderr);
      assert.equal(last(x.stdout).step, args[0]);
      assert.doesNotMatch(x.stdout + x.stderr, PATHISH);
    }
    assert.equal(alive(pid), false);
    // A count that is not a whole number is a usage fault.
    assert.equal(k.run(['held', work, 'two']).status, 2);
  } finally {
    k.done();
  }
});

test('`held` names what the kept pool holds once it holds as many as asked, and fails in its time if it holds fewer', { skip: !linux }, () => {
  const k = legKit({ pending: 2 });
  try {
    const work = join(k.root, 'w');
    const r = k.run([k.tar, '127.0.0.1:30303', work, '--keep']);
    assert.equal(r.status, 0, r.stdout + r.stderr);
    const h = k.run(['held', work, '2']);
    assert.equal(h.status, 0, h.stdout + h.stderr);
    assert.deepEqual(last(h.stdout), { pool_gate: 'held', pending: 2, tip: 5, nodesOnline: 1 });
    const from = Date.now();
    const short = k.run(['held', work, '3', '2']);
    assert.equal(short.status, 1, short.stdout + short.stderr);
    assert.deepEqual(last(short.stdout), { pool_gate: 'fail', step: 'held', reason: 'the pool holds 2 open transactions, not 3, after 2 s' });
    assert.ok(Date.now() - from < 15_000);
    // Started again, it holds them again.
    assert.equal(k.run(['restart', work]).status, 0);
    assert.equal(last(k.run(['held', work, '2']).stdout).pending, 2);
    k.run(['stop', work]);
  } finally {
    k.done();
  }
});

test('`stop` of a dead pool clears pool.pid, and the next leg on that folder runs', { skip: !linux }, () => {
  const k = legKit();
  try {
    const work = join(k.root, 'w');
    const first = k.run([k.tar, '127.0.0.1:30303', work, '--keep']);
    assert.equal(first.status, 0, first.stdout + first.stderr);
    // The kept pool dies on its own (by its own PID, as a crash would).
    const pid = k.poolPid(work);
    process.kill(pid, 'SIGKILL');
    for (let i = 0; i < 50 && alive(pid); i++) runSync('sleep', ['0.1']);
    const s = k.run(['stop', work]);
    assert.equal(s.status, 1, s.stdout + s.stderr);
    assert.equal(last(s.stdout).step, 'stop');
    assert.equal(existsSync(join(work, 'pool.pid')), false, 'pool.pid is removed');
    const next = k.run([k.tar, '127.0.0.1:30303', work]);
    assert.equal(next.status, 0, next.stdout + next.stderr);
    assert.equal(last(next.stdout).pool_gate, 'pass');
    // A pool.pid left by a dead pool does not stop a new leg either: it is removed with a line.
    writeFileSync(join(work, 'pool.pid'), `${pid}\n`);
    const after = k.run([k.tar, '127.0.0.1:30303', work]);
    assert.equal(after.status, 0, after.stdout + after.stderr);
    assert.match(after.stderr, /pool\.pid/);
  } finally {
    k.done();
  }
});

test('`stop` refuses a PID that is not the pool the leg started, and signals nothing', { skip: !linux }, () => {
  const k = legKit();
  const other = spawn('sleep', ['60'], { stdio: 'ignore' });
  try {
    const work = join(k.root, 'w');
    mkdirSync(work);
    // (A PID file that names 0 or a negative number is refused by its form before any signal:
    // a text rule below, never run here.)
    for (const named of [`${other.pid}\n`, `${other.pid} 1\n`, 'x\n']) {
      writeFileSync(join(work, 'pool.pid'), named);
      const s = runSync('bash', [gate, 'stop', work], { cwd: k.tree, encoding: 'utf8', env: k.env, timeout: 60000 });
      assert.equal(s.status, 1, named + s.stdout + s.stderr);
      assert.equal(last(s.stdout).pool_gate, 'fail', named);
      assert.equal(last(s.stdout).step, 'stop', named);
      assert.ok(alive(other.pid), `the other process lives (${named.trim()})`);
      assert.equal(existsSync(join(work, 'pool.pid')), false, 'the foreign pool.pid is removed');
    }
  } finally {
    other.kill('SIGKILL');
    k.done();
  }
});

test('a work folder the leg did not make is refused, and nothing in it is removed', { skip: !linux }, () => {
  const k = legKit();
  try {
    const theirs = join(k.root, 'theirs');
    mkdirSync(join(theirs, 'pack'), { recursive: true });
    writeFileSync(join(theirs, 'pack/keep.txt'), 'keep\n');
    mkdirSync(join(theirs, 'verify'));
    writeFileSync(join(theirs, 'verify/keep.txt'), 'keep\n');
    const r = k.run([k.tar, '127.0.0.1:30303', theirs]);
    assert.equal(r.status, 1, r.stdout + r.stderr);
    assert.equal(last(r.stdout).step, 'args');
    assert.equal(readFileSync(join(theirs, 'pack/keep.txt'), 'utf8'), 'keep\n');
    assert.equal(readFileSync(join(theirs, 'verify/keep.txt'), 'utf8'), 'keep\n');
    // A folder that is there and empty is taken, and the leg's own folder is taken again.
    const empty = join(k.root, 'empty');
    mkdirSync(empty);
    assert.equal(k.run([k.tar, '127.0.0.1:30303', empty]).status, 0);
    const again = k.run([k.tar, '127.0.0.1:30303', empty]);
    assert.equal(again.status, 0, again.stdout + again.stderr);
  } finally {
    k.done();
  }
});

test('the repo\'s README names the gate leg, and the packs\' example starts', () => {
  const top = readFileSync(join(repo, 'README.md'), 'utf8');
  assert.match(top, /`scripts\/pool_gate\.sh`: the pool's leg of the mainnet launch gate/);
  assert.match(top, /`restart` starts a kept pool again from the same pack and ports, and `held` waits until it holds as many open transactions as named/);
  assert.match(top, /macOS build script\), each with an example start/);
});

// A pool that ends between the gate's look at it and its read of its command line leaves no
// /proc entry. The gate then says nothing: a shell's own "No such file" line would name the
// machine's path in the gate's output. (Seen once on a busy test host, in `restart`.)
test('the gate reads a process that has just gone without a word', { skip: !has('bash') }, () => {
  const text = readFileSync(gate, 'utf8');
  const body = text.match(/^ours\(\) \{\n[\s\S]*?\n\}\n/m);
  assert.ok(body, 'the gate has ours()');
  const r = runSync('bash', ['-c', `W=/nowhere\nrunning() { return 0; }\nstart_of() { echo 7; }\n${body[0]}\nours 4194000 7; echo "rc=$?"`], { encoding: 'utf8' });
  assert.equal(r.stdout, 'rc=1\n');
  assert.equal(r.stderr, '', 'nothing on stderr');
  // Every read of a /proc file in the gate turns the shell's word away before it opens the file.
  assert.deepEqual(text.split('\n').filter((l) => /<\s*"?\/proc\//.test(l) && !/2>\/dev\/null\s*<\s*"?\/proc\//.test(l)), []);
});
