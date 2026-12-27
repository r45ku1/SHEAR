// What goes in a minute goes in the answers of the next, by the round-5 lanes: a receipt or
// session a box lets go, and a box let go whole, are read as they stood when the minute began,
// so no eviction tells the second something new came.
import test from 'node:test';
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
import { PICKUP_RECEIPT_BYTES, PICKUP_SESSION_BYTES } from '../../crypto/qr/share_pickup.js';

const SID = 16;
const fakeSession = () => randomBytes(PICKUP_SESSION_BYTES);
const fakeReceipt = (session) => Buffer.concat([session.subarray(0, SID), randomBytes(PICKUP_RECEIPT_BYTES - SID)]);

test('a box whose session cap drops receipts in a minute reads as it stood when the minute began', async () => {
  const { openShearBox } = await import('../src/shear_box.js');
  const { STATS_MINUTE_MS } = await import('../src/shear_stats.js');
  let clock = 10 * STATS_MINUTE_MS;
  const box = openShearBox({ now: () => clock, sessionsMax: 1 });
  const a = fakeSession();
  assert.equal(box.put('rig-a', { token: box.token('rig-a'), receipt: fakeReceipt(a), session: a }).ok, true);
  clock += STATS_MINUTE_MS + 1_000;
  const start = box.page('rig-a');
  assert.equal(start.receipts.length, 1);
  // A second session at second 17 drops the first and its receipt.
  clock += 16_000;
  const b = fakeSession();
  assert.equal(box.put('rig-a', { token: box.token('rig-a'), receipt: fakeReceipt(b), session: b }).ok, true);
  clock += 3_000;
  assert.deepEqual(box.page('rig-a'), start, 'the page at second 20 is the page at second 1');
  clock += STATS_MINUTE_MS;
  const next = box.page('rig-a');
  assert.notEqual(next.oldest, start.oldest);
});

test('a box let go whole to make room reads as it stood when the minute began, until the minute ends', async () => {
  const { openShearBox, BOX_NONE } = await import('../src/shear_box.js');
  const { STATS_MINUTE_MS } = await import('../src/shear_stats.js');
  let clock = 10 * STATS_MINUTE_MS;
  const box = openShearBox({ now: () => clock, namesMax: 1 });
  const a = fakeSession();
  assert.equal(box.put('rig-a', { token: box.token('rig-a'), receipt: fakeReceipt(a), session: a }).ok, true);
  clock += STATS_MINUTE_MS + 1_000;
  const start = box.page('rig-a');
  assert.notEqual(start.box, BOX_NONE);
  // Another name's first receipt at second 17 takes rig-a's room.
  clock += 16_000;
  const b = fakeSession();
  assert.equal(box.put('rig-b', { token: box.token('rig-b'), receipt: fakeReceipt(b), session: b }).ok, true);
  clock += 3_000;
  assert.deepEqual(box.page('rig-a'), start);
  clock += STATS_MINUTE_MS;
  assert.equal(box.page('rig-a').box, BOX_NONE);
});
