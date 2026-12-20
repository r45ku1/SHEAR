// The wallet core's shared vector is what the chain's own modules make. A rule change that moves
// any of these bytes must write crypto/vectors/qr_wallet_core.json again in the same commit
// (node crypto/vectors/qr_wallet_core.mjs), and then wallet/test/qr_core_vector_test.dart says
// whether the wallet still agrees.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { qrWalletCoreVectors, VECTOR_FILE } from './vectors/qr_wallet_core.mjs';

test('the wallet core vector file is what crypto/qr makes', () => {
  const onDisk = JSON.parse(fs.readFileSync(VECTOR_FILE, 'utf8'));
  assert.deepEqual(onDisk, JSON.parse(JSON.stringify(qrWalletCoreVectors())));
});

test('the vector covers every hash domain of the suite', async () => {
  const src = fs.readFileSync(new URL('./qr/suite.js', import.meta.url), 'utf8');
  const spec = src.slice(src.indexOf('const SPEC = {'), src.indexOf('};', src.indexOf('const SPEC = {')));
  const names = [...spec.matchAll(/^\s+(\w+): \[0x/gm)].map((m) => m[1]);
  const covered = new Set(qrWalletCoreVectors().suite.map((v) => v.name));
  assert.ok(names.length > 30);
  assert.deepEqual(names.filter((n) => !covered.has(n)), []);
});
