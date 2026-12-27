// What the pool holds of a name and what it tells, in the places the other tests do not reach:
// the fields of a name's row, the counts file and the totals of a minute with a login or a close
// in it, counts that keep no public totals, a name sent percent-encoded, the paths with a name in
// them, what the pool page asks for; and the turn being checked in a look ahead.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { CheckTurns, LOOK_AHEAD_TURNS } from '../src/shear_fair.js';
import { startStatsHttp } from '../src/shear_http.js';
import { openShearStats } from '../src/shear_stats.js';

// What is held of a name is the file's row, how many connections it has, and the row as
// the minute began: no other field, whatever it is called.
test('a name\'s row holds its counts, its times, its connections and its row as the minute began, and nothing else', () => {
  const code = readFileSync(new URL('../src/shear_stats.js', import.meta.url), 'utf8').split('\n').map((l) => l.replace(/\/\/.*$/, '')).join('\n');
  const used = new Set([...code.matchAll(/\b(?:row|out|fresh|idle|done)\.([A-Za-z_]\w*)/g)].map((m) => m[1]));
  assert.deepEqual([...used].sort(), ['accepted', 'firstSeen', 'lastSeen', 'live', 'refused', 'stale', 'tag', 'view']);
});

// Counts that tell no totals by the quarter hour are told as null, never as they are now.
test('counts with no quarter-hour totals are told as none, never live', async () => {
  const stats = openShearStats();
  stats.login('rig-a').share({ ok: true }, 4096n);
  const { publicTotals: _none, ...bare } = stats;
  const live = await startStatsHttp({ stats: { ...bare, pool: () => ({ ...stats.pool(), hashrate: 77, accepted: 5, stale: 6, refused: 7 }) }, node: { height: 7 }, port: 0 });
  try {
    const all = await (await fetch(`http://127.0.0.1:${live.port}/api/stats`)).json();
    assert.deepEqual([all.poolHashrate, all.accepted, all.stale, all.refused], [null, null, null, null]);
  } finally {
    await live.close();
  }
});

// A name sent percent-encoded is the name it stands for.
test('a name sent percent-encoded is answered as the name itself is', async () => {
  const live = await startStatsHttp({ stats: openShearStats(), node: { height: 7 }, port: 0 });
  const get = async (name) => { const r = await fetch(`http://127.0.0.1:${live.port}/api/miner/${name}`); return [r.status, await r.text()]; };
  try {
    assert.deepEqual(await get('rig%2Da%5F1'), await get('rig-a_1'));
  } finally {
    await live.close();
  }
});

// The turn being checked is none of the 64, though it comes first.
test('the turn being checked is not one of the 64 looked at', () => {
  const turns = new CheckTurns({ now: () => 1_000, peerMs: () => 0 });
  const me = turns.join('me');
  const all = Array.from({ length: 65 }, (_, i) => turns.join(`g${i}`));
  turns.want(me);
  for (const t of all) turns.want(t);
  for (const t of all.slice(0, LOOK_AHEAD_TURNS - 1)) turns.hold(t, true);
  assert.deepEqual(turns.upcoming(me, 3), [all[LOOK_AHEAD_TURNS - 1]]);
});

// A login is no part of a file written in its own minute (a pool that stops in the middle of a
// minute, with a share of an earlier minute not yet written).
test('a name that comes back is in the file of its minute as it was when the minute began', async () => {
  const { countsWithFile } = await import('./support/kept_names.js');
  const T0 = 1_800_000_000_000;
  let at = T0;
  const { stats, kept, drop } = countsWithFile({ now: () => at });
  try {
    const a = stats.login('rig-a');
    a.share({ ok: true }, 1024n);
    a.close();
    at = T0 + 5 * 60_000 + 30_000;
    stats.login('rig-a');
    assert.deepEqual([...kept().values()], [{ tag: 'rig-a', firstSeen: T0, lastSeen: T0, accepted: 1, stale: 0, refused: 0 }]);
  } finally {
    drop();
  }
});

// A login and a close are in the totals from the next minute, though no one had read the
// totals in that minute before them.
test('a login or a close is not in the totals of its own minute, read first after it', () => {
  const T0 = 1_800_000_000_000;
  let at = T0;
  const stats = openShearStats({ now: () => at });
  const held = () => { const p = stats.pool(); return [p.miners, p.connections, p.workerCount]; };
  at = T0 + 60_000 + 30_000;
  const seat = stats.login('rig-a');
  at += 1_000;
  assert.deepEqual(held(), [0, 0, 0]);
  at = T0 + 120_000;
  assert.deepEqual(held(), [1, 1, 1]);
  at = T0 + 180_000 + 30_000;
  seat.close();
  at += 1_000;
  assert.deepEqual(held(), [1, 1, 1]);
  at = T0 + 240_000;
  assert.deepEqual(held(), [0, 0, 0]);
});

// Nothing on a name's receipts path, or on any path the service does not name, looks at
// the counts, whoever is asked for.
test('no path with a name in it looks at the counts, a name\'s receipts and paths unknown to the service too', async () => {
  const { openShearBox } = await import('../src/shear_box.js');
  const { STATS_ROUTES } = await import('../src/shear_http.js');
  const stats = openShearStats();
  stats.login('Quokka-77').share({ ok: true }, 4096n);
  const touched = [];
  const watched = new Proxy(stats, { get(o, k) { touched.push(String(k)); return o[k]; } });
  const live = await startStatsHttp({ stats: watched, node: { height: 7 }, box: openShearBox(), publicHost: 'pool.example', port: 0 });
  const get = async (path) => { const r = await fetch(`http://127.0.0.1:${live.port}${path}`); return [r.status, await r.text()]; };
  try {
    assert.equal((await get('/api/miner/Quokka-77/receipts'))[0], 200);
    const near = new Set(['/api', '/api/mineview', '/api/miners', '/api/worker', '/api/workers', ...STATS_ROUTES.map((r) => r.replace(/\/$/, '')).filter((r) => r !== '/api/miner')]);
    for (const at of near) assert.deepEqual(await get(`${at}/Quokka-77`), [404, '{"ok":false,"reason":"not_found"}'], at);
    assert.deepEqual(touched, []);
  } finally {
    await live.close();
  }
});

// What the pool page asks the pool for is the pool's totals and its chain, and no name.
test('the pool page asks for no path of a name', async () => {
  const { fileURLToPath } = await import('node:url');
  const { pageVm } = await import('./support/page_vm.mjs');
  const home = pageVm(fileURLToPath(new URL('../public/index.html', import.meta.url)), { answers: { '/api/stats': { ok: true, book: 'regtest', miners: 1, workerCount: 1, accepted: 1, recentBlocks: [] } } });
  await home.settle();
  const asked = [...new Set(home.asked.map((a) => a.path))].sort();
  assert.ok(asked.includes('/api/stats'));
  assert.deepEqual(asked.filter((p) => !['/api/stats', '/api/mempool', '/api/explorer/circulation', '/api/explorer/recent'].includes(p)), []);
});
