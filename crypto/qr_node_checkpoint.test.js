// A node's checkpoint (security audit #2): a public network may pin one block of its chain,
// its height, id and the chain's work up to it (params.js pinnedCheckpoint). A node given a
// checkpoint follows no chain whose block at that height has another id: not a chain of
// headers it syncs (header_checkpoint), not a block on its tip (block_checkpoint), not a
// branch it would reorganise to (reorg_checkpoint). Mainnet pins block 224, the block the
// wallet pins (crypto/vectors/qr_mainnet_checkpoint.json holds headers 1 to 224), and a
// mainnet node takes a body without its proofs only on a chain that holds it, with the work
// of the chain up to it as the floor. crypto/qr_node_sync.test.js holds that a cheap chain of
// more than 1,000 blocks feeds a pinned node no body without its proofs.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';
import { pinnedGenesis, pinnedCheckpoint } from './qr/params.js';
import { decodeHeader, headerId } from './qr/block.js';
import { blockWork } from './qr/share_dag.js';
import { walletKeys, devNode, honestNodeMiner } from './qr/dev_kit.js';
import { networkOf } from '../sentinel/src/sentinel.js';

const here = dirname(fileURLToPath(import.meta.url));
const vector = JSON.parse(readFileSync(join(here, 'vectors/qr_mainnet_checkpoint.json'), 'utf8'));

test('mainnet pins block 224 with the work of the chain up to it, as the headers vector gives them', () => {
  const pin = pinnedCheckpoint('mainnet');
  assert.ok(pin !== null);
  let prev = pinnedGenesis('mainnet').id;
  let work = 0n;
  for (const hx of vector.headers) {
    const bytes = Buffer.from(hx, 'hex');
    const h = decodeHeader(bytes);
    assert.ok(h.prev.equals(prev));
    work += blockWork(h.bits);
    prev = headerId(bytes);
  }
  assert.equal(vector.headers.length, 224);
  assert.deepEqual({ height: pin.height, id: pin.id.toString('hex'), work: pin.work }, { height: 224, id: prev.toString('hex'), work });
  // The node's pin is the wallet's (wallet/lib/shear_checkpoint.dart).
  const dart = readFileSync(join(here, '../wallet/lib/shear_checkpoint.dart'), 'utf8');
  assert.ok(dart.includes(`height: ${pin.height},`) && dart.includes(`hashHex: '${prev.toString('hex')}'`));
  // The bytes are the caller's own.
  pin.id[0] ^= 1;
  assert.equal(pinnedCheckpoint('mainnet').id.toString('hex'), prev.toString('hex'));
  assert.equal(pinnedCheckpoint('testnet'), null);
  assert.throws(() => pinnedCheckpoint('regtest'), /qr_network/);
});

test('a mainnet Sentinel is given the pin, and the work up to it is its floor for a body without its proofs', () => {
  const pin = pinnedCheckpoint('mainnet');
  const net = networkOf({ network: 'mainnet', book: 'shear-mainnet-q1' });
  assert.equal(net.checkpoint.height, pin.height);
  assert.ok(net.checkpoint.id.equals(pin.id));
  assert.equal(net.checkpoint.work, pin.work);
  assert.equal(net.minPrunedWork, pin.work);
});

const ahead = () => ({ ms: 1_800_000_000_000n + 86_400_000n });

// Two chains from one genesis: `a` of blocks 90 seconds apart, and `b`, which takes a's first
// two blocks and goes on faster, so that its branch soon has more work. Every block is kept
// as a node takes it.
function twoChains() {
  const a = devNode();
  const blocksA = [null];
  const minerA = honestNodeMiner({ node: a.node, keys: walletKeys(), clock: a.clock });
  for (let i = 0; i < 5; i++) blocksA.push(minerA.mine().block);
  // (b's clock stands past a's blocks: a node takes no header from its future.)
  const b = devNode({ clock: ahead() });
  for (const blk of blocksA.slice(1, 3)) assert.equal(b.node.acceptBlock(blk).ok, true);
  const blocksB = blocksA.slice(0, 3);
  const minerB = honestNodeMiner({ node: b.node, keys: walletKeys(), clock: b.clock });
  for (let i = 0; i < 8; i++) blocksB.push(minerB.mine({ timeMs: b.node.tip.timeMs + 10_000n }).block);
  assert.ok(b.node.work > a.node.work);
  assert.ok(!headerId(blocksA[3].header).equals(headerId(blocksB[3].header)));
  return { a, b, blocksA, blocksB };
}
const pinOf = (x, height) => ({ height, id: headerId(x.node.headers(height, height)[0]), work: x.node.store.head(height).work });

