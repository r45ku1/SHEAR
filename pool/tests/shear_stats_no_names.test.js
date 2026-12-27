// No worker name is saved (the Owner's ruling of 25 December 2026, plan part B5). The pool's
// counts file keeps the pool's own totals and its list of found blocks from one run to the next,
// and no name: not a name's counts, not the minutes it was seen. A file of the form before, with
// names in it, is read for its totals alone and written again at once without them. The form of
// the file stays the one the program before reads (version 2, a list of miners that is empty), so
// the way back to that program starts cleanly on a file this one wrote.
import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { CHAIN } from './support/kept_names.js';

const dirs = [];
test.afterEach(() => {
  for (const d of dirs.splice(0)) rmSync(d, { recursive: true, force: true });
});
const folder = () => {
  const d = mkdtempSync(join(tmpdir(), 'shear-stats-no-names-'));
  dirs.push(d);
  return d;
};
const ID = (n) => n.toString(16).padStart(2, '0').repeat(48);
const NAMES = ['Rig_A-01', 'rig-b', 'q7Lm2xZk9TtVw4RrYy8NnBb6Cc3DdEe5'];

// A file as the program before wrote it: the totals, and a row for each name.
function fileBefore(file, at) {
  const doc = {
    v: 2,
    chain: CHAIN,
    savedAt: at,
    all: { accepted: 47_170, stale: 8, refused: 2, blocks: 3, lastBlockAt: at - 600_000, found: [{ id: ID(9), height: 9, foundAt: at - 600_000, foundInMs: 90_000 }] },
    miners: NAMES.map((tag, i) => ({ tag, firstSeen: at - 3_600_000, lastSeen: at - 60_000 * i, accepted: 100 + i, stale: i, refused: 0 })),
  };
  writeFileSync(file, `${JSON.stringify(doc)}\n`, { mode: 0o600 });
  return doc;
}
const noName = (file) => {
  const text = readFileSync(file, 'utf8');
  for (const name of NAMES) assert.equal(text.includes(name), false, 'a name in the file');
  return JSON.parse(text);
};
// What the program before asks of a file before it reads anything of it (its keptCounts).
function readByTheProgramBefore(doc) {
  const count = (v) => Number.isSafeInteger(v) && v >= 0;
  const plain = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);
  if (!plain(doc) || doc.v !== 2 || doc.chain !== CHAIN || !plain(doc.all) || !Array.isArray(doc.miners)) return false;
  const a = doc.all;
  return [a.accepted, a.stale, a.refused, a.blocks].every(count) && (a.lastBlockAt === null || count(a.lastBlockAt)) && Array.isArray(a.found);
}

test('a file with names is read for the pool\'s totals alone, and written again at once with no name in it', async () => {
  const { openShearStats, STATS_FILE } = await import('../src/shear_stats.js');
  const file = join(folder(), STATS_FILE);
  const at = 1_800_000_000_000;
  const before = fileBefore(file, at);
  const stats = openShearStats({ now: () => at + 5_000, file, chain: CHAIN });
  // Written again as the pool opened: no share and no minute is waited for.
  const doc = noName(file);
  assert.deepEqual(doc, { v: 2, chain: CHAIN, savedAt: before.savedAt, all: before.all, miners: [] });
  if (process.platform !== 'win32') assert.equal(statSync(file).mode & 0o777, 0o600);
  // The totals go on from where they stood; no name is in the pool's memory.
  const pool = stats.pool();
  assert.deepEqual([pool.accepted, pool.stale, pool.refused, pool.blocks], [47_170, 8, 2, 3]);
  assert.deepEqual([...stats.keptRows().keys()], []);
  assert.equal(readByTheProgramBefore(doc), true, 'the program before reads this file');
});

test('shares taken under names put no name in the file, at any save', async () => {
  const { openShearStats, STATS_FILE } = await import('../src/shear_stats.js');
  const file = join(folder(), STATS_FILE);
  let at = 1_800_000_000_000;
  const stats = openShearStats({ now: () => at, file, chain: CHAIN });
  const rigs = NAMES.map((name) => stats.login(name));
  at += 60_000;
  for (const r of rigs) for (let i = 0; i < 4; i++) r.share({ ok: true }, 1024n);
  rigs[0].share({ ok: true, block: true, blockId: ID(7), blockHeight: 7 }, 1024n);
  rigs[1].share({ ok: false, reason: 'share_stale' });
  for (let minute = 0; minute < 3; minute++) {
    at += 60_000;
    assert.equal(stats.save(), true);
    const doc = noName(file);
    assert.deepEqual(doc.miners, []);
    assert.equal(readByTheProgramBefore(doc), true);
  }
  const doc = noName(file);
  assert.deepEqual([doc.all.accepted, doc.all.stale, doc.all.blocks], [13, 1, 1]);
  // The next run has the totals, and no name.
  rigs.forEach((r) => r.close());
  const next = openShearStats({ now: () => at + 60_000, file, chain: CHAIN });
  assert.deepEqual([next.pool().accepted, next.pool().blocks], [13, 1]);
  assert.deepEqual([...next.keptRows().keys()], []);
});

