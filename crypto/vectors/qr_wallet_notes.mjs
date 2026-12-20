// Shared vector: what a wallet finds in the chain and what it may spend (C-519: every figure from
// the chain; Spendable is what a send can use). A regtest chain where wallets pay each other with
// notes sealed to their receivers (C-1069): claims, plain spends, two spends in one block, a
// batch, a lock with its change, and a payment to a private code (PL-5 C). For each wallet, the
// notes it owns (height, place in the tree, value, rho, the delivery key slot that opens it, the
// block that spends it) and its Spendable after every block: its unspent SHE notes that the
// newest anchor the next block may use holds (ledger.js anchor rule).
//
// The builders' own record of every note is the truth here; walletView, a reference wallet made
// from the chain library, must find exactly that in the blocks, and the maker refuses to write the
// file otherwise. Checked by crypto/qr_wallet_notes_vectors.test.js (walletView on the file) and
// wallet/test/qr_wallet_ledger_test.dart (the Dart wallet).
// Run it to write the file again after a change: node crypto/vectors/qr_wallet_notes.mjs
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { wireEncode, wireDecode } from '../qr/wire.js';
import { scanBlock, noteCounts } from '../qr/scan.js';
import { NoteTree } from '../qr/tree.js';
import { prunedTxs, decodeHeader } from '../qr/block.js';
import { nullifier, outputRho, ownerTag } from '../qr/note.js';
import { claimOutputRho, QCLAIM_KIND } from '../qr/dins.js';
import { lockOutputRho, QLOCK_KIND, QLOCK_CHANGE_INDEX } from '../qr/lock.js';
import { reserveRho, QRESERVE_KIND } from '../qr/reserve_tx.js';
import { QBATCH_KIND } from '../qr/batch.js';
import { anchorHeights } from '../qr/ledger.js';
import { SHE_ASSET } from '../qr/params.js';
import { deliveryKeys, openNote, sealNote } from '../qr/note_seal.js';
import { walletKeys, payTo, devNode, honestNodeMiner, honestQClaim, honestQTx, honestQBatch, honestQLockTx } from '../qr/dev_kit.js';

const hex = (b) => Buffer.from(b).toString('hex');
const run = (n, seed) => Buffer.from(Array.from({ length: n }, (_, i) => (seed + 13 * i) & 0xff));
const PRIVATE_BASE = 0x80000000;

// The note nullifiers a transaction spends, and the rho of each money note it makes, in the order
// scanBlock gives its notes (scan.js notesOf).
function spendsOf(tx) {
  if (tx.kind === QCLAIM_KIND) return { spent: [], rhos: [claimOutputRho(tx.nfs)] };
  if (tx.kind === QRESERVE_KIND) return { spent: [tx.noteNf], rhos: [reserveRho(tx.lockNf, tx.noteNf, 1)] };
  if (tx.kind === QLOCK_KIND) return { spent: tx.nfs, rhos: [lockOutputRho(tx.nfs[0], tx.nfs[1], QLOCK_CHANGE_INDEX)] };
  if (tx.kind === QBATCH_KIND) {
    const parts = tx.txs.map((s) => spendsOf(s));
    return { spent: parts.flatMap((p) => p.spent), rhos: parts.flatMap((p) => p.rhos) };
  }
  return { spent: tx.nfs, rhos: [0, 1].map((i) => outputRho(tx.nfs[0], tx.nfs[1], i)) };
}

