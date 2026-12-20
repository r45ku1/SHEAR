// The Sentinel node's miner service: how a separate miner program (ShearK-Miner) mines on the
// node, over the same encrypted link nodes and wallets use (crypto/qr/link.js). The miner logs
// in by a worker name only (crypto/qr/miner_login.js), is told the tip and the tiers it may mine
// at, and is told again at every new tip. For each share it asks for a job built for its own
// fresh commitment (the node never sees the secret), searches, and sends back only the nonce: the
// node rebuilds the header, and a share that meets the block target goes in as a block. A solo
// share pays no pool. Junk, a bad login, an unknown request or too many waiting requests is hung
// up on; nothing is held against it and it can dial again at once.
import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import { randomBytes } from 'node:crypto';
import { linkOver } from '../../crypto/qr/link.js';
import { wireEncode, wireDecode } from '../../crypto/qr/wire.js';
import { QR_REGTEST_BOOK } from '../../crypto/qr/params.js';
import { encodeHeader, headerId, bodyRootFrom, QHEADER_VERSION } from '../../crypto/qr/block.js';
import { shareCommit, claimKeyTag } from '../../crypto/qr/dins.js';
import { blockWork, tierWork, meetsWork, coinbaseDigest } from '../../crypto/qr/share_dag.js';
import { walletKeys, devNode, devShareHash, honestNodeMiner } from '../../crypto/qr/dev_kit.js';
import { minerService, MINER_MSG as M } from '../src/miner_service.js';

const tag = claimKeyTag(randomBytes(48));

function dial(port, { book = QR_REGTEST_BOOK } = {}) {
  return new Promise((resolve, reject) => {
    const socket = net.connect(port, '127.0.0.1');
    const waiting = [];
    const frames = [];
    let closedWith = null;
    const onClosed = [];
    const link = linkOver(socket, {
      role: 'initiator',
      book,
      onOpen: () => resolve(api),
      onFrame: (f) => {
        const msg = wireDecode(f);
        if (waiting.length) waiting.shift()(msg);
        else frames.push(msg);
      },
      onClose: (reason) => {
        closedWith = reason;
        for (const w of waiting.splice(0)) w(null);
        for (const f of onClosed.splice(0)) f(reason);
        reject(new Error(`closed before open: ${reason}`));
      },
    });
    socket.on('error', () => {});
    const api = {
      say: (msg) => link.send(wireEncode(msg)),
      sayRaw: (bytes) => link.send(bytes),
      next: () => (frames.length ? Promise.resolve(frames.shift()) : closedWith !== null ? Promise.resolve(null) : new Promise((r) => waiting.push(r))),
      // The next frame of kind t; tips in between are skipped.
      nextOf: async (t) => {
        for (;;) {
          const m = await api.next();
          if (m === null || m.t === t) return m;
        }
      },
      closed: () => (closedWith !== null ? Promise.resolve(closedWith) : new Promise((r) => onClosed.push(r))),
      // Hung up within a short while, or null.
      hungUp: () => Promise.race([api.closed(), new Promise((r) => setTimeout(() => r(null), 3000))]),
      close: () => link.close?.() ?? socket.destroy(),
    };
  });
}

function world() {
  const a = devNode();
  const keys = walletKeys();
  const miner = honestNodeMiner({ node: a.node, keys, clock: a.clock });
  for (let i = 0; i < 3; i++) miner.mine();
  const sent = [];
  const peers = {
    acceptBlock: (b) => { sent.push({ block: b }); return a.node.acceptBlock(b); },
    submitShare: (s) => { sent.push({ share: s }); return a.node.submitShare(s); },
  };
  return { ...a, miner, peers, sent };
}

async function serving(fn, more = {}) {
  const w = world();
  const svc = minerService({ node: w.node, peers: w.peers, book: QR_REGTEST_BOOK, hash: devShareHash, host: '127.0.0.1', port: 0, now: () => Number(w.clock.ms), pollMs: 20, ...more });
  const port = await svc.listen();
  try {
    await fn({ ...w, svc, port });
  } finally {
    await svc.close();
  }
}

