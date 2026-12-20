/**
 * R143. Site and node text say stake claim and locked return.
 * Wallet screens are not part of this test.
 */
import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
const files = [
  'site/docs/content.js',
  'site/governance.html',
];

const banned = [
  /Reserve rewards/,
  /Reserve reward/,
  /lock issuance rate/,
  /coinbase-minted reward/,
  /previous-epoch rewards/,
];

describe('R143 reserve wording', () => {
  for (const rel of files) {
    it(`${rel} says stake claim and locked return`, () => {
      const text = fs.readFileSync(path.join(root, rel), 'utf8');
      assert.match(text, /stake claim/, `${rel} never says stake claim`);
      assert.match(text, /locked return/, `${rel} never says locked return`);
      for (const old of banned) {
        assert.doesNotMatch(text, old, `${rel} still has ${old}`);
      }
    });
  }

  it('the docs parse', () => {
    for (const rel of ['site/docs/content.js']) {
      const got = spawnSync(process.execPath, ['--check', path.join(root, rel)], { encoding: 'utf8', timeout: 60000 });
      assert.equal(got.status, 0, got.stderr || got.stdout);
    }
  });

  it('the docs follow the paper on period, late locks, and the withdraw levy', () => {
    const text = fs.readFileSync(path.join(root, 'site/docs/content.js'), 'utf8');
    // Whitepaper 3.2 and the v12 head: each full period is paid by its own stake claim.
    assert.match(text, /Each full period\\?'s locked return is claimed with its stake claim/);
    assert.doesNotMatch(text, /for the full epoch/);
    assert.doesNotMatch(text, /and may vote/);
    assert.doesNotMatch(text, /Withdraw is not levied/);
  });

  it('the part period a lock arrives in is paid inside the withdraw', () => {
    // Whitepaper 3.2 (The Reserve) and specs/law.md Withdraw: the arrival part is paid once, pro rata.
    const text = fs.readFileSync(path.join(root, 'site/docs/content.js'), 'utf8');
    assert.match(text, /returns the locked principal plus the part-period locked return from the lock block to the first period/);
  });

  it('a cutoff lock first votes in the next epoch', () => {
    const text = fs.readFileSync(path.join(root, 'site/docs/content.js'), 'utf8');
    assert.match(text, /first vote in the next epoch/);
    assert.doesNotMatch(text, /do not vote/);
  });
});
