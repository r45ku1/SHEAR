// A pool keeps its own totals and its list of the blocks it found from one run to the next
// (COS-81), and no worker name (the Owner's ruling of 25 December 2026): they are written to one
// file of the pool's owner alone and read back when the pool starts again on the same chain.
// What belongs to a run begins again: who is connected, each name's counts, a hashrate, the
// run's own start and its own count of blocks. A file of another chain, or one that is not
// whole, is left unread. (What the pool holds of a name while it runs is read from its memory:
// support/kept_names.js.)
import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { CHAIN, rowsOf } from './support/kept_names.js';
import { rig } from './support/stratum_rig.js';

const OTHER = 'cd'.repeat(48);
const ID = (n) => n.toString(16).padStart(2, '0').repeat(48);

const pools = [];
const dirs = [];
const socks = [];
test.afterEach(async () => {
  for (const s of socks.splice(0)) s.destroy();
  for (const live of pools.splice(0)) await live.close();
  for (const d of dirs.splice(0)) rmSync(d, { recursive: true, force: true });
});
const folder = () => {
  const d = mkdtempSync(join(tmpdir(), 'shear-stats-keep-'));
  dirs.push(d);
  return d;
};

test('the pool\'s totals are written and read back by the next run, and each name\'s counts begin again', async () => {
  const { openShearStats, STATS_FILE } = await import('../src/shear_stats.js');
  const file = join(folder(), STATS_FILE);
  let at = 1_800_000_000_000;
  const first = openShearStats({ now: () => at, file, chain: CHAIN });
  // Nothing counted: nothing to write, and no file.
  assert.equal(first.save(), true);
  assert.equal(existsSync(file), false);
  const a = first.login('Rig_A-01');
  const b = first.login('rig-b');
  at += 60_000;
  for (let i = 0; i < 5; i++) a.share({ ok: true }, 1024n);
  a.share({ ok: true, block: true, blockId: ID(7), blockHeight: 7 }, 1024n);
  a.share({ ok: false, reason: 'share_stale' });
  a.share({ ok: false, reason: 'share_work' });
  b.share({ ok: true }, 2048n);
  at += 30_000;
  b.close();
  at += 30_000;
  const pool0 = first.pool();
  assert.equal(first.save(), true);
  const was = { a: rowsOf(first).get('Rig_A-01'), b: rowsOf(first).get('rig-b'), pool: pool0 };
  assert.deepEqual([was.a, was.b], [
    { tag: 'Rig_A-01', firstSeen: at - 120_000, lastSeen: at, accepted: 6, stale: 1, refused: 1 },
    { tag: 'rig-b', firstSeen: at - 120_000, lastSeen: at - 60_000, accepted: 1, stale: 0, refused: 0 },
  ]);
  if (process.platform !== 'win32') assert.equal(statSync(file).mode & 0o777, 0o600);
  // One file, written whole: nothing is left beside it.
  assert.deepEqual(readdirSync(join(file, '..')), [STATS_FILE]);
  // It holds the totals and the blocks, and no more: no name.
  const doc = JSON.parse(readFileSync(file, 'utf8'));
  assert.deepEqual(Object.keys(doc).sort(), ['all', 'chain', 'miners', 'savedAt', 'v']);
  assert.deepEqual(Object.keys(doc.all).sort(), ['accepted', 'blocks', 'found', 'lastBlockAt', 'refused', 'stale']);
  assert.deepEqual(doc.miners, []);
  for (const name of ['Rig_A-01', 'rig-b']) assert.equal(readFileSync(file, 'utf8').includes(name), false);
  // Unchanged counts are not written again.
  const stamp = statSync(file).mtimeMs;
  assert.equal(first.save(), true);
  assert.equal(statSync(file).mtimeMs, stamp);

  // The next run, an hour later.
  at += 3_600_000;
  const next = openShearStats({ now: () => at, file, chain: CHAIN });
  const pool = next.pool();
  assert.deepEqual(
    [pool.accepted, pool.stale, pool.refused, pool.blocks, pool.lastFoundAt, pool.recentBlocks],
    [was.pool.accepted, was.pool.stale, was.pool.refused, was.pool.blocks, was.pool.lastFoundAt, was.pool.recentBlocks],
  );
  assert.deepEqual([pool.miners, pool.connections, pool.hashrate, pool.since, pool.uptimeMs], [0, 0, 0, at, 0]);

  // The name comes back: its counts begin again, and the hashrate is of this run alone. The
  // block is found in the run's first minute, and so given as found at its start. A name is
  // still matched exactly as it was given.
  const again = next.login('Rig_A-01');
  next.login('rig_a-01').share({ ok: false, reason: 'share_work' });
  at += 30_000;
  again.share({ ok: true, block: true, blockId: ID(9), blockHeight: 9 }, 6000n);
  at += 30_000;
  assert.equal(next.pool().hashrate, 100);
  assert.deepEqual(next.pool().recentBlocks.map((r) => [r.height, r.foundInMs]), [[9, next.since - was.pool.lastFoundAt], [7, null]]);
  assert.equal(next.save(), true);
  assert.deepEqual([...rowsOf(next).values()], [{ tag: 'Rig_A-01', firstSeen: at - 60_000, lastSeen: at, accepted: 1, stale: 0, refused: 0 }]);
  assert.deepEqual(JSON.parse(readFileSync(file, 'utf8')).miners, []);
  const third = openShearStats({ now: () => at, file, chain: CHAIN });
  assert.deepEqual([third.pool().accepted, third.pool().blocks], [8, 2]);
});

