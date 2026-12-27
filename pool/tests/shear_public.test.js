// Public pool pages. They must not ask for an address or send a view key.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const repo = join(dirname(fileURLToPath(import.meta.url)), '../..');
const read = (rel) => readFileSync(join(repo, rel), 'utf8');

test('the miner page does not ask for an address or send a view key', () => {
  const miner = read('pool/public/miner.html');
  assert.equal(miner.includes('mining address'), false);
  assert.equal(miner.includes('x-shear-view'), false);
  assert.equal(miner.includes('#k='), false);
});

test('the explorer intro tells the reader to offer a payment code, never an address', () => {
  const explorer = read('pool/public/explorer.html');
  const intro = explorer.slice(explorer.indexOf('<h1>Shear explorer</h1>'), explorer.indexOf('id="live-pulse"'));
  assert.match(intro, /Offer your payment code/);
  assert.doesNotMatch(intro, /address/i);
});
