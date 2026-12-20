// A claim of 26 shares on a node (whitepaper section 5, Claiming privately): it is built once
// its shares are under an anchor, is taken by the node, and mints one note. That note can be
// spent only once an anchor holds it: a wallet does not show it as Spendable before then.
// The Public Supply Audit of the chain it is on stays exact: difference 0.
import test from 'node:test';
import assert from 'node:assert/strict';
import { CLAIM_SLOTS } from './qr/dins.js';
import { auditSupply } from './qr/supply.js';
import { walletKeys, devNode, honestNodeMiner, honestQClaim, honestQTx } from './qr/dev_kit.js';

test('a 26-share claim is mined, its note is spendable only after an anchor, and the supply audit is exact', async () => {
  const { node, clock } = devNode();
  const { ledger } = node;
  const keys = walletKeys();
  const miner = honestNodeMiner({ node, keys, clock });
  while (miner.credits.length < CLAIM_SLOTS) miner.mine();
  // Credited, but under no anchor yet: no claim can be built on the newest shares.
  const unanchored = () => miner.credits.some((c) => c.index >= (ledger.newestAnchor() ?? { claimSize: 0 }).claimSize);
  if (unanchored()) assert.throws(() => honestQClaim({ ledger, shares: miner.credits.slice(-CLAIM_SLOTS), addr: keys.address(0).addr, fee: 10n }), /qr_build_unanchored/);
  miner.settle();

  const shares = miner.credits.splice(0, CLAIM_SLOTS);
  const credit = shares.reduce((sum, x) => sum + x.share.amount, 0n);
  const to = keys.address(0);
  const claim = honestQClaim({ ledger, shares, addr: to.addr, fee: 10n });
  assert.equal(CLAIM_SLOTS, 26);
  assert.equal(claim.tx.nfs.length, 26);
  assert.equal(claim.witness.slots.filter((x) => !x.dummy).length, 26);
  assert.equal(claim.note.value, credit - 10n);

  const notes = ledger.tree.size;
  assert.deepEqual(node.submitTx(claim.tx), { ok: true });
  assert.equal(ledger.tree.size, notes, 'waiting in the mempool, the claim has minted nothing');
  const mined = miner.mineIn([claim.tx], { limit: ledger.blockBytesLimit() });
  assert.equal(mined.txs.length, 1);
  assert.equal(ledger.tree.size, notes + 1);

  // In a block, under no anchor yet: a spend of the note cannot be built.
  const coin = { keys, note: { ...claim.note, d: to.d }, index: miner.placed(mined, claim.tx).positions[0] };
  const spend = () => honestQTx({
    ledger, inputs: [coin], fee: 100n,
    outputs: [{ addr: walletKeys().address(0).addr, value: 1_000n }, { addr: keys.address(1).addr, value: coin.note.value - 1_100n }],
  });
  assert.throws(spend, /qr_build_unanchored/);
  miner.settle();
  const paid = spend();
  assert.deepEqual(node.submitTx(paid.tx), { ok: true });
  assert.equal(miner.mineIn([paid.tx], { limit: ledger.blockBytesLimit() }).txs.length, 1);
  // The same shares again: refused.
  const again = honestQClaim({ ledger, shares: shares.slice(0, 1), addr: to.addr, fee: 10n });
  assert.equal(node.submitTx(again.tx).ok, false);
  miner.settle();

  const pub = await node.supplyAudit();
  assert.equal(pub.status, 'verified', `${pub.check} at ${pub.at}`);
  assert.equal(pub.circulating, pub.potEmitted + pub.hashBonusEmitted + pub.lockedReturnMinted - pub.burned);
  const out = auditSupply({ network: node.network, fetch: (h) => node.block(h), published: pub });
  assert.deepEqual([out.status, out.height, out.difference], ['verified', node.height, 0n]);
});
