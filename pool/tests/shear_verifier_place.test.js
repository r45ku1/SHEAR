// One rule for where the proof verifier program is found, for the Shear Sentinel node and the pool
// in front of it: a program named in the settings first (the Sentinel's --verifier, the pool's
// SHEAR_QR_VERIFIER), and that one or none; with none named, the one beside the Sentinel program
// (sentinel/bin, where a pack puts it), then the source tree's build. Each is asked by its own entry
// (the Sentinel's verifierOf, the pool's verifierBin) for the same tree layout, and both must give
// the same path. Nothing is read from the disk: the layout is what `exists` says is there.
import test from 'node:test';
import assert from 'node:assert/strict';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import * as boot from '../src/shear_boot.js';
import * as sentinel from '../../sentinel/src/sentinel.js';
import { sentinelConfig } from '../../sentinel/src/config.js';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..', '..');
const EXE = process.platform === 'win32' ? '.exe' : '';
const PACKED = join(ROOT, 'sentinel', 'bin', `shear-qr-binius-spend${EXE}`);
const BUILT = join(ROOT, 'crypto', 'native', 'qr', 'binius-spend', 'target', 'release', `shear-qr-binius-spend${EXE}`);
const NAMED = join(ROOT, 'verifier-named-here', `shear-qr-binius-spend${EXE}`);
const GENESIS = '2026-12-20T00:00:00Z';

test('the pool and the Sentinel each export their verifier lookup', () => {
  assert.equal(typeof boot.verifierBin, 'function', 'pool/src/shear_boot.js exports verifierBin');
  assert.equal(typeof sentinel.verifierOf, 'function', 'sentinel/src/sentinel.js exports verifierOf');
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
  test(`the Sentinel and the pool find the same verifier: ${name}`, () => {
    const exists = (p) => present.includes(p);
    const args = ['--network', 'regtest', '--regtest-genesis', GENESIS, ...(named === null ? [] : ['--verifier', named])];
    const node = sentinel.verifierOf(sentinelConfig(args, { env: {} }), exists);
    const pool = boot.verifierBin({ env: named === null ? {} : { SHEAR_QR_VERIFIER: named }, exists });
    assert.equal(node, want, 'the Sentinel');
    assert.equal(pool, want, 'the pool');
  });
}
