// Full-block verification benchmark: writes the prover inputs for a block that fills the 48 MiB
// fresh block size with one kind of transaction, and the list file the binary's `verify-block`
// mode reads. Honest transactions from the shared builder kit, as in circuit.test.mjs.
//
//   node block_bench.mjs <spend|batch8|claim> <folder>
//
// Writes <folder>/<i>.full.json (prover inputs), <folder>/<i>.pub.json (verifier inputs) and
// <folder>/list.json (items: <i>.pub.json with <i>.proof, which the caller proves). Prints the
// block's size, counted with the measured proof sizes, and the time of the rule checks a node
// makes outside the proofs (transaction digests, nullifier set, tree appends).
import { mkdirSync, writeFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { NoteTree } from '../../../qr/tree.js';
import { blockBytes } from '../../../qr/ledger.js';
import { publicInputs } from '../../../qr/tx.js';
import { batchPublicInputs } from '../../../qr/batch.js';
import { claimPublicInputs, claimLeaf } from '../../../qr/dins.js';
import { spendCircuitInputs, batchCircuitInputs, claimCircuitInputs } from '../../../qr/spend_export.js';
import { walletKeys, honestClaimedNote, honestShare, honestQTx, honestQBatch, honestQClaim, referenceProofBytes } from '../../../qr/dev_kit.js';
import { QR_REGTEST_BOOK as BOOK, RHO_PER_SHE, MAX_FRESH_BLOCK_BYTES } from '../../../qr/params.js';

const [kind, folder] = process.argv.slice(2);
if (!['spend', 'batch8', 'claim'].includes(kind) || !folder) throw new Error('usage: block_bench.mjs <spend|batch8|claim> <folder>');
const dir = resolve(folder);
mkdirSync(dir, { recursive: true });
const alice = walletKeys();
const bob = walletKeys();
const tree = new NoteTree();
const claimTree = new NoteTree();
const pay = (coin) => ({
  inputs: [coin], fee: 1000n,
  outputs: [{ addr: bob.address(3).addr, value: 7n * RHO_PER_SHE }, { addr: alice.address(1).addr, value: coin.note.value - 7n * RHO_PER_SHE - 1000n }],
});

// One transaction of the kind, with the tree leaves it needs made first.
const make = {
  spend(coins) {
    const { tx, witness } = honestQTx({ tree, ...pay(coins[0]) });
    return { tx, full: spendCircuitInputs(tx, witness, BOOK), pub: spendCircuitInputs(tx, null, BOOK), spends: 1 };
  },
  batch8(coins) {
    const { batch, witnesses } = honestQBatch({ tree, spends: coins.map(pay) });
    return { tx: batch, full: batchCircuitInputs(batch, witnesses, BOOK), pub: batchCircuitInputs(batch, null, BOOK), spends: 8 };
  },
  claim(shares) {
    const { tx, witness } = honestQClaim({ claimTree, shares, addr: alice.address(0).addr, fee: 1000n });
    return { tx, full: claimCircuitInputs(tx, witness, BOOK), pub: claimCircuitInputs(tx, null, BOOK), spends: 0 };
  },
};
const need = { spend: 1, batch8: 8, claim: 8 }[kind];

// Enough leaves for a full block (a transaction is over 350 kB, so 48 MiB holds under 144).
const leaves = [];
for (let k = 0; k < 144 * need; k++) {
  if (kind === 'claim') {
    const { share, credit } = honestShare({ keys: alice, amount: 2n * RHO_PER_SHE + BigInt(k) });
    leaves.push({ share, index: claimTree.append(claimLeaf(credit.commitment, credit.amount)) });
  } else {
    const { note, cm } = honestClaimedNote({ keys: alice, value: 30n * RHO_PER_SHE + BigInt(k) });
    leaves.push({ keys: alice, note, index: tree.append(cm) });
  }
}

const made = [];
for (;;) {
  const next = make[kind](leaves.splice(0, need));
  if (blockBytes([...made.map((m) => m.tx), next.tx], referenceProofBytes) > MAX_FRESH_BLOCK_BYTES) break;
  made.push(next);
}
const txs = made.map((m) => m.tx);
const bytes = blockBytes(txs, referenceProofBytes);
made.forEach((m, i) => {
  writeFileSync(join(dir, `${i}.full.json`), JSON.stringify(m.full));
  writeFileSync(join(dir, `${i}.pub.json`), JSON.stringify(m.pub));
});
writeFileSync(join(dir, 'list.json'), JSON.stringify({ items: made.map((m, i) => ({ inputs: join(dir, `${i}.pub.json`), proof: join(dir, `${i}.proof`) })) }));

// The rule checks outside the proofs: every digest, the nullifiers against a spent set, the new
// leaves appended to the note tree.
const t = process.hrtime.bigint();
const seen = new Set();
const out = new NoteTree();
for (const tx of txs) {
  const pubs = kind === 'spend' ? [publicInputs(tx, BOOK)] : kind === 'batch8' ? batchPublicInputs(tx, BOOK).spends : [claimPublicInputs(tx, BOOK)];
  for (const pub of pubs) {
    for (const nf of pub.nfs) {
      const k = nf.toString('hex');
      if (seen.has(k)) throw new Error('nullifier repeat');
      seen.add(k);
    }
    for (const cm of pub.cms ?? [pub.cm]) out.append(cm);
  }
}
out.rootAt();
const ruleMs = Number(process.hrtime.bigint() - t) / 1e6;
const proofBytes = referenceProofBytes(txs[0].proof, kind === 'batch8' ? 8 : undefined);
console.log(`BLOCK kind=${kind} txs=${txs.length} spends=${made.reduce((n, m) => n + m.spends, 0)} bytes=${bytes} of=${MAX_FRESH_BLOCK_BYTES} proof_bytes_each=${proofBytes} rule_checks_ms=${ruleMs.toFixed(1)}`);
