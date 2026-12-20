// Shared vector: a claim of mined credit as the wallet builds it (order C-1141). A regtest chain
// where a wallet mines, the miner's shares file as the wallet reads it, and two claims built at
// the same moment: one of a single share and one of nine. Every random value of a build is fixed
// and written here (the note's blind and its ciphertext's seal values), so the wallet's own
// builder, given the same chain, shares file and values, must make the same anchor, 26
// nullifiers, commitment, core, ciphertext, digest, prover input file and wire item, byte for
// byte. The blocks after the build carry the first claim, so a wallet that reads on sees its
// credit collected and its note arrive.
//
// Made with the shared builder kit. Checked by crypto/qr_wallet_claim_vectors.test.js (the file
// holds together under the coin rules) and wallet/test/qr_claim_build_test.dart (the Dart wallet).
// Run it to write the file again after a rule change: node crypto/vectors/qr_wallet_claim.mjs
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { wireEncode } from '../qr/wire.js';
import { encodeClaimCore, claimTxDigest } from '../qr/dins.js';
import { blockBody } from '../qr/block.js';
import { sealNote } from '../qr/note_seal.js';
import { claimCircuitInputs } from '../qr/spend_export.js';
import { QR_REGTEST_BOOK as BOOK, SHE_ASSET } from '../qr/params.js';
import { walletKeys, payTo, devNode, honestNodeMiner, honestQClaim } from '../qr/dev_kit.js';
import { shareRecord } from '../../sentinel/src/solo.js';

const hex = (b) => Buffer.from(b).toString('hex');
const run = (n, seed) => Buffer.from(Array.from({ length: n }, (_, i) => (seed + 13 * i) & 0xff));
const point = (p) => ({ id: hex(p.id), height: p.height, bits: p.bits, timeMs: String(p.timeMs) });

function served(node) {
  return (h) => {
    const s = node.serveScan(h);
    if (!s.ok) throw new Error(`qr_wallet_claim_serve:${h}`);
    return { height: h, header: hex(node.headers(h, h)[0]), served: hex(wireEncode({ coinbase: s.coinbase, template: s.template, body: s.body, credits: s.credits })) };
  };
}

export function qrWalletClaimVectors() {
  const { node, clock } = devNode();
  const { ledger } = node;
  const alice = walletKeys(run(32, 0x35));
  const miner = honestNodeMiner({ node, keys: alice, clock });
  // The miner's shares file: one line for every share it mined, as a miner writes it.
  let sharesText = '';
  const mineOne = miner.mine;
  miner.mine = (opts) => {
    const mined = mineOne(opts);
    sharesText += shareRecord({ s: mined.share.s, commitment: mined.wire.coinbase.commitment, tier: mined.wire.coinbase.tier, id: mined.id, height: node.height });
    return mined;
  };
  const claimable = (skip = new Set()) => {
    const held = (ledger.newestAnchor() ?? { claimSize: 0 }).claimSize;
    return miner.credits.filter((c) => c.index < held && !skip.has(c.index)).reduce((sum, c) => sum + c.share.amount, 0n);
  };

  while (miner.credits.length < 12) miner.mine();
  miner.settle();

  const to = payTo(alice, 0);
  const FAKE_PROOF = run(24, 0x5e);
  const build = (name, shares, fee, seed) => {
    const total = shares.reduce((s, c) => s + c.share.amount, 0n);
    const r = run(32, seed);
    const rand = { eph: run(32, seed + 1), m: run(16, seed + 2), salt: run(16, seed + 3) };
    const ct = sealNote({ to, value: total - fee, asset: SHE_ASSET, d: to.d, r, rand });
    const made = honestQClaim({ ledger, shares, addr: to.addr, to, fee, r, ct });
    const { tx, witness } = made;
    const [item] = blockBody([{ ...tx, proof: FAKE_PROOF }]).items;
    return {
      made,
      row: {
        name,
        positions: shares.map((c) => c.index),
        fee: String(fee),
        value: String(total - fee),
        blind: hex(r),
        seal: { eph: hex(rand.eph), m: hex(rand.m), salt: hex(rand.salt) },
        anchor: hex(tx.anchor),
        nfs: tx.nfs.map(hex),
        cm: hex(tx.cm),
        core: hex(encodeClaimCore(tx)),
        ct: hex(tx.ct),
        digest: hex(claimTxDigest(tx, BOOK)),
        circuit: claimCircuitInputs(tx, witness, BOOK),
        // The wire item a node takes, here with a stand-in for the proof bytes.
        fakeProof: hex(FAKE_PROOF),
        item: hex(wireEncode(item)),
      },
    };
  };

  const height = node.height;
  const blocks = Array.from({ length: height }, (_, i) => served(node)(i + 1));
  const sharesAtBuild = sharesText;
  const claimableAtBuild = claimable();
  const credits = miner.credits.slice();
  const one = build('one share', credits.slice(0, 1), 10n, 0x40);
  const nine = build('nine shares', credits.slice(1, 10), 25n, 0x90);
  // The first claim is mined; the wallet reads on and sees it.
  const r = node.submitTx(one.made.tx);
  if (!r.ok) throw new Error(`qr_wallet_claim_submit:${r.reason}`);
  miner.mineIn([one.made.tx], { limit: ledger.blockBytesLimit() });
  miner.settle();
  const after = Array.from({ length: node.height - height }, (_, i) => served(node)(height + 1 + i));
  return {
    about: 'A claim of mined credit as the wallet builds it (C-1141): made by crypto/vectors/qr_wallet_claim.mjs with the shared builder kit, checked by crypto/qr_wallet_claim_vectors.test.js and wallet/test/qr_claim_build_test.dart',
    book: hex(BOOK),
    genesis: point(node.genesis),
    seed: hex(alice.seed),
    blocks,
    // The shares file at the build, and at the end (with the shares mined after).
    sharesText: sharesAtBuild,
    sharesTextAfter: sharesText,
    claimable: String(claimableAtBuild),
    claims: [one.row, nine.row],
    after,
    // Once the first claim is mined and anchored: its note is the wallet's, its share is gone.
    afterSpendable: one.row.value,
    afterClaimable: String(claimable(new Set(one.row.positions))),
  };
}

export const VECTOR_FILE = path.join(path.dirname(fileURLToPath(import.meta.url)), 'qr_wallet_claim.json');

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  fs.writeFileSync(VECTOR_FILE, `${JSON.stringify(qrWalletClaimVectors())}\n`);
  console.log(`wrote ${path.basename(VECTOR_FILE)}`);
}
