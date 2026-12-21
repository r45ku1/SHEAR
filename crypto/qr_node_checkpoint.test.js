// A node's checkpoint (security audit #2): a public network may pin one block of its chain,
// its height, id and the chain's work up to it (params.js pinnedCheckpoint). A node given a
// checkpoint follows no chain whose block at that height has another id: not a chain of
// headers it syncs (header_checkpoint), not a block on its tip (block_checkpoint), not a
// block it would hold off its tip (block_checkpoint: another block at that height, or, once its
// chain holds the pin, any block at or below that height, whose branch can never hold it), not a
// chain from genesis it would sync in place of its own (reorg_checkpoint), and not a stored
// chain it reopens. Mainnet pins block 224, the block the
// wallet pins (crypto/vectors/qr_mainnet_checkpoint.json holds headers 1 to 224), and a
// mainnet node takes a body without its proofs only on a chain that holds it, and with the work
// of 1,001 blocks at the genesis bits. crypto/qr_node_sync.test.js holds that a cheap chain of
// more than 1,000 blocks feeds a pinned node no body without its proofs.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';
import { pinnedGenesis, pinnedCheckpoint } from './qr/params.js';
import { decodeHeader, headerId } from './qr/block.js';
import { blockWork } from './qr/share_dag.js';
import { walletKeys, devNode, honestNodeMiner } from './qr/dev_kit.js';
import { DiskStore } from './qr/store.js';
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

