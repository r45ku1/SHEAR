// The checks anyone can make with no host of ours: scripts/release/verify-release.sh on files
// in a folder (a dry run: it reads, and never downloads, installs or publishes), the mirror
// plan that only prints, and the community node installer under a folder of its own
// (sentinel/pack/community/install-linux.sh --root). And what the container and compose files
// open to the network: the peer port and nothing else.
import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync, chmodSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..');
const VERIFY = join(ROOT, 'scripts', 'release', 'verify-release.sh');
const MIRROR = join(ROOT, 'scripts', 'release', 'mirror-plan.sh');
const NO_PRIVATE = join(ROOT, 'scripts', 'release', 'no-private-files.sh');
const NAMES = join(ROOT, 'scripts', 'release', 'full-version-names.sh');
const INSTALL = join(ROOT, 'sentinel', 'pack', 'community', 'install-linux.sh');
const sha = (bytes) => createHash('sha256').update(bytes).digest('hex');
const run = (script, args, opts = {}) => spawnSync('bash', [script, ...args], { encoding: 'utf8', timeout: 120_000, ...opts });

let top = null;
test.before(() => { top = mkdtempSync(join(tmpdir(), 'shear-release-verify-')); });
test.after(() => { if (top) rmSync(top, { recursive: true, force: true }); });
const folder = (name, files, sums = 'SHA256SUMS.txt') => {
  const dir = join(top, name);
  mkdirSync(dir, { recursive: true });
  const rows = [];
  for (const [file, bytes] of Object.entries(files)) {
    writeFileSync(join(dir, file), bytes);
    rows.push(`${sha(Buffer.from(bytes))}  ${file}`);
  }
  if (sums !== null) writeFileSync(join(dir, sums), `${rows.join('\n')}\n`);
  return dir;
};

test('files that match their sums pass, and the script says a release with no signature is not signed', () => {
  const dir = folder('good', { 'shear-sentinel-1.2.3-linux-x64.tar.gz': 'node pack', 'ShearK-Miner-1.2.3-linux-x64.tar.gz': 'miner pack' });
  // A file the sums name and the user did not download is counted, not an error.
  writeFileSync(join(dir, 'SHA256SUMS.txt'), `${readFileSync(join(dir, 'SHA256SUMS.txt'), 'utf8')}${'ab'.repeat(32)}  shear-wallet-1.2-android.apk\n`);
  const r = run(VERIFY, ['--dir', dir]);
  assert.equal(r.status, 0, r.stdout + r.stderr);
  assert.match(r.stdout, /ok: shear-sentinel-1\.2\.3-linux-x64\.tar\.gz\n/);
  assert.match(r.stdout, /ok: ShearK-Miner-1\.2\.3-linux-x64\.tar\.gz\n/);
  assert.match(r.stdout, /2 checked, 1 named in the sums file and not here, 0 here and not named\nall good\n$/);
  assert.match(r.stdout, /not signed: no signature was given/);
  // And it is said plainly, by name, so that no one takes "all good" for the whole release.
  assert.match(r.stdout, /^not here, so not checked: shear-wallet-1\.2-android\.apk$/m);
  // The builders' own name for the sums file is found too.
  const other = folder('good2', { 'a.zip': 'x' }, 'SHA256SUMS');
  assert.equal(run(VERIFY, ['--dir', other]).status, 0);
});

test('a file that differs from its sum fails, and names the file', () => {
  const dir = folder('bad', { 'shear-sentinel-1.2.3-linux-x64.tar.gz': 'node pack', 'a.zip': 'x' });
  writeFileSync(join(dir, 'shear-sentinel-1.2.3-linux-x64.tar.gz'), 'node pack, changed');
  const r = run(VERIFY, ['--dir', dir]);
  assert.equal(r.status, 1, r.stdout + r.stderr);
  assert.match(r.stdout, /DIFFERS: shear-sentinel-1\.2\.3-linux-x64\.tar\.gz .*Do not run this file\./);
  assert.match(r.stdout, /ok: a\.zip/);
  assert.match(r.stdout, /FAILED: see above\n$/);
});

test('a second copy of the sums file from another place must agree', () => {
  const dir = folder('two', { 'a.zip': 'x', 'b.zip': 'y' });
  const same = join(top, 'mirror-sums.txt');
  // The same rows in another order and with the "*" some tools write are the same sums.
  writeFileSync(same, `${sha(Buffer.from('y'))} *b.zip\n\n${sha(Buffer.from('x')).toUpperCase()}  a.zip\n`);
  const ok = run(VERIFY, ['--dir', dir, '--also', same]);
  assert.equal(ok.status, 0, ok.stdout + ok.stderr);
  assert.match(ok.stdout, /same sums: /);
  const forged = join(top, 'forged-sums.txt');
  writeFileSync(forged, `${sha(Buffer.from('y'))}  b.zip\n${sha(Buffer.from('evil'))}  a.zip\n`);
  const bad = run(VERIFY, ['--dir', dir, '--also', same, '--also', forged]);
  assert.equal(bad.status, 1);
  assert.match(bad.stdout, /DIFFERS: .*forged-sums\.txt does not name the same files with the same sums/);
});

