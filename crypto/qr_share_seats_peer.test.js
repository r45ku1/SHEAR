// Share seats between peers (R163, owner ruling SY-15 A): a block seats shares for the next
// one, and a node that took it holds them whole, share pool or not (in short form the block
// names them by id, and a node asks its sender for those it lacks: C-1005, SY-28 A item 7);
// the next block, in short form, names them by id and is put together from them without asking.
import test from 'node:test';
import assert from 'node:assert/strict';

import { headerId } from './qr/block.js';
import { shareFloorTier } from './qr/share_dag.js';
import { walletKeys, honestDagShare, devShareHash } from './qr/dev_kit.js';
import { settled, same, newClock, closePeers, peerNode, join } from './qr_dev/peer_kit.js';

test.after(closePeers);

const blocks = (x) => x.events.filter((e) => e.type === 'block').map((e) => [e.ok, e.asked]);

test('a short-form block commits shares its receiver knows only from the block that seated them: it is put together from those seats, asking for nothing', async () => {
  const clock = newClock();
  const [a, b] = [await peerNode(clock), await peerNode(clock)];
  await join(a, b);
  a.fund(1);
  await settled(() => same(a, b), 'one chain');
  // A share only a holds: given to its node, not to its peers.
  const timeMs = a.node.tip.timeMs + 60_000n;
  const made = a.node.candidate({ timeMs, seats: [] });
  assert.equal(made.ok, true, made.reason);
  const own = honestDagShare({ dag: a.node.dag, keys: walletKeys(), tier: shareFloorTier(made.bits), template: made.template, timeMs });
  clock.ms = timeMs;
  assert.deepEqual(a.node.submitShare(own.wire), { ok: true, id: own.id });
  // a's next block seats it: b takes that block (in short form, asking a for the seat it lacks:
  // C-1005, SY-28 A item 7) and holds the share as one of its tip's seats, and not in its share
  // pool.
  b.events.length = 0;
  const seating = a.mine({ pool: true });
  assert.deepEqual(seating.block.seats.map((s) => headerId(s.header)), [own.id]);
  await settled(() => same(a, b), 'the seating block on b');
  assert.deepEqual(blocks(b), [[true, 1]]);
  assert.equal(b.node.shares.has(own.id), false);
  assert.deepEqual(b.node.seatList(), seating.block.seats);
  b.events.length = 0;
  // The block after commits it. b puts it together from the seats and asks for no part.
  const mined = a.mine();
  assert.deepEqual(mined.block.shares, seating.block.seats);
  await settled(() => same(a, b), 'the committing block on b');
  assert.deepEqual(blocks(b), [[true, 0]]);
  assert.deepEqual([a.faults(), b.faults()], [[], []]);
});

test('a node that cannot make the hash of a block\'s seat does not fault the sender, and takes the block once it can (C-1005, SY-28 A item 6)', async () => {
  const clock = newClock();
  const fault = { header: null };
  const shareHash = (header) => {
    if (fault.header && Buffer.isBuffer(header) && header.equals(fault.header)) throw new Error('no hash');
    return devShareHash(header);
  };
  const [a, b] = [await peerNode(clock), await peerNode(clock, { node: { shareHash } })];
  await join(a, b);
  a.fund(1);
  await settled(() => same(a, b), 'one chain');
  const timeMs = a.node.tip.timeMs + 60_000n;
  const made = a.node.candidate({ timeMs, seats: [] });
  assert.equal(made.ok, true, made.reason);
  const own = honestDagShare({ dag: a.node.dag, keys: walletKeys(), tier: shareFloorTier(made.bits), template: made.template, timeMs });
  clock.ms = timeMs;
  assert.deepEqual(a.node.submitShare(own.wire), { ok: true, id: own.id });
  // b cannot hash the seat the next block names: no verdict on the block, nor on a.
  fault.header = own.wire.header;
  const seating = a.mine({ pool: true });
  assert.deepEqual(seating.block.seats.map((x) => headerId(x.header)), [own.id]);
  await settled(() => b.events.some((e) => e.type === 'block' && e.reason === 'seat:pow_error'), 'b tried the seating block');
  assert.equal(b.node.tip.id.equals(a.node.tip.id), false);
  assert.deepEqual([a.faults(), b.faults()], [[], []]);
  // With the hash back, a's next block brings b up to a's tip.
  fault.header = null;
  a.mine();
  await settled(() => same(a, b), 'b took both blocks');
  assert.deepEqual([a.faults(), b.faults()], [[], []]);
});
