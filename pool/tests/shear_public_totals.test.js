// When the public totals of shares (GET /api/stats: poolHashrate, accepted, stale and refused)
// are renewed (shear_stats.js publicTotals). They are none from a start of the pool to the
// first quarter hour of the clock after it; they are renewed at a quarter hour only with
// STATS_TOTALS_SHARES shares taken or more since the time before, and as many inside the hours
// the told hash rate is reckoned over; they are none again where no
// quarter hour has renewed them for STATS_TOTALS_KEEP_MS; and a clock that steps back renews
// nothing, and holds nothing up. The pool's own counts and its file go on by the minute.
import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { startShearPool } from '../src/shear_boot.js';
import * as counting from '../src/shear_stats.js';

const { STATS_BUCKET_MS, STATS_FILE, STATS_MINUTE_MS, openShearStats } = counting;
// On a quarter hour of the clock.
const T0 = 1_800_000_000_000;
const NONE = [null, null, null, null];

test('the bounds: 8 shares taken, and six hours', () => {
  assert.deepEqual([counting.STATS_TOTALS_SHARES, counting.STATS_TOTALS_KEEP_MS, T0 % STATS_BUCKET_MS], [8, 6 * 3_600_000, 0]);
});

// Counts on a clock of the test's; told(): the four public totals. take(n): n shares taken, each
// of 4096 hashes. It starts `at` ms after T0.
function counts(at = 0) {
  const c = { t: T0 + at };
  const stats = openShearStats({ now: () => c.t });
  const seat = stats.login('rig-a');
  return Object.assign(c, {
    stats,
    told() {
      const p = stats.publicTotals();
      return [p.hashrate, p.accepted, p.stale, p.refused];
    },
    take(n) {
      for (let i = 0; i < n; i++) seat.share({ ok: true }, 4096n);
    },
    takeWork(work) {
      seat.share({ ok: true }, work);
    },
    refuse(reason) {
      seat.share({ ok: false, reason });
    },
  });
}

test('over the pool\'s HTTP service: none from each start of the pool to the next quarter hour, whatever its file holds, and then as the quarter hour began', async () => {
  let t = T0 + 4 * STATS_MINUTE_MS;
  const dir = mkdtempSync(join(tmpdir(), 'shear-public-totals-'));
  const start = () => startShearPool({ book: QR_REGTEST_NAME, stats: { host: '127.0.0.1', port: 0 }, statsDir: dir, statsNow: () => t });
  let live = await start();
  const shown = () => new Promise((resolve, reject) => {
    http.get({ host: '127.0.0.1', port: live.statsPort, path: '/api/stats', agent: false }, (res) => {
      let text = '';
      res.on('data', (d) => { text += d; });
      res.on('end', () => {
        const all = JSON.parse(text);
        resolve([all.poolHashrate, all.accepted, all.stale, all.refused]);
      });
    }).on('error', reject);
  });
  try {
    assert.deepEqual(await shown(), NONE, 'as it starts');
    let seat = live.stats.login('rig-a');
    for (let i = 0; i < 9; i++) seat.share({ ok: true }, 4096n);
    seat.share({ ok: false, reason: 'share_stale' });
    assert.deepEqual(await shown(), NONE, 'with shares taken');
    t = T0 + STATS_BUCKET_MS - 1;
    assert.deepEqual(await shown(), NONE, 'to the last moment of the quarter hour');
    t = T0 + STATS_BUCKET_MS;
    const first = [Number(((9 * 4096) / 660).toPrecision(2)), 9, 1, 0];
    assert.deepEqual(await shown(), first);
    // Started again in that quarter hour: its file holds the counts, and they are not told.
    t += 2 * STATS_MINUTE_MS;
    await live.close();
    live = await start();
    assert.equal(JSON.parse(readFileSync(join(dir, STATS_FILE), 'utf8')).all.accepted, 9);
    assert.equal(live.stats.pool().accepted, 9);
    assert.deepEqual(await shown(), NONE, 'as it starts again');
    seat = live.stats.login('rig-a');
    for (let i = 0; i < 8; i++) seat.share({ ok: true }, 4096n);
    assert.deepEqual(await shown(), NONE);
    t = T0 + 2 * STATS_BUCKET_MS;
    assert.deepEqual(await shown(), [Number(((8 * 4096) / 780).toPrecision(2)), 17, 1, 0]);
  } finally {
    await live.close();
    rmSync(dir, { recursive: true, force: true });
  }
});

