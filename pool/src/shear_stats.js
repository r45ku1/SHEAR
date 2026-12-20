// What a pool has seen of each worker name, counted by the pool itself: the shares it took,
// the ones it refused, the blocks among them, and a hashrate reckoned from the work of the
// shares taken. It is read by the pool's own stats service (shear_http.js) and by nothing else.
//
// A worker name is all a miner gives a pool (crypto/qr/miner_login.js). It is no secret and
// no wallet: nothing here holds an address, a key, a pay code, a commitment or where a
// connection came from, so nothing here can tie a name to a wallet or to a machine. Two rigs
// that log in with one name are counted as one. Names are matched exactly as they were
// given: `Rig1` and `rig1` are two miners.
//
// The counts are kept in memory and begin again when the pool starts (`since`). The pool
// holds no coins and pays no one: a miner's credit is on the chain, and these figures are
// only what this pool saw.

// A hashrate is reckoned over the last ten minutes, in whole minutes.
export const STATS_WINDOW_MS = 600_000;
export const STATS_MINUTE_MS = 60_000;
// As many names are kept as this. When another comes, the name seen longest ago that has no
// connection gives way; where every name has a connection the new one is not counted.
export const STATS_MINERS_MAX = 4096;

// The pool's list of the blocks it found is this long (Owner GO C-1190). A row is a block's
// id and height, when the pool found it and how long after the pool's block before it. It
// is kept apart from every worker name's counts: nothing in it says who found the block.
export const STATS_RECENT_BLOCKS = 10;
const BLOCK_ID = /^[0-9a-f]{96}$/;

const MINUTES = STATS_WINDOW_MS / STATS_MINUTE_MS;

// The work taken in each of the last minutes: minute -> work.
function took(minutes, at, work) {
  const m = Math.floor(at / STATS_MINUTE_MS);
  minutes.set(m, (minutes.get(m) ?? 0n) + work);
  for (const k of minutes.keys()) if (k <= m - MINUTES) minutes.delete(k);
}

// Hashes a second over the window that ends now: the work of a share is the hashes it is
// expected to cost. The window is no longer than the time since `from` (a name first seen
// three minutes ago is reckoned over three), and never less than a minute.
function rate(minutes, at, from) {
  const m = Math.floor(at / STATS_MINUTE_MS);
  let work = 0n;
  for (const [k, w] of minutes) if (k > m - MINUTES) work += w;
  const span = Math.max(STATS_MINUTE_MS, Math.min(STATS_WINDOW_MS, at - from));
  // (A figure for a reader, not for the chain: a rig of less than one hash a second is not none.)
  return (Number(work) * 1000) / span;
}

export function openShearStats({ now = () => Date.now(), max = STATS_MINERS_MAX } = {}) {
  if (typeof now !== 'function' || !Number.isInteger(max) || max < 1) throw new Error('stats_options');
  const since = now();
  const miners = new Map();
  const all = { live: 0, accepted: 0, stale: 0, refused: 0, blocks: 0, lastBlockAt: null, minutes: new Map(), found: [] };

  // Room for one more name: the name seen longest ago that has no connection gives way.
  const room = () => {
    if (miners.size < max) return true;
    let oldest = null;
    for (const row of miners.values()) if (row.live === 0 && (oldest === null || row.lastSeen < oldest.lastSeen)) oldest = row;
    if (oldest === null) return false;
    miners.delete(oldest.tag);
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
      let row = miners.get(tag);
      if (row === undefined) {
        if (!room()) return { share() {}, close() {} };
        row = { tag, firstSeen: at, lastSeen: at, live: 0, accepted: 0, stale: 0, refused: 0, blocks: 0, minutes: new Map() };
        miners.set(tag, row);
      }
      row.live += 1;
      row.lastSeen = at;
      all.live += 1;
      let open = true;
      return {
        share(result, work = 0n) {
          if (!open) return;
          const t = now();
          row.lastSeen = t;
          if (result && result.ok === true) {
            row.accepted += 1;
            all.accepted += 1;
            if (typeof work === 'bigint' && work > 0n) {
              took(row.minutes, t, work);
              took(all.minutes, t, work);
            }
            if (result.block === true) {
              row.blocks += 1;
              all.blocks += 1;
              // The time since the pool's block before: null for the first since it started.
              const foundInMs = all.lastBlockAt === null ? null : t - all.lastBlockAt;
              all.lastBlockAt = t;
              if (typeof result.blockId === 'string' && BLOCK_ID.test(result.blockId) && Number.isSafeInteger(result.blockHeight) && result.blockHeight >= 1) {
                all.found.unshift({ id: result.blockId, height: result.blockHeight, foundAt: t, foundInMs });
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
          row.live -= 1;
          row.lastSeen = now();
          all.live -= 1;
        },
      };
    },

    // What the pool has seen of this name, exactly as it is written, or null.
    miner(tag) {
      const row = typeof tag === 'string' ? miners.get(tag) : undefined;
      if (row === undefined) return null;
      const at = now();
      return {
        ok: true,
        tag: row.tag,
        connected: row.live > 0,
        connections: row.live,
        hashrate: row.live > 0 ? rate(row.minutes, at, row.firstSeen) : 0,
        accepted: row.accepted,
        stale: row.stale,
        refused: row.refused,
        blocks: row.blocks,
        blocksSession: row.blocks,
        firstSeen: row.firstSeen,
        lastSeen: row.live > 0 ? at : row.lastSeen,
        since,
      };
    },

    // The pool as a whole. No name is in it: a name is given only to one who asks for it.
    pool() {
      const at = now();
      let named = 0;
      for (const row of miners.values()) if (row.live > 0) named += 1;
      return {
        ok: true,
        miners: named,
        connections: all.live,
        hashrate: rate(all.minutes, at, since),
        accepted: all.accepted,
        stale: all.stale,
        refused: all.refused,
        blocks: all.blocks,
        since,
        // For a pool page (Owner ruling C-1182): the connections that hold a job, the pool's
        // clock and how long it has run, and when it last found a block (null: none yet).
        workerCount: all.live,
        poolNow: at,
        uptimeMs: at - since,
        lastFoundAt: all.lastBlockAt,
        // The last blocks the pool found, the highest first (C-1190): no name is in a row.
        recentBlocks: all.found.map((b) => ({ ...b })),
      };
    },
  };
}