test('what cannot be checked is not passed: exit 2, and why', () => {
  const none = folder('none', { 'a.zip': 'x' }, null);
  const cannot = (args, why) => {
    const r = run(VERIFY, args);
    assert.equal(r.status, 2, `${args.join(' ')}: ${r.stdout}${r.stderr}`);
    assert.match(r.stderr, why);
  };
  cannot(['--dir', none], /no sums file/);
  cannot(['--dir', join(top, 'no-such-folder')], /no such folder/);
  const dir = folder('odd', { 'a.zip': 'x' });
  const junk = join(top, 'junk.txt');
  writeFileSync(junk, 'not a sums file\n');
  cannot(['--dir', dir, '--sums', junk], /not a sums file/);
  cannot(['--dir', dir, '--also', junk], /not a sums file/);
  // A sums file that names a path, or a file twice, is not one.
  writeFileSync(junk, `${sha(Buffer.from('x'))}  ../a.zip\n`);
  cannot(['--dir', dir, '--sums', junk], /not a sums file/);
  writeFileSync(junk, `${sha(Buffer.from('x'))}  a.zip\n${sha(Buffer.from('x'))}  a.zip\n`);
  cannot(['--dir', dir, '--sums', junk], /not a sums file/);
  // Sums for files that are not here check nothing.
  writeFileSync(junk, `${sha(Buffer.from('x'))}  elsewhere.zip\n`);
  cannot(['--dir', dir, '--sums', junk], /none of the files the sums file names is in/);
  cannot(['--dir', dir, '--sig', junk], /--sig and --key go together/);
  cannot(['--dir', dir, '--sig', junk, '--key', junk], /a signature is \*\.sig/);
  cannot(['--dir', dir, '--publish'], /unknown option/);
  // A signature that is given is never passed over: with no tool to check it, the run stops.
  const sig = join(top, 'SHA256SUMS.txt.sig');
  writeFileSync(sig, 'untrusted comment: x\nAAAA\n');
  const r = run(VERIFY, ['--dir', dir, '--sig', sig, '--key', junk]);
  assert.ok(r.status === 1 || r.status === 2, 'a signature that does not verify never passes');
  assert.doesNotMatch(r.stdout, /all good/);
});

