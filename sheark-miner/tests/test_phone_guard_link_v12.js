import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const repo = path.resolve(here, '..', '..');

const skipDir = new Set(['.git', 'node_modules', 'build', '.phone-guard-out', 'target']);

function walk(dir, acc) {
  let names;
  try {
    names = fs.readdirSync(dir);
  } catch {
    return;
  }
  for (const name of names) {
    if (skipDir.has(name)) continue;
    const full = path.join(dir, name);
    let st;
    try {
      st = fs.statSync(full);
    } catch {
      continue;
    }
    if (st.isDirectory()) walk(full, acc);
    else if (/\.(js|c|cc|mjs|sh|py|yml|yaml|mk)$/.test(name) || /^Makefile/.test(name)) acc.push(full);
  }
}

function stripComments(text) {
  return text
    .replace(/\/\*[\s\S]*?\*\//g, '')
    .replace(/(^|[^:\\])\/\/.*$/gm, '$1');
}

function stripCalls(text, name) {
  let out = '';
  let i = 0;
  while (i < text.length) {
    const at = text.indexOf(name, i);
    if (at < 0) {
      out += text.slice(i);
      break;
    }
    let j = at + name.length;
    while (j < text.length && /\s/.test(text[j])) j += 1;
    if (text[j] !== '(') {
      out += text.slice(i, at + name.length);
      i = at + name.length;
      continue;
    }
    let depth = 0;
    let k = j;
    for (; k < text.length; k += 1) {
      if (text[k] === '(') depth += 1;
      else if (text[k] === ')') {
        depth -= 1;
        if (depth === 0) {
          k += 1;
          break;
        }
      }
    }
    out += text.slice(i, at);
    i = k;
  }
  return out;
}

function relPosix(file) {
  return path.relative(repo, file).split(path.sep).join('/');
}

const minerBase = 'sheark_' + 'miner.c';
const guardBase = 'phone_' + 'guard.c';

function hasCompiler(text) {
  return /\bgcc\b/.test(text)
    || /\bg\+\+/.test(text)
    || /\bclang\b/.test(text)
    || /\bcc\b/.test(text)
    || text.includes('process.env.CC')
    || /\$\{CC\}/.test(text)
    || /\$\(CC\)/.test(text)
    || /\$CC(?![A-Za-z0-9_])/.test(text);
}

// Backslash continuations are one compile line. A yaml run block is one
// script, so a compiler and a source on different rows of that block still
// count. wallet/native/build-shear-v3.sh is the continuation shape.
function logicalLines(file, body) {
  const raw = body.split('\n');
  const joined = [];
  let buf = '';
  let cont = false;
  for (const line of raw) {
    buf = cont ? buf + line : line;
    if (/\\$/.test(buf)) {
      buf = buf.replace(/\\$/, '');
      cont = true;
    } else {
      joined.push(buf);
      buf = '';
      cont = false;
    }
  }
  if (buf.length) joined.push(buf);
  if (!/\.ya?ml$/.test(file)) return joined;
  const out = [];
  for (let i = 0; i < joined.length; i += 1) {
    const header = joined[i].match(/^(\s*)(?:-\s*)?run:\s*\|[+-]?\s*$/);
    if (!header) {
      out.push(joined[i]);
      continue;
    }
    const base = header[1].length;
    const parts = [];
    let j = i + 1;
    for (; j < joined.length; j += 1) {
      const line = joined[j];
      if (line.trim() === '') {
        parts.push('');
        continue;
      }
      const indent = line.match(/^\s*/)[0].length;
      if (indent <= base) break;
      parts.push(line.trim());
    }
    out.push(parts.join(' '));
    i = j - 1;
  }
  return out;
}

function regions(text) {
  const out = [];
  const stack = [];
  let quote = null;
  for (let i = 0; i < text.length; i += 1) {
    const c = text[i];
    if (quote) {
      if (c === '\\') { i += 1; continue; }
      if (c === quote) quote = null;
      continue;
    }
    if (c === "'" || c === '"' || c === '`') { quote = c; continue; }
    if (c === '[' || c === '(') stack.push({ ch: c, at: i });
    else if ((c === ']' || c === ')') && stack.length) {
      const top = stack.pop();
      const open = c === ']' ? '[' : '(';
      if (top.ch === open) out.push({ kind: top.ch, frag: text.slice(top.at, i + 1) });
    }
  }
  return out;
}

function endsAs(body, base) {
  return body === base || body.endsWith(`/${base}`);
}

function namesMiner(fragment, drivers) {
  const quoted = /['"`]([^'"`\n]*)['"`]/g;
  let m;
  while ((m = quoted.exec(fragment))) {
    const body = m[1];
    if (endsAs(body, minerBase)) return true;
    const base = body.split('/').pop();
    if (drivers.has(base) && endsAs(body, base)) return true;
  }
  const bareMiner = new RegExp(`(?:^|[\\s=])(?:[\\w.+-]+/)*${minerBase.replace('.', '\\.')}\\b`);
  if (bareMiner.test(fragment)) return true;
  for (const d of drivers) {
    const bare = new RegExp(`(?:^|[\\s=])(?:[\\w.+-]+/)*${d.replace('.', '\\.')}\\b`);
    if (bare.test(fragment)) return true;
  }
  return false;
}

// One array or one compiler call at a time. phone_guard.c elsewhere in the
// file does not cover a list that omits it. A path that ends in the miner
// name counts, including a src/ prefix.
function linkMisses(root) {
  const files = [];
  walk(root, files);
  const drivers = new Set();
  const stripped = new Map();
  const incRe = new RegExp(`#include\\s+"[^"]*${minerBase.replace('.', '\\.')}"`);
  for (const file of files) {
    const body = stripCalls(stripComments(fs.readFileSync(file, 'utf8')), 'readFileSync');
    stripped.set(file, body);
    if (incRe.test(body)) drivers.add(path.basename(file));
  }
  const misses = [];
  for (const [file, body] of stripped) {
    if (!hasCompiler(body)) continue;
    let bad = false;
    for (const { kind, frag } of regions(body)) {
      if (kind === '(' && !hasCompiler(frag)) continue;
      if (!namesMiner(frag, drivers)) continue;
      if (!frag.includes(guardBase)) { bad = true; break; }
    }
    if (!bad) {
      for (const line of logicalLines(file, body)) {
        if (!hasCompiler(line)) continue;
        if (namesMiner(line, drivers) && !line.includes(guardBase)) { bad = true; break; }
      }
    }
    if (bad) misses.push(relPosix(file));
  }
  misses.sort();
  return misses;
}

function posixPath(p) {
  return path.resolve(p).split(path.sep).join('/');
}

function isTmpPath(posix) {
  return posix === '/tmp' || posix.startsWith('/tmp/');
}

function isInsideRepo(posix, repoPosix) {
  return posix === repoPosix || posix.startsWith(repoPosix + '/');
}

// TMPDIR wins. A blank TMPDIR is unset, and then RUNNER_TEMP is the only
// other allowed directory. Refuse /tmp and the checkout before realpath so a
// missing path still refuses, and refuse again after realpath so a symlink
// into the checkout still refuses. Never use the system temp directory.
const scratchFix = 'set TMPDIR or RUNNER_TEMP to an existing scratch directory outside /tmp and outside the checkout';

function rejectScratch(why) {
  throw new Error(`${why} ${scratchFix}`);
}

function resolveScratch(env, repoRoot) {
  const rawTmp = env.TMPDIR;
  const tmp = rawTmp == null ? '' : String(rawTmp).trim();
  const rawRunner = env.RUNNER_TEMP;
  const runner = rawRunner == null ? '' : String(rawRunner).trim();
  const chosen = tmp || runner;
  if (!chosen) throw new Error(scratchFix);
  const posix = posixPath(chosen);
  const repoResolved = posixPath(repoRoot);
  const repoReal = posixPath(fs.realpathSync(repoRoot));
  if (isTmpPath(posix)) rejectScratch('scratch directory must not be /tmp.');
  if (isInsideRepo(posix, repoResolved) || isInsideRepo(posix, repoReal)) {
    rejectScratch('scratch directory must be outside the checkout.');
  }
  const scratch = fs.realpathSync(path.resolve(chosen));
  const scratchPosix = scratch.split(path.sep).join('/');
  if (isTmpPath(scratchPosix)) rejectScratch('scratch directory must not be /tmp.');
  if (isInsideRepo(scratchPosix, repoResolved) || isInsideRepo(scratchPosix, repoReal)) {
    rejectScratch('scratch directory must be outside the checkout.');
  }
  return scratch;
}

// The two scratch tests are also run alone in a child of this file (below).
function scratchTests() {
  it('prefers TMPDIR over RUNNER_TEMP', () => {
    const base = resolveScratch(process.env, repo);
    const got = resolveScratch({ TMPDIR: base, RUNNER_TEMP: '/tmp' }, repo);
    assert.equal(got, base);
  });

  it('uses RUNNER_TEMP when TMPDIR is unset or blank', () => {
    const base = resolveScratch(process.env, repo);
    assert.equal(resolveScratch({ RUNNER_TEMP: base }, repo), base);
    assert.equal(resolveScratch({ TMPDIR: '   ', RUNNER_TEMP: base }, repo), base);
  });
}

// The child registers only those two tests; it never spawns this file again.
const IS_CHILD = process.env.SHEAR_PHONE_GUARD_CHILD === '1';
if (IS_CHILD) describe('ShearK phone guard link', () => { scratchTests(); });

if (!IS_CHILD) describe('ShearK phone guard link', () => {
  it('the miner Makefile builds phone_guard.c', () => {
    const text = fs.readFileSync(path.join(repo, 'sheark-miner', 'Makefile'), 'utf8');
    assert.match(text, /^OBJS := .*\bsrc\/phone_guard\.o\b/m);
  });

  it('every harness that compiles or includes sheark_miner.c also builds phone_guard.c', () => {
    for (const rel of [
      'crypto/shear_hash_failure.test.js',
    ]) {
      assert.ok(fs.existsSync(path.join(repo, rel)), `missing ${rel}`);
    }
    assert.deepEqual(linkMisses(repo), []);
  });

  scratchTests();

  it('refuses when TMPDIR and RUNNER_TEMP are both missing', () => {
    const src = fs.readFileSync(fileURLToPath(import.meta.url), 'utf8');
    assert.equal(src.includes('os' + '.tmpdir'), false);
    assert.equal(src.includes('node:' + 'os'), false);
    const hint = /set TMPDIR or RUNNER_TEMP to an existing scratch directory outside \/tmp and outside the checkout/;
    assert.throws(() => resolveScratch({}, repo), hint);
    assert.throws(
      () => resolveScratch({ TMPDIR: '  ', RUNNER_TEMP: '' }, repo),
      hint,
    );
  });

  it('refuses /tmp', () => {
    assert.throws(() => resolveScratch({ TMPDIR: '/tmp' }, repo), /scratch directory must not be \/tmp/);
    assert.throws(() => resolveScratch({ TMPDIR: '/tmp/' }, repo), /scratch directory must not be \/tmp/);
  });

  it('refuses a /tmp child that does not exist', () => {
    const absent = '/tmp/phone-guard-absent';
    assert.equal(fs.existsSync(absent), false);
    assert.throws(() => resolveScratch({ TMPDIR: absent }, repo), /scratch directory must not be \/tmp/);
    assert.throws(
      () => resolveScratch({ RUNNER_TEMP: absent }, repo),
      /scratch directory must not be \/tmp/,
    );
  });

  it('refuses the repo as scratch', () => {
    assert.throws(() => resolveScratch({ TMPDIR: repo }, repo), /scratch directory must be outside the checkout/);
  });

  it('refuses a missing path inside the repo', () => {
    const missing = path.join(repo, 'phone-guard-absent-scratch');
    assert.equal(fs.existsSync(missing), false);
    assert.throws(
      () => resolveScratch({ TMPDIR: missing }, repo),
      /scratch directory must be outside the checkout/,
    );
    assert.throws(
      () => resolveScratch({ RUNNER_TEMP: missing }, repo),
      /scratch directory must be outside the checkout/,
    );
  });

  it('accepts a valid RUNNER_TEMP when TMPDIR is unset', () => {
    const base = resolveScratch(process.env, repo);
    assert.equal(resolveScratch({ RUNNER_TEMP: base }, repo), base);
  });

  it('the two scratch tests pass when only RUNNER_TEMP is set', () => {
    const base = resolveScratch(process.env, repo);
    const env = { ...process.env, RUNNER_TEMP: base, SHEAR_PHONE_GUARD_CHILD: '1' };
    delete env.TMPDIR;
    delete env.NODE_TEST_CONTEXT;
    const child = spawnSync(process.execPath, [
      '--test',
      '--test-concurrency=1',
      '--test-reporter=tap',
      '--test-name-pattern',
      'prefers TMPDIR over RUNNER_TEMP|uses RUNNER_TEMP when TMPDIR is unset or blank',
      fileURLToPath(import.meta.url),
    ], { env, encoding: 'utf8', timeout: 300000 });
    assert.equal(child.status, 0);
    assert.match(child.stdout, /# pass 2/);
    assert.match(child.stdout, /# fail 0/);
  });

  it('refuses a symlink into the repo after realpath', () => {
    const scratch = resolveScratch(process.env, repo);
    const link = path.join(scratch, 'phone-guard-repo-link');
    fs.rmSync(link, { force: true });
    fs.symlinkSync(repo, link);
    try {
      assert.throws(
        () => resolveScratch({ TMPDIR: link }, repo),
        /scratch directory must be outside the checkout/,
      );
    } finally {
      fs.rmSync(link, { force: true });
    }
  });

  it('the full-suite shard step sets TMPDIR from runner.temp', () => {
    const yml = fs.readFileSync(path.join(repo, '.github', 'workflows', 'full-suite.yml'), 'utf8');
    const lines = yml.split('\n');
    const start = lines.findIndex((line) => line === '      - name: Shard ${{ matrix.shard }} of 16');
    assert.ok(start >= 0, 'shard step missing');
    assert.equal(lines.slice(start, start + 4).join('\n'), [
      '      - name: Shard ${{ matrix.shard }} of 16',
      '        env:',
      '          TMPDIR: ${{ runner.temp }}',
      '        run: |',
    ].join('\n'));
  });

  // The guard string elsewhere in the file must not cover a compile list that
  // omits it, and a src/ path must count. cc, clang, process.env.CC, $CC,
  // ${CC}, $(CC), and shell, python, and yaml compiles count the same way.
  // Fixtures live under TMPDIR so a killed run cannot dirty the worktree.
  it('a compile list that names the miner without the guard is a miss', () => {
    const scratch = resolveScratch(process.env, repo);
    const dir = path.join(scratch, 'phone-guard-link-fixtures');
    const stale = path.join(repo, 'sheark-miner', 'tests', 'phone-guard-link-fixtures');
    const write = (name, text) => fs.writeFileSync(path.join(dir, name), text);
    fs.rmSync(dir, { recursive: true, force: true });
    fs.rmSync(stale, { recursive: true, force: true });
    fs.mkdirSync(dir);
    try {
      write('aside.js', [
        `const aside = '${guardBase}';`,
        `const srcs = ['${minerBase}', 'other.c'];`,
        "spawnSync('gcc', ['-c', srcs[0]], { timeout: 60000 });",
        '',
      ].join('\n'));
      write('srcform.js', `spawnSync('gcc', ['-c', 'src/${minerBase}', '-o', 'a.o'], { timeout: 60000 });\n`);
      write('ccform.js', `spawnSync('cc', ['-c', '${minerBase}'], { timeout: 60000 });\n`);
      write('clangform.js', `spawnSync('clang', ['-c', '${minerBase}'], { timeout: 60000 });\n`);
      write('envcc.js', `spawnSync(process.env.CC, ['-c', '${minerBase}'], { timeout: 60000 });\n`);
      write('cmd.sh', `gcc -c src/${minerBase} -o a.o\n`);
      write('cmd.py', `subprocess.check_call(["gcc", "-c", "src/${minerBase}"])\n`);
      write('cmd.yml', `script:\n  - gcc -c ${minerBase} -o a.o\n`);
      write('fake_driver.c', `#include "../src/${minerBase}"\n`);
      write('driver.js', [
        `const aside = '${guardBase}';`,
        "const srcs = ['fake_driver.c'];",
        "spawnSync('gcc', ['-c', srcs[0]], { timeout: 60000 });",
        '',
      ].join('\n'));
      write('good.js', [
        `const srcs = ['src/${minerBase}', 'src/${guardBase}'];`,
        "spawnSync('gcc', ['-c', srcs[0]], { timeout: 60000 });",
        '',
      ].join('\n'));
      write('twocalls.js', [
        `const srcs = ['${minerBase}', '${guardBase}'];`,
        "spawnSync('gcc', ['-c', srcs[0]], { timeout: 60000 });",
        "spawnSync('gcc', ['-c', 'other.c'], { timeout: 60000 });",
        '',
      ].join('\n'));
      write('mention.js', [
        `const entry = path.join(root, '${minerBase}');`,
        "spawnSync('gcc', ['-c', 'other.c', '-o', 'a.o'], { timeout: 60000 });",
        '',
      ].join('\n'));
      write('read.js', [
        `const text = readFileSync('${minerBase}', 'utf8');`,
        "spawnSync('gcc', ['-c', 'other.c'], { timeout: 60000 });",
        '',
      ].join('\n'));
      write('dollar.sh', `$CC -c \\\n  src/${minerBase}\n`);
      write('brace.sh', `\${CC} -c \\\n  src/${minerBase}\n`);
      write('paren.mk', `$(CC) -c src/${minerBase}\n`);
      write('cont.sh', `gcc -c \\\n  src/${minerBase}\n`);
      write('block.yml', `run: |\n  gcc -c\n  ${minerBase}\n`);
      write('block.yaml', `run: |\n  gcc -c\n  src/${minerBase}\n`);
      write('Makefile', `gcc -c ${minerBase}\n`);
      write('goodcont.sh', `gcc -c \\\n  src/${minerBase} src/${guardBase}\n`);
      write('Makefile.good', `$(CC) -c src/${minerBase} src/${guardBase}\n`);
      const misses = linkMisses(dir).map((rel) => rel.split('/').pop());
      for (const name of [
        'aside.js', 'srcform.js', 'ccform.js', 'clangform.js', 'envcc.js',
        'cmd.sh', 'cmd.py', 'cmd.yml', 'driver.js',
        'dollar.sh', 'brace.sh', 'paren.mk', 'cont.sh', 'block.yml', 'block.yaml', 'Makefile',
      ]) {
        assert.ok(misses.includes(name), `missing ${name}`);
      }
      for (const name of ['good.js', 'twocalls.js', 'mention.js', 'read.js', 'fake_driver.c', 'goodcont.sh', 'Makefile.good']) {
        assert.equal(misses.includes(name), false, `flagged ${name}`);
      }
      assert.equal(fs.existsSync(stale), false);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });
});
