// What a pool has seen, counted by the pool itself: the shares it took and the ones it refused,
// under each worker name and in all, and for the pool as a whole a hashrate reckoned from the
// work of the shares taken. The totals are read by the pool's own stats service (shear_http.js)
// and by nothing else. A name's counts are held in memory alone: no answer is made of them and
// none is written to the pool's file (the Owner's ruling of 25 December 2026). What is held of a
// name is its row (its shares taken, stale and refused, and the minutes it was first and last
// seen), that row as the minute began, and how many connections it has, which says who gives
// way when the table is full. No rate, no history
// and no work of a name is held. The blocks the pool found are counted for the pool as a whole
// only: no name's row says how many blocks were found under it (Owner ruling C-1244 card P4).
// The times a name was first and last seen are kept to the minute, so that nothing kept tells
// when within a minute a share was taken (for the miners' privacy: do not make it finer). For
// the same reason a name's row is kept as it stood when the minute began (in memory: no name
// is in the file); the pool-wide answer is made once a
// minute in the same way (but for its clock); the totals that move with each
// share are told to the public only as a quarter hour of the clock began, and only where eight
// shares or more were taken since they were last told, and eight or more inside the hours the
// told hashrate is reckoned over (publicTotals), so no reader who sends no share himself sees one
// share taken in them (one who mines here too knows his own, and can take them out of the
// figures); and the times of the pool's own finds are given to the
// minute. The pool-wide answer is totals only: no name is in it.
//
// A worker name is all a miner gives a pool (crypto/qr/miner_login.js). It is no secret and
// no wallet: nothing here holds an address, a key, a pay code, a commitment or where a
// connection came from, so nothing here can tie a name to a wallet or to a machine. Two rigs
// that log in with one name share one row; the pool's totals count each connection. Names are
// matched exactly as they were given: `Rig1` and `rig1` are two miners.
//
// The counts of a name are kept for as long as the pool runs, in memory alone. A pool that is
// given a file writes there the pool's own totals and its list of the blocks it found, and
// reads them back when it starts again: no name and nothing of a name is written (the Owner's
// ruling of 25 December 2026). The file is written again only after a share taken, from the
// start of the minute after it, with the counts as that minute began: a login, a close or a
// share refused alone puts nothing on disk. The file is the pool's owner's alone and holds
// those totals and times and no more: no name, address, key, pay code, commitment or
// connection. It names the chain it was counted on (the genesis id). A file of another chain,
// or one that does not read back whole, is removed as the pool starts (it may hold names of a
// pool before) and the counts begin again; one that cannot be opened is left. What belongs
// to one run begins again with each start: `since` (when this run began), who is connected,
// and a hashrate. The pool holds no coins and pays no one: a miner's credit is on the chain,
// and these figures are only what this pool saw.
import { closeSync, constants, fsyncSync, openSync, readFileSync, renameSync, rmSync, writeSync } from 'node:fs';
import { parseMinerLogin } from '../../crypto/qr/miner_login.js';

// A hashrate is reckoned over the last six hours, in quarter hours: a rig at the share floor
// sends a share every 27 to 55 minutes, and a window of minutes would read it as nothing or as
// many times its rate. The quarter hour still running is counted for the time it has run.
export const STATS_WINDOW_MS = 6 * 3_600_000;
export const STATS_BUCKET_MS = 15 * 60_000;
export const STATS_MINUTE_MS = 60_000;
// The totals the public is told (publicTotals) are renewed at a quarter hour of the clock with
// this many shares taken since the last time, or since the start of the run, and this many in
// the window their hashrate is reckoned over; and where they have not been renewed for this
// long, none is told.
export const STATS_TOTALS_SHARES = 8;
export const STATS_TOTALS_KEEP_MS = 6 * 3_600_000;
// As many names are kept as this. When another comes, a name with no share taken gives way,
// connected or not: the one seen longest ago with no connection, or where there is none such,
// the connected one seen longest ago (it waits, as a name that found no room does, and is
// counted again once a share of it is taken). A name with a share taken gives way only to
// another name with a share taken, when that one's first share is taken, and only while it
// has no connection. Where none can give way the new name waits, and is not counted until one
// does.
export const STATS_MINERS_MAX = 4096;

