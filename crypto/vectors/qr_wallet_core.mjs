// The shared vector of the wallet core on the new chain (docs/qr/QR-DESIGN.md, sections 3, 4 and
// 25): the hash suite, wallet keys, notes, nullifiers, claim keys and the note tree, made by the
// chain's own modules. crypto/qr_wallet_core_vectors.test.js checks that qr_wallet_core.json is
// what this makes; wallet/test/qr_core_vector_test.dart checks the wallet makes the same bytes.
// Run it to write the file again after a rule change: node crypto/vectors/qr_wallet_core.mjs
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { H, domainByte } from '../qr/suite.js';
import { spendSecret, nullifierKey, diversifier, ownerTag, noteCommit, nullifier, outputRho } from '../qr/note.js';
import { claimKeySecret, claimKeyTag, shareCommit, claimLeaf, claimNullifier, claimOutputRho, CLAIM_SLOTS } from '../qr/dins.js';
import { NoteTree, emptyRoot, generationOf, TREE_DEPTH } from '../qr/tree.js';
import { SHE_ASSET, assetTag } from '../qr/params.js';

const hex = (b) => Buffer.from(b).toString('hex');
// Deterministic input bytes: byte i of a run is (seed + 7 i) mod 256.
const run = (n, seed) => Buffer.from(Array.from({ length: n }, (_, i) => (seed + 7 * i) & 0xff));

// Every domain with a fixed input length, and the variable-length ones at a few lengths.
const FIXED = {
  sk: 32, nk: 48, div: 36, addr: 96, cm: 184, nf: 96, rho: 97, node: 96, emptyLeaf: 0, ct: 4873,
  tx: 396, dummy: 97, lockCm: 136, lockRho: 97, lockTx: 1118, claimKey: 52, claimTag: 48,
  shareCm: 80, claimLeaf: 56, claimNf: 80, claimRho: 1248, claimTx: 1452, bodyNode: 96, body: 560,
  header: 128, lockLeaf: 112, lockNf: 96, rsvRho: 97, rsvTx: 455, ballotTag: 104, coinbase: 99,
  dag: 96, dagNode: 96, proofNode: 96, noteKey: 6802, deliverX: 36, deliverH: 36, payFp: 2370,
  genesisRho: 2370, genesisR: 2370, genesisEph: 2370, genesisM: 2370, genesisSalt: 2370,
  ballotTag2: 104, lockBlind: 96, tokenFp: 61, creatorSum: 32, creatorKey: 32, creatorStretch: 52,
};
const VARIABLE = ['book', 'batch', 'asset', 'bodyCore', 'bodyCt', 'bodyProof', 'nextBody', 'seats', 'vortCode'];

