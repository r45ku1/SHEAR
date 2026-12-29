// The release packs (pool/pack): the exact list of files the pool loads, the launchers that
// start it on the pack's own runtime, the archives, and the scan that keeps private text out.
import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { chmodSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, realpathSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { poolTreeRoot } from './support/pool_tree_root.js';

// Every child a test starts is bounded (tests/test_no_blocking_wait.js): a call that names no
// time of its own ends after ten minutes.
const runSync = (cmd, args = [], opts = {}) => spawnSync(cmd, args, { timeout: 600_000, ...opts });

// (The pool's own tree: this folder's root in that tree, the tree put together in the whole repository.)
const repo = poolTreeRoot();
const pack = join(repo, 'pool/pack');
const scratch = () => mkdtempSync(join(tmpdir(), 'pool-pack-'));
const python = process.platform === 'win32' ? 'python' : 'python3';
// The made-up home paths below are put together from these, so that no line of this file is one itself
// (tests/test_no_host_addresses.js reads this file as it reads all code).
const USERS = ['Us', 'ers'].join('');
const HOMES = ['ho', 'me'].join('');
// The made-up IPv6 host, likewise.
const V6 = ['3fff', 'fff', 'c012', '7a1'].join(':');

test('collect lists the pool, its worker, the regtest kit, the two modules, the verifier and the pages', async () => {
  const { collect } = await import('../pack/collect.mjs');
  const found = collect(repo);
  for (const f of ['pool/src/main.js', 'pool/src/shear_supply_worker.js', 'pool/src/shear_http.js', 'crypto/qr/dev_kit.js', 'crypto/qr/params.js', 'crypto/shear_hash.js', 'crypto/hash_lane.js']) {
    assert.ok(found.js.includes(f), f);
  }
  assert.deepEqual(found.addons, ['crypto/native/qr/hqc/shearhqc.node', 'crypto/native/shearhash.node']);
  assert.deepEqual(found.bin, ['bin/shear-qr-binius-spend']);
  assert.deepEqual(collect(repo, { exe: true }).bin, ['bin/shear-qr-binius-spend.exe']);
  for (const p of ['pool/public/index.html', 'pool/public/explorer.html', 'pool/public/miner.html', 'pool/public/shared/shear-chrome.js']) assert.ok(found.pages.includes(p), p);
  assert.ok(found.pages.every((p) => p.startsWith('pool/public/')));
  for (const f of found.js) {
    assert.ok(/^(pool\/src|crypto)\//.test(f), f);
    assert.ok(!f.startsWith('crypto/qr_dev/'), f);
  }
  // The pool's own closure, and nothing a test alone needs.
  assert.ok(!found.js.some((f) => /claim_tag_text|peer_kit|solo\.js|shear_mine|quill\/pool/.test(f)));
});

test('collect refuses an npm module, the test kit, a computed import and a missing file', async () => {
  const { collect, CollectRefused } = await import('../pack/collect.mjs');
  const tree = scratch();
  try {
    const put = (rel, text) => {
      mkdirSync(dirname(join(tree, rel)), { recursive: true });
      writeFileSync(join(tree, rel), text);
    };
    put('pool/src/main.js', "import './a.js';\nimport x from 'left-pad';\nimport '../../crypto/qr_dev/peer_kit.js';\nawait import(name);\nimport './gone.js';\n");
    put('pool/src/a.js', 'export const a = 1;\n');
    put('crypto/qr_dev/peer_kit.js', 'export const k = 1;\n');
    put('pool/public/index.html', '<!DOCTYPE html>\n');
    assert.throws(() => collect(tree), (e) => {
      assert.ok(e instanceof CollectRefused);
      const all = e.problems.join('\n');
      assert.match(all, /left-pad/);
      assert.match(all, /test kit/);
      assert.match(all, /computed name/);
      assert.match(all, /gone\.js: not found/);
      return true;
    });
  } finally {
    rmSync(tree, { recursive: true, force: true });
  }
});

test('the launcher starts the pool on the pack runtime and names the pack verifier unless one is set', { skip: process.platform === 'win32' }, () => {
  const root = scratch();
  try {
    mkdirSync(join(root, 'runtime'));
    copyFileSync(join(pack, 'shear-pool'), join(root, 'shear-pool'));
    chmodSync(join(root, 'shear-pool'), 0o755);
    writeFileSync(join(root, 'runtime/PIN'), 'v24.22.2\n');
    writeFileSync(join(root, 'runtime/node'), '#!/bin/sh\nif [ "$1" = -v ]; then echo v24.22.2; exit 0; fi\necho "verifier=$SHEAR_QR_VERIFIER"\necho "args=$*"\n');
    chmodSync(join(root, 'runtime/node'), 0o755);
    const run = (env) => runSync(join(root, 'shear-pool'), ['--x'], { encoding: 'utf8', env: { PATH: process.env.PATH, ...env } });
    const plain = run({});
    assert.equal(plain.status, 0, plain.stderr);
    assert.match(plain.stdout, new RegExp(`^verifier=${root.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}/bin/shear-qr-binius-spend$`, 'm'));
    assert.match(plain.stdout, /^args=.*\/pool\/src\/main\.js --x$/m);
    const named = run({ SHEAR_QR_VERIFIER: '/elsewhere/v' });
    assert.match(named.stdout, /^verifier=\/elsewhere\/v$/m);
    writeFileSync(join(root, 'runtime/PIN'), 'v1.0.0\n');
    const wrong = run({});
    assert.equal(wrong.status, 1);
    assert.match(wrong.stderr, /pinned to 'v1\.0\.0'/);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test('the Windows launcher does the same with node.exe', () => {
  const text = readFileSync(join(pack, 'shear-pool.cmd'), 'utf8');
  assert.match(text, /if not defined SHEAR_QR_VERIFIER set "SHEAR_QR_VERIFIER=%~dp0bin\\shear-qr-binius-spend\.exe"/);
  assert.match(text, /"%~dp0runtime\\node\.exe" "%~dp0pool\\src\\main\.js" %\*/);
  assert.match(text, /findstr \/l \/x \/g:"%~dp0runtime\\PIN"/);
});

test('finish_pack writes a reproducible tarball, a PKGBUILD naming its hash, and SHA256SUMS', () => {
  const work = scratch();
  try {
    const stage = join(work, 'shear-pool-1.0.0-linux-x64');
    mkdirSync(join(stage, 'runtime'), { recursive: true });
    writeFileSync(join(stage, 'package.json'), '{"name":"shear-pool","version":"1.0.0"}\n');
    writeFileSync(join(stage, 'shear-pool'), '#!/bin/sh\n');
    chmodSync(join(stage, 'shear-pool'), 0o755);
    writeFileSync(join(stage, 'shear-pool.service'), '[Unit]\n');
    mkdirSync(join(stage, 'sysusers.d'));
    writeFileSync(join(stage, 'sysusers.d/shear-pool.conf'), 'u shear-pool - "Shear pool" /var/lib/shear-pool\n');
    writeFileSync(join(stage, 'LICENSE'), 'MIT\n');
    const once = (out) => {
      const r = runSync(python, [join(pack, 'finish_pack.py'), 'linux', stage, out], { encoding: 'utf8', env: { ...process.env, SOURCE_DATE_EPOCH: '1700000000' } });
      assert.equal(r.status, 0, r.stderr);
      // It names what it wrote by file name: no folder of the builder is in the build log.
      assert.match(r.stdout, /^wrote shear-pool-1\.0\.0-linux-x64\.tar\.gz$/m);
      assert.equal(r.stdout.includes(work), false, 'no work path in its output');
      return readFileSync(join(out, 'shear-pool-1.0.0-linux-x64.tar.gz'));
    };
    const a = once(join(work, 'a'));
    const b = once(join(work, 'b'));
    assert.ok(a.equals(b), 'the same stage gives the same bytes');
    const sums = readFileSync(join(work, 'a/SHA256SUMS'), 'utf8');
    assert.match(sums, /^[0-9a-f]{64} {2}shear-pool-1\.0\.0-linux-x64\.tar\.gz$/m);
    const pkgbuild = readFileSync(join(work, 'a/PKGBUILD'), 'utf8');
    assert.match(pkgbuild, /^pkgname=shear-pool$/m);
    const tarSha = sums.match(/^([0-9a-f]{64}) {2}shear-pool-1\.0\.0-linux-x64\.tar\.gz$/m)[1];
    assert.match(pkgbuild, new RegExp(`sha256sums=\\('${tarSha}'\\)`));
    assert.match(pkgbuild, /\/usr\/lib\/systemd\/system\/shear-pool\.service/);
    assert.doesNotMatch(pkgbuild, /sentinel/i);
    if (existsSync('/usr/bin/dpkg-deb')) assert.ok(existsSync(join(work, 'a/shear-pool_1.0.0_amd64.deb')));
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});

test('the pack scan refuses private paths, host addresses, secrets and handoff files, and passes the public seeds', () => {
  const work = scratch();
  try {
    const scan = (files) => {
      const dir = mkdtempSync(join(work, 's-'));
      for (const [rel, body] of Object.entries(files)) {
        mkdirSync(dirname(join(dir, rel)), { recursive: true });
        writeFileSync(join(dir, rel), body);
      }
      return runSync(python, [join(pack, 'pack_check.py'), 'scan', dir], { encoding: 'utf8', env: { PATH: process.env.PATH, ...env } });
    };
    let env = {};
    const seeds = JSON.parse(readFileSync(join(repo, 'config/public_hosts.json'), 'utf8')).hosts.map((h) => h.address);
    const clean = scan({ 'a.js': `const seeds = ${JSON.stringify(seeds)}; // 127.0.0.1 and 0.0.0.0 are fine\n` });
    assert.equal(clean.status, 0, clean.stdout + clean.stderr);
    const refused = [
      ['a box path', { 'a.js': 'const p = "/root/some-folder/x";\n' }, /a\.js: a box path/],
      ['a home path', { 'b.bin': Buffer.from('\0\0/home/builder/.cargo/registry\0') }, /b\.bin: a home path/],
      ['a private address', { 'c.txt': 'host 10.20.30.40\n' }, /c\.txt: a private host address/],
      ['a key', { 'f.txt': '-----BEGIN PRIVATE KEY-----\n' }, /f\.txt: a private key/],
      ['an env file', { '.env': 'X=1\n' }, /\.env/],
      ['a handoff doc', { 'docs/OPS-HANDOFF.md': 'x\n' }, /HANDOFF/],
    ];
    for (const [name, files, word] of refused) {
      const r = scan(files);
      assert.equal(r.status, 1, name);
      assert.match(r.stdout + r.stderr, word, name);
    }
    // The operator's own words (a name, the folders of the machine that builds the packs) are
    // in no tracked file: they come from a file of the operator's, named by SHEAR_PACK_DENY at
    // the release check, one word a line, case ignored, blank lines and # lines skipped.
    const words = { 'd.md': 'see Ops-Desk-7 for this\n', 'e.txt': 'by Jane Example\n', 'g.bin': Buffer.from('\0\0jane example\0') };
    assert.equal(scan(words).status, 0, 'without a deny file the operator words are not known');
    const deny = join(work, 'deny.txt');
    writeFileSync(deny, '# the operator\'s words\n\nJane Example\nops-desk-7\n');
    env = { SHEAR_PACK_DENY: deny };
    for (const [rel, body] of Object.entries(words)) {
      const r = scan({ [rel]: body });
      assert.equal(r.status, 1, rel);
      assert.match(r.stdout, new RegExp(rel.replace('.', '\\.')), rel);
      // The word itself is not printed: the report names the file and the kind of word.
      assert.doesNotMatch(r.stdout + r.stderr, /Jane|ops-desk/i, rel);
    }
    assert.equal(scan({ 'a.js': 'nothing of theirs\n' }).status, 0);
    for (const [name, files] of refused) assert.equal(scan(files).status, 1, `${name} with a deny file`);
    // A deny file that is named and cannot be read stops the check.
    env = { SHEAR_PACK_DENY: join(work, 'no-such-file') };
    const missing = scan({ 'a.js': 'x\n' });
    assert.equal(missing.status, 2, missing.stdout + missing.stderr);
    assert.match(missing.stderr, /SHEAR_PACK_DENY/);
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});

test('the pack scan never prints what it refused: no word of the operator, no path that holds one, no address, no key', () => {
  const work = scratch();
  try {
    const deny = join(work, 'deny.txt');
    writeFileSync(deny, 'w0rd\n');
    const scan = (files) => {
      const dir = mkdtempSync(join(work, 's-'));
      for (const [rel, body] of Object.entries(files)) {
        mkdirSync(dirname(join(dir, rel)), { recursive: true });
        writeFileSync(join(dir, rel), body);
      }
      return runSync(python, [join(pack, 'pack_check.py'), 'scan', dir], { encoding: 'utf8', env: { PATH: process.env.PATH, SHEAR_PACK_DENY: deny } });
    };
    const cases = [
      ['a home folder of that name', { 'h.bin': Buffer.from(`\0\0/${HOMES}/w0rd/src/x\0`) }, /w0rd/],
      ['a file of that name', { 'w0rd-notes.txt': 'nothing\n' }, /w0rd/],
      ['a folder of that name', { 'dir-W0RD/a.js': 'const p = "/root/x";\n' }, /w0rd/i],
      ['a private address', { 'c.txt': 'host 10.20.30.40\n' }, /10\.20\.30\.40/],
      ['another host address', { 'c.txt': 'host 198.51.100.23\n' }, /198\.51\.100\.23/],
      ['a key', { 'p.txt': '-----BEGIN PRIVATE KEY-----\nMIIEvQIBADANBgkq\n' }, /MIIEvQ/],
    ];
    for (const [name, files, secret] of cases) {
      const r = scan(files);
      assert.equal(r.status, 1, name);
      assert.doesNotMatch(r.stdout + r.stderr, secret, name);
      assert.match(r.stdout, /pack_check: /, name);
    }
    assert.match(scan({ 'w0rd-notes.txt': 'x\n' }).stdout, /a name with one of the operator's words/);
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});

test('the release check names no work path and no operator word, in its own refusals or the GCC check\'s', () => {
  const work = scratch();
  try {
    const deny = join(work, 'deny.txt');
    writeFileSync(deny, 'opw0rd\n');
    // A pack with a test file under a folder of that word and a verifier that is no binary the
    // GCC check can read, checked in a work folder of that word.
    const top = join(work, 'build', 'shear-pool-1.0.0-linux-x64');
    for (const [rel, body] of [['pool/opw0rd/tests/x.test.js', 'x\n'], ['bin/shear-qr-binius-spend', Buffer.from('\x7fELF not really')], ['crypto/native/shearhash.node', Buffer.from('\x7fELF no')]]) {
      mkdirSync(dirname(join(top, rel)), { recursive: true });
      writeFileSync(join(top, rel), body);
    }
    const tar = join(work, 'p.tar.gz');
    assert.equal(runSync('tar', ['-czf', tar, '-C', join(work, 'build'), 'shear-pool-1.0.0-linux-x64']).status, 0);
    const at = join(work, 'opw0rd-work');
    const r = runSync(python, [join(pack, 'pack_check.py'), 'check', tar, '--work', at, '--require-deny'], { encoding: 'utf8', env: { PATH: process.env.PATH, SHEAR_PACK_DENY: deny } });
    assert.equal(r.status, 1, r.stdout + r.stderr);
    assert.match(r.stdout, /pack_check: /);
    assert.doesNotMatch(r.stdout + r.stderr, /opw0rd/i);
    assert.equal((r.stdout + r.stderr).includes(work), false, 'no work path');
    assert.equal((r.stdout + r.stderr).includes(tmpdir()), false, 'no machine path');
    // A member that leaves the pack is named by its kind only.
    const bad = join(work, 'bad');
    mkdirSync(join(bad, 'x'), { recursive: true });
    writeFileSync(join(bad, 'opw0rd.txt'), 'x\n');
    const tar2 = join(work, 'q.tar.gz');
    assert.equal(runSync('tar', ['-czf', tar2, '-C', join(bad, 'x'), '../opw0rd.txt']).status, 0);
    const r2 = runSync(python, [join(pack, 'pack_check.py'), 'check', tar2, '--work', at, '--require-deny'], { encoding: 'utf8', env: { PATH: process.env.PATH, SHEAR_PACK_DENY: deny } });
    assert.notEqual(r2.status, 0);
    assert.doesNotMatch(r2.stdout + r2.stderr, /opw0rd/i);
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});

test('the release check refuses a deny file with no word in it', () => {
  const work = scratch();
  try {
    const deny = join(work, 'deny.txt');
    writeFileSync(deny, '# words\n\n');
    const r = runSync(python, [join(pack, 'pack_check.py'), 'check', join(work, 'no-such.tar.gz'), '--work', join(work, 'w'), '--require-deny'], { encoding: 'utf8', env: { PATH: process.env.PATH, SHEAR_PACK_DENY: deny } });
    assert.equal(r.status, 2, r.stdout + r.stderr);
    assert.match(r.stderr, /SHEAR_PACK_DENY/);
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});

test('the pack scan refuses an IPv6 host address, an address in a name and any env file, and prints none', () => {
  const work = scratch();
  try {
    const scan = (files) => {
      const dir = mkdtempSync(join(work, 's-'));
      for (const [rel, body] of Object.entries(files)) {
        mkdirSync(dirname(join(dir, rel)), { recursive: true });
        writeFileSync(join(dir, rel), body);
      }
      return runSync(python, [join(pack, 'pack_check.py'), 'scan', dir], { encoding: 'utf8', env: { PATH: process.env.PATH } });
    };
    for (const [name, files, secret] of [
      ['an IPv6 host', { 'README.txt': `reach it at ${V6}::1 port 30303\n` }, /3fff:fff/],
      ['an IPv6 host in brackets', { 'a.conf': `listen [${V6}::2]:1111;\n` }, /3fff:fff/],
      ['a private IPv6 host', { 'b.txt': 'fd12:3456:789a::5\n' }, /fd12/],
      ['an address in a name', { '198.51.100.23.conf': 'x\n' }, /198\.51\.100\.23/],
      ['an env file', { 'pool/.env.local': 'X=1\n' }, /X=1/],
      ['an env file of a stage', { '.env.production': 'X=1\n' }, /X=1/],
    ]) {
      const r = scan(files);
      assert.equal(r.status, 1, `${name}: ${r.stdout}`);
      assert.doesNotMatch(r.stdout + r.stderr, secret, name);
    }
    // Loopback, the any-address, and what code says of addresses pass.
    const ok = scan({ 'a.js': 'const a = "::1"; const b = "::"; const c = "[::1]:30303"; const d = "::ffff:127.0.0.1"; a::b; std::io::Read;\n' });
    assert.equal(ok.status, 0, ok.stdout);
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});

test('the shipped seed list names no person', () => {
  const hosts = JSON.parse(readFileSync(join(repo, 'config/public_hosts.json'), 'utf8'));
  for (const [k, v] of Object.entries(hosts)) {
    if (typeof v !== 'string') continue;
    assert.doesNotMatch(v, /\([A-Z][A-Za-z]+, \d{1,2} [A-Z][a-z]{2} \d{4}\)/, k);
  }
});

test('a pool\'s fee or stats state is refused under any name', () => {
  const work = scratch();
  try {
    const scan = (files) => {
      const dir = mkdtempSync(join(work, 's-'));
      for (const [rel, body] of Object.entries(files)) writeFileSync(join(dir, rel), body);
      return runSync(python, [join(pack, 'pack_check.py'), 'scan', dir], { encoding: 'utf8', env: { PATH: process.env.PATH } });
    };
    const fee = `${JSON.stringify({ s: 'ab'.repeat(32), commitment: 'cd'.repeat(48) })}\n`;
    const counts = `${JSON.stringify({ v: 2, chain: 'ef'.repeat(48), savedAt: 1, all: {}, miners: [] })}\n`;
    for (const [name, files] of [
      ['a part file of the counts', { 'pool-miner-stats.json.part': counts }],
      ['an old fee file', { 'pool-fee-shares.ndjson.1': fee }],
      ['a fee file by another name', { 'fees-old.txt': fee }],
      ['the counts by another name', { 'counts.json': counts }],
    ]) {
      const r = scan(files);
      assert.equal(r.status, 1, `${name}: ${r.stdout}`);
      assert.match(r.stdout, /a pool's fee or stats state/, name);
    }
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});

test('the runtime is passed over only at the top of the pack, and only as the pinned build', () => {
  const work = scratch();
  try {
    const scan = (files) => {
      const dir = mkdtempSync(join(work, 's-'));
      for (const [rel, body] of Object.entries(files)) {
        mkdirSync(dirname(join(dir, rel)), { recursive: true });
        writeFileSync(join(dir, rel), body);
      }
      return runSync(python, [join(pack, 'pack_check.py'), 'scan', dir], { encoding: 'utf8', env: { PATH: process.env.PATH } });
    };
    for (const rel of ['runtime/node', 'runtime/node.exe', 'pool/runtime/node', 'x/runtime/node.exe']) {
      const r = scan({ [rel]: Buffer.from('\0\0/root/x\0') });
      assert.equal(r.status, 1, rel);
    }
    const pins = JSON.parse(readFileSync(join(pack, 'NODE-RUNTIME.json'), 'utf8')).artifacts;
    for (const k of ['linux-x64', 'win-x64']) assert.match(pins[k].binary && pins[k].binary.sha256, /^[0-9a-f]{64}$/, k);
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});

test('the release check runs with the operator\'s words, or not at all', () => {
  const r = runSync(python, [join(pack, 'pack_check.py'), 'check', join(repo, 'no-such.tar.gz'), '--work', join(repo, 'no-such-work'), '--require-deny'], { encoding: 'utf8', env: { PATH: process.env.PATH } });
  assert.equal(r.status, 2, r.stdout + r.stderr);
  assert.match(r.stderr, /SHEAR_PACK_DENY is not set/);
  for (const build of ['build_linux.sh', 'build_windows.sh']) {
    assert.match(readFileSync(join(pack, build), 'utf8'), /pack_check\.py check [^\n]*--require-deny/, build);
  }
});

// The proof verifier is a Shear-built ELF, so it links libgcc statically, as the native modules
// do (licensing decision 4: a Linux pack fails if a Shear-built ELF needs libgcc_s.so). Rust's
// standard library asks for gcc_s by name, which -static-libgcc does not change: the verifier's
// own link is given a folder in which libgcc_s is the toolchain's static unwinder (libgcc_eh.a).
// Its proc-macros and build scripts, which are shared objects, are not.
const gcc = runSync('gcc', ['-print-file-name=libgcc_eh.a'], { encoding: 'utf8' });
test('the Linux verifier links the static unwinder in place of libgcc_s', { skip: process.platform === 'win32' || gcc.status !== 0 }, () => {
  const kit = join(pack, 'static_libgcc.sh');
  assert.ok(existsSync(kit), 'pool/pack/static_libgcc.sh');
  const work = scratch();
  try {
    const run = (dir, env = {}) => runSync('bash', ['-c', '. "$1" && static_libgcc "$2"', 'x', kit, dir], { encoding: 'utf8', env: { PATH: process.env.PATH, ...env } });
    const dir = join(work, 'shim');
    const made = run(dir);
    assert.equal(made.status, 0, made.stderr);
    assert.equal(made.stdout.trim(), dir);
    assert.equal(realpathSync(join(dir, 'libgcc_s.a')), realpathSync(gcc.stdout.trim()));
    assert.deepEqual(readdirSync(dir), ['libgcc_s.a']);
    // A compiler that has no static unwinder (it prints the bare name back) is refused.
    const fake = join(work, 'fakecc');
    writeFileSync(fake, '#!/bin/sh\necho libgcc_eh.a\n');
    chmodSync(fake, 0o755);
    const none = run(join(work, 'none'), { CC: fake });
    assert.notEqual(none.status, 0);
    assert.match(none.stderr, /libgcc_eh\.a/);
    assert.equal(existsSync(join(work, 'none', 'libgcc_s.a')), false);
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
  // The build gives the folder to the verifier's own link alone, then checks what it needs.
  const build = readFileSync(join(pack, 'build_linux.sh'), 'utf8');
  assert.match(build, /\. pool\/pack\/static_libgcc\.sh/);
  assert.match(build, /cargo rustc --release --locked[^\n]*\\\n(?:[^\n]*\\\n)*[^\n]*-- -L "native=\$\{STATIC_LIBGCC\}"/);
  assert.doesNotMatch(build, /cargo build --release --locked/);
  assert.match(build, /release_notices\.py no-gcc-runtime "\$\{VERIFIER\}"/);
});

// A Windows link leaves libstdc++'s std::random_device helpers (which use rdrand only after
// cpuid reports it) with no symbol of their own: objdump names each by its section,
// .text$<name>. The ISA scan reads that as the function <name>, which its allowance holds, so
// the Windows shearhash.node is not refused for them. (The Linux build names the bare symbol.)
test('the ISA scan reads a Windows section label as its function', () => {
  const probe = [
    'import sys',
    `sys.path.insert(0, ${JSON.stringify(join(repo, 'scripts'))})`,
    'import isa_scan as s',
    'for label in sys.argv[1:]:',
    '    f = s.function_of(label)',
    '    print(f, sorted(s.allowed_for("shearhash.node", f, True)))',
  ].join('\n');
  const r = runSync(python, ['-c', probe,
    '.text$_ZNSt12_GLOBAL__N_112__x86_rdrandEPv', '.text$_ZNSt12_GLOBAL__N_112__x86_rdseedEPv',
    '.text$_ZNSt12_GLOBAL__N_119__x86_rdseed_rdrandEPv', '_ZNSt12_GLOBAL__N_1L12__x86_rdrandEPv@plt'], { encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  assert.deepEqual(r.stdout.trim().split('\n'), [
    "_ZNSt12_GLOBAL__N_112__x86_rdrandEPv ['rdrand']",
    "_ZNSt12_GLOBAL__N_112__x86_rdseedEPv ['rdrand']",
    "_ZNSt12_GLOBAL__N_119__x86_rdseed_rdrandEPv ['rdrand']",
    "_ZNSt12_GLOBAL__N_1L12__x86_rdrandEPv ['rdrand']",
  ]);
});

test('the pack scan refuses a home path in forward slashes, a macOS home path, a short private IPv6 address and every env file name, and prints none of them', () => {
  const work = scratch();
  try {
    const scan = (files) => {
      const dir = mkdtempSync(join(work, 's-'));
      for (const [rel, body] of Object.entries(files)) {
        mkdirSync(dirname(join(dir, rel)), { recursive: true });
        writeFileSync(join(dir, rel), body);
      }
      return runSync(python, [join(pack, 'pack_check.py'), 'scan', dir], { encoding: 'utf8', env: { PATH: process.env.PATH } });
    };
    for (const [name, files, kind, secret] of [
      ['a Windows home path in forward slashes', { 'a.txt': `built in C:/${USERS}/ann7/src\n` }, /a\.txt: a Windows home path/, /ann7/],
      ['a Windows home path on another drive', { 'a.js': 'const p = "d:/users/ann7/x";\n' }, /a\.js: a Windows home path/, /ann7/],
      ['a macOS home path', { 'b.bin': Buffer.from(`\0\0/${USERS}/ann7/.cargo/registry/src\0`) }, /b\.bin: a home path/, /ann7/],
      ['a macOS home path in text', { 'b.txt': `see /${USERS}/ann7/notes\n` }, /b\.txt: a home path/, /ann7/],
      ['a private IPv6 address of two groups', { 'c.txt': 'host fd12::1\n' }, /c\.txt: a private host address/, /fd12/],
      ['a link-local IPv6 address', { 'c.conf': 'listen [fe80::1]:30303;\n' }, /c\.conf: a private host address/, /fe80/],
      ['an .envrc', { '.envrc': 'X=1\n' }, /\.envrc: an env file/, /X=1/],
      ['a local env file of a name', { 'pool/x.env.local': 'X=1\n' }, /x\.env\.local: an env file/, /X=1/],
      ['an env file of a stage', { '.env.production': 'X=1\n' }, /\.env\.production: an env file/, /X=1/],
      ['an env file by its end', { 'site.env': 'X=1\n' }, /site\.env: an env file/, /X=1/],
    ]) {
      const r = scan(files);
      assert.equal(r.status, 1, `${name}: ${r.stdout}`);
      assert.match(r.stdout, kind, name);
      assert.doesNotMatch(r.stdout + r.stderr, secret, name);
    }
    // The seed list, loopback, the documentation range and binary noise pass as before.
    const seeds = JSON.parse(readFileSync(join(repo, 'config/public_hosts.json'), 'utf8')).hosts.map((h) => h.address);
    const ok = scan({
      'a.js': `const seeds = ${JSON.stringify(seeds)}; const a = "::1"; const d = "2001:db8::1"; const e = "[2001:db8:0:1::5]:30303"; fd::a; std::fe::x;\n`,
      'n.bin': Buffer.from('\0\0fd12::1\0fe80::\0fc00::\0'),
      'environment.js': 'x\n',
      'envrc.md': 'x\n',
    });
    assert.equal(ok.status, 0, ok.stdout);
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});

// Round 10 (PA P3-1): the macOS home rule wanted a slash after the name, so a home named so at a
// line's or a text's end, or in quotes, passed. It matches as the /home/ rule does.
test('the pack scan refuses a macOS home with no trailing slash, as it does a /home/ one, and prints neither name', { skip: process.platform === 'win32' }, () => {
  const work = scratch();
  try {
    const scan = (files) => {
      const dir = mkdtempSync(join(work, 's-'));
      for (const [rel, body] of Object.entries(files)) writeFileSync(join(dir, rel), body);
      return runSync(python, [join(pack, 'pack_check.py'), 'scan', dir], { encoding: 'utf8', env: { PATH: process.env.PATH } });
    };
    for (const [name, files, kind] of [
      ['a macOS home at a line\'s end', { 'd.txt': `cd /${USERS}/alice\nnext\n` }, /d\.txt: a home path/],
      ['a macOS home in quotes', { 'd.js': `const h = "/${USERS}/alice";\n` }, /d\.js: a home path/],
      ['a macOS home at the text\'s end', { 'd.md': `see /${USERS}/alice` }, /d\.md: a home path/],
      [`a /${HOMES}/ home at the text's end`, { 'e.md': `see /${HOMES}/alice` }, /e\.md: a home path/],
    ]) {
      const r = scan(files);
      assert.equal(r.status, 1, `${name}: ${r.stdout}`);
      assert.match(r.stdout, kind, name);
      assert.doesNotMatch(r.stdout + r.stderr, /alice/, name);
    }
    // A Windows home is still named as one, and /Users/ with no name after it passes.
    const win = scan({ 'w.txt': `C:/${USERS}/alice\n` });
    assert.match(win.stdout, /w\.txt: a Windows home path/);
    assert.equal(scan({ 'ok.md': 'macOS keeps homes under /Users/ and Linux under /home/ too.\n' }).status, 0);
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});

test('the macOS build checks its pack with the operator\'s words before it puts the archive out', () => {
  const build = readFileSync(join(pack, 'build_macos.sh'), 'utf8');
  const check = build.search(/^python3 pool\/pack\/pack_check\.py check "\$\{WORK\}\/\$\{NAME\}\.tar\.gz" --work "\$\{WORK\}" --require-deny$/m);
  assert.ok(check > 0, 'build_macos.sh runs pack_check.py check with --require-deny');
  // The archive is made in the work folder and goes out only after the check passes.
  const out = build.search(/^mv -f "\$\{WORK\}\/\$\{NAME\}\.tar\.gz" "\$\{OUT\}\/\$\{NAME\}\.tar\.gz"$/m);
  assert.ok(out > check, 'the archive is put out after the check');
  assert.ok(build.indexOf('write_sha256') > out && build.indexOf('write_sums') > out, 'its sums are written after the check');
  // An old archive of that name is removed first, so a refused pack leaves none behind.
  const old = build.search(/^rm -f "\$\{OUT\}\/\$\{NAME\}\.tar\.gz" "\$\{OUT\}\/\$\{NAME\}\.tar\.gz\.sha256"$/m);
  assert.ok(old > 0 && old < check, 'the old archive is removed before the check');
  assert.doesNotMatch(build, /write_tar\(stage, os\.path\.join\(out/, 'the archive is not made in its place');
});

test('the release check of a macOS pack passes a whole one and refuses a binary of another platform', () => {
  const work = scratch();
  try {
    const deny = join(work, 'deny.txt');
    writeFileSync(deny, 'opw0rd\n');
    const macho = Buffer.concat([Buffer.from([0xcf, 0xfa, 0xed, 0xfe]), Buffer.from('\0\0\0\0 a binary')]);
    const make = (name, bins, drop = []) => {
      const top = join(work, name, 'shear-pool-1.0.0-darwin-arm64');
      const files = {
        'package.json': '{"name":"shear-pool","version":"1.0.0"}\n', LICENSE: 'MIT\n', 'THIRD_PARTY_NOTICES.txt': 'x\n', 'DEPENDENCIES.md': 'x\n', 'README.txt': 'x\n',
        'runtime/PIN': 'v24.22.2\n', 'runtime/node': bins, 'bin/shear-qr-binius-spend': bins, 'crypto/native/shearhash.node': bins, 'crypto/native/qr/hqc/shearhqc.node': bins,
        'pool/src/main.js': 'x\n', 'pool/src/shear_supply_worker.js': 'x\n', 'crypto/qr/params.js': 'x\n', 'pool/public/index.html': 'x\n',
        'config/public_hosts.json': readFileSync(join(repo, 'config/public_hosts.json')), 'shear-pool': '#!/bin/sh\n', 'example.sh': '#!/bin/sh\n',
      };
      for (const rel of drop) delete files[rel];
      for (const [rel, body] of Object.entries(files)) {
        mkdirSync(dirname(join(top, rel)), { recursive: true });
        writeFileSync(join(top, rel), body);
      }
      const tar = join(work, `${name}-shear-pool-1.0.0-darwin-arm64.tar.gz`);
      assert.equal(runSync('tar', ['-czf', tar, '-C', join(work, name), 'shear-pool-1.0.0-darwin-arm64']).status, 0);
      return runSync(python, [join(pack, 'pack_check.py'), 'check', tar, '--work', join(work, 'w'), '--require-deny'], { encoding: 'utf8', env: { PATH: process.env.PATH, SHEAR_PACK_DENY: deny } });
    };
    const whole = make('mac', macho);
    assert.equal(whole.status, 0, whole.stdout + whole.stderr);
    const elf = make('elf', Buffer.from('\x7fELF\0\0 a binary'));
    assert.equal(elf.status, 1, elf.stdout + elf.stderr);
    assert.match(elf.stdout, /runtime\/node: not a macOS binary/);
    // A pack without its example start is not whole.
    const bare = make('bare', macho, ['example.sh']);
    assert.equal(bare.status, 1, bare.stdout + bare.stderr);
    assert.match(bare.stdout, /example\.sh: missing/);
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});

// A skeptic's find (C-2): the licence files a pack carries are listed by git. In a tree that is
// no git clone the list was empty, and the pack was staged with none and no word said.
test('staging stops, saying so, when no licence file is listed; with the list it carries each one', { skip: process.platform === 'win32' }, () => {
  const dir = scratch();
  try {
    for (const f of ['package.json', 'LICENSE', 'pool/pack/stage_common.sh', 'pool/pack/DEPENDENCIES.md', 'pool/pack/README.txt', 'config/public_hosts.json', 'pool/deploy/nginx-stratum-tls.conf', 'pool/deploy/nginx-mypool.site.conf', 'deploy/nginx-shear-stats-cache.conf']) {
      mkdirSync(dirname(join(dir, f)), { recursive: true });
      copyFileSync(join(repo, f), join(dir, f));
    }
    mkdirSync(join(dir, 'LICENSES'));
    writeFileSync(join(dir, 'LICENSES/MIT.txt'), 'the licence\n');
    writeFileSync(join(dir, 'notices'), 'the notices\n');
    const stage = (git) => runSync('bash', ['-c', `set -e; ${git}; . pool/pack/stage_common.sh; mkdir -p stage; stage_common "$PWD/stage" "$PWD/notices"; echo staged`], { cwd: dir, encoding: 'utf8', env: { PATH: process.env.PATH } });
    // No clone: git lists nothing (here it fails, as it does outside a clone).
    const bare = stage('git() { return 128; }');
    assert.notEqual(bare.status, 0, 'the staging stops');
    assert.doesNotMatch(bare.stdout, /staged/);
    assert.match(bare.stderr, /stage_common: no licence file is listed/);
    // A clone that lists none is refused the same way.
    const none = stage('git() { :; }');
    assert.notEqual(none.status, 0);
    assert.match(none.stderr, /stage_common: no licence file is listed/);
    rmSync(join(dir, 'stage'), { recursive: true, force: true });
    const whole = stage("git() { printf 'LICENSES/MIT.txt\\n'; }");
    assert.equal(whole.status, 0, whole.stderr);
    assert.match(whole.stdout, /staged/);
    assert.equal(readFileSync(join(dir, 'stage/LICENSES/MIT.txt'), 'utf8'), 'the licence\n');
    assert.ok(existsSync(join(dir, 'stage/THIRD_PARTY_NOTICES.txt')));
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

// The mainnet 11.2 release (C-1255): each pack carries an example start, example.sh beside the
// Linux and macOS launcher and example.bat beside the Windows one, with mainnet settings and
// placeholders only.
test('the packs are the mainnet 11.2 release', () => {
  const pkg = JSON.parse(readFileSync(join(repo, 'package.json'), 'utf8'));
  assert.equal(pkg.version, '11.2.0');
  // The lock file names the same release: an npm install would otherwise rewrite it, and the
  // gate's tree would then have changes.
  const lock = JSON.parse(readFileSync(join(repo, 'package-lock.json'), 'utf8'));
  assert.equal(lock.version, pkg.version, 'package-lock.json version');
  assert.equal(lock.packages[''].version, pkg.version, 'package-lock.json packages[""].version');
  assert.equal(lock.name, pkg.name);
  assert.equal(lock.packages[''].name, pkg.name);
});

test('a pack the check cannot take apart (a link member, two top folders) stops it with exit 2, in one line with no path', () => {
  const work = scratch();
  try {
    const deny = join(work, 'deny.txt');
    writeFileSync(deny, 'opw0rd\n');
    const make = (name, members) => {
      const at = join(work, name);
      const r = runSync(python, ['-c', `import sys, tarfile
with tarfile.open(sys.argv[1], "w:gz") as t:
    for spec in sys.argv[2:]:
        kind, name = spec.split(":", 1)
        m = tarfile.TarInfo(name)
        if kind == "d":
            m.type = tarfile.DIRTYPE
        else:
            m.type = tarfile.SYMTYPE
            m.linkname = "../../outside"
        t.addfile(m)
`, at, ...members], { encoding: 'utf8' });
      assert.equal(r.status, 0, r.stderr);
      return at;
    };
    const top = 'shear-pool-1.0.0-linux-x64';
    for (const archive of [make('link-linux-x64.tar.gz', [`d:${top}`, `l:${top}/runtime`]), make('two-linux-x64.tar.gz', [`d:${top}`, 'd:other'])]) {
      const at = join(work, 'w');
      const r = runSync(python, [join(pack, 'pack_check.py'), 'check', archive, '--work', at, '--require-deny'], { encoding: 'utf8', env: { PATH: process.env.PATH, SHEAR_PACK_DENY: deny }, timeout: 20000 });
      const all = r.stdout + r.stderr;
      assert.equal(r.status, 2, all);
      assert.match(all.trim(), /^pack_check: stopped: [^\n]+$/);
      assert.doesNotMatch(all, /Traceback|File "/);
      assert.equal(all.includes(work), false, 'no work path');
      assert.equal(all.includes(tmpdir()), false, 'no machine path');
    }
    // The docstring says so too.
    assert.match(readFileSync(join(pack, 'pack_check.py'), 'utf8'), /that cannot go on \(an archive that cannot be read\) stops with one line that names no path\s*\n?\s*\(exit 2\)/);
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});

test('the build scripts print the pack\'s file name, never a folder of the builder', () => {
  // A build log is pasted into a PR or a handoff: it holds no path of the machine.
  const folders = /\$\{?(OUT|WORK|SHIP|STAGE|ROOT|LIST|NODE)\b/;
  for (const build of ['build_linux.sh', 'build_windows.sh', 'build_macos.sh']) {
    const text = readFileSync(join(pack, build), 'utf8');
    text.split('\n').forEach((line, i) => {
      // What the script says (echo or printf to the log, not into a file).
      if (!/^\s*(echo|printf)\b/.test(line) || /\s>{1,2}\s*"?\$\{?(STAGE|WORK|OUT|SHIP)/.test(line)) return;
      assert.doesNotMatch(line, folders, `${build}:${i + 1}`);
    });
    assert.doesNotMatch(text, /print\("wrote", (archive|out|p)\)/, build);
  }
  assert.match(readFileSync(join(pack, 'build_linux.sh'), 'utf8'), /^echo "wrote \$\{NAME\}\.tar\.gz"$/m);
  assert.match(readFileSync(join(pack, 'build_windows.sh'), 'utf8'), /^echo "wrote \$\{NAME\}\.zip"$/m);
  assert.match(readFileSync(join(pack, 'build_macos.sh'), 'utf8'), /^print\("wrote", os\.path\.basename\(archive\)\)$/m);
  const finish = readFileSync(join(pack, 'finish_pack.py'), 'utf8');
  assert.doesNotMatch(finish, /print\("wrote", p\)/);
  assert.doesNotMatch(finish, /SystemExit\(f"[^"]*\{full\}/, 'finish_pack names a file by its place in the stage');
  // Nor the runtime's cache folder, when it is not there.
  for (const line of readFileSync(join(pack, 'runtime_pin.sh'), 'utf8').split('\n').filter((l) => /^\s*echo\b/.test(l))) assert.doesNotMatch(line, /\$\{?(cache|RUNTIME_FILE|partial)\b/, line);
});

test('the example start runs the pack launcher with the mainnet settings, in private folders of the user\'s own, and names no fee', { skip: process.platform === 'win32' }, () => {
  const work = scratch();
  try {
    const top = join(work, 'pack');
    const home = join(work, 'home');
    mkdirSync(top);
    mkdirSync(home);
    copyFileSync(join(pack, 'example.sh'), join(top, 'example.sh'));
    chmodSync(join(top, 'example.sh'), 0o755);
    // The pack's launcher, as a stand-in that prints what it was started with.
    writeFileSync(join(top, 'shear-pool'), '#!/bin/sh\nenv | grep "^SHEAR_" | sort\necho "args:$*"\n');
    chmodSync(join(top, 'shear-pool'), 0o755);
    const run = runSync('/bin/sh', [join(top, 'example.sh'), '--x', 'y'], { encoding: 'utf8', env: { PATH: process.env.PATH, HOME: home } });
    assert.equal(run.status, 0, run.stderr);
    const state = join(home, '.shear-pool');
    assert.deepEqual(run.stdout.trim().split('\n'), [
      'SHEAR_SENTINEL=127.0.0.1:30303',
      'SHEAR_STATS=127.0.0.1:8088',
      `SHEAR_STATS_DIR=${join(state, 'stats')}`,
      'SHEAR_STRATUM=3333',
      `SHEAR_VERIFY_DIR=${join(state, 'verify')}`,
      'args:--x y',
    ]);
    // The folders the pool refuses unless they are the owner's alone are made so.
    for (const d of ['verify', 'stats']) assert.equal(statSync(join(state, d)).mode & 0o777, 0o700, d);
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});

test('both example starts hold mainnet settings and placeholders only, and every pack build puts its own in', () => {
  const sh = readFileSync(join(pack, 'example.sh'), 'utf8');
  const bat = readFileSync(join(pack, 'example.bat'), 'utf8');
  for (const [name, text] of [['example.sh', sh], ['example.bat', bat]]) {
    // Loopback only: no other address, and the mainnet Sentinel port the pool dials.
    for (const ip of text.match(/\b\d{1,3}(?:\.\d{1,3}){3}\b/g) || []) assert.equal(ip, '127.0.0.1', `${name}: ${ip}`);
    assert.match(text, /SHEAR_SENTINEL=127\.0\.0\.1:30303/, name);
    // No key, tag, token or pay code: no long run of hex or base64.
    assert.doesNotMatch(text, /[0-9a-fA-F]{32,}|[A-Za-z0-9+/]{40,}/, name);
    // The mainnet book alone: no other network is named or chosen.
    assert.doesNotMatch(text, /testnet|regtest|devnet|SHEAR_NETWORK/i, name);
    // A fee is the owner's choice: shown, never set, and its tag is a placeholder.
    assert.match(text, /SHEAR_FEE_TAG=<[^>]+>/, name);
    for (const line of text.split('\n').filter((l) => /SHEAR_FEE_/.test(l))) assert.match(line, /^\s*(#|rem )/, `${name}: ${line}`);
  }
  assert.match(sh, /^#!\/bin\/sh\n/);
  assert.match(sh, /exec "\$\{?here\}?\/shear-pool" "\$@"/);
  assert.match(bat, /^@echo off\n/);
  assert.match(bat, /call "%~dp0shear-pool\.cmd" %\*/);
  for (const v of ['SHEAR_SENTINEL=127.0.0.1:30303', 'SHEAR_STRATUM=3333', 'SHEAR_STATS=127.0.0.1:8088']) assert.ok(bat.includes(`set "${v}"`), v);
  assert.match(bat, /set "SHEAR_VERIFY_DIR=%STATE%\\verify"/);
  assert.match(bat, /set "SHEAR_STATS_DIR=%STATE%\\stats"/);
  // Each build stages its own example, and its check refuses a pack without it.
  assert.match(readFileSync(join(pack, 'build_linux.sh'), 'utf8'), /install -m 0755 pool\/pack\/example\.sh "\$\{STAGE\}\/example\.sh"/);
  assert.match(readFileSync(join(pack, 'build_macos.sh'), 'utf8'), /install -m 0755 pool\/pack\/example\.sh "\$\{STAGE\}\/example\.sh"/);
  assert.match(readFileSync(join(pack, 'build_windows.sh'), 'utf8'), /install -m 0644 pool\/pack\/example\.bat "\$\{STAGE\}\/example\.bat"/);
  assert.match(readFileSync(join(pack, 'pack_check.py'), 'utf8'), /"example\.bat" if windows else "example\.sh"/);
  // The pack's README says how to start from it.
  const readme = readFileSync(join(pack, 'README.txt'), 'utf8');
  assert.match(readme, /example\.sh/);
  assert.match(readme, /example\.bat/);
});

test('every text file a pack carries passes the pack scan, so the release check refuses no pack of this tree', { skip: process.platform === 'win32' }, async () => {
  const { collect } = await import('../pack/collect.mjs');
  const found = collect(repo);
  // What stage_common and the builds add beside the pool's own files.
  const beside = ['package.json', 'LICENSE', 'pool/pack/DEPENDENCIES.md', 'pool/pack/README.txt', 'config/public_hosts.json', 'pool/deploy/nginx-stratum-tls.conf', 'pool/deploy/nginx-mypool.site.conf', 'deploy/nginx-shear-stats-cache.conf', 'deploy/shear-pool.service', 'pool/pack/shear-pool', 'pool/pack/shear-pool.cmd', 'pool/pack/example.sh', 'pool/pack/example.bat', 'pool/pack/sysusers.d/shear-pool.conf'];
  const work = scratch();
  try {
    for (const rel of [...found.js, ...found.pages, ...beside]) {
      mkdirSync(dirname(join(work, rel)), { recursive: true });
      copyFileSync(join(repo, rel), join(work, rel));
    }
    const r = runSync(python, [join(pack, 'pack_check.py'), 'scan', work], { encoding: 'utf8', env: { PATH: process.env.PATH } });
    assert.equal(r.status, 0, r.stdout + r.stderr);
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});

test('a name refused as a secret is not printed: the scan names its rule and its folder, in every line about it', () => {
  const work = scratch();
  try {
    const dir = join(work, 's');
    for (const [rel, body] of [
      ['pay-she1qqqq.txt', 'host 10.20.30.40\n'],
      ['keys/k7zzz9.seed', 'x\n'],
      ['conf/srv-abc123.pem', 'x\n'],
      ['pool-spend-q8q8q8.json', 'x\n'],
      ['s3cr3tdir.seed/inner.txt', 'see /root/x\n'],
    ]) {
      mkdirSync(dirname(join(dir, rel)), { recursive: true });
      writeFileSync(join(dir, rel), body);
    }
    const r = runSync(python, [join(pack, 'pack_check.py'), 'scan', dir], { encoding: 'utf8', env: { PATH: process.env.PATH } });
    assert.equal(r.status, 1, r.stdout + r.stderr);
    const all = r.stdout + r.stderr;
    for (const secret of ['she1qqqq', 'k7zzz9', 'abc123', 'q8q8q8', 's3cr3tdir']) assert.equal(all.includes(secret), false, secret);
    assert.match(r.stdout, /^pack_check: \[name withheld\]: a pay-code or seed file$/m);
    assert.match(r.stdout, /^pack_check: \[name withheld\]: a private host address$/m);
    assert.match(r.stdout, /^pack_check: keys\/\[name withheld\]: a pay-code or seed file$/m);
    assert.match(r.stdout, /^pack_check: conf\/\[name withheld\]: a key file$/m);
    assert.match(r.stdout, /^pack_check: \[name withheld\]\/inner\.txt: a box path$/m);
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});

test('a file the scan cannot read, or an archive the check cannot open, is one line with no path and no traceback', { skip: process.platform === 'win32' }, () => {
  const work = scratch();
  try {
    const deny = join(work, 'deny.txt');
    writeFileSync(deny, 'opw0rd\n');
    const env = { PATH: process.env.PATH, SHEAR_PACK_DENY: deny };
    // A FIFO is no file a pack carries: it is refused, never opened (an open would wait for ever).
    const dir = join(work, 's');
    mkdirSync(dir);
    writeFileSync(join(dir, 'a.js'), 'x\n');
    assert.equal(runSync('mkfifo', [join(dir, 'pipe')]).status, 0);
    const r = runSync(python, [join(pack, 'pack_check.py'), 'scan', dir], { encoding: 'utf8', env, timeout: 20000 });
    assert.equal(r.status, 1, `${r.status} ${r.signal} ${r.stdout}${r.stderr}`);
    assert.match(r.stdout, /^pack_check: pipe: not a plain file$/m);
    // An archive that is not there stops the check in one line with no path.
    const at = join(work, 'w');
    const c = runSync(python, [join(pack, 'pack_check.py'), 'check', join(work, 'gone-linux-x64.tar.gz'), '--work', at, '--require-deny'], { encoding: 'utf8', env, timeout: 20000 });
    assert.equal(c.status, 2, c.stdout + c.stderr);
    // A corrupt one too.
    writeFileSync(join(work, 'bad-linux-x64.tar.gz'), 'not a gzip\n');
    const b = runSync(python, [join(pack, 'pack_check.py'), 'check', join(work, 'bad-linux-x64.tar.gz'), '--work', at, '--require-deny'], { encoding: 'utf8', env, timeout: 20000 });
    assert.equal(b.status, 2, b.stdout + b.stderr);
    for (const x of [r, c, b]) {
      const all = x.stdout + x.stderr;
      assert.doesNotMatch(all, /Traceback|File "/);
      assert.equal(all.includes(work), false, 'no work path');
      assert.equal(all.includes(tmpdir()), false, 'no machine path');
      assert.equal(all.includes(repo), false, 'no tree path');
    }
    for (const x of [c, b]) assert.match((x.stdout + x.stderr).trim(), /^pack_check: stopped: [^\n]+$/);
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});

test('finish_pack put moves a checked pack from its staging folder into the pack folder and adds it to SHA256SUMS', () => {
  const work = scratch();
  try {
    const ship = join(work, 'ship');
    const out = join(work, 'out');
    mkdirSync(ship);
    mkdirSync(out);
    writeFileSync(join(ship, 'shear-pool-1.0.0-linux-x64.tar.gz'), 'tar\n');
    writeFileSync(join(ship, 'shear-pool-1.0.0-linux-x64.tar.gz.sha256'), 'x  shear-pool-1.0.0-linux-x64.tar.gz\n');
    writeFileSync(join(ship, 'PKGBUILD'), 'pkgname=shear-pool\n');
    writeFileSync(join(ship, 'SHA256SUMS'), 'staging sums\n');
    // The other platform's pack, already out, keeps its row.
    writeFileSync(join(out, 'shear-pool-1.0.0-win-x64.zip'), 'zip\n');
    writeFileSync(join(out, 'SHA256SUMS'), `${'a'.repeat(64)}  shear-pool-1.0.0-win-x64.zip\n`);
    const r = runSync(python, [join(pack, 'finish_pack.py'), 'put', ship, out], { encoding: 'utf8', env: { PATH: process.env.PATH } });
    assert.equal(r.status, 0, r.stdout + r.stderr);
    assert.deepEqual(readdirSync(ship), [], 'nothing is left in the staging folder but what is not shipped');
    for (const n of ['shear-pool-1.0.0-linux-x64.tar.gz', 'shear-pool-1.0.0-linux-x64.tar.gz.sha256', 'PKGBUILD']) assert.ok(existsSync(join(out, n)), n);
    const sums = readFileSync(join(out, 'SHA256SUMS'), 'utf8');
    assert.match(sums, /^[0-9a-f]{64} {2}shear-pool-1\.0\.0-linux-x64\.tar\.gz$/m);
    assert.match(sums, /^[0-9a-f]{64} {2}PKGBUILD$/m);
    assert.match(sums, new RegExp(`^${'a'.repeat(64)} {2}shear-pool-1\\.0\\.0-win-x64\\.zip$`, 'm'));
    assert.doesNotMatch(sums, /staging|\.sha256$/m);
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});

test('the Linux and Windows builds make and check their pack in the work folder, and put out only a pack that passes', () => {
  for (const [build, ext] of [['build_linux.sh', 'tar.gz'], ['build_windows.sh', 'zip'], ['build_macos.sh', 'tar.gz']]) {
    const text = readFileSync(join(pack, build), 'utf8');
    // The staged folder is in the work folder (removed on any exit), never in OUT.
    assert.match(text, /^STAGE="\$\{WORK\}\/\$\{NAME\}"$/m, build);
    assert.doesNotMatch(text, /STAGE="\$\{OUT\}/, build);
    assert.ok(text.indexOf('WORK="$(mktemp -d') < text.search(/^STAGE=/m), `${build}: WORK before STAGE`);
    if (build === 'build_macos.sh') continue;
    const made = text.search(/^python3 pool\/pack\/finish_pack\.py (linux|windows) "\$\{STAGE\}" "\$\{SHIP\}"$/m);
    const check = text.search(new RegExp(`^python3 pool/pack/pack_check\\.py check "\\$\\{SHIP\\}/\\$\\{NAME\\}\\.${ext.replace('.', '\\.')}" --work "\\$\\{WORK\\}" --require-deny$`, 'm'));
    const put = text.search(/^python3 pool\/pack\/finish_pack\.py put "\$\{SHIP\}" "\$\{OUT\}"$/m);
    assert.ok(made > 0, `${build}: the archives are made in the staging folder`);
    assert.ok(check > made, `${build}: then checked there`);
    assert.ok(put > check, `${build}: then put out`);
    assert.match(text, /^SHIP="\$\{WORK\}\/ship"$/m, build);
    assert.doesNotMatch(text, /finish_pack\.py (linux|windows) "\$\{STAGE\}" "\$\{OUT\}"/, build);
    // An old pack of that name is removed first, so a refused pack leaves none behind.
    const old = text.search(new RegExp(`^rm -f "\\$\\{OUT\\}/\\$\\{NAME\\}\\.${ext.replace('.', '\\.')}" "\\$\\{OUT\\}/\\$\\{NAME\\}\\.${ext.replace('.', '\\.')}\\.sha256"`, 'm'));
    assert.ok(old > 0 && old < made, `${build}: the old pack is removed before the new one is made`);
  }
});

// A build log is pasted into a PR or a handoff, so it names no folder of the builder: the ISA
// scan names each file by its base name, make is told not to print the folders it enters, and
// a step whose output names whole paths (make's echoed commands, cmake's build folder, cargo's
// path crates) writes it to a log in the work folder; a step that fails keeps that log in the
// pack folder, named there by its base name alone.
const objdump = runSync('objdump', ['--version'], { encoding: 'utf8' });
test('the ISA scan names each file by its base name, never by the folder it was given', { skip: process.platform === 'win32' || objdump.status !== 0 || !existsSync('/bin/true') }, () => {
  const work = scratch();
  try {
    const dir = join(work, 'abs-probe-folder');
    mkdirSync(dir);
    copyFileSync('/bin/true', join(dir, 'probe.bin'));
    writeFileSync(join(dir, 'junk.node'), 'not an object\n');
    const isa = join(repo, 'scripts/isa_scan.py');
    const runs = [
      [runSync(python, [isa, join(dir, 'probe.bin')], { encoding: 'utf8' }), /^isa_scan: probe\.bin: /m],
      [runSync(python, [isa, join(dir, 'junk.node')], { encoding: 'utf8' }), /^isa_scan: [^\n]*junk\.node/m],
      [runSync(python, [isa, join(dir, 'gone.node')], { encoding: 'utf8' }), /^isa_scan: missing gone\.node$/m],
    ];
    for (const [r, said] of runs) {
      const all = r.stdout + r.stderr;
      assert.equal(all.includes(dir), false, all);
      assert.equal(all.includes(work), false, all);
      assert.match(all, said);
    }
    assert.notEqual(runs[1][0].status, 0);
    assert.notEqual(runs[2][0].status, 0);
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});

const loggedOf = (text) => {
  const m = text.match(/^logged\(\) \{\n[\s\S]*?\n\}$/m);
  return m ? m[0] : null;
};

test('the build scripts print no folder of the builder: make prints none it enters, and make, cmake and cargo write to a log', () => {
  const bodies = [];
  for (const build of ['build_linux.sh', 'build_windows.sh', 'build_macos.sh']) {
    const text = readFileSync(join(pack, build), 'utf8');
    const body = loggedOf(text);
    assert.ok(body, `${build}: logged()`);
    bodies.push(body);
    let makes = 0;
    let cargos = 0;
    text.split('\n').forEach((line, i) => {
      if (/^\s*#/.test(line)) return;
      const at = `${build}:${i + 1}: ${line}`;
      if (/(^|[\s$(;&|])make\s/.test(line)) {
        makes++;
        assert.match(line, /^logged [a-z0-9-]+ make --no-print-directory -C /, at);
      }
      if (/\bcargo (build|rustc|clean|run|install|fetch)\b/.test(line)) {
        cargos++;
        assert.match(line, /^logged [a-z0-9-]+ cargo /, at);
      }
    });
    assert.ok(makes >= 1, `${build}: make lines`);
    assert.ok(cargos >= 1, `${build}: cargo lines`);
    // The ISA scan and the step logs are given no folder to print.
    assert.ok(text.indexOf('logged() {') < text.search(/^logged [a-z]/m), `${build}: logged() is defined first`);
  }
  assert.equal(new Set(bodies).size, 1, 'the three builds log their steps alike');
  // The Windows build reads the HQC library's link line from its log, not from cargo's screen.
  const win = readFileSync(join(pack, 'build_windows.sh'), 'utf8');
  assert.doesNotMatch(win, /\$\(cargo /);
  assert.match(win, /^HQC_LIBS="\$\(sed -n 's\/\^note: native-static-libs: \/\/p' "\$\{WORK\}\/hqc-lib\.log" \| tail -n 1\)"$/m);
});

// (Round 9: a failed step's log is kept in the checkout's release-logs/<build>/, not in the
// pack folder; test_pack_round9.js holds the case that it never lands beside the packs.)
test('a logged step prints no path: a failed one stops the build and names its kept log by base name', { skip: process.platform === 'win32' }, () => {
  const work = scratch();
  try {
    const text = readFileSync(join(pack, 'build_linux.sh'), 'utf8');
    const setup = text.match(/^LOGS_SHOWN=[\s\S]*?^logged\(\) \{\n[\s\S]*?\n\}$/m);
    assert.ok(setup);
    const root = join(work, 'checkout');
    const out = join(root, 'release-out');
    const wk = join(out, '.linux-build.X');
    mkdirSync(wk, { recursive: true });
    const run = (cmd) => runSync('bash', ['-c', `set -euo pipefail\nROOT="$1"\nOUT="$2"\nWORK="$3"\n${setup[0]}\n${cmd}\necho after`, 'x', root, out, wk], { encoding: 'utf8' });
    // A step that passes: its output, which names a folder, is in the work folder only.
    mkdirSync(join(root, 'release-logs', 'linux'), { recursive: true });
    writeFileSync(join(root, 'release-logs', 'linux', 'verifier.log'), 'an old log\n');
    const ok = run(`logged verifier sh -c 'echo "Compiling x v0.1.0 ($PWD/crate)"'`);
    assert.equal(ok.status, 0, ok.stdout + ok.stderr);
    assert.equal((ok.stdout + ok.stderr).includes(work), false, ok.stdout + ok.stderr);
    assert.match(ok.stdout, /^building verifier$/m);
    assert.match(ok.stdout, /^after$/m);
    assert.match(readFileSync(join(wk, 'verifier.log'), 'utf8'), /Compiling x/);
    assert.equal(existsSync(join(root, 'release-logs', 'linux', 'verifier.log')), false, 'an old log of the build goes');
    // A step that fails: the build stops, its log is kept in the checkout, named by base name.
    const bad = run(`logged native-modules sh -c 'echo "make: Entering directory $PWD"; echo "gcc -I${work}/x" >&2; exit 3'`);
    assert.notEqual(bad.status, 0);
    const all = bad.stdout + bad.stderr;
    assert.equal(all.includes(work), false, all);
    assert.doesNotMatch(all, /Entering directory|^after$/m);
    assert.match(bad.stderr, /^native-modules failed: its output is in release-logs\/linux\/native-modules\.log in the checkout$/m);
    const kept = readFileSync(join(root, 'release-logs', 'linux', 'native-modules.log'), 'utf8');
    assert.match(kept, /Entering directory/);
    assert.match(kept, /gcc -I/);
    assert.equal(existsSync(join(out, '.build-logs')), false, 'no log in the pack folder');
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});

test('a home or box path in a member name is refused, and the line about it names no such path', () => {
  const work = scratch();
  try {
    const deny = join(work, 'deny.txt');
    writeFileSync(deny, 'zzz\n');
    const env = { PATH: process.env.PATH, SHEAR_PACK_DENY: deny };
    const scan = (files) => {
      const dir = mkdtempSync(join(work, 's-'));
      for (const [rel, body] of Object.entries(files)) {
        mkdirSync(dirname(join(dir, rel)), { recursive: true });
        writeFileSync(join(dir, rel), body);
      }
      return runSync(python, [join(pack, 'pack_check.py'), 'scan', dir], { encoding: 'utf8', env });
    };
    const cases = [
      // One name with backslashes, as a cross tool can write a Windows path as a file name.
      ['a Windows home path as one name', { [`C:\\${USERS}\\someone\\note.txt`]: 'host 203.0.113.7\n' }, /a Windows home path in its name/],
      ['a Windows home path in forward slashes', { [`pool/C:/${USERS}/someone/n.txt`]: 'x\n' }, /a Windows home path in its name/],
      ['a home folder', { [`pool/${HOMES}/someone/n.txt`]: 'x\n' }, /a home path in its name/],
      ['a macOS home folder', { [`x/${USERS}/someone/n.txt`]: 'x\n' }, /a home path in its name/],
      ['a box folder', { 'x/root/someone/n.txt': 'x\n' }, /a box path in its name/],
    ];
    for (const [name, files, kind] of cases) {
      if (process.platform === 'win32' && /[\\:]/.test(Object.keys(files)[0])) continue;
      const r = scan(files);
      assert.equal(r.status, 1, `${name}: ${r.stdout}${r.stderr}`);
      assert.match(r.stdout, kind, name);
      assert.doesNotMatch(r.stdout + r.stderr, /someone/, name);
      assert.match(r.stdout, /a file whose path holds a home or box path/, name);
    }
    // The same in a pack the release check takes apart.
    if (process.platform !== 'win32') {
      const top = join(work, 'p', 'shear-pool-1.0.0-darwin-arm64');
      mkdirSync(top, { recursive: true });
      writeFileSync(join(top, `C:\\${USERS}\\someone\\note.txt`), 'host 203.0.113.7\n');
      const tar = join(work, 'p.tar.gz');
      assert.equal(runSync('tar', ['-czf', tar, '-C', join(work, 'p'), 'shear-pool-1.0.0-darwin-arm64']).status, 0);
      const r = runSync(python, [join(pack, 'pack_check.py'), 'check', tar, '--work', join(work, 'w'), '--require-deny'], { encoding: 'utf8', env });
      assert.equal(r.status, 1, r.stdout + r.stderr);
      assert.match(r.stdout, /a Windows home path in its name/);
      assert.doesNotMatch(r.stdout + r.stderr, /someone/);
    }
    // A pack's own folders pass.
    assert.equal(scan({ 'pool/src/a.js': 'x\n', 'runtime/PIN': 'v1\n', 'crypto/native/qr/hqc/x.txt': 'x\n' }).status, 0);
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});

test('README.txt names hibernation beside the paging file: it writes the pool\'s memory to disk', () => {
  const txt = readFileSync(join(pack, 'README.txt'), 'utf8').replace(/\s+/g, ' ');
  assert.match(txt, /hibernation must be off on the pool's machine/i);
  assert.match(txt, /hiberfil\.sys/);
  // On Linux a hibernation image is written to swap, which MemorySwapMax=0 does not stop.
  assert.match(txt, /MemorySwapMax=0 does not keep the pool out of it/);
  assert.ok(txt.indexOf('hiberfil.sys') > txt.indexOf('pagefile.sys'), 'beside the paging file');
});

// Round 10 (CA P3-5): README.txt gave verify_dir_refused one cause, a folder anyone else can
// open, so an owner whose SHEAR_VERIFY_DIR is a link to a private folder could not tell why the
// pool stopped. The pool refuses it for every case below (shear_boot.js verifyFolder, ownFolder
// and openVerifier; crypto/qr/binius.js setup).
test('README.txt gives verify_dir_refused every cause the pool refuses it for', () => {
  const txt = readFileSync(join(pack, 'README.txt'), 'utf8');
  const at = txt.indexOf('  verify_dir_refused ');
  assert.ok(at > 0, 'the word is in the list');
  const end = txt.indexOf('\n\n', at);
  const entry = txt.slice(at, end).replace(/\s+/g, ' ');
  assert.match(entry, /a verifier work folder that anyone else can open or that is not the owner's/);
  assert.match(entry, /that is not a folder/);
  assert.match(entry, /that is named through a link/);
  assert.match(entry, /or a chain or supply place in it that is a file, a link, another user's or open to anyone else/);
  // And the code refuses them so: a link at the name, and a chain or supply place that is no
  // folder of the owner's alone.
  const boot = readFileSync(join(repo, 'pool/src/shear_boot.js'), 'utf8');
  assert.match(boot, /if \(link\) refuseFolder\(\);/);
  assert.match(boot, /st === null \|\| !st\.isDirectory\(\) \|\|/);
  assert.match(boot, /ownFolder\(join\(workDir, 'chain'\)\)/);
  assert.match(boot, /ownFolder\(join\(base, 'supply'\)\)/);
});

// cmd.exe does not read a batch file with LF line ends reliably, and the repository stores
// pool/pack/example.bat with LF. The Windows pack's zip is written with CRLF in every batch file,
// the example as well as the launcher.
test('the Windows pack carries every batch file with CRLF line ends, example.bat too', { skip: !python }, () => {
  const work = mkdtempSync(join(tmpdir(), 'pool-pack-bat-'));
  try {
    const stage = join(work, 'shear-pool-1.0.0-win-x64');
    mkdirSync(join(stage, 'runtime'), { recursive: true });
    writeFileSync(join(stage, 'package.json'), '{"name":"shear-pool","version":"1.0.0"}\n');
    writeFileSync(join(stage, 'runtime/PIN'), 'node 1\n');
    writeFileSync(join(stage, 'shear-pool.cmd'), readFileSync(join(pack, 'shear-pool.cmd')));
    writeFileSync(join(stage, 'example.bat'), readFileSync(join(pack, 'example.bat')));
    writeFileSync(join(stage, 'LICENSE'), 'MIT\n');
    const r = runSync(python, [join(pack, 'finish_pack.py'), 'windows', stage, join(work, 'out')], { encoding: 'utf8', env: { ...process.env, SOURCE_DATE_EPOCH: '1700000000' } });
    assert.equal(r.status, 0, r.stderr);
    const read = runSync(python, ['-c', `import sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
for n in sorted(z.namelist()):
    d = z.read(n)
    print(n.split('/', 1)[1], d.count(b'\\r\\n'), d.count(b'\\n'))
`, join(work, 'out', 'shear-pool-1.0.0-win-x64.zip')], { encoding: 'utf8' });
    assert.equal(read.status, 0, read.stderr);
    const ends = Object.fromEntries(read.stdout.trim().split('\n').map((l) => { const [n, cr, lf] = l.split(' '); return [n, [Number(cr), Number(lf)]]; }));
    for (const name of ['example.bat', 'shear-pool.cmd', 'runtime/PIN']) {
      assert.ok(ends[name][1] > 0, name);
      assert.equal(ends[name][0], ends[name][1], `${name}: every line ends with CRLF`);
    }
    assert.equal(ends.LICENSE[0], 0, 'a text file that is no batch file is left as it is');
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});