test('a quarter hour renews them only with eight shares taken since the last that did, or since the start', () => {
  const c = counts();
  c.take(7);
  c.refuse('share_work');
  c.t += STATS_BUCKET_MS;
  assert.deepEqual(c.told(), NONE, 'seven are too few');
  // The eighth comes in this quarter hour: the next one renews them.
  c.take(1);
  assert.deepEqual(c.told(), NONE);
  c.t += STATS_BUCKET_MS;
  const one = [(8 * 4096) / 1800, 8, 0, 1];
  assert.deepEqual(c.told(), one);
  // Seven more, and shares refused, over three quarter hours: they stand as they were, the rate too.
  for (const n of [1, 4, 2]) {
    c.take(n);
    c.refuse('share_stale');
    c.refuse('share_work');
    c.t += STATS_BUCKET_MS;
    assert.deepEqual(c.told(), one, 'as last renewed');
  }
  c.take(1);
  assert.deepEqual(c.told(), one);
  c.t += STATS_BUCKET_MS;
  assert.deepEqual(c.told(), [(16 * 4096) / 5400, 16, 3, 4]);
});

test('the totals of a quarter hour are the same whenever they are first read, and hold no share of the quarter hour after', () => {
  const read = (late) => {
    const c = counts();
    c.take(8);
    c.t += STATS_BUCKET_MS + late;
    return c.told();
  };
  const want = [(8 * 4096) / 900, 8, 0, 0];
  for (const late of [0, 1, STATS_MINUTE_MS, STATS_BUCKET_MS, 3 * STATS_BUCKET_MS + 5]) assert.deepEqual(read(late), want, `${late} ms late`);
  const c = counts();
  c.take(8);
  c.t += STATS_BUCKET_MS + 1;
  c.take(20);
  assert.deepEqual(c.told(), want);
});

test('where no quarter hour has renewed them for six hours they are none, until one does', () => {
  const c = counts();
  c.take(8);
  c.t += STATS_BUCKET_MS;
  const one = [(8 * 4096) / 900, 8, 0, 0];
  assert.deepEqual(c.told(), one);
  c.take(7);
  c.t += 6 * 3_600_000 - 1;
  assert.deepEqual(c.told(), one, 'a moment before');
  c.t += 1;
  assert.deepEqual(c.told(), NONE);
  // (The first read may come long after: the six hours are counted from the quarter hour.)
  const d = counts();
  d.take(8);
  d.t += STATS_BUCKET_MS + 6 * 3_600_000;
  assert.deepEqual(d.told(), NONE);
  // The eighth since the last time is alone inside the hours of the rate: it renews nothing. With
  // seven more there, the next quarter hour does.
  c.take(1);
  assert.deepEqual(c.told(), NONE);
  c.t += STATS_BUCKET_MS;
  assert.deepEqual(c.told(), NONE);
  c.take(7);
  c.t += STATS_BUCKET_MS;
  assert.deepEqual(c.told().slice(1), [23, 0, 0]);
});

test('a clock that steps back a quarter hour or less renews nothing, then or when it comes to that quarter hour again', () => {
  const c = counts();
  c.take(8);
  c.t = T0 + STATS_BUCKET_MS + 10_000;
  const one = c.told();
  assert.deepEqual(one, [(8 * 4096) / 900, 8, 0, 0]);
  c.take(10);
  c.t = T0 + STATS_BUCKET_MS - 10_000;
  assert.deepEqual(c.told(), one, 'stepped back');
  c.take(10);
  c.t = T0 + STATS_BUCKET_MS + 20_000;
  assert.deepEqual(c.told(), one, 'the same quarter hour again');
  c.t = T0 + 2 * STATS_BUCKET_MS;
  assert.deepEqual(c.told(), [(28 * 4096) / 1800, 28, 0, 0], 'the next one');
});

test('a clock that steps back further renews nothing then, and goes on from its new time: the figures are not held up', () => {
  const c = counts();
  c.take(8);
  c.t = T0 + STATS_BUCKET_MS;
  const one = c.told();
  // A day back, some seconds into a quarter hour.
  const back = T0 - 96 * STATS_BUCKET_MS;
  c.take(9);
  c.t = back + 30_000;
  assert.deepEqual(c.told(), one, 'stepped back');
  // (Those taken before the step are of a time to come, and count for no renewal.)
  c.take(7);
  c.t = back + STATS_BUCKET_MS;
  assert.deepEqual(c.told(), one, 'seven since the step');
  c.take(1);
  assert.deepEqual(c.told(), one);
  c.t = back + 2 * STATS_BUCKET_MS;
  // The rate is that of the shares taken since, over the time since.
  assert.deepEqual(c.told(), [(8 * 4096) / 1800, 25, 0, 0], 'a quarter hour of the new time');
  // The next needs eight of its own.
  c.take(7);
  c.t += STATS_BUCKET_MS;
  assert.deepEqual(c.told()[1], 25);
  c.take(1);
  c.t += STATS_BUCKET_MS;
  assert.deepEqual(c.told()[1], 33);
  // With none taken after the step, six hours of the new time end them.
  const d = counts();
  d.take(8);
  d.t = T0 + STATS_BUCKET_MS;
  assert.deepEqual(d.told(), one);
  d.t = back;
  assert.deepEqual(d.told(), one);
  d.t = back + 6 * 3_600_000 - 1;
  assert.deepEqual(d.told(), one);
  d.t += 1;
  assert.deepEqual(d.told(), NONE);
});

