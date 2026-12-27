// The saves a supply replay keeps beside it (crypto/qr/supply.js dump()), so that after a reorg
// it goes on from a save at or below the fork, not from genesis. It is kept where the replay
// runs (its own thread, or the pool's where it runs there), in that thread's own heap.
//
// A save is made when the replay reaches a height that is a multiple of SUPPLY_SAVE_EVERY, and
// the newest SUPPLY_SAVES_KEPT are kept, so the older of them is at least SUPPLY_SAVE_EVERY
// blocks below the tip: a reorg of up to that many blocks goes on from a save, and replays at
// most twice that many blocks again. A save grows with the chain (about half a kilobyte a
// block); one larger than SUPPLY_SAVE_MAX_BYTES is not made, and none is kept, so the replay's
// heap holds its state and at most two saves of that size (shear_supply.js SUPPLY_HEAP_MB). A
// replay a broken rule ended makes none.
import { supplyReplay } from '../../crypto/qr/supply.js';

export const SUPPLY_SAVE_EVERY = 8;
export const SUPPLY_SAVES_KEPT = 2;
export const SUPPLY_SAVE_MAX_BYTES = 192 * 1024 * 1024;

export function supplyRing({ every = SUPPLY_SAVE_EVERY, kept = SUPPLY_SAVES_KEPT, maxBytes = SUPPLY_SAVE_MAX_BYTES } = {}) {
  // { height, tip, bytes }, the lowest first.
  const ring = [];
  return {
    // After a step: a save where the replay stands at a multiple of `every`.
    after(replay) {
      if (replay.broken || replay.height === 0 || replay.height % every !== 0) return;
      const top = ring.at(-1);
      if (top && top.height === replay.height && top.tip === replay.tip) return;
      let bytes;
      try {
        bytes = replay.dump();
      } catch {
        return;
      }
      if (!Buffer.isBuffer(bytes) || bytes.length > maxBytes) {
        ring.length = 0;
        return;
      }
      // (A save at or above this height is of a branch the replay has left.)
      while (ring.length > 0 && ring.at(-1).height >= replay.height) ring.pop();
      ring.push({ height: replay.height, tip: replay.tip, bytes });
      while (ring.length > kept) ring.shift();
    },
    // The saves kept, as heights and tip ids (hex): what the pool's thread chooses from.
    list() {
      return ring.map(({ height, tip }) => ({ height, tip }));
    },
    // A replay of `network` from the save at `height` with tip `tip`, the saves above it let go;
    // with none such (or none asked for, or one that is refused), a replay from genesis, and
    // none kept.
    start(network, height = null, tip = null) {
      const i = height === null ? -1 : ring.findIndex((e) => e.height === height && e.tip === tip);
      if (i < 0) {
        ring.length = 0;
        return supplyReplay(network);
      }
      const { bytes } = ring[i];
      ring.length = i + 1;
      try {
        return supplyReplay(network, { from: bytes });
      } catch {
        ring.length = 0;
        return supplyReplay(network);
      }
    },
  };
}
