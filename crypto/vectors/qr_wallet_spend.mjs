// Shared vector: a send as the wallet builds it (order C-1141). A regtest chain where a wallet
// claims two coins, waits until an anchor holds them, and pays another wallet: once from one
// coin (the second input a dummy) and once from both. Every random value of the build is fixed
// and written here (each output's blind, each ciphertext's seal values), so the wallet's own
// builder, given the same chain and the same values, must make the same anchor, nullifiers,
// commitments, core, ciphertexts, digest, prover input file and wire item, byte for byte.
// The blocks after the build carry the first send, so a wallet that reads on sees its coin
// spent and its change arrive.
//
// Made with the shared builder kit. Checked by crypto/qr_wallet_spend_vectors.test.js (the file
// holds together under the coin rules) and wallet/test/qr_spend_test.dart (the Dart wallet).
// Run it to write the file again after a rule change: node crypto/vectors/qr_wallet_spend.mjs
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { wireEncode } from '../qr/wire.js';
import { encodeCore, decodeCore, txDigest } from '../qr/tx.js';
import { blockBody } from '../qr/block.js';
import { sealNote } from '../qr/note_seal.js';
import { spendCircuitInputs } from '../qr/spend_export.js';
import { QR_REGTEST_BOOK as BOOK, SHE_ASSET } from '../qr/params.js';
import { walletKeys, payTo, devNode, honestNodeMiner, honestQClaim, honestQTx } from '../qr/dev_kit.js';

const hex = (b) => Buffer.from(b).toString('hex');
const run = (n, seed) => Buffer.from(Array.from({ length: n }, (_, i) => (seed + 13 * i) & 0xff));
const point = (p) => ({ id: hex(p.id), height: p.height, bits: p.bits, timeMs: String(p.timeMs) });

function served(node) {
  return (h) => {
    const s = node.serveScan(h);
    if (!s.ok) throw new Error(`qr_wallet_spend_serve:${h}`);
    return { height: h, header: hex(node.headers(h, h)[0]), served: hex(wireEncode({ coinbase: s.coinbase, template: s.template, body: s.body, credits: s.credits })) };
  };
}

export function qrWalletSpendVectors() {
  const { node, clock } = devNode();
  const { ledger } = node;
  const alice = walletKeys(run(32, 0x21));
  const bob = walletKeys(run(32, 0x63));
  const miner = honestNodeMiner({ node, keys: alice, clock });
  const mineIn = (txs) => {
    for (const tx of txs) {
      const r = node.submitTx(tx);
      if (!r.ok) throw new Error(`qr_wallet_spend_submit:${r.reason}`);
    }
    const mined = miner.mineIn(txs, { limit: ledger.blockBytesLimit() });
    if (mined.txs.length !== txs.length) throw new Error('qr_wallet_spend_split');
    return mined;
  };

  while (miner.credits.length < 9) miner.mine();
  miner.settle();
  // Two coins to alice's main code: one share, then eight.
  const claims = [1, 8].map((n) => honestQClaim({ ledger, shares: miner.credits.splice(0, n), addr: payTo(alice, 0).addr, to: payTo(alice, 0), fee: 10n }));
  const claimed = mineIn(claims.map((c) => c.tx));
  const coins = claims.map((c) => ({ keys: alice, note: { ...c.note, d: payTo(alice, 0).d }, index: miner.placed(claimed, c.tx).positions.flat()[0] }));
  miner.settle();

  const to = payTo(bob, 0);
  const back = payTo(alice, 0);
  const FAKE_PROOF = run(24, 0x3c);
  const build = (name, inputs, amount, fee, seed) => {
    const total = inputs.reduce((s, c) => s + c.note.value, 0n);
    const rs = [run(32, seed), run(32, seed + 1)];
    const rands = [0, 1].map((i) => ({ eph: run(32, seed + 2 + i), m: run(16, seed + 4 + i), salt: run(16, seed + 6 + i) }));
    const outs = [{ addr: to.addr, value: amount, to, r: rs[0] }, { addr: back.addr, value: total - amount - fee, to: back, r: rs[1] }];
    const cts = outs.map((o, i) => sealNote({ to: o.to, value: o.value, asset: SHE_ASSET, d: o.to.d, r: o.r, rand: rands[i] }));
    const made = honestQTx({ ledger, inputs, fee, outputs: outs, cts });
    const { tx, witness } = made;
    const [item] = blockBody([{ ...tx, proof: FAKE_PROOF }]).items;
    return {
      made,
      row: {
        name,
        positions: inputs.map((c) => c.index),
        amount: String(amount),
        fee: String(fee),
        blinds: rs.map(hex),
        seals: rands.map((r) => ({ eph: hex(r.eph), m: hex(r.m), salt: hex(r.salt) })),
        anchor: hex(tx.anchor),
        nfs: tx.nfs.map(hex),
        cms: tx.cms.map(hex),
        core: hex(encodeCore(tx)),
        cts: tx.cts.map(hex),
        digest: hex(txDigest(tx, BOOK)),
        circuit: spendCircuitInputs(tx, witness, BOOK),
        // The wire item a node takes, here with a stand-in for the proof bytes.
        fakeProof: hex(FAKE_PROOF),
        item: hex(wireEncode(item)),
      },
    };
  };

  const height = node.height;
  const blocks = Array.from({ length: height }, (_, i) => served(node)(i + 1));
  const one = build('one coin, a dummy second input', [coins[0]], coins[0].note.value / 4n, 100n, 0x40);
  const two = build('both coins', coins, coins[0].note.value + coins[1].note.value / 2n, 250n, 0x90);
  // The first send is mined; the wallet reads on and sees it.
  mineIn([one.made.tx]);
  miner.settle();
  const after = Array.from({ length: node.height - height }, (_, i) => served(node)(height + 1 + i));
  return {
    about: 'A send as the wallet builds it (C-1141): made by crypto/vectors/qr_wallet_spend.mjs with the shared builder kit, checked by crypto/qr_wallet_spend_vectors.test.js and wallet/test/qr_spend_test.dart',
    book: hex(BOOK),
    genesis: point(node.genesis),
    seed: hex(alice.seed),
    to: { addr: hex(to.addr), d: hex(to.d), xPublic: hex(to.xPublic), hqcPublic: hex(to.hqcPublic) },
    coins: coins.map((c) => ({ position: c.index, value: String(c.note.value) })),
    blocks,
    spends: [one.row, two.row],
    after,
    // What the wallet holds once the first send is mined and anchored.
    afterSpendable: String(coins[1].note.value + (coins[0].note.value - coins[0].note.value / 4n - 100n)),
  };
}

// The transaction a row of the vector holds: its core as the chain reads it, with its ciphertexts.
export function rowTx(row) {
  return { ...decodeCore(Buffer.from(row.core, 'hex')), cts: row.cts.map((c) => Buffer.from(c, 'hex')) };
}

export const VECTOR_FILE = path.join(path.dirname(fileURLToPath(import.meta.url)), 'qr_wallet_spend.json');

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  fs.writeFileSync(VECTOR_FILE, `${JSON.stringify(qrWalletSpendVectors())}\n`);
  console.log(`wrote ${path.basename(VECTOR_FILE)}`);
}