test('a clock that steps back in the quarter hour of the start tells nothing before a quarter hour of the new time', () => {
  const c = counts(3 * STATS_BUCKET_MS + 60_000);
  c.take(8);
  c.t = T0 + 60_000;
  assert.deepEqual(c.told(), NONE);
  c.take(8);
  assert.deepEqual(c.told(), NONE);
  c.t = T0 + STATS_BUCKET_MS;
  assert.deepEqual(c.told(), [(8 * 4096) / 900, 16, 0, 0]);
});

// The rate told at a quarter hour is reckoned over the 23 quarter hours before it.
const SPAN = 23 * STATS_BUCKET_MS;

test('seven shares, six quiet hours and one share renew nothing: the rate would be that one share\'s', () => {
  // From a start.
  const c = counts();
  c.take(7);
  c.t = T0 + STATS_BUCKET_MS;
  assert.deepEqual(c.told(), NONE);
  c.t = T0 + 28 * STATS_BUCKET_MS + 5 * STATS_MINUTE_MS;
  c.take(1);
  assert.deepEqual(c.told(), NONE);
  c.t = T0 + 29 * STATS_BUCKET_MS;
  assert.deepEqual(c.told(), NONE);
  // The seven stay counted as taken since the last renewal: seven more inside the hours of the
  // rate make eight there, and the totals hold them all.
  c.take(6);
  c.t += STATS_BUCKET_MS;
  assert.deepEqual(c.told(), NONE, 'seven inside the hours of the rate');
  c.take(1);
  c.t += STATS_BUCKET_MS;
  assert.deepEqual(c.told(), [(8 * 4096 * 1000) / SPAN, 15, 0, 0]);
  // After figures had been told: they go after their six hours, and the one share brings none back.
  const d = counts();
  d.take(20);
  d.t = T0 + STATS_BUCKET_MS;
  assert.deepEqual(d.told(), [(20 * 4096) / 900, 20, 0, 0]);
  d.take(7);
  d.t = T0 + 26 * STATS_BUCKET_MS + 10 * STATS_MINUTE_MS;
  d.take(1);
  d.t = T0 + 27 * STATS_BUCKET_MS;
  assert.deepEqual(d.told(), NONE);
});

test('a share counts inside the hours of the rate to the end of its quarter hour there, and not after', () => {
  // One share, and seven more so late that at the quarter hour after them the first is just in
  // the hours of the rate, or just out of them.
  for (const [last, want] of [[23, [(8 * 4096 * 1000) / SPAN, 8, 0, 0]], [24, NONE]]) {
    const c = counts();
    c.take(1);
    c.t = T0 + last * STATS_BUCKET_MS - 1;
    c.take(7);
    c.t = T0 + last * STATS_BUCKET_MS;
    assert.deepEqual(c.told(), want, `at quarter hour ${last}`);
  }
});

test('a clock that steps back under two quarter hours soon after a start: the first rate is over all the time its shares were taken in', () => {
  const c = counts(1000);
  c.takeWork(600_000n);
  // A minute on, and fourteen back: thirteen minutes before the minute of the start.
  c.t += STATS_MINUTE_MS;
  c.t -= 14 * STATS_MINUTE_MS;
  for (let i = 0; i < 28; i++) {
    assert.deepEqual(c.told(), NONE, 'no renewal comes of the step');
    c.takeWork(600_000n);
    c.t += STATS_MINUTE_MS;
  }
  // 29 shares in the 28 minutes from there to the quarter hour.
  assert.deepEqual(c.told(), [(29 * 600_000) / (28 * 60), 29, 0, 0]);
  // With the step seen in the middle of a minute, the time is from that minute's start.
  const d = counts(STATS_MINUTE_MS);
  d.take(8);
  d.t = T0 - 5 * STATS_MINUTE_MS + 20_000;
  assert.deepEqual(d.told(), NONE);
  d.t = T0 + STATS_BUCKET_MS;
  assert.deepEqual(d.told(), [(8 * 4096) / (20 * 60), 8, 0, 0]);
});
