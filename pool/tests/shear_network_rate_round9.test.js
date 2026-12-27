// The network hashrate of /api/stats, by the round-9 lanes (in place of two cases of
// shear_network_rate.test.js that held the old reckoning): its window is never shorter than
// NETWORK_RATE_MIN_SPAN_MS of header time, since blocks found in one minute are stamped a
// millisecond apart. A window of fewer blocks asked for takes in older blocks until it spans
// that much; a live pool's first block, found in the genesis minute, gives no figure yet; and
// one found later gives the work over the time since genesis, which holds when no share comes.
import test from 'node:test';
import assert from 'node:assert/strict';
import { rmSync } from 'node:fs';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { rig } from './support/stratum_rig.js';

test('network_rate_few_blocks_widened: a window of one block that spans 30 s takes in older blocks until it spans the least window', async () => {
  const { networkRate, NETWORK_RATE_MIN_SPAN_MS } = await import('../src/shear_http.js');
  const born = 1_800_000_000_000;
  const times = [];
  for (let h = 1; h <= 300; h++) times.push(born + h * 90_000);
  times.push(born + 300 * 90_000 + 30_000);
  const work = (h) => (h <= 200 ? 1000n : 5000n);
  let sum = 0n;
  const cum = times.map((_, i) => (sum += work(i + 1)));
  const node = {
    genesis: { timeMs: BigInt(born) },
    height: times.length,
    work: cum[cum.length - 1],
    tip: { timeMs: BigInt(times[times.length - 1]) },
    at: (h) => ({ timeMs: BigInt(times[h - 1]) }),
    store: { head: (h) => ({ work: cum[h - 1] }) },
  };
  // 1 block spans 30 s, 2 span 120 s, 4 span 300 s, 8 span 660 s: eight blocks of 5,000.
  assert.equal(NETWORK_RATE_MIN_SPAN_MS, 600_000);
  assert.deepEqual(networkRate(node, { blocks: 1 }), { hashrate: (8 * 5000 * 1000) / (7 * 90_000 + 30_000), windowMs: 7 * 90_000 + 30_000, blocks: 8 });
});

const pools = [];
const dirs = [];
const socks = [];
test.afterEach(async () => {
  for (const s of socks.splice(0)) s.destroy();
  for (const live of pools.splice(0)) await live.close();
  for (const d of dirs.splice(0)) rmSync(d, { recursive: true, force: true });
});

async function onePool(laterMs) {
  const { startShearPool } = await import('../src/shear_boot.js');
  const live = await startShearPool({ book: QR_REGTEST_NAME, stats: { host: '127.0.0.1', port: 0 } });
  pools.push(live);
  const read = async () => (await fetch(`http://127.0.0.1:${live.statsPort}/api/stats`)).json();
  live.clock.ms += laterMs;
  const r = await rig(live, { name: 'rig-a', socks, dirs });
  const reply = await r.send(r.block());
  assert.equal(reply.ok, true, reply.reason);
  assert.equal(live.node.height, 1);
  r.w.sock.destroy();
  return { live, read };
}

test('network_rate_live_genesis_minute: a live pool\'s first block, found in the genesis minute, gives no network figure', async () => {
  const { live, read } = await onePool(40_000n);
  // Stamped a millisecond after genesis, though found 40 s after it.
  assert.equal(live.node.tip.timeMs - live.node.genesis.timeMs, 1n);
  const one = await read();
  assert.deepEqual([one.hashrate, one.hashrateWindowMs, one.hashrateBlocks], [null, null, null]);
});

test('network_rate_live_later: a live pool\'s first block found ten minutes on gives the network figure over the time since genesis, which holds when no share comes', async () => {
  const { live, read } = await onePool(660_000n);
  const span = Number(live.node.tip.timeMs - live.node.genesis.timeMs);
  assert.equal(span, 660_000);
  const one = await read();
  assert.deepEqual([one.hashrateWindowMs, one.hashrateBlocks], [span, 1]);
  assert.equal(one.hashrate, (Number(live.node.work) * 1000) / span);
  assert.ok(one.hashrate > 0);
  // Two hours on, with no rig and no share: the network figure is still the chain's.
  live.clock.ms += 7_200_000n;
  const later = await read();
  assert.equal(later.hashrate, one.hashrate);
  // The pool's own rate is a figure apart, and one share is too few for it to be told.
  assert.equal(later.poolHashrate, null);
});