test('a pinned node syncs no chain of headers with another block at the pinned height', () => {
  const { a, b } = twoChains();
  const checkpoint = pinOf(a, 3);
  const n = devNode({ clock: ahead(), checkpoint });
  assert.deepEqual(n.node.syncChain(b.node.headers(1, b.node.height), (h) => b.node.serve(h)), { ok: false, reason: 'header_checkpoint', height: 3 });
  assert.equal(n.node.height, 0);
  assert.equal(n.node.syncChain(a.node.headers(1, a.node.height), (h) => a.node.serve(h)).ok, true);
  assert.ok(n.node.tip.id.equals(a.node.tip.id));
  // A node with no pin takes the heavier chain.
  const free = devNode({ clock: ahead() });
  assert.equal(free.node.syncChain(b.node.headers(1, b.node.height), (h) => b.node.serve(h)).ok, true);
});

test('a pinned node takes no other block at the pinned height on its tip', () => {
  const { a, blocksA, blocksB } = twoChains();
  const n = devNode({ clock: ahead(), checkpoint: pinOf(a, 3) });
  for (const blk of blocksA.slice(1, 3)) assert.equal(n.node.acceptBlock(blk).ok, true);
  assert.deepEqual(n.node.acceptBlock(blocksB[3]), { ok: false, reason: 'block_checkpoint', index: -1 });
  assert.equal(n.node.height, 2);
  assert.equal(n.node.acceptBlock(blocksA[3]).ok, true);
});

test('a pinned node does not reorganise to a heavier branch that leaves the pinned block', () => {
  const { a, b, blocksA, blocksB } = twoChains();
  const n = devNode({ clock: ahead(), checkpoint: pinOf(a, 3) });
  for (const blk of blocksA.slice(1)) assert.equal(n.node.acceptBlock(blk).ok, true);
  const said = blocksB.slice(3).map((blk) => n.node.acceptBlock(blk));
  assert.ok(said.some((r) => r.reason === 'reorg_checkpoint'), JSON.stringify(said.map((r) => r.reason ?? 'ok')));
  assert.ok(n.node.tip.id.equals(a.node.tip.id));
  // With no pin, the same branch is taken.
  const free = devNode({ clock: ahead() });
  for (const blk of blocksA.slice(1)) assert.equal(free.node.acceptBlock(blk).ok, true);
  for (const blk of blocksB.slice(3)) free.node.acceptBlock(blk);
  assert.ok(free.node.tip.id.equals(b.node.tip.id));
});

test('a pinned node below the pinned height does not reorganise to a branch with another block there', () => {
  const { a, blocksA, blocksB } = twoChains();
  // Pinned at a's block 4; the node holds a's blocks 1 to 3, below the pin.
  const n = devNode({ clock: ahead(), checkpoint: pinOf(a, 4) });
  for (const blk of blocksA.slice(1, 4)) assert.equal(n.node.acceptBlock(blk).ok, true);
  const said = blocksB.slice(3).map((blk) => n.node.acceptBlock(blk));
  assert.ok(said.some((r) => r.reason === 'reorg_checkpoint'), JSON.stringify(said.map((r) => r.reason ?? 'ok')));
  assert.ok(n.node.tip.id.equals(headerId(blocksA[3].header)));
  // A branch that holds the pinned block is followed as before: a's block 4 on the node's tip.
  assert.equal(n.node.acceptBlock(blocksA[4]).ok, true);
});

test('a checkpoint is a height of one or more, a 48-byte id and the work up to it', () => {
  const id = Buffer.alloc(48, 7);
  for (const checkpoint of [{ height: 0, id, work: 1n }, { height: 3, id: Buffer.alloc(32), work: 1n }, { height: 3, id, work: 0n }, { height: 3, id, work: 1 }, { height: 3, id }, { height: 3, id, work: 1n, more: 1 }]) {
    assert.throws(() => devNode({ checkpoint }), /qr_node/, JSON.stringify(Object.keys(checkpoint)));
  }
  assert.equal(devNode({ checkpoint: null }).node.checkpoint, null);
});
