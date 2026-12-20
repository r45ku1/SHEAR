// The spend-circuit input exporter: an honest transaction from the shared builder kit becomes the
// input file of the spend circuit (crypto/native/qr/noir). The exported inputs must carry the same
// statement: read back, they satisfy statementHolds, and a broken field does not.
import test from 'node:test';
import assert from 'node:assert/strict';
import { NoteTree, TREE_DEPTH } from './qr/tree.js';
import { walletKeys, honestClaimedNote, honestQTx, attackWitness, publicInputs } from './qr/dev_kit.js';
import { statementHolds } from './qr/tx.js';
import { spendCircuitInputs as exportInputs, readCircuitInputs, toProverToml } from './qr/spend_export.js';
import { QR_REGTEST_BOOK as BOOK } from './qr/params.js';

const spendCircuitInputs = (tx, witness) => exportInputs(tx, witness, BOOK);

function scene({ spendTwo = true } = {}) {
  const tree = new NoteTree();
  const alice = walletKeys(Buffer.alloc(32, 7));
  const bob = walletKeys(Buffer.alloc(32, 9));
  const held = [];
  for (let h = 0n; h < 5n; h++) {
    const who = h === 1n || h === 3n ? alice : bob;
    const { note, cm } = honestClaimedNote({ keys: who, value: 1000n + h });
    const index = tree.append(cm);
    if (who === alice) held.push({ keys: alice, note, index });
  }
  const inputs = spendTwo ? held : held.slice(0, 1);
  const total = inputs.reduce((s, x) => s + x.note.value, 0n);
  return honestQTx({
    tree,
    inputs,
    outputs: [{ addr: bob.address(1).addr, value: 700n }, { addr: alice.address(2).addr, value: total - 700n - 3n }],
    fee: 3n,
  });
}

test('exported inputs of an honest 2-in 2-out spend carry the statement', () => {
  const { tx, witness } = scene();
  const inputs = spendCircuitInputs(tx, witness);
  assert.equal(inputs.inputs.length, 2);
  assert.equal(inputs.inputs[0].siblings.length, TREE_DEPTH);
  assert.equal(inputs.inputs[0].index_bits.length, TREE_DEPTH);
  assert.deepEqual(inputs.inputs.map((i) => i.dummy), [false, false]);
  const { pub, wit } = readCircuitInputs(inputs);
  assert.deepEqual(pub, publicInputs(tx, BOOK));
  assert.deepEqual(statementHolds(pub, wit), { ok: true });
});

test('a one-input spend exports its dummy input', () => {
  const { tx, witness } = scene({ spendTwo: false });
  const inputs = spendCircuitInputs(tx, witness);
  assert.deepEqual(inputs.inputs.map((i) => i.dummy), [false, true]);
  assert.equal(inputs.inputs[1].siblings.length, TREE_DEPTH);
  const { pub, wit } = readCircuitInputs(inputs);
  assert.deepEqual(statementHolds(pub, wit), { ok: true });
});

test('attack: exported inputs with a raised output value fail the statement', () => {
  const { tx, witness } = scene();
  const bad = attackWitness(witness, 'outputs', 0, 'value', (v) => v + 1n);
  const { pub, wit } = readCircuitInputs(spendCircuitInputs(tx, bad));
  assert.equal(statementHolds(pub, wit).ok, false);
});

test('the input file names every circuit parameter once', () => {
  const { tx, witness } = scene();
  const toml = toProverToml(spendCircuitInputs(tx, witness));
  for (const key of ['anchor', 'nfs', 'cms', 'rhos', 'fee', 'digest']) {
    assert.equal(toml.split('\n').filter((l) => l.startsWith(`${key} = `)).length, 1, key);
  }
  assert.equal(toml.split('\n').filter((l) => l === '[[inputs]]').length, 2);
  assert.equal(toml.split('\n').filter((l) => l === '[[outputs]]').length, 2);
  assert.match(toml, /^fee = "3"$/m);
});
