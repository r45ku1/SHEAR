// A picture of the miner window shows the worker name. The readme says so.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

test('the readme says a picture of the window shows the worker name', () => {
  const text = readFileSync(fileURLToPath(new URL('../pack/quill/README.txt', import.meta.url)), 'utf8');
  assert.match(text, /A picture of the window shows the worker name\./);
});
