// The anchor path vector is what the chain's own tree makes. A rule change that moves any of
// these bytes must write crypto/vectors/qr_tree_anchor.json again in the same commit
// (node crypto/vectors/qr_tree_anchor.mjs), and then wallet/test/qr_tree_anchor_test.dart says
// whether the wallet still agrees.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { qrTreeAnchorVectors } from './vectors/qr_tree_anchor.mjs';
import { pathRoot } from './qr/tree.js';

test('the anchor path vector file is what crypto/qr makes', () => {
  const onDisk = JSON.parse(fs.readFileSync(new URL('./vectors/qr_tree_anchor.json', import.meta.url), 'utf8'));
  assert.deepEqual(onDisk, JSON.parse(JSON.stringify(qrTreeAnchorVectors())));
});

test('every path in the vector leads from its leaf to its root', () => {
  const v = qrTreeAnchorVectors();
  const bytes = (s) => Buffer.from(s, 'hex');
  assert.equal(v.cases.length, 60);
  for (const c of v.cases) {
    assert.ok(pathRoot(bytes(v.leaves[c.index]), c.index, c.siblings.map(bytes)).equals(bytes(c.root)), `leaf ${c.index} at ${c.size}`);
  }
});
