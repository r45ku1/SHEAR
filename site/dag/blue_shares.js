/**
 * Open-round blue set for the DINS page.
 * N5: the page reads anonymous totals from /api/stats (gossipShareTotal,
 * gossipBlueCount, gossipWorkerCount), never a row per miner. A share is
 * counted at the published share bits (2^bits per share), at least one for
 * each miner with hashes this round; the pool sums them.
 */
export function shareUnit(bits) {
  const b = Math.floor(Number(bits) || 0);
  if (b <= 0 || b >= 53) return 0;
  return 2 ** b;
}

function count(v) {
  const n = Math.floor(Number(v) || 0);
  return n > 0 ? n : 0;
}

/** The blue set from the stats totals. Glyphs carry no identity. */
export function blueShareTotals(stats) {
  const total = count(stats && stats.gossipShareTotal);
  const identities = count(stats && stats.gossipBlueCount);
  const glyphs = [];
  for (let k = 0; k < Math.min(total, 64); k += 1) glyphs.push({ identity: '', ord: k });
  return { total, identities, glyphs, unit: shareUnit(stats && stats.shareBits) };
}

/** Seats on the mouth orbit: one per connected miner, the first `blue` marked. No identity. */
export function orbitSeats(workers, blue) {
  const n = Math.min(count(workers), 64);
  const b = count(blue);
  const out = [];
  for (let i = 0; i < n; i += 1) out.push({ identity: '', blue: i < b });
  return out;
}
