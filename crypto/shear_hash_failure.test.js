// A hash that fails must never come back as a digest. shear_hash returns -1
// (TLS slot or cache allocation failure) or SHEAR_KEY_NOT_LIVE with `out`
// zeroed, and a zero digest meets any target. The node addon
// (crypto/native/shearhash.c) and the wallet's libshear_v3
// (wallet/native/shear_v3_export.c) are the two callers outside the miner.
//
// The failure is forced through a test-only seam: built with
// -DSHEAR_TEST_HOOKS (never in a release build), shear_hash takes its -1
// path when SHEAR_TEST_FAIL_HASH=1. Both libraries are built here, from
// the tree, into a temp dir, with the flags of their release builds plus
// that define. Linux (the pool test host).
import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
import { hashViaMiner } from './shear_hash.js';

const here = path.dirname(fileURLToPath(import.meta.url));
const repo = path.join(here, '..');
const minerSrc = path.join(repo, 'sheark-miner', 'src');
const rxDir = path.join(repo, 'crypto', 'randomx');
const rxLib = path.join(rxDir, 'build', 'librandomx.a');
const SELFTEST = 'e9e9dee13e2240383e0bdfb65ae962f52d9962a2e3bebd7623d418464ceb8cd4';
const ZERO = '0'.repeat(64);

function selftestHeader() {
  const h = Buffer.alloc(128);
  h[0] = 1;
  return h;
}

// The node headers dir, found as crypto/native/Makefile finds it.
function nodeInc() {
  const execDir = path.dirname(process.execPath);
  const prefix = process.config.variables.node_prefix || '';
  const cands = [prefix ? path.join(prefix, 'include', 'node') : '', '/usr/local/include/node', '/usr/include/node',
    path.join(execDir, 'include', 'node'), path.join(execDir, '..', 'include', 'node')].filter(Boolean);
  const d = cands.find((c) => fs.existsSync(path.join(c, 'node_api.h')));
  assert.ok(d, 'node_api.h not found');
  return d;
}

function sh(cmd, args) {
  const r = spawnSync(cmd, args, { encoding: 'utf8', timeout: 600_000 });
  assert.equal(r.status, 0, `${cmd} ${args.join(' ')}: ${r.stderr || r.stdout || r.error}`);
  return r;
}

// ShearK-Miner as sheark-miner/Makefile builds it (Linux), plus the seam.
function buildHooksMiner(dir) {
  const objs = [];
  for (const src of ['sheark_miner.c', 'shear_hash.c', 'sha256.c', 'sha512.c', 'stratum_tls.c', 'cb_check.c', 'phone_guard.c']) {
    const obj = path.join(dir, `${src}.o`);
    sh('gcc', ['-O2', '-std=c11', '-pthread', '-DSHEAR_TEST_HOOKS', '-march=x86-64', '-mtune=generic',
      `-I${minerSrc}`, `-I${path.join(rxDir, 'src')}`, '-c', path.join(minerSrc, src), '-o', obj]);
    objs.push(obj);
  }
  const out = path.join(dir, 'ShearK-Miner-hooks');
  sh('g++', ['-march=x86-64', '-mtune=generic', '-pthread', '-o', out, ...objs, rxLib,
    '-lssl', '-lcrypto', '-lm', '-static-libgcc', '-static-libstdc++']);
  return out;
}

function withEnv(vars, fn) {
  const prev = {};
  for (const k of Object.keys(vars)) {
    prev[k] = process.env[k];
    process.env[k] = vars[k];
  }
  try {
    return fn();
  } finally {
    for (const k of Object.keys(vars)) {
      if (prev[k] === undefined) delete process.env[k];
      else process.env[k] = prev[k];
    }
  }
}

