// Shear Sentinel pack: the parts that need no build. What is proved: collect.mjs walks the
// program from its entry, names the two native modules, the files read beside the program and
// the verifier, and refuses a walk that reaches the developer kit or an npm module; the
// launchers use only the bundled runtime and set nothing; the one unit is the hardened one;
// the pack's docs name no host and no old network; and pack_check.py --contents-only passes a
// pack of the right layout (Linux and Windows) and refuses one holding tip.json, node_modules,
// the developer kit, or a file outside the allowed set. The glibc a Linux pack needs is the one
// its own files need: finish_pack.py writes it into the pack and every package, pack_check.py
// refuses a pack that says less, and the launchers refuse a system below it before anything runs.
//
// Needs a work folder (never a system temp folder), and python3 for pack_check.py:
//   QUILL_WORK_DIR=<folder> node --test test_sentinel_pack.js
// A run without QUILL_WORK_DIR fails, it does not skip.
import test, { after } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { delimiter, dirname, join, relative, sep } from 'node:path';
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
  // The unit turns no service off, so the node it starts also serves wallets and a miner on this machine.
  assert.doesNotMatch(unit, /listens on one port only/);
  for (const port of ['30303', '44044', '30505']) assert.ok(unit.includes(port), `the unit's comment names port ${port}`);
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

