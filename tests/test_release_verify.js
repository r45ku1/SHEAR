// The checks anyone can make with no host of ours: scripts/release/verify-release.sh on files
// in a folder (a dry run: it reads, and never downloads, installs or publishes), the mirror
// plan that only prints, and the community node installer under a folder of its own
// (sentinel/pack/community/install-linux.sh --root). And what the container and compose files
// open to the network: the peer port and nothing else.
import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync, chmodSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..');
const VERIFY = join(ROOT, 'scripts', 'release', 'verify-release.sh');
const MIRROR = join(ROOT, 'scripts', 'release', 'mirror-plan.sh');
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
  const plan = run(MIRROR, ['--tag', 'v1.2.3', '--dir', odd]).stdout;
  const line = plan.split('\n').find((l) => l.startsWith('bash ') && l.includes('--dir ') && !l.includes('<folder'));
  const ran = spawnSync('bash', ['-c', line], { encoding: 'utf8', timeout: 120_000, cwd: top });
  assert.equal(ran.status, 2, ran.stdout + ran.stderr);
  assert.match(ran.stderr, /no sums file/);
  assert.equal(existsSync(join(top, 'ran-from-check')), false);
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
  const plan = run(MIRROR, ['--tag', 'v1.2.3', '--dir', dir]).stdout.split('\n').filter((l) => l.startsWith('bash '));
  assert.equal(plan.length, 2);
  for (const l of plan) assert.match(l, / --all\b/);
});
