/**
 * The shape of the CI workflows, read line by line (no YAML dependency).
 *
 * c2d07e45 replaced the full suite's pending check, its plan step and the
 * header of its shard job with the per-shard toolchain steps. The steps that
 * read ${{ matrix.shard }} then ran inside the pending job, which has no
 * matrix, so `--shard` got an empty value, the job exited 2 and no shard ran.
 * Nothing checked the workflow itself. This file does, and runs both in the
 * full suite and in its own ci-shape workflow, so an edit to full-suite.yml
 * cannot remove the check that would catch it.
 */
import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const dir = path.join(root, '.github/workflows');

/** Top-level jobs of a workflow: name -> its lines. */
function jobsOf(text) {
  const lines = text.split(/\r?\n/);
  const start = lines.findIndex((l) => /^jobs:\s*$/.test(l));
  assert.ok(start >= 0, 'no jobs: block');
  const jobs = new Map();
  let name = null;
  for (const line of lines.slice(start + 1)) {
    if (/^\S/.test(line)) break;
    const head = /^  ([A-Za-z0-9_-]+):\s*$/.exec(line);
    if (head) {
      name = head[1];
      jobs.set(name, []);
    } else if (name) {
      jobs.get(name).push(line);
    }
  }
  return jobs;
}

const workflows = fs.readdirSync(dir).filter((f) => /\.ya?ml$/.test(f)).sort();

describe('CI workflows', () => {
  it('every job that reads matrix values has a strategy matrix', () => {
    const bad = [];
    for (const f of workflows) {
      for (const [job, lines] of jobsOf(fs.readFileSync(path.join(dir, f), 'utf8'))) {
        const body = lines.join('\n');
        if (/\$\{\{\s*matrix\./.test(body) && !/^\s{4}strategy:\s*$/m.test(body)) bad.push(`${f} ${job}`);
        if (/\$\{\{\s*matrix\./.test(body) && !/^\s{6}matrix:/m.test(body)) bad.push(`${f} ${job} (no matrix)`);
      }
    }
    assert.deepEqual(bad, []);
  });

  it('full-suite checks the pending list, plans the shards and runs every shard', () => {
    const jobs = jobsOf(fs.readFileSync(path.join(dir, 'full-suite.yml'), 'utf8'));
    assert.deepEqual([...jobs.keys()], ['pending', 'shard']);
    const pending = jobs.get('pending').join('\n');
    assert.match(pending, /run: node tests\/ci_shard\.js --check\s*$/m);
    assert.match(pending, /- id: plan\n\s+run: echo "shards=\$\(node tests\/ci_shard\.js --count 16\)" >> "\$GITHUB_OUTPUT"/);
    assert.match(pending, /shards: \$\{\{ steps\.plan\.outputs\.shards \}\}/);
    assert.doesNotMatch(pending, /matrix\./);
    const shard = jobs.get('shard').join('\n');
    assert.match(shard, /^\s{4}needs: pending\s*$/m);
    assert.match(shard, /^\s{6}fail-fast: false\s*$/m);
    assert.match(shard, /shard: \$\{\{ fromJSON\(needs\.pending\.outputs\.shards\) \}\}/);
    assert.match(shard, /node tests\/ci_shard\.js --shard \$\{\{ matrix\.shard \}\} --of 16 > shard\.txt/);
    assert.match(shard, /node --test --test-concurrency=1 --test-reporter=tap \$\(cat shard\.txt\)/);
    // A skipped or todo test fails the shard.
    assert.match(shard, /every test must run/);
  });

  // Owner rule of 21 Dec 2026: nothing runs by itself on a hosted CI. Every workflow starts only
  // when someone starts it (workflow_dispatch): no push, pull request, schedule or other event.
  it('every workflow is started by hand only', () => {
    const files = fs.readdirSync(dir).filter((f) => /\.ya?ml$/.test(f));
    assert.ok(files.length >= 10, files.join(' '));
    for (const f of files) {
      const lines = fs.readFileSync(path.join(dir, f), 'utf8').split(/\r?\n/);
      const start = lines.findIndex((l) => /^on:\s*$/.test(l));
      assert.ok(start >= 0, `${f}: no on: block of its own lines`);
      const events = [];
      for (const line of lines.slice(start + 1)) {
        if (/^\S/.test(line)) break;
        const m = /^ {2}([A-Za-z_]+):/.exec(line);
        if (m) events.push(m[1]);
      }
      assert.deepEqual(events, ['workflow_dispatch'], f);
    }
  });

  it('the shape check has its own workflow', () => {
    const text = fs.readFileSync(path.join(dir, 'ci-shape.yml'), 'utf8');
    assert.match(text, /node --test tests\/test_ci_workflows\.js/);
    assert.doesNotMatch(text, /^\s+paths:/m);
  });

  it('the wallet suite builds and runs the R107 release dump proof', () => {
    const yml = fs.readFileSync(path.join(dir, 'wallet-suite.yml'), 'utf8');
    assert.match(yml, /bash tool\/wallet_suite\.sh/);
    assert.match(yml, /shard: \[1,/);
    const suite = fs.readFileSync(path.join(root, 'wallet/tool/wallet_suite.sh'), 'utf8');
    assert.match(suite, /if \[ "\$SHARD" = 1 \]; then\n\s+if ! OUT="\$OUT" bash tool\/release_dump_proof\.sh; then/);
    const proof = fs.readFileSync(path.join(root, 'wallet/tool/release_dump_proof.sh'), 'utf8');
    assert.match(proof, /dart compile exe test\/r107_dump_send_release\.dart/);
    assert.match(proof, /SHEAR_DUMP_SEND="\$dump"/);
    assert.ok(fs.existsSync(path.join(root, 'wallet/test/r107_dump_send_release.dart')));
  });

  it('the wallet suite builds the natives its run files need and names each, so no test of them skips', () => {
    // The suite refuses a file with a skipped test ("every test must run"). The qr_* files skip
    // without the wallet library (SHEAR_QR_WALLET_LIB), and others need the prover
    // (SHEAR_QR_PROVER) and Node.js (SHEAR_LINK_NODE).
    const yml = fs.readFileSync(path.join(dir, 'wallet-suite.yml'), 'utf8');
    const excluded = new Set(fs.readFileSync(path.join(root, 'wallet/test/suite_exclude.txt'), 'utf8').split('\n')
      .map((l) => l.trim()).filter((l) => l && !l.startsWith('#')).map((l) => l.split(' ')[0]));
    const needed = new Set();
    for (const f of fs.readdirSync(path.join(root, 'wallet/test')).filter((n) => n.endsWith('_test.dart'))) {
      if (excluded.has(`test/${f}`)) continue;
      const text = fs.readFileSync(path.join(root, 'wallet/test', f), 'utf8');
      for (const m of text.matchAll(/Platform\.environment\['(SHEAR_QR_WALLET_LIB|SHEAR_QR_PROVER|SHEAR_LINK_NODE)'\]/g)) needed.add(m[1]);
    }
    assert.deepEqual([...needed].sort(), ['SHEAR_LINK_NODE', 'SHEAR_QR_PROVER', 'SHEAR_QR_WALLET_LIB']);
    assert.match(yml, /bash crypto\/native\/qr\/build-desktop-natives\.sh/);
    for (const name of needed) assert.match(yml, new RegExp(`echo "${name}=[^"]+" >> "\\$GITHUB_ENV"`), name);
  });
});
