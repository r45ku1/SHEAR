// One confirmation rule, said one way (security audit #10, "confirm-policy self-contradiction
// 9 vs 6"). A coin is Spendable at nine confirmations (wallet/lib/shear_ledger.dart
// spendableConfirmations), and the public pages say nine. No line of the wallet's source, its
// README, the repo README or the public site names six as a count of confirmations.
import test from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..');
const tracked = (...specs) => execFileSync('git', ['ls-files', '--', ...specs], { cwd: ROOT, encoding: 'utf8', timeout: 30_000 }).split('\n').filter(Boolean);
// (Six as a day of a month, "6 Dec 2026", is no count.)
const MONTH = '(?!\\s+(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)\\b)';
const SIX = new RegExp(`\\b(six|6)\\b${MONTH}[^.\\n]{0,30}confirm|confirm[a-z]*[^.\\n]{0,30}\\b(six|6)\\b${MONTH}|pending even past (six|6)\\b`, 'i');

test('the wallet holds a coin back until nine confirmations', () => {
  const ledger = readFileSync(join(ROOT, 'wallet/lib/shear_ledger.dart'), 'utf8');
  assert.match(ledger, /^ {2}static const spendableConfirmations = 9;$/m);
  assert.match(ledger, /^ {2}static const continuumConfirmations = 9;$/m);
});

test('no wallet source, README or public page names six confirmations', () => {
  const files = tracked('wallet/lib/*.dart', 'wallet/README.md', 'README.md', 'site/*.html', 'site/**/*.html', 'site/docs/content.js', 'site/**/*.md')
    .filter((f) => !f.includes('.min.'));
  assert.ok(files.length > 50, `${files.length} files`);
  const hits = [];
  for (const f of files) {
    readFileSync(join(ROOT, f), 'utf8').split('\n').forEach((line, i) => {
      if (SIX.test(line)) hits.push(`${f}:${i + 1}: ${line.trim()}`);
    });
  }
  assert.deepEqual(hits, []);
  // The check finds what it is for.
  assert.ok(SIX.test('Six confirmations is the floor') && SIX.test('stays pending even past 6.') && !SIX.test('9 confirmations (owner card, 6 Dec 2026)'));
});
