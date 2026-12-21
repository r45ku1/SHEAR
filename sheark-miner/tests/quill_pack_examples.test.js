// The ShearK-Miner example launchers (sheark-miner/pack/quill): what a miner edits and runs
// first. The Shear Sentinel pack carries them beside shear-k as example-miner.sh (Linux) and
// example-miner.bat (Windows). What is proved: unedited, example.sh starts nothing and says what
// to edit, the pool's host included (no pool is named for the miner); edited, it starts shear-k
// on mainnet, the default, with a command line the miner accepts, on the pool's TLS port, so a
// pickup key works at the first start, and with --tls, so an example whose port was edited
// connects with TLS all the same (never in the clear) and still takes a pickup key; example.bat holds the same values and options as text
// (it cannot run here) and is stored with CRLF; the README says the same.
import test from 'node:test';
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
import { chmodSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { execFileSync, spawnSync } from 'node:child_process';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { encodeClaimTag } from '../../crypto/qr/claim_tag_text.js';
import { minerConfig } from '../quill/config.js';
import { hostAddressLines } from '../../tests/host_addresses.js';

const HERE = join(dirname(fileURLToPath(import.meta.url)), '../pack/quill');
const ROOT = join(HERE, '../../..');
const read = (name) => readFileSync(join(HERE, name), 'utf8');
// A pool for the edited runs: a reserved name (RFC 2606), never a real host.
const POOL = 'pool.example.org:443';
const PLACEHOLDER = 'paste-the-pool-host-here:443';
const WORKER = 'Ab3_xY-9Ab3_xY-9Ab3_xY-9';
const PICKUP = `shp1${'q'.repeat(60)}`;
const NAME = 'example-miner.sh';

// A copy of example.sh, under the name the pack gives it, with the named values set, beside a
// shear-k that prints what it is given.
function run(set) {
  const dir = mkdtempSync(join(tmpdir(), 'quill-example-'));
  try {
    let text = read('example.sh');
    for (const [name, value] of Object.entries(set)) {
      const line = new RegExp(`^${name}="[^"]*"$`, 'm');
      assert.match(text, line, `example.sh sets ${name} on one line`);
      text = text.replace(line, `${name}="${value}"`);
    }
    writeFileSync(join(dir, NAME), text);
    writeFileSync(join(dir, 'shear-k'), '#!/bin/sh\nfor a in "$@"; do printf \'%s\\n\' "$a"; done\n');
    chmodSync(join(dir, 'shear-k'), 0o755);
    const r = spawnSync('sh', [join(dir, NAME)], { encoding: 'utf8', timeout: 30_000 });
    return { status: r.status, args: r.stdout.split('\n').filter((l) => l !== ''), err: r.stderr };
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

test('example.sh, unedited, starts nothing and says what to edit, the pool included', () => {
  const none = run({});
  assert.equal(none.status, 2);
  assert.deepEqual(none.args, []);
  assert.match(none.err, /CLAIM_KEY/);
  assert.match(none.err, new RegExp(`Open ${NAME.replace('.', '\\.')} `), 'it names itself as the pack names it');
  const claimKey = encodeClaimTag(randomBytes(48));
  const noWorker = run({ CLAIM_KEY: claimKey });
  assert.equal(noWorker.status, 2);
  assert.deepEqual(noWorker.args, []);
  assert.match(noWorker.err, /WORKER/);
  const noPool = run({ CLAIM_KEY: claimKey, WORKER });
  assert.equal(noPool.status, 2, 'the placeholder pool is refused');
  assert.deepEqual(noPool.args, []);
  assert.match(noPool.err, /POOL/);
});

test('example.sh, edited, starts the miner on mainnet, on the pool\'s TLS port, with a line the miner accepts', () => {
  const claimKey = encodeClaimTag(randomBytes(48));
  const plain = run({ CLAIM_KEY: claimKey, WORKER, POOL });
  assert.equal(plain.status, 0, plain.err);
  assert.deepEqual(plain.args, ['--pool', POOL, '--tls', '--claim-key', claimKey, '--worker', WORKER]);
  const c = minerConfig(plain.args);
  assert.deepEqual({ ...c.pool }, { host: 'pool.example.org', port: 443, tls: true });
  assert.equal(c.network, 'mainnet');
  assert.equal(c.book, 'shear-mainnet-q1');
  assert.equal(c.worker, WORKER);
  assert.equal(encodeClaimTag(c.claimKey), claimKey);
  assert.equal(c.pickupKey, null);
  assert.equal(c.maxFeeBps, 200, 'no --max-fee on the line: the default limit');

  const picked = run({ CLAIM_KEY: claimKey, WORKER, POOL, PICKUP_KEY: PICKUP });
  assert.equal(picked.status, 0, picked.err);
  assert.deepEqual(picked.args, ['--pool', POOL, '--tls', '--claim-key', claimKey, '--worker', WORKER, '--pickup-key', PICKUP]);
  const p = minerConfig(picked.args);
  assert.equal(p.pickupKey, PICKUP, 'a pickup key is accepted at the first start: the connection is TLS');
  assert.equal(p.pool.tls, true);
  assert.equal(p.pickupApi, 'https://pool.example.org');
});

test('example.sh with its port edited still connects with TLS, and still takes a pickup key', () => {
  const claimKey = encodeClaimTag(randomBytes(48));
  const other = 'pool.example.org:4444';
  for (const set of [{ CLAIM_KEY: claimKey, WORKER, POOL: other }, { CLAIM_KEY: claimKey, WORKER, POOL: other, PICKUP_KEY: PICKUP }]) {
    const r = run(set);
    assert.equal(r.status, 0, r.err);
    const c = minerConfig(r.args);
    assert.deepEqual({ ...c.pool }, { host: 'pool.example.org', port: 4444, tls: true }, 'never in the clear');
    assert.equal(c.pickupKey, set.PICKUP_KEY ?? null);
  }
});

// The words of a shear-k line after the program, with the launcher's variables as names.
const shFlags = (line) => line.replace(/^exec "\$here\/shear-k" /, '').split(' ').map((w) => w.replace(/^"\$(\w+)"$/, '$1'));
const batFlags = (line) => line.replace(/^call "%~dp0shear-k\.cmd" /, '').split(' ').map((w) => w.replace(/^%(\w+)%$/, '$1'));

test('example.bat holds the same values and options as example.sh, refuses the placeholders, and is CRLF', () => {
  const raw = readFileSync(join(HERE, 'example.bat'));
  const bat = raw.toString('utf8').replace(/\r\n/g, '\n');
  const sh = read('example.sh');
  assert.ok(raw.toString('latin1').startsWith('@echo off\r\n'), 'example.bat starts with @echo off');
  assert.equal(raw.toString('latin1').replace(/\r\n/g, '').includes('\n'), false, 'every line of example.bat ends in CRLF');
  assert.match(execFileSync('git', ['check-attr', 'text', '--', 'sheark-miner/pack/quill/example.bat'], { cwd: ROOT, encoding: 'utf8', timeout: 30_000 }), /: text: unset$/m, 'stored byte for byte (-text), so a commit keeps the CRLF');
  for (const [name, text] of [['example.bat', bat], ['example.sh', sh], ['README.txt', read('README.txt')]]) {
    assert.equal(text.includes('3334'), false, `${name} does not name the plain port`);
    assert.equal(/\b\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}\b/.test(text), false, `${name} names no address`);
    assert.deepEqual(hostAddressLines(text), [], `${name} names no host address`);
    assert.doesNotMatch(text, /testnet|\b2690\b|\b2974\b|\b30405\b/i, `${name} names no testnet, and no testnet port`);
    assert.doesNotMatch(text, /shear\.digital/, `${name} names no real pool`);
  }
  // The same values, each on one line, with the same placeholders.
  const shVars = [...sh.matchAll(/^([A-Z_]+)="([^"]*)"$/gm)].map((m) => [m[1], m[2]]);
  const batVars = [...bat.matchAll(/^set "([A-Z_]+)=([^"]*)"$/gm)].map((m) => [m[1], m[2]]);
  assert.deepEqual(shVars, [['CLAIM_KEY', 'shc1-paste-your-claim-tag-here'], ['WORKER', 'paste-your-worker-tag-here'], ['PICKUP_KEY', ''], ['POOL', PLACEHOLDER]]);
  assert.deepEqual(batVars, shVars);
  // The same lines: with and without a pickup key, and no --network (mainnet is the default).
  const calls = bat.split('\n').filter((l) => l.startsWith('call '));
  assert.deepEqual(calls, [
    'call "%~dp0shear-k.cmd" --pool %POOL% --tls --claim-key %CLAIM_KEY% --worker %WORKER%',
    'call "%~dp0shear-k.cmd" --pool %POOL% --tls --claim-key %CLAIM_KEY% --worker %WORKER% --pickup-key %PICKUP_KEY%',
  ]);
  const execs = sh.split('\n').map((l) => l.trim()).filter((l) => l.startsWith('exec '));
  assert.deepEqual(execs.map(shFlags).sort(), calls.map(batFlags).sort());
  // Each placeholder is refused, with exit code 2, before the miner is called.
  for (const [cut, label] of [['%CLAIM_KEY:~0,10%"=="shc1-paste"', ':editkey'], ['%WORKER:~0,10%"=="paste-your"', ':editworker'], ['%POOL:~0,14%"=="paste-the-pool"', ':editpool']]) {
    const at = bat.indexOf(`if "${cut} goto ${label}`);
    assert.ok(at > 0 && at < bat.indexOf('call '), `${label} is tested before the miner is called`);
    const body = bat.slice(bat.indexOf(`\n${label}\n`) + label.length + 2).split('\n\n')[0];
    assert.match(body, /^echo Open %~nx0 in Notepad /m, `${label} says what to edit`);
    assert.match(body, /^exit \/b 2$/m, `${label} exits 2`);
  }
  // Every label a goto names is there.
  for (const m of bat.matchAll(/goto (:\w+)/g)) assert.match(bat, new RegExp(`^${m[1]}$`, 'm'));
  const readme = read('README.txt');
  assert.match(readme, /POOL/);
  assert.match(readme, /port 443, with TLS/);
  assert.match(readme, /--tls/, 'the README says the example asks for TLS on any port');
});
