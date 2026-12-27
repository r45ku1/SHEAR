// What a pool holds of each worker name (shear_stats.js keptRows): the one place a name's counts
// are told, and that in the pool's memory alone. For tests on counts kept in memory, a file of their own.
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { STATS_FILE, openShearStats } from '../../src/shear_stats.js';

export const CHAIN = 'ab'.repeat(48);

// What the pool holds of each name, as its last save reckoned it: name -> row. (No name is saved:
// the file holds the pool's totals alone, and these rows are in the pool's memory.)
export const rowsOf = (stats) => stats.keptRows();

// The file as it is on disk.
export const fileOf = (file) => JSON.parse(readFileSync(file, 'utf8'));

// Counts with a file: { stats, kept(), drop() }. kept(): the file written now (with the counts as
// the minute began; written only after a share taken) and its rows.
export function countsWithFile(options = {}) {
  const dir = mkdtempSync(join(tmpdir(), 'shear-kept-names-'));
  const file = join(dir, STATS_FILE);
  const stats = openShearStats({ ...options, file, chain: CHAIN });
  return {
    stats,
    kept() {
      if (!stats.save()) throw new Error('stats_not_written');
      return rowsOf(stats);
    },
    drop: () => rmSync(dir, { recursive: true, force: true }),
  };
}
