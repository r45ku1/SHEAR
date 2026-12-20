// Shear Sentinel and ShearK-Miner refuse to start without their native modules
// (sentinel/src/natives.js): the ShearHash library, and the HQC library every link's key
// exchange needs. A program without one says so at its start, not at its first connection.
import test from 'node:test';
import assert from 'node:assert/strict';
import { nativesMissing } from '../src/natives.js';
import { hqcAvailable } from '../../crypto/qr/hqc.js';

test('a missing native module is named at the start; with both there is nothing to say', () => {
  assert.equal(hqcAvailable(), true, 'the HQC library is built in this tree');
  assert.equal(nativesMissing(), null);
  assert.match(nativesMissing({ hashKind: '', hqcOk: true }), /ShearHash library \(shearhash\.node\) is missing/);
  assert.match(nativesMissing({ hashKind: 'miner', hqcOk: true }), /ShearHash library \(shearhash\.node\) is missing/);
  assert.match(nativesMissing({ hashKind: 'native', hqcOk: false }), /HQC library \(shearhqc\.node\) is missing/);
});
