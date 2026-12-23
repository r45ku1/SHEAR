// The Sentinel node's miner service: how a separate miner program (ShearK-Miner) mines on this
// node (whitepaper sections 5 and 7). Mining alone with every core of a machine, beside the node
// or on another machine of the miner's own.
//
// A miner dials the node's miner port over the link nodes and wallets use (crypto/qr/link.js:
// X25519 and HQC-1, the book checked in the handshake) and speaks wire records
// (crypto/qr/wire.js) with a kind `t`:
//   login { worker }            -> tip { height, id, bits, floorTier, topTier }, and a tip again
//                                  at every new tip of the node
//   getJob { commitment, tier } -> job { id, prev, height, bits, timeMs, template }, built for
//                                  that commitment (the share's own, made by the miner from its
//                                  claim key and a fresh secret the node never sees), or
//                                  job { reason }
//   share { job, nonce }        -> result { job, kind: 1 share | 2 block, id }, or
//                                  result { job, reason }
// The login is a worker name and nothing else (crypto/qr/miner_login.js). The node rebuilds the
// header from the job and the nonce, hashes it, and sends a share that meets its tier to its
// peer layer as any miner's share; one that also meets the block target goes in as a block. A
// solo share sets no fee and no pool commitment. The miner keeps each share's secret on its own
// disk before it sends the nonce.
//
// A request is answered in full before the next; two may wait. A connection that sends bytes that
// are not a request, a bad login, a request before login or a second login, or a third waiting
// request is hung up on. Nothing is held against it: it can dial again at once. Past
// `maxConnections` a new connection is closed at once.
//
// A job shows what the node holds in the open. A miner on this machine is the node's own: its job
// is built from all of it at once, as the node's own mining is. The port does not ask who a miner
// is, so for one on any other machine the job is built only from what has been in the open here
// for the longest telling wait (crypto/qr/shown.js). It is given as soon as
// it is asked for, all the same.
import net from 'node:net';
import { linkOver } from '../../crypto/qr/link.js';
import { wireEncode, wireDecode } from '../../crypto/qr/wire.js';
import { parseMinerLogin } from '../../crypto/qr/miner_login.js';
import { encodeHeader, headerId, bodyRootFrom, QHEADER_VERSION } from '../../crypto/qr/block.js';
import { blockWork, tierWork, meetsWork, shareFloorTier, shareTopTier, coinbaseDigest } from '../../crypto/qr/share_dag.js';
import { PEER, peerOnThisMachine } from '../../crypto/qr/peer.js';
import { jobTime } from './solo.js';

export const MINER_MSG = Object.freeze({ login: 1, tip: 2, getJob: 3, job: 4, share: 5, result: 6 });
export const MINER_MAX_CONNECTIONS = 64;
// The jobs a connection may still send a share for: the newest ones.
export const MINER_JOBS_KEPT = 8;
// How often the node's tip is looked at, to tell the miners of a new one.
export const MINER_TIP_POLL_MS = 250;
const WAITING_MAX = 2;
// The largest request: a few small fields. Anything longer is not a request.
const REQUEST_MAX = 256;
const U64_MAX = (1n << 64n) - 1n;
const M = MINER_MSG;

// A request as a miner must send it (`loggedIn`: whether this connection has), or null.
export function minerRequest(frame, loggedIn) {
  if (frame.length > REQUEST_MAX) return null;
  let msg;
  try {
    msg = wireDecode(frame, { maxValues: 8 });
  } catch {
    return null;
  }
  if (msg === null || typeof msg !== 'object' || Array.isArray(msg) || Buffer.isBuffer(msg)) return null;
  const keys = Object.keys(msg).sort().join(',');
  if (msg.t === M.login && !loggedIn && keys === 't,worker' && Buffer.isBuffer(msg.worker)) {
    const worker = msg.worker.toString('latin1');
    if (!parseMinerLogin({ worker }).ok) return null;
    return { t: M.login, worker };
  }
  if (!loggedIn) return null;
  if (msg.t === M.getJob && keys === 'commitment,t,tier' && Buffer.isBuffer(msg.commitment) && msg.commitment.length === 48
    && Number.isInteger(msg.tier) && msg.tier >= 0 && msg.tier <= 255) return msg;
  if (msg.t === M.share && keys === 'job,nonce,t' && Number.isSafeInteger(msg.job) && msg.job >= 1) {
    const nonce = typeof msg.nonce === 'bigint' ? msg.nonce : Number.isSafeInteger(msg.nonce) ? BigInt(msg.nonce) : -1n;
    if (nonce < 0n || nonce > U64_MAX) return null;
    return { t: M.share, job: msg.job, nonce };
  }
  return null;
}

