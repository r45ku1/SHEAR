// One proof of work, one hash (crypto/qr/node.js, C-853 item 11). The proof-of-work hash of a
// header is the dear part of every check of a header or a share, and it is the same whenever
// it is made. A node makes it once: a block that comes does not make it hash the shares it
// holds again, a chain it syncs is hashed when its headers are checked and not again when
// its blocks are applied, and a block told by its header first is hashed once.
import test from 'node:test';
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
import { HASH_MEMO } from './qr/node.js';
import { CLEAR_WITNESS, HASH_ANEW } from './qr/ledger.js';
import { walletKeys, devNode, devShareHash, honestNodeMiner, honestDagShare } from './qr/dev_kit.js';

// A node that counts the hashes it makes.
function counting(opts = {}) {
  const hashes = { n: 0, fail: false };
  const made = devNode({
    ...opts,
    shareHash: (header) => {
      if (hashes.fail) throw new Error('no hash now');
      hashes.n += 1;
      return devShareHash(header);
    },
  });
  return { ...made, hashes };
}
function cost(x, fn) {
  const before = x.hashes.n;
  const r = fn();
  return [r, x.hashes.n - before];
}
// A chain of `blocks` blocks on a node of its own, with its miner: what other nodes are given.
function source(blocks) {
  const s = devNode();
  s.miner = honestNodeMiner({ node: s.node, keys: walletKeys(), clock: s.clock });
  s.mined = [];
  for (let i = 0; i < blocks; i++) s.mined.push(s.miner.mine().block);
  return s;
}
function follow(x, s) {
  x.clock.ms = s.clock.ms;
  for (const block of s.mined) assert.equal(x.node.acceptBlock(block).ok, true);
}

test('a block that comes does not make a node hash the shares it holds again', () => {
  const s = source(3);
  const x = counting();
  follow(x, s);
  // Six shares, made elsewhere, into the node's pool: each is hashed once, when it comes.
  const timeMs = s.node.tip.timeMs + 60_000n;
  s.clock.ms = timeMs;
  x.clock.ms = timeMs;
  const made = s.node.candidate({ timeMs, seats: [] });
  const shares = Array.from({ length: 6 }, () => honestDagShare({ dag: s.node.dag, keys: walletKeys(), tier: 1, template: made.template, timeMs }));
  for (const share of shares) assert.deepEqual(cost(x, () => x.node.submitShare(share.wire).ok), [true, 1]);
  // A share it holds, offered again: no hash.
  assert.deepEqual(cost(x, () => x.node.submitShare(shares[0].wire).reason), ['share_known', 0]);
  // A block comes (it seats none of them): one hash, its own header's.
  const block = s.miner.mine().block;
  x.clock.ms = s.clock.ms;
  assert.deepEqual(cost(x, () => x.node.acceptBlock(block).ok), [true, 1]);
  assert.equal(x.node.shares.size, 6);
  // What the node would mine next seats them all: no hash.
  const next = cost(x, () => x.node.candidate({ timeMs: x.node.tip.timeMs + 90_000n }));
  assert.deepEqual([next[0].ok, next[0].template !== undefined, next[0].seats.length, next[1]], [true, true, 6, 0]);
  // The next block, which seats them (R163, SY-15 A), costs its own hash alone; the node keeps
  // them in its pool until a block commits them.
  const seating = s.miner.mine({ seats: shares }).block;
  assert.deepEqual([seating.seats.length, seating.shares.length], [6, 0]);
  x.clock.ms = s.clock.ms;
  assert.deepEqual(cost(x, () => x.node.acceptBlock(seating).ok), [true, 1]);
  assert.equal(x.node.shares.size, 6);
  // And the block after it, which commits them, costs its own hash alone as well.
  const committing = s.miner.mine().block;
  assert.deepEqual([committing.shares.length, committing.seats.length], [6, 0]);
  x.clock.ms = s.clock.ms;
  assert.deepEqual(cost(x, () => x.node.acceptBlock(committing).ok), [true, 1]);
  assert.equal(x.node.shares.size, 0);
});

