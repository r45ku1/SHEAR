// Shared vector: the Reserve as the wallet uses it (order C-1141: lock, vote, claim). A regtest
// chain where a wallet claims two coins, locks from each (two locks of pi SHE in one transaction,
// one lock of 5.17 SHE in another), and then acts on its locks: a vote under a first tag, a vote
// under the second tag of the larger lock, a claim of one period's locked return, and, once the
// epoch has ended, a withdrawal and a second claim.
//
// Every random value of a build is fixed and written here. The blinding of each lock commitment
// is the wallet's own rule (lock.js lockBlind), so a wallet that reads this chain with the seed
// alone must find the same locks, in the same places, with the same terms, at every stage; and
// its own builders, given the same chain and values, must make the same core, ciphertexts,
// digest, prover input file and wire item, byte for byte.
//
// Made with the shared builder kit. Checked by crypto/qr_wallet_lock_vectors.test.js (the file
// holds together under the coin rules) and wallet/test/qr_lock_test.dart (the Dart wallet).
// Run it to write the file again after a rule change: node crypto/vectors/qr_wallet_lock.mjs
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { wireEncode } from '../qr/wire.js';
import { blockBody } from '../qr/block.js';
import { sealNote } from '../qr/note_seal.js';
import { encodeLockCore, decodeLockCore, lockTxDigest, lockBlind } from '../qr/lock.js';
import { encodeReserveCore, decodeReserveCore, reserveTxDigest } from '../qr/reserve_tx.js';
import { lockCircuitInputs, reserveCircuitInputs } from '../qr/spend_export.js';
import { QR_REGTEST_BOOK as BOOK, SHE_ASSET, DELIVERY_CT_BYTES, lockUnitRho } from '../qr/params.js';
import { walletKeys, payTo, devNode, honestNodeMiner, honestQClaim, honestQLockTx, honestLockStates, honestQReserve } from '../qr/dev_kit.js';

const hex = (b) => Buffer.from(b).toString('hex');
const run = (n, seed) => Buffer.from(Array.from({ length: n }, (_, i) => (seed + 13 * i) & 0xff));
const point = (p) => ({ id: hex(p.id), height: p.height, bits: p.bits, timeMs: String(p.timeMs) });
const FAKE_PROOF = run(24, 0x3c);

