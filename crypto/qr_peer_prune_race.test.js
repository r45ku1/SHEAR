// A peer drops the proofs of a block while another node is taking its chain (Owner order
// C-1194: every node now prunes by itself as its tip moves). The node that syncs judges each
// block against the headers it was given when the sync began: a block that was 999 below that
// tip must come whole. The peer's tip has moved on since, the block is 1,000 below it now, and
// the peer, honest, has dropped its proofs. That is a race and not a fault: the peer is not
// hung up on, and the node takes the chain all the same.
import test from 'node:test';
import assert from 'node:assert/strict';

import { PROOF_PRUNE_DEPTH } from './qr/block.js';
import { settled, same, newClock, closePeers, peerNode as node, join, part } from './qr_dev/peer_kit.js';

test.after(closePeers);

test('a peer that pruned a block after the sync began is not at fault, and the chain is still taken from it', async () => {
  const clock = newClock();
  const a = await node(clock);
  while (a.node.height < PROOF_PRUNE_DEPTH + 20) a.mine();
  const top = a.node.height;
  const deep = top - PROOF_PRUNE_DEPTH;
  assert.equal(a.node.store.prunedTo(), deep);

  // Just before a serves the first block that must still be whole at that tip, it takes three
  // more blocks, and so drops the proofs of that block and the two after it.
  const serve = a.node.serve.bind(a.node);
  let moved = 0;
  a.node.serve = (h) => {
    if (moved === 0 && h === deep + 1) {
      for (let n = 0; n < 3; n++) a.mine();
      moved = a.node.height;
    }
    return serve(h);
  };

  const b = await node(clock);
  await join(b, a);
  await settled(() => same(a, b), 'b has the chain a has now', 60_000);
  assert.equal(moved, top + 3);
  assert.equal(b.node.height, top + 3);
  // No one was hung up on.
  assert.deepEqual([a.faults(), b.faults()], [[], []]);
  // b saw the race for what it was, and then took the chain to its new tip.
  const syncs = b.events.filter((e) => e.type === 'sync').map((e) => [e.ok, e.reason]);
  assert.deepEqual(syncs[0], [false, 'proofs_pruned_early']);
  assert.deepEqual(syncs[syncs.length - 1], [true, undefined]);
  // And b holds what a holds: the blocks a pruned without their proofs, the rest whole.
  assert.equal(b.node.store.prunedTo(), deep + 3);
  for (const h of [1, deep, deep + 1, deep + 3, deep + 4, top + 3]) assert.deepEqual(b.node.block(h), a.node.block(h), `block ${h}`);
});

// Lanes on C-1193 (Protocol Assailant P2): the peer that sent the pruned block need not be the
// one whose headers the sync follows. Then the sync does not end: the block is asked of
// another peer, and the peer whose headers these are, which did nothing, is not left alone.
test('a pruned block from a peer other than the one followed is asked of another, and the sync goes on', async () => {
  const clock = newClock();
  const a = await node(clock);
  while (a.node.height < PROOF_PRUNE_DEPTH + 20) a.mine();
  const top = a.node.height;
  const deep = top - PROOF_PRUNE_DEPTH;
  // c holds the same chain, and is no longer joined to a.
  const c = await node(clock);
  await join(c, a);
  await settled(() => same(a, c), 'c has the chain a has', 60_000);
  await part(c, a);
  assert.equal(c.node.store.prunedTo(), deep);

  // The first time c is asked for a block that must still be whole at that tip, it first takes
  // blocks of its own until that block is 1,000 deep, and so serves it without its proofs.
  const serve = c.node.serve.bind(c.node);
  let asked = 0;
  c.node.serve = (h) => {
    if (asked === 0 && h > deep) {
      asked = h;
      while (c.node.height - h < PROOF_PRUNE_DEPTH) c.mine();
    }
    return serve(h);
  };

  const b = await node(clock);
  await join(b, a);
  await join(b, c);
  await settled(() => b.node.height >= top && b.node.height === c.node.height, 'b has the chain to the tip c has now', 120_000);
  assert.ok(asked > deep, 'c was asked for a block above the pruned ones');
  assert.deepEqual([a.faults(), b.faults(), c.faults()], [[], [], []]);
  const syncs = b.events.filter((e) => e.type === 'sync').map((e) => [e.ok, e.reason, e.height]);
  const race = syncs.findIndex((e) => e[1] === 'proofs_pruned_early');
  assert.ok(race >= 0, 'the race was seen');
  // The sync that met the race went on and ended well at the tip its headers named.
  assert.deepEqual(syncs[race + 1].slice(0, 2), [true, undefined]);
  assert.ok(syncs.some((e) => e[0] === true && e[2] === top), `a sync ended well at ${top}: ${JSON.stringify(syncs)}`);
});