test('a file of another chain, or one that is not whole, is left unread', async () => {
  const { openShearStats, STATS_FILE, STATS_MINUTE_MS } = await import('../src/shear_stats.js');
  const file = join(folder(), STATS_FILE);
  let at = 1_800_000_000_000;
  const first = openShearStats({ now: () => at, file, chain: CHAIN });
  first.login('rig-a').share({ ok: true }, 1024n);
  // (Written from the minute after the share.)
  at += STATS_MINUTE_MS;
  assert.equal(first.save(), true);
  const good = readFileSync(file, 'utf8');
  assert.equal(openShearStats({ now: () => at, file, chain: CHAIN }).pool().accepted, 1);
  // Another chain (a new genesis): the counts begin again.
  const other = openShearStats({ now: () => at, file, chain: OTHER });
  assert.equal(other.pool().accepted, 0);
  // Not whole, or not what the pool writes: nothing of it is used.
  const doc = JSON.parse(good);
  assert.equal(doc.v, 2);
  // A file of the form before, with a name's row in it, is read (and written again without
  // the row: shear_stats_no_names.test.js); one whose row is not whole is not read at all.
  const row = { tag: 'rig-a', firstSeen: doc.savedAt - STATS_MINUTE_MS, lastSeen: doc.savedAt, accepted: 1, stale: 0, refused: 0 };
  writeFileSync(file, JSON.stringify({ ...doc, miners: [row] }));
  assert.equal(openShearStats({ now: () => at, file, chain: CHAIN }).pool().accepted, 1);
  const bad = [
    good.slice(0, good.length / 2),
    '',
    'null',
    JSON.stringify({ ...doc, v: doc.v + 1 }),
    // The earlier form, which kept the blocks found under each name.
    JSON.stringify({ ...doc, v: 1, miners: [{ ...row, blocks: 0 }] }),
    JSON.stringify({ ...doc, miners: [{ ...row, blocks: 0 }] }),
    JSON.stringify({ ...doc, miners: [{ ...row, firstSeen: row.firstSeen + 1 }] }),
    JSON.stringify({ ...doc, miners: [{ ...row, accepted: -1 }] }),
    JSON.stringify({ ...doc, miners: [{ ...row, accepted: 1.5 }] }),
    JSON.stringify({ ...doc, miners: [row, row] }),
    JSON.stringify({ ...doc, miners: [{ ...row, tag: 'no such name!' }] }),
    JSON.stringify({ ...doc, miners: [{ ...row, tag: '' }] }),
    JSON.stringify({ ...doc, all: { ...doc.all, blocks: '1' } }),
    JSON.stringify({ ...doc, all: { ...doc.all, found: [{ id: 'zz', height: 1, foundAt: 1, foundInMs: null }] } }),
  ];
  for (const text of bad) {
    writeFileSync(file, text);
    const s = openShearStats({ now: () => at, file, chain: CHAIN });
    assert.equal(s.pool().accepted, 0, text.slice(0, 60));
  }
  // More names than the pool keeps.
  writeFileSync(file, JSON.stringify({ ...doc, miners: [row, { ...row, tag: 'rig-b' }] }));
  assert.equal(openShearStats({ now: () => at, file, chain: CHAIN, max: 2 }).pool().accepted, 1);
  writeFileSync(file, JSON.stringify({ ...doc, miners: [row, { ...row, tag: 'rig-b' }] }));
  assert.equal(openShearStats({ now: () => at, file, chain: CHAIN, max: 1 }).pool().accepted, 0);
  // A file must come with the chain it is of.
  assert.throws(() => openShearStats({ file }), /stats_options/);
  assert.throws(() => openShearStats({ file, chain: 'abc' }), /stats_options/);
  // A folder that is not there: the write fails and says so; the counts stay in memory.
  const lost = openShearStats({ now: () => at, file: join(file, 'none', STATS_FILE), chain: CHAIN });
  lost.login('rig-a').share({ ok: true }, 1024n);
  // In the minute after the share: the write, made once a minute.
  at += STATS_MINUTE_MS;
  assert.equal(lost.save(), false);
  assert.equal(lost.pool().accepted, 1);
});

