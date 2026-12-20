// Shear Sentinel pack: the parts that need no build. What is proved: collect.mjs walks the
// program from its entry, names the two native modules, the files read beside the program and
// the verifier, and refuses a walk that reaches the developer kit or an npm module; the
// launchers use only the bundled runtime and set nothing; the one unit is the hardened one;
// the pack's docs name no host and no old network; and pack_check.py --contents-only passes a
// pack of the right layout (Linux and Windows) and refuses one holding tip.json, node_modules,
// the developer kit, or a file outside the allowed set.
//
// Needs a work folder (never a system temp folder), and python3 for pack_check.py:
//   QUILL_WORK_DIR=<folder> node --test test_sentinel_pack.js
// A run without QUILL_WORK_DIR fails, it does not skip.
import test, { after } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { dirname, join, relative, sep } from 'node:path';
import { fileURLToPath } from 'node:url';
import { gzipSync } from 'node:zlib';

import { collect, CollectRefused, ENTRY, MINER_ENTRY } from '../pack/collect.mjs';
import { verifierPlaces, seedFilePlaces } from '../src/sentinel.js';
import { TESTNET_LABEL, USAGE, NETWORKS } from '../src/config.js';
import { USAGE as MINER_USAGE } from '../../sheark-miner/quill/config.js';

const HERE = dirname(fileURLToPath(import.meta.url));
const ROOT = join(HERE, '..', '..');
const PACK = join(ROOT, 'sentinel', 'pack');
const PY = process.env.PYTHON ?? (process.platform === 'win32' ? 'python' : 'python3');
const WORK_ROOT = process.env.QUILL_WORK_DIR;
const posix = (p) => p.split(sep).join('/');
const text = (rel) => readFileSync(join(ROOT, rel), 'utf8');
const codeLines = (body, comment) => body.split(/\r?\n/).filter((l) => l.trim() !== '' && !comment.test(l));

let work = null;
function workDir() {
  assert.ok(WORK_ROOT, 'QUILL_WORK_DIR must be set');
  if (work === null) {
    mkdirSync(WORK_ROOT, { recursive: true });
    work = mkdtempSync(join(WORK_ROOT, 'sentinel-pack-'));
  }
  return work;
}
after(() => {
  if (work !== null) rmSync(work, { recursive: true, force: true });
});

function tree(name, files) {
  const root = join(workDir(), name);
  for (const [rel, body] of Object.entries(files)) {
    mkdirSync(dirname(join(root, rel)), { recursive: true });
    writeFileSync(join(root, rel), body);
  }
  return root;
}

test('collect walks the program from its entry and names its modules, files and verifier', () => {
  const found = collect(ROOT);
  for (const want of [
    ENTRY, 'sentinel/src/config.js', 'sentinel/src/seeds.js', 'sentinel/src/sentinel.js', 'sentinel/src/solo.js',
    'crypto/shear_hash.js', 'crypto/qr/node.js', 'crypto/qr/peer.js', 'crypto/qr/store.js', 'crypto/qr/binius.js',
    'crypto/qr/pow.js', 'crypto/qr/params.js', 'crypto/qr/block.js', 'crypto/qr/dins.js', 'crypto/qr/reserve.js',
    'crypto/qr/share_dag.js', 'crypto/qr/link.js', 'crypto/qr/suite.js', 'crypto/qr/hqc.js',
    MINER_ENTRY, 'sheark-miner/quill/miner.js', 'sheark-miner/quill/link.js', 'sheark-miner/quill/config.js',
    'sentinel/src/miner_service.js', 'crypto/qr/miner_login.js',
  ]) assert.ok(found.js.includes(want), `${want} is in the walk`);
  for (const p of found.js) {
    assert.match(p, /^(?:sentinel\/(?:bin|src)|sheark-miner\/quill|crypto(?:\/qr)?)\/[^/]+\.js$/, `${p} is a program file`);
    assert.doesNotMatch(p, /dev_kit|qr_dev|\/tests?\/|\.test\./, `${p} is not a developer or test file`);
  }
  assert.deepEqual(found.addons, ['crypto/native/qr/hqc/shearhqc.node', 'crypto/native/shearhash.node']);
  assert.deepEqual(found.data, ['config/public_hosts.json', 'sentinel/package.json', 'sheark-miner/quill/package.json']);
  assert.deepEqual(found.bin, ['sentinel/bin/shear-qr-binius-spend']);
  assert.deepEqual(collect(ROOT, { exe: true }).bin, ['sentinel/bin/shear-qr-binius-spend.exe']);
  // The pack puts them where the program looks first.
  const src = join(ROOT, 'sentinel', 'src');
  assert.equal(posix(relative(ROOT, verifierPlaces(src, '')[0])), found.bin[0]);
  assert.equal(posix(relative(ROOT, seedFilePlaces(src)[1])), 'config/public_hosts.json');
});

