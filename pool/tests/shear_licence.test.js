// The C-975 record states the HQC licence. It does not claim a phone library is already in this commit.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const repo = join(dirname(fileURLToPath(import.meta.url)), '../..');

test('the pool licence section does not claim the phone library is in this commit', () => {
  const text = readFileSync(join(repo, 'docs/licensing-audit.md'), 'utf8');
  const section = text.slice(text.indexOf('## Pool and ShearK-Miner (C-975)'));
  assert.match(section, /MIT OR Apache-2\.0/);
  assert.match(section, /not linked into this pool process/);
  assert.doesNotMatch(section, /phone build links/);
  assert.match(section, /not in this commit/);
});