test('a pool with a folder for its counts has its totals again after a restart, and no name is in the folder', async () => {
  const { startShearPool } = await import('../src/shear_boot.js');
  const { STATS_FILE, STATS_MINUTE_MS } = await import('../src/shear_stats.js');
  const dir = folder();
  const read = async (live, path) => (await fetch(`http://127.0.0.1:${live.statsPort}${path}`)).json();
  // The counts' own clock: the name is read in the minute after its share.
  let t = 1_800_000_000_000;
  const start = async () => {
    const live = await startShearPool({ book: QR_REGTEST_NAME, stats: { host: '127.0.0.1', port: 0 }, statsDir: dir, statsNow: () => t });
    pools.push(live);
    return live;
  };
  const one = await start();
  const r = await rig(one, { name: 'Rig_Kept-07', socks, dirs });
  const reply = await r.send(r.block());
  assert.equal(reply.ok, true, reply.reason);
  t += STATS_MINUTE_MS;
  const before = one.stats.pool();
  assert.deepEqual([before.accepted, before.miners], [1, 1]);
  r.w.sock.destroy();
  await one.close();
  pools.splice(pools.indexOf(one), 1);
  // Written as the pool stopped, for its owner alone.
  const file = join(dir, STATS_FILE);
  if (process.platform !== 'win32') assert.equal(statSync(file).mode & 0o777, 0o600);
  const kept = rowsOf(one.stats).get('Rig_Kept-07');
  assert.deepEqual([rowsOf(one.stats).size, kept.accepted, kept.firstSeen], [1, 1, t - STATS_MINUTE_MS]);
  for (const name of readdirSync(dir)) assert.equal(readFileSync(join(dir, name), 'utf8').includes('Rig_Kept-07'), false, name);
  assert.deepEqual(JSON.parse(readFileSync(file, 'utf8')).miners, []);

  const two = await start();
  const pool = await read(two, '/api/stats');
  // (The public total of shares is none until a quarter hour renews it: the counts hold it.)
  assert.deepEqual([two.stats.pool().accepted, pool.accepted, pool.blocks, pool.miners], [1, null, 1, 0]);
  assert.ok(pool.since >= before.since);
  // The pool-wide answer names no worker.
  assert.ok(!JSON.stringify(pool).includes('Rig_Kept-07'));
  // The name's own counts begin again; the pool's total goes on.
  two.stats.login('Rig_Kept-07').share({ ok: true }, 1024n);
  t += STATS_MINUTE_MS;
  assert.equal(two.stats.save(), true);
  assert.deepEqual([rowsOf(two.stats).get('Rig_Kept-07').accepted, rowsOf(two.stats).get('Rig_Kept-07').firstSeen], [1, t - STATS_MINUTE_MS]);
  assert.equal(JSON.parse(readFileSync(file, 'utf8')).all.accepted, 2);

  // A folder others can read is refused before a miner is served.
  if (process.platform !== 'win32') {
    const open = folder();
    const { chmodSync } = await import('node:fs');
    chmodSync(open, 0o755);
    await assert.rejects(startShearPool({ book: QR_REGTEST_NAME, statsDir: open }), (e) => e.code === 'stats_folder');
  }
});

