/**
 * R57: a sample of test files that create runtime temps must not leave those
 * entries behind. The private parent is the only directory inspected, so
 * names other processes put in the OS temp dir are not part of the check.
 *
 * The sample includes tests/test_wallet_dispatch_inputs.js, which this branch
 * started cleaning. Red check, not run on this host: delete the file-level
 * after(() => sweepOwnedTemps()) line in that file. pinTree still creates a
 * directory under the parent, nothing removes it, and this guard fails
 * because that directory is still there.
 */
import { after, describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { ownTemp, sweepOwnedTemps } from './support/temp_dirs.js';

after(() => sweepOwnedTemps());

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');

const SAMPLE = [
  'tests/test_wallet_dispatch_inputs.js',
];

function sampleRan(stdout, file) {
  const base = file.replaceAll('\\', '/');
  let points = 0;
  for (const line of String(stdout || '').split(/\r?\n/)) {
    const m = /^(?:not )?ok \d+ - (.+)$/.exec(line);
    if (!m) continue;
    const name = m[1].trim().replaceAll('\\', '/');
    if (name === base || name.endsWith(base)) continue;
    points += 1;
  }
  return points > 0;
}

describe('sampled tests remove the temp entries they create', () => {
  for (const file of SAMPLE) {
    it(`${file} leaves none of its temp entries`, { timeout: 200_000 }, () => {
      const parent = ownTemp(fs.mkdtempSync(path.join(os.tmpdir(), 'shear-r57-guard-')));
      const { NODE_TEST_CONTEXT, ...env } = process.env;
      const res = spawnSync(
        process.execPath,
        ['--test', '--test-concurrency=1', '--test-reporter=tap', file],
        {
          cwd: root,
          encoding: 'utf8',
          timeout: 180_000,
          env: { ...env, TMPDIR: parent, TMP: parent, TEMP: parent },
        },
      );
      const tap = `${res.stdout || ''}`;
      assert.equal(
        sampleRan(tap, file),
        true,
        `${file} ran no tests of its own (status ${res.status}):\n${tap.slice(0, 800)}\n${String(res.stderr || '').slice(0, 400)}`,
      );
      const left = fs.readdirSync(parent);
      assert.deepEqual(left, [], `${file} left ${left.join(', ')} in its temp dir`);
    });
  }
});