describe('a failed ShearHash-v3 is an error, never a zero digest', { timeout: 30 * 60 * 1000 }, () => {
  // The node's and the pool's second hash backend (crypto/shear_hash.js
  // hashViaMiner, used when the addon is missing) runs ShearK-Miner --verify.
  it('ShearK-Miner --verify exits non-zero with no digest on a failed hash, and hashViaMiner throws', () => {
    assert.ok(fs.existsSync(rxLib), `missing ${rxLib}: make -C sheark-miner randomx`);
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'shear-hashfail-miner-'));
    try {
      const bin = buildHooksMiner(dir);
      const hex = selftestHeader().toString('hex');
      const ok = spawnSync(bin, ['--backend', 'interpreter', '--verify', hex], { encoding: 'utf8', timeout: 600_000 });
      assert.equal(ok.status, 0, ok.stderr);
      assert.match(ok.stdout, new RegExp(`^digest ${SELFTEST}$`, 'm'), ok.stdout);
      const bad = spawnSync(bin, ['--backend', 'interpreter', '--verify', hex],
        { encoding: 'utf8', timeout: 600_000, env: { ...process.env, SHEAR_TEST_FAIL_HASH: '1' } });
      assert.equal(/digest [0-9a-f]{64}/.test(bad.stdout), false, `--verify printed a digest for a failed hash: ${bad.stdout}`);
      assert.notEqual(bad.status, 0, `--verify exited 0 on a failed hash: ${bad.stdout}`);
      withEnv({ SHEARK_MINER: bin }, () => {
        assert.equal(hashViaMiner(selftestHeader()).toString('hex'), SELFTEST);
      });
      withEnv({ SHEARK_MINER: bin, SHEAR_TEST_FAIL_HASH: '1' }, () => {
        let got = null;
        let err = null;
        try {
          got = hashViaMiner(selftestHeader());
        } catch (e) {
          err = e;
        }
        assert.ok(err, `hashViaMiner returned a digest for a failed hash: ${got && got.toString('hex')}`);
      });
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it('ShearK-Miner --bench stops with an error on a failed hash and never counts it', () => {
    assert.ok(fs.existsSync(rxLib), `missing ${rxLib}: make -C sheark-miner randomx`);
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'shear-hashfail-bench-'));
    try {
      const bin = buildHooksMiner(dir);
      const bad = spawnSync(bin, ['--backend', 'interpreter', '--bench', '1'],
        { encoding: 'utf8', timeout: 600_000, env: { ...process.env, SHEAR_TEST_FAIL_HASH: '1' } });
      assert.equal(/bench hashes=/.test(bad.stdout), false, `--bench counted failed hashes: ${bad.stdout}`);
      assert.notEqual(bad.status, 0, `--bench exited 0 with every hash failed: ${bad.stdout}`);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it('the node addon throws when shear_hash fails', () => {
    assert.ok(fs.existsSync(rxLib), `missing ${rxLib}: make -C sheark-miner randomx`);
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'shear-hashfail-addon-'));
    try {
      const out = path.join(dir, 'shearhash_hooks.node');
      // crypto/native/Makefile, Linux: shared, static libstdc++, plus the seam.
      sh('gcc', ['-O2', '-Wall', '-fPIC', '-DSHEAR_TEST_HOOKS', '-march=x86-64', '-mtune=generic',
        '-shared', '-Wl,-z,noexecstack', '-Wl,--exclude-libs,ALL',
        `-I${nodeInc()}`, `-I${minerSrc}`, `-I${path.join(rxDir, 'src')}`,
        '-o', out, path.join(here, 'native', 'shearhash.c'), path.join(minerSrc, 'shear_hash.c'),
        path.join(minerSrc, 'sha512.c'), path.join(minerSrc, 'sha256.c'), rxLib,
        '-pthread', '-static-libgcc', '-Wl,-Bstatic', '-lstdc++', '-Wl,-Bdynamic']);
      const addon = createRequire(import.meta.url)(out);
      // Unforced, the hooks build is the real hash.
      assert.equal(Buffer.from(addon.hash(selftestHeader())).toString('hex'), SELFTEST);
      process.env.SHEAR_TEST_FAIL_HASH = '1';
      try {
        let got = null;
        let err = null;
        try {
          got = addon.hash(selftestHeader());
        } catch (e) {
          err = e;
        }
        assert.ok(err, `a failed hash came back as a digest: ${got && Buffer.from(got).toString('hex')}`);
        assert.match(String(err.message), /shear_hash failed/);
      } finally {
        delete process.env.SHEAR_TEST_FAIL_HASH;
      }
      assert.equal(Buffer.from(addon.hash(selftestHeader())).toString('hex'), SELFTEST);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it('the wallet library reports a failed hash to its caller, never a zero digest as a result', () => {
    assert.ok(fs.existsSync(rxLib), `missing ${rxLib}: make -C sheark-miner randomx`);
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'shear-hashfail-v3-'));
    try {
      const wallet = path.join(repo, 'wallet', 'native');
      const objs = [];
      // wallet/native/build-shear-v3.sh, Linux, plus the seam.
      const base = ['-march=x86-64', '-mtune=generic', '-fPIC', '-O2', '-Wall', '-DSHEAR_TEST_HOOKS',
        `-I${minerSrc}`, `-I${path.join(rxDir, 'src')}`];
      for (const [src, interp] of [[path.join(wallet, 'shear_v3_export.c'), true], [path.join(minerSrc, 'shear_hash.c'), true],
        [path.join(minerSrc, 'sha512.c'), false], [path.join(minerSrc, 'sha256.c'), false]]) {
        const obj = path.join(dir, `${path.basename(src)}.o`);
        sh('gcc', [...base, ...(interp ? ['-DSHEAR_HASH_INTERPRETER_ONLY'] : []), '-c', '-o', obj, src]);
        objs.push(obj);
      }
      const lib = path.join(dir, 'libshear_v3_hooks.so');
      sh('g++', ['-march=x86-64', '-mtune=generic', '-shared', '-fPIC', '-O2', '-static-libgcc', '-static-libstdc++',
        '-o', lib, ...objs, rxLib, '-pthread']);
      // A caller of the export, as the Dart binding is: the int it returns
      // is the status, `out` is the digest only when that status is 0.
      const drv = path.join(dir, 'v3drv.c');
      fs.writeFileSync(drv, `#include <dlfcn.h>
#include <stdio.h>
#include <string.h>
typedef int (*hash_fn)(const unsigned char *, unsigned char *);
int main(int argc, char **argv) {
  void *h = dlopen(argv[1], RTLD_NOW);
  if (!h) { fprintf(stderr, "dlopen: %s\\n", dlerror()); return 2; }
  hash_fn f = (hash_fn)dlsym(h, "shear_v3_hash");
  if (!f) return 3;
  unsigned char hdr[128], out[32];
  memset(hdr, 0, sizeof hdr);
  hdr[0] = 1;
  memset(out, 0x5a, sizeof out);
  int rc = f(hdr, out);
  printf("rc=%d out=", rc);
  for (int i = 0; i < 32; i++) printf("%02x", out[i]);
  printf("\\n");
  return 0;
}
`);
      const exe = path.join(dir, 'v3drv');
      sh('gcc', ['-o', exe, drv, '-ldl']);
      const ok = sh(exe, [lib]);
      assert.match(ok.stdout, new RegExp(`^rc=0 out=${SELFTEST}$`, 'm'), ok.stdout);
      const bad = spawnSync(exe, [lib], { encoding: 'utf8', timeout: 600_000, env: { ...process.env, SHEAR_TEST_FAIL_HASH: '1' } });
      assert.equal(bad.status, 0, bad.stderr);
      const m = bad.stdout.match(/^rc=(-?\d+) out=([0-9a-f]{64})$/m);
      assert.ok(m, bad.stdout);
      assert.notEqual(Number(m[1]), 0, `a failed hash reported success with digest ${m[2]}`);
      assert.equal(m[2], ZERO, 'a failed hash leaves out zeroed');
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });
});
