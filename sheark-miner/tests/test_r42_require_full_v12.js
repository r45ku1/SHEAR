// R42: --require-full fails closed on every path that does not keep a full
// dataset, not only on an allocation failure. Default mode still falls back
// to light. No dataset build and no mining.
import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const miner = path.join(here, '..');
const repo = path.join(miner, '..');
const rxLib = path.join(repo, 'crypto', 'randomx', 'build', 'librandomx.a');
const VECTOR = 'e9e9dee13e2240383e0bdfb65ae962f52d9962a2e3bebd7623d418464ceb8cd4';
const FAILURES = ['cache-alloc', 'cache-init', 'vm-probe', 'full-init'];

function build() {
  assert.ok(fs.existsSync(rxLib), `missing ${rxLib}`);
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'shear-r42-req-'));
  const out = path.join(dir, 'r42_require');
  const srcs = [
    path.join(here, 'r42_require_main.c'),
    path.join(miner, 'src', 'shear_hash.c'),
    path.join(miner, 'src', 'sha256.c'),
    path.join(miner, 'src', 'sha512.c'),
  ];
  const objs = [];
  for (const src of srcs) {
    const obj = path.join(dir, `${path.basename(src)}.o`);
    const cc = spawnSync('gcc', [
      '-O1', '-g', '-std=gnu11', '-Wall', '-Wextra', '-pthread', '-DSHEAR_TEST_HOOKS',
      `-I${path.join(miner, 'src')}`, `-I${path.join(repo, 'crypto', 'randomx', 'src')}`,
      '-c', src, '-o', obj,
    ], { encoding: 'utf8', timeout: 120_000 });
    assert.equal(cc.status, 0, `compile ${path.basename(src)}: ${cc.stderr || cc.stdout || cc.error}`);
    objs.push(obj);
  }
  const ld = spawnSync('g++', ['-pthread', ...objs, rxLib, '-o', out], { encoding: 'utf8', timeout: 120_000 });
  assert.equal(ld.status, 0, `link: ${ld.stderr || ld.stdout || ld.error}`);
  return { dir, out };
}

function run(bin, mode, fail) {
  return spawnSync(bin, [mode], {
    encoding: 'utf8',
    timeout: 60_000,
    env: { ...process.env, SHEAR_TEST_FAIL: fail },
  });
}

describe('R42 require-full fails closed', () => {
  it('non-allocation failures refuse under --require-full and fall back to light by default', () => {
    const built = build();
    try {
      for (const fail of FAILURES) {
        const forced = run(built.out, 'require', fail);
        assert.equal(forced.status, 1, `${fail} require exit ${forced.status}\n${forced.stdout}${forced.stderr}`);
        assert.match(forced.stdout, /^rc 2$/m, `${fail} require rc\n${forced.stdout}`);
        assert.match(forced.stderr, /--require-full refused to start/, `${fail} require warning\n${forced.stderr}`);
        assert.match(forced.stdout, new RegExp(`vector ${VECTOR}`), forced.stdout);
        assert.equal(forced.stdout.includes('full 1'), false, `${fail} kept a full dataset\n${forced.stdout}`);

        const light = run(built.out, 'default', fail);
        assert.equal(light.status, 0, `${fail} default exit ${light.status}\n${light.stdout}${light.stderr}`);
        assert.match(light.stdout, /^rc 0$/m, `${fail} default rc\n${light.stdout}`);
        assert.match(light.stdout, /^full 0$/m, `${fail} default full\n${light.stdout}`);
        assert.doesNotMatch(light.stdout, /^backend jit-full$/m, `${fail} stayed full\n${light.stdout}`);
        if (fail === 'full-init') assert.match(light.stdout, /^backend jit$/m, `${fail} default backend\n${light.stdout}`);
        else assert.match(light.stdout, /^backend interpreter$/m, `${fail} default backend\n${light.stdout}`);
        assert.doesNotMatch(light.stderr, /--require-full refused to start/, light.stderr);
        assert.match(light.stdout, new RegExp(`vector ${VECTOR}`), light.stdout);
      }
      const initFail = run(built.out, 'default', 'cache-init');
      assert.match(initFail.stdout, /^init_ms -1$/m, `drop_cache kept the init timer\n${initFail.stdout}`);
      const labelled = run(built.out, 'require', 'full-init');
      assert.doesNotMatch(labelled.stderr, /digest does not match/, labelled.stderr);
      assert.doesNotMatch(labelled.stderr, /dataset digest/, labelled.stderr);
      const labelledLight = run(built.out, 'default', 'full-init');
      assert.doesNotMatch(labelledLight.stderr, /digest does not match/, labelledLight.stderr);
      assert.doesNotMatch(labelledLight.stderr, /dataset digest/, labelledLight.stderr);
    } finally {
      fs.rmSync(built.dir, { recursive: true, force: true });
    }
  });

  it('the banner and print-config follow the live mode and page kind', () => {
    const main = fs.readFileSync(path.join(miner, 'src/sheark_miner.c'), 'utf8');
    const banner = main.slice(main.lastIndexOf('printf("ShearK-Miner %s (ShearHash-v3'));
    assert.match(banner, /ShearHash-v3 %s/);
    assert.match(banner, /shear_hash_full_mode\(\) \? "full" : "light"/);
    const cfg = main.slice(main.indexOf('static void print_config'));
    assert.match(cfg, /shear_pages_are_huge/);
    assert.doesNotMatch(cfg.slice(0, cfg.indexOf('static int mine_once')), /shear_hash_huge_pages\(\)/);
  });
});
