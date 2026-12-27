// What the pool keeps of a worker name (in its memory alone: its counts file holds no name), and which names it keeps.
// The times a name was first and last seen are to the minute (for the miners' privacy: no
// finer). And a name with a share taken is kept before a name with none: a name with no share
// gives way, connected or not, and a name that was worked for
// gives way only to another that was (shear_stats.js, STATS_MINERS_MAX). Which names are
// kept is read from the pool's memory (`connectedNamesHeld`): the pool's `miners` is the number
// of connections and does not tell it.
import test from 'node:test';
import assert from 'node:assert/strict';
import { countsWithFile } from './support/kept_names.js';

const drops = [];
test.afterEach(() => { for (const d of drops.splice(0)) d(); });
const counts = (options) => {
  const c = countsWithFile(options);
  drops.push(c.drop);
  return c;
};

test('the times of a name are to the minute', () => {
  let at = 1_800_000_012_345;
  const { stats, kept } = counts({ now: () => at });
  const a = stats.login('rig-a');
  at += 75_432;
  a.share({ ok: true }, 1024n);
  at += 60_000;
  const live = kept().get('rig-a');
  assert.equal(live.firstSeen, 1_800_000_000_000);
  assert.equal(live.lastSeen % 60_000, 0);
  assert.ok(live.lastSeen <= at && at - live.lastSeen < 60_000);
  a.share({ ok: true }, 1024n);
  a.close();
  const closedAt = at;
  at += 61_234;
  const gone = kept().get('rig-a');
  assert.equal(gone.accepted, 2);
  assert.equal(gone.lastSeen, closedAt - (closedAt % 60_000));
  assert.equal(gone.firstSeen, live.firstSeen);
});

test('fresh names take no place from a name that was worked for', () => {
  let at = 1_800_000_000_000;
  const { stats, kept } = counts({ now: () => at, max: 2 });
  const worked = stats.login('rig-worked');
  worked.share({ ok: true }, 1024n);
  worked.close();
  at += 60_000;
  // Many names that log in and go, with no share taken.
  for (let i = 0; i < 50; i++) {
    stats.login(`fresh-${i}`).close();
    at += 1_000;
  }
  const other = stats.login('rig-other');
  other.share({ ok: true }, 1024n);
  other.close();
  at += 60_000;
  assert.deepEqual([...kept().values()].map((m) => [m.tag, m.accepted]), [['rig-worked', 1], ['rig-other', 1]], 'the worked name is kept');
  // A name that is worked for, with the room full of worked names, takes the place of the
  // one seen longest ago.
  const third = stats.login('rig-third');
  third.share({ ok: true }, 1024n);
  at += 60_000;
  assert.deepEqual([...kept().keys()], ['rig-other', 'rig-third'], 'the worked name seen longest ago gave way');
  third.close();
});

// A name with no share taken gives way whether or not it is connected.
test('a connected name with no share gives way to a new name whose share is taken', () => {
  let at = 1_800_000_000_000;
  const { stats, kept } = counts({ now: () => at, max: 2 });
  stats.login('a');
  stats.login('b');
  stats.login('c').share({ ok: true }, 1n);
  at += 60_000;
  assert.deepEqual([...kept().values()].map((m) => [m.tag, m.accepted]), [['c', 1]], 'the new name is counted');
});

test('an unconnected name with no share gives way before a connected one; a connected name let go is counted again once a share of it is taken', () => {
  const T0 = 1_800_000_000_000;
  let at = T0;
  // An unconnected name with no share goes first, even where a connected one was seen longer ago.
  const first = counts({ now: () => at, max: 2 }).stats;
  first.login('old');
  at = T0 + 60_000;
  first.login('gone').close();
  at = T0 + 120_000;
  first.login('next');
  at = T0 + 180_000;
  // (Lane PSA, round 26: this read the pool's `miners`, the number of connections, which is 2
  // whichever name gave way.)
  assert.equal(first.connectedNamesHeld(), 2, 'the connected name is kept, the unconnected one gave way');

  at = T0;
  const { stats, kept } = counts({ now: () => at, max: 2 });
  // (The names held, from the pool's memory: no answer tells them, card B-1.)
  const held = () => [stats.connectedNamesHeld(), stats.pool().connections];
  const a = stats.login('a');
  const b = stats.login('b');
  // Every name is connected and none has a share: the one seen longest ago gives way.
  at = T0 + 65_000;
  stats.login('c');
  at = T0 + 120_000;
  assert.deepEqual(held(), [2, 3]);
  // Its connection is still open: a share of it taken gives it a row again, and a connected
  // name with no share gives way to it.
  at = T0 + 121_000;
  a.share({ ok: true }, 8n);
  at = T0 + 180_000;
  const back = kept().get('a');
  assert.deepEqual([back.accepted, back.firstSeen, back.lastSeen], [1, T0, at], 'the connected name is counted again, from its first login');
  assert.deepEqual(held(), [2, 3]);
  b.close();
  at = T0 + 240_000;
  assert.deepEqual(held(), [2, 2], 'the connected name seen longest ago with no share gave way');
  // A second login under the name shares its one row.
  const a2 = stats.login('a');
  a2.share({ ok: true }, 8n);
  at = T0 + 300_000;
  assert.deepEqual([...kept().values()].map((m) => [m.tag, m.accepted]), [['a', 2]]);
  assert.deepEqual(held(), [2, 3]);
});
