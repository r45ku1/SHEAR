// The honest spend the wallet prover test proves (wallet/test/qr_prover_test.dart): two notes of a
// throwaway dev-kit wallet in a tree others mined into, 2 in and 2 out, built with the shared
// builder kit. Run: node crypto/vectors/qr_prover_spend.mjs (writes qr_prover_spend.json beside it).
// Every run makes new throwaway keys; the test does not depend on which.
import { writeFileSync, mkdirSync } from 'node:fs';
const root = new URL('../..', import.meta.url).pathname.replace(/\/$/, ''), out = new URL('.', import.meta.url).pathname;
const { NoteTree } = await import(root + '/crypto/qr/tree.js');
const k = await import(root + '/crypto/qr/dev_kit.js');
const x = await import(root + '/crypto/qr/spend_export.js');
const p = await import(root + '/crypto/qr/params.js');
mkdirSync(out, { recursive: true });
const SHE = p.RHO_PER_SHE, BOOK = p.QR_REGTEST_BOOK;
const tree = new NoteTree();
const alice = k.walletKeys(), bob = k.walletKeys();
const held = [];
for (let h = 0n; h < 21n; h++) {
  const mine = h === 4n || h === 17n;
  const { note, cm } = k.honestClaimedNote({ keys: mine ? alice : bob, value: 30n * SHE + h });
  const index = tree.append(cm);
  if (mine) held.push({ keys: alice, note, index });
}
const made = {};
try {
  const { tx, witness } = k.honestQTx({ tree, inputs: held, fee: 100n, outputs: [{ addr: bob.address(1).addr, value: 5n * SHE }, { addr: alice.address(2).addr, value: 55n * SHE + 21n - 100n }] });
  made.spend = x.spendCircuitInputs(tx, witness, BOOK);
} catch (e) { console.log('spend build:', String(e.message).slice(0, 200)); }
for (const [name, v] of Object.entries(made)) { writeFileSync(`${out}/qr_prover_${name}.json`, JSON.stringify(v)); console.log(name, JSON.stringify(v).length, 'bytes'); }