test('the mirror plan prints what to run and runs none of it', () => {
  const dir = folder('mirror', { 'a.zip': 'x' });
  const marker = join(top, 'ran');
  // Programs named git and ipfs that would leave a mark if anything ran them.
  const bin = join(top, 'bin');
  mkdirSync(bin, { recursive: true });
  for (const name of ['git', 'ipfs', 'curl', 'ssh', 'scp', 'rsync']) {
    writeFileSync(join(bin, name), `#!/bin/sh\necho ran >> "${marker}"\nexit 0\n`);
    chmodSync(join(bin, name), 0o755);
  }
  const r = run(MIRROR, ['--tag', 'v1.2.3', '--dir', dir], { env: { ...process.env, PATH: `${bin}:${process.env.PATH}` } });
  assert.equal(r.status, 0, r.stdout + r.stderr);
  assert.equal(existsSync(marker), false, 'nothing was run');
  assert.match(r.stdout, /^# DRY RUN: nothing below was run/m);
  for (const want of [/git push <github-remote> v1\.2\.3/, /git push <codeberg-remote> v1\.2\.3/, /git push <forgejo-remote> v1\.2\.3/, /ipfs add -r --cid-version 1 /, /verify-release\.sh --dir /]) assert.match(r.stdout, want);
  const no = run(MIRROR, ['--tag', 'v1.2.3', '--dir', dir, '--run']);
  assert.equal(no.status, 2);
  assert.match(no.stderr, /prints the plan and runs nothing/);
  assert.equal(run(MIRROR, ['--dir', dir]).status, 2);
  assert.equal(run(MIRROR, ['--tag', 'v1.2.3; rm -rf x', '--dir', dir]).status, 2);
});

// A tarball shaped like the Linux pack: its top folder, the program, the unit.
function fakePack(dir, version = '9.9.9') {
  const name = `shear-sentinel-${version}-linux-x64`;
  const stage = join(dir, 'stage', name);
  mkdirSync(stage, { recursive: true });
  writeFileSync(join(stage, 'shear-sentinel'), '#!/bin/sh\necho node\n');
  chmodSync(join(stage, 'shear-sentinel'), 0o755);
  writeFileSync(join(stage, 'shear-sentinel.service'), readFileSync(join(ROOT, 'sentinel', 'pack', 'shear-sentinel.service')));
  mkdirSync(join(stage, 'runtime'));
  writeFileSync(join(stage, 'runtime', 'GLIBC'), '2.4\n');
  const tar = spawnSync('tar', ['-czf', join(dir, `${name}.tar.gz`), '-C', join(dir, 'stage'), name], { encoding: 'utf8', timeout: 60_000 });
  assert.equal(tar.status, 0, tar.stderr);
  rmSync(join(dir, 'stage'), { recursive: true, force: true });
  return `${name}.tar.gz`;
}

test('the node installer checks the sum first, installs the pack and its unit, and keeps a pack that was there', () => {
  const dir = join(top, 'install');
  mkdirSync(dir, { recursive: true });
  const tarball = fakePack(dir);
  const root = join(top, 'install-root');
  // No sums file: nothing is installed.
  const none = run(INSTALL, [join(dir, tarball), '--root', root]);
  assert.equal(none.status, 2);
  assert.match(none.stderr, /no SHA-256 for /);
  assert.equal(existsSync(join(root, 'opt', 'shear-sentinel')), false);
  // A sum that differs: nothing is installed.
  writeFileSync(join(dir, 'SHA256SUMS.txt'), `${'0'.repeat(64)}  ${tarball}\n`);
  const differs = run(INSTALL, [join(dir, tarball), '--root', root]);
  assert.equal(differs.status, 2);
  assert.match(differs.stderr, /SHA-256 differs .* Do not install this file\./);
  assert.equal(existsSync(join(root, 'opt', 'shear-sentinel')), false);
  // The right sum: the pack and the unit are in place.
  writeFileSync(join(dir, 'SHA256SUMS.txt'), `${sha(readFileSync(join(dir, tarball)))}  ${tarball}\n`);
  const ok = run(INSTALL, [join(dir, tarball), '--root', root]);
  assert.equal(ok.status, 0, ok.stdout + ok.stderr);
  assert.match(ok.stdout, /sum ok: /);
  assert.equal(existsSync(join(root, 'opt', 'shear-sentinel', 'shear-sentinel')), true);
  assert.equal(readFileSync(join(root, 'etc', 'systemd', 'system', 'shear-sentinel.service'), 'utf8'), readFileSync(join(ROOT, 'sentinel', 'pack', 'shear-sentinel.service'), 'utf8'));
  assert.match(ok.stdout, /dry run under .*: no user made, no service touched/);
  // Again: the pack that was there is moved aside, not deleted.
  const again = run(INSTALL, [join(dir, tarball), '--root', root]);
  assert.equal(again.status, 0, again.stdout + again.stderr);
  assert.match(again.stdout, /the pack that was there is now .*shear-sentinel\.old\./);
  // Not a pack, not root, an option it does not know.
  writeFileSync(join(dir, 'other.tar.gz'), 'x');
  assert.match(run(INSTALL, [join(dir, 'other.tar.gz'), '--root', root]).stderr, /not a Shear Sentinel Linux tarball/);
  assert.equal(run(INSTALL, [join(dir, tarball), '--force']).status, 2);
  assert.equal(run(INSTALL, []).status, 2);
});

test('every option the runbook shows is an option of the program, and its other words hold', () => {
  // Every option the runbook shows is an option of the program.
  const usage = spawnSync(process.execPath, [join(ROOT, 'sentinel', 'bin', 'shear-sentinel.js'), '--help'], { encoding: 'utf8', timeout: 30_000 }).stdout;
  const book = readFileSync(join(ROOT, 'docs', 'COMMUNITY-NODE.md'), 'utf8');
  const shown = new Set([...book.matchAll(/shear-sentinel(?:\.cmd)?((?: +(?:--[a-z-]+|[^\s`-][^\s`]*))+)/g)].flatMap((m) => m[1].match(/--[a-z-]+/g) ?? []));
  assert.ok(shown.size >= 5, `the runbook shows the node's options: ${[...shown].join(' ')}`);
  for (const flag of shown) assert.ok(usage.includes(`  ${flag}`), `${flag} is an option of the program`);
  for (const doc of ['COMMUNITY-NODE.md', 'NO-KILL-SWITCH-AUDIT.md', 'RELEASE-VERIFY-AND-MIRROR.md']) {
    const text = readFileSync(join(ROOT, 'docs', doc), 'utf8');
    // (The two words are put together here, so that this file does not hold them either.)
    assert.doesNotMatch(text, new RegExp([`QU${'ILL'}`, `\\bD${'EX'}\\b`, '\\b20\\d\\d\\b', 'roadmap'].join('|'), 'i'), `${doc}: public copy`);
  }
});

test('a file in the folder that the sums file does not name is not passed over: the run says so and does not end well', () => {
  const dir = folder('unnamed', { 'a.zip': 'x' });
  writeFileSync(join(dir, 'b.zip'), 'never listed');
  const r = run(VERIFY, ['--dir', dir]);
  assert.equal(r.status, 1, r.stdout + r.stderr);
  assert.match(r.stdout, /^ok: a\.zip$/m);
  assert.match(r.stdout, /^NOT CHECKED: b\.zip/m);
  assert.doesNotMatch(r.stdout, /all good/);
  // The sums file itself, a copy of it given with --also, and folders are not files of the release.
  rmSync(join(dir, 'b.zip'));
  writeFileSync(join(dir, 'copy-of-sums.txt'), readFileSync(join(dir, 'SHA256SUMS.txt')));
  mkdirSync(join(dir, 'notes'));
  const ok = run(VERIFY, ['--dir', dir, '--also', join(dir, 'copy-of-sums.txt')]);
  assert.equal(ok.status, 0, ok.stdout + ok.stderr);
  assert.match(ok.stdout, /all good/);
  // Without --also that copy is a file no sum was checked for.
  assert.equal(run(VERIFY, ['--dir', dir]).status, 1);
});

test('a sums file with no line checks nothing; one with Windows line ends is read; a name with a space is not a sums file\'s', () => {
  const dir = folder('lines', { 'a.zip': 'x' });
  const sums = join(dir, 'SHA256SUMS.txt');
  const row = readFileSync(sums, 'utf8').trim();
  writeFileSync(sums, '\n\n');
  const empty = run(VERIFY, ['--dir', dir]);
  assert.equal(empty.status, 2);
  assert.match(empty.stderr, /names no file/);
  writeFileSync(sums, `${row}\r\n`);
  const crlf = run(VERIFY, ['--dir', dir]);
  assert.equal(crlf.status, 0, crlf.stdout + crlf.stderr);
  assert.match(crlf.stdout, /^ok: a\.zip$/m);
  writeFileSync(sums, `${row.split('  ')[0]}  a b.zip\n`);
  const spaced = run(VERIFY, ['--dir', dir]);
  assert.equal(spaced.status, 2);
  assert.match(spaced.stderr, /not a sums file/);
});

test('the mirror plan\'s commands name the folder so that a shell reads it as that folder, whatever is in its name', () => {
  const odd = join(top, 'odd "$(touch ran-from-name)" `name`');
  mkdirSync(odd, { recursive: true });
  const r = run(MIRROR, ['--tag', 'v1.2.3', '--dir', odd]);
  assert.equal(r.status, 0, r.stdout + r.stderr);
  // The ipfs line, run with a stand-in that writes down the last word it was given.
  const bin = join(top, 'bin-odd');
  mkdirSync(bin, { recursive: true });
  const got = join(top, 'odd-got');
  writeFileSync(join(bin, 'ipfs'), `#!/bin/sh\nfor last; do :; done\nprintf '%s' "$last" > "${got}"\n`);
  chmodSync(join(bin, 'ipfs'), 0o755);
  const line = r.stdout.split('\n').find((l) => l.startsWith('ipfs add '));
  const ran = spawnSync('bash', ['-c', line], { encoding: 'utf8', timeout: 120_000, cwd: top, env: { ...process.env, PATH: `${bin}:${process.env.PATH}` } });
  assert.equal(ran.status, 0, ran.stderr);
  assert.equal(readFileSync(got, 'utf8'), odd);
  assert.equal(existsSync(join(top, 'ran-from-name')), false);
});

test('signatures of the sums file that lie beside it are no files of the release: they are not said to be unchecked', () => {
  const dir = folder('sigs-beside', { 'a.zip': 'x' });
  for (const end of ['sig', 'minisig', 'asc', 'gpg']) writeFileSync(join(dir, `SHA256SUMS.txt.${end}`), 'a signature\n');
  const r = run(VERIFY, ['--dir', dir]);
  assert.equal(r.status, 0, r.stdout + r.stderr);
  assert.doesNotMatch(r.stdout, /NOT CHECKED/);
  assert.match(r.stdout, /not signed: no signature was given/);
  // A signature of another file is a file like any other.
  writeFileSync(join(dir, 'a.zip.sig'), 'a signature\n');
  const other = run(VERIFY, ['--dir', dir]);
  assert.equal(other.status, 1);
  assert.match(other.stdout, /^NOT CHECKED: a\.zip\.sig/m);
});

test('a file whose name begins with two dots is a file here like any other; the plan\'s check lines read the folder as the folder too', () => {
  const dir = folder('dots', { 'a.zip': 'x' });
  writeFileSync(join(dir, '..b.zip'), 'never listed');
  const r = run(VERIFY, ['--dir', dir]);
  assert.equal(r.status, 1, r.stdout + r.stderr);
  assert.match(r.stdout, /^NOT CHECKED: \.\.b\.zip/m);
  const odd = join(top, 'odd2 "$(touch ran-from-check)" dir');
  mkdirSync(odd, { recursive: true });
  // (The list of names too, whatever is in its own name.)
  const list = join(top, 'odd2 "$(touch ran-from-list)" list');
  writeFileSync(list, 'a.zip\n');
  const plan = run(MIRROR, ['--tag', 'v1.2.3', '--dir', odd, '--names', list]).stdout;
  const line = plan.split('\n').find((l) => l.startsWith('bash ') && l.includes('--dir ') && !l.includes('<folder'));
  // The line is the check of the names joined to the check of the files: each half reads the
  // folder (an empty one here), and the first, refusing, stops the second.
  const halves = line.split(' && ');
  assert.equal(halves.length, 2, line);
  const sh = (text) => spawnSync('bash', ['-c', text], { encoding: 'utf8', timeout: 120_000, cwd: top });
  const names = sh(halves[0]);
  assert.equal(names.status, 2, names.stdout + names.stderr);
  assert.match(names.stderr, /^ {2}listed and not here: a\.zip$/m);
  const ran = sh(halves[1]);
  assert.equal(ran.status, 2, ran.stdout + ran.stderr);
  assert.match(ran.stderr, /no sums file/);
  const whole = sh(line);
  assert.equal(whole.status, 2, whole.stdout + whole.stderr);
  assert.doesNotMatch(whole.stderr, /no sums file/);
  assert.equal(existsSync(join(top, 'ran-from-check')), false);
  assert.equal(existsSync(join(top, 'ran-from-list')), false);
  // The doc does not say a plain sha256sum run is the same check: it says nothing of files the sums file does not name.
  const doc = readFileSync(join(ROOT, 'docs', 'RELEASE-VERIFY-AND-MIRROR.md'), 'utf8');
  assert.doesNotMatch(doc, /does the same check/);
});

test('--all asks for the whole release: a file the sums name and that is not here fails the run', () => {
  const dir = folder('all', { 'a.zip': 'x', 'b.zip': 'y' });
  const whole = run(VERIFY, ['--dir', dir, '--all']);
  assert.equal(whole.status, 0, whole.stdout + whole.stderr);
  assert.match(whole.stdout, /2 checked, 0 named in the sums file and not here, 0 here and not named\nall good\n$/);
  rmSync(join(dir, 'b.zip'));
  const part = run(VERIFY, ['--dir', dir, '--all']);
  assert.equal(part.status, 1, part.stdout + part.stderr);
  assert.match(part.stdout, /^MISSING: b\.zip$/m);
  assert.match(part.stdout, /FAILED: 1 file of the release is not here, see above\n$/);
  assert.doesNotMatch(part.stdout, /all good/);
  // One pack of the release can still be checked by itself.
  const one = run(VERIFY, ['--dir', dir]);
  assert.equal(one.status, 0, one.stdout + one.stderr);
  assert.match(one.stdout, /^not here, so not checked: b\.zip$/m);
  assert.match(run(VERIFY, ['--help']).stdout, /--all /);
  // Who mirrors a release checks all of it.
  // (Its two lines that check files; its other `bash` lines are the check for private tests, held below.)
  const plan = run(MIRROR, ['--tag', 'v1.2.3', '--dir', dir]).stdout.split('\n').filter((l) => l.startsWith('bash ') && l.includes('verify-release.sh'));
  assert.equal(plan.length, 2);
  for (const l of plan) assert.match(l, / --all\b/);
});

// A small repository: each step is { path: text } to write (null removes the file), one commit a step.
function repoOf(name, steps) {
  const repo = join(top, name);
  mkdirSync(repo, { recursive: true });
  const git = (...args) => {
    const r = spawnSync('git', ['-c', 'user.name=t', '-c', 'user.email=t@invalid', '-c', 'core.autocrlf=false', '-c', 'commit.gpgsign=false', ...args], { cwd: repo, encoding: 'utf8', timeout: 60_000 });
    assert.equal(r.status, 0, r.stderr);
  };
  git('init', '-q');
  for (const files of steps) {
    for (const [path, text] of Object.entries(files)) {
      if (text === null) rmSync(join(repo, path));
      else {
        mkdirSync(dirname(join(repo, path)), { recursive: true });
        writeFileSync(join(repo, path), text);
      }
    }
    git('add', '-A');
    git('commit', '-q', '-m', 'a step');
  }
  git('tag', 'v1.2.3');
  return repo;
}

test('a tag that holds a private test, or whose history ever held one, is refused before any push: no-private-files.sh', () => {
  const clean = repoOf('np-clean', [{ 'crypto/a.test.js': 'x', 'wallet/test/a_test.dart': 'y', 'docs/private.md': 'z' }]);
  const ok = run(NO_PRIVATE, ['v1.2.3'], { cwd: clean });
  assert.equal(ok.status, 0, ok.stdout + ok.stderr);
  assert.match(ok.stdout, /^ok: no private test in v1\.2\.3 or in its history$/m);
  for (const [name, steps, file] of [
    ['np-js', [{ 'crypto/a.test.js': 'x' }, { 'crypto/b.private.test.js': 'p' }], 'crypto/b.private.test.js'],
    ['np-dart', [{ 'wallet/test/b_private_test.dart': 'p' }], 'wallet/test/b_private_test.dart'],
    ['np-case', [{ 'crypto/B.Private.Test.JS': 'p' }], 'crypto/B.Private.Test.JS'],
    // Taken out again by a later commit: the tag's history still holds it, and a push publishes the history.
    ['np-gone', [{ 'crypto/a.test.js': 'x', 'crypto/c.private.test.js': 'p' }, { 'crypto/c.private.test.js': null }], 'crypto/c.private.test.js'],
    // It came by a rename (git tells a moved file from a new one by its bytes), and went again.
    ['np-renamed', [{ 'crypto/d.test.js': 'the same bytes, long enough for git to see one file moved\n'.repeat(20) }, { 'crypto/d.test.js': null, 'crypto/d.private.test.js': 'the same bytes, long enough for git to see one file moved\n'.repeat(20) }, { 'crypto/d.private.test.js': null, 'crypto/e.js': 'e' }], 'crypto/d.private.test.js'],
    // A name git would print in quotes.
    ['np-odd', [{ 'crypto/caf\u00e9 x.private.test.js': 'p' }], '  crypto/caf\u00e9 x.private.test.js\n'],
  ]) {
    const r = run(NO_PRIVATE, ['v1.2.3'], { cwd: repoOf(name, steps) });
    assert.equal(r.status, 2, `${name}: ${r.stdout}${r.stderr}`);
    assert.ok(r.stderr.includes(file), `${name}: the file is named`);
    assert.doesNotMatch(r.stdout, /^ok/m, name);
  }
  // A git that fails while the history is read is no "ok".
  const bin = join(top, 'np-bin');
  mkdirSync(bin, { recursive: true });
  const real = spawnSync('bash', ['-c', 'command -v git'], { encoding: 'utf8', timeout: 30_000 }).stdout.trim();
  writeFileSync(join(bin, 'git'), `#!/usr/bin/env bash\nfor a in "$@"; do case "$a" in log|rev-list|diff-tree) exit 1 ;; esac; done\nexec "${real}" "$@"\n`);
  chmodSync(join(bin, 'git'), 0o755);
  const failing = run(NO_PRIVATE, ['v1.2.3'], { cwd: clean, env: { ...process.env, PATH: `${bin}:${process.env.PATH}` } });
  assert.equal(failing.status, 2, failing.stdout + failing.stderr);
  assert.doesNotMatch(failing.stdout, /^ok/m);
  // A file that a merge commit itself brought in (it is on neither side), and that went again.
  const merged = join(top, 'np-merge');
  mkdirSync(merged, { recursive: true });
  const g = (...args) => {
    const r = spawnSync('git', ['-c', 'user.name=t', '-c', 'user.email=t@invalid', '-c', 'core.autocrlf=false', '-c', 'commit.gpgsign=false', ...args], { cwd: merged, encoding: 'utf8', timeout: 60_000 });
    assert.equal(r.status, 0, r.stderr);
  };
  const put = (name, text) => { writeFileSync(join(merged, name), text); g('add', '-A'); };
  g('init', '-q'); put('a.js', 'a'); g('commit', '-q', '-m', 'one');
  g('checkout', '-q', '-b', 'side'); put('b.js', 'b'); g('commit', '-q', '-m', 'side');
  g('checkout', '-q', '-'); put('c.js', 'c'); g('commit', '-q', '-m', 'two');
  g('merge', '-q', '--no-ff', '--no-commit', 'side'); put('m.private.test.js', 'p'); g('commit', '-q', '-m', 'joined');
  rmSync(join(merged, 'm.private.test.js')); g('add', '-A'); g('commit', '-q', '-m', 'three');
  g('tag', 'v1.2.3');
  const byMerge = run(NO_PRIVATE, ['v1.2.3'], { cwd: merged });
  assert.equal(byMerge.status, 2, byMerge.stdout + byMerge.stderr);
  assert.match(byMerge.stderr, /^  m\.private\.test\.js$/m);
  // The reader's own git settings change nothing: a first commit that is not shown, paths told
  // from the folder it is run in, a merge's own changes not shown, another object put in the
  // place of a commit or of the tag.
  const cfg = (k, v) => ({ ...process.env, GIT_CONFIG_COUNT: '1', GIT_CONFIG_KEY_0: k, GIT_CONFIG_VALUE_0: v });
  const first = repoOf('np-first', [{ 'crypto/j.private.test.js': 'p' }, { 'crypto/j.private.test.js': null, 'crypto/k.js': 'k' }]);
  const noRoot = run(NO_PRIVATE, ['v1.2.3'], { cwd: first, env: cfg('log.showRoot', 'false') });
  assert.equal(noRoot.status, 2, noRoot.stdout + noRoot.stderr);
  const rel = repoOf('np-rel', [{ 'docs/a.md': 'a' }, { 'crypto/l.private.test.js': 'p' }]);
  const relative = run(NO_PRIVATE, ['v1.2.3'], { cwd: join(rel, 'docs'), env: cfg('diff.relative', 'true') });
  assert.equal(relative.status, 2, relative.stdout + relative.stderr);
  const quietMerge = run(NO_PRIVATE, ['v1.2.3'], { cwd: merged, env: cfg('log.diffMerges', 'off') });
  assert.equal(quietMerge.status, 2, quietMerge.stdout + quietMerge.stderr);
  // A replace ref that puts a commit without the file in the place of the one that brought it in.
  const swapped = repoOf('np-replace', [{ 'crypto/n.js': 'n' }, { 'crypto/o.private.test.js': 'p' }, { 'crypto/o.private.test.js': null }]);
  const gs = (...args) => {
    const r = spawnSync('git', ['-c', 'user.name=t', '-c', 'user.email=t@invalid', ...args], { cwd: swapped, encoding: 'utf8', timeout: 60_000 });
    assert.equal(r.status, 0, r.stderr);
    return r.stdout.trim();
  };
  const without = gs('commit-tree', 'v1.2.3~2^{tree}', '-p', 'v1.2.3~2', '-m', 'in its place');
  gs('replace', gs('rev-parse', 'v1.2.3~1'), without);
  const replaced = run(NO_PRIVATE, ['v1.2.3'], { cwd: swapped });
  assert.equal(replaced.status, 2, replaced.stdout + replaced.stderr);
  assert.match(replaced.stderr, /crypto\/o\.private\.test\.js/);
  // And one that puts another tag object in the tag's own place (a tag made with a message).
  const clean1 = gs('commit-tree', 'v1.2.3~2^{tree}', '-m', 'alone');
  gs('tag', '-a', '-m', 'the release', 'v2.0.0', 'v1.2.3');
  gs('tag', '-a', '-m', 'another', 'v2.0.1', clean1);
  gs('replace', gs('rev-parse', 'refs/tags/v2.0.0'), gs('rev-parse', 'refs/tags/v2.0.1'));
  const tagSwapped = run(NO_PRIVATE, ['v2.0.0'], { cwd: swapped });
  assert.equal(tagSwapped.status, 2, tagSwapped.stdout + tagSwapped.stderr);
  assert.match(tagSwapped.stderr, /crypto\/o\.private\.test\.js/);
  // A search of the names that fails is no "ok" either.
  const bin2 = join(top, 'np-bin2');
  mkdirSync(bin2, { recursive: true });
  writeFileSync(join(bin2, 'grep'), '#!/usr/bin/env bash\nexit 2\n');
  chmodSync(join(bin2, 'grep'), 0o755);
  const noGrep = run(NO_PRIVATE, ['v1.2.3'], { cwd: clean, env: { ...process.env, PATH: `${bin2}:${process.env.PATH}` } });
  assert.equal(noGrep.status, 2, noGrep.stdout + noGrep.stderr);
  assert.match(noGrep.stderr, /the names could not be searched/);
  assert.doesNotMatch(noGrep.stdout, /^ok/m);
  // Asked from a folder inside the repository, it still reads the whole tree.
  const sub = repoOf('np-sub', [{ 'docs/a.md': 'a', 'crypto/f.private.test.js': 'p' }]);
  const fromSub = run(NO_PRIVATE, ['v1.2.3'], { cwd: join(sub, 'docs') });
  assert.equal(fromSub.status, 2, fromSub.stdout + fromSub.stderr);
  assert.match(fromSub.stderr, /crypto\/f\.private\.test\.js/);
  // A clone without its whole history cannot answer for the history: refused.
  const deep = repoOf('np-deep', [{ 'crypto/g.private.test.js': 'p' }, { 'crypto/g.private.test.js': null, 'crypto/h.js': 'h' }, { 'crypto/i.js': 'i' }]);
  const shallow = join(top, 'np-shallow');
  const cl = spawnSync('git', ['clone', '-q', '--depth', '1', '--branch', 'v1.2.3', `file://${deep}`, shallow], { encoding: 'utf8', timeout: 60_000 });
  assert.equal(cl.status, 0, cl.stderr);
  const sh = run(NO_PRIVATE, ['v1.2.3'], { cwd: shallow });
  assert.equal(sh.status, 2, sh.stdout + sh.stderr);
  assert.match(sh.stderr, /whole history/);
  // A tag that is not there, no tag at all, and a folder that is no repository: refused, never passed over.
  assert.equal(run(NO_PRIVATE, ['v9.9.9'], { cwd: clean }).status, 2);
  assert.equal(run(NO_PRIVATE, [], { cwd: clean }).status, 2);
  assert.equal(run(NO_PRIVATE, ['v1.2.3'], { cwd: top }).status, 2);
});

test('the mirror plan joins that check to each of its pushes and to the bundle, so that a refusal stops them', () => {
  const dir = folder('mirror-np', { 'a.zip': 'x' });
  const r = run(MIRROR, ['--tag', 'v1.2.3', '--dir', dir]);
  assert.equal(r.status, 0, r.stdout + r.stderr);
  // Each push is one line with the check: pasted whole or line by line, a refusal stops it.
  const pushes = r.stdout.split('\n').filter((l) => l.includes('git push '));
  assert.equal(pushes.length, 3);
  for (const l of pushes) assert.match(l, /^bash .*no-private-files\.sh v1\.2\.3 && git push <[a-z]+-remote> v1\.2\.3$/);
  // The bundle hands out the same history: it is joined to the check as the pushes are.
  const bundle = r.stdout.split('\n').filter((l) => l.includes('git bundle create'));
  assert.equal(bundle.length, 1);
  assert.match(bundle[0], /no-private-files\.sh v1\.2\.3 && git bundle create shear-v1\.2\.3\.bundle v1\.2\.3$/);
});

test('a release folder is held to the written list of its file names, each with its full three-part version: full-version-names.sh', () => {
  const FILES = { 'shear-wallet-11.3.2-linux.zip': 'a', 'shear-sentinel_11.3.1_amd64.deb': 'b', 'ShearK-Miner-11.2.0-win-x64.zip': 'c', PKGBUILD: 'd' };
  const listed = (name, names) => {
    const file = join(top, `${name}.names`);
    writeFileSync(file, `# the files of this release\n\n${names.join('\n')}\n`);
    return file;
  };
  const without = (gone, more = {}) => Object.fromEntries([...Object.entries(FILES).filter(([f]) => f !== gone), ...Object.entries(more)]);
  const good = folder('names-good', FILES);
  writeFileSync(join(good, 'SHA256SUMS.txt.sig'), 's');
  const names = listed('names-good', Object.keys(FILES));
  const ok = run(NAMES, ['--dir', good, '--names', names]);
  assert.equal(ok.status, 0, ok.stdout + ok.stderr);
  assert.match(ok.stdout, /^ok: 4 release files, as listed; each but PKGBUILD has a full version in its name$/m);
  // A name with two parts only (as the wallet's files of 11.3.2 went out), none, one, parts that
  // are not joined by dots, or four parts: refused though the list names the same file.
  let n = 0;
  for (const bad of ['shear-wallet-11.3-linux.zip', 'shear-wallet-11.3-android.apk', 'shear-wallet-linux.zip', 'shear-wallet-v11-x64.zip', 'tool-1.2-3.zip', `tool-${[1, 2, 3, 4].join('.')}.zip`]) {
    const dir = folder(`names-bad-${n}`, { 'shear-sentinel-11.3.1-linux-x64.tar.gz': 'a', [bad]: 'b' });
    const r = run(NAMES, ['--dir', dir, '--names', listed(`names-bad-${n++}`, ['shear-sentinel-11.3.1-linux-x64.tar.gz', bad])]);
    assert.equal(r.status, 2, `${bad}: ${r.stdout}${r.stderr}`);
    assert.ok(r.stderr.includes(`  ${bad}\n`), `${bad}: the file is named`);
    assert.ok(!r.stderr.includes('shear-sentinel-11.3.1'), `${bad}: a file with its full version is not named`);
    assert.doesNotMatch(r.stdout, /^ok/m, bad);
  }
  // A full version that is not the one written down (the wallet of 11.3.2 packed as 11.3.0): the
  // file here is not on the list, and the one on the list is not here. Both are said.
  const other = folder('names-other', without('shear-wallet-11.3.2-linux.zip', { 'shear-wallet-11.3.0-linux.zip': 'a' }));
  const wrong = run(NAMES, ['--dir', other, '--names', names]);
  assert.equal(wrong.status, 2, wrong.stdout + wrong.stderr);
  assert.match(wrong.stderr, /^ {2}not on the list: shear-wallet-11\.3\.0-linux\.zip$/m);
  assert.match(wrong.stderr, /^ {2}listed and not here: shear-wallet-11\.3\.2-linux\.zip$/m);
  assert.doesNotMatch(wrong.stdout, /^ok/m);
  // A file more than the list, and a file fewer.
  const more = run(NAMES, ['--dir', folder('names-more', { ...FILES, 'extra-1.0.0.zip': 'e' }), '--names', names]);
  assert.equal(more.status, 2, more.stdout + more.stderr);
  assert.match(more.stderr, /^ {2}not on the list: extra-1\.0\.0\.zip$/m);
  const fewer = run(NAMES, ['--dir', folder('names-fewer', without('PKGBUILD')), '--names', names]);
  assert.equal(fewer.status, 2, fewer.stdout + fewer.stderr);
  assert.match(fewer.stderr, /^ {2}listed and not here: PKGBUILD$/m);
  // No list, a list that is not there, an empty list, no folder: no "ok".
  for (const args of [['--dir', good], ['--dir', good, '--names', join(top, 'no-such.names')], ['--dir', good, '--names', listed('names-empty', [])], ['--names', names], ['--dir', join(top, 'names-none'), '--names', names]]) {
    const r = run(NAMES, args);
    assert.equal(r.status, 2, `${args.join(' ')}: ${r.stdout}${r.stderr}`);
    assert.doesNotMatch(r.stdout, /^ok/m);
  }
  // The plan runs it first, on the folder it then checks and with the list it was given: files
  // with a wrong name are uploaded nowhere.
  const plan = run(MIRROR, ['--tag', 'v1.2.3', '--dir', good, '--names', names]).stdout;
  assert.match(plan, /^bash .*full-version-names\.sh --dir .*names-good --names .*names-good\.names && bash .*verify-release\.sh --dir .* --all$/m);
  assert.match(plan.replace(/\n# +/g, ' '), /\(the check says ok, or it says why not and nothing is uploaded\)/);
  // With no list the plan is for a copy of a release already out, whose keeper has none: no
  // command asks for one, the files are checked, and a comment names the check for the maker.
  const bare = run(MIRROR, ['--tag', 'v1.2.3', '--dir', good]).stdout;
  const commands = bare.split('\n').filter((l) => l !== '' && !l.startsWith('#'));
  assert.deepEqual(commands.filter((l) => l.includes('full-version-names.sh')), []);
  assert.match(commands[0], /^bash \S*verify-release\.sh --dir \S*names-good --all$/);
  assert.match(bare, /^# +bash \S*full-version-names\.sh --dir \S*names-good --names <list of the file names>$/m);
  assert.ok(commands.some((l) => /^ipfs add -r --cid-version 1 \S*names-good$/.test(l)), 'the ipfs line stands alone');
  // The copier is told what the ipfs step publishes: nothing checks his folder for a folder within.
  assert.match(bare, /^#    All that is in the folder is published, a folder within it too: it should hold the release\n#    files and the sums file alone\.\nipfs add /m);
  // An empty name for the list is no list left out: refused.
  const empty = run(MIRROR, ['--tag', 'v1.2.3', '--dir', good, '--names', '']);
  assert.equal(empty.status, 2, empty.stdout + empty.stderr);
  assert.match(empty.stderr, /--names needs a file/);
  // The doc says who needs the list, and what is on it.
  const doc = readFileSync(join(ROOT, 'docs', 'RELEASE-VERIFY-AND-MIRROR.md'), 'utf8');
  assert.ok(doc.includes('--dir <folder with the release files> [--names <list>]'));
  assert.ok(doc.includes('If you make the release, first check the names with `full-version-names.sh --dir <folder> --names <list>`'));
  assert.ok(doc.includes('(the sums file is not on the list; PKGBUILD is)'));
  assert.ok(doc.includes('A copy of a release already out needs only `verify-release.sh --all`'));
  assert.ok(doc.includes('written by hand for each release'));
  assert.ok(doc.includes('the check of the names to its steps 0 and 3 (steps 1 and 4 of the table below)'));
});

test('full-version-names.sh sees all that is in the folder: a folder within it, a link to nothing, names that begin with dots', () => {
  const FILES = { 'shear-sentinel-11.3.1-linux-x64.tar.gz': 'a', 'x-1.2.3.zip': 'b' };
  const list = join(top, 'seen.names');
  const check = (dir, names) => {
    writeFileSync(list, `${names.join('\n')}\n`);
    return run(NAMES, ['--dir', dir, '--names', list]);
  };
  const names = Object.keys(FILES);
  // With no PKGBUILD each file has its version, and the ok line says so.
  const plain = check(folder('seen-plain', FILES), names);
  assert.equal(plain.status, 0, plain.stdout + plain.stderr);
  assert.match(plain.stdout, /^ok: 2 release files, as listed, each with a full version in its name$/m);
  // A folder within it, listed or not, is no file of the release.
  const sub = folder('seen-sub', FILES);
  mkdirSync(join(sub, 'old-1.0.0'));
  writeFileSync(join(sub, 'old-1.0.0', 'notes.txt'), 'n');
  for (const l of [names, [...names, 'old-1.0.0']]) {
    const r = check(sub, l);
    assert.equal(r.status, 2, r.stdout + r.stderr);
    assert.match(r.stderr, /^ {2}not a file: old-1\.0\.0$/m);
    assert.doesNotMatch(r.stderr, /listed and not here/);
    assert.doesNotMatch(r.stdout, /^ok/m);
  }
  const link = folder('seen-link', FILES);
  symlinkSync(join(top, 'no-such-target'), join(link, 'gone-1.0.0.zip'));
  // A link to a real file is no file of the release either, listed or not: what would be
  // published is the link.
  const real = join(top, 'real-1.0.0.zip');
  writeFileSync(real, 'r');
  const linked = folder('seen-linked', FILES);
  symlinkSync(real, join(linked, 'real-1.0.0.zip'));
  for (const l of [names, [...names, 'real-1.0.0.zip']]) {
    const r = check(linked, l);
    assert.equal(r.status, 2, r.stdout + r.stderr);
    assert.match(r.stderr, /^ {2}not a file: real-1\.0\.0\.zip$/m);
    assert.doesNotMatch(r.stdout, /^ok/m);
  }
  const dangling = check(link, names);
  assert.equal(dangling.status, 2, dangling.stdout + dangling.stderr);
  assert.match(dangling.stderr, /^ {2}not a file: gone-1\.0\.0\.zip$/m);
  // A name that begins with one dot or two is held to the list like any other.
  for (const [i, dotted] of ['.hidden-1.0.0.zip', '..b-1.0.0.zip'].entries()) {
    const dir = folder(`seen-dots-${i}`, { ...FILES, [dotted]: 'd' });
    const off = check(dir, names);
    assert.equal(off.status, 2, `${dotted}: ${off.stdout}${off.stderr}`);
    assert.ok(off.stderr.includes(`  not on the list: ${dotted}\n`), dotted);
    const on = check(dir, [...names, dotted]);
    assert.equal(on.status, 0, `${dotted}: ${on.stdout}${on.stderr}`);
    assert.match(on.stdout, /^ok: 3 release files/m);
  }
});

test('the written list is read as an editor on any system saves it, and one that cannot be right is refused with the reason', () => {
  const names = ['a-1.2.3.zip', 'b-1.2.3.zip'];
  const dir = folder('list-forms', { 'a-1.2.3.zip': 'a', 'b-1.2.3.zip': 'b' });
  const list = join(top, 'forms.names');
  const check = (bytes) => { writeFileSync(list, bytes); return run(NAMES, ['--dir', dir, '--names', list]); };
  for (const [what, text] of [
    ['Windows line ends', `${names.join('\r\n')}\r\n`],
    ['no line end after the last name', names.join('\n')],
    ['a byte mark', `\ufeff${names.join('\n')}\n`],
    ['a byte mark before a comment', `\ufeff# the files\r\n${names.join('\r\n')}\r\n`],
    ['blanks at the end of a line', `${names[0]} \n${names[1]}\t \r\n \n`],
  ]) {
    const r = check(text);
    assert.equal(r.status, 0, `${what}: ${r.stdout}${r.stderr}`);
    assert.match(r.stdout, /^ok: 2 release files, as listed/m, what);
  }
  for (const [what, bytes, why] of [
    ['the sums file on the list', `${names.join('\n')}\nSHA256SUMS.txt\n`, /^full-version-names: the sums file is not listed/m],
    ['the sums file first', `SHA256SUMS.txt\n${names.join('\n')}\n`, /^full-version-names: the sums file is not listed/m],
    ['a path', `${names.join('\n')}\na/b.zip\n`, /file names, not paths/],
    ['two bytes a letter', Buffer.from(`\ufeff${names.join('\r\n')}\r\n`, 'utf16le'), /the list is not plain text: save it as UTF-8/],
  ]) {
    const r = check(bytes);
    assert.equal(r.status, 2, `${what}: ${r.stdout}${r.stderr}`);
    assert.match(r.stderr, why, what);
    assert.doesNotMatch(r.stderr, /listed and not here|not on the list/, what);
    assert.doesNotMatch(r.stdout, /^ok/m, what);
  }
});

test('with a list, the plan\'s ipfs line checks the names first: a folder with something else in it is not published', () => {
  const dir = folder('ipfs "$(touch ran-from-ipfs-dir)" dir', { 'a-1.2.3.zip': 'x' });
  const list = join(top, 'ipfs "$(touch ran-from-ipfs-list)" list');
  writeFileSync(list, 'a-1.2.3.zip\n');
  const plan = run(MIRROR, ['--tag', 'v1.2.3', '--dir', dir, '--names', list]);
  assert.equal(plan.status, 0, plan.stdout + plan.stderr);
  const lines = plan.stdout.split('\n').filter((l) => !l.startsWith('#') && l.includes('ipfs add '));
  assert.equal(lines.length, 1);
  assert.match(lines[0], /^bash \S*full-version-names\.sh --dir .* --names .* && ipfs add -r --cid-version 1 /);
  // Run with a stand-in for ipfs that writes down the last word it was given.
  const bin = join(top, 'bin-ipfs');
  mkdirSync(bin, { recursive: true });
  const got = join(top, 'ipfs-got');
  writeFileSync(join(bin, 'ipfs'), `#!/bin/sh\nfor last; do :; done\nprintf '%s' "$last" > "${got}"\n`);
  chmodSync(join(bin, 'ipfs'), 0o755);
  const paste = () => spawnSync('bash', ['-c', lines[0]], { encoding: 'utf8', timeout: 120_000, cwd: top, env: { ...process.env, PATH: `${bin}:${process.env.PATH}` } });
  const ok = paste();
  assert.equal(ok.status, 0, ok.stdout + ok.stderr);
  assert.equal(readFileSync(got, 'utf8'), dir);
  rmSync(got);
  mkdirSync(join(dir, 'notes'));
  const refused = paste();
  assert.equal(refused.status, 2, refused.stdout + refused.stderr);
  assert.match(refused.stderr, /^ {2}not a file: notes$/m);
  assert.equal(existsSync(got), false, 'nothing was published');
  assert.equal(existsSync(join(top, 'ran-from-ipfs-dir')), false);
  assert.equal(existsSync(join(top, 'ran-from-ipfs-list')), false);
});
