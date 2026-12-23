// The Shear Sentinel pack's example launchers: example.sh (Linux) and example.bat (Windows)
// start the node, example-miner.sh and example-miner.bat (sheark-miner/pack/quill, held by
// sheark-miner/tests/quill_pack_examples.test.js) start ShearK-Miner. What is proved: unedited,
// example.sh starts nothing and says what to edit; edited, it starts shear-sentinel on mainnet,
// the default, on mainnet's ports 30303 and 44044, with a command line the node accepts;
// example.bat holds the same values and options as text (it cannot run here) and is stored with
// CRLF; and both pack builders and pack_check.py carry the four launchers.
import test from 'node:test';
import assert from 'node:assert/strict';
import { chmodSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { execFileSync, spawnSync } from 'node:child_process';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { sentinelConfig, NETWORKS } from '../src/config.js';
import { hostAddressLines } from '../../tests/host_addresses.js';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..', '..');
const PACK = join(ROOT, 'sentinel', 'pack');
const read = (rel) => readFileSync(join(ROOT, rel), 'utf8');

// A copy of example.sh with the named values set, beside a shear-sentinel that prints what it is given.
function run(set) {
  const dir = mkdtempSync(join(tmpdir(), 'sentinel-example-'));
  try {
    let text = read('sentinel/pack/example.sh');
    for (const [name, value] of Object.entries(set)) {
      const line = new RegExp(`^${name}="[^"]*"$`, 'm');
      assert.match(text, line, `example.sh sets ${name} on one line`);
      text = text.replace(line, `${name}="${value(dir)}"`);
    }
    writeFileSync(join(dir, 'example.sh'), text);
    writeFileSync(join(dir, 'shear-sentinel'), '#!/bin/sh\nfor a in "$@"; do printf \'%s\\n\' "$a"; done\n');
    chmodSync(join(dir, 'shear-sentinel'), 0o755);
    const r = spawnSync('sh', [join(dir, 'example.sh')], { encoding: 'utf8', timeout: 30_000 });
    return { dir, status: r.status, args: r.stdout.split('\n').filter((l) => l !== ''), err: r.stderr };
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

test('example.sh, unedited, starts nothing and says what to edit', () => {
  const none = run({});
  assert.equal(none.status, 2);
  assert.deepEqual(none.args, []);
  assert.match(none.err, /DATADIR/);
  assert.match(none.err, /^Open example\.sh /);
});

test('example.sh, edited, starts the node on mainnet and its ports, with a line the node accepts', () => {
  const r = run({ DATADIR: (dir) => join(dir, 'my chain') });
  assert.equal(r.status, 0, r.err);
  const datadir = join(r.dir, 'my chain');
  // (No --listen: where the node listens is the node's own default, which with a proxy is this
  // machine only. A line that named the address would switch that off for whoever adds --proxy.)
  assert.deepEqual(r.args, ['--datadir', datadir, '--wallet-listen', '127.0.0.1:44044']);
  const c = sentinelConfig(r.args);
  assert.deepEqual({ ...sentinelConfig([...r.args, '--proxy', '127.0.0.1:9050']).listen }, { host: '127.0.0.1', port: NETWORKS.mainnet.port }, 'with a proxy added to the line: this machine only');
  assert.equal(c.network, 'mainnet');
  assert.equal(c.book, 'shear-mainnet-q1');
  assert.equal(c.datadir, resolve(datadir), 'a folder with a space is one argument');
  assert.deepEqual({ ...c.listen }, { host: '0.0.0.0', port: NETWORKS.mainnet.port });
  assert.deepEqual({ ...c.wallet }, { host: '127.0.0.1', port: NETWORKS.mainnet.walletPort });
  assert.equal(NETWORKS.mainnet.port, 30303);
  assert.equal(NETWORKS.mainnet.walletPort, 44044);
  assert.equal(c.solo, false);
  assert.equal(c.seeds, true, 'the public seeds are dialled, as with no option');
});

const shFlags = (line) => line.replace(/^exec "\$here\/shear-sentinel" /, '').split(' ').map((w) => w.replace(/^"\$(\w+)"$/, '$1'));
const batFlags = (line) => line.replace(/^call "%~dp0shear-sentinel\.cmd" /, '').split(' ').map((w) => w.replace(/^"?%(\w+)%"?$/, '$1'));

test('example.bat holds the same values and options as example.sh, refuses the placeholder, and is CRLF', () => {
  const raw = readFileSync(join(PACK, 'example.bat'));
  const bat = raw.toString('utf8').replace(/\r\n/g, '\n');
  const sh = read('sentinel/pack/example.sh');
  assert.ok(raw.toString('latin1').startsWith('@echo off\r\n'), 'example.bat starts with @echo off');
  assert.equal(raw.toString('latin1').replace(/\r\n/g, '').includes('\n'), false, 'every line of example.bat ends in CRLF');
  assert.doesNotMatch(sh, /\r/, 'example.sh is LF');
  assert.match(execFileSync('git', ['check-attr', 'text', '--', 'sentinel/pack/example.bat'], { cwd: ROOT, encoding: 'utf8', timeout: 30_000 }), /: text: unset$/m, 'stored byte for byte (-text), so a commit keeps the CRLF');
  for (const [name, text] of [['example.bat', bat], ['example.sh', sh]]) {
    assert.deepEqual(hostAddressLines(text), [], `${name} names no host address`);
    const ips = (text.match(/\b\d{1,3}(\.\d{1,3}){3}\b/g) ?? []).filter((a) => a !== '127.0.0.1' && a !== '0.0.0.0');
    assert.deepEqual(ips, [], `${name} names no address but this machine's`);
    assert.doesNotMatch(text, /testnet|regtest|\b2690\b|\b2974\b|\b30405\b|--network/i, `${name} names no other network and no testnet port`);
    assert.doesNotMatch(text, /shear\.digital|QUILL|v12/, `${name} names no host and no old word`);
    assert.match(text, /\b30303\b/);
    assert.match(text, /\b44044\b/);
  }
  const shVars = [...sh.matchAll(/^([A-Z_]+)="([^"]*)"$/gm)].map((m) => [m[1], m[2]]);
  const batVars = [...bat.matchAll(/^set "([A-Z_]+)=([^"]*)"$/gm)].map((m) => [m[1], m[2]]);
  assert.deepEqual(shVars, [['DATADIR', 'paste-your-data-folder-here'], ['WALLET_LISTEN', '127.0.0.1:44044']]);
  assert.deepEqual(batVars, shVars);
  const calls = bat.split('\n').filter((l) => l.startsWith('call '));
  assert.deepEqual(calls, ['call "%~dp0shear-sentinel.cmd" --datadir "%DATADIR%" --wallet-listen %WALLET_LISTEN%']);
  const execs = sh.split('\n').map((l) => l.trim()).filter((l) => l.startsWith('exec '));
  assert.deepEqual(execs.map(shFlags), calls.map(batFlags));
  const at = bat.indexOf('if "%DATADIR:~0,10%"=="paste-your" goto :editdatadir');
  assert.ok(at > 0 && at < bat.indexOf('call '), 'the placeholder is tested before the node is called');
  const body = bat.slice(bat.indexOf('\n:editdatadir\n') + 14).split('\n\n')[0];
  assert.match(body, /^echo Open %~nx0 in Notepad .*DATADIR=$/m);
  assert.match(body, /^exit \/b 2$/m);
  for (const m of bat.matchAll(/goto (:\w+)/g)) assert.match(bat, new RegExp(`^${m[1]}$`, 'm'));
  const syntax = spawnSync('sh', ['-n', join(PACK, 'example.sh')], { encoding: 'utf8', timeout: 30_000 });
  assert.equal(syntax.status, 0, syntax.stderr);
});

test('both pack builders install the four launchers, and pack_check names them', () => {
  const linux = read('sentinel/pack/build_linux.sh');
  const windows = read('sentinel/pack/build_windows.sh');
  assert.ok(linux.includes('install -m 0755 sentinel/pack/example.sh "${STAGE}/example.sh"'));
  assert.ok(linux.includes('install -m 0755 sheark-miner/pack/quill/example.sh "${STAGE}/example-miner.sh"'));
  assert.ok(windows.includes('install -m 0644 sentinel/pack/example.bat "${STAGE}/example.bat"'));
  assert.ok(windows.includes('install -m 0644 sheark-miner/pack/quill/example.bat "${STAGE}/example-miner.bat"'));
  const check = read('sentinel/pack/pack_check.py');
  const fixed = (platform) => check.match(new RegExp(`"${platform}": frozenset\\(COMMON \\+ \\(([^)]*)\\)\\)`))[1];
  for (const name of ['"example.sh"', '"example-miner.sh"']) assert.ok(fixed('linux').includes(name), `linux pack: ${name}`);
  for (const name of ['"example.bat"', '"example-miner.bat"']) assert.ok(fixed('windows').includes(name), `windows pack: ${name}`);
  const readme = read('sentinel/pack/README.txt');
  for (const name of ['example.sh', 'example.bat', 'example-miner.sh', 'example-miner.bat']) assert.ok(readme.includes(name), `README.txt names ${name}`);
});
