// Admit a share. A pool that stands in front of a Sentinel node has a peer layer, and the
// share goes through it onto the stem, as a node's own miner's share does: checked here,
// passed to the Sentinel node, and in this node's share pool only once it is in the open.
// (Put into the share pool first, it would be refused on the stem as a repeat and never
// leave.) A pool with no peer layer puts it into its node's own share pool.
// A share whose hash meets the block's own work is that block's header: the desk puts the
// block together from the job it came from and gives it to the node (through the peer
// layer, which tells the Sentinel node). A block the node does not take, as when the tip
// has moved, is still offered as a share.
// A pool's fee is a share's own choice (Technical Paper section 5, Eq. 18b; section 8): a
// share names the rate, one of the lock book's, and a pool commitment the fee is paid under.
// The desk opens such a commitment for one job at a time: a fresh 32-byte secret and its
// commitment under the pool's public tag, which is all of the pool's keys the desk is given.
// The secret stays in memory until a share that names the commitment has passed every check
// short of the node's own, its hash among them; then it is written, as one line of the
// pool's fee file, and flushed before the share is passed on. So a job no share came of
// leaves nothing on disk, a share that was not worked for writes nothing, and no share is
// in the open whose fee the pool's owner cannot claim. A commitment pays one share: it is
// closed when its share is taken, or when its job's miner goes away.
import { headerId } from '../../crypto/qr/block.js';
import { accessSync, closeSync, constants, existsSync, fchmodSync, fstatSync, fsyncSync, mkdirSync, openSync, statSync, writeSync } from 'node:fs';
import { randomBytes } from 'node:crypto';
import { join } from 'node:path';
import { QHEADER_LEN, decodeHeader } from '../../crypto/qr/block.js';
import { shareCommit } from '../../crypto/qr/dins.js';
import { COINBASE_LEN, POOL_FEE_RATES_BPS, blockWork, encodeCoinbase, meetsWork, tierWork } from '../../crypto/qr/share_dag.js';
import { SHARE_POOL_MAX } from '../../crypto/qr/share_pool.js';

const ZERO = Buffer.alloc(48);

function fail(reason) {
  return { ok: false, reason };
}

// The pool's fee secrets: one line for each share that pays the pool, in the form a wallet
// reads as mined shares (wallet/lib/qr/qr_mined_shares.dart: `s` and `commitment`, as the
// miner keeps its own), in the pool's fee folder, for its owner alone to read.
export const FEE_SHARES_FILE = 'pool-fee-shares.ndjson';

// The folder the fee secrets are kept in: made if it is not there, and the pool's owner's
// alone (no right for group or others, owned by the one the pool runs as, and writable).
// It throws `fee_folder` for any other.
export function openFeeFolder(dir) {
  try {
    if (typeof dir !== 'string' || dir === '') throw new Error('fee_folder');
    mkdirSync(dir, { recursive: true, mode: 0o700 });
    const st = statSync(dir);
    if (!st.isDirectory()) throw new Error('fee_folder');
    if (process.platform !== 'win32' && ((st.mode & 0o077) !== 0 || st.uid !== process.getuid())) throw new Error('fee_folder');
    accessSync(dir, constants.W_OK | constants.X_OK);
  } catch {
    const err = new Error('fee_folder');
    err.code = 'fee_folder';
    throw err;
  }
}

