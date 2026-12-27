// On a pool with a fee, a header made on another login's job gets the same answer at the same
// hashes, whichever share it is of (shear_share.js). Each kind of frame is sent through the
// port, from the same address and from another; the answers' bytes and the hash counts are set
// side by side.
import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { devNode, devShareHash } from '../../crypto/qr/dev_kit.js';
import { claimKeySecret, claimKeyTag } from '../../crypto/qr/dins.js';
import { CLEAR_WITNESS } from '../../crypto/qr/ledger.js';
import { encodeCoinbase, shareFloorTier, shareTopTier } from '../../crypto/qr/share_dag.js';
import { honestNodeBlock, walletKeys } from '../../crypto/qr/tx_build.js';
import { mineShearShare } from '../../sheark-miner/shear_mine.mjs';
import { startStratum } from '../src/shear_login.js';
import { openShearShares } from '../src/shear_share.js';
import { shareBytes, shareOnly } from './support/stratum_rig.js';

const SAME = '192.0.2.10';
const OTHER = '198.51.100.10';
const COINBASE = '{"ok":false,"reason":"share_coinbase"}';
const COMMITMENT = '{"ok":false,"reason":"pool_commitment"}';
const STALE = '{"ok":false,"reason":"share_stale"}';

async function feePool() {
  const dir = mkdtempSync(join(tmpdir(), 'shear-fee-answer-'));
  let hashes = 0;
  const hash = (header) => {
    hashes += 1;
    return devShareHash(header);
  };
  Object.defineProperty(hash, CLEAR_WITNESS, { value: true });
  const { node, clock } = devNode({ shareHash: hash });
  // The peer layer's place: a share held on the stem is taken and is not in the node's share
  // pool yet; else it goes into the open at once.
  let onStem = false;
  const peers = {
    submitShare: (s) => (onStem ? { ok: true } : node.submitShare(s)),
    acceptBlock: (b) => node.acceptBlock(b),
  };
  const desk = openShearShares({ node, dir, peers });
  const tag = claimKeyTag(claimKeySecret(walletKeys().sk, 0));
  const fee = { open: () => desk.openFee({ tag, feeBps: 100 }), drop: (c) => desk.dropFee(c) };
  const stratum = await startStratum({ node, proxy: 'v1', admit: (s) => desk.admit(s), fee });
  const socks = [];
  const blockKeys = walletKeys();
  return {
    node,
    hashes: () => hashes,
    stem: (v) => { onStem = v; },
    block() {
      const timeMs = node.tip.timeMs + 90_000n;
      clock.ms = timeMs;
      const made = honestNodeBlock({ node, keys: blockKeys, timeMs, pool: true, tier: shareTopTier(node.dag.bitsRule(node.tip, timeMs)) });
      const r = node.acceptBlock(made.block);
      assert.equal(r.ok, true, r.reason);
    },
    // A connection from `ip` with its job; send(bytes): the pool's answer line, as its bytes.
    async seat(ip, worker) {
      const sock = net.connect({ host: '127.0.0.1', port: stratum.port });
      socks.push(sock);
      let buf = '';
      const waits = [];
      sock.on('data', (chunk) => {
        buf += chunk.toString('latin1');
        for (let nl = buf.indexOf('\n'); nl >= 0; nl = buf.indexOf('\n')) {
          const line = buf.slice(0, nl);
          buf = buf.slice(nl + 1);
          waits.shift()?.(line);
        }
      });
      sock.on('error', () => {});
      sock.on('close', () => waits.splice(0).forEach((w) => w('(closed)')));
      const send = (bytes) => new Promise((done) => {
        waits.push(done);
        sock.write(bytes);
      });
      const login = JSON.parse(await send(Buffer.from(`PROXY TCP4 ${ip} 192.0.2.1 40000 1111\r\n${JSON.stringify({ worker })}\n`)));
      assert.equal(login.ok, true, login.reason);
      const { hash: _h, ...job } = login.job;
      const poolCommitment = Buffer.from(job.poolCommitment, 'hex');
      return {
        send,
        // A share on this connection's job, at its fee; never one that is a block too.
        mine: () => shareOnly(() => mineShearShare({ job: { ...job, hash: 'dev' }, tag, tier: shareFloorTier(job.bits), feeBps: job.feeBps, poolCommitment, dir, send: () => {} }), job.bits),
        // The header of a share, with a coinbase of this connection's own naming its own fee.
        joined: (found) => Buffer.concat([found.header, encodeCoinbase({ ...found.coinbase, feeBps: job.feeBps, poolCommitment })]),
      };
    },
    async close() {
      for (const s of socks) s.destroy();
      await stratum.close();
      desk.close();
      node.close();
      rmSync(dir, { recursive: true, force: true });
    },
  };
}

