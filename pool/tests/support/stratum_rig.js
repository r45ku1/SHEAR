// A rig on a pool's miner port, for tests on the developer book: a worker's socket, its
// login, and shares mined on the job it was given (a share there costs nothing to mine).
import assert from 'node:assert/strict';
import net from 'node:net';
import { mkdtempSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { claimKeySecret, claimKeyTag } from '../../../crypto/qr/dins.js';
import { devShareHash } from '../../../crypto/qr/dev_kit.js';
import { blockWork, encodeCoinbase, meetsWork, shareFloorTier } from '../../../crypto/qr/share_dag.js';
import { walletKeys } from '../../../crypto/qr/tx_build.js';

// A worker's socket, with the lines the pool writes on it, in order. socks: where the test
// keeps the sockets it must close.
export function worker(port, socks) {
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

// The bytes a miner sends of a share it found: its header, then its coinbase.
export const shareBytes = (found) => Buffer.concat([found.header, encodeCoinbase(found.coinbase)]);

// A share that is a share only: mine() is called again until what it found is not also a
// block. On the developer book a share costs nothing, and one in 64 at the share floor meets
// the block's own work as well; the pool gives that one to its node as the block
// (shear_share.js), not as a share, and a test that counts what the share does would wait
// for it in vain. bits: the job's. send(bytes), when given, is then given its bytes.
export function shareOnly(mine, bits, send = null) {
  let found;
  do found = mine(); while (meetsWork(devShareHash(found.header), blockWork(bits)));
  if (send !== null) send(shareBytes(found));
  return found;
}

// Log in as `name` and take the job. share(): a share on that job at the share floor, never
// one that is a block too (shareOnly); block(): one whose hash meets the block's own work;
// send(found): its bytes to the pool, and the pool's answer.
export async function rig(live, { name = 'rig-a', socks, dirs }) {
  const { mineShearShare } = await import('../../../sheark-miner/shear_mine.mjs');
  const dir = mkdtempSync(join(tmpdir(), 'shear-rig-'));
  dirs.push(dir);
  const w = await worker(live.port, socks);
  w.sock.write(`${JSON.stringify({ worker: name })}\n`);
  const login = await w.line();
  assert.equal(login.ok, true, login.reason);
  const tag = claimKeyTag(claimKeySecret(walletKeys().sk, 0));
  const mined = () => mineShearShare({ job: login.job, tag, tier: shareFloorTier(login.job.bits), feeBps: 0, poolCommitment: Buffer.alloc(48), dir, send: () => {} });
  const share = () => shareOnly(mined, login.job.bits);
  const block = () => {
    let found;
    do found = mined(); while (!meetsWork(devShareHash(found.header), blockWork(login.job.bits)));
    return found;
  };
  const send = async (found) => {
    w.sock.write(shareBytes(found));
    return w.line();
  };
  return { w, login, share, block, send };
}