// A text with its comment marks and line breaks folded, so that a phrase over two lines is found.
const folded = (body) => body.replace(/\r?\n[ \t]*(?:\/\/+|\*(?!\/)|#)?[ \t]*/g, ' ').replace(/ {2,}/g, ' ');

test('the public guides speak of this release, and say what its miner has', () => {
  // The audit and the runbook describe the release they ship with, not an earlier one.
  assert.doesNotMatch(text('docs/NO-KILL-SWITCH-AUDIT.md'), /v11\.2|of the release before/i);
  // Every option of the miner that a guide names is one this miner takes.
  const takes = text('sheark-miner/quill/config.js');
  for (const rel of ['docs/COMMUNITY-NODE.md', 'docs/NO-KILL-SWITCH-AUDIT.md', 'sentinel/pack/README.txt']) {
    for (const [option] of text(rel).matchAll(/--(?:pool|backup-pool|pickup-key|max-fee|worker)\b(?:-file|-api)?/g)) assert.ok(takes.includes(`'${option}'`), `${rel}: ${option}`);
  }
});

test('the page of the earlier testnet packs says it is a record, not how this release is packed', () => {
  // Its commands name programs and checks that scripts/packaging no longer has; a reader must be told so first.
  const page = text('docs/V12-DISTRO-PACKS.md');
  const top = folded(page.split('\n').slice(0, 8).join('\n'));
  assert.match(top, /record of an earlier testnet run/);
  assert.match(top, /not how this release is built or packed/);
  assert.match(top, /sentinel\/pack/);
  // The scripts still write the desktop wallet's tarball: the note must not say they write none.
  if (text('scripts/packaging/stage_packs.py').includes('-desktop.tar.gz')) {
    assert.doesNotMatch(top, /writes no such tarballs/);
    assert.match(top, /desktop wallet/);
  }
  if (!/--selftest|--print-config/.test(text('scripts/packaging/smoke.sh'))) assert.match(top, /no longer (?:run|runs)/);
});

test('the pack README says that the output names the blocks this machine found', () => {
  // (ShearK-Miner 11.2.0 goes out as it was published, its README too.)
  for (const rel of ['sentinel/pack/README.txt']) {
    const body = folded(text(rel));
    assert.match(body, /names (?:each|the) blocks? this machine found/, rel);
    assert.match(body, /do not (?:post|share|send) (?:it|them)/i, rel);
  }
});

// The figures are worked out from the constants of the sources, read as text: hashWorkerBytes()
// is null on a machine without the native addon, and the text is to be right there too.
test('the memory figures of the pack\'s README and of the design note are those of the code', () => {
  const constant = (rel, re) => {
    const m = re.exec(text(rel));
    assert.ok(m, `${rel}: ${re}`);
    return m.slice(1).map(Number).reduce((a, b) => a * b, 1);
  };
  const config = 'crypto/randomx/src/configuration.h';
  const addon = 'crypto/native/shearhash.c';
  assert.match(text(addon), /#define SHEAR_HASH_WORKER_BYTES \\\s*\(\(uint64_t\)RANDOMX_ARGON_MEMORY \* 1024ull \+ \(uint64_t\)RANDOMX_SCRATCHPAD_L3\)/);
  const worker = constant(config, /^#define RANDOMX_ARGON_MEMORY\s+(\d+)/m) * 1024 + constant(config, /^#define RANDOMX_SCRATCHPAD_L3\s+(\d+)/m);
  const threads = constant(addon, /^#define SHEAR_HASH_WORKERS(?:_DEFAULT)? (\d+)/m);
  const spare = constant('crypto/qr/pow.js', /^export const AHEAD_SPARE_BYTES = (\d+) \* (\d+) \* (\d+);/m);
  const UNIT = { MB: 1e6, MiB: 2 ** 20, GB: 1e9, GiB: 2 ** 30 };
  const near = (rel, re, want) => {
    const m = re.exec(folded(text(rel)));
    assert.ok(m, `${rel} has the figure ${re}`);
    const said = Number(m[1]) * UNIT[m[2]];
    assert.ok(Math.abs(said - want) <= want / 10, `${rel} says ${m[0]}; the code gives ${Math.round(want / 2 ** 20)} MiB`);
  };
  const readme = 'sentinel/pack/README.txt';
  near(readme, /keeps about ([\d.]+) ([MG]i?B)/, worker);
  near(readme, new RegExp(`\\(about ([\\d.]+) ([MG]i?B) with ${threads}\\)`), threads * worker);
  near(readme, /less than about ([\d.]+) ([MG]i?B) free/, worker + spare);
  near('docs/qr/QR-DESIGN.md', /less than about ([\d.]+) ([MG]i?B) free/, worker + spare);
  near('docs/qr/QR-DESIGN.md', /making its ([\d.]+) ([MG]i?B) cache/, constant(config, /^#define RANDOMX_ARGON_MEMORY\s+(\d+)/m) * 1024);
});

// --- pack_check.py on fixture packs -------------------------------------------------------

function tarGz(entries) {
  const blocks = [];
  for (const { name, data, mode, uid, gid, uname, gname, link } of entries) {
    const body = Buffer.from(data);
    const h = Buffer.alloc(512);
    h.write(name, 0, 100, 'utf8');
    h.write(`${(mode ?? 0o644).toString(8).padStart(7, '0')}\0`, 100, 8, 'ascii');
    h.write(`${(uid ?? 0).toString(8).padStart(7, '0')}\0`, 108, 8, 'ascii');
    h.write(`${(gid ?? 0).toString(8).padStart(7, '0')}\0`, 116, 8, 'ascii');
    h.write(`${body.length.toString(8).padStart(11, '0')}\0`, 124, 12, 'ascii');
    h.write(`${(1700000000).toString(8).padStart(11, '0')}\0`, 136, 12, 'ascii');
    h.fill(0x20, 148, 156);
    h.write(link === undefined ? '0' : '2', 156, 1, 'ascii');
    if (link !== undefined) h.write(link, 157, 100, 'utf8');
    h.write('ustar\0', 257, 6, 'ascii');
    h.write('00', 263, 2, 'ascii');
    h.write(uname ?? '', 265, 32, 'utf8');
    h.write(gname ?? '', 297, 32, 'utf8');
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

// A stored (uncompressed) zip, every member a regular file. system: the kind of machine that wrote it
// (3 is Unix); extra: the member's extra field in the listing, ownExtra: the one beside its bytes.
function zip(entries) {
  const locals = [];
  const central = [];
  let offset = 0;
  for (const { name, data, mode, system, extra = Buffer.alloc(0), ownExtra = Buffer.alloc(0) } of entries) {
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
    lh.writeUInt16LE(ownExtra.length, 28);
    const ch = Buffer.alloc(46);
    ch.writeUInt32LE(0x02014b50, 0);
    ch.writeUInt16LE(((system ?? 3) << 8) | 0x1e, 4);
    ch.writeUInt16LE(20, 6);
    ch.writeUInt16LE(0x21, 14);
    ch.writeUInt32LE(crc, 16);
    ch.writeUInt32LE(body.length, 20);
    ch.writeUInt32LE(body.length, 24);
    ch.writeUInt16LE(n.length, 28);
    ch.writeUInt16LE(extra.length, 30);
    ch.writeUInt32LE(((mode ?? 0o100644) * 0x10000) >>> 0, 38);
    ch.writeUInt32LE(offset, 42);
    locals.push(lh, n, ownExtra, body);
    central.push(ch, n, extra);
    offset += 30 + n.length + ownExtra.length + body.length;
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
// A file with the ELF magic that names these glibc symbol versions, as a string table does.
const elf = (...versions) => `\x7fELF\x02\x01\x01\0${versions.map((v) => `\0GLIBC_${v}\0`).join('')}`;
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
    LICENSE: 'MIT', 'THIRD_PARTY_NOTICES.txt': 'notices', 'DEPENDENCIES.md': 'needs glibc 2.39 or newer\n', 'README.txt': 'needs glibc 2.39 or newer\n',
  };
  return platform === 'linux'
    ? { ...common, 'runtime/node': elf('2.2.5', '2.4', '2.17', '2.28'), 'runtime/GLIBC': '2.39\n', 'crypto/native/shearhash.node': elf('2.4', '2.38'), 'crypto/native/qr/hqc/shearhqc.node': elf('2.17', '2.39', '2.4'), 'sentinel/bin/shear-qr-binius-spend': elf('2.34'), 'shear-sentinel': '#!/bin/sh\n', 'shear-k': '#!/bin/sh\n', 'shear-sentinel.service': '[Unit]\n', 'sysusers.d/shear-sentinel.conf': 'u shear\n', 'example.sh': '#!/bin/sh\n', 'example-miner.sh': '#!/bin/sh\n' }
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

// What the check asks of the miner's --version is the line this tree's miner says: a check that
// asks for another line refuses every good pack at its last step.
test('pack_check asks the miner for the version line it prints', () => {
  const said = spawnSync(process.execPath, [join(ROOT, 'sheark-miner', 'quill', 'main.js'), '--version'], { encoding: 'utf8', timeout: 60_000 });
  assert.equal(said.status, 0, said.stderr);
  const { version } = JSON.parse(readFileSync(join(ROOT, 'sheark-miner', 'quill', 'package.json'), 'utf8'));
  const want = spawnSync(PY, ['-c', 'import sys; sys.path.insert(0, sys.argv[1]); import pack_check; print(pack_check.miner_version_line(sys.argv[2]))', PACK, version], { encoding: 'utf8', timeout: 60_000 });
  assert.equal(want.status, 0, want.stderr);
  assert.equal(want.stdout.trim(), said.stdout.trim());
});

// --- the glibc a pack needs ---------------------------------------------------------------

const STAGE_NAME = `shear-sentinel-${VERSION}-linux-x64`;
const GLIBC_PIECES = ['runtime/node', 'crypto/native/shearhash.node', 'crypto/native/qr/hqc/shearhqc.node', 'sentinel/bin/shear-qr-binius-spend'];

function programs(name, bodies) {
  const dir = tree(name, bodies);
  for (const file of Object.keys(bodies)) chmodSync(join(dir, file), 0o755);
  return dir;
}

// finish_pack.py on a staged folder, with a dpkg-deb and an rpmbuild that hand back the control
// file and the spec they were given in place of a package.
function finish(name, files) {
  const stage = tree(join(name, STAGE_NAME), files);
  const bin = programs(`${name}-bin`, {
    'dpkg-deb': '#!/bin/sh\nset -e\n[ "$4" = --build ]\ncp "$5/DEBIAN/control" "$6"\n',
    rpmbuild: '#!/bin/sh\nset -e\n[ "$1" = -bb ]\ncp "$4" "$(dirname "$(dirname "$4")")/RPMS/shear-sentinel.x86_64.rpm"\n',
  });
  const out = join(workDir(), `${name}-out`);
  const r = spawnSync(PY, [join(PACK, 'finish_pack.py'), 'linux', stage, out], { encoding: 'utf8', timeout: 120_000, env: { ...process.env, PATH: `${bin}${delimiter}${process.env.PATH}` } });
  assert.equal(r.error, undefined, `${PY} runs`);
  return { r, stage, out };
}

test('finish_pack writes the highest glibc the pack\'s files name into the pack, the deb, the rpm and the PKGBUILD', () => {
  const files = packFiles('linux');
  delete files['runtime/GLIBC'];
  // A file that is not a program says nothing about what the pack needs.
  files['README.txt'] = 'It needs glibc 2.4 or newer. GLIBC_2.99\n';
  // As numbers: 2.4 < 2.28 < 2.39. As text 2.4 would be the highest.
  const { r, stage, out } = finish('floor', files);
  assert.equal(r.status, 0, r.stdout + r.stderr);
  assert.equal(readFileSync(join(stage, 'runtime', 'GLIBC'), 'utf8'), '2.39\n');
  assert.match(readFileSync(join(out, `shear-sentinel_${VERSION}_amd64.deb`), 'utf8'), /^Pre-Depends: libc6 \(>= 2\.39\)\nDepends: libstdc\+\+6, libgcc-s1, systemd$/m, 'asked before the files are unpacked, and once');
  // The pack's own documents say the measured figure, whatever their source says.
  assert.equal(readFileSync(join(stage, 'README.txt'), 'utf8'), 'It needs glibc 2.39 or newer. GLIBC_2.99\n');
  assert.match(readFileSync(join(out, 'shear-sentinel.x86_64.rpm'), 'utf8'), /^Requires: glibc >= 2\.39, systemd$/m);
  assert.match(readFileSync(join(out, 'PKGBUILD'), 'utf8'), /^depends=\('glibc>=2\.39' 'gcc-libs' 'systemd'\)$/m);
  // The tarball holds the file too: alone in a folder, it passes the contents check.
  const alone = join(tree('floor-alone', { 'note.txt': '' }), `${STAGE_NAME}.tar.gz`);
  writeFileSync(alone, readFileSync(join(out, `${STAGE_NAME}.tar.gz`)));
  const checked = packCheck(alone, '--contents-only');
  assert.equal(checked.status, 0, checked.stdout + checked.stderr);
  assert.match(checked.stdout, /^PASS glibc-floor: .*2\.39/m);

  // The figure is measured, not written down: other files, another floor.
  const older = { ...files };
  for (const rel of GLIBC_PIECES) older[rel] = elf('2.4', '2.31');
  const second = finish('floor-older', older);
  assert.equal(second.r.status, 0, second.r.stdout + second.r.stderr);
  assert.match(readFileSync(join(second.out, 'PKGBUILD'), 'utf8'), /'glibc>=2\.31'/);
  assert.equal(readFileSync(join(second.stage, 'DEPENDENCIES.md'), 'utf8'), 'needs glibc 2.31 or newer\n');
  const silent = finish('floor-silent', { ...files, 'DEPENDENCIES.md': 'deps\n' });
  assert.notEqual(silent.r.status, 0, 'a document with no such sentence stops the pack');
  assert.match(silent.r.stderr, /DEPENDENCIES\.md/);
  // Packed relocations ask for 2.36 by a name with no number.
  const packed = finish('floor-relr', { ...older, 'runtime/node': elf('2.4', 'ABI_DT_RELR') });
  assert.equal(packed.r.status, 0, packed.r.stdout + packed.r.stderr);
  assert.equal(readFileSync(join(packed.stage, 'runtime', 'GLIBC'), 'utf8'), '2.36\n');
});

test('finish_pack stops, and writes no package, when no file of the pack names a glibc version', () => {
  for (const [name, body] of [['no-elf', 'x'], ['no-version', elf()]]) {
    const files = packFiles('linux');
    delete files['runtime/GLIBC'];
    for (const rel of GLIBC_PIECES) files[rel] = body;
    const { r, out } = finish(name, files);
    assert.notEqual(r.status, 0, `${name}: ${r.stdout}`);
    assert.match(r.stderr, /finish_pack: no ELF file .* names a glibc version/, name);
    for (const made of ['PKGBUILD', `${STAGE_NAME}.tar.gz`, `shear-sentinel_${VERSION}_amd64.deb`]) assert.equal(existsSync(join(out, made)), false, `${name}: ${made}`);
    const checked = packCheck(writePack(`${name}-pack`, 'linux', Object.fromEntries(GLIBC_PIECES.map((rel) => [rel, body]))), '--contents-only');
    assert.equal(checked.status, 1, checked.stdout);
    assert.match(checked.stdout, /^FAIL glibc-floor: no ELF file/m, name);
  }
});

// A .deb: an ar archive of debian-binary, control.tar.gz and data.tar.gz.
function deb(depends, files = [], more = []) {
  const control = `Package: shear-sentinel\nVersion: ${VERSION}\nArchitecture: amd64\n${depends}\nDescription: a node\n`;
  const parts = [Buffer.from('!<arch>\n')];
  for (const [name, body] of [['debian-binary', Buffer.from('2.0\n')], ['control.tar.gz', tarGz([{ name: './control', data: control }])], ['data.tar.gz', tarGz(files)], ...more.map(([name, body]) => [name, Buffer.from(body)])]) {
    parts.push(Buffer.from(`${name.padEnd(16)}${'0'.padEnd(12)}${'0'.padEnd(6)}${'0'.padEnd(6)}${'100644'.padEnd(8)}${String(body.length).padEnd(10)}\`\n`), body, Buffer.alloc(body.length % 2, 0x0a));
  }
  return Buffer.concat(parts);
}

// An .rpm: the lead, an empty signature header, a header of strings, a gzipped cpio archive.
function rpm({ files = [], user = 'root', host = 'localhost' } = {}) {
  const header = (tags) => {
    const store = Buffer.from(tags.map(([, v]) => `${v}\0`).join(''));
    const head = Buffer.alloc(16 + 16 * tags.length);
    head.writeUInt32BE(0x8eade801, 0);
    head.writeUInt32BE(tags.length, 8);
    head.writeUInt32BE(store.length, 12);
    let at = 0;
    tags.forEach(([tag, value], i) => {
      [tag, 8, at, 1].forEach((n, k) => head.writeUInt32BE(n, 16 + 16 * i + 4 * k));
      at += value.length + 1;
    });
    return Buffer.concat([head, store]);
  };
  const pad = (n, to) => Buffer.alloc((to - (n % to)) % to);
  const cpio = [];
  for (const { name, data, mode } of [...files, { name: 'TRAILER!!!', data: '', mode: 0 }]) {
    const body = Buffer.from(data);
    const fields = [0, mode ?? 0o100644, 0, 0, 1, 0, body.length, 0, 0, 0, 0, name.length + 1, 0];
    const head = Buffer.from(`070701${fields.map((n) => n.toString(16).padStart(8, '0')).join('')}${name}\0`);
    cpio.push(head, pad(head.length, 4), body, pad(body.length, 4));
  }
  const lead = Buffer.alloc(96);
  lead.writeUInt32BE(0xedabeedb, 0);
  return Buffer.concat([lead, header([]), header([[1007, host], [1039, user], [1040, 'root']]), gzipSync(Buffer.concat(cpio))]);
}

test('pack_check refuses a pack whose floor file, deb or PKGBUILD asks for less glibc than its files need', () => {
  const debName = `shear-sentinel_${VERSION}_amd64.deb`;
  const goodDeb = deb('Pre-Depends: libc6 (>= 2.39), libstdc++6');
  const goodArch = "pkgname=shear-sentinel\ndepends=('glibc>=2.39' 'gcc-libs' 'systemd')\n";
  const cases = [
    ['equal', { [debName]: goodDeb, PKGBUILD: goodArch }, {}, null],
    ['higher', { [debName]: deb('Pre-Depends: libc6 (>= 2.41), libstdc++6'), PKGBUILD: goodArch }, {}, null],
    ['deb-low', { [debName]: deb('Pre-Depends: libc6 (>= 2.28), libstdc++6'), PKGBUILD: goodArch }, {}, /\.deb asks for glibc 2\.28/],
    // 2.4 is lower than 2.39, whatever the text says.
    ['deb-2.4', { [debName]: deb('Pre-Depends: libc6 (>= 2.4), libstdc++6'), PKGBUILD: goodArch }, {}, /\.deb asks for glibc 2\.4\b/],
    ['deb-none', { [debName]: deb('Pre-Depends: libc6, libstdc++6'), PKGBUILD: goodArch }, {}, /\.deb names no lowest glibc/],
    // dpkg reads Depends after it has unpacked over the node that was there.
    ['deb-depends-only', { [debName]: deb('Depends: libc6 (>= 2.39), libstdc++6'), PKGBUILD: goodArch }, {}, /\.deb names no lowest glibc/],
    ['deb-broken', { [debName]: 'not a package', PKGBUILD: goodArch }, {}, /\.deb names no lowest glibc/],
    ['arch-low', { [debName]: goodDeb, PKGBUILD: goodArch.replace('2.39', '2.28') }, {}, /PKGBUILD asks for glibc 2\.28/],
    ['arch-none', { [debName]: goodDeb, PKGBUILD: goodArch.replace('>=2.39', '') }, {}, /PKGBUILD names no lowest glibc/],
    ['file-low', {}, { 'runtime/GLIBC': '2.28\n' }, /runtime\/GLIBC asks for glibc 2\.28/],
    ['file-high', {}, { 'runtime/GLIBC': '2.41\n' }, /runtime\/GLIBC asks for glibc 2\.41/],
    ['readme-other', {}, { 'README.txt': 'needs glibc 2.38 or newer\n' }, /README\.txt says glibc 2\.38/],
    ['deps-silent', {}, { 'DEPENDENCIES.md': 'deps\n' }, /DEPENDENCIES\.md names no lowest glibc/],
    ['file-empty', {}, { 'runtime/GLIBC': '' }, /runtime\/GLIBC names no lowest glibc/],
  ];
  for (const [name, beside, extra, why] of cases) {
    const dir = tree(`beside-${name}`, { 'note.txt': '', ...beside });
    const r = packCheck(writePack(join(`beside-${name}`, STAGE_NAME), 'linux', extra), '--contents-only');
    assert.ok(existsSync(join(dir, `${STAGE_NAME}.tar.gz`)));
    assert.equal(r.status, why === null ? 0 : 1, `${name}: ${r.stdout}${r.stderr}`);
    if (why === null) {
      assert.match(r.stdout, /^PASS glibc-floor: .*2\.39.*\.deb.*PKGBUILD/m, name);
    } else {
      assert.match(r.stdout, /^FAIL glibc-floor: .*need glibc 2\.39/m, name);
      assert.match(r.stdout, why, name);
    }
  }
});

test('pack_check refuses a pack whose files need more glibc than its README says', () => {
  const r = packCheck(writePack('readme-old', 'linux', { 'crypto/native/qr/hqc/shearhqc.node': elf('2.41'), 'runtime/GLIBC': '2.41\n', 'DEPENDENCIES.md': 'needs glibc 2.41 or newer\n' }), '--contents-only');
  assert.equal(r.status, 1, r.stdout);
  assert.match(r.stdout, /^FAIL glibc-floor: .*need glibc 2\.41; README\.txt says glibc 2\.39$/m);
});

test('pack_check reads the .rpm beside the tarball when rpm is on the machine, and says it did not when it is not', () => {
  // The interpreter by its own path, so that the PATH of a run can hold an rpm, or none.
  const python = spawnSync(PY, ['-c', 'import sys; print(sys.executable)'], { encoding: 'utf8', timeout: 30_000 }).stdout.trim();
  // (The stand-in answers from a file beside the package, which is an rpm in its form.)
  const withRpm = programs('rpm-bin', { rpm: '#!/bin/sh\n[ "$1" = -qpR ] || exit 1\nwhile IFS= read -r l; do echo "$l"; done < "$2.requires"\n' });
  const without = tree('rpm-none', { 'note.txt': '' });
  const cases = [
    ['equal', 'glibc >= 2.39\nsystemd\n', withRpm, 0, /^PASS glibc-floor: .*x86_64\.rpm/m],
    ['low', 'glibc >= 2.28\nsystemd\n', withRpm, 1, /^FAIL glibc-floor: .*x86_64\.rpm asks for glibc 2\.28/m],
    ['none', 'glibc\nsystemd\n', withRpm, 1, /^FAIL glibc-floor: .*x86_64\.rpm names no lowest glibc/m],
    ['no-rpm', 'glibc >= 2.28\n', without, 0, /^PASS glibc-floor: .*NOT CHECKED: .*x86_64\.rpm/m],
  ];
  for (const [name, requires, path, status, why] of cases) {
    tree(`rpm-${name}`, { [`shear-sentinel-${VERSION}-1.x86_64.rpm`]: rpm(), [`shear-sentinel-${VERSION}-1.x86_64.rpm.requires`]: requires });
    const file = writePack(join(`rpm-${name}`, STAGE_NAME), 'linux');
    const r = spawnSync(python, [join(PACK, 'pack_check.py'), file, '--work', join(workDir(), 'check'), '--contents-only'], { encoding: 'utf8', timeout: 120_000, env: { ...process.env, PATH: path } });
    assert.equal(r.status, status, `${name}: ${r.stdout}${r.stderr}`);
    assert.match(r.stdout, why, name);
  }
});

test('pack_check refuses a Linux pack with no runtime/GLIBC, and asks no glibc of a Windows pack', () => {
  const files = packFiles('linux');
  delete files['runtime/GLIBC'];
  const file = join(workDir(), 'no-floor.tar.gz');
  writeFileSync(file, tarGz(Object.entries(files).map(([rel, data]) => ({ name: `${STAGE_NAME}/${rel}`, data }))));
  const r = packCheck(file, '--contents-only');
  assert.equal(r.status, 1, r.stdout);
  assert.match(r.stdout, /^FAIL complete: missing: runtime\/GLIBC$/m);
  const windows = packCheck(writePack('floor-windows', 'windows'), '--contents-only');
  assert.equal(windows.status, 0, windows.stdout);
  assert.doesNotMatch(windows.stdout, /glibc/);
  for (const name of ['shear-sentinel.cmd', 'shear-k.cmd']) assert.doesNotMatch(text(`sentinel/pack/${name}`), /glibc/i);
});

test('the launchers refuse a system below the pack\'s glibc with one plain line, before the runtime is run', () => {
  const lacks = 'Debian 12 and Ubuntu 22.04 are not supported in this release.';
  const none = '#!/bin/sh\nexit 1\n';
  const conf = (v) => `#!/bin/sh\n[ "$1" = GNU_LIBC_VERSION ] || exit 1\necho "glibc ${v}"\n`;
  const ldd = (line) => `#!/bin/sh\necho '${line}'\n`;
  // [name, getconf, ldd, the floor, what the line says the system has; null when it starts]
  const cases = [
    ['2.36', conf('2.36'), none, '2.39', '2.36'],
    // As numbers: 2.4 is lower than 2.39, and 2.39 is not lower than 2.4.
    ['2.4', conf('2.4'), none, '2.39', '2.4'],
    ['1.99', conf('1.99'), none, '2.39', '1.99'],
    ['2.36-floor-2.41', conf('2.36'), none, '2.41', '2.36'],
    ['2.39', conf('2.39'), none, '2.39', null],
    ['2.41', conf('2.41'), none, '2.39', null],
    ['2.39-floor-2.4', conf('2.39'), none, '2.4', null],
    ['3.0', conf('3.0'), none, '2.39', null],
    ['ldd-2.35', none, ldd('ldd (Ubuntu GLIBC 2.35-0ubuntu3.8) 2.35'), '2.39', '2.35'],
    ['ldd-2.41', none, ldd('ldd (Debian GLIBC 2.41-12) 2.41'), '2.39', null],
    ['musl', none, '#!/bin/sh\necho "musl libc (x86_64)" >&2\necho "Version 1.2.5" >&2\nexit 1\n', '2.39', 'no glibc'],
  ];
  for (const [launcher, program, entry] of [['shear-sentinel', 'Shear Sentinel', 'sentinel/bin/shear-sentinel.js'], ['shear-k', 'ShearK-Miner', 'sheark-miner/quill/main.js']]) {
    const start = (name, getconf, lddBody, floor) => {
      const bodies = {
        [launcher]: text(`sentinel/pack/${launcher}`),
        'runtime/node': '#!/bin/sh\necho ran >> "$(dirname "$0")/ran"\nif [ "$1" = -v ]; then echo v24.22.2; else echo "started $*"; fi\n',
        'bin/getconf': getconf,
        'bin/ldd': lddBody,
      };
      const dir = programs(`launch-${launcher}-${name}`, bodies);
      writeFileSync(join(dir, 'runtime', 'PIN'), 'v24.22.2\n');
      if (floor !== null) writeFileSync(join(dir, 'runtime', 'GLIBC'), `${floor}\n`);
      const r = spawnSync('sh', [join(dir, launcher), '--help'], { encoding: 'utf8', timeout: 30_000, env: { ...process.env, PATH: `${join(dir, 'bin')}${delimiter}${process.env.PATH}` } });
      return { r, ran: existsSync(join(dir, 'runtime', 'ran')) };
    };
    for (const [name, getconf, lddBody, floor, has] of cases) {
      const { r, ran } = start(name, getconf, lddBody, floor);
      const label = `${launcher} on ${name}: ${r.stdout}${r.stderr}`;
      if (has === null) {
        assert.equal(r.status, 0, label);
        assert.equal(r.stderr, '', label);
        assert.match(r.stdout, new RegExp(`^started .*${entry.replace(/\./g, '\\.')} --help\\n$`), label);
      } else {
        assert.equal(r.status, 1, label);
        assert.equal(r.stdout, '', label);
        assert.equal(r.stderr, `${program} needs glibc ${floor} or newer; this system has ${has}. ${lacks}\n`, label);
        assert.equal(ran, false, `${label}: the runtime was run`);
      }
    }
    for (const [name, floor] of [['no-file', null], ['bad-file', 'new']]) {
      const { r, ran } = start(name, conf('2.41'), none, floor);
      assert.equal(r.status, 1, `${launcher} ${name}: ${r.stdout}${r.stderr}`);
      assert.match(r.stderr, /runtime\/GLIBC.*unpack the whole pack again\n$/, `${launcher} ${name}`);
      assert.equal(ran, false, `${launcher} ${name}: the runtime was run`);
    }
  }
});

test('the docs say which systems the Linux pack does not run on', () => {
  for (const rel of ['README.md', 'sentinel/pack/README.txt', 'sentinel/pack/DEPENDENCIES.md']) {
    assert.match(text(rel), /Debian 12 and Ubuntu 22\.04\s+are not supported in this release/, rel);
    assert.match(text(rel), /glibc 2\.39 or newer/, rel);
    assert.doesNotMatch(text(rel), /\b2\.28\b/, rel);
  }
});

// --- what a pack may not carry of the machine that built it (pack_scan.py) -----------------

const VERIFIER = 'sentinel/bin/shear-qr-binius-spend';
const program = (more) => Buffer.concat([Buffer.from(elf('2.34'), 'latin1'), Buffer.from(more)]);
const cleanLine = (r) => /^(?:PASS|FAIL) clean: .*$/m.exec(r.stdout)?.[0] ?? '';
// (Put together here, so that this file holds no key block and no secret's name for a scan to find.)
const KEY_BLOCK = `-----BEGIN ${'PRIVATE'} KEY-----\n${'QUJD'.repeat(16)}\n-----END ${'PRIVATE'} KEY-----\n`;

test('pack_check refuses a pack whose files name a folder of the machine that built it, or hold a key', () => {
  const cases = [
    ['home', '/home/builder/src/lib.rs', 'a home folder'],
    ['root', '/root/build/src/lib.rs', 'root\'s home folder'],
    ['users', '/Users/builder/src/lib.rs', 'a home folder'],
    ['windows', 'C:\\Users\\builder\\src', 'a home folder'],
    ['windows-slash', 'file:///C:/Users/builder/src', 'a home folder'],
    ['srv', '/srv/job/src', 'a build folder'],
    ['scratch', '/tmp/made-up-job/src', 'a build folder'],
    ['appdata', '..\\AppData\\Local\\x', 'a user\'s application data folder'],
    ['pub-cache', 'P:/.pub-cache/hosted', 'a package cache of a user'],
    ['cargo', 'P:/.cargo/registry/src', 'a package cache of a user'],
    ['key', KEY_BLOCK, 'a private key'],
    ['key-one-line', KEY_BLOCK.replaceAll('\n', '\\n'), 'a private key'],
    // Two bytes a letter, as a Windows program holds text.
    ['wide', Buffer.from('C:\\Users\\builder\\src', 'utf16le'), 'a home folder'],
    // Archives inside a file, whatever the file's name.
    ['gzip', gzipSync('/home/builder/src'), 'a home folder', true],
    ['zip', zip([{ name: 'a.txt', data: '/home/builder/src' }]), 'a home folder', true],
    // The name of a file inside an archive, which has lost its first slash.
    ['zip-name', zip([{ name: 'home/builder/src/a.txt', data: 'x' }]), 'a home folder', true],
    ['tar-name', tarGz([{ name: 'srv/builder/a.txt', data: 'x' }]), 'a build folder', true],
    ['tar-link', tarGz([{ name: 'a', data: '', link: 'x/home/builder' }]), 'a home folder', true],
    ['name-and-text', zip([{ name: 'home/builder/a.txt', data: '/root/x' }]), 'root\'s home folder', true],
  ];
  for (const [name, more, kind, whole] of cases) {
    const r = packCheck(writePack(`trace-${name}`, 'linux', { [VERIFIER]: whole ? more : program(more) }), '--contents-only');
    assert.equal(r.status, 1, `${name}: ${r.stdout}${r.stderr}`);
    const line = cleanLine(r);
    assert.ok(line.startsWith('FAIL clean: '), `${name}: ${line}`);
    assert.match(line, new RegExp(`trace-${name}\\.tar\\.gz:${STAGE_NAME}/${VERIFIER}[^:]*:\\d+:${kind}`), name);
    // The place and the kind, never what stands there.
    assert.doesNotMatch(line, /builder|QUJD/, name);
  }
  // The offset is where it stands in the file.
  const at = Buffer.from(elf('2.34'), 'latin1').length;
  assert.ok(cleanLine(packCheck(writePack('trace-offset', 'linux', { [VERIFIER]: program('/home/builder/x') }), '--contents-only')).includes(`${VERIFIER}:${at}:a home folder`));
  // The Windows pack is read the same way.
  const windows = packCheck(writePack('trace-win', 'windows', { 'runtime/node.exe': 'MZ C:\\Users\\builder\\x' }), '--contents-only');
  assert.equal(windows.status, 1, windows.stdout);
  assert.match(cleanLine(windows), /runtime\/node\.exe:\d+:a home folder/);
});

test('pack_check passes what a clean build holds: neutral folders, install folders, the words a library looks for', () => {
  const fine = program(`/mnt/shear/src /mnt/cargo/registry/src S:\\wallet\\build /rustc/${'ab'.repeat(20)}/library /opt/shear-sentinel /var/lib/shear /home/<you>/ AppData /tmp/node-repl-sock -----BEGIN ${'PRIVATE'} KEY-----\0-----END`);
  const good = packCheck(writePack('trace-none', 'linux', { [VERIFIER]: fine }), '--contents-only');
  assert.equal(good.status, 0, good.stdout + good.stderr);
  assert.match(cleanLine(good), /^PASS clean: /);
  // The official Node.js build names its own project's public build folder; nothing else may.
  // (Its account is put in here, so that this file names no home folder itself.)
  const official = `/home/${'iojs'}/build/ws`;
  const node = `${elf('2.28')}${official}/out /opt/rh/gcc-toolset-12/root/usr/include`;
  assert.equal(packCheck(writePack('trace-node', 'linux', { 'runtime/node': node }), '--contents-only').status, 0);
  assert.match(cleanLine(packCheck(writePack('trace-node-other', 'linux', { [VERIFIER]: program(official) }), '--contents-only')), /^FAIL clean: /);
  assert.match(cleanLine(packCheck(writePack('trace-node-more', 'linux', { 'runtime/node': `${node}/home/builder/x` }), '--contents-only')), /^FAIL clean: .*runtime\/node:\d+:a home folder$/);
});

test('pack_check refuses an owner, a mode or a path in the listing that is not a release\'s, and a file that holds secrets', () => {
  const list = Object.entries(packFiles('linux')).map(([rel, data]) => ({ name: `${STAGE_NAME}/${rel}`, data }));
  const pack = (name, change) => {
    const file = join(workDir(), `listing-${name}.tar.gz`);
    writeFileSync(file, tarGz(list.map((e) => (e.name.endsWith('/LICENSE') ? { ...e, ...change } : e))));
    return cleanLine(packCheck(file, '--contents-only'));
  };
  assert.match(pack('none', {}), /^PASS clean: /);
  assert.match(pack('root', { uname: 'root', gname: 'root' }), /^PASS clean: /);
  const owner = /^FAIL clean: .*LICENSE:0:an owner or group that is not root$/;
  assert.match(pack('uname', { uname: 'builder' }), owner);
  assert.match(pack('gname', { gname: 'builder' }), owner);
  assert.match(pack('uid', { uid: 1000 }), owner);
  assert.match(pack('gid', { gid: 1000 }), owner);
  for (const mode of [0o4755, 0o2755]) assert.match(pack(`mode-${mode}`, { mode }), /^FAIL clean: .*LICENSE:0:a set-user or set-group bit$/);
  assert.match(pack('writable', { mode: 0o666 }), /^FAIL clean: .*LICENSE:0:a file everyone may write$/);
  for (const [name, path] of [['absolute', '/etc/x'], ['up', `${STAGE_NAME}/../x`]]) assert.match(pack(name, { name: path }), /^FAIL clean: .*:0:a path that leaves the folder$/);
  assert.match(pack('link', { link: '/etc/x' }), /^FAIL clean: .*LICENSE:0:a path that leaves the folder$/);
  for (const file of ['key.properties', '.env', '.env.local', 'release.jks', 'release.keystore']) {
    assert.match(pack(`secret-${file}`, { name: `${STAGE_NAME}/${file}` }), /^FAIL clean: .*:0:a file that holds secrets, by its name$/, file);
  }
});

test('pack_check reads the listing of a zip as it does that of a tarball: modes, owners and names', () => {
  // The Unix numbers a zip program writes beside a file: version 1, then the user's and the group's, each with its length.
  const ids = (uid, gid) => {
    const b = Buffer.alloc(15);
    b.writeUInt16LE(0x7875, 0);
    b.writeUInt16LE(11, 2);
    b[4] = 1;
    b[5] = 4;
    b.writeUInt32LE(uid, 6);
    b[10] = 4;
    b.writeUInt32LE(gid, 11);
    return b;
  };
  // (The older field: two bytes each.)
  const old = (uid, gid) => Buffer.from([0x55, 0x78, 4, 0, uid & 255, uid >> 8, gid & 255, gid >> 8]);
  const dir = `shear-sentinel-${VERSION}-win-x64`;
  const scan = (name, change) => {
    const file = join(workDir(), `zip-listing-${name}.zip`);
    writeFileSync(file, zip(Object.entries(packFiles('windows')).map(([rel, data]) => ({ name: `${dir}/${rel}`, data, ...(rel === 'LICENSE' ? change : {}) }))));
    return cleanLine(packCheck(file, '--contents-only'));
  };
  const owner = /^FAIL clean: .*LICENSE:0:an owner or group that is not root$/;
  const cases = [
    ['plain', {}, /^PASS clean: /],
    ['root', { extra: ids(0, 0), ownExtra: ids(0, 0) }, /^PASS clean: /],
    ['writable', { mode: 0o100666 }, /^FAIL clean: .*LICENSE:0:a file everyone may write$/],
    ['setuid', { mode: 0o104755 }, /^FAIL clean: .*LICENSE:0:a set-user or set-group bit$/],
    ['setgid', { mode: 0o102755 }, /^FAIL clean: .*LICENSE:0:a set-user or set-group bit$/],
    // A zip made on Windows: its modes are the zip program's invention.
    ['not-unix', { mode: 0o100666, system: 0 }, /^PASS clean: /],
    ['uid', { extra: ids(1000, 0) }, owner],
    ['gid', { extra: ids(0, 1000) }, owner],
    ['uid-beside-the-bytes', { ownExtra: ids(1000, 0) }, owner],
    ['gid-beside-the-bytes', { ownExtra: ids(0, 1000) }, owner],
    ['old-uid', { ownExtra: old(1000, 0) }, owner],
    ['name', { name: `${dir}/home/builder/a.txt` }, /^FAIL clean: .*\(name of member \d+\):0:a home folder$/],
    ['name-up', { name: `${dir}/../x` }, /^FAIL clean: .*\.\.\/x:0:a path that leaves the folder$/],
    ['after-another-field', { extra: Buffer.concat([Buffer.from([0x55, 0x54, 1, 0, 0]), ids(1000, 0)]) }, owner],
  ];
  for (const [name, change, want] of cases) assert.match(scan(name, change), want, name);
  // A link in a zip is a member that holds where it leads.
  for (const [name, to, want] of [
    ['link', 'LICENSE.txt', /^PASS clean: /],
    ['link-home', 'x/home/builder', /^FAIL clean: .*LICENSE:0:a home folder$/],
    ['link-up', '../x', /^FAIL clean: .*LICENSE:0:a path that leaves the folder$/],
  ]) {
    const line = scan(name, { mode: 0o120777, data: to });
    assert.match(line, want, name);
    assert.doesNotMatch(line, /builder/, name);
  }
});

test('pack_check reads the packages beside the tarball the same way, and refuses one it cannot read', () => {
  const debName = `shear-sentinel_${VERSION}_amd64.deb`;
  const rpmName = `shear-sentinel-${VERSION}-1.x86_64.rpm`;
  const needs = 'Pre-Depends: libc6 (>= 2.39), libstdc++6';
  const inside = (more) => [{ name: './opt/shear-sentinel/LICENSE', data: 'MIT', ...more }];
  const arch = "depends=('glibc>=2.39' 'gcc-libs' 'systemd')\n";
  const cases = [
    ['good', { [debName]: deb(needs, inside({ uname: 'root', gname: 'root' })), [rpmName]: rpm({ files: inside({}) }), PKGBUILD: arch }, null],
    ['deb-owner', { [debName]: deb(needs, inside({ uname: 'builder' })) }, /_amd64\.deb:data\.tar\.gz!\.\/opt\/shear-sentinel\/LICENSE:0:an owner/],
    ['deb-path', { [debName]: deb(needs, inside({ data: 'x /home/builder/x' })) }, /_amd64\.deb:data\.tar\.gz!\.\/opt\/shear-sentinel\/LICENSE:2:a home folder/],
    ['deb-not', { [debName]: 'no package' }, /_amd64\.deb: NOT READ/],
    ['rpm-owner', { [rpmName]: rpm({ files: inside({}), user: 'builder' }) }, /x86_64\.rpm:\(header\):0:an owner/],
    ['rpm-host', { [rpmName]: rpm({ files: inside({}), host: 'builder' }) }, /x86_64\.rpm:\(header\):0:the name of the machine/],
    ['rpm-path', { [rpmName]: rpm({ files: inside({ data: '/root/x' }) }) }, /x86_64\.rpm:\.\/opt\/shear-sentinel\/LICENSE:0:root's home folder/],
    ['rpm-mode', { [rpmName]: rpm({ files: inside({ mode: 0o104755 }) }) }, /x86_64\.rpm:\.\/opt\/shear-sentinel\/LICENSE:0:a set-user/],
    ['rpm-name', { [rpmName]: rpm({ files: inside({ name: './srv/builder/a' }) }) }, /x86_64\.rpm:\(name of member 1\):0:a build folder/],
    ['rpm-up', { [rpmName]: rpm({ files: inside({ name: '../x' }) }) }, /x86_64\.rpm:\.\.\/x:0:a path that leaves the folder/],
    ['rpm-link', { [rpmName]: rpm({ files: inside({ data: 'x/srv/builder', mode: 0o120777 }) }) }, /x86_64\.rpm:\.\/opt\/shear-sentinel\/LICENSE:0:a build folder/],
    ['rpm-link-up', { [rpmName]: rpm({ files: inside({ data: '../../x', mode: 0o120777 }) }) }, /x86_64\.rpm:\.\/opt\/shear-sentinel\/LICENSE:0:a path that leaves the folder/],
    ['rpm-folder', { [rpmName]: rpm({ files: inside({ name: './home/builder', data: '', mode: 0o040755 }) }) }, /x86_64\.rpm:\(name of member 1\):0:a home folder/],
    ['deb-name', { [debName]: deb(needs, inside({}), [['home/builder/x', 'x']]) }, /_amd64\.deb:\(name of member 4\):0:a home folder/],
    ['deb-up', { [debName]: deb(needs, inside({}), [['../x', 'x']]) }, /_amd64\.deb:\.\.\/x:0:a path that leaves the folder/],
    ['rpm-not', { [rpmName]: 'no package' }, /x86_64\.rpm: NOT READ/],
    ['arch', { PKGBUILD: `# made in /home/builder/x\n${arch}` }, /PKGBUILD::\d+:a home folder/],
  ];
  for (const [name, beside, why] of cases) {
    tree(`clean-${name}`, { 'note.txt': '', ...beside });
    const r = packCheck(writePack(join(`clean-${name}`, STAGE_NAME), 'linux'), '--contents-only');
    const line = cleanLine(r);
    if (why === null) assert.match(line, /^PASS clean: .*PKGBUILD.*\.rpm.*\.deb/, r.stdout);
    else {
      assert.equal(r.status, 1, `${name}: ${r.stdout}`);
      assert.ok(line.startsWith('FAIL clean: '), `${name}: ${r.stdout}`);
      assert.match(line, why, name);
      assert.doesNotMatch(line, /builder/, name);
    }
  }
});

test('pack_scan.py by itself: a line for each find, words of the owner\'s own, and an end that says which', () => {
  const scan = (...args) => spawnSync(PY, [join(PACK, 'pack_scan.py'), ...args], { encoding: 'utf8', timeout: 60_000 });
  const good = writePack('scan-good', 'linux');
  assert.equal(scan(good).status, 0);
  const words = join(tree('scan-words', { 'words.txt': 'Some-Host\n\n' }), 'words.txt');
  const named = writePack('scan-word', 'linux', { [VERIFIER]: program('on some-host now') });
  assert.equal(scan(named).status, 0);
  const found = scan('--words', words, named);
  assert.equal(found.status, 1);
  assert.match(found.stdout, /^scan-word\.tar\.gz:.*shear-qr-binius-spend:\d+:word 1 of the list$/m);
  assert.doesNotMatch(found.stdout, /some-host/i);
  // The words are looked for in names too, and in where a link leads.
  for (const [name, member] of [['name', { name: 'on/some-host/a.txt', data: 'x' }], ['link', { name: 'a', data: '', link: 'on/Some-Host' }]]) {
    const file = join(workDir(), `scan-word-${name}.tar.gz`);
    writeFileSync(file, tarGz([member]));
    assert.equal(scan(file).status, 0, name);
    const r = scan('--words', words, file);
    assert.equal(r.status, 1, name);
    assert.match(r.stdout, /:0:word 1 of the list$/m, name);
    assert.doesNotMatch(r.stdout, /some-host/i, name);
  }
  const broken = join(tree('scan-broken', { 'x.zip': 'PK\x03\x04 cut short' }), 'x.zip');
  assert.equal(scan(broken).status, 2);
  assert.equal(scan(good, broken).status, 2);
});

test('pack_check takes a private list of words, by --words or by SHEAR_PACK_WORDS, and says so when it has none', () => {
  // (With the mark some Windows editors put first.)
  const words = join(tree('check-words', { 'words.txt': '\ufeffMade-Up-Workspace\n' }), 'words.txt');
  const file = writePack('check-word', 'linux', { [VERIFIER]: program('D:/made-up-workspace/one') });
  const check = (env, ...flags) => {
    const { SHEAR_PACK_WORDS: _none, ...rest } = process.env;
    return spawnSync(PY, [join(PACK, 'pack_check.py'), file, '--work', join(workDir(), 'check'), '--contents-only', ...flags], { encoding: 'utf8', timeout: 300_000, env: { ...rest, ...env } });
  };
  const without = check({});
  assert.equal(without.status, 0, without.stdout + without.stderr);
  assert.match(without.stdout, /^NOTE words: no private word list given/m);
  for (const [how, r] of [['option', check({}, '--words', words)], ['variable', check({ SHEAR_PACK_WORDS: words })]]) {
    assert.equal(r.status, 1, how + r.stdout + r.stderr);
    assert.match(cleanLine(r), /^FAIL clean: .*shear-qr-binius-spend:\d+:word 1 of the list$/, how);
    assert.match(r.stdout, /^NOTE words: 1 of a private list/m, how);
    assert.doesNotMatch(r.stdout, /no private word list given|made-up-workspace/i, how);
  }
  // A list that is named and is not there, or holds nothing, is not taken for none.
  const empty = join(tree('check-words-empty', { 'words.txt': '\n \n' }), 'words.txt');
  for (const list of [join(workDir(), 'no-such-list.txt'), empty]) {
    const r = check({ SHEAR_PACK_WORDS: list });
    assert.notEqual(r.status, 0, r.stdout);
    assert.doesNotMatch(r.stdout, /pack-check ok/);
  }
  // pack_scan.py by itself reads the same variable, and says the same.
  const { SHEAR_PACK_WORDS: _none, ...rest } = process.env;
  const scan = (env) => spawnSync(PY, [join(PACK, 'pack_scan.py'), file], { encoding: 'utf8', timeout: 60_000, env: { ...rest, ...env } });
  assert.match(scan({}).stdout, /^NOTE words: no private word list given/m);
  assert.equal(scan({ SHEAR_PACK_WORDS: words }).status, 1);
});

test('pack_check --expect-revision compares the program\'s files with that commit', () => {
  const repo = tree('revision-repo', { ...packFiles('linux'), 'README.txt': 'the tree\'s own\n' });
  const git = (...args) => {
    const r = spawnSync('git', ['-c', 'user.name=scratch', '-c', 'user.email=scratch@invalid', '-c', 'core.autocrlf=false', '-C', repo, ...args], { encoding: 'utf8', timeout: 30_000 });
    assert.equal(r.status, 0, r.stderr);
    return r.stdout.trim();
  };
  git('init', '-q');
  git('add', '-A');
  git('commit', '-q', '-m', 'one');
  const one = git('rev-parse', 'HEAD');
  writeFileSync(join(repo, 'sentinel', 'src', 'a.js'), 'export const a = 2;\n');
  git('commit', '-q', '-a', '-m', 'two');
  const two = git('rev-parse', 'HEAD');
  const file = writePack('revision', 'linux');
  const check = (rev) => packCheck(file, '--contents-only', '--expect-revision', rev, '--repo', repo);
  const same = check(one);
  assert.equal(same.status, 0, same.stdout + same.stderr);
  assert.match(same.stdout, /^PASS revision: 7 files of the program are those of [0-9a-f]{40}; the built files record no commit$/m);
  const other = check(two);
  assert.equal(other.status, 1, other.stdout);
  assert.match(other.stdout, /^FAIL revision: .*not the files of [0-9a-f]{40}: sentinel\/src\/a\.js$/m);
  const none = check('f'.repeat(40));
  assert.equal(none.status, 1);
  assert.match(none.stdout, /^FAIL revision: .*no commit/m);
});