// The four shares, each of a connection of its own, on one pool: { chain, took, stem, never },
// each { found, from }.
async function shares(pool) {
  const one = async (worker) => {
    const from = await pool.seat(SAME, worker);
    return { from, found: from.mine() };
  };
  const chain = await one('chain');
  assert.equal(await chain.from.send(shareBytes(chain.found)), '{"ok":true}');
  // (The next block names the share a seat, the one after it commits the seat.)
  pool.block();
  pool.block();
  const { header, coinbase, template } = chain.found;
  assert.deepEqual(pool.node.dag.shareBefore({ header, coinbase, template }), { ok: false, reason: 'share_repeat' }, 'on the chain');
  const took = await one('took');
  assert.equal(await took.from.send(shareBytes(took.found)), '{"ok":true}');
  const stem = await one('stem');
  pool.stem(true);
  assert.equal(await stem.from.send(shareBytes(stem.found)), '{"ok":true}');
  pool.stem(false);
  const never = await one('never');
  return { chain, took, stem, never };
}

test('on a pool with a fee a header made on another login\'s job gets the same answer at the same hashes, whichever share it is of', async () => {
  const pool = await feePool();
  try {
    const all = await shares(pool);
    const rows = [];
    for (const when of ['same tip', '12 blocks later']) {
      if (when !== 'same tip') for (let i = 0; i < 12; i++) pool.block();
      for (const ip of [SAME, OTHER]) {
        for (const way of ['whole copy', 'header and own coinbase']) {
          for (const [kind, { found }] of Object.entries(all)) {
            const asker = await pool.seat(ip, 'asker');
            const before = pool.hashes();
            const answer = await asker.send(way === 'whole copy' ? shareBytes(found) : asker.joined(found));
            rows.push([when, ip, way, kind, answer, pool.hashes() - before]);
          }
        }
      }
    }
    const want = (when, way) => (way === 'whole copy' ? COMMITMENT : when === 'same tip' ? COINBASE : STALE);
    assert.deepEqual(rows, rows.map(([when, ip, way, kind]) => [when, ip, way, kind, want(when, way), 0]));
  } finally {
    await pool.close();
  }
});

test('on a pool with a fee a miner\'s first hand-in is taken, and its resend is refused as naming a commitment that has paid, as any share under it is', async () => {
  const pool = await feePool();
  try {
    const all = await shares(pool);
    const rows = [];
    for (const kind of ['chain', 'took', 'stem']) {
      const { from, found } = all[kind];
      for (const [what, bytes] of [['resend', shareBytes(found)], ['another share on the job', shareBytes(from.mine())]]) {
        const before = pool.hashes();
        rows.push([kind, what, await from.send(bytes), pool.hashes() - before]);
      }
    }
    // (The one the pool has not seen is taken when it comes.)
    const before = pool.hashes();
    assert.equal(await all.never.from.send(shareBytes(all.never.found)), '{"ok":true}');
    assert.ok(pool.hashes() > before);
    assert.deepEqual(rows, rows.map(([kind, what]) => [kind, what, COMMITMENT, 0]));
  } finally {
    await pool.close();
  }
});
