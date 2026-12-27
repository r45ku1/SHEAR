// The parts of a block are checked whole (share_dag.js sharesWhole). Honest blocks come from
// the shared builder kit, and each other share breaks one named field.
import test from 'node:test';
import assert from 'node:assert/strict';
import { decodeHeader } from './qr/block.js';
import * as shareDag from './qr/share_dag.js';
import { walletKeys, devNode, honestNodeMiner, honestDagShare, attackDagWire } from './qr/dev_kit.js';

const give = (to, block) => {
  const { timeMs } = decodeHeader(block.header);
  if (to.clock.ms < timeMs) to.clock.ms = timeMs;
  return to.node.acceptBlock(block);
};
const flipped = (b) => Buffer.concat([b.subarray(0, -1), Buffer.from([b[b.length - 1] ^ 1])]);
const other = (s) => attackDagWire(s, 'coinbase', (cb) => attackDagWire(cb, 'commitment', flipped));
const more = (x) => attackDagWire(x, 'more', () => 1n);
// Node a on a chain of its own one block past the fork, and node b's two blocks from the fork,
// each with one share and one seat: the branch with more work.
function branches() {
  const a = devNode();
  const b = devNode();
  const bob = walletKeys();
  a.miner = honestNodeMiner({ node: a.node, keys: walletKeys(), clock: a.clock });
  b.miner = honestNodeMiner({ node: b.node, keys: walletKeys(), clock: b.clock });
  const share = () => honestDagShare({ dag: b.node.dag, keys: bob, tier: 1, template: { ...b.node.block(b.node.height).template } });
  const first = a.miner.mine();
  assert.equal(give(b, first.block).ok, true);
  const seating = b.miner.mine({ seats: [share()] });
  assert.equal(give(a, seating.block).ok, true);
  const fork = a.node.height;
  const a1 = a.miner.mine();
  const branch = [b.miner.mine({ seats: [share()] }), b.miner.mine({ seats: [share()] })];
  for (const m of branch) assert.deepEqual([m.block.shares.length, m.block.seats.length], [1, 1]);
  return { a, b, fork, branch, chain: [first, seating, a1, ...branch].map((m) => m.block) };
}

test('sharesWhole tells a list of whole shares from one with a part changed, a part more, or no share in it', () => {
  const { sharesWhole } = shareDag;
  const { branch: [{ block }] } = branches();
  assert.equal(sharesWhole([]), true);
  for (const list of [block.shares, block.seats, [...block.shares, ...block.seats]]) assert.equal(sharesWhole(list), true);
  for (const s of [other(block.seats[0]), more(block.seats[0]), attackDagWire(block.seats[0], 'coinbase', more), null, 1, {}]) assert.equal(sharesWhole([...block.shares, s]), false);
  for (const list of [null, undefined, {}, 'x']) assert.equal(sharesWhole(list), false);
});
