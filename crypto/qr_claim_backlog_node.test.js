// A backlog of claims and the block builder (builder policy, not a consensus rule). A claim is
// one large proof, and a block's room holds about ten. When claims wait in number and pay more
// levy per byte than the payments waiting beside them, a builder that only followed the rate
// would name claims alone, block after block, and the payments would wait for the backlog to
// clear. The builder gives claims at most half of a block's room while other transactions
// wait; room the others do not use still goes to claims, so a backlog clears as fast as before
// when nothing else waits.
import test from 'node:test';
import assert from 'node:assert/strict';
import * as mempool from './qr/mempool.js';
import { QCLAIM_KIND } from './qr/dins.js';
import { sizeMedian, SIZE_FLOOR_BYTES } from './qr/params.js';
import { claimTxBytes } from './qr/dins.js';
import { walletKeys, devNode, honestNodeMiner, honestQClaim, honestQTx, referenceProofBytes } from './qr/dev_kit.js';

const CLAIMS = 14;
const PAYMENTS = 4;

// A node whose mempool holds `payments` payments at a low rate and CLAIMS claims at a high one.
function backlog(payments) {
  const { node, clock } = devNode({ mempoolBytes: 4 * SIZE_FLOOR_BYTES });
  const { ledger } = node;
  const keys = walletKeys();
  const miner = honestNodeMiner({ node, keys, clock });
  while (miner.credits.length < CLAIMS + payments) miner.mine();
  miner.settle();
  const to = keys.address(0);
  // A coin for each payment: a claim of one share, mined and under an anchor.
  const coins = [];
  if (payments > 0) {
    const made = Array.from({ length: payments }, () => honestQClaim({ ledger, shares: miner.credits.splice(0, 1), addr: to.addr, fee: 10n }));
    for (const c of made) assert.deepEqual(node.submitTx(c.tx), { ok: true });
    const mined = miner.mineIn(made.map((c) => c.tx), { limit: ledger.blockBytesLimit() });
    miner.settle();
    made.forEach((c) => coins.push({ keys, note: { ...c.note, d: to.d }, index: miner.placed(mined, c.tx).positions[0] }));
  }
  const pays = coins.map((coin, i) => honestQTx({
    ledger, inputs: [coin], fee: 100n,
    outputs: [{ addr: walletKeys().address(0).addr, value: 400n }, { addr: keys.address(10 + i).addr, value: coin.note.value - 500n }],
  }).tx);
  const claims = Array.from({ length: CLAIMS }, () => honestQClaim({ ledger, shares: miner.credits.splice(0, 1), addr: to.addr, fee: 50_000n }).tx);
  for (const tx of [...claims, ...pays]) assert.deepEqual(node.submitTx(tx), { ok: true });
  const room = Math.min(sizeMedian(ledger.sizes), ledger.blockBytesLimit());
  const bytes = (tx) => node.mempool.entries.find((e) => e.tx === tx).bytes;
  return { node, ledger, miner, pays, claims, room, bytes };
}

test('claims waiting in number do not keep payments out of a block, though they pay more a byte', () => {
  const { node, ledger, miner, pays, claims, room, bytes } = backlog(PAYMENTS);
  const claimBytes = claimTxBytes(claims[0], referenceProofBytes);
  assert.equal(bytes(claims[0]), claimBytes);
  assert.ok(CLAIMS * claimBytes > room, 'more claims wait than one block holds');
  // Each claim pays more levy per byte than each payment: by the rate alone they come first.
  assert.ok(50_000n * BigInt(bytes(pays[0])) > 100n * BigInt(claimBytes));

  const named = node.mempool.select(room);
  for (const tx of pays) assert.ok(named.includes(tx), 'a waiting payment is named');
  assert.equal(mempool.CLAIM_ROOM_DIVISOR, 2);
  const namedClaims = named.filter((tx) => tx.kind === QCLAIM_KIND);
  // The claims' half first, and what the payments leave of the other half as well.
  const used = named.reduce((sum, tx) => sum + bytes(tx), 0);
  assert.ok(namedClaims.length >= Math.floor(room / 2 / claimBytes));
  assert.ok(used <= room);
  assert.ok(room - used < claimBytes, 'no room a waiting claim could use is left empty');

  // The block that holds what was named is one the node takes: its order is the chain's.
  const mined = miner.mineIn(pays);
  assert.equal(mined.r.ok, true);
  const minedClaims = mined.txs.filter((tx) => tx.kind === QCLAIM_KIND).length;
  assert.ok(minedClaims >= Math.floor(room / 2 / claimBytes) && minedClaims <= namedClaims.length, `${minedClaims} claims beside the payments`);
  for (const tx of pays) assert.ok(!node.mempool.entries.some((e) => e.tx === tx));
});

test('with more payments than half a block holds, claims keep to their half and the rate orders the rest', () => {
  const { node, pays, claims, room, bytes } = backlog(8);
  const claimBytes = bytes(claims[0]);
  const named = node.mempool.select(room);
  const namedClaims = named.filter((tx) => tx.kind === QCLAIM_KIND);
  const namedPays = named.filter((tx) => tx.kind !== QCLAIM_KIND);
  assert.ok(pays.reduce((sum, tx) => sum + bytes(tx), 0) > room / 2, 'the payments alone pass half the room');
  assert.equal(namedClaims.length, Math.floor(room / 2 / claimBytes), 'claims take their half, whole claims only');
  assert.ok(namedClaims.length * claimBytes <= room / 2);
  // Every payment that fits beside them is named.
  const left = room - namedClaims.length * claimBytes;
  assert.equal(namedPays.length, Math.min(pays.length, Math.floor(left / bytes(pays[0]))));
});

test('with no payment waiting, claims fill the block as before', () => {
  const { node, claims, room, bytes } = backlog(0);
  const named = node.mempool.select(room);
  assert.ok(named.every((tx) => tx.kind === QCLAIM_KIND));
  assert.equal(named.length, Math.min(CLAIMS, Math.floor(room / bytes(claims[0]))));
});