test('collect refuses a walk that reaches the developer kit or an npm module, and says which', () => {
  const good = tree('good', {
    [ENTRY]: "import { a } from '../src/a.js';\nimport {\n  b,\n} from '../src/b.js';\n",
    [MINER_ENTRY]: "import { a } from '../../sentinel/src/a.js';\n",
    'sentinel/src/a.js': "import { createRequire } from 'node:module';\nexport const a = createRequire(import.meta.url)('../../crypto/native/x.node');\n",
    'sentinel/src/b.js': "export { b } from './c.js';\n",
    'sentinel/src/c.js': 'export const b = 2;\n',
  });
  const found = collect(good);
  assert.deepEqual(found.js, [ENTRY, 'sentinel/src/a.js', 'sentinel/src/b.js', 'sentinel/src/c.js', MINER_ENTRY]);
  assert.deepEqual(found.addons, ['crypto/native/x.node']);

  const cases = [
    ['kit', { [ENTRY]: "import { a } from '../src/a.js';\n", 'sentinel/src/a.js': "import { kit } from '../../crypto/qr/dev_kit.js';\n", 'crypto/qr/dev_kit.js': '' }, /sentinel\/src\/a\.js: imports the developer kit/],
    ['qr-dev', { [ENTRY]: "import { p } from '../../crypto/qr_dev/peer_kit.js';\n", 'crypto/qr_dev/peer_kit.js': '' }, /developer kit \(crypto\/qr_dev\/peer_kit\.js\)/],
    ['npm', { [ENTRY]: "import pad from 'left-pad';\n" }, /imports "left-pad"/],
    ['bare-builtin', { [ENTRY]: "import fs from 'fs';\n" }, /imports "fs"/],
    ['computed', { [ENTRY]: 'const m = await import(name);\n' }, /computed name/],
    ['missing', { [ENTRY]: "import { a } from '../src/gone.js';\n" }, /sentinel\/src\/gone\.js: not found/],
  ];
  for (const [name, files, why] of cases) {
    const root = tree(name, files);
    assert.throws(() => collect(root), (e) => e instanceof CollectRefused && e.problems.some((p) => why.test(p)), name);
  }
  const cli = spawnSync(process.execPath, [join(PACK, 'collect.mjs'), join(workDir(), 'kit')], { encoding: 'utf8', timeout: 120_000 });
  assert.equal(cli.status, 1, cli.stderr);
  assert.match(cli.stderr, /dev_kit/);
});