const login = (m, worker = 'rig1') => m.say({ t: M.login, worker: Buffer.from(worker) });

// The miner's own search on a job: the first nonce whose dev hash meets `work`.
function search(job, commitment, tier, work) {
  const bodyRoot = bodyRootFrom({ ...job.template, coinbase: coinbaseDigest({ commitment, tier }) });
  for (let n = 0n; ; n++) {
    const nonce = (BigInt(tier) << 56n) | n;
    const header = encodeHeader({ version: QHEADER_VERSION, prev: job.prev, bodyRoot, timeMs: job.timeMs, bits: job.bits, nonce });
    const h = devShareHash(header);
    if (meetsWork(h, work)) return { nonce, header, hash: h };
  }
}

test('a miner logs in by worker name, is told the tip, and mines a share the node takes', async () => {
  await serving(async ({ node, port, sent }) => {
    const m = await dial(port);
    login(m);
    const tip = await m.nextOf(M.tip);
    assert.equal(tip.height, node.height);
    assert.ok(tip.id.equals(node.tip.id));
    assert.ok(tip.floorTier <= tip.topTier);
    // A share that is not a block: its hash meets the tier and not the block target (a rare
    // block at the floor: a new commitment and its own job).
    let commitment;
    let job;
    let found;
    for (let tries = 0; ; tries++) {
      assert.ok(tries < 20);
      commitment = shareCommit(tag, randomBytes(32));
      m.say({ t: M.getJob, commitment, tier: tip.floorTier });
      job = await m.nextOf(M.job);
      assert.equal(job.height, node.height + 1);
      assert.ok(job.prev.equals(node.tip.id));
      assert.equal(typeof job.id, 'number');
      found = search(job, commitment, tip.floorTier, tierWork(tip.floorTier));
      if (!meetsWork(found.hash, blockWork(job.bits))) break;
    }
    m.say({ t: M.share, job: job.id, nonce: found.nonce });
    const r = await m.nextOf(M.result);
    assert.equal(r.job, job.id);
    assert.equal(r.kind, 1, r.reason && r.reason.toString());
    assert.ok(r.id.equals(headerId(found.header)));
    // It went out as any miner's share does, with no fee and no pool commitment.
    const s = sent.at(-1).share;
    assert.ok(s.header.equals(found.header));
    assert.ok(s.coinbase.commitment.equals(commitment));
    assert.equal(s.coinbase.feeBps ?? 0, 0);
    // The same share again is the node's to refuse; the connection stays.
    m.say({ t: M.share, job: job.id, nonce: found.nonce });
    const again = await m.nextOf(M.result);
    assert.equal(again.kind, undefined);
    assert.ok(Buffer.isBuffer(again.reason));
    m.close();
  });
});

test('a share that meets the block target is a block; every miner is told the new tip, and an old job is stale', async () => {
  await serving(async ({ node, port }) => {
    const m = await dial(port);
    const other = await dial(port);
    login(m);
    login(other, 'rig2');
    const tip = await m.nextOf(M.tip);
    await other.nextOf(M.tip);
    const commitment = shareCommit(tag, randomBytes(32));
    m.say({ t: M.getJob, commitment, tier: tip.floorTier });
    const job = await m.nextOf(M.job);
    const otherCommitment = shareCommit(tag, randomBytes(32));
    other.say({ t: M.getJob, commitment: otherCommitment, tier: tip.floorTier });
    const otherJob = await other.nextOf(M.job);
    const height = node.height;
    const found = search(job, commitment, tip.floorTier, blockWork(job.bits));
    m.say({ t: M.share, job: job.id, nonce: found.nonce });
    const r = await m.nextOf(M.result);
    assert.equal(r.kind, 2, r.reason && r.reason.toString());
    assert.equal(node.height, height + 1);
    assert.ok(node.tip.id.equals(headerId(found.header)));
    const told = await other.nextOf(M.tip);
    assert.equal(told.height, height + 1);
    const late = search(otherJob, otherCommitment, tip.floorTier, tierWork(tip.floorTier));
    other.say({ t: M.share, job: otherJob.id, nonce: late.nonce });
    const stale = await other.nextOf(M.result);
    assert.equal(stale.reason.toString(), 'job_stale');
    m.close();
    other.close();
  });
});

