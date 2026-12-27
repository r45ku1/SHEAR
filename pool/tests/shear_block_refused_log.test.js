// A block the pool puts together from a rig's share is given to the pool's node. When the
// node does not take it, the pool's owner must be able to read why: the pool tells its log
// the node's own reason, as the node gave it. The share is still offered as a share, and the
// line names no worker, no id and no height: the block's id is the id of the share that goes
// on into the open, and its height and the block's work pick out that share as well; the
// log's time would tie it to the second.
import test from 'node:test';
import assert from 'node:assert/strict';
import { rmSync } from 'node:fs';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { headerId } from '../../crypto/qr/block.js';
import { rig } from './support/stratum_rig.js';

const pools = [];
const dirs = [];
const socks = [];
test.afterEach(async () => {
  for (const s of socks.splice(0)) s.destroy();
  for (const live of pools.splice(0)) await live.close();
  for (const d of dirs.splice(0)) rmSync(d, { recursive: true, force: true });
});

test('a block the node does not take is logged with the node\'s own reason', async () => {
  const { startShearPool } = await import('../src/shear_boot.js');
  const lines = [];
  const live = await startShearPool({ book: QR_REGTEST_NAME, log: (line) => lines.push(line) });
  pools.push(live);
  const r = await rig(live, { name: 'Rig_Refused-01', socks, dirs });
  const found = r.block();
  // The node says no to this one block, with a reason of its own. (What a share shows is
  // checked before the block is put together, so a block the node refuses after that is
  // rare: the node's answer is set here, and everything around it is the pool's own path,
  // from the rig's bytes on its socket to the line in the log.)
  const height = live.node.height;
  const real = live.node.acceptBlock;
  let asked = 0;
  live.node.acceptBlock = (block) => {
    asked += 1;
    assert.equal(headerId(block.header).equals(headerId(found.header)), true);
    return { ok: false, reason: 'block_time_ahead' };
  };
  const reply = await r.send(found);
  delete live.node.acceptBlock;
  assert.equal(live.node.acceptBlock, real);
  assert.equal(asked, 1);
  assert.equal(live.node.height, height, 'the block was not taken');
  const refused = lines.filter((l) => l.event === 'block_refused');
  assert.deepEqual(refused, [{ event: 'block_refused', reason: 'block_time_ahead' }]);
  assert.deepEqual(Object.keys(refused[0]).sort(), ['event', 'reason']);
  assert.ok(!JSON.stringify(lines).includes('Rig_Refused-01'));
  assert.ok(!JSON.stringify(lines).includes(headerId(found.header).toString('hex')), 'no line names the share\'s id');
  // (What the rig is told is the answer to its share, as before.)
  assert.equal(typeof reply.ok, 'boolean');

  // A block the node takes writes no such line.
  const again = await rig(live, { name: 'Rig_Refused-02', socks, dirs });
  const taken = await again.send(again.block());
  assert.equal(taken.ok, true, taken.reason);
  assert.equal(live.node.height, height + 1);
  assert.equal(lines.filter((l) => l.event === 'block_refused').length, 1);
});

test('a block share the node keeps only on a side branch is still offered as a share, and is no block of the pool\'s', async () => {
  const { startShearPool } = await import('../src/shear_boot.js');
  const live = await startShearPool({ book: QR_REGTEST_NAME, log: () => {} });
  pools.push(live);
  const r = await rig(live, { name: 'Rig_Side-01', socks, dirs });
  const found = r.block();
  const height = live.node.height;
  // The node keeps it on a side branch (its tip has moved on since the rig's job): taken, but
  // not the chain's.
  live.node.acceptBlock = (block) => ({ ok: true, side: true, id: headerId(block.header) });
  const offered = [];
  const submit = live.node.submitShare;
  live.node.submitShare = (share) => {
    offered.push(headerId(share.header).toString('hex'));
    return submit.call(live.node, share);
  };
  const reply = await r.send(found);
  delete live.node.acceptBlock;
  delete live.node.submitShare;
  assert.equal(live.node.height, height);
  assert.deepEqual(offered, [headerId(found.header).toString('hex')], 'offered as a share');
  assert.equal(reply.ok, true, reply.reason);
  const held = live.node.shares.all().map((s) => Buffer.from(s.header).toString('hex'));
  assert.ok(held.includes(headerId(found.header).toString('hex')) || held.includes(Buffer.from(found.header).toString('hex')), 'the node holds the share');
});
