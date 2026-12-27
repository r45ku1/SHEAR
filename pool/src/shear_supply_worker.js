// The supply replay's own thread (shear_supply.js). It builds the network's settings for
// itself, as the pool's boot builds them, and keeps one replay (crypto/qr/supply.js): the
// pool's main thread hands it the chain's next block and reads back the result. A block's
// share hashes and proofs are checked again here, so that work never holds the thread that
// serves miners.
//
//   in:  { t: 'step', block }   the block after the one the replay reached
//        { t: 'reset', height, tip }   start again from the save kept at that height with that
//                                      tip (shear_supply_ring.js), or from genesis (null)
//   out: { t: 'state', result, stuck, tookMs, saves }   after each, and once when ready (saves:
//                                      the saves kept, as heights and tips)
//        { t: 'fault' }                           the network could not be built (the
//                                                 pool says `supply_unstarted`; what the
//                                                 supply answer is then: shear_supply.js)
import { parentPort, workerData } from 'node:worker_threads';
import { supplyReplay } from '../../crypto/qr/supply.js';
import { supplyRing } from './shear_supply_ring.js';

// A message carries a Buffer as plain bytes: every one is a Buffer again here, as the
// replay's rule code expects (the same bytes, not a copy).
function buffers(v) {
  if (v === null || typeof v !== 'object') return v;
  if (v instanceof Uint8Array) return Buffer.from(v.buffer, v.byteOffset, v.byteLength);
  if (Array.isArray(v)) {
    for (let i = 0; i < v.length; i++) v[i] = buffers(v[i]);
    return v;
  }
  if (v instanceof Map) {
    for (const [k, x] of v) v.set(k, buffers(x));
    return v;
  }
  if (v instanceof Set) return v;
  for (const k of Object.keys(v)) v[k] = buffers(v[k]);
  return v;
}

async function networkOf(spec) {
  if (spec.kind === 'regtest') {
    const { devNode } = await import('../../crypto/qr/dev_kit.js');
    return devNode({ genesisTimeMs: spec.genesisTimeMs }).node.network;
  }
  if (spec.kind === 'regtest-chain') {
    const { openRegtest } = await import('./shear_boot.js');
    return openRegtest(spec.regtestGenesis, spec.verifyDir).node.network;
  }
  if (spec.kind === 'mainnet') {
    const { openMainnet } = await import('./shear_boot.js');
    return openMainnet(spec.verifyDir).node.network;
  }
  throw new Error('supply_spec');
}

let network = null;
let replay = null;
try {
  network = await networkOf(workerData);
  replay = supplyReplay(network);
} catch {
  parentPort.postMessage({ t: 'fault' });
}

if (replay !== null) {
  const ring = supplyRing();
  const state = (result, stuck, tookMs) => parentPort.postMessage({ t: 'state', result, stuck, tookMs, saves: ring.list() });
  parentPort.on('message', (msg) => {
    const from = Date.now();
    if (msg.t === 'reset') {
      replay = ring.start(network, Number.isInteger(msg.height) ? msg.height : null, typeof msg.tip === 'string' ? msg.tip : null);
      state(replay.result(), null, Date.now() - from);
      return;
    }
    const block = buffers(msg.block);
    const want = replay.height + 1;
    let r;
    try {
      // The replay asks for the block after the one it reached, and for no other.
      r = replay.step((h) => {
        if (h !== want) throw new Error('supply_block');
        return block;
      });
    } catch {
      r = replay.pending('fetch_failed');
    }
    if (r === null) {
      ring.after(replay);
      state(replay.result(), null, Date.now() - from);
    } else if (r.status === 'mismatch') state(r, null, Date.now() - from);
    else state(replay.result(), r.reason, Date.now() - from);
  });
  state(replay.result(), null, 0);
}
