// A pool that stands in front of a Sentinel node passes each share it admits to that node,
// on the stem, as a node's own miner does (whitepaper section 8). A share the pool kept in
// its own share pool alone would never reach the chain: the pool mines no block.
// The developer book is used so that a share costs nothing to mine.
import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { claimKeySecret, claimKeyTag } from '../../crypto/qr/dins.js';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { headerId } from '../../crypto/qr/block.js';
import { devShareHash } from '../../crypto/qr/dev_kit.js';
import { blockWork, meetsWork, shareFloorTier } from '../../crypto/qr/share_dag.js';
import { walletKeys } from '../../crypto/qr/tx_build.js';
import { peerNode, closePeers, settled, newClock } from '../../crypto/qr_dev/peer_kit.js';
import { shareOnly } from './support/stratum_rig.js';

const pools = [];
const dirs = [];
const socks = [];
test.afterEach(async () => {
  for (const s of socks.splice(0)) s.destroy();
  for (const live of pools.splice(0)) await live.close();
  await closePeers();
  for (const d of dirs.splice(0)) rmSync(d, { recursive: true, force: true });
});

// A worker's socket, with the lines the pool writes on it, in order.
function worker(port) {
  return new Promise((resolve, reject) => {
    const sock = net.connect({ host: '127.0.0.1', port });
    socks.push(sock);
    const lines = [];
    const waits = [];
    let buf = '';
    sock.on('data', (chunk) => {
      buf += chunk.toString('utf8');
      for (let nl = buf.indexOf('\n'); nl >= 0; nl = buf.indexOf('\n')) {
        const line = JSON.parse(buf.slice(0, nl));
        buf = buf.slice(nl + 1);
        if (waits.length > 0) waits.shift()(line);
        else lines.push(line);
      }
    });
    sock.on('error', reject);
    sock.on('connect', () => resolve({
      sock,
      line: () => (lines.length > 0 ? Promise.resolve(lines.shift()) : new Promise((done) => { waits.push(done); })),
    }));
  });
}

async function poolBehind(up, clock) {
  const { startShearPool } = await import('../src/shear_boot.js');
  const live = await startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port: up.port }, clock });
  pools.push(live);
  await settled(() => live.ready(), 'pool behind its node');
  return live;
}

async function rig(live) {
  const { mineShearShare } = await import('../../sheark-miner/shear_mine.mjs');
  const dir = mkdtempSync(join(tmpdir(), 'shear-sentinel-share-'));
  dirs.push(dir);
  const w = await worker(live.port);
  w.sock.write('{"worker":"rig-a"}\n');
  const login = await w.line();
  assert.equal(login.ok, true, login.reason);
  const tag = claimKeyTag(claimKeySecret(walletKeys().sk, 0));
  const mine = (send) => mineShearShare({
    job: login.job, tag, tier: shareFloorTier(login.job.bits), feeBps: 0, poolCommitment: Buffer.alloc(48), dir, send,
  });
  // A share that is not a block too (shareOnly): one that is would go to the node as the block.
  const share = () => shareOnly(() => mine(() => {}), login.job.bits, (bytes) => w.sock.write(bytes));
  return { w, login, mine, share };
}

const stemmedShares = (x) => x.events.filter((e) => e.type === 'stem' && e.kind === 'share' && e.own === false);

const headerHex = (share) => share.header.toString('hex');

test('a share the pool admits goes to its Sentinel node on the stem', async () => {
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 3; i++) up.mine();
  const live = await poolBehind(up, clock);
  const { w, share } = await rig(live);
  assert.equal(stemmedShares(up).length, 0);

  share();
  const reply = await w.line();
  assert.equal(reply.ok, true, reply.reason);
  await settled(() => stemmedShares(up).length === 1, 'the share on its node\'s stem');
  assert.equal(up.faults().length, 0);

  // A second share from the same worker goes the same way: the first does not block it.
  share();
  const next = await w.line();
  assert.equal(next.ok, true, next.reason);
  await settled(() => stemmedShares(up).length === 2, 'the second share on its node\'s stem');
  assert.equal(up.faults().length, 0);
  // Shares, not blocks: the node is where it was.
  assert.equal(up.node.height, 3);
});