test('a name with no share taken is not held at a save: only a name that did work, and neither is written', async () => {
  const { openShearStats, STATS_FILE } = await import('../src/shear_stats.js');
  const file = join(folder(), STATS_FILE);
  let at = 1_800_000_000_000;
  const stats = openShearStats({ now: () => at, file, chain: CHAIN });
  const idle = stats.login('rig-idle');
  idle.share({ ok: false, reason: 'share_work' });
  const busy = stats.login('rig-busy');
  busy.share({ ok: true }, 1000n);
  at += 120_000;
  assert.equal(stats.save(), true);
  const doc = JSON.parse(readFileSync(file, 'utf8'));
  assert.deepEqual([...rowsOf(stats).keys()], ['rig-busy']);
  assert.deepEqual([doc.miners, doc.all.accepted], [[], 1]);
});

test('a login with no share taken leaves the file unwritten: only a share taken marks the counts for writing', async () => {
  const { openShearStats, STATS_FILE } = await import('../src/shear_stats.js');
  const file = join(folder(), STATS_FILE);
  let at = 1_800_000_000_000;
  const stats = openShearStats({ now: () => at, file, chain: CHAIN });
  // A login and its close alone: nothing is written.
  stats.login('rig1').close();
  at += 60_000;
  assert.equal(stats.save(), true);
  assert.equal(existsSync(file), false);
  // A login that stays: nothing is written either.
  const stays = stats.login('rig2');
  at += 60_000;
  assert.equal(stats.save(), true);
  assert.equal(existsSync(file), false);
  // A share taken is written, from the next minute: in its own minute nothing is written yet.
  stays.share({ ok: true }, 1000n);
  assert.equal(stats.save(), true);
  assert.equal(existsSync(file), false);
  at += 60_000;
  assert.equal(stats.save(), true);
  const bytes = readFileSync(file);
  assert.deepEqual([...rowsOf(stats).values()].map((m) => [m.tag, m.accepted]), [['rig2', 1]]);
  assert.deepEqual([JSON.parse(bytes).miners, JSON.parse(bytes).all.accepted], [[], 1]);
  // A name with a share counted logs in again, and goes, with no share: the file is not
  // written again.
  at += 60_000;
  stats.login('rig2').close();
  stays.close();
  at += 60_000;
  stats.login('rig3');
  // A share refused, or one built on a tip that moved on, is no share taken.
  const other = stats.login('rig4');
  other.share({ ok: false, reason: 'share_work' });
  other.share({ ok: false, reason: 'share_stale' });
  at += 60_000;
  assert.equal(stats.save(), true);
  assert.deepEqual(readFileSync(file), bytes);
});

test('the stats file is written on minute starts: by the counts\' clock, and its savedAt is to the minute', async () => {
  const { openShearStats, STATS_FILE, STATS_MINUTE_MS } = await import('../src/shear_stats.js');
  // The counts alone: a save at any moment says the minute, never the millisecond.
  const file = join(folder(), STATS_FILE);
  let at = 1_800_000_000_000 + 1_234;
  const alone = openShearStats({ now: () => at, file, chain: CHAIN });
  alone.login('rig-a').share({ ok: true }, 1024n);
  at += STATS_MINUTE_MS + 2_345;
  assert.equal(alone.save(), true);
  assert.equal(JSON.parse(readFileSync(file, 'utf8')).savedAt, at - 1_234 - 2_345);

  // Over the pool: its counts' clock runs with real time from ten seconds before a minute's
  // end. The share is taken in that minute; the file is written at the next minute's start,
  // not a minute after the pool started.
  const { startShearPool } = await import('../src/shear_boot.js');
  const dir = folder();
  const from = performance.now();
  const base = 1_800_000_000_000 + STATS_MINUTE_MS - 10_000;
  const clock = () => base + Math.floor(performance.now() - from);
  const live = await startShearPool({ book: QR_REGTEST_NAME, stats: { host: '127.0.0.1', port: 0 }, statsDir: dir, statsNow: clock });
  pools.push(live);
  const r = await rig(live, { name: 'Rig_Minute-01', socks, dirs });
  const reply = await r.send(r.share());
  assert.equal(reply.ok, true, reply.reason);
  assert.ok(clock() < base + 10_000, 'the share was taken before the minute ended');
  const kept = join(dir, STATS_FILE);
  while (!existsSync(kept) && performance.now() - from < 25_000) await new Promise((done) => setTimeout(done, 50));
  assert.equal(existsSync(kept), true, 'the file was written at the minute\'s start');
  const doc = JSON.parse(readFileSync(kept, 'utf8'));
  assert.equal(doc.savedAt % STATS_MINUTE_MS, 0);
  assert.equal(doc.savedAt, base + 10_000);
  assert.ok(clock() >= base + 10_000, 'not before the minute\'s start');
  assert.deepEqual([doc.miners, doc.all.accepted], [[], 1]);
  assert.deepEqual([...rowsOf(live.stats).keys()], ['Rig_Minute-01']);
});

