// The community node installers and the release check, at their edges: an upgrade restarts the
// node and keeps a unit its operator changed; the installed folders can be entered by the
// node's user whatever the umask; an empty --root is not a real install; a signature is "ok"
// only when a tool said so, "bad" only when a tool that can read it said so, and otherwise the
// run stops as not checked; and what the docs say is what the files hold.
import test from 'node:test';
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { chmodSync, copyFileSync, existsSync, lstatSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..');
const VERIFY = join(ROOT, 'scripts', 'release', 'verify-release.sh');
const INSTALL = join(ROOT, 'sentinel', 'pack', 'community', 'install-linux.sh');
const UNIT = readFileSync(join(ROOT, 'sentinel', 'pack', 'shear-sentinel.service'), 'utf8');
const sha = (bytes) => createHash('sha256').update(bytes).digest('hex');
const run = (script, args, opts = {}) => spawnSync('bash', [script, ...args], { encoding: 'utf8', timeout: 120_000, ...opts });
const text = (...parts) => readFileSync(join(ROOT, ...parts), 'utf8');

let top = null;
test.before(() => { top = mkdtempSync(join(tmpdir(), 'shear-community-install-')); });
test.after(() => { if (top) rmSync(top, { recursive: true, force: true }); });

// A tarball shaped like the Linux pack, with its sums file beside it.
function pack(name, unit = UNIT, glibc = '2.4\n') {
  const dir = join(top, name);
  const base = 'shear-sentinel-9.9.9-linux-x64';
  const stage = join(dir, 'stage', base);
  mkdirSync(stage, { recursive: true });
  writeFileSync(join(stage, 'shear-sentinel'), '#!/bin/sh\necho node\n');
  chmodSync(join(stage, 'shear-sentinel'), 0o755);
  writeFileSync(join(stage, 'shear-sentinel.service'), unit);
  mkdirSync(join(stage, 'sentinel', 'bin'), { recursive: true });
  writeFileSync(join(stage, 'sentinel', 'bin', 'shear-sentinel.js'), '// the program\n');
  mkdirSync(join(stage, 'runtime'));
  if (glibc !== null) writeFileSync(join(stage, 'runtime', 'GLIBC'), glibc);
  // (As the release tarball is made: files only, no entry for a folder, so the one who unpacks
  // makes the folders.)
  const files = ['shear-sentinel', 'shear-sentinel.service', 'sentinel/bin/shear-sentinel.js', ...(glibc === null ? [] : ['runtime/GLIBC'])].map((f) => `${base}/${f}`);
  const tar = spawnSync('tar', ['-czf', join(dir, `${base}.tar.gz`), '-C', join(dir, 'stage'), ...files], { encoding: 'utf8', timeout: 60_000 });
  assert.equal(tar.status, 0, tar.stderr);
  rmSync(join(dir, 'stage'), { recursive: true, force: true });
  writeFileSync(join(dir, 'SHA256SUMS.txt'), `${sha(readFileSync(join(dir, `${base}.tar.gz`)))}  ${base}.tar.gz\n`);
  return join(dir, `${base}.tar.gz`);
}

test('an upgrade with --start stops the node, puts the pack in and starts it; without it nothing of the service is touched', () => {
  const tarball = pack('restart');
  const root = join(top, 'restart-root');
  const first = run(INSTALL, [tarball, '--root', root, '--start']);
  assert.equal(first.status, 0, first.stdout + first.stderr);
  // A dry run names what a real one runs, in order.
  const plan = first.stdout.split('\n').filter((l) => l.startsWith('would run: ')).map((l) => l.slice(11));
  assert.deepEqual(plan.filter((l) => l.startsWith('systemctl')), ['systemctl stop shear-sentinel.service', 'systemctl daemon-reload', 'systemctl enable shear-sentinel.service', 'systemctl start shear-sentinel.service']);
  const quiet = run(INSTALL, [tarball, '--root', root]);
  assert.equal(quiet.status, 0, quiet.stdout + quiet.stderr);
  assert.deepEqual(quiet.stdout.split('\n').filter((l) => l.startsWith('would run: systemctl')), ['would run: systemctl daemon-reload']);
  assert.match(quiet.stdout, /installed, not started\./);
  // A real run without --start does not swap the pack under a node that is running.
  const script = readFileSync(INSTALL, 'utf8');
  assert.ok(script.indexOf('systemctl is-active --quiet shear-sentinel.service') > 0 && script.indexOf('systemctl is-active --quiet shear-sentinel.service') < script.indexOf('mv "$OPT" "$OLD"'));
  assert.match(script, /the node is running\. Give --start/);
});

test('an upgrade keeps a unit the operator changed, and says so; a unit as the pack before left it is replaced', () => {
  const tarball = pack('unit');
  const root = join(top, 'unit-root');
  const unit = join(root, 'etc', 'systemd', 'system', 'shear-sentinel.service');
  assert.equal(run(INSTALL, [tarball, '--root', root]).status, 0);
  assert.equal(readFileSync(unit, 'utf8'), UNIT);
  // The next release's unit differs; the operator did not touch theirs: it is replaced.
  const next = pack('unit-next', `${UNIT}# a later release\n`);
  const plain = run(INSTALL, [next, '--root', root]);
  assert.equal(plain.status, 0, plain.stdout + plain.stderr);
  assert.equal(readFileSync(unit, 'utf8'), `${UNIT}# a later release\n`);
  assert.equal(existsSync(`${unit}.new`), false);
  // The operator adds a proxy to the unit. The upgrade leaves it as it is.
  const mine = readFileSync(unit, 'utf8').replace(/^(ExecStart=.*)$/m, '$1 --proxy 127.0.0.1:9050');
  assert.notEqual(mine, readFileSync(unit, 'utf8'));
  writeFileSync(unit, mine);
  const kept = run(INSTALL, [tarball, '--root', root]);
  assert.equal(kept.status, 0, kept.stdout + kept.stderr);
  assert.equal(readFileSync(unit, 'utf8'), mine, 'the operator\'s unit is as they left it');
  assert.equal(readFileSync(`${unit}.new`, 'utf8'), UNIT, 'the pack\'s unit is beside it');
  assert.match(kept.stdout, /your own shear-sentinel\.service was kept/);
});

test('whatever the umask, the node\'s user can enter what was installed; an empty --root is refused', () => {
  const tarball = pack('umask');
  const root = join(top, 'umask-root');
  const r = spawnSync('bash', ['-c', 'umask 077; exec bash "$0" "$@"', INSTALL, tarball, '--root', root], { encoding: 'utf8', timeout: 120_000 });
  assert.equal(r.status, 0, r.stdout + r.stderr);
  for (const p of [join(root, 'opt'), join(root, 'opt', 'shear-sentinel'), join(root, 'opt', 'shear-sentinel', 'sentinel'), join(root, 'opt', 'shear-sentinel', 'sentinel', 'bin'), join(root, 'opt', 'shear-sentinel', 'shear-sentinel'), join(root, 'etc', 'systemd', 'system', 'shear-sentinel.service')]) {
    const mode = statSync(p).mode & 0o777;
    assert.equal(mode & 0o005, statSync(p).isDirectory() || p.endsWith('shear-sentinel') ? 0o005 : 0o004, `${p} is ${mode.toString(8)}`);
  }
  const empty = run(INSTALL, [tarball, '--root', '']);
  assert.equal(empty.status, 2);
  assert.match(empty.stderr, /--root needs a folder/);
});

// A PATH that holds the tools the script needs and only the signature tools the test puts
// there: each of those answers as told.
function toolbox(name, tools, without = []) {
  const bin = join(top, name);
  mkdirSync(bin, { recursive: true });
  for (const tool of ['gzip', 'bash', 'sh', 'awk', 'sort', 'sha256sum', 'basename', 'dirname', 'mktemp', 'rm', 'sed', 'cat', 'tr', 'wc', 'find', 'grep', 'cut', 'head', 'tail', 'ls', 'env', 'uniq', 'comm', 'diff', 'stat', 'date', 'mkdir', 'mv', 'cp', 'ln', 'readlink', 'touch', 'chmod', 'id', 'tar', 'install', 'cmp', 'getconf']) {
    const at = spawnSync('bash', ['-c', `command -v ${tool}`], { encoding: 'utf8', timeout: 10_000 }).stdout.trim();
    if (at.startsWith('/') && !without.includes(tool)) symlinkSync(at, join(bin, tool));
  }
  for (const [tool, body] of Object.entries(tools)) {
    writeFileSync(join(bin, tool), `#!${join(bin, 'sh')}\n${body}\n`);
    chmodSync(join(bin, tool), 0o755);
  }
  return bin;
}
const GPG = (rc) => `case "$*" in *--verify*) exit ${rc} ;; esac\nexit 0`;
const SIGNIFY = (rc) => `[ $# -eq 0 ] && { echo "usage: signify -V [-eqz] [-p pubkey] [-t keytype] [-x sigfile] -m message" >&2; exit 1; }\nexit ${rc}`;

test('a signature: ok when the tool says so, bad when the tool for it says so, and not checked (the run stops) when that tool is not there', () => {
  const dir = join(top, 'signed');
  mkdirSync(dir, { recursive: true });
  writeFileSync(join(dir, 'a.zip'), 'x');
  writeFileSync(join(dir, 'SHA256SUMS.txt'), `${sha(Buffer.from('x'))}  a.zip\n`);
  const key = join(dir, 'key');
  writeFileSync(key, 'key');
  for (const ext of ['asc', 'sig', 'minisig']) writeFileSync(join(dir, `SHA256SUMS.txt.${ext}`), 'signature');
  const check = (ext, tools) => {
    const bin = toolbox(`bin-${ext}-${Object.keys(tools).join('-') || 'none'}-${Object.values(tools).map((b) => sha(Buffer.from(b)).slice(0, 6)).join('')}`, tools);
    return run(VERIFY, ['--dir', dir, '--sig', join(dir, `SHA256SUMS.txt.${ext}`), '--key', key], { env: { PATH: bin, HOME: top } });
  };
  const ok = (r, what) => { assert.equal(r.status, 0, `${what}: ${r.stdout}${r.stderr}`); assert.match(r.stdout, /signature ok: /); assert.match(r.stdout, /all good\n$/); };
  const bad = (r, what) => { assert.equal(r.status, 1, `${what}: ${r.stdout}${r.stderr}`); assert.match(r.stdout, /BAD SIGNATURE: /); assert.doesNotMatch(r.stdout, /all good/); };
  const unchecked = (r, what) => { assert.equal(r.status, 2, `${what}: ${r.stdout}${r.stderr}`); assert.match(r.stderr, /the signature was not checked/); assert.doesNotMatch(r.stdout, /all good|BAD SIGNATURE|signature ok/); };
  ok(check('asc', { gpg: GPG(0) }), 'gpg says ok');
  bad(check('asc', { gpg: GPG(1) }), 'gpg says no');
  unchecked(check('asc', {}), 'no gpg');
  // gpgv alone cannot check a signature against a key file given here.
  unchecked(check('asc', { gpgv: 'exit 0' }), 'gpgv alone');
  ok(check('sig', { 'signify-openbsd': SIGNIFY(0) }), 'signify-openbsd says ok');
  ok(check('sig', { signify: SIGNIFY(0) }), 'signify says ok');
  bad(check('sig', { signify: SIGNIFY(1) }), 'signify says no');
  unchecked(check('sig', { minisign: 'exit 0' }), 'a signify signature and only minisign');
  // Another program of the name signify, which is not the signature tool.
  unchecked(check('sig', { signify: 'echo "usage: signify [options] file" >&2; exit 0' }), 'another signify');
  ok(check('minisig', { minisign: 'exit 0' }), 'minisign says ok');
  bad(check('minisig', { minisign: 'exit 1' }), 'minisign says no');
  unchecked(check('minisig', { signify: SIGNIFY(0) }), 'a minisign signature and only signify');
});

test('the scripts and the docs say what is so', () => {
  const verify = text('scripts', 'release', 'verify-release.sh');
  // (An awk of some systems has no {n}: the sum's length is counted.)
  assert.doesNotMatch(verify, /\{64\}/);
  const audit = text('docs', 'NO-KILL-SWITCH-AUDIT.md');
  assert.doesNotMatch(audit, /this branch|nothing from the\s+environment but/);
  assert.match(audit, /SHEAR_HASH_AHEAD/);
  const deps = text('sentinel', 'pack', 'DEPENDENCIES.md');
  assert.match(deps, /peers\.json/);
  assert.match(text('sentinel', 'pack', 'README.txt'), /--seed/);
  const book = text('docs', 'COMMUNITY-NODE.md');
  assert.match(book, /port 30303[^.]*\./);
  assert.match(book, /--seed[^\n]*\n?[^\n]*(told|passed on)/i);
  // Every environment name the audit says the node reads is one the code reads, and the other way.
  const named = new Set(audit.match(/\bSHEAR_[A-Z_]+\b/g) ?? []);
  for (const n of named) {
    const hit = ['crypto', 'crypto/qr', 'sentinel/src', 'sentinel/bin'].some((d) => readdirSync(join(ROOT, d)).some((f) => f.endsWith('.js') && readFileSync(join(ROOT, d, f), 'utf8').includes(n)));
    assert.ok(hit, `${n} is read by the node`);
  }
});

test('a real run, with the service manager stood in for: --start stops the node before the pack is moved and starts it after; without it a node that runs is left alone', () => {
  const tarball = pack('real');
  const prefix = join(top, 'real-prefix');
  const log = join(top, 'real-log');
  const running = join(top, 'real-running');
  // Stand-ins that write down what they were asked, and what was under opt/ at that time.
  const note = `echo "$(basename "$0") $* | $(ls "${prefix}/opt" 2>/dev/null | tr '\n' ' ')" >> "${log}"`;
  const bin = toolbox('bin-real', {
    systemctl: `${note}\ncase "$1" in is-active) [ -e "${running}" ] ;; *) exit 0 ;; esac`,
    useradd: `${note}\nexit 0`,
    id: 'case "$1" in -u) echo 0 ;; *) exit 1 ;; esac',
  }, ['id']);
  const real = (args) => run(INSTALL, [tarball, '--prefix', prefix, ...args], { env: { PATH: bin, HOME: top } });
  const calls = () => (existsSync(log) ? readFileSync(log, 'utf8').trim().split('\n') : []);
  // A first install with --start.
  const first = real(['--start']);
  assert.equal(first.status, 0, first.stdout + first.stderr);
  assert.deepEqual(calls().map((l) => l.split(' | ')[0]), ['systemctl show --property=Version', 'systemctl is-active --quiet shear-sentinel.service', 'useradd --system --user-group --home-dir /var/lib/shear --shell /usr/sbin/nologin shear', 'systemctl daemon-reload', 'systemctl enable shear-sentinel.service', 'systemctl start shear-sentinel.service']);
  assert.match(first.stdout, /started\./);
  assert.equal(existsSync(join(prefix, 'opt', 'shear-sentinel', 'shear-sentinel')), true);
  // The node runs. Without --start nothing is moved and nothing of the service is asked but whether it runs.
  writeFileSync(running, '');
  rmSync(log);
  const refused = real([]);
  assert.equal(refused.status, 2, refused.stdout + refused.stderr);
  assert.match(refused.stderr, /the node is running\. Give --start/);
  assert.deepEqual(calls().map((l) => l.split(' | ')[0]), ['systemctl show --property=Version', 'systemctl is-active --quiet shear-sentinel.service']);
  assert.deepEqual(readdirSync(join(prefix, 'opt')), ['shear-sentinel']);
  // With --start: stopped while the old pack is still the only one there, started when the new one is in.
  rmSync(log);
  const upgrade = real(['--start']);
  assert.equal(upgrade.status, 0, upgrade.stdout + upgrade.stderr);
  const stopAt = calls().find((l) => l.startsWith('systemctl stop'));
  const startAt = calls().find((l) => l.startsWith('systemctl start'));
  assert.match(stopAt, /^systemctl stop shear-sentinel\.service \| shear-sentinel\s*$/);
  assert.match(startAt, /^systemctl start shear-sentinel\.service \| shear-sentinel shear-sentinel\.old\.\S+\s*$/);
  // A node that cannot be stopped: nothing is moved, and the run says the node's state.
  const stuck = toolbox('bin-stuck', {
    systemctl: `case "$1" in is-active) exit 0 ;; stop) exit 1 ;; *) exit 0 ;; esac`,
    useradd: 'exit 0',
    id: 'case "$1" in -u) echo 0 ;; *) exit 1 ;; esac',
  }, ['id']);
  const before = readdirSync(join(prefix, 'opt')).sort();
  const failed = run(INSTALL, [tarball, '--prefix', prefix, '--start'], { env: { PATH: stuck, HOME: top } });
  assert.equal(failed.status, 2);
  assert.match(failed.stderr, /could not be stopped: nothing was changed/);
  assert.deepEqual(readdirSync(join(prefix, 'opt')).sort(), before);
});

test('more that the scripts and the docs say', () => {
  // The help is the script's own note and no line of its code.
  const help = run(INSTALL, ['--help']);
  assert.equal(help.status, 0);
  assert.match(help.stdout, /--prefix/);
  assert.doesNotMatch(help.stdout, /set -euo|umask/);
  // A .sig is a signify signature and a .minisig a minisign one, in the script's note and in the docs.
  for (const t of [text('scripts', 'release', 'verify-release.sh'), text('docs', 'RELEASE-VERIFY-AND-MIRROR.md')]) assert.doesNotMatch(t, /signify or minisign/);
  assert.match(text('docs', 'RELEASE-VERIFY-AND-MIRROR.md'), /\.minisig/);
  // Where the saved peers are.
  assert.match(text('sentinel', 'pack', 'DEPENDENCIES.md'), /`<datadir>\/<book>\/peers\.json`/);
  assert.match(text('sentinel', 'pack', 'DEPENDENCIES.md'), /--seed/);
  const book = text('docs', 'COMMUNITY-NODE.md');
  assert.match(book, /shear-sentinel\.service\.new/);
  assert.match(book, /Without `--start`[^.]*running/);
  // Every name the node's code reads from its environment is named in the audit.
  const audit = text('docs', 'NO-KILL-SWITCH-AUDIT.md');
  const read = new Set();
  const dirs = [['crypto', 'qr'], ['sentinel', 'src'], ['sentinel', 'bin']];
  const sources = [...dirs.flatMap((d) => readdirSync(join(ROOT, ...d)).filter((f) => f.endsWith('.js')).map((f) => join(ROOT, ...d, f))), ...['hash_lane.js', 'hash_offloop.js', 'hash_offloop_child.js'].map((f) => join(ROOT, 'crypto', f))];
  for (const f of sources) for (const m of readFileSync(f, 'utf8').matchAll(/env(?:\(\))?\??\.(SHEAR_[A-Z_]+)/g)) read.add(m[1]);
  assert.ok(read.has('SHEAR_HASH_AHEAD') && read.size >= 4, [...read].join(' '));
  for (const n of read) assert.ok(audit.includes(n) || (n.startsWith('SHEAR_TEST_') && audit.includes('SHEAR_TEST_')), `${n} is named in the audit`);
});

test('a real run that fails after the node was stopped says the node is not running; the dry run says where a real one would stop', () => {
  const tarball = pack('down');
  const prefix = join(top, 'down-prefix');
  const bin = toolbox('bin-down', {
    systemctl: 'case "$1" in is-active) exit 0 ;; stop) exit 0 ;; daemon-reload) exit 1 ;; *) exit 0 ;; esac',
    useradd: 'exit 0',
    id: 'case "$1" in -u) echo 0 ;; *) exit 1 ;; esac',
  }, ['id']);
  const r = run(INSTALL, [tarball, '--prefix', prefix, '--start'], { env: { PATH: bin, HOME: top } });
  assert.notEqual(r.status, 0);
  assert.match(r.stderr, /the node was stopped and is NOT running/);
  // Nor is a start that fails passed over.
  const nostart = toolbox('bin-nostart', {
    systemctl: 'case "$1" in is-active) exit 0 ;; start) exit 1 ;; *) exit 0 ;; esac',
    useradd: 'exit 0',
    id: 'case "$1" in -u) echo 0 ;; *) exit 1 ;; esac',
  }, ['id']);
  const unstarted = run(INSTALL, [tarball, '--prefix', prefix, '--start'], { env: { PATH: nostart, HOME: top } });
  assert.notEqual(unstarted.status, 0);
  assert.match(unstarted.stderr, /the node was stopped and is NOT running/);
  // A run that ends well says no such thing.
  const ok = toolbox('bin-up', { systemctl: 'case "$1" in is-active) exit 0 ;; *) exit 0 ;; esac', useradd: 'exit 0', id: 'case "$1" in -u) echo 0 ;; *) exit 1 ;; esac' }, ['id']);
  const fine = run(INSTALL, [tarball, '--prefix', prefix, '--start'], { env: { PATH: ok, HOME: top } });
  assert.equal(fine.status, 0, fine.stdout + fine.stderr);
  assert.doesNotMatch(fine.stderr, /NOT running/);
  const dry = run(INSTALL, [tarball, '--root', join(top, 'down-root')]);
  assert.match(dry.stdout, /a real run stops here when the node is running/);
  assert.doesNotMatch(run(INSTALL, [tarball, '--root', join(top, 'down-root'), '--start']).stdout, /a real run stops here/);
  // --prefix is not offered for what it cannot do: the user and the service are this machine's.
  const help = run(INSTALL, ['--help']).stdout;
  assert.match(help, /--prefix/);
  assert.doesNotMatch(help, /image/);
  assert.match(help, /this machine/);
});

test('what the docs say of options for the service; nothing that was never run is shipped or named: no image file and no Windows installer', () => {
  const book = text('docs', 'COMMUNITY-NODE.md');
  assert.doesNotMatch(book, /the config file the unit names/);
  // The drop-in is given whole: ExecStart cleared, then set.
  assert.match(book, /ExecStart=\nExecStart=\/opt\/shear-sentinel\/shear-sentinel --datadir \/var\/lib\/shear --config \/etc\/shear\/sentinel\.json/);
  assert.deepEqual(readdirSync(join(ROOT, 'sentinel', 'pack', 'community')).sort(), ['install-linux.sh']);
  assert.doesNotMatch(book, /docker|install-windows|compose/i);
  assert.match(book, /\*\*Windows:\*\* unzip[^.]*`shear-sentinel\.cmd`/);
});

const ROOT_ID = 'case "$1" in -u) echo 0 ;; *) exit 1 ;; esac';

test('a system below the pack\'s glibc: the installer says so before the node is stopped or anything is moved', () => {
  const prefix = join(top, 'glibc-prefix');
  const log = join(top, 'glibc-log');
  const conf = (v) => (v === null ? 'exit 1' : `[ "$1" = GNU_LIBC_VERSION ] || exit 1\necho "glibc ${v}"`);
  const machine = (name, v) => toolbox(`bin-glibc-${name}`, {
    systemctl: `echo "$*" >> "${log}"\nexit 0`, useradd: 'exit 0', id: ROOT_ID, getconf: conf(v), ldd: 'echo "musl libc" >&2; exit 1',
  }, ['id', 'getconf']);
  const install = (tarball, name, v) => run(INSTALL, [tarball, '--prefix', prefix, '--start'], { env: { PATH: machine(name, v), HOME: top } });
  const first = install(pack('glibc-old'), 'first', '2.36');
  assert.equal(first.status, 0, first.stdout + first.stderr);
  writeFileSync(join(prefix, 'opt', 'shear-sentinel', 'mark-of-the-old-pack'), '');
  const next = pack('glibc-new', UNIT, '2.39\n');
  // 2.4 is below 2.39 as numbers, whatever the text says.
  for (const [name, v, has] of [['low', '2.36', '2.36'], ['text', '2.4', '2.4'], ['musl', null, 'no glibc']]) {
    rmSync(log);
    const r = install(next, name, v);
    assert.equal(r.status, 2, `${name}: ${r.stdout}${r.stderr}`);
    assert.ok(r.stderr.includes(`Shear Sentinel needs glibc 2.39 or newer; this system has ${has}. Debian 12 and Ubuntu 22.04 are not supported in this release.`), `${name}: ${r.stderr}`);
    assert.doesNotMatch(readFileSync(log, 'utf8'), /^(stop|start|enable|daemon-reload)/m, name);
    assert.deepEqual(readdirSync(join(prefix, 'opt')), ['shear-sentinel'], name);
    assert.equal(existsSync(join(prefix, 'opt', 'shear-sentinel', 'mark-of-the-old-pack')), true, name);
  }
  // A pack that does not say what it needs is not put in either.
  rmSync(log);
  const silent = install(pack('glibc-silent', UNIT, null), 'silent', '2.41');
  assert.equal(silent.status, 2, silent.stdout + silent.stderr);
  assert.match(silent.stderr, /this installer is for 11\.3\.1 or newer packs/);
  assert.match(silent.stderr, /runtime\/GLIBC.*Nothing was changed/);
  assert.deepEqual(readdirSync(join(prefix, 'opt')), ['shear-sentinel']);
  assert.equal(existsSync(join(prefix, 'opt', 'shear-sentinel', 'mark-of-the-old-pack')), true);
  assert.doesNotMatch(readFileSync(log, 'utf8'), /^(stop|start|enable|daemon-reload)/m);
  // At the version, and above it, it goes in.
  for (const v of ['2.39', '2.41']) {
    const r = install(next, `ok-${v}`, v);
    assert.equal(r.status, 0, `${v}: ${r.stdout}${r.stderr}`);
  }
  assert.equal(existsSync(join(prefix, 'opt', 'shear-sentinel', 'mark-of-the-old-pack')), false);
  // A machine whose getconf gives no answer is asked by its ldd.
  const byLdd = toolbox('bin-glibc-ldd', { systemctl: 'exit 0', useradd: 'exit 0', id: ROOT_ID, getconf: 'exit 1', ldd: "echo 'ldd (Debian GLIBC 2.41-12) 2.41'" }, ['id', 'getconf']);
  const asked = run(INSTALL, [next, '--prefix', prefix, '--start'], { env: { PATH: byLdd, HOME: top } });
  assert.equal(asked.status, 0, asked.stdout + asked.stderr);
});

// A service manager with no node running, and a first install under `prefix` with it.
const QUIET = 'case "$1" in is-active) exit 1 ;; *) exit 0 ;; esac';
function installed(name, tools = {}) {
  const tarball = pack(name);
  const prefix = join(top, `${name}-prefix`);
  const env = { PATH: toolbox(`bin-${name}`, { systemctl: QUIET, useradd: 'exit 0', id: ROOT_ID, ...tools }, ['id']), HOME: top };
  const first = run(INSTALL, [tarball, '--prefix', prefix], { env });
  assert.equal(first.status, 0, first.stdout + first.stderr);
  return { tarball, prefix, env, opt: join(prefix, 'opt') };
}

test('a pack that a package put there is the package\'s to upgrade: the installer names the package and changes nothing', () => {
  const owners = {
    'dpkg-query': 'case "$1" in -S) echo "shear-sentinel: $2"; exit 0 ;; esac; exit 1',
    rpm: 'case "$1" in -qf) echo shear-sentinel; exit 0 ;; esac; exit 1',
    pacman: 'case "$1" in -Qoq) echo shear-sentinel; exit 0 ;; esac; exit 1',
  };
  for (const [tool, body] of Object.entries(owners)) {
    const at = installed(`owned-${tool}`);
    const before = readdirSync(at.opt).sort();
    const env = { ...at.env, PATH: toolbox(`bin-owner-${tool}`, { systemctl: QUIET, useradd: 'exit 0', id: ROOT_ID, [tool]: body }, ['id']) };
    const r = run(INSTALL, [at.tarball, '--prefix', at.prefix, '--start'], { env });
    assert.equal(r.status, 2, tool + r.stdout + r.stderr);
    assert.match(r.stderr, /the package shear-sentinel[^\n]*upgrade it with the package[^\n]*Nothing was changed/, tool);
    assert.deepEqual(readdirSync(at.opt).sort(), before, tool);
  }
  // A tool that knows no owner of the folder, or says so with words on its output: the upgrade goes on.
  const none = { 'dpkg-query': 'echo "dpkg-query: no path found matching pattern $2" >&2; exit 1', rpm: 'echo "file $2 is not owned by any package"; exit 1', pacman: 'echo "error: No package owns $2" >&2; exit 1' };
  const at = installed('owned-none');
  const r = run(INSTALL, [at.tarball, '--prefix', at.prefix], { env: { ...at.env, PATH: toolbox('bin-owner-none', { systemctl: QUIET, useradd: 'exit 0', id: ROOT_ID, ...none }, ['id']) } });
  assert.equal(r.status, 0, r.stdout + r.stderr);
  assert.equal(readdirSync(at.opt).filter((n) => n.startsWith('shear-sentinel.old.')).length, 1);
});

test('a program of the pack that runs outside the service (started by hand, or by a unit of another name): the installer says so and changes nothing', async () => {
  const at = installed('byhand');
  // A program of the pack's folder, running: as a node started by hand is.
  const program = join(at.opt, 'shear-sentinel', 'runtime-node');
  copyFileSync(spawnSync('bash', ['-c', 'command -v sleep'], { encoding: 'utf8', timeout: 10_000 }).stdout.trim(), program);
  chmodSync(program, 0o755);
  const child = spawn(program, ['600'], { stdio: 'ignore' });
  try {
    await new Promise((done) => { child.once('spawn', done); });
    const before = readdirSync(at.opt).sort();
    for (const more of [[], ['--start']]) {
      const r = run(INSTALL, [at.tarball, '--prefix', at.prefix, ...more], { env: at.env });
      assert.equal(r.status, 2, r.stdout + r.stderr);
      assert.match(r.stderr, /is running outside shear-sentinel\.service[^\n]*Nothing was changed/);
      assert.deepEqual(readdirSync(at.opt).sort(), before);
    }
  } finally {
    child.kill('SIGKILL');
    await new Promise((done) => { child.once('exit', done); });
  }
  // Once it has ended the upgrade goes on.
  const r = run(INSTALL, [at.tarball, '--prefix', at.prefix], { env: at.env });
  assert.equal(r.status, 0, r.stdout + r.stderr);
});

test('a machine with no systemd: the installer says so before it changes anything', () => {
  const tarball = pack('nosd');
  const prefix = join(top, 'nosd-prefix');
  const bin = toolbox('bin-nosd', { useradd: 'exit 0', id: ROOT_ID }, ['id']);
  const r = run(INSTALL, [tarball, '--prefix', prefix, '--start'], { env: { PATH: bin, HOME: top } });
  assert.equal(r.status, 2, r.stdout + r.stderr);
  assert.match(r.stderr, /systemctl/);
  assert.match(r.stderr, /nothing was changed/i);
  assert.equal(existsSync(join(prefix, 'opt')), false);
  // Nor without the tool that makes the node's user, when there is no such user yet.
  const prefix2 = join(top, 'nosd-prefix2');
  const bin2 = toolbox('bin-nouseradd', { systemctl: 'case "$1" in is-active) exit 1 ;; *) exit 0 ;; esac', id: ROOT_ID }, ['id']);
  const r2 = run(INSTALL, [tarball, '--prefix', prefix2], { env: { PATH: bin2, HOME: top } });
  assert.equal(r2.status, 2, r2.stdout + r2.stderr);
  assert.match(r2.stderr, /useradd/);
  assert.equal(existsSync(join(prefix2, 'opt')), false);
  // Not root: refused, with the way to a dry run.
  const bin3 = toolbox('bin-user', { id: 'case "$1" in -u) echo 1000 ;; *) exit 1 ;; esac' }, ['id']);
  const r3 = run(INSTALL, [tarball], { env: { PATH: bin3, HOME: top } });
  assert.equal(r3.status, 2);
  assert.match(r3.stderr, /run as root/);
});

test('--root / is not a dry run: it is refused, and nothing is made', () => {
  const tarball = pack('slash');
  // (With no mkdir and no mktemp to be had, so that a script that went on could make nothing.)
  const bin = toolbox('bin-slash', { id: ROOT_ID }, ['id', 'mkdir', 'mktemp', 'install', 'mv', 'tar', 'cp']);
  for (const root of ['/', '//', '/./']) {
    const r = run(INSTALL, [tarball, '--root', root], { env: { PATH: bin, HOME: top } });
    assert.equal(r.status, 2, `${root}: ${r.stdout}${r.stderr}`);
    assert.match(r.stderr, /--root .*this machine itself/);
  }
});

test('a unit the operator masked is not put back: the installer stops before it changes anything', () => {
  const tarball = pack('masked');
  const prefix = join(top, 'masked-prefix');
  mkdirSync(join(prefix, 'etc', 'systemd', 'system'), { recursive: true });
  const unit = join(prefix, 'etc', 'systemd', 'system', 'shear-sentinel.service');
  // (As a masked unit is: a link. To a name of the test's own, so that no run writes through it.)
  symlinkSync(join(top, 'masked-nothing'), unit);
  const bin = toolbox('bin-masked', { systemctl: 'case "$1" in is-active) exit 1 ;; *) exit 0 ;; esac', useradd: 'exit 0', id: ROOT_ID }, ['id']);
  const r = run(INSTALL, [tarball, '--prefix', prefix, '--start'], { env: { PATH: bin, HOME: top } });
  assert.equal(r.status, 2, r.stdout + r.stderr);
  assert.match(r.stderr, /masked/);
  assert.equal(lstatSync(unit).isSymbolicLink(), true);
  assert.equal(existsSync(join(prefix, 'opt')), false);
});

test('a new pack that cannot be put in place: the one that was there is put back', () => {
  const tarball = pack('back');
  const prefix = join(top, 'back-prefix');
  const sd = { systemctl: 'case "$1" in is-active) exit 1 ;; *) exit 0 ;; esac', useradd: 'exit 0', id: ROOT_ID };
  const first = run(INSTALL, [tarball, '--prefix', prefix], { env: { PATH: toolbox('bin-back', sd, ['id']), HOME: top } });
  assert.equal(first.status, 0, first.stdout + first.stderr);
  writeFileSync(join(prefix, 'opt', 'shear-sentinel', 'mark-of-the-old-pack'), '');
  // An mv that does its second move wrongly (the new pack into place), and every other rightly.
  const mv = spawnSync('bash', ['-c', 'command -v mv'], { encoding: 'utf8', timeout: 10_000 }).stdout.trim();
  const count = join(top, 'back-count');
  const bin = toolbox('bin-back2', { ...sd, mv: `n=$(cat "${count}" 2>/dev/null || echo 0)\necho $((n + 1)) > "${count}"\n[ "$n" = 1 ] && exit 1\nexec "${mv}" "$@"` }, ['id', 'mv']);
  const r = run(INSTALL, [tarball, '--prefix', prefix], { env: { PATH: bin, HOME: top } });
  assert.equal(r.status, 2, r.stdout + r.stderr);
  assert.match(r.stderr, /put back/);
  assert.equal(existsSync(join(prefix, 'opt', 'shear-sentinel', 'mark-of-the-old-pack')), true);
  assert.deepEqual(readdirSync(join(prefix, 'opt')), ['shear-sentinel']);
});

test('the sum is found in the sums file by the tarball\'s name, in any of the three files; a line of one word is a sum only in the file of that one tarball', () => {
  const dry = (name, change) => {
    const tarball = pack(name);
    change(dirname(tarball), tarball);
    return run(INSTALL, [tarball, '--root', join(top, `${name}-root`)]);
  };
  const sumOf = (tarball) => sha(readFileSync(tarball));
  const plain = dry('sums-plain', (dir) => { writeFileSync(join(dir, 'SHA256SUMS'), readFileSync(join(dir, 'SHA256SUMS.txt'))); rmSync(join(dir, 'SHA256SUMS.txt')); });
  assert.equal(plain.status, 0, plain.stdout + plain.stderr);
  const one = dry('sums-one', (dir, tarball) => { rmSync(join(dir, 'SHA256SUMS.txt')); writeFileSync(`${tarball}.sha256`, `${sumOf(tarball)}\n`); });
  assert.equal(one.status, 0, one.stdout + one.stderr);
  // (A sums file written in capitals names the same sum.)
  const capitals = dry('sums-capitals', (dir, tarball) => { rmSync(join(dir, 'SHA256SUMS.txt')); writeFileSync(`${tarball}.sha256`, `${sumOf(tarball).toUpperCase()}\n`); });
  assert.equal(capitals.status, 0, capitals.stderr);
  const wrong = dry('sums-wrong', (dir, tarball) => { rmSync(join(dir, 'SHA256SUMS.txt')); writeFileSync(`${tarball}.sha256`, `${'0'.repeat(64)}\n`); });
  assert.equal(wrong.status, 2);
  assert.match(wrong.stderr, /SHA-256 differs/);
  // A line of one word in the release's sums file (a heading, a note) is not the tarball's sum.
  const noted = dry('sums-noted', (dir, tarball) => writeFileSync(join(dir, 'SHA256SUMS.txt'), `sums\n${sumOf(tarball)}  ${tarball.slice(dir.length + 1)}\n`));
  assert.equal(noted.status, 0, noted.stdout + noted.stderr);
});

test('what the docs say of an onion service and of what the node does when it ends', () => {
  const book = text('docs', 'COMMUNITY-NODE.md');
  const audit = text('docs', 'NO-KILL-SWITCH-AUDIT.md');
  // An onion service: not on a node that serves a pool of this machine or has --own-peer; eight peers that come.
  const onion = book.slice(book.search(/onion service/i));
  assert.match(onion.slice(0, 2500), /--own-peer/);
  assert.match(onion.slice(0, 2500), /\beight\b|\b8\b/);
  assert.match(book, /Restart=/);
  assert.match(book, /--listen 127\.0\.0\.1:30303/);
  // The audit: the hold after false data is named for what it is; the wallet's default nodes are one domain's.
  assert.doesNotMatch(audit, /no ban list, shipped or learned/);
  assert.match(audit, /ten minutes|10 minutes/);
  assert.match(audit, /one (registered )?domain/);
  assert.doesNotMatch(audit, /is in work for the next/);
  // The settings file's own first lines say what of the environment is read (the default folder's place).
  assert.match(text('sentinel', 'src', 'config.js').split('\n').slice(0, 8).join('\n'), /LOCALAPPDATA/);
});

test('a machine where systemd is not what runs (systemctl is there and cannot speak to it): said before anything is changed', () => {
  const tarball = pack('nosd2');
  const prefix = join(top, 'nosd2-prefix');
  const bin = toolbox('bin-nosd2', { systemctl: 'echo "System has not been booted with systemd" >&2; exit 1', useradd: 'exit 0', id: ROOT_ID }, ['id']);
  const r = run(INSTALL, [tarball, '--prefix', prefix, '--start'], { env: { PATH: bin, HOME: top } });
  assert.equal(r.status, 2, r.stdout + r.stderr);
  assert.match(r.stderr, /systemd is not running/);
  assert.match(r.stderr, /nothing was changed/i);
  assert.equal(existsSync(join(prefix, 'opt')), false);
});

test('the installer unpacks the copy it checked, not the file it was pointed at; a sums file with Windows line ends is read', () => {
  const tarball = pack('copy');
  const dir = dirname(tarball);
  writeFileSync(join(dir, 'SHA256SUMS.txt'), readFileSync(join(dir, 'SHA256SUMS.txt'), 'utf8').replace(/\n/g, '\r\n'));
  const tar = spawnSync('bash', ['-c', 'command -v tar'], { encoding: 'utf8', timeout: 10_000 }).stdout.trim();
  const seen = join(top, 'copy-tar-args');
  const sum = spawnSync('bash', ['-c', 'command -v sha256sum'], { encoding: 'utf8', timeout: 10_000 }).stdout.trim();
  const summed = join(top, 'copy-sum-args');
  const bin = toolbox('bin-copy', { tar: `echo "$*" >> "${seen}"\nexec "${tar}" "$@"`, sha256sum: `echo "$*" >> "${summed}"\nexec "${sum}" "$@"` }, ['tar', 'sha256sum']);
  const r = run(INSTALL, [tarball, '--root', join(top, 'copy-root')], { env: { PATH: bin, HOME: top } });
  assert.equal(r.status, 0, r.stdout + r.stderr);
  const args = readFileSync(seen, 'utf8');
  assert.match(args, /-xzf \S+shear-sentinel-9\.9\.9-linux-x64\.tar\.gz/);
  assert.equal(args.includes(tarball), false, 'tar was not given the file beside the sums file');
  assert.equal(readFileSync(summed, 'utf8').includes(tarball), false, 'nor was the sum taken of it: the copy that is unpacked is the copy that was summed');
  assert.match(readFileSync(summed, 'utf8'), /shear-sentinel-9\.9\.9-linux-x64\.tar\.gz/);
});

test('a run that is broken off between the two moves of an upgrade puts the pack that was there back', () => {
  const tarball = pack('swap');
  const mv = spawnSync('bash', ['-c', 'command -v mv'], { encoding: 'utf8', timeout: 10_000 }).stdout.trim();
  for (const [name, after, status] of [
    ['term', 'kill -TERM "$PPID"', 143], ['int', 'kill -INT "$PPID"', 130], ['hup', 'kill -HUP "$PPID"', 129],
    // The first move is made and still reported as failed.
    ['fails', 'exit 1', 1],
  ]) {
    const root = join(top, `swap-root-${name}`);
    const opt = join(root, 'opt', 'shear-sentinel');
    assert.equal(run(INSTALL, [tarball, '--root', root]).status, 0);
    writeFileSync(join(opt, 'mine.txt'), 'the pack that was there\n');
    const bin = join(top, `swap-bin-${name}`);
    mkdirSync(bin, { recursive: true });
    // The first mv that moves the installed pack away is made; then the run is broken off.
    writeFileSync(join(bin, 'mv'), `#!/bin/sh\n"${mv}" "$@" || exit $?\nif [ "$1" = "${opt}" ]; then ${after}; fi\n`);
    chmodSync(join(bin, 'mv'), 0o755);
    const r = run(INSTALL, [tarball, '--root', root], { env: { ...process.env, PATH: `${bin}:${process.env.PATH}` } });
    assert.equal(r.status, status, `${name}: ${r.status} ${r.signal} ${r.stdout}${r.stderr}`);
    assert.equal(existsSync(join(opt, 'mine.txt')), true, `${name}: the pack that was there is back`);
    assert.deepEqual(readdirSync(join(root, 'opt')), ['shear-sentinel'], name);
    assert.match(r.stderr, /the pack that was there was put back/, name);
  }
});