test('a stop half way through the writing leaves a whole file, and the next start writes it without names', async () => {
  const { openShearStats, STATS_FILE } = await import('../src/shear_stats.js');
  const file = join(folder(), STATS_FILE);
  const at = 1_800_000_000_000;
  const before = fileBefore(file, at);
  // What a stop in the middle of a write leaves: the file before, whole, and a part beside it.
  writeFileSync(`${file}.part`, '{"v":2,"chain":"', { mode: 0o600 });
  openShearStats({ now: () => at + 5_000, file, chain: CHAIN });
  assert.deepEqual(noName(file).all, before.all);
  assert.equal(existsSync(`${file}.part`), false, 'no part left beside it');
});

// (A file nothing is read of may hold names all the same: one cut short, one of another chain, or
// a part the program before left beside it. Left until the first save after a share, the names
// would lie there for as long as no share comes.)
test('a file that is not whole, or of another chain, is unread and gone at once, with any part beside it', async () => {
  const { openShearStats, STATS_FILE } = await import('../src/shear_stats.js');
  const { existsSync } = await import('node:fs');
  const at = 1_800_000_000_000;
  const cases = [
    (file) => writeFileSync(file, `{"v":2,"chain":"${CHAIN}","miners":[{"tag":"${NAMES[0]}"`, { mode: 0o600 }),
    (file) => { const doc = fileBefore(file, at); writeFileSync(file, JSON.stringify({ ...doc, chain: ID(7) }), { mode: 0o600 }); },
  ];
  for (const make of cases) {
    const file = join(folder(), STATS_FILE);
    make(file);
    writeFileSync(`${file}.part`, `{"miners":[{"tag":"${NAMES[1]}"`, { mode: 0o600 });
    const stats = openShearStats({ now: () => at, file, chain: CHAIN });
    assert.equal(stats.pool().accepted, 0);
    assert.equal(stats.unnamed, true);
    assert.equal(existsSync(file), false, 'the file that was not read is gone');
    assert.equal(existsSync(`${file}.part`), false, 'and the part beside it');
  }
});

test('where the file cannot be written again at the start the pool knows it, and the names go at the next save', async () => {
  const { openShearStats, STATS_FILE, STATS_MINUTE_MS } = await import('../src/shear_stats.js');
  const file = join(folder(), STATS_FILE);
  let at = 1_800_000_000_000;
  fileBefore(file, at);
  // (Something in the way of the part the file is written through.)
  mkdirSync(`${file}.part`);
  const stats = openShearStats({ now: () => at, file, chain: CHAIN });
  assert.equal(stats.unnamed, false);
  assert.equal(stats.pool().accepted, 47_170);
  assert.deepEqual([...stats.keptRows().keys()], []);
  rmSync(`${file}.part`, { recursive: true });
  stats.login('rig-new').share({ ok: true }, 1024n);
  at += STATS_MINUTE_MS;
  assert.equal(stats.save(), true);
  assert.equal(noName(file).all.accepted, 47_171);
  // A file with no name in it needs no writing again.
  assert.equal(openShearStats({ now: () => at, file, chain: CHAIN }).unnamed, true);
});

test('a pool started on a folder with a file of names writes it again without them before a miner is served, and says nothing of it', async () => {
  const { startShearPool } = await import('../src/shear_boot.js');
  const { STATS_FILE } = await import('../src/shear_stats.js');
  const { QR_REGTEST_NAME } = await import('../../crypto/qr/params.js');
  const dir = folder();
  const said = [];
  const probe = await startShearPool({ book: QR_REGTEST_NAME });
  const chain = Buffer.from(probe.node.genesis.id).toString('hex');
  await probe.close();
  const at = 1_800_000_000_000;
  const doc = fileBefore(join(dir, STATS_FILE), at);
  writeFileSync(join(dir, STATS_FILE), `${JSON.stringify({ ...doc, chain })}\n`, { mode: 0o600 });
  const live = await startShearPool({ book: QR_REGTEST_NAME, stats: { host: '127.0.0.1', port: 0 }, statsDir: dir, statsNow: () => at + 5_000, log: (line) => said.push(line) });
  try {
    const now = noName(join(dir, STATS_FILE));
    assert.deepEqual([now.miners, now.all.accepted, now.all.blocks], [[], 47_170, 3]);
    assert.equal(live.stats.pool().accepted, 47_170);
    for (const line of said) for (const name of NAMES) assert.equal(JSON.stringify(line).includes(name), false);
    assert.equal(said.some((l) => JSON.stringify(l).includes('stats_names_unwritten')), false);
  } finally {
    await live.close();
  }
});