test('a job outside the tiers, for an unknown job or a nonce without its work is refused, and the miner stays', async () => {
  await serving(async ({ port, sent }) => {
    const m = await dial(port);
    login(m);
    const tip = await m.nextOf(M.tip);
    const commitment = shareCommit(tag, randomBytes(32));
    m.say({ t: M.getJob, commitment, tier: tip.topTier + 1 });
    assert.equal((await m.nextOf(M.job)).reason.toString(), 'job_tier');
    m.say({ t: M.getJob, commitment, tier: tip.floorTier });
    const job = await m.nextOf(M.job);
    m.say({ t: M.share, job: job.id + 1000, nonce: 1n });
    assert.equal((await m.nextOf(M.result)).reason.toString(), 'job_unknown');
    // A nonce whose hash does not meet its tier: at the top tier (the floor may take any hash).
    const top = tip.topTier;
    assert.ok(top >= 1);
    m.say({ t: M.getJob, commitment, tier: top });
    const hard = await m.nextOf(M.job);
    const bodyRoot = bodyRootFrom({ ...hard.template, coinbase: coinbaseDigest({ commitment, tier: top }) });
    let n = 0n;
    for (;; n++) {
      const header = encodeHeader({ version: QHEADER_VERSION, prev: hard.prev, bodyRoot, timeMs: hard.timeMs, bits: hard.bits, nonce: (BigInt(top) << 56n) | n });
      if (!meetsWork(devShareHash(header), tierWork(top))) break;
    }
    m.say({ t: M.share, job: hard.id, nonce: (BigInt(top) << 56n) | n });
    const r = await m.nextOf(M.result);
    assert.equal(r.kind, undefined);
    assert.equal(r.reason.toString(), 'share_work');
    // Refused here: nothing went to the peer layer.
    assert.equal(sent.length, 0);
    // Still served.
    m.say({ t: M.getJob, commitment: shareCommit(tag, randomBytes(32)), tier: tip.floorTier });
    assert.equal((await m.nextOf(M.job)).height, job.height);
    m.close();
  });
});

test('junk, a bad login or too many waiting requests is hung up on, and the miner can dial again at once', async () => {
  await serving(async ({ port }) => {
    const cases = [
      (m) => m.sayRaw(Buffer.from('not a record')),
      (m) => m.say({ t: M.login, worker: Buffer.from('she1qqqq') }),
      (m) => m.say({ t: M.login, worker: Buffer.from('rig1'), dest: Buffer.alloc(48) }),
      (m) => m.say({ t: M.getJob, commitment: Buffer.alloc(48), tier: 0 }),
      (m) => {
        login(m);
        login(m);
      },
      (m) => {
        login(m);
        m.say({ t: 99 });
      },
    ];
    for (const send of cases) {
      const m = await dial(port);
      send(m);
      assert.ok(await m.hungUp(), String(send));
    }
    const m = await dial(port);
    login(m);
    assert.equal((await m.nextOf(M.tip)).t, M.tip);
    // Three requests at once: one is answered at a time, one may wait, a third is too many.
    const commitment = shareCommit(tag, randomBytes(32));
    for (let i = 0; i < 3; i++) m.say({ t: M.getJob, commitment, tier: 255 });
    assert.ok(await m.hungUp());
    const again = await dial(port);
    login(again);
    assert.equal((await again.nextOf(M.tip)).t, M.tip);
    again.close();
  }, { holdMs: 50 });
});

test('past the connection limit a new connection is closed at once', async () => {
  await serving(async ({ port }) => {
    const a = await dial(port);
    login(a);
    await a.nextOf(M.tip);
    await assert.rejects(dial(port));
    a.close();
  }, { maxConnections: 1 });
});