test('a chain is hashed when its headers are checked, and not again when its blocks are applied', () => {
  const s = source(12);
  const headers = s.node.headers(1, 12);
  const fetch = (h) => s.node.serve(h);
  // Headers first, as a peer gives them, then the blocks: twelve hashes in all.
  const x = counting();
  x.clock.ms = s.clock.ms;
  const [checked, first] = cost(x, () => x.node.checkHeaders(headers, 0));
  assert.deepEqual([checked.ok, first], [true, 12]);
  assert.deepEqual(cost(x, () => x.node.syncChain(checked.run, fetch).ok), [true, 0]);
  assert.equal(x.node.height, 12);
  // The headers and the blocks in one call: twelve as well.
  const y = counting();
  y.clock.ms = s.clock.ms;
  assert.deepEqual(cost(y, () => y.node.syncChain(headers, fetch).ok), [true, 12]);
  // A block told by its header first: one hash for the header and the block.
  const block = s.miner.mine().block;
  x.clock.ms = s.clock.ms;
  assert.deepEqual(cost(x, () => x.node.checkHeader(block.header).ok), [true, 1]);
  assert.deepEqual(cost(x, () => x.node.acceptBlock(block).ok), [true, 0]);
});

test('the hashes a node keeps: so many, only whole ones, and none where a check is to cost what it costs a node that never saw the header', () => {
  const x = counting();
  const { dag } = x.node;
  const header = () => randomBytes(128);
  const first = header();
  const hash = dag.shareHash(first);
  assert.ok(hash.equals(devShareHash(first)));
  // Kept: asked again, it is not made again, and what is given is the caller's own copy.
  const [again, none] = cost(x, () => dag.shareHash(first));
  assert.deepEqual([again.equals(hash), none], [true, 0]);
  again.fill(0);
  assert.ok(dag.shareHash(first).equals(hash));
  // verifyAnew: made again, whatever is kept. (A stem copy of a held share is checked so.)
  assert.deepEqual(cost(x, () => x.node.verifyAnew(() => dag.shareHash(first)).equals(hash)), [true, 1]);
  assert.equal(cost(x, () => dag.shareHash(first))[1], 0);
  // A hash that could not be made is not kept: it is made when it can be.
  const second = header();
  x.hashes.fail = true;
  assert.throws(() => dag.shareHash(second), /no hash now/);
  assert.equal(cost(x, () => dag.shareHash(first))[1], 0);
  x.hashes.fail = false;
  assert.equal(cost(x, () => dag.shareHash(second))[1], 1);
  // No more than HASH_MEMO are kept, and the one asked for longest ago goes first.
  assert.equal(HASH_MEMO, 8192);
  assert.equal(cost(x, () => { for (let i = 0; i < HASH_MEMO - 2; i++) dag.shareHash(header()); })[1], HASH_MEMO - 2);
  assert.equal(cost(x, () => dag.shareHash(first))[1], 0);
  dag.shareHash(header());
  assert.deepEqual([cost(x, () => dag.shareHash(first))[1], cost(x, () => dag.shareHash(second))[1]], [0, 1]);
  // What the hash gives is the caller's, and is not what is kept.
  const mine = header();
  dag.shareHash(mine).fill(0);
  assert.ok(dag.shareHash(mine).equals(devShareHash(mine)));
  // The marks of the hash the node was given are on the one its checks use.
  assert.deepEqual([dag.shareHash[CLEAR_WITNESS], devNode().node.dag.shareHash[CLEAR_WITNESS]], [undefined, true]);
  // A hash that keeps hashes of its own marks the way past them: verifyAnew goes that way.
  const ways = { kept: 0, anew: 0 };
  const keeping = (bytes) => {
    ways.kept += 1;
    return devShareHash(bytes);
  };
  Object.defineProperty(keeping, HASH_ANEW, { value: (bytes) => {
    ways.anew += 1;
    return devShareHash(bytes);
  } });
  const k = devNode({ shareHash: keeping }).node;
  assert.ok(k.dag.shareHash(first).equals(hash) && k.verifyAnew(() => k.dag.shareHash(first)).equals(hash) && k.dag.shareHash(first).equals(hash));
  assert.deepEqual(ways, { kept: 1, anew: 1 });
});
