// R42/R44. Allocation order, --require-full, the loud light-mode warning,
// and the selftest vector. Mocks only: no dataset build and no mining.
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
const VECTOR = 'e9e9dee13e2240383e0bdfb65ae962f52d9962a2e3bebd7623d418464ceb8cd4';

function build() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'shear-r42-'));
  const out = path.join(dir, 'r42_mode');
  const cc = spawnSync('gcc', [
    '-O2', '-std=c11', '-Wall', '-Wextra', '-Werror',
    `-I${path.join(miner, 'src')}`,
    '-o', out,
    path.join(here, 'r42_mode_main.c'),
  ], { encoding: 'utf8', timeout: 120_000 });
  assert.equal(cc.status, 0, cc.stderr || cc.stdout || String(cc.error));
  return { dir, out };
}

describe('R42/R44 full dataset mode and startup self-check', () => {
  it('allocation order, force-full, fallback text, and the selftest vector', () => {
    const built = build();
    try {
      const run = spawnSync(built.out, [], { encoding: 'utf8', timeout: 30_000 });
      assert.equal(run.status, 0, `${run.stderr || ''}${run.stdout || ''}`);
      for (const line of [
        'ok order 1gb stops',
        'ok order 2mb stops',
        'ok order normal stays full',
        'ok order real failure attempts all',
        'ok light only after real failure',
        'ok fallback is loud',
        'ok fallback names huge pages',
        'ok fallback names memory',
        'ok fallback is not saved',
        'ok next start retries full',
        'ok require-full refuses',
        'ok require-full text',
        'ok selftest vector',
        'ok selftest known digest',
        'ok selftest rejects v1',
        'ok card mode',
        'ok card pages',
        'ok card jit',
        'ok card threads',
        'ok card affinity',
        'ok card dataset timer',
        'ok card selftest',
        'ok min-spec below',
      ]) {
        assert.ok(run.stdout.includes(line), `missing ${line}\n${run.stdout}`);
      }
      assert.ok(run.stdout.includes(VECTOR), run.stdout);
    } finally {
      fs.rmSync(built.dir, { recursive: true, force: true });
    }
  });

  it('the miner asks for full mode, refuses when forced, and checks the vector', () => {
    const hash = fs.readFileSync(path.join(miner, 'src/shear_hash.c'), 'utf8');
    const main = fs.readFileSync(path.join(miner, 'src/sheark_miner.c'), 'utf8');
    const pages = fs.readFileSync(path.join(miner, 'src/dataset_pages.c'), 'utf8');
    const mode = fs.readFileSync(path.join(miner, 'src/dataset_mode.h'), 'utf8');
    const vm = fs.readFileSync(path.join(repo, 'crypto/randomx/src/virtual_memory.c'), 'utf8');
    assert.match(main, /backend_arg = "jit-full"/);
    assert.match(main, /--require-full/);
    assert.match(main, /shear_hash_set_require_full\(1\)/);
    assert.match(main, /if \(br == 2\)/);
    assert.match(main, /Refusing to mine/);
    assert.match(hash, /shear_dataset_page_order/);
    assert.match(hash, /shear_decide_full_mode/);
    assert.match(hash, /SHEAR_LIGHT_FALLBACK_WARNING/);
    assert.match(hash, /SHEAR_REQUIRE_FULL_WARNING/);
    assert.match(hash, /RANDOMX_FLAG_JIT/);
    assert.match(mode, /SHEAR_SELFTEST_VECTOR "e9e9dee13e2240383e0bdfb65ae962f52d9962a2e3bebd7623d418464ceb8cd4"/);
    assert.match(mode, /next start tries full mode/);
    assert.equal(/fopen|fwrite/.test(mode), false);
    assert.match(pages, /MAP_HUGE_1GB/);
    assert.match(pages, /MAP_HUGE_2MB/);
    assert.match(pages, /MEM_LARGE_PAGES/);
    assert.match(pages, /VM_FLAGS_SUPERPAGE_SIZE_2MB/);
    assert.match(vm, /MAP_JIT/);
    assert.match(hash, /flags_jit_light/);
    assert.match(hash, /RANDOMX_FLAG_FULL_MEM/);
  });
});