test('a mainnet Sentinel is given the pin, and keeps the floor of 1,001 blocks at the genesis bits for a body without its proofs', () => {
  const pin = pinnedCheckpoint('mainnet');
  const net = networkOf({ network: 'mainnet', book: 'shear-mainnet-q1' });
  assert.equal(net.checkpoint.height, pin.height);
  assert.ok(net.checkpoint.id.equals(pin.id));
  assert.equal(net.checkpoint.work, pin.work);
  // The pin's own work is below any chain that holds it, so it guards nothing above it: the floor
  // stays the network's (Owner card D1, option A), 131,203,072, which the chain passed live.
  assert.equal(net.minPrunedWork, 131_203_072n);
  assert.ok(net.minPrunedWork > pin.work);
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

test('a pinned node does not hold a heavier branch that leaves the pinned block, and its best work stays', () => {
  const { a, b, blocksA, blocksB } = twoChains();
  const n = devNode({ clock: ahead(), checkpoint: pinOf(a, 3) });
  for (const blk of blocksA.slice(1)) assert.equal(n.node.acceptBlock(blk).ok, true);
  const best = n.node.bestWork;
  // b's block 3 is another block at the pinned height: refused, not held.
  assert.deepEqual(n.node.acceptBlock(blocksB[3]), { ok: false, reason: 'block_checkpoint', index: -1 });
  // The rest of b's branch builds on it, so the node has no parent for it.
  for (const blk of blocksB.slice(4)) assert.equal(n.node.acceptBlock(blk).reason, 'block_orphan');
  assert.equal(n.node.side.size, 0);
  assert.equal(n.node.bestWork, best);
  assert.ok(n.node.tip.id.equals(a.node.tip.id));
  // With no pin, the same branch is taken.
  const free = devNode({ clock: ahead() });
  for (const blk of blocksA.slice(1)) assert.equal(free.node.acceptBlock(blk).ok, true);
  for (const blk of blocksB.slice(3)) free.node.acceptBlock(blk);
  assert.ok(free.node.tip.id.equals(b.node.tip.id));
});

test('a node whose chain holds the pin, exactly at its height or above, holds no block at or below that height off its tip', () => {
  const { a, blocksA, blocksB } = twoChains();
  // Pinned at a's block 4; b's block 3 forks below it.
  for (const top of [4, 5]) {
    const n = devNode({ clock: ahead(), checkpoint: pinOf(a, 4) });
    for (const blk of blocksA.slice(1, top + 1)) assert.equal(n.node.acceptBlock(blk).ok, true);
    const best = n.node.bestWork;
    assert.deepEqual(n.node.acceptBlock(blocksB[3]), { ok: false, reason: 'block_checkpoint', index: -1 }, `tip ${top}`);
    assert.equal(n.node.side.size, 0);
    assert.equal(n.node.bestWork, best);
  }
  // Below the pinned height the same block is held, as any branch is.
  const low = devNode({ clock: ahead(), checkpoint: pinOf(a, 4) });
  for (const blk of blocksA.slice(1, 4)) assert.equal(low.node.acceptBlock(blk).ok, true);
  const said = low.node.acceptBlock(blocksB[3]);
  assert.equal(said.ok, true, JSON.stringify(said));
});

test('a pinned node below the pinned height holds no branch with another block there', () => {
  const { a, blocksA, blocksB } = twoChains();
  // Pinned at a's block 4; the node holds a's blocks 1 to 3, below the pin.
  const n = devNode({ clock: ahead(), checkpoint: pinOf(a, 4) });
  for (const blk of blocksA.slice(1, 4)) assert.equal(n.node.acceptBlock(blk).ok, true);
  const said = blocksB.slice(3).map((blk) => n.node.acceptBlock(blk));
  assert.deepEqual(said[1], { ok: false, reason: 'block_checkpoint', index: -1 }, JSON.stringify(said.map((r) => r.reason ?? 'ok')));
  assert.ok(said.slice(2).every((r) => r.reason === 'block_orphan'));
  assert.ok(n.node.tip.id.equals(headerId(blocksA[3].header)));
  // A branch that holds the pinned block is followed as before: a's block 4 on the node's tip.
  assert.equal(n.node.acceptBlock(blocksA[4]).ok, true);
});

test('a node whose chain holds the pin syncs no heavier chain from genesis that ends below the pinned height', () => {
  const day = 86_400_000n;
  const far = () => ({ ms: 1_800_000_000_000n + 30n * day });
  // a: six blocks a day apart, each at the least work; pinned at its block 4.
  const a = devNode({ clock: far() });
  const minerA = honestNodeMiner({ node: a.node, keys: walletKeys(), clock: a.clock });
  for (let i = 0; i < 6; i++) minerA.mine({ timeMs: a.node.tip.timeMs + day });
  // c: three blocks 90 seconds apart from genesis, more work than all of a, ending below 4.
  const c = devNode({ clock: far() });
  const minerC = honestNodeMiner({ node: c.node, keys: walletKeys(), clock: c.clock });
  for (let i = 0; i < 3; i++) minerC.mine({ timeMs: c.node.tip.timeMs + 90_000n });
  assert.ok(c.node.work > a.node.work);
  const n = devNode({ clock: far(), checkpoint: pinOf(a, 4) });
  assert.equal(n.node.syncChain(a.node.headers(1, 6), (h) => a.node.serve(h)).ok, true);
  const best = n.node.bestWork;
  assert.deepEqual(n.node.syncChain(c.node.headers(1, 3), (h) => c.node.serve(h)), { ok: false, reason: 'reorg_checkpoint', height: 3 });
  assert.ok(n.node.tip.id.equals(a.node.tip.id));
  assert.equal(n.node.bestWork, best);
  // With no pin, the heavier chain is taken.
  const free = devNode({ clock: far() });
  assert.equal(free.node.syncChain(a.node.headers(1, 6), (h) => a.node.serve(h)).ok, true);
  assert.equal(free.node.syncChain(c.node.headers(1, 3), (h) => c.node.serve(h)).ok, true);
  assert.ok(free.node.tip.id.equals(c.node.tip.id));
});

test('a pinned node reopens its stored chain only up to a block at the pinned height that is not the pinned one', () => {
  const { a, b, blocksA } = twoChains();
  const dir = mkdtempSync(join(tmpdir(), 'qr-checkpoint-'));
  try {
    const d = devNode({ clock: ahead(), store: new DiskStore({ dir }) });
    for (const blk of blocksA.slice(1)) assert.equal(d.node.acceptBlock(blk).ok, true);
    d.node.close();
    // Opened with b's block 3 pinned: the stored chain stops at block 2, and goes on from there.
    const other = devNode({ clock: ahead(), store: new DiskStore({ dir }), checkpoint: pinOf(b, 3) });
    assert.equal(other.node.height, 2);
    assert.ok(other.node.tip.id.equals(headerId(blocksA[2].header)));
    other.node.close();
    // Opened again with a's block 3 pinned: what is stored holds it, and the node is at 2 still.
    const own = devNode({ clock: ahead(), store: new DiskStore({ dir }), checkpoint: pinOf(a, 3) });
    assert.equal(own.node.height, 2);
    own.node.close();
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
  // A stored chain that holds the pin opens whole.
  const dir2 = mkdtempSync(join(tmpdir(), 'qr-checkpoint-'));
  try {
    const d = devNode({ clock: ahead(), store: new DiskStore({ dir: dir2 }) });
    for (const blk of blocksA.slice(1)) assert.equal(d.node.acceptBlock(blk).ok, true);
    d.node.close();
    const own = devNode({ clock: ahead(), store: new DiskStore({ dir: dir2 }), checkpoint: pinOf(a, 3) });
    assert.equal(own.node.height, 5);
    own.node.close();
  } finally {
    rmSync(dir2, { recursive: true, force: true });
  }
});

test('a checkpoint is a height of one or more, a 48-byte id and the work up to it', () => {
  const id = Buffer.alloc(48, 7);
  for (const checkpoint of [{ height: 0, id, work: 1n }, { height: 3, id: Buffer.alloc(32), work: 1n }, { height: 3, id, work: 0n }, { height: 3, id, work: 1 }, { height: 3, id }, { height: 3, id, work: 1n, more: 1 }, { height: 3.5, id, work: 1n }, { height: '3', id, work: 1n }, { height: 3, id: id.toString('hex'), work: 1n }, { height: 3, id: [...id], work: 1n }]) {
    assert.throws(() => devNode({ checkpoint }), /qr_node/, JSON.stringify(Object.keys(checkpoint)));
  }
  assert.equal(devNode({ checkpoint: null }).node.checkpoint, null);
});
