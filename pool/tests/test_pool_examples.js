// The pool's example launchers (pool/example.sh, pool/example.bat): the pool runs from the source
// tree, with Node.js, and has no pack of its own. What is proved: unedited, example.sh starts
// nothing and says what to edit (the Sentinel node and the verifier folder: no node is named for
// the pool); edited, it starts pool/src/main.js from the tree's root on mainnet with exactly the
// settings main.js reads, each of which main.js takes; example.bat holds the same values and
// settings as text (it cannot run here) and is stored with CRLF.
import test from 'node:test';
import assert from 'node:assert/strict';
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { execFileSync, spawnSync } from 'node:child_process';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { DEFAULT_BOOK, sentinelAddress } from '../src/main.js';
import { hostAddressLines } from '../../tests/host_addresses.js';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..', '..');
const read = (rel) => readFileSync(join(ROOT, rel), 'utf8');
const SETTINGS = ['SHEAR_NETWORK', 'SHEAR_SENTINEL', 'SHEAR_QR_VERIFIER', 'SHEAR_VERIFY_DIR', 'SHEAR_STRATUM'];

// A tree with a copy of pool/example.sh (the named values set) and a stand-in pool/src/main.js,
// and a node first on PATH that prints its folder, its arguments and the pool's settings.
function run(set) {
  const dir = mkdtempSync(join(tmpdir(), 'pool-example-'));
  try {
    let text = read('pool/example.sh');
    for (const [name, value] of Object.entries(set)) {
      const line = new RegExp(`^${name}="[^"]*"$`, 'm');
      assert.match(text, line, `example.sh sets ${name} on one line`);
      text = text.replace(line, `${name}="${value}"`);
    }
    mkdirSync(join(dir, 'tree', 'pool', 'src'), { recursive: true });
    mkdirSync(join(dir, 'bin'));
    writeFileSync(join(dir, 'tree', 'pool', 'example.sh'), text);
    writeFileSync(join(dir, 'tree', 'pool', 'src', 'main.js'), '');
    const show = SETTINGS.map((n) => `printf '${n}=%s\\n' "\${${n}-unset}"`).join('\n');
    writeFileSync(join(dir, 'bin', 'node'), `#!/bin/sh\npwd -P\nfor a in "$@"; do printf 'arg=%s\\n' "$a"; done\n${show}\n`);
    chmodSync(join(dir, 'bin', 'node'), 0o755);
    const env = { PATH: `${join(dir, 'bin')}:/usr/bin:/bin`, SHEAR_NETWORK: 'shear-testnet-q1' };
    const r = spawnSync('sh', [join(dir, 'tree', 'pool', 'example.sh')], { encoding: 'utf8', timeout: 30_000, env });
    const lines = r.stdout.split('\n').filter((l) => l !== '');
    const settings = Object.fromEntries(lines.filter((l) => /^SHEAR_/.test(l)).map((l) => l.split(/=(.*)/s, 2)));
    return { status: r.status, err: r.stderr, cwd: lines[0], args: lines.filter((l) => l.startsWith('arg=')).map((l) => l.slice(4)), settings, tree: join(dir, 'tree') };
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

test('example.sh, unedited, starts nothing and says what to edit', () => {
  const none = run({});
  assert.equal(none.status, 2);
  assert.equal(none.cwd, undefined, 'node is not started');
  assert.match(none.err, /SENTINEL/);
  assert.match(none.err, /^Open example\.sh /);
  const noDir = run({ SENTINEL: '127.0.0.1:30303' });
  assert.equal(noDir.status, 2);
  assert.equal(noDir.cwd, undefined);
  assert.match(noDir.err, /VERIFY_DIR/);
});

test('example.sh, edited, starts the pool on mainnet with the settings main.js reads', () => {
  const r = run({ SENTINEL: '127.0.0.1:30303', VERIFY_DIR: 'verify' });
  assert.equal(r.status, 0, r.err);
  assert.equal(r.cwd.endsWith('/tree'), true, `started from the tree's root: ${r.cwd}`);
  assert.deepEqual(r.args, ['pool/src/main.js']);
  // Mainnet whatever the shell held before: the launcher names it.
  assert.equal(r.settings.SHEAR_NETWORK, DEFAULT_BOOK);
  assert.equal(DEFAULT_BOOK, 'shear-mainnet-q1');
  assert.deepEqual(sentinelAddress(r.settings.SHEAR_SENTINEL), { host: '127.0.0.1', port: 30303 });
  assert.equal(r.settings.SHEAR_VERIFY_DIR, 'verify');
  assert.equal(r.settings.SHEAR_STRATUM, '3333');
  assert.equal(r.settings.SHEAR_QR_VERIFIER, 'unset', 'no verifier named: the one in the source tree');
  const named = run({ SENTINEL: '127.0.0.1:30303', VERIFY_DIR: 'verify', VERIFIER: 'shear-qr-binius-spend' });
  assert.equal(named.status, 0, named.err);
  assert.equal(named.settings.SHEAR_QR_VERIFIER, 'shear-qr-binius-spend');
});

test('example.bat holds the same values and settings as example.sh, refuses the placeholders, and is CRLF', () => {
  const raw = readFileSync(join(ROOT, 'pool', 'example.bat'));
  const bat = raw.toString('utf8').replace(/\r\n/g, '\n');
  const sh = read('pool/example.sh');
  assert.ok(raw.toString('latin1').startsWith('@echo off\r\n'), 'example.bat starts with @echo off');
  assert.equal(raw.toString('latin1').replace(/\r\n/g, '').includes('\n'), false, 'every line of example.bat ends in CRLF');
  assert.doesNotMatch(sh, /\r/, 'example.sh is LF');
  assert.match(execFileSync('git', ['check-attr', 'text', '--', 'pool/example.bat'], { cwd: ROOT, encoding: 'utf8', timeout: 30_000 }), /: text: unset$/m, 'stored byte for byte (-text), so a commit keeps the CRLF');
  for (const [name, text] of [['example.bat', bat], ['example.sh', sh]]) {
    assert.deepEqual(hostAddressLines(text), [], `${name} names no host address`);
    const ips = (text.match(/\b\d{1,3}(\.\d{1,3}){3}\b/g) ?? []).filter((a) => a !== '127.0.0.1' && a !== '0.0.0.0');
    assert.deepEqual(ips, [], `${name} names no address but this machine's`);
    assert.doesNotMatch(text, /testnet|regtest|\b2690\b|\b2974\b|\b30405\b/i, `${name} names no other network and no testnet port`);
    assert.doesNotMatch(text, /shear\.digital|QUILL|v12/, `${name} names no host and no old word`);
  }
  const shVars = [...sh.matchAll(/^([A-Z_]+)="([^"]*)"$/gm)].map((m) => [m[1], m[2]]).filter(([n]) => !n.startsWith('SHEAR_'));
  const batVars = [...bat.matchAll(/^set "([A-Z_]+)=([^"]*)"$/gm)].map((m) => [m[1], m[2]]).filter(([n]) => !n.startsWith('SHEAR_') && n !== 'rc');
  assert.deepEqual(shVars, [['SENTINEL', 'paste-your-sentinel-host-here:30303'], ['VERIFY_DIR', 'paste-your-verify-folder-here'], ['VERIFIER', ''], ['STRATUM', '3333']]);
  assert.deepEqual(batVars, shVars);
  // The settings handed to the pool: the same names from the same values.
  const shSet = [...sh.matchAll(/^\s*(SHEAR_[A-Z_]+)=(\S+)$/gm)].map((m) => [m[1], m[2].replace(/^"?\$(\w+)"?$/, '$1')]).sort();
  const batSet = [...bat.matchAll(/set "(SHEAR_[A-Z_]+)=([^"]*)"/g)].map((m) => [m[1], m[2].replace(/^%(\w+)%$/, '$1')]).sort();
  assert.deepEqual(shSet, [['SHEAR_NETWORK', 'shear-mainnet-q1'], ['SHEAR_QR_VERIFIER', 'VERIFIER'], ['SHEAR_SENTINEL', 'SENTINEL'], ['SHEAR_STRATUM', 'STRATUM'], ['SHEAR_VERIFY_DIR', 'VERIFY_DIR']]);
  assert.deepEqual(batSet, shSet);
  assert.ok(bat.includes('\nnode pool\\src\\main.js\n'), 'the pool is started from the tree\'s root');
  for (const [cut, label] of [['%SENTINEL:~0,10%"=="paste-your"', ':editsentinel'], ['%VERIFY_DIR:~0,10%"=="paste-your"', ':editverify']]) {
    const at = bat.indexOf(`if "${cut} goto ${label}`);
    assert.ok(at > 0 && at < bat.indexOf('\nnode '), `${label} is tested before the pool is started`);
    const body = bat.slice(bat.indexOf(`\n${label}\n`) + label.length + 2).split('\n\n')[0];
    assert.match(body, /^echo Open %~nx0 in Notepad /m, `${label} says what to edit`);
    assert.match(body, /^exit \/b 2$/m, `${label} exits 2`);
  }
  for (const m of bat.matchAll(/goto (:\w+)/g)) assert.match(bat, new RegExp(`^${m[1]}$`, 'm'));
  const syntax = spawnSync('sh', ['-n', join(ROOT, 'pool', 'example.sh')], { encoding: 'utf8', timeout: 30_000 });
  assert.equal(syntax.status, 0, syntax.stderr);
});