test('a pool behind a Sentinel node refuses a share it has taken, and takes another that has the same nonce as its own share', async () => {
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 3; i++) up.mine();
  const live = await poolBehind(up, clock);
  const { mine } = await rig(live);
  const first = mine(() => {});
  const taken = live.desk.admit(first);
  assert.equal(taken.ok, true, taken.reason);
  // The same bytes again: not taken.
  assert.deepEqual(live.desk.admit(first), { ok: false, reason: 'share_seen' });
  // Two shares with the same nonce are two shares.
  const other = mine(() => {});
  const sameNonce = { ...other, header: Buffer.from(other.header) };
  first.header.copy(sameNonce.header, 112, 112, 120);
  assert.notEqual(headerHex(sameNonce), headerHex(first));
  const judged = live.desk.admit(sameNonce);
  assert.ok(judged.reason !== 'nonce_seen' && judged.reason !== 'share_seen', JSON.stringify(judged));
});

test('a share the pool has taken on one connection of a worker is refused on the other one, which goes on', async () => {
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 3; i++) up.mine();
  const live = await poolBehind(up, clock);
  // Two connections, logged in under one name.
  const one = await rig(live);
  const two = await rig(live);
  let bytes = null;
  shareOnly(() => one.mine(() => {}), one.login.job.bits, (b) => { bytes = b; });
  one.w.sock.write(bytes);
  const reply = await one.w.line();
  assert.equal(reply.ok, true, reply.reason);
  two.w.sock.write(bytes);
  assert.deepEqual(await two.w.line(), { ok: false, reason: 'share_seen' });
  // A share of its own is taken there.
  two.share();
  const next = await two.w.line();
  assert.equal(next.ok, true, next.reason);
  await settled(() => stemmedShares(up).length === 2, 'the two shares on its node\'s stem');
});

// A share whose hash meets the block's own work is that block's header. Only the pool can
// put the block together (it made the job), so it does, and gives it to its Sentinel node.
// Passed on as a share alone, the block would be lost and a pool's rigs would find none.
test('a share that meets the block\'s work is given to the Sentinel node as a block', async () => {
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 3; i++) up.mine();
  const live = await poolBehind(up, clock);
  const { w, login, mine } = await rig(live);
  const height = up.node.height;
  let found;
  do found = mine(() => {}); while (!meetsWork(devShareHash(found.header), blockWork(login.job.bits)));
  w.sock.write(Buffer.concat([found.header, (await import('../../crypto/qr/share_dag.js')).encodeCoinbase(found.coinbase)]));
  const reply = await w.line();
  assert.equal(reply.ok, true, reply.reason);
  await settled(() => up.node.height === height + 1, 'the block on its node');
  assert.equal(up.node.tip.id.equals(headerId(found.header)), true);
  await settled(() => live.node.height === height + 1, 'the block on the pool\'s node');
  assert.equal(up.faults().length, 0);
});

test('a pool with seed nodes stems the shares it admits to its Sentinel node, never to a seed', async () => {
  const { startShearPool } = await import('../src/shear_boot.js');
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 3; i++) up.mine();
  // The seed is another node the pool dials. It is not linked to the Sentinel node, so a
  // stem it is given can only have come from the pool.
  const seed = await peerNode(clock);
  // Each pool draws its own stem slot: over several pools a seed in a slot would be given one.
  for (let n = 0; n < 6; n++) {
    const live = await startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port: up.port }, seeds: [{ host: '127.0.0.1', port: seed.port }], clock });
    pools.push(live);
    await settled(() => live.ready() && live.peers.list().length === 2 && seed.node.height === 3, 'pool behind its node, with its seed');
    const { w, share } = await rig(live);
    const before = stemmedShares(up).length;
    share();
    const reply = await w.line();
    assert.equal(reply.ok, true, reply.reason);
    await settled(() => stemmedShares(up).length === before + 1, `share ${n} on the Sentinel node's stem`);
    assert.equal(stemmedShares(seed).length, 0, `share ${n} was stemmed to the seed`);
    w.sock.destroy();
    await live.close();
    pools.splice(pools.indexOf(live), 1);
  }
  assert.equal(seed.faults().length, 0);
  assert.equal(up.faults().length, 0);
});
