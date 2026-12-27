// What the stats let a watcher time. A name let in is written no sooner than the next minute
// (shear_stats_keep.test.js has the file's own rule); the pool's list of the blocks it found, and when it last found one, are given to the minute. A hashrate is
// reckoned over hours, which hold enough shares of a rig that sends one about every half
// hour to mean something, and a part of the window that has not yet run is not counted as
// time with no work. The pool-wide answer says the fee the pool takes.
import test from 'node:test';
import assert from 'node:assert/strict';
import { openShearStats, STATS_MINUTE_MS, STATS_WINDOW_MS } from '../src/shear_stats.js';
import { countsWithFile } from './support/kept_names.js';

const T0 = 1_797_811_200_000;
const ok = { ok: true };

test('the pool\'s finds are given to the minute', () => {
  let at = T0 + 37_123;
  const stats = openShearStats({ now: () => at });
  const seat = stats.login('rig-a');
  seat.share({ ok: true, block: true, blockId: 'a1'.repeat(48), blockHeight: 5 }, 1000n);
  at = T0 + 3 * STATS_MINUTE_MS + 1_456;
  seat.share({ ok: true, block: true, blockId: 'b2'.repeat(48), blockHeight: 6 }, 1000n);
  at = T0 + 4 * STATS_MINUTE_MS;
  const all = stats.pool();
  assert.equal(all.lastFoundAt, T0 + 3 * STATS_MINUTE_MS);
  assert.deepEqual(all.recentBlocks.map((b) => [b.height, b.foundAt, b.foundInMs]), [[6, T0 + 3 * STATS_MINUTE_MS, 3 * STATS_MINUTE_MS], [5, T0, null]]);
});

test('a rig that sends a share about every 36 minutes reads near its rate, and steady work reads at its rate', () => {
  assert.ok(STATS_WINDOW_MS >= 6 * 3_600_000, 'the window holds hours of shares');
  // A 1 MR/s rig at tier 31: 2^31 hashes a share, one share each 2^31 / 1e6 s on average.
  const work = 2n ** 31n;
  const every = Math.round((2 ** 31 / 1e6) * 1000);
  let at = T0;
  const stats = openShearStats({ now: () => at });
  const seat = stats.login('rig-a');
  // Shares at their mean spacing for a day, read once a minute over the last 18 hours.
  const reads = [];
  for (let t = 0; t <= 24 * 3_600_000; t += STATS_MINUTE_MS) {
    at = T0 + t;
    if (t > 0 && t % every < STATS_MINUTE_MS) seat.share(ok, work);
    if (t >= 6 * 3_600_000) reads.push(stats.pool().hashrate);
  }
  reads.sort((a, b) => a - b);
  const median = reads[reads.length >> 1];
  assert.ok(median > 0.8e6 && median < 1.25e6, `median ${median}`);
  assert.ok(reads[0] > 0.5e6, `lowest ${reads[0]}`);
  // Work at an even rate: no read is low for the part of the window still to come.
  at = T0;
  const even = openShearStats({ now: () => at });
  const rig = even.login('rig-b');
  const late = new Set([0, 1000, 299_000, 451_000].map((d) => 12 * 3_600_000 + d));
  for (let t = 0; t <= 12 * 3_600_000 + 451_000; t += 1000) {
    at = T0 + t;
    rig.share(ok, 1000n);
    if (!late.has(t)) continue;
    const read = even.pool().hashrate;
    assert.ok(Math.abs(read - 1000) / 1000 < 0.01, `pool rate ${read} at ${t}`);
  }
});

test('a hashrate does not tell when in its minute the pool began', () => {
  const read = (startAt) => {
    let at = startAt;
    const stats = openShearStats({ now: () => at });
    const seat = stats.login('rig-a');
    at = T0 + 70_000;
    seat.share(ok, 1_000_000n);
    at = T0 + 2 * STATS_MINUTE_MS;
    const two = stats.pool().hashrate;
    at = T0 + 3 * STATS_MINUTE_MS;
    return [two, stats.pool().hashrate];
  };
  assert.deepEqual(read(T0 + 1_000), read(T0 + 59_999));
});

test('a name let in from waiting is written from the next minute', () => {
  // A table of one: rig-a has a share taken and goes, so rig-b waits for its first share.
  let t = T0;
  const { stats, kept, drop } = countsWithFile({ now: () => t, max: 1 });
  try {
    const a = stats.login('rig-a');
    a.share(ok, 1000n);
    a.close();
    t = T0 + 5 * STATS_MINUTE_MS;
    const b = stats.login('rig-b');
    t = T0 + 5 * STATS_MINUTE_MS + 30_000;
    b.share(ok, 1000n);
    t = T0 + 5 * STATS_MINUTE_MS + 31_000;
    assert.equal(kept().has('rig-b'), false, 'a name let in is not written in the minute it came in');
    t = T0 + 6 * STATS_MINUTE_MS;
    assert.deepEqual([...kept().values()].map((m) => [m.tag, m.accepted]), [['rig-b', 1]]);
  } finally {
    drop();
  }
});

test('the pool-wide counts move only at the minute; its clock is live', () => {
  let at = T0;
  const stats = openShearStats({ now: () => at });
  const before = stats.pool();
  at = T0 + 37_000;
  const seat = stats.login('rig-a');
  seat.share({ ok: true, block: true, blockId: 'a1'.repeat(48), blockHeight: 5 }, 1_000_000n);
  seat.share({ ok: false, reason: 'share_stale' });
  at = T0 + 38_000;
  const mid = stats.pool();
  for (const k of ['miners', 'connections', 'workerCount', 'hashrate', 'accepted', 'stale', 'refused', 'blocks', 'lastFoundAt', 'recentBlocks']) {
    assert.deepEqual(mid[k], before[k], `${k} is not seen in its own minute`);
  }
  assert.equal(mid.poolNow, T0 + 38_000);
  assert.equal(mid.uptimeMs, 38_000);
  at = T0 + STATS_MINUTE_MS;
  const next = stats.pool();
  assert.deepEqual([next.miners, next.connections, next.accepted, next.stale, next.blocks, next.lastFoundAt], [1, 1, 1, 1, 1, T0]);
  assert.equal(next.recentBlocks.length, 1);
});
