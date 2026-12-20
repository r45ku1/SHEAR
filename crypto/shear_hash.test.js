import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  shearHash,
  shearHashV1,
  shearKey,
  hashHex,
  HEADER_LEN,
  PERSONAL,
  V1_SELFTEST,
  V2_SELFTEST,
  V2_SELFTEST_K,
  V3_SELFTEST,
  V3_SELFTEST_K,
  setHashBackend,
  hashBackendKind,
} from './shear_hash.js';
import { encodeHeader } from './header.js';

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), '..');
const miner = path.join(root, 'sheark-miner', 'ShearK-Miner');

function selftestHeader() {
  const h = Buffer.alloc(HEADER_LEN);
  h[0] = 1;
  return h;
}

function minerVerify(header, backend = 'interpreter') {
  assert.equal(fs.existsSync(miner), true, `missing ShearK-Miner at ${miner}: build it with make -C sheark-miner`);
  const got = spawnSync(miner, ['--backend', backend, '--verify', header.toString('hex')], { timeout: 600_000,
    encoding: 'utf8',
  });
  assert.equal(got.status, 0, got.stderr + got.stdout);
  const d = /digest ([0-9a-f]{64})/.exec(got.stdout);
  const k = /k ([0-9a-f]{64})/.exec(got.stdout);
  assert.ok(d && k, got.stdout);
  return { digest: d[1], k: k[1] };
}

