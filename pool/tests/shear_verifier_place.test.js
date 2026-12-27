// One rule for where the proof verifier program is found, for the Shear Sentinel node and the pool
// in front of it (sentinel/src/verifier_place.js): a program named in the settings first (the
// pool's SHEAR_QR_VERIFIER), and that one or none; with none named, the one beside the Sentinel
// program (sentinel/bin, where a pack puts it), then the source tree's build. The pool's entry
// (verifierBin) gives what the rule gives for each layout. Nothing is read from the disk: the
// layout is what `exists` says is there. (That the Sentinel's own entry gives the same is tested
// in the node's release, which has the Sentinel program; the pool's tree has the rule alone.)
import test from 'node:test';
import assert from 'node:assert/strict';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import * as boot from '../src/shear_boot.js';
import { findVerifier } from '../../sentinel/src/verifier_place.js';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..', '..');
const EXE = process.platform === 'win32' ? '.exe' : '';
const PACKED = join(ROOT, 'sentinel', 'bin', `shear-qr-binius-spend${EXE}`);
const BUILT = join(ROOT, 'crypto', 'native', 'qr', 'binius-spend', 'target', 'release', `shear-qr-binius-spend${EXE}`);
const NAMED = join(ROOT, 'verifier-named-here', `shear-qr-binius-spend${EXE}`);

test('the pool exports its verifier lookup', () => {
  assert.equal(typeof boot.verifierBin, 'function', 'pool/src/shear_boot.js exports verifierBin');
});

const CASES = [
  ['only the build tree has it', [BUILT], null, BUILT],
  ['only the packed program is there', [PACKED], null, PACKED],
  ['both are there: the packed one', [PACKED, BUILT], null, PACKED],
  ['one is named: that one, before both', [NAMED, PACKED, BUILT], NAMED, NAMED],
  ['one is named and is not there: none, never another', [PACKED, BUILT], NAMED, null],
  ['none is there', [], null, null],
];
for (const [name, present, named, want] of CASES) {
  test(`the pool finds the verifier the one rule gives: ${name}`, () => {
    const exists = (p) => present.includes(p);
    const rule = findVerifier({ named, exists });
    const pool = boot.verifierBin({ env: named === null ? {} : { SHEAR_QR_VERIFIER: named }, exists });
    assert.equal(rule, want, 'the rule');
    assert.equal(pool, want, 'the pool');
  });
}
