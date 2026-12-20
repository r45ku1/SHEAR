import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';
import { hostAddressLines } from './host_addresses.js';
const root = path.join(path.dirname(fileURLToPath(import.meta.url)), '..');

function walk(dir, acc = []) {
  for (const ent of fs.readdirSync(dir, { withFileTypes: true })) {
    if (ent.name === 'node_modules' || ent.name === '.git' || ent.name === 'build'
      || ent.name === 'dist' || ent.name === '.dart_tool' || ent.name === 'target') continue;
    const p = path.join(dir, ent.name);
    if (ent.isDirectory()) walk(p, acc);
    else acc.push(p);
  }
  return acc;
}

describe('no operator secrets in the public tree', () => {
  it('never ships the operator admin hostname', () => {
    const files = walk(root);
    const hits = [];
    for (const f of files) {
      const rel = path.relative(root, f);
      if (rel.includes('test_no_operator_secrets')) continue;
      if (rel.includes('test_admin_wallet')) continue;
      if (rel === '.gitignore') continue;
      let text;
      try {
        text = fs.readFileSync(f, 'utf8');
      } catch {
        continue;
      }
      if (/kyrusfables/i.test(text)) hits.push(rel);
    }
    assert.deepEqual(hits, [], `operator hostname leaked: ${hits.join(', ')}`);
  });

});
