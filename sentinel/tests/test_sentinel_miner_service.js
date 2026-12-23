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
import { decodeHeader, encodeHeader, headerId, bodyRootFrom, itemDigest, QHEADER_VERSION } from '../../crypto/qr/block.js';
import { shareCommit, claimKeyTag } from '../../crypto/qr/dins.js';
import { blockWork, tierWork, meetsWork, coinbaseDigest, shareFloorTier } from '../../crypto/qr/share_dag.js';
import { PEER } from '../../crypto/qr/peer.js';
import { walletKeys, devNode, devShareHash, honestNodeMiner, honestQClaim, honestQTx, honestQReplace } from '../../crypto/qr/dev_kit.js';
import { HASH_ANEW } from '../../crypto/qr/ledger.js';
import { closePeers, newClock, peerNode, peerTime } from '../../crypto/qr_dev/peer_kit.js';
import { minerService, MINER_MSG as M } from '../src/miner_service.js';
import { soloMiner } from '../src/solo.js';

test.after(closePeers);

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

// ---- The time in a job's header ----
//
// It is public for good in every share and block, so it says the minute and no more: the start of
// the minute of the node's clock, or a millisecond after the parent's time where that is later.
// The node's own mining (solo.js) and its miner port give the same.

const HOUR = 1_800_003_600_000;

// What a miner of the port is given on a tip of time `parentMs` when the node's clock reads
// `wallMs`: the tip as told at login, a job, and the times the node asked the bits of, in the
// order asked (the tip told, then the job). A share of the job is taken by the node.
async function portJob(wallMs, parentMs) {
  const { node } = devNode({ genesisTimeMs: BigInt(parentMs), clock: { ms: BigInt(Math.floor(wallMs)) } });
  const asked = [];
  const rule = node.dag.bitsRule;
  node.dag.bitsRule = (parent, timeMs) => {
    if (parent.id !== undefined && node.tip.id.equals(parent.id)) asked.push(Number(timeMs));
    return rule(parent, timeMs);
  };
  const peers = { acceptBlock: (b) => node.acceptBlock(b), submitShare: (s) => node.submitShare(s) };
  const svc = minerService({ node, peers, book: QR_REGTEST_BOOK, hash: devShareHash, host: '127.0.0.1', port: 0, now: () => wallMs, pollMs: 600_000 });
  try {
    const m = await dial(await svc.listen());
    login(m);
    const tip = await m.nextOf(M.tip);
    const commitment = shareCommit(tag, randomBytes(32));
    m.say({ t: M.getJob, commitment, tier: tip.floorTier });
    const job = await m.nextOf(M.job);
    assert.equal(job.reason, undefined, job.reason && job.reason.toString());
    const times = [...asked];
    const found = search(job, commitment, tip.floorTier, tierWork(tip.floorTier));
    m.say({ t: M.share, job: job.id, nonce: found.nonce });
    const r = await m.nextOf(M.result);
    assert.ok(r.kind === 1 || r.kind === 2, r.reason && r.reason.toString());
    assert.ok(r.id.equals(headerId(found.header)));
    m.close();
    return { tip, job, times, timeMs: Number(job.timeMs) };
  } finally {
    await svc.close();
  }
}

// The time of the first header the node's own miner searches at the same clock and parent.
function soloTime(wallMs, parentMs) {
  const { node } = devNode({ genesisTimeMs: BigInt(parentMs), clock: { ms: BigInt(wallMs) } });
  const queue = [];
  let timeMs = null;
  let ticks = 0;
  const miner = soloMiner({
    node, peers: { acceptBlock: () => ({ ok: false }), submitShare: () => ({ ok: false }) }, claimKey: tag, keep: () => true,
    hash: (header) => {
      timeMs ??= Number(decodeHeader(header).timeMs);
      return devShareHash(header);
    },
    now: () => wallMs, clock: () => (ticks += 1), later: (fn) => queue.push(fn), soon: (fn) => queue.push(fn),
  });
  miner.start();
  for (let i = 0; timeMs === null && i < 1000 && queue.length > 0; i++) queue.shift()();
  miner.stop();
  return timeMs;
}

