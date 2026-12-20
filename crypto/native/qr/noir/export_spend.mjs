// Writes the spend circuit's input file for one honest transaction from the shared builder kit.
// usage: node export_spend.mjs <out Prover.toml> [one|two] [attack]
//   one|two: how many real inputs (the other is a dummy). Default two.
//   attack: one of balance|membership|nullifier|output_commit breaks that part of the witness
//           (an attack input file: the prover must refuse it).
import { writeFileSync } from 'node:fs';
import { NoteTree } from '../../../qr/tree.js';
import { walletKeys, honestClaimedNote, honestQTx, attackWitness } from '../../../qr/dev_kit.js';
import { spendCircuitInputs, toProverToml } from '../../../qr/spend_export.js';
import { QR_REGTEST_BOOK } from '../../../qr/params.js';

const [out, shape = 'two', attack = ''] = process.argv.slice(2);
if (!out) throw new Error('usage: export_spend.mjs <out> [one|two] [attack]');
const tree = new NoteTree();
const alice = walletKeys();
const bob = walletKeys();
const held = [];
for (let h = 0n; h < 37n; h++) {
  const mine = h === 11n || h === 30n;
  const { note, cm } = honestClaimedNote({ keys: mine ? alice : bob, value: 5_000_000_000n + h });
  const index = tree.append(cm);
  if (mine) held.push({ keys: alice, note, index });
}
const inputs = shape === 'one' ? held.slice(0, 1) : held;
const total = inputs.reduce((s, x) => s + x.note.value, 0n);
const fee = 1000n;
const { tx, witness } = honestQTx({
  tree,
  inputs,
  outputs: [{ addr: bob.address(3).addr, value: 1_234_567_890n }, { addr: alice.address(1).addr, value: total - 1_234_567_890n - fee }],
  fee,
});
const flip = (b) => { const c = Buffer.from(b); c[0] ^= 1; return c; };
const broken = {
  '': witness,
  balance: () => attackWitness(witness, 'outputs', 0, 'value', (v) => v + 1n),
  membership: () => attackWitness(witness, 'inputs', 0, 'siblings', (s) => [flip(s[0]), ...s.slice(1)]),
  nullifier: () => attackWitness(witness, 'inputs', 0, 'rho', flip),
  output_commit: () => attackWitness(witness, 'outputs', 1, 'r', flip),
}[attack];
if (broken === undefined) throw new Error(`unknown attack ${attack}`);
const circuitInputs = spendCircuitInputs(tx, typeof broken === 'function' ? broken() : broken, QR_REGTEST_BOOK);
// A .json name gives the same inputs as JSON (the Binius64 circuit reads that form).
writeFileSync(out, out.endsWith('.json') ? JSON.stringify(circuitInputs) : toProverToml(circuitInputs));
console.log(`wrote ${out} shape=${shape} attack=${attack || 'none'}`);