// A reference wallet: blocks [{ height, header, served }] (hex; served in its wire form) read from
// block 1 in order; `slotsAt(height)` the delivery key slots tried on a block's notes.
export function walletView({ blocks, seed, slotsAt }) {
  const keys = walletKeys(seed);
  const tree = new NoteTree();
  const claimTree = new NoteTree();
  const sizes = new Map([[0, 0]]);
  const notes = [];
  const byNf = new Map();
  const spendable = [];
  const dk = new Map();
  const keysOf = (slot) => {
    if (!dk.has(slot)) dk.set(slot, deliveryKeys(seed, slot));
    return dk.get(slot);
  };
  for (const b of blocks) {
    const header = Buffer.from(b.header, 'hex');
    const served = wireDecode(Buffer.from(b.served, 'hex'));
    const parts = prunedTxs(served.body).map(spendsOf);
    for (const nf of parts.flatMap((p) => p.spent)) {
      const own = byNf.get(hex(nf));
      if (own) own.spentAt = b.height;
    }
    const rhos = parts.flatMap((p) => p.rhos);
    const r = scanBlock(header, served, tree, claimTree);
    if (!r.ok) throw new Error(`qr_wallet_view_scan:${b.height}:${r.reason}`);
    if (r.notes.length !== rhos.length) throw new Error('qr_wallet_view_rhos');
    for (const [k, n] of r.notes.entries()) {
      for (const slot of slotsAt(b.height)) {
        const got = openNote(keysOf(slot), n.ct);
        if (got === null) continue;
        const note = { value: got.value, asset: got.asset, addr: ownerTag(keys.nk, got.d), rho: rhos[k], r: got.r };
        if (!noteCounts(n, note)) continue;
        const own = {
          height: b.height, position: n.position, value: String(got.value), asset: hex(got.asset), d: hex(got.d),
          rho: hex(rhos[k]), nf: hex(nullifier(keys.nk, rhos[k])), slot, spentAt: null,
        };
        notes.push(own);
        byNf.set(own.nf, own);
        break;
      }
    }
    if (b.height % 8 === 0) sizes.set(b.height, tree.size);
    // What a send in the next block can use.
    const [h] = anchorHeights(b.height + 1);
    const held = h === undefined ? 0 : sizes.get(h);
    const sum = notes.filter((n) => n.spentAt === null && n.position < held && n.asset === hex(SHE_ASSET)).reduce((s, n) => s + BigInt(n.value), 0n);
    spendable.push(String(sum));
  }
  return { notes, spendable };
}

