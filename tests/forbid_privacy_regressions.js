import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), '..');
const read = (p) => fs.readFileSync(path.join(root, p), 'utf8');

describe('forbid privacy regressions', () => {
  // The v12 cases of this file read the v12 node, pool and coin modules, which are removed
  // (order C-1123 item 10). The v13 rules have their own tests under crypto/qr_*.test.js.
  it('Dandelion++ is not on the pool frontend', () => {
    for (const rel of ['pool/public/index.html', 'pool/public/explorer.html', 'pool/public/miner.html']) {
      const html = read(rel);
      assert.doesNotMatch(html, /stem\s*:\s*true/);
    }
  });
});