function feeSharesFile(dir) {
  let fd = null;
  let broken = false;
  return {
    // The line is on disk when this returns; it throws when it is not.
    keep(secret, commitment) {
      if (broken) throw new Error('fee_file');
      if (fd === null) {
        const path = join(dir, FEE_SHARES_FILE);
        const fresh = !existsSync(path);
        // Never through a link: the file is this folder's own, a plain file of the pool's owner.
        const got = openSync(path, constants.O_WRONLY | constants.O_APPEND | constants.O_CREAT | (constants.O_NOFOLLOW ?? 0), 0o600);
        try {
          const st = fstatSync(got);
          if (!st.isFile() || (process.platform !== 'win32' && st.uid !== process.getuid())) throw new Error('fee_file');
          // A file that was there keeps the rights it had unless they are set; a new
          // file's name is synced into its folder before a secret is in it.
          if (process.platform !== 'win32') {
            fchmodSync(got, 0o600);
            if (fresh) {
              const folder = openSync(dir, 'r');
              try {
                fsyncSync(folder);
              } finally {
                closeSync(folder);
              }
            }
          }
        } catch (e) {
          closeSync(got);
          throw e;
        }
        fd = got;
      }
      const line = Buffer.from(`${JSON.stringify({ s: secret.toString('hex'), commitment: commitment.toString('hex') })}\n`, 'utf8');
      try {
        if (writeSync(fd, line) !== line.length) throw new Error('fee_file');
        fsyncSync(fd);
      } catch (e) {
        // Part of a line may be on disk: a line written after it would be read as one with
        // it and both lost. Nothing more is written until the pool's owner has looked.
        broken = true;
        throw e;
      }
    },
    close() {
      if (fd !== null) closeSync(fd);
      fd = null;
    },
  };
}

