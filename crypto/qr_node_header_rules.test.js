// What a node checks of headers given it beside its own chain (crypto/qr/node.js checkHeaders;
// qr_node_own_headers.test.js holds which of them it hashes): a header of its own chain after
// one that is not its parent, a time or a difficulty the rule does not give, and a header whose
// hash cannot be made.
import test from 'node:test';
import assert from 'node:assert/strict';
import { decodeHeader } from './qr/block.js';
import { walletKeys, devNode, devShareHash, honestNodeMiner, attackHeader } from './qr/dev_kit.js';

const N = 6;
const FORK = 3;
function chains() {
  const mine = (x, count) => {
    const miner = honestNodeMiner({ node: x.node, keys: walletKeys(), clock: x.clock });
    return Array.from({ length: count }, () => miner.mine().block);
  };
  const a = devNode();
  const own = mine(a, N);
  const b = devNode();
  b.clock.ms = a.clock.ms;
  for (const block of own.slice(0, FORK)) assert.equal(b.node.acceptBlock(block).ok, true);
  const other = mine(b, 1)[0];
  if (b.clock.ms > a.clock.ms) a.clock.ms = b.clock.ms;
  return { node: a.node, own: own.map((x) => x.header), other: other.header };
}
const said = ({ ok, reason, height }) => ({ ok, reason, height });

test('the node\'s own header at its own height is refused after a header that is not its parent', () => {
  const { node, own, other } = chains();
  assert.equal(node.checkHeaders([other], FORK).ok, true);
  assert.deepEqual(said(node.checkHeaders([other, own[FORK + 1]], FORK)), { ok: false, reason: 'header_prev', height: FORK + 2 });
});

test('a header at a time or a difficulty the rule does not give is refused at no hash', () => {
  const { node, own } = chains();
  let made = 0;
  const hash = node.dag.shareHash;
  node.dag.shareHash = (h) => { made += 1; return hash(h); };
  const early = attackHeader(own[FORK], 'timeMs', () => decodeHeader(own[FORK - 1]).timeMs - 3_600_000n);
  assert.deepEqual(said(node.checkHeaders([early], FORK)), { ok: false, reason: 'share_time', height: FORK + 1 });
  const easy = attackHeader(own[FORK], 'bits', (b) => b - 1);
  assert.deepEqual(said(node.checkHeaders([easy], FORK)), { ok: false, reason: 'share_bits', height: FORK + 1 });
  assert.equal(made, 0);
});

test('a header whose hash cannot be made is not taken', () => {
  const { node, other } = chains();
  node.dag.shareHash = () => { throw new Error('no hash'); };
  assert.deepEqual(said(node.checkHeaders([other], FORK)), { ok: false, reason: 'pow_error', height: FORK + 1 });
  assert.equal(devShareHash(other).length, 32);
});
