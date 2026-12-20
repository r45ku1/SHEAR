// The ShearK-Miner pack's example launchers (sheark-miner/pack/quill): what a miner edits and
// runs first. What is proved: unedited, example.sh starts nothing and says what to edit; edited,
// it starts shear-k with a command line the miner accepts, on the public pool's TLS port, so a
// pickup key works at the first start; example.bat and the README say the same.
import test from 'node:test';
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
import { chmodSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { spawnSync } from 'node:child_process';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { encodeClaimTag } from '../../crypto/qr/claim_tag_text.js';
import { minerConfig } from '../quill/config.js';

const HERE = join(dirname(fileURLToPath(import.meta.url)), '../pack/quill');
const read = (name) => readFileSync(join(HERE, name), 'utf8');
const POOL = 'pool.shear.digital:443';
const WORKER = 'Ab3_xY-9Ab3_xY-9Ab3_xY-9';
const PICKUP = `shp1${'q'.repeat(60)}`;

// A copy of example.sh with the named values set, beside a shear-k that prints what it is given.
function run(set) {
  const dir = mkdtempSync(join(tmpdir(), 'quill-example-'));
  try {
    let text = read('example.sh');
    for (const [name, value] of Object.entries(set)) {
      const line = new RegExp(`^${name}="[^"]*"$`, 'm');
      assert.match(text, line, `example.sh sets ${name} on one line`);
      text = text.replace(line, `${name}="${value}"`);
    }
    writeFileSync(join(dir, 'example.sh'), text);
    writeFileSync(join(dir, 'shear-k'), '#!/bin/sh\nfor a in "$@"; do printf \'%s\\n\' "$a"; done\n');
    chmodSync(join(dir, 'shear-k'), 0o755);
    const r = spawnSync('sh', [join(dir, 'example.sh')], { encoding: 'utf8', timeout: 30_000 });
    return { status: r.status, args: r.stdout.split('\n').filter((l) => l !== ''), err: r.stderr };
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

test('example.sh, unedited, starts nothing and says what to edit', () => {
  const none = run({});
  assert.equal(none.status, 2);
  assert.deepEqual(none.args, []);
  assert.match(none.err, /CLAIM_KEY/);
  const noWorker = run({ CLAIM_KEY: encodeClaimTag(randomBytes(48)) });
  assert.equal(noWorker.status, 2);
  assert.deepEqual(noWorker.args, []);
  assert.match(noWorker.err, /WORKER/);
});

test('example.sh, edited, starts the miner on the pool\'s TLS port with a line the miner accepts', () => {
  const claimKey = encodeClaimTag(randomBytes(48));
  const plain = run({ CLAIM_KEY: claimKey, WORKER });
  assert.equal(plain.status, 0, plain.err);
  const c = minerConfig(plain.args);
  assert.deepEqual({ ...c.pool }, { host: 'pool.shear.digital', port: 443, tls: true });
  assert.equal(c.network, 'testnet');
  assert.equal(c.worker, WORKER);
  assert.equal(encodeClaimTag(c.claimKey), claimKey);
  assert.equal(c.pickupKey, null);
  assert.equal(c.maxFeeBps, 200, 'no --max-fee on the line: the default limit');
  assert.equal(plain.args.includes('--max-fee'), false);

  const picked = run({ CLAIM_KEY: claimKey, WORKER, PICKUP_KEY: PICKUP });
  assert.equal(picked.status, 0, picked.err);
  const p = minerConfig(picked.args);
  assert.equal(p.pickupKey, PICKUP, 'a pickup key is accepted at the first start: the connection is TLS');
  assert.equal(p.pool.tls, true);
  assert.equal(p.pickupApi, 'https://pool.shear.digital');
});

test('example.bat and the README name the same pool, values and options', () => {
  const bat = read('example.bat');
  const sh = read('example.sh');
  for (const [name, text] of [['example.bat', bat], ['example.sh', sh], ['README.txt', read('README.txt')]]) {
    assert.equal(text.includes('3334'), false, `${name} does not name the plain port`);
    assert.equal(/\b\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}\b/.test(text), false, `${name} names no address`);
  }
  assert.match(bat, /^set "POOL=pool\.shear\.digital:443"$/m);
  assert.match(sh, new RegExp(`^POOL="${POOL.replace(/\./g, '\\.')}"$`, 'm'));
  assert.match(read('README.txt'), /pool\.shear\.digital on port 443, with TLS/);
  for (const name of ['CLAIM_KEY', 'WORKER', 'PICKUP_KEY']) assert.match(bat, new RegExp(`^set "${name}=[^"]*"$`, 'm'));
  const calls = bat.split('\n').filter((l) => l.startsWith('call '));
  assert.deepEqual(calls, [
    'call "%~dp0shear-k.cmd" --network testnet --pool %POOL% --claim-key %CLAIM_KEY% --worker %WORKER%',
    'call "%~dp0shear-k.cmd" --network testnet --pool %POOL% --claim-key %CLAIM_KEY% --worker %WORKER% --pickup-key %PICKUP_KEY%',
  ]);
  // Every label a goto names is there.
  for (const m of bat.matchAll(/goto (:\w+)/g)) assert.match(bat, new RegExp(`^${m[1]}$`, 'm'));
});