export function qrWalletLockVectors() {
  const { node, clock } = devNode();
  const { ledger } = node;
  const alice = walletKeys(run(32, 0x21));
  const own = payTo(alice, 0);
  const miner = honestNodeMiner({ node, keys: alice, clock });
  const blind = (rho) => lockBlind(alice.nk, rho);
  const sealRand = (seed) => ({ eph: run(32, seed), m: run(16, seed + 1), salt: run(16, seed + 2) });
  const sealHex = (r) => ({ eph: hex(r.eph), m: hex(r.m), salt: hex(r.salt) });
  const mineIn = (txs) => {
    for (const tx of txs) {
      const r = node.submitTx(tx);
      if (!r.ok) throw new Error(`qr_wallet_lock_submit:${r.reason}`);
    }
    const mined = miner.mineIn(txs, { limit: ledger.blockBytesLimit() });
    if (mined.txs.length !== txs.length) throw new Error('qr_wallet_lock_split');
    return mined;
  };
  const wire = (tx) => hex(wireEncode(blockBody([{ ...tx, proof: FAKE_PROOF }]).items[0]));
  // The wallet's own locks as it must hold them: where each leaf sits and the state it commits to.
  const live = new Map();
  const lockRow = (s) => ({ position: s.index, value: String(s.lock.value), rho: hex(s.lock.rho), r: hex(s.lock.r), id: hex(s.lock.id), unlock: String(s.lock.unlock), next: String(s.lock.next) });
  const stages = [];
  const stage = (builds) => stages.push({ height: node.height, locks: [...live.values()].map(lockRow).sort((a, b) => a.position - b.position), builds });

  while (miner.credits.length < 14) miner.mine();
  miner.settle();
  const claims = [7, 7].map((n) => honestQClaim({ ledger, shares: miner.credits.splice(0, n), addr: own.addr, to: own, fee: 10n }));
  const claimed = mineIn(claims.map((c) => c.tx));
  const coins = claims.map((c) => ({ keys: alice, note: { ...c.note, d: own.d }, index: miner.placed(claimed, c.tx).positions.flat()[0] }));
  miner.settle();

  const lockBuild = (name, coin, locks, unit, fee, seed) => {
    const changeR = run(32, seed);
    const rand = sealRand(seed + 1);
    const filler = run(DELIVERY_CT_BYTES, seed + 4);
    const changeValue = coin.note.value - BigInt(locks) * lockUnitRho(unit) - fee;
    if (changeValue < 0n) throw new Error('qr_wallet_lock_coin');
    const cts = [sealNote({ to: own, value: changeValue, asset: SHE_ASSET, d: own.d, r: changeR, rand }), filler];
    const made = honestQLockTx({ ledger, inputs: [coin], locks, unit, owner: own.addr, changeAddr: own.addr, fee, cts, slotR: blind, changeR });
    const { tx, witness } = made;
    return {
      made,
      row: {
        name, kind: 'lock', positions: [coin.index], locks, unit, fee: String(fee),
        changeBlind: hex(changeR), seal: sealHex(rand), filler: hex(filler),
        anchor: hex(tx.anchor), nfs: tx.nfs.map(hex), lockCms: tx.lockCms.map(hex), changeCm: hex(tx.changeCm),
        core: hex(encodeLockCore(tx)), cts: tx.cts.map(hex), digest: hex(lockTxDigest(tx, BOOK)),
        change: String(changeValue),
        circuit: lockCircuitInputs(tx, witness, BOOK),
        fakeProof: hex(FAKE_PROOF), item: wire(tx),
      },
    };
  };
  const reserveBuild = (name, mode, held, { input, choice, second = false, fee, seed }) => {
    const outR = run(32, seed);
    const rand = sealRand(seed + 1);
    const args = { ledger, mode, lock: held, input, choice, second, addr: own.addr, fee, leafR: blind, outR };
    const probe = honestQReserve(args);
    const ct = sealNote({ to: own, value: probe.note.value, asset: SHE_ASSET, d: own.d, r: outR, rand });
    const made = honestQReserve({ ...args, ct });
    const { tx, witness } = made;
    return {
      made, held,
      row: {
        name, kind: 'reserve', mode, lock: held.index, input: input ? input.index : null, choice: choice ?? null, second, fee: String(fee),
        outBlind: hex(outR), seal: sealHex(rand),
        mint: String(made.mint), num: String(tx.num), value: String(made.note.value),
        core: hex(encodeReserveCore(tx)), ct: hex(tx.ct), digest: hex(reserveTxDigest(tx, BOOK)),
        circuit: reserveCircuitInputs(tx, witness, BOOK, made.mint),
        fakeProof: hex(FAKE_PROOF), item: wire(tx),
      },
    };
  };
  // A mined Reserve action: the lock moves to its new leaf (or is gone), and its note is a coin.
  const acted = (mined, b) => {
    const at = miner.placed(mined, b.made.tx);
    live.delete(b.held.index);
    const next = b.made.next ? { ...b.made.next, index: at.lockPositions[0] } : null;
    if (next) live.set(next.index, next);
    return { next, coin: { keys: alice, note: { ...b.made.note, d: own.d }, index: at.positions.flat()[0] } };
  };

  // Stage 0: both lock transactions.
  const l1 = lockBuild('two locks of pi SHE', coins[0], 2, 0, 100n, 0x20);
  const l2 = lockBuild('one lock of 5.17 SHE', coins[1], 1, 1, 100n, 0x50);
  stage([l1.row, l2.row]);
  const lockedIn = mineIn([l1.made.tx, l2.made.tx]);
  const made = [l1, l2].map((l) => {
    const at = miner.placed(lockedIn, l.made.tx);
    const states = honestLockStates({ built: l.made, positions: at.lockPositions, terms: lockedIn.r.lockTerms, keys: alice, d: own.d });
    for (const s of states) live.set(s.index, s);
    return { states, change: { keys: alice, note: { ...l.made.change, d: own.d }, index: at.positions.flat()[0] } };
  });
  const [p0, p1] = made[0].states;
  const [big] = made[1].states;
  miner.settle();
  // Until the first period the locks are held for in full has ended, and an anchor holds that.
  while (!((ledger.lastEndedPeriod(0) ?? -1n) >= p0.lock.next)) miner.mine();
  miner.settle();

  // Stage 1: two votes and a claim; a claim by the larger lock is built and not mined.
  const voteA = reserveBuild('vote up: a lock of pi SHE, its tag', 'vote', p0, { input: made[0].change, choice: 'up', fee: 50n, seed: 0x80 });
  const voteB = reserveBuild('vote down: the lock of 5.17 SHE, its second tag', 'vote', big, { input: made[1].change, choice: 'down', second: true, fee: 50n, seed: 0x90 });
  const claimC = reserveBuild('claim one period: a lock of pi SHE, no note in', 'claim', p1, { fee: 10n, seed: 0xa0 });
  const claimBig = reserveBuild('claim one period: the lock of 5.17 SHE', 'claim', big, { fee: 10n, seed: 0xb0 });
  stage([voteA.row, voteB.row, claimC.row, claimBig.row]);
  const actedIn = mineIn([voteA.made.tx, voteB.made.tx, claimC.made.tx]);
  const a = acted(actedIn, voteA);
  const b = acted(actedIn, voteB);
  const c = acted(actedIn, claimC);
  miner.settle();
  // A lock made in the epoch's cutoff is first held in full for a period of the next epoch.
  // When this epoch ends it may be withdrawn, and no period of its own has ended: nothing is
  // left to claim. (The wallet's lock builds are the rows of stage 0; this one is not a row.)
  while (miner.credits.length < 7) miner.mine();
  miner.settle();
  const claim3 = honestQClaim({ ledger, shares: miner.credits.splice(0, 7), addr: own.addr, to: own, fee: 10n });
  const claimed3 = mineIn([claim3.tx]);
  const coin3 = { keys: alice, note: { ...claim3.note, d: own.d }, index: miner.placed(claimed3, claim3.tx).positions.flat()[0] };
  miner.settle();
  while (ledger.height + 3 - ledger.reserveEpoch().start <= ledger.reserve.epochBlocks - ledger.reserve.cutoffBlocks) miner.mine();
  miner.settle();
  const l3 = lockBuild('a late lock of pi SHE', coin3, 1, 0, 100n, 0xf0);
  const lateIn = mineIn([l3.made.tx]);
  if (lateIn.r.lockTerms.next !== 16n || lateIn.r.lockTerms.unlock !== 1n) throw new Error('qr_wallet_lock_late');
  for (const s of honestLockStates({ built: l3.made, positions: miner.placed(lateIn, l3.made.tx).lockPositions, terms: lateIn.r.lockTerms, keys: alice, d: own.d })) live.set(s.index, s);
  miner.settle();
  // Until the epoch has ended: its locks are unlocked, and every period of it has ended.
  while (!ledger.reserveEpoch().waiting) miner.mine();
  miner.settle();

  // Stage 2: a withdrawal of each size, and the next claim of the lock that claimed.
  const outA = reserveBuild('withdraw: a lock of pi SHE', 'withdraw', a.next, { fee: 100n, seed: 0xc0 });
  const outB = reserveBuild('withdraw: the lock of 5.17 SHE, with a note in', 'withdraw', b.next, { input: b.coin, fee: 100n, seed: 0xd0 });
  const claimC2 = reserveBuild('claim the next period', 'claim', c.next, { fee: 10n, seed: 0xe0 });
  stage([outA.row, outB.row, claimC2.row]);
  const lastIn = mineIn([outA.made.tx, claimC2.made.tx]);
  acted(lastIn, outA);
  acted(lastIn, claimC2);
  miner.settle();
  stage([]);

  const blocks = Array.from({ length: node.height }, (_, i) => {
    const h = i + 1;
    const s = node.serveScan(h);
    if (!s.ok) throw new Error(`qr_wallet_lock_serve:${h}`);
    return { height: h, header: hex(node.headers(h, h)[0]), served: hex(wireEncode({ coinbase: s.coinbase, template: s.template, body: s.body, credits: s.credits })) };
  });
  return {
    about: 'The Reserve as the wallet uses it (C-1141): made by crypto/vectors/qr_wallet_lock.mjs with the shared builder kit, checked by crypto/qr_wallet_lock_vectors.test.js and wallet/test/qr_lock_test.dart',
    book: hex(BOOK),
    genesis: point(node.genesis),
    seed: hex(alice.seed),
    reserve: { epochBlocks: ledger.reserve.epochBlocks, graceBlocks: ledger.reserve.graceBlocks, cutoffBlocks: ledger.reserve.cutoffBlocks, voteBlocks: ledger.reserve.voteBlocks, initialRateBps: ledger.reserve.initialRateBps },
    blocks,
    stages,
  };
}

// The transaction a row of the vector holds: its core as the chain reads it, with its
// ciphertexts (a lock transaction's two, a Reserve action's one).
export function rowTx(row) {
  const bytes = (h) => Buffer.from(h, 'hex');
  if (row.kind === 'lock') return { ...decodeLockCore(bytes(row.core)), cts: row.cts.map(bytes) };
  return { ...decodeReserveCore(bytes(row.core)), ct: bytes(row.ct) };
}

export const VECTOR_FILE = path.join(path.dirname(fileURLToPath(import.meta.url)), 'qr_wallet_lock.json');

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  fs.writeFileSync(VECTOR_FILE, `${JSON.stringify(qrWalletLockVectors())}\n`);
  console.log(`wrote ${path.basename(VECTOR_FILE)}`);
}