test('a counts file that cannot be opened is left as it is and never written over, and the pool says so', async () => {
  // (A folder in the file's place stands for a file the pool may not read: the read fails, and
  // not because nothing is there.)
  const { startShearPool } = await import('../src/shear_boot.js');
  const { openShearStats, STATS_FILE, STATS_MINUTE_MS } = await import('../src/shear_stats.js');
  const { QR_REGTEST_NAME } = await import('../../crypto/qr/params.js');
  const dir = folder();
  const file = join(dir, STATS_FILE);
  mkdirSync(file);
  writeFileSync(join(file, 'inside'), 'the totals of a pool before');
  let at = 1_800_000_000_000;
  const stats = openShearStats({ now: () => at, file, chain: CHAIN });
  assert.equal(stats.fileFault, 'unread');
  assert.equal(stats.unnamed, false, 'not known to hold no name');
  stats.login('rig-a').share({ ok: true }, 1024n);
  at += STATS_MINUTE_MS;
  assert.equal(stats.save(), true);
  assert.equal(readFileSync(join(file, 'inside'), 'utf8'), 'the totals of a pool before');
  assert.equal(existsSync(`${file}.part`), false);

  const said = [];
  const live = await startShearPool({ book: QR_REGTEST_NAME, statsDir: dir, log: (l) => said.push(l) });
  await live.close();
  assert.deepEqual(said.filter((l) => l.event === 'stats_file'), [{ event: 'stats_file', state: 'unread' }]);
  assert.equal(said.filter((l) => l.event === 'stats_names_unwritten').length, 0);
  assert.equal(readFileSync(join(file, 'inside'), 'utf8'), 'the totals of a pool before');
});

test('a counts file that is read and not whole is removed, and the pool says its totals begin again', async () => {
  const { startShearPool } = await import('../src/shear_boot.js');
  const { openShearStats, STATS_FILE } = await import('../src/shear_stats.js');
  const { QR_REGTEST_NAME } = await import('../../crypto/qr/params.js');
  const dir = folder();
  const file = join(dir, STATS_FILE);
  writeFileSync(file, '{"v":1,"all":{"accepted":12');
  const stats = openShearStats({ now: () => 1_800_000_000_000, file, chain: CHAIN });
  assert.equal(stats.fileFault, 'removed');
  assert.equal(existsSync(file), false);
  assert.equal(openShearStats({ now: () => 1_800_000_000_000, file, chain: CHAIN }).fileFault, null, 'no file is no fault');

  writeFileSync(file, '{"v":1,"all":{"accepted":12');
  const said = [];
  const live = await startShearPool({ book: QR_REGTEST_NAME, statsDir: dir, log: (l) => said.push(l) });
  await live.close();
  assert.deepEqual(said.filter((l) => l.event === 'stats_file'), [{ event: 'stats_file', state: 'removed' }]);
});

// The totals of the pool count connections, not names: the totals of two pools that differ
// only in which names are connected are the same.
test('the pool totals count connections alone, whatever names they are under', async () => {
  const { openShearStats, STATS_MINUTE_MS } = await import('../src/shear_stats.js');
  const T = 1_797_811_200_000;
  const read = (xThere) => {
    let at = T;
    const stats = openShearStats({ now: () => at });
    stats.login('rig-a');
    // (The same number of connections in both: the name looked for, or another.)
    stats.login(xThere ? 'rig-x' : 'rig-b');
    at += STATS_MINUTE_MS;
    const before = stats.pool();
    stats.login('rig-x');
    at += STATS_MINUTE_MS;
    return [before, stats.pool()];
  };
  const [thereBefore, thereAfter] = read(true);
  const [awayBefore, awayAfter] = read(false);
  assert.deepEqual(thereBefore, awayBefore);
  assert.deepEqual(thereAfter, awayAfter);
  assert.equal(thereAfter.miners, thereAfter.connections, 'one figure, told under both names');
  assert.equal(thereAfter.connections, 3);
});