test('a job of the miner port is timed at the start of the minute of the node\'s clock, or a millisecond after a later parent', async () => {
  const before = HOUR - 90_000;
  for (const [wall, parent, want] of [
    [HOUR, before, HOUR],
    [HOUR + 1, before, HOUR],
    [HOUR + 17_123, before, HOUR],
    [HOUR + 30_000, before, HOUR],
    [HOUR + 59_999, before, HOUR],
    [HOUR - 1, before, HOUR - 60_000],
    // (A clock that gives parts of a millisecond.)
    [HOUR + 17_123.75, before, HOUR],
    [HOUR + 45_678, HOUR - 1, HOUR],
    [HOUR + 45_678, HOUR, HOUR + 1],
    [HOUR + 45_678, HOUR + 41_000, HOUR + 41_001],
    [HOUR + 45_678, HOUR + 50_000, HOUR + 50_001],
  ]) {
    assert.equal((await portJob(wall, parent)).timeMs, want, `clock ${wall - HOUR}, parent ${parent - HOUR}`);
  }
});

test('three nodes whose clocks differ by seconds inside one minute time the jobs of their miner ports alike', async () => {
  const times = [];
  for (const off of [0, 3_100, -7_700]) times.push((await portJob(HOUR + 20_456 + off, HOUR - 90_000)).timeMs);
  assert.deepEqual(times, [HOUR, HOUR, HOUR]);
});

test('the bits told with the tip are the bits of the job made in the same moment, asked for the same time', async () => {
  for (const parent of [HOUR - 7_000_000, HOUR - 90_000, HOUR + 41_000]) {
    const { tip, job, times, timeMs } = await portJob(HOUR + 45_678, parent);
    assert.equal(tip.bits, job.bits);
    assert.ok(times.length >= 2);
    assert.deepEqual([...new Set(times)], [timeMs]);
    assert.equal(timeMs, Math.max(HOUR, parent + 1));
  }
});

test('every job of one connection is timed by the minute it is asked in: alike inside a minute, and the new minute after its turn on the same tip', async () => {
  await serving(async ({ node, clock, port }) => {
    const minute = (node.tip.timeMs / 60_000n + 2n) * 60_000n;
    clock.ms = minute + 5_000n;
    const m = await dial(port);
    login(m);
    const { floorTier } = await m.nextOf(M.tip);
    const tipId = node.tip.id;
    const times = [];
    for (const into of [5_000n, 5_001n, 30_000n, 59_999n, 60_000n, 81_234n, 119_999n, 120_001n]) {
      clock.ms = minute + into;
      m.say({ t: M.getJob, commitment: shareCommit(tag, randomBytes(32)), tier: floorTier });
      const job = await m.nextOf(M.job);
      assert.equal(job.reason, undefined, job.reason && job.reason.toString());
      assert.equal(job.bits, node.dag.bitsRule(node.tip, BigInt(job.timeMs)));
      times.push(Number(BigInt(job.timeMs) - minute));
    }
    assert.ok(node.tip.id.equals(tipId), 'one tip all along');
    assert.deepEqual(times, [0, 0, 0, 0, 60_000, 60_000, 60_000, 120_000]);
    m.close();
  });
});