export function openShearShares({ node, dir, peers = null }) {
  // The fees that are open: commitment hex -> { feeBps, secret, kept }. `kept`: the secret
  // is on disk. One for each job that is out, and none after its share or its miner's leaving.
  const opened = new Map();
  const fees = feeSharesFile(dir);
  const usedNonce = new Set();
  // Nonces of the shares passed to the stem and of the blocks found, the newest last: such
  // a share is not in the node's share pool (a stem, until it is in the open). As many are
  // kept as that pool holds.
  const stemmed = [];

  // A share is taken with nothing kept of its check (QNode.unkept): it goes to its stem, and
  // what a node keeps of a share on its stem would be its alone. The one hash made for it
  // serves the whole of the taking, the node's check included, and is dropped after; a share
  // that is the block itself, or is opened at once, is kept as the node keeps it.
  const unkept = (fn) => (typeof node.unkept === 'function' ? node.unkept(fn) : fn());
  const keeping = (fn) => (typeof node.keeping === 'function' ? node.keeping(fn, (r) => r?.ok === true) : fn());

  // Whether this header's hash meets the work of the block it is of. A hash that could not
  // be made must never read as a digest: all zeros would meet any target.
  const isBlock = (header) => {
    try {
      // (The node's own hash: the check that follows does not hash again, `unkept` above.)
      const digest = node.dag.shareHash(header);
      if (!Buffer.isBuffer(digest) || digest.length !== 32 || digest.every((x) => x === 0)) return false;
      return meetsWork(digest, blockWork(decodeHeader(header).bits));
    } catch {
      return false;
    }
  };

  return {
    openFee({ tag, feeBps }) {
      if (feeBps === 0) return { ok: true, feeBps: 0, poolCommitment: Buffer.alloc(48) };
      if (!POOL_FEE_RATES_BPS.includes(feeBps)) return fail('fee_refused');
      const secret = randomBytes(32);
      const poolCommitment = shareCommit(tag, secret);
      opened.set(poolCommitment.toString('hex'), { feeBps, secret, kept: false });
      return { ok: true, feeBps, poolCommitment };
    },

    // Close a fee that was opened: no share is taken under it after this.
    dropFee(poolCommitment) {
      if (Buffer.isBuffer(poolCommitment)) opened.delete(poolCommitment.toString('hex'));
    },

    close() {
      fees.close();
    },

    // share.fee, where it is given ({ feeBps, poolCommitment }): the fee of the job the
    // share came on, which the share must name and no other (the miner port gives it).

    admit(share) {
      return unkept(() => admitNow(share));
    },
  };

  function admitNow(share) {
      if (!share || !Buffer.isBuffer(share.header) || share.header.length !== QHEADER_LEN) return fail('header');
      try {
        if (encodeCoinbase(share.coinbase).length !== COINBASE_LEN) return fail('coinbase');
      } catch (e) {
        return fail(e.message === 'qr_coinbase_fee' ? 'fee_refused' : 'malformed');
      }
      const { feeBps, poolCommitment } = share.coinbase;
      if (!Buffer.isBuffer(poolCommitment) || poolCommitment.length !== 48) return fail('pool_commitment');
      const due = share.fee ?? null;
      if (due !== null) {
        if (feeBps !== due.feeBps) return fail('pool_fee');
        if (!poolCommitment.equals(due.poolCommitment)) return fail('pool_commitment');
      }
      const poolId = poolCommitment.toString('hex');
      let fee = null;
      if (feeBps === 0) {
        if (!poolCommitment.equals(ZERO)) return fail('pool_commitment');
      } else {
        // A fee under a commitment that is not open would be nobody's: never opened here,
        // or paid to a share already, or its job gone.
        fee = opened.get(poolId) ?? null;
        if (fee === null || fee.feeBps !== feeBps) return fail('pool_commitment');
      }
      const nonce = share.header.subarray(112, 120).toString('hex');
      if (usedNonce.has(nonce)) return fail('nonce_seen');
      const { header, coinbase, template, block = null } = share;
      const bare = { header, coinbase, template };
      // What the share shows without its hash is checked before any hash is made: its
      // parent, its time, its target, its tier, its coinbase under its header, and whether
      // the chain holds it already. A hash is a RandomX key set-up on this thread, and a
      // stratum frame is any bytes a rig sends: a frame that fails here costs the pool none,
      // so no rig can hold up the others, or the node's sync, with frames that are no shares.
      const pre = node.dag.shareBefore(bare);
      if (!pre.ok) return pre;
      if (fee !== null && !fee.kept) {
        // The fee's secret goes to disk only for a share that was worked for, so a rig
        // cannot fill the disk with frames that cost it nothing. (The node's own hash:
        // the check that follows does not hash again, `unkept` above.)
        let digest = null;
        try {
          digest = node.dag.shareHash(header);
        } catch {
          digest = null;
        }
        if (!Buffer.isBuffer(digest) || digest.length !== 32 || digest.every((x) => x === 0) || !meetsWork(digest, tierWork(coinbase.tier))) return fail('share_work');
        try {
          fees.keep(fee.secret, poolCommitment);
        } catch {
          return fail('fee_unsaved');
        }
        fee.kept = true;
      }
      let result = null;
      if (block !== null && isBlock(header)) {
        const whole = { header, coinbase, template, shares: block.shares, seats: block.seats, txs: block.txs, next: block.next };
        // (A block is no stem: it is judged and kept as the node judges any block, if taken.)
        result = keeping(() => (peers ? peers.acceptBlock(whole) : node.acceptBlock(whole)));
      }
      const asBlock = Boolean(result && result.ok);
      if (!asBlock) {
        // (With no peers the share goes straight into the open: kept as the node keeps it.)
        result = peers ? peers.submitShare(bare) : keeping(() => node.submitShare(bare));
      }
      if (result && result.ok) {
        // The node drops the oldest share at its own cap. A nonce belongs to a
        // share only while that share is still held, so the record stays bounded.
        usedNonce.clear();
        for (const held of node.shares.all()) {
          usedNonce.add(held.header.subarray(112, 120).toString('hex'));
        }
        if (peers || asBlock) {
          stemmed.push(nonce);
          if (stemmed.length > SHARE_POOL_MAX) stemmed.shift();
          for (const n of stemmed) usedNonce.add(n);
        }
        if (fee !== null) opened.delete(poolId);
      }
      // (`block`: the share was the block itself and the node took it. For the pool's own
      // counts, shear_stats.js; a worker is told only that its share was taken.) With it go
      // the block's id and height, both public on the chain, for the pool's list of the
      // blocks it found: nothing of the share's maker.
      if (!asBlock) return result;
      const blockId = headerId(header);
      const onTip = node.tip.id.equals(blockId);
      return { ...result, block: true, blockId: blockId.toString('hex'), blockHeight: onTip ? node.height : null };
  }
}