describe('ShearHash-v3', () => {
  it('selftest header matches C interpreter vector and not v1 or v2', () => {
    const header = selftestHeader();
    setHashBackend('interpreter');
    assert.equal(PERSONAL, 'ShearHash-v3');
    assert.equal(hashHex(shearHash(header)), V3_SELFTEST);
    assert.equal(hashHex(shearKey(header)), V3_SELFTEST_K);
    assert.equal(hashHex(shearHashV1(header)), V1_SELFTEST);
    assert.notEqual(V3_SELFTEST, V1_SELFTEST);
    assert.notEqual(V3_SELFTEST, V2_SELFTEST);
    assert.notEqual(V3_SELFTEST_K, V2_SELFTEST_K);
    const c = minerVerify(header, 'interpreter');
    assert.equal(c.digest, V3_SELFTEST);
    assert.equal(c.k, V3_SELFTEST_K);
  });

  it('light JIT matches light interpreter on the selftest header', () => {
    const header = selftestHeader();
    const interp = minerVerify(header, 'interpreter');
    const jit = minerVerify(header, 'jit');
    assert.equal(interp.digest, jit.digest);
    assert.equal(interp.k, jit.k);
  });

  it('C vs node: 20 fixed headers share digest and K', () => {
    setHashBackend('interpreter');
    const cases = [];
    const z32 = Buffer.alloc(32);
    const ones = Buffer.alloc(32, 0xff);
    for (const bits of [14, 32]) {
      for (const nonce of [0n, (1n << 64n) - 1n]) {
        for (const continuity of [z32, ones]) {
          cases.push(encodeHeader({
            version: 1,
            prevBlockHash: z32,
            merkleRoot: Buffer.alloc(32, 2),
            continuityRoot: continuity,
            timestamp: 1_700_000_000_000n,
            bits,
            nonce,
            baseFee: 1n,
          }));
        }
      }
    }
    while (cases.length < 20) {
      const n = BigInt(cases.length);
      cases.push(encodeHeader({
        version: 1,
        prevBlockHash: Buffer.alloc(32, cases.length),
        merkleRoot: Buffer.alloc(32, 3),
        continuityRoot: Buffer.alloc(32, 4),
        timestamp: 1_700_000_000_000n + n,
        bits: 14,
        nonce: n,
        baseFee: 1n,
      }));
    }
    assert.equal(cases.length, 20);
    for (const header of cases) {
      const js = hashHex(shearHash(header));
      const kjs = hashHex(shearKey(header));
      const c = minerVerify(header, 'interpreter');
      assert.equal(js, c.digest);
      assert.equal(kjs, c.k);
    }
  });

  it('R46 round 1 P0: the native verifier hashes a header of a new key with that key, never a zero digest', () => {
    // sheark-miner/src/shear_hash.c is built into the node addon and the
    // wallet. A miner may refuse a header whose key is not its live dataset;
    // a verifier must hash every header it is given, or a zero digest meets
    // any target and a block with no work is accepted.
    assert.equal(hashBackendKind(), 'native', 'this case checks the native addon');
    setHashBackend('interpreter');
    const header = (fill) => encodeHeader({
      version: 1,
      prevBlockHash: Buffer.alloc(32, fill),
      merkleRoot: Buffer.alloc(32, 3),
      continuityRoot: Buffer.alloc(32, 4),
      timestamp: 1_700_000_000_000n,
      bits: 14,
      nonce: 5n,
      baseFee: 1n,
    });
    const zero = '0'.repeat(64);
    for (const fill of [0x11, 0x22, 0x11, 0x33]) {
      const h = header(fill);
      const got = hashHex(shearHash(h));
      assert.notEqual(got, zero, `key of fill ${fill}: a zero digest`);
      assert.equal(got, minerVerify(h, 'interpreter').digest, `key of fill ${fill}: the verifier digest`);
    }
    assert.notEqual(hashHex(shearKey(header(0x11))), hashHex(shearKey(header(0x22))), 'two keys');
  });

  it('timestamp restamp keeps K and changes the digest', () => {
    setHashBackend('interpreter');
    const a = encodeHeader({
      prevBlockHash: Buffer.alloc(32),
      merkleRoot: Buffer.alloc(32, 1),
      continuityRoot: Buffer.alloc(32, 2),
      timestamp: 1_700_000_000_000n,
      bits: 14,
      nonce: 7n,
    });
    const b = encodeHeader({
      prevBlockHash: Buffer.alloc(32),
      merkleRoot: Buffer.alloc(32, 1),
      continuityRoot: Buffer.alloc(32, 2),
      timestamp: 1_700_000_010_000n,
      bits: 14,
      nonce: 7n,
    });
    assert.equal(hashHex(shearKey(a)), hashHex(shearKey(b)));
    assert.notEqual(hashHex(shearHash(a)), hashHex(shearHash(b)));
    const ca = minerVerify(a, 'interpreter');
    const cb = minerVerify(b, 'interpreter');
    assert.equal(ca.k, cb.k);
    assert.notEqual(ca.digest, cb.digest);
    assert.equal(ca.digest, hashHex(shearHash(a)));
    assert.equal(cb.digest, hashHex(shearHash(b)));
  });

  it('verify path is light interpreter, not FULL_MEM', () => {
    setHashBackend('interpreter');
    assert.equal(setHashBackend('interpreter'), 'interpreter');
    const header = selftestHeader();
    assert.equal(hashHex(shearHash(header)), V3_SELFTEST);
    const js = fs.readFileSync(path.join(root, 'crypto', 'shear_hash.js'), 'utf8');
    assert.equal(js.includes('jit-full'), false);
    // The interpreter default is set once per process, by the addon's init
    // (shearhash.c, an atomic flag), not on every module load: a worker thread
    // that loads shear_hash.js keeps its process's backend.
    assert.doesNotMatch(js, /native\.backend\('interpreter'\)/, 'shear_hash.js resets the process backend on load');
    const addon = fs.readFileSync(path.join(root, 'crypto', 'native', 'shearhash.c'), 'utf8');
    assert.match(addon, /if \(!atomic_flag_test_and_set\(&backend_defaulted\)\) shear_hash_set_backend\("interpreter"\);/,
      'the addon does not default the backend once per process');
  });

  it('a fresh process verifies on the interpreter before any set', () => {
    const shearHashUrl = new URL('./shear_hash.js', import.meta.url).href;
    const addonPath = path.join(root, 'crypto', 'native', 'shearhash.node');
    const script = [
      "import { createRequire } from 'node:module';",
      `await import(${JSON.stringify(shearHashUrl)});`,
      `console.log(createRequire(import.meta.url)(${JSON.stringify(addonPath)}).backend());`,
    ].join('\n');
    const r = spawnSync(process.execPath, ['--input-type=module', '-e', script], { encoding: 'utf8', timeout: 60_000 });
    assert.equal(r.status, 0, r.stderr);
    assert.equal(r.stdout.trim().split('\n').pop(), 'interpreter');
  });

  it('K changes when continuity_root changes; nonce-only keeps K', () => {
    setHashBackend('interpreter');
    const a = encodeHeader({
      prevBlockHash: Buffer.alloc(32),
      merkleRoot: Buffer.alloc(32, 1),
      continuityRoot: Buffer.alloc(32),
      timestamp: 1n,
      bits: 14,
      nonce: 0n,
    });
    const b = Buffer.from(a);
    b[112] = 1;
    const c = Buffer.from(a);
    c[68] = 1;
    const ka = hashHex(shearKey(a));
    const kb = hashHex(shearKey(b));
    const kc = hashHex(shearKey(c));
    assert.equal(ka, kb);
    assert.notEqual(hashHex(shearHash(a)), hashHex(shearHash(b)));
    assert.notEqual(ka, kc);
    assert.notEqual(hashHex(shearHash(a)), hashHex(shearHash(c)));
  });
});