test('the launchers start the bundled runtime after the PIN check, and set nothing', () => {
  const launchers = [
    ['shear-sentinel', 'sentinel/bin/shear-sentinel.js', 'sentinel\\bin\\shear-sentinel.js'],
    ['shear-k', 'sheark-miner/quill/main.js', 'sheark-miner\\quill\\main.js'],
  ];
  for (const [name, entry, winEntry] of launchers) {
    const sh = text(`sentinel/pack/${name}`);
    const shCode = codeLines(sh, /^\s*#/);
    for (const bad of [/\bexport\b/, /LD_LIBRARY_PATH/, /SHEAR_/, /v12/, /QUILL/, /--network|--peer|--no-seeds|--listen|--node|--claim-key/]) {
      assert.ok(!shCode.some((l) => bad.test(l)), `${name}: ${bad}`);
    }
    assert.ok(!/v12|QUILL/.test(sh));
    assert.match(sh, /runtime\/PIN/);
    assert.match(sh, /"\$NODE" -v/);
    assert.equal(shCode.at(-1), `exec "$NODE" "$ROOT/${entry}" "$@"`);
    for (const l of shCode.filter((x) => /\becho\b/.test(x))) assert.match(l, />&2$/, `prints only errors: ${l}`);

    const cmd = text(`sentinel/pack/${name}.cmd`);
    const cmdCode = codeLines(cmd, /^\s*(?:rem\b|::)/i);
    for (const bad of [/^\s*set\s/i, /SHEAR_/, /v12/, /QUILL/, /\bpause\b/i, /--network|--peer|--no-seeds|--listen|--node|--claim-key/]) {
      assert.ok(!cmdCode.some((l) => bad.test(l)), `${name}.cmd: ${bad}`);
    }
    assert.ok(!/v12|QUILL/.test(cmd));
    assert.match(cmd, /runtime\\PIN/);
    assert.match(cmd, /"%~dp0runtime\\node\.exe" -v/);
    assert.ok(cmdCode.includes(`"%~dp0runtime\\node.exe" "%~dp0${winEntry}" %*`));
    for (const l of cmdCode.filter((x) => /\becho\b/i.test(x) && !/^@echo off$/i.test(x))) assert.match(l, /1>&2$/, `prints only errors: ${l}`);
  }

  const syntax = [['sh', 'shear-sentinel'], ['sh', 'shear-k'], ['bash', 'build_linux.sh'], ['bash', 'build_windows.sh'], ['bash', 'runtime_pin.sh']];
  for (const [shell, file] of syntax) {
    const r = spawnSync(shell, ['-n', join(PACK, file)], { encoding: 'utf8', timeout: 30_000 });
    assert.equal(r.status, 0, `${shell} -n ${file}: ${r.stderr}`);
  }
});

test('one hardened unit: no environment, the state folder only, no restart', () => {
  const unit = text('sentinel/pack/shear-sentinel.service');
  assert.ok(!/v12|QUILL/.test(unit), 'names no old network and no project word');
  const lines = codeLines(unit, /^\s*#/);
  const has = (l) => assert.ok(lines.includes(l), `the unit has ${l}`);
  assert.ok(!lines.some((l) => /^Environment(File)?=/.test(l)), 'no Environment= lines');
  for (const l of [
    'Description=Shear Sentinel node', 'User=shear', 'Group=shear', 'StateDirectory=shear', 'StateDirectoryMode=0700',
    'ExecStart=/opt/shear-sentinel/shear-sentinel --datadir /var/lib/shear', 'Restart=no', 'NoNewPrivileges=yes',
    'ProtectSystem=strict', 'ReadWritePaths=/var/lib/shear', 'ProtectHome=yes', 'PrivateTmp=yes', 'PrivateDevices=yes',
    'CapabilityBoundingSet=',
  ]) has(l);
  const mdwe = lines.filter((l) => /^MemoryDenyWriteExecute=/.test(l));
  assert.ok(mdwe.every((l) => l === 'MemoryDenyWriteExecute=no'), 'MemoryDenyWriteExecute absent or no (RandomX JIT)');
  const families = lines.find((l) => l.startsWith('RestrictAddressFamilies='));
  for (const f of ['AF_INET', 'AF_INET6', 'AF_UNIX']) assert.ok(families.split(/[=\s]/).includes(f), f);
  assert.ok(!lines.some((l) => /^Restart(Sec|PreventExitStatus)?=(?!no$)/.test(l)), 'no restart setting');
  assert.ok(!existsSync(join(ROOT, 'scripts', 'packaging', 'systemd', 'shear-sentinel.service')), 'the second unit is gone');
  assert.equal(text('sentinel/pack/sysusers.d/shear-sentinel.conf').trim(), 'u shear - "Shear Sentinel node" /var/lib/shear');
});

test('the pack docs name the listeners, no host address, no v12 and no QUILL', () => {
  const deps = text('sentinel/pack/DEPENDENCIES.md');
  // Every listener of every network (src/config.js NETWORKS), and neither of the two ports the
  // hosts keep closed.
  for (const n of Object.values(NETWORKS)) for (const port of [n.port, n.walletPort, n.minerPort]) assert.match(deps, new RegExp(`\\| ${port} \\|`), String(port));
  for (const rel of ['sentinel/pack/DEPENDENCIES.md', 'sentinel/pack/README.txt']) assert.doesNotMatch(text(rel), /\b3050[34]\b|\b30404\b/, `${rel} names a port no network has`);
  for (const rel of ['sentinel/pack/DEPENDENCIES.md', 'sentinel/pack/README.txt']) {
    const body = text(rel);
    assert.ok(!/v12|QUILL|testnet-v|\b30403\b|\b18332\b/.test(body), `${rel} names no old network`);
    const hosts = (body.match(/\b\d{1,3}(?:\.\d{1,3}){3}\b/g) ?? []).filter((a) => a !== '0.0.0.0' && a !== '127.0.0.1');
    assert.deepEqual(hosts, [], `${rel} names no host address`);
    assert.ok(body.includes("Shear's Quantum-Immune Ledger Locks") || rel.endsWith('.md'), `${rel} says the name in full`);
  }
  assert.ok(JSON.parse(text('package.json')).scripts.test.includes('sentinel/tests/test_*.js'), 'npm test runs these tests');
});

// --- pack_check.py on fixture packs -------------------------------------------------------

function tarGz(entries) {
  const blocks = [];
  for (const { name, data, mode } of entries) {
    const body = Buffer.from(data);
    const h = Buffer.alloc(512);
    h.write(name, 0, 100, 'utf8');
    h.write(`${(mode ?? 0o644).toString(8).padStart(7, '0')}\0`, 100, 8, 'ascii');
    h.write('0000000\0', 108, 8, 'ascii');
    h.write('0000000\0', 116, 8, 'ascii');
    h.write(`${body.length.toString(8).padStart(11, '0')}\0`, 124, 12, 'ascii');
    h.write(`${(1700000000).toString(8).padStart(11, '0')}\0`, 136, 12, 'ascii');
    h.fill(0x20, 148, 156);
    h.write('0', 156, 1, 'ascii');
    h.write('ustar\0', 257, 6, 'ascii');
    h.write('00', 263, 2, 'ascii');
    let sum = 0;
    for (const b of h) sum += b;
    h.write(`${sum.toString(8).padStart(6, '0')}\0 `, 148, 8, 'ascii');
    blocks.push(h, body, Buffer.alloc((512 - (body.length % 512)) % 512));
  }
  blocks.push(Buffer.alloc(1024));
  return gzipSync(Buffer.concat(blocks));
}

function crc32(buf) {
  let crc = 0xffffffff;
  for (const b of buf) {
    let c = (crc ^ b) & 0xff;
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    crc = (crc >>> 8) ^ c;
  }
  return (crc ^ 0xffffffff) >>> 0;
}

// A stored (uncompressed) zip, every member a regular file.
function zip(entries) {
  const locals = [];
  const central = [];
  let offset = 0;
  for (const { name, data } of entries) {
    const body = Buffer.from(data);
    const n = Buffer.from(name);
    const crc = crc32(body);
    const lh = Buffer.alloc(30);
    lh.writeUInt32LE(0x04034b50, 0);
    lh.writeUInt16LE(20, 4);
    lh.writeUInt16LE(0x21, 12);
    lh.writeUInt32LE(crc, 14);
    lh.writeUInt32LE(body.length, 18);
    lh.writeUInt32LE(body.length, 22);
    lh.writeUInt16LE(n.length, 26);
    const ch = Buffer.alloc(46);
    ch.writeUInt32LE(0x02014b50, 0);
    ch.writeUInt16LE(0x031e, 4);
    ch.writeUInt16LE(20, 6);
    ch.writeUInt16LE(0x21, 14);
    ch.writeUInt32LE(crc, 16);
    ch.writeUInt32LE(body.length, 20);
    ch.writeUInt32LE(body.length, 24);
    ch.writeUInt16LE(n.length, 28);
    ch.writeUInt32LE((0o100644 * 0x10000) >>> 0, 38);
    ch.writeUInt32LE(offset, 42);
    locals.push(lh, n, body);
    central.push(ch, n);
    offset += 30 + n.length + body.length;
  }
  const cd = Buffer.concat(central);
  const end = Buffer.alloc(22);
  end.writeUInt32LE(0x06054b50, 0);
  end.writeUInt16LE(entries.length, 8);
  end.writeUInt16LE(entries.length, 10);
  end.writeUInt32LE(cd.length, 12);
  end.writeUInt32LE(offset, 16);
  return Buffer.concat([...locals, cd, end]);
}

const VERSION = '9.9.9';
function packFiles(platform) {
  const common = {
    'runtime/PIN': 'v24.22.2\n',
    'sentinel/package.json': JSON.stringify({ name: 'shear-sentinel', version: VERSION }),
    [ENTRY]: "import { a } from '../src/a.js';\nimport {\n  b,\n} from '../src/b.js';\n",
    [MINER_ENTRY]: "import { a } from '../../sentinel/src/a.js';\n",
    'sheark-miner/quill/package.json': JSON.stringify({ name: 'shear-k', version: VERSION }),
    'sentinel/src/a.js': 'export const a = 1;\n',
    'sentinel/src/b.js': "import { readFileSync } from 'node:fs';\nexport const b = readFileSync;\n",
    'crypto/native/shearhash.node': 'x',
    'crypto/native/qr/hqc/shearhqc.node': 'x',
    'config/public_hosts.json': '{"hosts":[]}',
    LICENSE: 'MIT', 'THIRD_PARTY_NOTICES.txt': 'notices', 'DEPENDENCIES.md': 'deps', 'README.txt': 'readme',
  };
  return platform === 'linux'
    ? { ...common, 'runtime/node': '#!/bin/sh\n', 'sentinel/bin/shear-qr-binius-spend': 'x', 'shear-sentinel': '#!/bin/sh\n', 'shear-k': '#!/bin/sh\n', 'shear-sentinel.service': '[Unit]\n', 'sysusers.d/shear-sentinel.conf': 'u shear\n', 'example.sh': '#!/bin/sh\n', 'example-miner.sh': '#!/bin/sh\n' }
    : { ...common, 'runtime/node.exe': 'MZ', 'sentinel/bin/shear-qr-binius-spend.exe': 'MZ', 'shear-sentinel.cmd': '@echo off\r\n', 'shear-k.cmd': '@echo off\r\n', 'example.bat': '@echo off\r\n', 'example-miner.bat': '@echo off\r\n' };
}

function writePack(name, platform, extra = {}) {
  const top = `shear-sentinel-${VERSION}-${platform === 'linux' ? 'linux' : 'win'}-x64`;
  const entries = Object.entries({ ...packFiles(platform), ...extra }).sort(([a], [b]) => (a < b ? -1 : 1))
    .map(([rel, data]) => ({ name: `${top}/${rel}`, data, mode: /^(runtime\/node|shear-sentinel|shear-k|sentinel\/bin\/shear-qr|example(-miner)?\.sh$)/.test(rel) ? 0o755 : 0o644 }));
  const file = join(workDir(), `${name}${platform === 'linux' ? '.tar.gz' : '.zip'}`);
  writeFileSync(file, platform === 'linux' ? tarGz(entries) : zip(entries));
  return file;
}

function packCheck(file, ...flags) {
  const r = spawnSync(PY, [join(PACK, 'pack_check.py'), file, '--work', join(workDir(), 'check'), ...flags], { encoding: 'utf8', timeout: 300_000 });
  assert.equal(r.error, undefined, `${PY} runs`);
  return r;
}

test('pack_check --contents-only passes a pack of the right layout, Linux and Windows', () => {
  for (const platform of ['linux', 'windows']) {
    const r = packCheck(writePack(`good-${platform}`, platform), '--contents-only');
    assert.equal(r.status, 0, `${platform}: ${r.stdout}${r.stderr}`);
    assert.doesNotMatch(r.stdout, /^FAIL/m);
    assert.match(r.stdout, /PASS imports: 4 \.js files/);
  }
  const r = packCheck(writePack('windows-run', 'windows'));
  assert.equal(r.status, 1, 'a Windows pack is not run here');
});

test('pack_check refuses tip.json, node_modules, the developer kit and a file outside the allowed set', () => {
  const cases = [
    ['tip', { 'tip.json': '{}' }, /FAIL never-list: .*tip\.json \(a chain file\)/],
    ['modules', { 'node_modules/x': 'x' }, /FAIL never-list: .*node_modules\/x \(an npm module folder\)/],
    ['kit', { 'crypto/qr/dev_kit.js': 'export {};\n' }, /FAIL never-list: .*crypto\/qr\/dev_kit\.js \(the developer kit\)/],
    ['unknown', { 'notes.txt': 'x' }, /FAIL allowed-set: not in the allowed set: notes\.txt/],
    ['stray-js', { 'crypto/asert.js': 'export {};\n' }, /FAIL allowed-set: not in the allowed set: crypto\/asert\.js/],
    ['chain', { 'shear-regtest-q1/chain/blocks/0.head': 'x' }, /FAIL never-list: .*\(a data folder\)/],
  ];
  for (const [name, extra, why] of cases) {
    const r = packCheck(writePack(name, 'linux', extra), '--contents-only');
    assert.equal(r.status, 1, `${name}: ${r.stdout}`);
    assert.match(r.stdout, why, name);
  }
  const missing = packFiles('linux');
  delete missing['crypto/native/qr/hqc/shearhqc.node'];
  const top = `shear-sentinel-${VERSION}-linux-x64`;
  const file = join(workDir(), 'missing.tar.gz');
  writeFileSync(file, tarGz(Object.entries(missing).map(([rel, data]) => ({ name: `${top}/${rel}`, data }))));
  const r = packCheck(file, '--contents-only');
  assert.equal(r.status, 1);
  assert.match(r.stdout, /FAIL complete: missing: crypto\/native\/qr\/hqc\/shearhqc\.node/);
  // The example launchers are part of a pack: one without them is not complete.
  for (const [platform, names] of [['linux', ['example.sh', 'example-miner.sh']], ['windows', ['example.bat', 'example-miner.bat']]]) {
    for (const name of names) {
      const without = packFiles(platform);
      delete without[name];
      const dir = `shear-sentinel-${VERSION}-${platform === 'linux' ? 'linux' : 'win'}-x64`;
      const list = Object.entries(without).map(([rel, data]) => ({ name: `${dir}/${rel}`, data }));
      const out = join(workDir(), `no-${name}${platform === 'linux' ? '.tar.gz' : '.zip'}`);
      writeFileSync(out, platform === 'linux' ? tarGz(list) : zip(list));
      const got = packCheck(out, '--contents-only');
      assert.equal(got.status, 1, `${platform} without ${name}: ${got.stdout}`);
      assert.match(got.stdout, new RegExp(`FAIL complete: missing: ${name.replace(/\./g, '\\.')}`), `${platform} without ${name}`);
    }
  }
  const renamed = join(workDir(), 'wrong-version.tar.gz');
  writeFileSync(renamed, tarGz(Object.entries(packFiles('linux')).map(([rel, data]) => ({ name: `shear-sentinel-1.0.0-linux-x64/${rel}`, data }))));
  assert.match(packCheck(renamed, '--contents-only').stdout, /FAIL layout: top folder shear-sentinel-1\.0\.0-linux-x64/);
});

test('the testnet corner label is the one pack_check looks for', () => {
  assert.match(readFileSync(join(PACK, 'pack_check.py'), 'utf8'), new RegExp(`TESTNET_LABEL = "${TESTNET_LABEL.replace(/[()]/g, '\\$&')}"`));
});

// Mainnet, the default network, has no corner label: a pack's --help begins with the program's
// own first line, and pack_check starts the pack on mainnet's pinned genesis, not on a refusal.
test('pack_check looks for the help a mainnet pack gives and for a mainnet start', () => {
  const check = readFileSync(join(PACK, 'pack_check.py'), 'utf8');
  assert.ok(check.includes(`SENTINEL_HELP_FIRST = "${USAGE.split('\n', 1)[0]}"`));
  assert.ok(check.includes(`MINER_HELP_FIRST = "${MINER_USAGE.split('\n', 1)[0]}"`));
  assert.match(check, /"node up: shear-mainnet-q1, height 0, "/);
  assert.match(check, /report\.check\("mainnet-datadir", left == \["shear-mainnet-q1"\]/);
  assert.doesNotMatch(check, /mainnet-not-open|not open yet/);
});