export function qrWalletCoreVectors() {
  const suite = [];
  for (const [name, len] of Object.entries(FIXED)) {
    const input = run(len, domainByte(name));
    suite.push({ name, byte: domainByte(name), input: hex(input), digest: hex(H(name, input)) });
  }
  for (const name of VARIABLE) {
    for (const len of [0, 1, 111, 112, 300]) {
      const input = run(len, domainByte(name) + len);
      suite.push({ name, byte: domainByte(name), input: hex(input), digest: hex(H(name, input)) });
    }
  }

  const wallets = [0x00, 0x5a, 0xff].map((s) => {
    const seed = run(32, s);
    const sk = spendSecret(seed);
    const nk = nullifierKey(sk);
    const addresses = [0, 1, 2, 0xffffffff].map((index) => {
      const d = diversifier(seed, index);
      return { index, d: hex(d), addr: hex(ownerTag(nk, d)) };
    });
    const claimKeys = [0, 1, 0xffffffff].map((index) => {
      const cks = claimKeySecret(sk, index);
      return { index, cks: hex(cks), tag: hex(claimKeyTag(cks)) };
    });
    return { seed: hex(seed), sk: hex(sk), nk: hex(nk), addresses, claimKeys };
  });

  const asset = { she: hex(SHE_ASSET), names: ['SHE', 'X', 'a'.repeat(64)].map((n) => ({ name: n, tag: hex(assetTag(n)) })) };

  const nk = nullifierKey(spendSecret(run(32, 0x5a)));
  const notes = [0n, 1n, 144000n * 100000000n, (1n << 64n) - 1n].map((value, i) => {
    const addr = ownerTag(nk, diversifier(run(32, 0x5a), i));
    const rho = run(48, 0x30 + i);
    const r = run(32, 0x60 + i);
    const assetTagBytes = i === 3 ? assetTag('X') : SHE_ASSET;
    return {
      value: value.toString(), asset: hex(assetTagBytes), addr: hex(addr), rho: hex(rho), r: hex(r),
      cm: hex(noteCommit({ value, asset: assetTagBytes, addr, rho, r })), nf: hex(nullifier(nk, rho)),
    };
  });
  const nf0 = Buffer.from(notes[1].nf, 'hex');
  const nf1 = Buffer.from(notes[2].nf, 'hex');
  const rhos = [0, 1].map((i) => ({ i, rho: hex(outputRho(nf0, nf1, i)) }));

  const cks = claimKeySecret(spendSecret(run(32, 0x5a)), 0);
  const ck = claimKeyTag(cks);
  const shares = [0, 1, 2].map((i) => {
    const s = run(32, 0x90 + i);
    const commitment = shareCommit(ck, s);
    const amount = BigInt(i) * 1000003n + 1n;
    return { s: hex(s), amount: amount.toString(), commitment: hex(commitment), leaf: hex(claimLeaf(commitment, amount)), nf: hex(claimNullifier(cks, s)) };
  });
  const claimNfs = Array.from({ length: CLAIM_SLOTS }, (_, i) => run(48, 0xc0 + i));
  const claimRho = { nfs: claimNfs.map(hex), rho: hex(claimOutputRho(claimNfs)) };

  // The note tree: roots after every append of 70 leaves, the root with 9 more from size 33,
  // and the path of some leaves at the end.
  const tree = new NoteTree();
  const leaves = Array.from({ length: 70 }, (_, i) => H('cm', run(184, i)));
  const roots = [hex(tree.rootAt(0))];
  for (const cm of leaves) {
    tree.append(cm);
    roots.push(hex(tree.rootAt()));
  }
  const part = new NoteTree();
  for (const cm of leaves.slice(0, 33)) part.append(cm);
  const more = leaves.slice(33, 42);
  const paths = [0, 1, 2, 31, 32, 33, 63, 64, 69].map((index) => ({ index, siblings: tree.pathAt(index).map(hex) }));
  const pastPaths = [{ index: 5, size: 6 }, { index: 5, size: 40 }, { index: 32, size: 33 }].map(({ index, size }) => ({ index, size, siblings: tree.pathAt(index, size).map(hex) }));
  const generations = [0, 1, 2 ** 34 - 1, 2 ** 34, 2 ** 40 - 1].map((index) => ({ index, generation: generationOf(index) }));

  return {
    about: 'Shared vector of the wallet core on the new chain: made by crypto/vectors/qr_wallet_core.mjs from crypto/qr, checked by crypto/qr_wallet_core_vectors.test.js and wallet/test/qr_core_vector_test.dart.',
    suite, wallets, asset, notes, rhos,
    claims: { cks: hex(cks), tag: hex(ck), shares, claimRho },
    tree: { depth: TREE_DEPTH, empty: hex(emptyRoot()), leaves: leaves.map(hex), roots, rootWith: { size: 33, more: more.map(hex), root: hex(part.rootWith(more)) }, paths, pastPaths, generations },
  };
}

export const VECTOR_FILE = path.join(path.dirname(fileURLToPath(import.meta.url)), 'qr_wallet_core.json');

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  fs.writeFileSync(VECTOR_FILE, `${JSON.stringify(qrWalletCoreVectors(), null, 1)}\n`);
  console.log(`wrote ${path.relative(process.cwd(), VECTOR_FILE)}`);
}