function buildChain() {
  const { node, clock } = devNode();
  const { ledger } = node;
  const alice = walletKeys(run(32, 0x11));
  const bob = walletKeys(run(32, 0x77));
  // Every block mined, to give the start of the chain to a second node.
  const made = [];
  const miner = honestNodeMiner({ node, keys: alice, clock, accept: (block) => { made.push(block); return node.acceptBlock(block); } });
  const truth = { alice: [], bob: [] };
  const record = (who, slot, note, mined, tx, k = 0) => {
    const entry = { height: node.height, position: miner.placed(mined, tx).positions.flat()[k], rho: hex(note.rho), value: String(note.value), slot, spentAt: null };
    truth[who].push(entry);
    return entry;
  };
  const spent = (entries) => { for (const e of entries) e.spentAt = node.height; };
  const mineIn = (txs) => {
    for (const tx of txs) {
      const r = node.submitTx(tx);
      if (!r.ok) throw new Error(`qr_wallet_notes_submit:${r.reason}`);
    }
    const mined = miner.mineIn(txs, { limit: ledger.blockBytesLimit() });
    if (mined.txs.length !== txs.length) throw new Error('qr_wallet_notes_split');
    return mined;
  };

  while (miner.credits.length < 12) miner.mine();
  miner.settle();
  // Claims to alice's main code: four of one share each, one of eight (enough to lock pi SHE).
  const claims = [1, 1, 1, 1, 8].map((n, i) => honestQClaim({ ledger, shares: miner.credits.splice(0, n), addr: payTo(alice, i).addr, to: payTo(alice, i), fee: 10n }));
  const claimed = mineIn(claims.map((c) => c.tx));
  const coins = claims.map((c, i) => {
    const entry = record('alice', 0, c.note, claimed, c.tx);
    return { entry, coin: { keys: alice, note: { ...c.note, d: payTo(alice, i).d }, index: entry.position } };
  });
  miner.settle();
  // A quarter of the coin to `to`, the rest less the levy back to `back`.
  const pay = ({ coin }, to, back) => {
    const value = coin.note.value / 4n;
    return { inputs: [coin], fee: 100n, outputs: [{ addr: to.addr, value, to }, { addr: back.addr, value: coin.note.value - value - 100n, to: back }] };
  };

  // Alice pays bob; the change comes back to her.
  const s1 = honestQTx({ ledger, ...pay(coins[0], payTo(bob, 1), payTo(alice, 20)) });
  const m1 = mineIn([s1.tx]);
  spent([coins[0].entry]);
  const bobCoin = record('bob', 0, s1.notes[0], m1, s1.tx, 0);
  const change1 = record('alice', 0, s1.notes[1], m1, s1.tx, 1);

  // Alice makes private code 1 here; two spends in one block pay bob from alice's coins.
  const privateAt = node.height + 1;
  const s2 = [1, 2].map((i) => honestQTx({ ledger, ...pay(coins[i], payTo(bob, 2), payTo(alice, 21 + i)) }));
  const m2 = mineIn(s2.map((s) => s.tx));
  spent([coins[1].entry, coins[2].entry]);
  for (const s of s2) {
    record('bob', 0, s.notes[0], m2, s.tx, 0);
    record('alice', 0, s.notes[1], m2, s.tx, 1);
  }
  miner.settle();

  // Bob pays alice's private code out of the note alice sent him.
  const priv = payTo(alice, PRIVATE_BASE + 1, 1);
  const s3 = honestQTx({ ledger, ...pay({ coin: { keys: bob, note: { ...s1.notes[0], d: payTo(bob, 1).d }, index: bobCoin.position } }, priv, payTo(bob, 3)) });
  const m3 = mineIn([s3.tx]);
  spent([bobCoin]);
  record('alice', 1, s3.notes[0], m3, s3.tx, 0);
  const bobChange = record('bob', 0, s3.notes[1], m3, s3.tx, 1);
  miner.settle();

  // A lying sender: bob pays alice's main code, but the ciphertext he seals claims twice what the
  // note holds. The chain cannot see inside a ciphertext and takes the payment; alice's wallet
  // opens it and must not count it, because it is not the note the chain holds. Bob's change is
  // sealed honestly.
  const lie = pay({ coin: { keys: bob, note: { ...s3.notes[1], d: payTo(bob, 3).d }, index: bobChange.position } }, payTo(alice, 26), payTo(bob, 6));
  const [toAlice, back] = lie.outputs;
  const [rA, rB] = [run(32, 0x5a), run(32, 0xa5)];
  const lying = sealNote({ to: toAlice.to, value: toAlice.value * 2n, asset: SHE_ASSET, d: toAlice.to.d, r: rA });
  const change = sealNote({ to: back.to, value: back.value, asset: SHE_ASSET, d: back.to.d, r: rB });
  const s4 = honestQTx({ ledger, ...lie, outputs: [{ ...toAlice, r: rA }, { ...back, r: rB }], cts: [lying, change] });
  const m4lie = mineIn([s4.tx]);
  spent([bobChange]);
  record('bob', 0, s4.notes[1], m4lie, s4.tx, 1);
  const lyingAt = { height: node.height, position: miner.placed(m4lie, s4.tx).positions[0] };
  miner.settle();

  // The chain a second node takes before it mines a heavier branch of its own (below).
  const fork = node.height;

  // In one block: a batch of two of alice's spends (a claim and the change of her first payment)
  // to bob, and a lock of pi SHE with its change sealed to her.
  const changeCoin = { entry: change1, coin: { keys: alice, note: { ...s1.notes[1], d: payTo(alice, 20).d }, index: change1.position } };
  const batch = honestQBatch({ ledger, spends: [pay(coins[3], payTo(bob, 4), payTo(alice, 24)), pay(changeCoin, payTo(bob, 5), payTo(alice, 25))] });
  const lock = honestQLockTx({ ledger, inputs: [coins[4].coin], locks: 1, unit: 0, owner: payTo(alice, 30).addr, changeAddr: payTo(alice, 31).addr, changeTo: payTo(alice, 31), fee: 100n });
  const m4 = mineIn([batch.batch, lock.tx]);
  spent([coins[3].entry, change1, coins[4].entry]);
  // The batch is one item: its notes are at that item's positions, spend by spend (placed gives
  // them per spend; the record reads them in a row).
  for (const [i, notes] of batch.notes.entries()) {
    record('bob', 0, notes[0], m4, batch.batch, 2 * i);
    record('alice', 0, notes[1], m4, batch.batch, 2 * i + 1);
  }
  record('alice', 0, lock.change, m4, lock.tx, 0);
  miner.settle();
  for (let i = 0; i < 3; i++) miner.mine();
  return { node, clock, made, fork, alice, bob, truth, privateAt, lyingAt };
}

// A second node takes the chain up to `fork` and mines a branch with two more blocks than the
// first node has above it, at the same spacing: more work, and none of the first node's
// transactions after the fork.
function buildBranch({ node, made, fork }) {
  const b = devNode();
  for (const block of made.slice(0, fork)) {
    const t = decodeHeader(block.header).timeMs;
    if (b.clock.ms < t) b.clock.ms = t;
    const r = b.node.acceptBlock(block);
    if (!r.ok) throw new Error(`qr_wallet_notes_branch_take:${r.reason}`);
  }
  const other = honestNodeMiner({ node: b.node, keys: walletKeys(run(32, 0x99)), clock: b.clock });
  const branch = [];
  while (b.node.height < node.height + 2) branch.push(other.mine().block);
  return { node: b.node, branch };
}

const point = (p) => ({ id: hex(p.id), height: p.height, bits: p.bits, timeMs: String(p.timeMs) });

function served(node) {
  return (h) => {
    const s = node.serveScan(h);
    if (!s.ok) throw new Error(`qr_wallet_notes_serve:${h}`);
    return { height: h, header: hex(node.headers(h, h)[0]), served: hex(wireEncode({ coinbase: s.coinbase, template: s.template, body: s.body, credits: s.credits })) };
  };
}