// The pool's list of the blocks it found is this long (Owner GO C-1190). A row is a block's
// id and height, when the pool found it and how long after the pool's block before it. It
// is kept apart from every worker name's counts: nothing in it says who found the block.
export const STATS_RECENT_BLOCKS = 10;
const BLOCK_ID = /^[0-9a-f]{96}$/;
// The file a pool keeps its counts in, in the folder it is given (shear_boot.js).
export const STATS_FILE = 'pool-miner-stats.json';
const STATS_FILE_VERSION = 2;
const ROW_KEYS = ['accepted', 'firstSeen', 'lastSeen', 'refused', 'stale', 'tag'];
const CHAIN_ID = /^[0-9a-f]{96}$/;

const count = (v) => Number.isSafeInteger(v) && v >= 0;
const minute = (t) => Math.floor(t / STATS_MINUTE_MS) * STATS_MINUTE_MS;
const quarterHour = (t) => Math.floor(t / STATS_BUCKET_MS) * STATS_BUCKET_MS;
const onMinute = (v) => count(v) && v % STATS_MINUTE_MS === 0;
const plain = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);

// The counts a file holds for this chain, or null: no file, another chain's, or one that is
// not whole. Nothing of a file that fails any check is used.
function keptCounts(text, chain, max) {
  let doc;
  try {
    doc = JSON.parse(text);
  } catch {
    return null;
  }
  if (!plain(doc) || doc.v !== STATS_FILE_VERSION || doc.chain !== chain || !plain(doc.all) || !Array.isArray(doc.miners) || doc.miners.length > max) return null;
  const a = doc.all;
  if (![a.accepted, a.stale, a.refused, a.blocks].every(count) || !(a.lastBlockAt === null || count(a.lastBlockAt))) return null;
  if (!Array.isArray(a.found) || a.found.length > STATS_RECENT_BLOCKS) return null;
  const found = [];
  for (const b of a.found) {
    if (!plain(b) || typeof b.id !== 'string' || !BLOCK_ID.test(b.id) || !count(b.height) || b.height < 1 || !count(b.foundAt) || !(b.foundInMs === null || count(b.foundInMs))) return null;
    found.push({ id: b.id, height: b.height, foundAt: b.foundAt, foundInMs: b.foundInMs });
  }
  // The rows of names a file of the form before holds are checked as they were (a file is whole
  // or it is not read) and nothing of them is kept: no name is read into the pool (the Owner's
  // ruling of 25 December 2026). `named`: whether the file holds any, so that it is written
  // again without them at once (openShearStats).
  const seen = new Set();
  for (const m of doc.miners) {
    if (!plain(m) || Object.keys(m).sort().join() !== ROW_KEYS.join() || typeof m.tag !== 'string' || seen.has(m.tag) || !parseMinerLogin({ worker: m.tag }).ok) return null;
    if (![m.accepted, m.stale, m.refused].every(count) || ![m.firstSeen, m.lastSeen].every(onMinute)) return null;
    seen.add(m.tag);
  }
  if (!count(doc.savedAt)) return null;
  return { all: { accepted: a.accepted, stale: a.stale, refused: a.refused, blocks: a.blocks, lastBlockAt: a.lastBlockAt, found }, named: seen.size > 0, savedAt: doc.savedAt };
}

const BUCKETS = STATS_WINDOW_MS / STATS_BUCKET_MS;

// The work taken in each of the last quarter hours, and in how many shares: quarter ->
// { work, shares }.
function took(buckets, at, work) {
  const m = Math.floor(at / STATS_BUCKET_MS);
  const b = buckets.get(m) ?? { work: 0n, shares: 0 };
  buckets.set(m, { work: b.work + work, shares: b.shares + 1 });
  for (const k of buckets.keys()) if (k <= m - BUCKETS) buckets.delete(k);
}

// Hashes a second over the window that ends now: the work of a share is the hashes it is
// expected to cost. The window runs from the start of its oldest quarter hour to now, so the
// quarter still running counts for the time it has run and no more; it is no longer than the
// time since `from` (a pool that began three minutes ago is reckoned over three), and never
// less than a minute.
function rate(buckets, at, from) {
  const m = Math.floor(at / STATS_BUCKET_MS);
  let work = 0n;
  for (const [k, b] of buckets) if (k > m - BUCKETS && k <= m) work += b.work;
  const span = Math.max(STATS_MINUTE_MS, Math.min(at - (m - BUCKETS + 1) * STATS_BUCKET_MS, at - from));
  // (A figure for a reader, not for the chain: a rig of less than one hash a second is not none.)
  return (Number(work) * 1000) / span;
}

