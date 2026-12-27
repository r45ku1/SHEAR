// More of when the public totals of shares are renewed (shear_stats.js freezeQuarter), beside
// shear_public_totals.test.js: what counts for the eight of a renewal, and a clock that steps back.
import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { STATS_BUCKET_MS, openShearStats } from '../src/shear_stats.js';

const T0 = 1_800_000_000_000;
const NONE = [null, null, null, null];
function counts(opts = {}) {
  const c = { t: T0 };
  const stats = openShearStats({ now: () => c.t, ...opts });
  c.stats = stats;
  const seat = stats.login('rig-a');
  c.told = () => { const p = stats.publicTotals(); return [p.hashrate, p.accepted, p.stale, p.refused]; };
  c.take = (n, more = {}) => { for (let i = 0; i < n; i++) seat.share({ ok: true, ...more }, 4096n); };
  return c;
}

test('shares over the eight of one renewal are none of the eight of the next', () => {
  const c = counts();
  c.take(30);
  c.t += STATS_BUCKET_MS;
  const one = [(30 * 4096) / 900, 30, 0, 0];
  assert.deepEqual(c.told(), one);
  for (let i = 0; i < 7; i++) {
    c.take(1);
    c.t += STATS_BUCKET_MS;
    assert.deepEqual(c.told(), one, `${i + 1} taken since`);
  }
  c.take(1);
  c.t += STATS_BUCKET_MS;
  assert.equal(c.told()[1], 38);
});

test('a clock that steps back to a time after the start: the rate is still over the time since the start', () => {
  const c = counts();
  c.take(8);
  c.t = T0 + 10 * STATS_BUCKET_MS;
  assert.deepEqual(c.told(), [(8 * 4096) / 900, 8, 0, 0]);
  c.t = T0 + 5 * STATS_BUCKET_MS;
  c.take(8);
  c.t = T0 + 6 * STATS_BUCKET_MS;
  assert.deepEqual(c.told(), [(16 * 4096) / 5400, 16, 0, 0]);
});

test('a clock that steps back to a time after the last renewal: the six hours are still counted from that renewal', () => {
  const c = counts();
  c.take(8);
  c.t = T0 + 10 * STATS_BUCKET_MS;
  const one = [(8 * 4096) / 900, 8, 0, 0];
  assert.deepEqual(c.told(), one);
  c.t = T0 + 5 * STATS_BUCKET_MS;
  assert.deepEqual(c.told(), one);
  c.t = T0 + STATS_BUCKET_MS + 6 * 3_600_000 - 1;
  assert.deepEqual(c.told(), one);
  c.t += 1;
  assert.deepEqual(c.told(), NONE);
});

test('a clock that steps back two quarter hours goes on from its new time at once', () => {
  const c = counts();
  c.t = T0 + 4 * STATS_BUCKET_MS;
  c.take(8);
  c.t = T0 + 2 * STATS_BUCKET_MS;
  assert.deepEqual(c.told(), NONE);
  c.take(8);
  c.t = T0 + 3 * STATS_BUCKET_MS;
  assert.equal(c.told()[1], 16);
});

test('the shares the counts file holds are none of the eight after a start', () => {
  const dir = mkdtempSync(join(tmpdir(), 'shear-totals-file-'));
  const file = join(dir, 'counts.json');
  const chain = 'ab'.repeat(48);
  try {
    const a = counts({ file, chain });
    a.take(9);
    a.t += 60_000;
    assert.equal(a.stats.save(), true);
    const b = counts({ file, chain });
    assert.equal(b.stats.pool().accepted, 9);
    b.take(7);
    b.t += STATS_BUCKET_MS;
    assert.deepEqual(b.told(), NONE, 'seven taken since the start');
    b.take(1);
    b.t += STATS_BUCKET_MS;
    assert.equal(b.told()[1], 17);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('the first share of a quarter hour, before any reading, is none of the eight of the one before', () => {
  const c = counts();
  c.take(7);
  c.t += STATS_BUCKET_MS;
  c.take(1);
  assert.deepEqual(c.told(), NONE);
  c.t += STATS_BUCKET_MS;
  assert.equal(c.told()[1], 8);
});

test('a share that is a block is one of the eight', () => {
  const c = counts();
  c.take(7);
  c.take(1, { block: true });
  c.t += STATS_BUCKET_MS;
  assert.equal(c.told()[1], 8);
});
