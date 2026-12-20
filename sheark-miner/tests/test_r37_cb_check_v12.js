// R37: the ShearK-Miner coinbase check (sheark-miner/src/cb_check.c) gives
// the verdict the shared vector names for every job, the same verdict the JS
// reference check gives (pool/tests/test_job_witness_vector_v12.js). Built
// with the address and undefined-behaviour sanitizers: the reader takes
// text from a pool, so a stray read fails the case. No dataset, no mining.
import { describe, it, after } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const miner = path.join(here, '..');
const repo = path.join(miner, '..');
const vector = JSON.parse(fs.readFileSync(path.join(repo, 'crypto', 'vectors', 'job_witness_v1.json'), 'utf8'));

let built = null;

function build() {
  if (built) return built;
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'shear-r37-cb-'));
  const out = path.join(dir, 'r37_cb_check');
  const cc = spawnSync('gcc', [
    '-O1', '-g', '-std=gnu11', '-Wall', '-Wextra', '-Werror',
    '-fsanitize=address,undefined', '-fno-sanitize-recover=all',
    `-I${path.join(miner, 'src')}`,
    path.join(here, 'r37_cb_check_main.c'),
    path.join(miner, 'src', 'cb_check.c'),
    path.join(miner, 'src', 'sha256.c'),
    '-o', out,
  ], { encoding: 'utf8', timeout: 180_000 });
  assert.equal(cc.status, 0, `compile: ${cc.stderr || cc.stdout || cc.error}`);
  built = { dir, out };
  return built;
}

after(() => {
  if (built) fs.rmSync(built.dir, { recursive: true, force: true });
});

const orDash = (v) => (v == null ? '-' : String(v));

/** The case as the test main reads it. The body is written as its exact bytes. */
function caseFile(dir, i, c) {
  const w = c.witness && typeof c.witness === 'object' ? c.witness : {};
  const branch = Array.isArray(w.branch) ? w.branch : null;
  const body = typeof w.body === 'string' ? Buffer.from(w.body, 'utf8') : null;
  const head = [
    `solo ${c.solo ? 1 : 0}`,
    `dest20 ${orDash(c.dest20)}`,
    `note ${orDash(c.noteCommit)}`,
    `cert ${orDash(c.cert)}`,
    `header ${c.header}`,
    `core ${typeof w.core === 'string' ? w.core : '-'}`,
    `branch ${branch ? branch.length : '-'}`,
    ...(branch || []),
    `body ${body ? body.length : '-'}`,
    '',
  ].join('\n');
  const file = path.join(dir, `case-${i}.txt`);
  fs.writeFileSync(file, Buffer.concat([Buffer.from(head, 'utf8'), body || Buffer.alloc(0)]));
  return file;
}

describe('R37 the miner checks a job\'s coinbase as the vector says', () => {
  it('compiles clean with -Wall -Wextra -Werror under the sanitizers', () => {
    build();
  });

  vector.cases.forEach((c, i) => {
    it(`${c.expect}: ${c.name}`, () => {
      const { dir, out } = build();
      const run = spawnSync(out, [caseFile(dir, i, c)], { encoding: 'utf8', timeout: 60_000 });
      assert.equal(run.status, 0, `exit ${run.status}\n${run.stdout}${run.stderr}`);
      assert.equal(run.stdout.trim(), c.expect, run.stderr);
    });
  });
});
