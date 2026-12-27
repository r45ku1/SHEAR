// The one sequence both sides count, on a clock of its own: what the file then holds is the same
// bytes whichever side wrote it.
export const T0 = 1_800_000_000_000;
export const ID = (n) => n.toString(16).padStart(2, '0').repeat(48);
export function countSequence(openShearStats, file, chain) {
  let t = T0 + 7_000;
  const stats = openShearStats({ now: () => t, file, chain });
  const a = stats.login('Rig_A-01');
  const b = stats.login('rig-b');
  t += 41_000;
  for (let i = 0; i < 5; i++) a.share({ ok: true }, 1024n);
  a.share({ ok: false, reason: 'share_stale' });
  b.share({ ok: false, reason: 'share_work' });
  t += 65_000;
  a.share({ ok: true, block: true, blockId: ID(7), blockHeight: 7 }, 1024n);
  b.share({ ok: true }, 2048n);
  b.close();
  t += 200_000;
  a.share({ ok: true, block: true, blockId: ID(9), blockHeight: 9 }, 1024n);
  stats.login('never-worked');
  t += 60_000;
  if (stats.save() !== true) throw new Error('not written');
  return stats;
}