test('stats_file_as_minute_began: a file written in the middle of a minute (as the pool stops) holds the counts as that minute began', async () => {
  const { openShearStats, STATS_FILE, STATS_MINUTE_MS } = await import('../src/shear_stats.js');
  const file = join(folder(), STATS_FILE);
  const T0 = 1_800_000_000_000;
  let at = T0 + 30_000;
  const stats = openShearStats({ now: () => at, file, chain: CHAIN });
  const rig7 = stats.login('rig7');
  rig7.share({ ok: true }, 1024n);
  // 12:01:00: the minute's start write holds the share of 12:00.
  at = T0 + STATS_MINUTE_MS;
  assert.equal(stats.save(), true);
  const kept = () => JSON.parse(readFileSync(file, 'utf8'));
  const first = kept();
  const names = () => [...rowsOf(stats).values()].map((m) => [m.tag, m.accepted]);
  assert.deepEqual([first.savedAt, first.all.accepted, first.miners, names()], [T0 + STATS_MINUTE_MS, 1, [], [['rig7', 1]]]);
  // 12:01:41 a share and a block are taken; 12:01:43 the pool stops and writes its file.
  at = T0 + STATS_MINUTE_MS + 41_000;
  rig7.share({ ok: true, block: true, blockId: 'ab'.repeat(48), blockHeight: 9 }, 1024n);
  stats.login('rig8').share({ ok: true }, 1024n);
  at = T0 + STATS_MINUTE_MS + 43_000;
  rig7.close();
  assert.equal(stats.save(), true);
  // It holds what the file of the minute's start holds: nothing of 12:01:41.
  assert.deepEqual(kept(), first);
  assert.deepEqual(names(), [['rig7', 1]]);
  // The next minute's start writes them.
  at = T0 + 2 * STATS_MINUTE_MS;
  assert.equal(stats.save(), true);
  const next = kept();
  assert.deepEqual([next.all.accepted, next.all.blocks, next.miners, names()], [3, 1, [], [['rig7', 2], ['rig8', 1]]]);
});

test('stats_file_as_minute_began_at_stop: a pool that stops in the middle of a minute writes the counts as that minute began', async () => {
  const { startShearPool } = await import('../src/shear_boot.js');
  const { STATS_FILE, STATS_MINUTE_MS } = await import('../src/shear_stats.js');
  const dir = folder();
  let t = 1_800_000_000_000 + 10_000;
  const live = await startShearPool({ book: QR_REGTEST_NAME, stats: { host: '127.0.0.1', port: 0 }, statsDir: dir, statsNow: () => t });
  pools.push(live);
  const r = await rig(live, { name: 'Rig_Stop-01', socks, dirs });
  const one = await r.send(r.share());
  assert.equal(one.ok, true, one.reason);
  // In the next minute, at its 30th second, a second share; then the pool stops.
  t += STATS_MINUTE_MS + 20_000;
  const two = await r.send(r.share());
  assert.equal(two.ok, true, two.reason);
  r.w.sock.destroy();
  await live.close();
  pools.splice(pools.indexOf(live), 1);
  const doc = JSON.parse(readFileSync(join(dir, STATS_FILE), 'utf8'));
  assert.deepEqual([doc.savedAt, doc.all.accepted, doc.miners], [1_800_000_000_000 + STATS_MINUTE_MS, 1, []]);
  assert.deepEqual([...rowsOf(live.stats).values()].map((m) => [m.tag, m.accepted]), [['Rig_Stop-01', 1]]);
});