// How many shares that rate is reckoned from.
function sharesIn(buckets, at) {
  const m = Math.floor(at / STATS_BUCKET_MS);
  let n = 0;
  for (const [k, b] of buckets) if (k > m - BUCKETS && k <= m) n += b.shares;
  return n;
}

// file: where the counts are kept from one run to the next, or null for a pool that keeps
// them in memory only. chain: the id of the chain they are counted on (its genesis id, hex).
export function openShearStats({ now = () => Date.now(), max = STATS_MINERS_MAX, file = null, chain = null } = {}) {
  if (typeof now !== 'function' || !Number.isInteger(max) || max < 1) throw new Error('stats_options');
  if (file !== null && (typeof file !== 'string' || file === '' || typeof chain !== 'string' || !CHAIN_ID.test(chain))) throw new Error('stats_options');
  const since = now();
  const miners = new Map();
  const all = { live: 0, accepted: 0, stale: 0, refused: 0, blocks: 0, lastBlockAt: null, minutes: new Map(), found: [] };
  // The file's text, where there is one that can be opened. One that is there and cannot be
  // opened (not the pool's to read, a fault of the disk) is left as it is: nothing is known of
  // it, and it may be the pool's totals with the wrong owner after a restore. `fileFault` says
  // it ('unread'), and the pool's owner is told.
  let text = null;
  let fileFault = null;
  if (file !== null) {
    try {
      text = readFileSync(file, 'utf8');
    } catch (err) {
      if (err?.code !== 'ENOENT') fileFault = 'unread';
    }
  }
  const kept = text === null ? null : keptCounts(text, chain, max);
  if (kept !== null) Object.assign(all, kept.all);
  // Write the file whole or not at all: a part beside it, then in its place. Never through a
  // link, and the pool's owner's alone.
  const write = (doc) => {
    const bytes = Buffer.from(`${JSON.stringify(doc)}\n`, 'utf8');
    const part = `${file}.part`;
    let fd = null;
    try {
      fd = openSync(part, constants.O_WRONLY | constants.O_CREAT | constants.O_TRUNC | (constants.O_NOFOLLOW ?? 0), 0o600);
      let done = 0;
      while (done < bytes.length) done += writeSync(fd, bytes, done);
      fsyncSync(fd);
      closeSync(fd);
      fd = null;
      renameSync(part, file);
      return true;
    } catch {
      if (fd !== null) {
        try {
          closeSync(fd);
        } catch {
          // (Nothing more to do with a file that would not close.)
        }
      }
      return false;
    }
  };
  // A file of the form before, with names in it, is written again now without them: its
  // totals as they stand in it, its time as it was. (A stop in the middle leaves the file
  // before whole, and the next start does this again. Where it cannot be written the pool
  // runs on, and says so: `unnamed` is false until it could be.)
  let unnamed = true;
  if (kept !== null && kept.named) {
    unnamed = write({ v: STATS_FILE_VERSION, chain, savedAt: kept.savedAt, all: { ...kept.all, found: kept.all.found.map((b) => ({ ...b })) }, miners: [] });
  } else if (file !== null) {
    // (A part a stop left beside a file is of no use to any run, and one the program before
    // left may hold names.)
    try {
      rmSync(`${file}.part`, { force: true });
    } catch {
      unnamed = false;
    }
    // A file that was read and nothing of it is used (not whole, of another chain, or not the
    // form this pool writes) may hold names all the same: it goes now, and not at the first save
    // after a share. The pool counts from nothing, as it would have with that file there, and
    // its owner is told (`fileFault` is 'removed').
    if (kept === null && text !== null) {
      try {
        rmSync(file, { force: true });
        fileFault = 'removed';
      } catch {
        unnamed = false;
      }
    }
    // (One that could not be opened may hold names: it is not known to hold none.)
    if (fileFault === 'unread') unnamed = false;
  }
  let lastRows = new Map();
  // Names with a connection that found no room in the table, or that gave way to another
  // while connected with no share taken: counted once a share of them is taken and a name
  // gives way to them, else not at all. A name leaves it when its last connection goes.
  const waiting = new Map();
  // The minute of the first change (a share taken) not yet written, or null, and the minute
  // of the last: what changed in the minute running is written from the next.
  let unsavedFrom = null;
  let changedIn = null;

  // A name's counts and times as they stood when the minute `m` began (kept in memory).
  const countsOf = (row, m) => ({ firstSeen: row.firstSeen, lastSeen: row.live > 0 ? m : row.lastSeen, accepted: row.accepted, stale: row.stale, refused: row.refused });
  // Before the first change to a name in a minute, its counts for that minute are kept: what
  // changes in the minute is written from the next.
  const freeze = (row, t) => {
    const m = minute(t);
    if (!row.view || row.view.minute !== m) row.view = { minute: m, counts: countsOf(row, m) };
  };
  // The pool as a whole as it stood when the minute `m` began, but for its clock.
  const poolOf = (m) => {
    // (`miners` is the number of connections, as `connections` is: how many different worker
    // names are connected is told nowhere. The field stays, for the published wallets and pages
    // that read it.)
    return {
      miners: all.live,
      connections: all.live,
      hashrate: rate(all.minutes, m, minute(since)),
      accepted: all.accepted,
      stale: all.stale,
      refused: all.refused,
      blocks: all.blocks,
      workerCount: all.live,
      lastFoundAt: all.lastBlockAt,
      recentBlocks: all.found.map((b) => ({ ...b })),
    };
  };
  // The totals that move with each share, as the public is told them (publicTotals): as they
  // stood when a quarter hour of the clock (00, 15, 30 or 45) began, renewed only at one that
  // has STATS_TOTALS_SHARES shares taken since the last renewal, or since this run began, and as
  // many inside the window of the hashrate it tells, so no reader who sends no share himself sees
  // one share taken in them (one who mines here too knows his own, and can take them out of the
  // figures). Shares the window has moved past stay counted as taken since the last renewal; the
  // renewal then waits until the window holds enough. None is told before the first renewal, nor
  // STATS_TOTALS_KEEP_MS after the last. `quarter`: the quarter hour the counts are in. Looked
  // at before each change and each reading, so where a later one has begun, the counts are still
  // those of the moment `quarter` ended, whenever that is seen. `toldSince`: what the told
  // hashrate is reckoned from, moved back with a clock that steps back, so that no share of this
  // run is from before it.
  let told = null;
  let quarter = quarterHour(since);
  let newlyTaken = 0;
  let toldSince = minute(since);
  const freezeQuarter = (t) => {
    const at = quarterHour(t);
    toldSince = Math.min(toldSince, minute(t));
    if (at > quarter) {
      const from = quarter + STATS_BUCKET_MS;
      if (newlyTaken >= STATS_TOTALS_SHARES && sharesIn(all.minutes, from) >= STATS_TOTALS_SHARES) {
        told = { from, totals: { hashrate: rate(all.minutes, from, toldSince), accepted: all.accepted, stale: all.stale, refused: all.refused } };
        newlyTaken = 0;
      }
      quarter = at;
    } else if (at < quarter - STATS_BUCKET_MS) {
      // The clock stepped back by two quarter-hour marks or more: nothing is renewed, and what is
      // counted for the next renewal begins at the new time, as at a start. (By fewer, the
      // quarter hours wait until the clock has passed the one it was in.)
      quarter = at;
      newlyTaken = 0;
      toldSince = Math.min(toldSince, at);
      if (told !== null) told.from = Math.min(told.from, at);
    }
    if (told !== null && at - told.from >= STATS_TOTALS_KEEP_MS) told = null;
  };
  let poolView = null;
  const freezePool = (t) => {
    freezeQuarter(t);
    const m = minute(t);
    if (poolView === null || poolView.minute !== m) poolView = { minute: m, answer: poolOf(m) };
  };

  // Room for one more name. Of the names with no share taken, the one seen longest ago with no
  // connection gives way, or where there is none, the connected one seen longest ago; for a
  // name whose first share was just taken (worked), where none of those is there, the one seen
  // longest ago of those with shares taken and no connection.
  const room = (worked) => {
    if (miners.size < max) return true;
    let fresh = null;
    let idle = null;
    let done = null;
    for (const row of miners.values()) {
      if (row.accepted === 0) {
        if (row.live > 0) {
          if (idle === null || row.lastSeen < idle.lastSeen) idle = row;
        } else if (fresh === null || row.lastSeen < fresh.lastSeen) {
          fresh = row;
        }
      } else if (row.live === 0 && (done === null || row.lastSeen < done.lastSeen)) {
        done = row;
      }
    }
    const out = fresh ?? idle ?? (worked ? done : null);
    if (out === null) return false;
    miners.delete(out.tag);
    // A name let go with a connection waits, as one that found no room does: its next login
    // finds the same row, and its first share taken gives it a place again (share, below).
    if (out.live > 0) waiting.set(out.tag, out);
    return true;
  };

  return {
    since,

    // A worker has logged in under `tag` and been given a job. Returns what its connection
    // tells of: share(result, work) for each share it sent and what the pool said of it
    // (work: the share's own, where the pool took it), and close() when it has gone.
    login(tag) {
      if (typeof tag !== 'string' || tag === '') throw new Error('stats_tag');
      const at = now();
      freezePool(at);
      let row = miners.get(tag) ?? waiting.get(tag);
      if (row !== undefined) freeze(row, at);
      if (row === undefined) {
        row = { tag, firstSeen: minute(at), lastSeen: minute(at), live: 0, accepted: 0, stale: 0, refused: 0 };
        if (room(false)) miners.set(tag, row);
        else waiting.set(tag, row);
      }
      row.live += 1;
      row.lastSeen = minute(at);
      all.live += 1;
      // (A login alone marks nothing for writing: the file changes only with a share taken.)
      let open = true;
      return {
        share(result, work = 0n) {
          if (!open) return;
          const t = now();
          freezePool(t);
          freeze(row, t);
          row.lastSeen = minute(t);
          if (result && result.ok === true) {
            // Only a share taken marks the counts for writing: what else changed with it (a
            // refused or stale count, a login, a close) is written with the next one taken.
            if (unsavedFrom === null) unsavedFrom = minute(t);
            changedIn = minute(t);
            row.accepted += 1;
            all.accepted += 1;
            newlyTaken += 1;
            if (waiting.get(row.tag) === row && room(true)) {
              waiting.delete(row.tag);
              miners.set(row.tag, row);
            }
            if (typeof work === 'bigint' && work > 0n) took(all.minutes, t, work);
            if (result.block === true) {
              all.blocks += 1;
              // To the minute. foundInMs runs from the minute of the pool's block before to this
              // one's minute, in whole minutes: both ends are minute marks, so it is not the
              // time between the two finds (two finds 2 s apart across a minute's start read 1
              // minute, and 118 s apart within two minutes read 1 minute too). null for the
              // first since it started.
              const foundAt = minute(t);
              const foundInMs = all.lastBlockAt === null ? null : Math.max(0, foundAt - minute(all.lastBlockAt));
              all.lastBlockAt = foundAt;
              if (typeof result.blockId === 'string' && BLOCK_ID.test(result.blockId) && Number.isSafeInteger(result.blockHeight) && result.blockHeight >= 1) {
                all.found.unshift({ id: result.blockId, height: result.blockHeight, foundAt, foundInMs });
                all.found.sort((x, y) => y.height - x.height || y.foundAt - x.foundAt);
                if (all.found.length > STATS_RECENT_BLOCKS) all.found.length = STATS_RECENT_BLOCKS;
              }
            }
          } else if (result && result.reason === 'share_stale') {
            // Built on a block that is no longer among the recent ones: the tip moved on.
            row.stale += 1;
            all.stale += 1;
          } else {
            row.refused += 1;
            all.refused += 1;
          }
        },
        close() {
          if (!open) return;
          open = false;
          freezePool(now());
          freeze(row, now());
          row.live -= 1;
          row.lastSeen = minute(now());
          all.live -= 1;
          if (row.live === 0 && waiting.get(row.tag) === row) waiting.delete(row.tag);
        },
      };
    },

    // The pool as a whole, as it stood when this minute began; its clock is now. Totals only: no
    // name is in it, nor a figure of one.
    pool() {
      const at = now();
      freezePool(at);
      return {
        ok: true,
        ...poolView.answer,
        recentBlocks: poolView.answer.recentBlocks.map((b) => ({ ...b })),
        since,
        // For a pool page (Owner ruling C-1182): the connections that hold a job, the pool's
        // clock and how long it has run, and when it last found a block (null: none yet).
        poolNow: at,
        uptimeMs: at - since,
      };
    },

    // The pool's totals that move with each share, as they stood when they were last renewed at
    // a quarter hour of the clock (freezeQuarter): { hashrate, accepted, stale, refused }, or
    // each of them null where there are none to tell. The stats service gives these.
    publicTotals() {
      freezeQuarter(now());
      return told === null ? { hashrate: null, accepted: null, stale: null, refused: null } : { ...told.totals };
    },

    // Write the counts to the pool's file, where it has one and they have changed. The file
    // is written whole beside the old one and put in its place, so that a pool that stops in
    // the middle leaves the old file or the new and never a part. Returns false when it
    // could not be written; the counts stay in memory and the next call tries again.
    // What is written is the counts as the minute running began, whenever it is called (at a
    // minute's start, shear_boot.js, and when the pool stops in the middle of one): what
    // changed in the minute is written from the next, so no file tells a second in a minute
    // at which a share was taken.
    // The rows of names as the last save reckoned them (each name with a share taken, its counts
    // as that minute began): what a file held of a name before names were no longer saved. In
    // memory alone, for the pool's own tests of its counts; no answer is made of it and nothing
    // serves it.
    keptRows() {
      return new Map([...lastRows].map(([tag, row]) => [tag, { ...row }]));
    },
    // How many of the names the pool holds a row for are connected now. In memory alone, for the
    // pool's own tests of which name gives way when the rows are full: no answer is made of it
    // and nothing serves it (the number of different names connected is told nowhere).
    connectedNamesHeld() {
      let named = 0;
      for (const row of miners.values()) if (row.live > 0) named += 1;
      return named;
    },
    // Whether a file that held names was written again without them (true where it held none).
    // Why the file found at the start was not used: 'unread' (it could not be opened, and is
    // left), 'removed' (it was read, nothing of it could be used, and it is gone), or null.
    get fileFault() {
      return fileFault;
    },
    get unnamed() {
      return unnamed;
    },
    save() {
      // (A file that could not be opened at the start is not written over: it may be the pool's
      // totals. This run's counts are in memory alone.)
      if (file === null || fileFault === 'unread' || unsavedFrom === null) return true;
      const at = now();
      const m = minute(at);
      // (Only changes of the minute running: none is written yet.)
      if (unsavedFrom >= m) return true;
      // The pool's totals, and a name's counts, as the minute began: what was kept before the
      // first change in it, or the counts as they are where nothing changed in it.
      const pool = poolView !== null && poolView.minute === m ? poolView.answer : null;
      const was = (row) => (row.view && row.view.minute === m ? row.view.counts : countsOf(row, m));
      const doc = {
        v: STATS_FILE_VERSION,
        chain,
        // To the minute, and says no second at which a share was taken.
        savedAt: m,
        all: pool !== null
          ? { accepted: pool.accepted, stale: pool.stale, refused: pool.refused, blocks: pool.blocks, lastBlockAt: pool.lastFoundAt, found: pool.recentBlocks.map((b) => ({ ...b })) }
          : { accepted: all.accepted, stale: all.stale, refused: all.refused, blocks: all.blocks, lastBlockAt: all.lastBlockAt, found: all.found.map((b) => ({ ...b })) },
        // No name is saved (the Owner's ruling of 25 December 2026). The list stays in the
        // form, empty, so that the program before reads a file this one wrote.
        miners: [],
      };
      if (!write(doc)) return false;
      // (A share taken in this minute is not in the file yet.)
      unsavedFrom = changedIn === m ? m : null;
      // What a file of the form before would have held of each name at this save: for the
      // pool's own tests of its counts (keptRows), in memory alone.
      lastRows = new Map([...miners.values()].map((row) => [row.tag, { tag: row.tag, ...was(row) }]).filter(([, row]) => row.accepted > 0));
      return true;
    },
  };
}
