#!/usr/bin/env node
// Quick R55 pack-check. Does not build ShearK-Miner.
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const repo = path.join(path.dirname(fileURLToPath(import.meta.url)), '..', '..');
const scratch = path.join(repo, 'scratch', 'r55-pack-deps');
fs.rmSync(scratch, { recursive: true, force: true });
fs.mkdirSync(scratch, { recursive: true });
if (scratch === '/tmp' || scratch.startsWith('/tmp/')) {
  console.error(`refusing ${scratch}`);
  process.exit(1);
}
const r = spawnSync('python3', ['sheark-miner/tests/pack_deps.py'], {
  cwd: repo,
  encoding: 'utf8',
  timeout: 180_000,
  env: { ...process.env, TMPDIR: scratch },
});
if (r.stdout) process.stdout.write(r.stdout);
if (r.stderr) process.stderr.write(r.stderr);
process.exit(r.status === null ? 1 : r.status);
