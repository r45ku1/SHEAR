/**
 * R11. CI test roots may not grow a stand-in proof of work.
 * The pinned counts live in tests/real_data_standin_debt.json. A new file,
 * a higher count, or a stale row fails.
 *
 * The scratch cases below build the stand-in names at runtime. This file's
 * own source must stay free of them, or the live scan faults itself.
 */
import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { guardFaults } from './real_data_standin_guard.mjs';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const debtPath = path.join(root, 'tests', 'real_data_standin_debt.json');

function loadDebt() {
  return JSON.parse(fs.readFileSync(debtPath, 'utf8'));
}

function withTree(files, fn) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'shear-standin-guard-'));
  try {
    for (const [rel, src] of Object.entries(files)) {
      const abs = path.join(dir, rel);
      fs.mkdirSync(path.dirname(abs), { recursive: true });
      fs.writeFileSync(abs, src);
    }
    return fn(dir);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
}

const BLOCK = 'trust' + 'BlockHash';
const EASY = 'easy' + 'Pow';
const POW = 'trusted' + 'PowHash';
const STAND = 'stand' + 'InHash';
const SKIP = 'skip' + 'SharePow';

describe('real-data fixture guard', () => {
  it('the live tree matches the pinned stand-in debt', () => {
    const faults = guardFaults(root, loadDebt());
    assert.deepEqual(faults, [], faults.join('\n'));
  });

  it('a scratch file that names a stand-in fails, and a comment does not', () => {
    const rel = 'node/tests/fresh_standin.js';
    const named = withTree({
      [rel]: `export const skip = { ${BLOCK}: true };\n`,
    }, (dir) => guardFaults(dir, {}));
    assert.ok(named.some((f) => f.startsWith(rel)), named.join('\n'));

    const commented = withTree({
      'node/tests/note.js': `// ${BLOCK}\nexport const x = 1;\n`,
    }, (dir) => guardFaults(dir, {}));
    assert.deepEqual(commented, []);

    const clean = withTree({
      'tests/test_clean.js': 'export const x = 1;\n',
    }, (dir) => guardFaults(dir, {}));
    assert.deepEqual(clean, []);
  });

  it('a debt row fails when the count moves or the stand-in is gone', () => {
    const rel = 'node/tests/debt.js';
    const debt = { [rel]: { why: 'pinned for the scratch tree', [BLOCK]: 1 } };
    const over = withTree({
      [rel]: `${BLOCK};\n${BLOCK};\n`,
    }, (dir) => guardFaults(dir, debt));
    assert.ok(over.some((f) => f.includes('2 in the tree, debt says 1')), over.join('\n'));

    const gone = withTree({
      [rel]: 'export const x = 1;\n',
    }, (dir) => guardFaults(dir, debt));
    assert.ok(gone.some((f) => f.includes('0 in the tree, debt says 1')), gone.join('\n'));

    const match = withTree({
      [rel]: `export function ${EASY}() { return 1; }\n`,
    }, (dir) => guardFaults(dir, {
      [rel]: { why: 'one factory', [EASY]: 1 },
    }));
    assert.deepEqual(match, []);
  });

  it('a string hides nothing: the name in quotes still counts', () => {
    const rel = 'tests/quoted.js';
    const faults = withTree({
      [rel]: `export const s = '${BLOCK}';\n`,
    }, (dir) => guardFaults(dir, {}));
    assert.ok(faults.some((f) => f.startsWith(rel)), faults.join('\n'));
  });

  it('a pre-supplied header hash and its factory fail closed', () => {
    const cryptoRel = 'crypto/fresh.test.js';
    const named = withTree({
      [cryptoRel]: `export const h = { ${POW}: 1 };\n`,
    }, (dir) => guardFaults(dir, {}));
    assert.ok(named.some((f) => f.startsWith(cryptoRel)), named.join('\n'));

    const cryptoDebt = { [cryptoRel]: { why: 'pinned for the scratch tree', [POW]: 1 } };
    const over = withTree({
      [cryptoRel]: `${POW};\n${POW};\n`,
    }, (dir) => guardFaults(dir, cryptoDebt));
    assert.ok(over.some((f) => f.includes(`${POW}: 2 in the tree, debt says 1`)), over.join('\n'));

    const walletRel = 'wallet/test/fixtures/fresh.mjs';
    const factory = withTree({
      [walletRel]: `export function ${STAND}() { return 1; }\n`,
    }, (dir) => guardFaults(dir, {}));
    assert.ok(factory.some((f) => f.startsWith(walletRel)), factory.join('\n'));

    const walletDebt = { [walletRel]: { why: 'pinned for the scratch tree', [STAND]: 1 } };
    const factoryOver = withTree({
      [walletRel]: `${STAND}();\n${STAND}();\n`,
    }, (dir) => guardFaults(dir, walletDebt));
    assert.ok(factoryOver.some((f) => f.includes(`${STAND}: 2 in the tree, debt says 1`)), factoryOver.join('\n'));

    const poolRel = 'pool/tests/fresh.js';
    const skipped = withTree({
      [poolRel]: `export const o = { ${SKIP}: true };\n`,
    }, (dir) => guardFaults(dir, {}));
    assert.ok(skipped.some((f) => f.startsWith(poolRel)), skipped.join('\n'));
  });

  it('a colocated helper is scanned, and a production module a test imports is not', () => {
    const helper = 'node/tests/helper.js';
    const viaHelper = withTree({
      'node/tests/test_a.js': 'import \'./helper.js\';\n',
      [helper]: `export const h = { ${POW}: 1 };\n`,
    }, (dir) => guardFaults(dir, {}));
    assert.ok(viaHelper.some((f) => f.startsWith(helper)), viaHelper.join('\n'));

    const outside = withTree({
      'crypto/fresh.test.js': 'import \'../node/src/store.js\';\nexport const x = 1;\n',
      'node/src/store.js': `export const h = { ${POW}: 1 };\n`,
    }, (dir) => guardFaults(dir, {}));
    assert.deepEqual(outside, []);

    const imported = withTree({
      'crypto/fresh.test.js': 'import \'../extra/tests/helper.js\';\n',
      'extra/tests/helper.js': `export function ${STAND}() { return 1; }\n`,
    }, (dir) => guardFaults(dir, {}));
    assert.ok(imported.some((f) => f.startsWith('extra/tests/helper.js')), imported.join('\n'));
  });
});
