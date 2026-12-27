// The public totals (shear_stats.js freezeQuarter): what is counted toward the next renewal after
// the clock steps back, and which window the totals are of.
import test from 'node:test';
import assert from 'node:assert/strict';
import { openShearStats, STATS_BUCKET_MS } from '../src/shear_stats.js';

const T0 = Math.ceil(1_800_000_000_000 / STATS_BUCKET_MS) * STATS_BUCKET_MS;
function counts() {
  const c = { t: T0 };
  const stats = openShearStats({ now: () => c.t });
  const seat = stats.login('rig-a');
  c.take = (n) => { for (let i = 0; i < n; i++) seat.share({ ok: true }, 4096n); };
  c.told = () => stats.publicTotals().accepted;
  return c;
}

test('a clock that steps back two quarter hours or more: the shares before the step are none of the next eight', () => {
  const c = counts();
  c.take(7);
  c.t -= 4 * STATS_BUCKET_MS;
  assert.equal(c.told(), null);
  c.take(1);
  for (let i = -3; i <= 2; i++) {
    c.t = T0 + i * STATS_BUCKET_MS;
    assert.equal(c.told(), null, 'one since the step');
  }
  c.take(7);
  c.t += STATS_BUCKET_MS;
  assert.equal(c.told(), 15);
});

test('the window is the one of the quarter hour renewed at, however late it is first looked at', () => {
  const c = counts();
  c.take(8);
  c.t = T0 + 24 * STATS_BUCKET_MS;
  assert.equal(c.told(), 8);
});
