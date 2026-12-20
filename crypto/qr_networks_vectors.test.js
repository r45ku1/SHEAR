// The networks vector (crypto/vectors/qr_networks.json) says what crypto/qr and Sentinel say now.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { VECTOR_FILE, qrNetworksVectors } from './vectors/qr_networks.mjs';

test('the file is what the chain library and Sentinel give', () => {
  assert.deepEqual(JSON.parse(fs.readFileSync(VECTOR_FILE, 'utf8')), qrNetworksVectors());
});