export function qrWalletNotesVectors() {
  const chain = buildChain();
  const { node, fork, alice, bob, truth, privateAt, lyingAt } = chain;
  const genesis = point(node.genesis);
  const blocks = Array.from({ length: node.height }, (_, i) => served(node)(i + 1));
  const other = buildBranch(chain);
  const branchBlocks = blocks.slice(0, fork).concat(other.branch.map((_, i) => served(other.node)(fork + 1 + i)));
  if (!(other.node.work > node.work) || branchBlocks.slice(0, fork).some((b, i) => b.header !== blocks[i].header)) throw new Error('qr_wallet_notes_branch');
  // The first node goes over to the branch: it is a chain a node follows.
  for (const block of other.branch) {
    const t = decodeHeader(block.header).timeMs;
    if (chain.clock.ms < t) chain.clock.ms = t;
    const r = node.acceptBlock(block);
    if (!r.ok) throw new Error(`qr_wallet_notes_branch_give:${r.reason}`);
  }
  if (node.height !== other.node.height || !node.tip.id.equals(other.node.tip.id)) throw new Error('qr_wallet_notes_branch_followed');

  const carol = run(32, 0xc3);
  const all = Array.from({ length: 9 }, (_, i) => i);
  const views = (seed, slotsAt) => ({ view: walletView({ blocks, seed, slotsAt }), branchView: walletView({ blocks: branchBlocks, seed, slotsAt }) });
  const wallets = {
    alice: { seed: hex(alice.seed), privateAt, ...views(alice.seed, (h) => (h >= privateAt ? [0, 1] : [0])) },
    aliceRestored: { seed: hex(alice.seed), ...views(alice.seed, () => all) },
    aliceNeverMade: { seed: hex(alice.seed), ...views(alice.seed, () => [0]) },
    bob: { seed: hex(bob.seed), ...views(bob.seed, () => [0]) },
    carol: { seed: hex(carol), ...views(carol, () => all) },
  };
  // The builders' record is the truth: the reference wallet must find exactly it, and on the
  // branch exactly what it holds up to the fork, with what was spent above the fork unspent.
  const key = (n) => `${n.height}|${n.position}|${n.rho}|${n.value}|${n.slot}|${n.spentAt}`;
  const same = (view, want) => JSON.stringify(view.notes.map(key).sort()) === JSON.stringify(want.map(key).sort());
  const onBranch = (want) => want.filter((n) => n.height <= fork).map((n) => ({ ...n, spentAt: n.spentAt !== null && n.spentAt > fork ? null : n.spentAt }));
  for (const [name, who] of [['alice', 'alice'], ['aliceRestored', 'alice'], ['bob', 'bob']]) {
    if (!same(wallets[name].view, truth[who]) || !same(wallets[name].branchView, onBranch(truth[who]))) throw new Error(`qr_wallet_notes_truth:${name}`);
  }
  if (wallets.carol.view.notes.length !== 0 || wallets.carol.branchView.notes.length !== 0) throw new Error('qr_wallet_notes_truth:carol');
  if (wallets.aliceNeverMade.view.notes.length !== truth.alice.length - 1) throw new Error('qr_wallet_notes_hidden');
  // The branch matters to both: notes gone and notes unspent again.
  for (const who of ['alice', 'bob']) {
    if (!truth[who].some((n) => n.height > fork) || (who === 'alice' && !truth.alice.some((n) => n.height <= fork && n.spentAt > fork))) throw new Error(`qr_wallet_notes_branch_moot:${who}`);
  }
  return {
    about: 'What a wallet finds and may spend (C-519, C-1069, PL-5 C): made by crypto/vectors/qr_wallet_notes.mjs from the builders\' record and crypto/qr, checked by crypto/qr_wallet_notes_vectors.test.js and wallet/test/qr_wallet_ledger_test.dart.',
    sheAsset: hex(SHE_ASSET),
    genesis,
    // The branch: the same chain up to fork, then a heavier one without the first chain's
    // transactions after it. branchView is what each wallet holds on it.
    fork,
    branch: branchBlocks.slice(fork),
    // Where the lying sender's note to alice is: it opens with her main key but is not hers to count.
    lyingAt,
    blocks,
    wallets,
  };
}

export const VECTOR_FILE = path.join(path.dirname(fileURLToPath(import.meta.url)), 'qr_wallet_notes.json');

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  fs.writeFileSync(VECTOR_FILE, `${JSON.stringify(qrWalletNotesVectors(), null, 1)}\n`);
  console.log(`wrote ${path.relative(process.cwd(), VECTOR_FILE)}`);
}