// node: the QNode. peers: its QPeers (acceptBlock, submitShare). hash(header): the proof-of-work
// hash, 32 bytes. now(): wall clock, ms. holdMs: a test's delay before each answer.
// remoteOf(socket): the remote address of a connection (a test names its own).
export function minerService({
  node, peers, book, hash, host = '127.0.0.1', port, now = () => Date.now(),
  maxConnections = MINER_MAX_CONNECTIONS, pollMs = MINER_TIP_POLL_MS, holdMs = 0, remoteOf = (socket) => socket.remoteAddress,
}) {
  if (!node || !peers || !Buffer.isBuffer(book) || typeof hash !== 'function') throw new Error('sentinel_miner_service');
  const open = new Set();
  let server = null;
  let timer = null;
  let lastTip = node.tip.id;

  // The time a job made now carries: the minute's start, or just after the tip (solo.js jobTime).
  const timeNow = () => jobTime(now(), node.tip.timeMs);

  function tipFrame() {
    const bits = node.dag.bitsRule(node.tip, timeNow());
    return wireEncode(bits === null
      ? { t: M.tip, height: node.height, id: node.tip.id, reason: Buffer.from('no_bits') }
      : { t: M.tip, height: node.height, id: node.tip.id, bits, floorTier: shareFloorTier(bits), topTier: shareTopTier(bits) });
  }

  function tellTip() {
    if (lastTip.equals(node.tip.id)) return;
    lastTip = node.tip.id;
    const frame = tipFrame();
    for (const conn of open) if (conn.worker !== null && !conn.closed) conn.link.send(frame);
  }

  function makeJob(conn, msg) {
    const tip = node.tip;
    const timeMs = timeNow();
    const bits = node.dag.bitsRule(tip, timeMs);
    if (bits === null) return { t: M.job, reason: Buffer.from('job_no_bits') };
    if (msg.tier < shareFloorTier(bits) || msg.tier > shareTopTier(bits)) return { t: M.job, reason: Buffer.from('job_tier') };
    const coinbase = { commitment: msg.commitment, tier: msg.tier };
    const made = node.candidate({ timeMs, coinbase, ...(conn.here ? {} : { openBy: Number(node.now()) - (peers.limits?.fluffMaxMs ?? PEER.fluffMaxMs) }) });
    if (!made.ok) return { t: M.job, reason: Buffer.from(String(made.reason), 'latin1') };
    const id = ++conn.jobCount;
    conn.jobs.set(id, {
      tipId: tip.id, height: tip.height + 1, timeMs, bits: made.bits, coinbase, made,
      bodyRoot: bodyRootFrom({ ...made.template, coinbase: coinbaseDigest(coinbase) }),
    });
    while (conn.jobs.size > MINER_JOBS_KEPT) conn.jobs.delete(conn.jobs.keys().next().value);
    return { t: M.job, id, prev: tip.id, height: tip.height + 1, bits: made.bits, timeMs, template: made.template };
  }

  // A share of this node's own miners is taken with nothing kept of its check (QNode.unkept):
  // it goes to its stem like one passed on, and costs the node's thread what that costs.
  // One hash, the node's own, serves the whole taking; a block is kept as any block.
  const unkept = (fn) => (typeof node.unkept === 'function' ? node.unkept(fn) : fn());
  const keeping = (fn) => (typeof node.keeping === 'function' ? node.keeping(fn, (r) => r?.ok === true) : fn());
  // The hash counts in what a new peer connection owes, as every check does (QPeers.ownCheck).
  const ownCheck = (fn) => (typeof peers.ownCheck === 'function' ? peers.ownCheck(fn) : fn());
  function takeShare(conn, msg) {
    return unkept(() => takeShareNow(conn, msg));
  }

  function takeShareNow(conn, msg) {
    const refuse = (reason) => ({ t: M.result, job: msg.job, reason: Buffer.from(String(reason), 'latin1') });
    const job = conn.jobs.get(msg.job);
    if (!job) return refuse('job_unknown');
    if (!job.tipId.equals(node.tip.id)) return refuse('job_stale');
    const header = encodeHeader({ version: QHEADER_VERSION, prev: job.tipId, bodyRoot: job.bodyRoot, timeMs: job.timeMs, bits: job.bits, nonce: msg.nonce });
    // (The node's own hash, which the check that follows reads: `unkept` above.)
    let digest = null;
    try {
      digest = ownCheck(() => (typeof node.dag?.shareHash === 'function' ? node.dag.shareHash(header) : hash(header)));
    } catch {
      digest = null;
    }
    // A failed hash must never read as a digest: all zeros would meet any target.
    if (!Buffer.isBuffer(digest) || digest.length !== 32 || digest.every((x) => x === 0)) return refuse('share_hash');
    if (!meetsWork(digest, tierWork(job.coinbase.tier))) return refuse('share_work');
    const isBlock = meetsWork(digest, blockWork(job.bits));
    const wire = { header, coinbase: job.coinbase, template: job.made.template };
    const r = isBlock
      ? keeping(() => peers.acceptBlock({ ...wire, shares: job.made.shares, seats: job.made.seats, txs: job.made.txs, next: job.made.next }))
      : peers.submitShare(wire);
    if (!r || !r.ok) return refuse(r?.reason ?? 'share_refused');
    const id = headerId(header);
    // The miner that made a block is told the tip it led to, with its result: its next job builds
    // on that. The port's other miners are told by the poll, as of a block from anywhere.
    if (isBlock) conn.link.send(tipFrame());
    return { t: M.result, job: msg.job, kind: isBlock ? 2 : 1, id };
  }

  function serveOne(socket) {
    socket.on('error', () => {});
    if (open.size >= maxConnections) {
      socket.destroy();
      return;
    }
    const conn = { socket, here: peerOnThisMachine(remoteOf(socket)), link: null, queue: [], busy: false, closed: false, worker: null, loginAsked: false, jobs: new Map(), jobCount: 0 };
    open.add(conn);
    const hangUp = () => (conn.link ? conn.link.close('miner_request') : socket.destroy());

    function answer(msg) {
      const reply = () => {
        if (conn.closed) return;
        if (msg.t === M.login) {
          conn.worker = msg.worker;
          conn.link.send(tipFrame());
        } else {
          conn.link.send(wireEncode(msg.t === M.getJob ? makeJob(conn, msg) : takeShare(conn, msg)));
        }
        conn.busy = false;
        if (conn.queue.length) {
          conn.busy = true;
          answer(conn.queue.shift());
        }
      };
      if (holdMs > 0) setTimeout(reply, holdMs);
      else reply();
    }

    conn.link = linkOver(socket, {
      role: 'responder',
      book,
      onFrame: (frame) => {
        // A login still waiting for its answer counts as logged in for what follows it.
        const msg = minerRequest(frame, conn.loginAsked);
        if (!msg || (conn.busy && conn.queue.length >= WAITING_MAX - 1)) {
          hangUp();
          return;
        }
        if (msg.t === M.login) conn.loginAsked = true;
        if (conn.busy) conn.queue.push(msg);
        else {
          conn.busy = true;
          answer(msg);
        }
      },
      onClose: () => {
        conn.closed = true;
        conn.queue.length = 0;
        conn.jobs.clear();
        open.delete(conn);
      },
    });
  }

  return {
    listen() {
      return new Promise((resolve, reject) => {
        server = net.createServer(serveOne);
        server.once('error', reject);
        server.listen(port, host, () => {
          server.off('error', reject);
          timer = setInterval(tellTip, pollMs);
          timer.unref?.();
          resolve(server.address().port);
        });
      });
    },
    // The address the open socket has.
    get address() {
      return server.address().address;
    },
    close() {
      if (timer) clearInterval(timer);
      timer = null;
      for (const conn of open) conn.link?.close('closing');
      open.clear();
      return new Promise((resolve) => (server ? server.close(() => resolve()) : resolve()));
    },
    get connections() {
      return open.size;
    },
  };
}