test('the node\'s own mining and its miner port time a job alike', async () => {
  for (const [wall, parent] of [[HOUR + 45_678, HOUR - 90_000], [HOUR + 59_999, HOUR - 1], [HOUR + 12, HOUR], [HOUR + 45_678, HOUR + 41_000]]) {
    const own = soloTime(wall, parent);
    assert.equal(own, Math.max(HOUR, parent + 1));
    assert.equal((await portJob(wall, parent)).timeMs, own);
  }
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

// ---- What the node keeps of a share of its own miners ----
//
// Nothing of the check of a share that goes to its stem: a block is judged with the same checks at
// every node. A share is hashed once for the whole of its taking, and one that is a block is kept as
// any block is.

// A stand-in hash that keeps what it made as the real one does (crypto/qr/pow.js), unless it is
// told not to, and makes a hash anew where it is asked to. onMake(header): each hash made.
function keepingHash(onMake) {
  const held = new Map();
  const make = (header, keep) => {
    onMake(header);
    const hash = devShareHash(header);
    if (keep) held.set(header.toString('hex'), hash);
    return Buffer.from(hash);
  };
  const shareHash = (header, keep = true) => {
    const hash = held.get(header.toString('hex'));
    return hash === undefined ? make(header, keep) : Buffer.from(hash);
  };
  for (const mark of Object.getOwnPropertySymbols(devShareHash)) Object.defineProperty(shareHash, mark, { value: devShareHash[mark] });
  Object.defineProperty(shareHash, HASH_ANEW, { value: (header, keep = true) => make(header, keep) });
  return shareHash;
}

// A node with its peer layer and its miner port, a miner logged in there, and another node on the
// same chain; `maker` mines that chain's blocks. None is linked to another, so a share stays on its
// stem. cost(header, fn): how many hashes of this header the node, or its port, makes meanwhile.
// down.on: the node can make no hash.
async function portScene(fn) {
  const clock = newClock();
  const maker = await peerNode(clock);
  maker.mine();
  maker.mine();
  const down = { on: false };
  const follower = async () => {
    const hashed = [];
    const count = (header) => hashed.push(header.toString('hex'));
    const x = await peerNode(clock, { random: () => 0.5, node: { shareHash: keepingHash((header) => {
      if (down.on) throw new Error('no hash now');
      count(header);
    }) } });
    const r = x.node.syncChain(maker.node.headers(1, maker.node.height), (height) => maker.node.serve(height));
    assert.equal(r.ok, true, r.reason);
    const made = (header) => hashed.filter((one) => one === header.toString('hex')).length;
    x.count = count;
    x.cost = async (header, act) => {
      const before = made(header);
      await act();
      return made(header) - before;
    };
    return x;
  };
  const [n, other] = [await follower(), await follower()];
  const plain = (header) => {
    n.count(header);
    return devShareHash(header);
  };
  const svc = minerService({ node: n.node, peers: n.peers, book: QR_REGTEST_BOOK, hash: plain, host: '127.0.0.1', port: 0, now: () => Number(clock.ms), pollMs: 20 });
  try {
    const m = await dial(await svc.listen());
    login(m);
    const { floorTier } = await m.nextOf(M.tip);
    // A job of this miner, and a nonce for it: of a share that is no block, or (asBlock) of one.
    const work = async (asBlock = false) => {
      for (;;) {
        const commitment = shareCommit(tag, randomBytes(32));
        m.say({ t: M.getJob, commitment, tier: floorTier });
        const job = await m.nextOf(M.job);
        const found = search(job, commitment, floorTier, asBlock ? blockWork(job.bits) : tierWork(floorTier));
        if (asBlock || !meetsWork(found.hash, blockWork(job.bits))) return { job, ...found };
      }
    };
    const hand = async ({ job, nonce }) => {
      m.say({ t: M.share, job: job.id, nonce });
      return m.nextOf(M.result);
    };
    await fn({ maker, n, other, down, work, hand });
    m.close();
  } finally {
    await svc.close();
  }
}

test('a share of the node\'s own miner is hashed once for the whole of its taking, and nothing of its check is kept: the blocks that seat and commit it are judged with the same hashes at every node', async () => {
  await portScene(async ({ maker, n, other, work, hand }) => {
    const found = await work();
    const id = headerId(found.header);
    let r;
    assert.equal(await n.cost(found.header, async () => { r = await hand(found); }), 1);
    assert.equal(r.kind, 1, r.reason && r.reason.toString());
    assert.ok(r.id.equals(id));
    assert.deepEqual([n.peers.stem.size, n.node.shares.size], [1, 0], 'on its stem, not in the open');
    const [{ wire }] = [...n.peers.stem.values()];
    assert.ok(wire.header.equals(found.header));
    // The first block seats it, the second commits it.
    const blocks = [maker.mine({ pool: false, seats: [{ id, wire }] }).block, maker.mine({ pool: false }).block];
    assert.deepEqual([blocks[0].seats.length, blocks[1].shares.length], [1, 1]);
    const costs = [];
    for (const x of [other, n]) {
      for (const block of blocks) costs.push(await x.cost(found.header, () => assert.equal(x.node.acceptBlock(block).ok, true)));
    }
    assert.deepEqual(costs, [1, 0, 1, 0]);
  });
});

test('a share of the node\'s own miner that is a block is taken as the block at one hash, goes on no stem, and is kept as any block is', async () => {
  await portScene(async ({ n, work, hand }) => {
    const height = n.node.height + 1;
    const found = await work(true);
    let r;
    assert.equal(await n.cost(found.header, async () => { r = await hand(found); }), 1);
    assert.equal(r.kind, 2, r.reason && r.reason.toString());
    assert.deepEqual([n.node.height, n.node.tip.id.equals(headerId(found.header)), n.peers.stem.size, n.node.shares.size], [height, true, 0, 0]);
    assert.equal(await n.cost(found.header, () => n.node.dag.shareHash(found.header)), 0);
  });
});

test('a share whose hash the node cannot make is refused for that, the miner stays, and the same share is taken when it can', async () => {
  await portScene(async ({ n, down, work, hand }) => {
    const found = await work();
    down.on = true;
    const refused = await hand(found);
    assert.deepEqual([refused.kind, refused.reason?.toString()], [undefined, 'share_hash']);
    assert.deepEqual([n.peers.stem.size, n.node.shares.size], [0, 0]);
    down.on = false;
    const r = await hand(found);
    assert.equal(r.kind, 1, r.reason && r.reason.toString());
    assert.equal(n.peers.stem.size, 1);
  });
});

test('a block of the port is told at once to the miner that made it alone: the port\'s other miners hear of the new tip from the poll, as of any block', async () => {
  // (No poll comes while the test runs.)
  await serving(async ({ node, port }) => {
    const [m, other] = [await dial(port), await dial(port)];
    login(m);
    login(other, 'rig2');
    const tip = await m.nextOf(M.tip);
    await other.nextOf(M.tip);
    const hidden = shareCommit(tag, randomBytes(32));
    m.say({ t: M.getJob, commitment: hidden, tier: tip.floorTier });
    const job = await m.nextOf(M.job);
    const found = search(job, hidden, tip.floorTier, blockWork(job.bits));
    m.say({ t: M.share, job: job.id, nonce: found.nonce });
    // Its maker: the tip its block led to, then the result.
    const told = await m.next();
    assert.deepEqual([told.t, told.height], [M.tip, node.height]);
    assert.ok(told.id.equals(headerId(found.header)));
    assert.equal((await m.next()).kind, 2);
    // The other asks for a job: that answer is the next thing it is told.
    other.say({ t: M.getJob, commitment: shareCommit(tag, randomBytes(32)), tier: tip.floorTier });
    assert.equal((await other.next()).t, M.job);
    m.close();
    other.close();
  }, { pollMs: 600_000 });
});

test('the hash of a share of the node\'s own miner counts in what a new peer connection owes, as every check does', async () => {
  await portScene(async ({ n, work, hand }) => {
    const found = await work();
    // The peer layer's clock stands still, but for 400 ms with the one hash of the taking.
    let ms = Date.now();
    n.peers.now = () => ms;
    const own = n.node.dag.shareHash;
    let made = 0;
    n.node.dag.shareHash = (header) => {
      if (header.equals(found.header) && made++ === 0) ms += 400;
      return own(header);
    };
    const r = await hand(found);
    assert.equal(r.kind, 1, r.reason && r.reason.toString());
    assert.equal(n.peers.checkTime.cost.cur, 400);
  });
});

// A job shows what the node holds in the open. For a miner on this machine it is
// built from all of it at once; for one on any other machine, whom the port does not know, only
// from what has been in the open for the longest telling wait. A job is given at once to both.
test('a job for a miner on another machine names a payment and seats a share once they have been in the open for the longest telling wait; one for a miner on this machine does at once', async () => {
  const from = ['127.0.0.1', '198.51.100.7'];
  await serving(async ({ node, clock, port, miner }) => {
    while (miner.credits.length < 1) miner.mine();
    miner.settle();
    const claim = honestQClaim({ ledger: node.ledger, shares: miner.credits.splice(0, 1), addr: walletKeys().address(0).addr, fee: 1n }).tx;
    const here = await dial(port);
    const away = await dial(port);
    for (const m of [here, away]) {
      login(m);
      await m.nextOf(M.tip);
    }
    const jobOf = async (m) => {
      const mark = shareCommit(tag, randomBytes(32));
      const tier = shareFloorTier(node.dag.bitsRule(node.tip, clock.ms > node.tip.timeMs ? clock.ms : node.tip.timeMs + 1n));
      m.say({ t: M.getJob, ['commitment']: mark, tier });
      const job = await m.nextOf(M.job);
      assert.equal(job.reason, undefined, String(job.reason));
      return { job, mark, tier };
    };
    const lists = async (m) => {
      const { template } = (await jobOf(m)).job;
      return [template.nextRoot, template.seatRoot].map((x) => x.toString('hex'));
    };
    const empty = await lists(here);
    assert.deepEqual(await lists(away), empty, 'nothing waits');
    // A payment and a share come into the open here.
    const start = clock.ms;
    assert.deepEqual(node.submitTx(claim), { ok: true });
    for (let tries = 0; node.shares.size === 0; tries++) {
      assert.ok(tries < 20);
      const { job, mark, tier } = await jobOf(here);
      const found = search(job, mark, tier, tierWork(tier));
      if (meetsWork(found.hash, blockWork(job.bits))) continue;
      here.say({ t: M.share, job: job.id, nonce: found.nonce });
      assert.equal((await here.nextOf(M.result)).kind, 1);
    }
    const full = await lists(here);
    assert.ok(full[0] !== empty[0] && full[1] !== empty[1], 'the node\'s own miner builds on both at once');
    assert.deepEqual(await lists(away), empty);
    clock.ms = start + BigInt(PEER.fluffMaxMs) - 1n;
    assert.deepEqual(await lists(away), empty);
    clock.ms = start + BigInt(PEER.fluffMaxMs);
    assert.deepEqual(await lists(away), await lists(here));
    assert.deepEqual(await lists(away), full);
    here.close();
    away.close();
  }, { remoteOf: () => from.shift() });
});

// The same rule for each part of a job: what the tip named already, and a copy replaced meanwhile.
test('a job for a miner on another machine holds a payment the tip has named, and names a replacement in place of the copy it replaced, only once they have been in the open for the longest telling wait', async () => {
  const time = peerTime();
  const x = await peerNode(newClock(), { time, limits: { askHeld: 0, idleMs: 1e9 } });
  const { node, clock } = x;
  const [named, coin] = x.fund(2);
  const outputs = [{ addr: walletKeys().address(1).addr, value: 1_000n }, { addr: x.keys.address(2).addr, value: coin.note.value - 1_100n }];
  const first = honestQTx({ ledger: node.ledger, inputs: [coin], outputs, fee: 100n }).tx;
  const raised = honestQReplace({ ledger: node.ledger, inputs: [coin], outputs, fee: 100n }).tx;
  const due = x.spend(named);
  const idOf = (tx) => itemDigest(tx, node.ledger.book).toString('hex');
  // What each job is built of, as the node makes it for the port.
  const built = [];
  const { candidate } = node;
  node.candidate = (o) => {
    const made = candidate.call(node, o);
    built.push([made.txs.map(idOf), made.next.map((d) => d.toString('hex'))]);
    return made;
  };
  const from = ['127.0.0.1', '198.51.100.7'];
  const svc = minerService({ node, peers: x.peers, book: QR_REGTEST_BOOK, hash: devShareHash, host: '127.0.0.1', port: 0, now: () => Number(clock.ms), pollMs: 600_000, remoteOf: () => from.shift() });
  const port = await svc.listen();
  try {
    const [here, away] = [await dial(port), await dial(port)];
    for (const m of [here, away]) {
      login(m);
      await m.nextOf(M.tip);
    }
    const jobOf = async (m) => {
      const tier = shareFloorTier(node.dag.bitsRule(node.tip, clock.ms > node.tip.timeMs ? clock.ms : node.tip.timeMs + 1n));
      m.say({ t: M.getJob, ['commitment']: shareCommit(tag, randomBytes(32)), tier });
      const job = await m.nextOf(M.job);
      assert.equal(job.reason, undefined, String(job.reason));
      return built.at(-1);
    };
    // A block names a payment that has just come into the open.
    clock.ms = node.tip.timeMs + 90_000n;
    let start = clock.ms;
    assert.deepEqual(node.submitTx(due), { ok: true });
    x.mine();
    assert.equal(clock.ms, start, 'control: at the same moment');
    assert.deepEqual([await jobOf(here), await jobOf(away)], [[[idOf(due)], []], [[], []]]);
    clock.ms = start + BigInt(PEER.fluffMaxMs) - 1n;
    assert.deepEqual(await jobOf(away), [[], []]);
    clock.ms = start + BigInt(PEER.fluffMaxMs);
    assert.deepEqual(await jobOf(away), [[idOf(due)], []]);
    // A copy that waits, and its replacement.
    assert.deepEqual(node.submitTx(first), { ok: true });
    clock.ms += BigInt(PEER.fluffMaxMs);
    start = clock.ms;
    assert.deepEqual(node.submitTx(raised), { ok: true });
    assert.deepEqual([await jobOf(here), await jobOf(away)], [[[idOf(due)], [idOf(raised)]], [[idOf(due)], [idOf(first)]]]);
    clock.ms = start + BigInt(PEER.fluffMaxMs) - 1n;
    assert.deepEqual(await jobOf(away), [[idOf(due)], [idOf(first)]]);
    clock.ms = start + BigInt(PEER.fluffMaxMs);
    assert.deepEqual(await jobOf(away), [[idOf(due)], [idOf(raised)]]);
    here.close();
    away.close();
  } finally {
    await svc.close();
  }
});
