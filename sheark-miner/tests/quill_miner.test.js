// ShearK-Miner on Shear's Quantum-Immune Ledger Locks (sheark-miner/quill/miner.js): mining on a
// node's miner service (sentinel/src/miner_service.js) over the node link. For each share the
// miner draws a fresh secret, makes its commitment under the claim key, asks the node for a job
// for it, and searches nonces with the batch hash. A nonce that meets the tier is kept, durably,
// with its secret, BEFORE the nonce leaves the miner; one secret, one share. Work on a tip the
// node has left is dropped, not sent. A failed hash or a secret it cannot keep stops the miner.
// When the node goes away the miner dials again.
// These runs use the developer book's share hash (SHA-256); the ShearHash runs are mining tests
// and run in the heavy slots only.
import test from 'node:test';
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
import { QR_REGTEST_BOOK } from '../../crypto/qr/params.js';
import { headerId, decodeHeader } from '../../crypto/qr/block.js';
import { shareCommit, claimKeyTag } from '../../crypto/qr/dins.js';
import { walletKeys, devNode, devShareHash, honestNodeMiner } from '../../crypto/qr/dev_kit.js';
import { minerService } from '../../sentinel/src/miner_service.js';
import { quillMiner } from '../quill/miner.js';
import { dialNode } from '../quill/link.js';

const until = async (what, fn, ms = 20_000) => {
  const end = Date.now() + ms;
  for (;;) {
    const v = await fn();
    if (v) return v;
    if (Date.now() > end) throw new Error(`timed out waiting for ${what}`);
    await new Promise((r) => setTimeout(r, 10));
  }
};

async function world({ hook = () => {} } = {}) {
  const a = devNode();
  const keys = walletKeys();
  const other = honestNodeMiner({ node: a.node, keys, clock: a.clock });
  for (let i = 0; i < 3; i++) other.mine();
  const claimKey = claimKeyTag(randomBytes(48));
  const kept = [];
  const seen = [];
  const peers = {
    acceptBlock: (b) => {
      seen.push({ block: true, header: b.header, commitment: b.coinbase.commitment, keptBefore: kept.some((k) => k.commitment.equals(b.coinbase.commitment)) });
      return a.node.acceptBlock(b);
    },
    submitShare: (s) => {
      seen.push({ block: false, header: s.header, commitment: s.coinbase.commitment, keptBefore: kept.some((k) => k.commitment.equals(s.coinbase.commitment)) });
      return a.node.submitShare(s);
    },
  };
  let svc = minerService({ node: a.node, peers, book: QR_REGTEST_BOOK, hash: devShareHash, host: '127.0.0.1', port: 0, now: () => Number(a.clock.ms), pollMs: 10 });
  const port = await svc.listen();
  const events = [];
  const w = {
    ...a, other, claimKey, kept, seen, events, port,
    restart: async () => {
      await svc.close();
      svc = minerService({ node: a.node, peers, book: QR_REGTEST_BOOK, hash: devShareHash, host: '127.0.0.1', port, now: () => Number(a.clock.ms), pollMs: 10 });
      await svc.listen();
    },
    close: () => svc.close(),
  };
  w.miner = quillMiner({
    dial: () => dialNode({ host: '127.0.0.1', port, book: QR_REGTEST_BOOK }),
    worker: 'rig1',
    claimKey,
    keep: (r) => {
      kept.push(r);
      return true;
    },
    hashBatch: async (headers) => (await hook(w, headers)) ?? headers.map((h) => devShareHash(h)),
    batch: 16,
    retryMs: 20,
    onEvent: (e) => events.push(e),
  });
  return w;
}

test('ShearK mines shares and blocks on the node; every secret is kept before its nonce is sent', async () => {
  const w = await world();
  const height = w.node.height;
  try {
    w.miner.start();
    await until('3 blocks and 5 shares', () => w.node.height >= height + 3 && w.miner.stats.shares >= 5);
  } finally {
    w.miner.stop();
    await w.close();
  }
  assert.ok(w.seen.length >= 8);
  for (const s of w.seen) assert.equal(s.keptBefore, true, 'a share left before its secret was kept');
  // One secret, one share: each commitment is the one its secret and the claim key make.
  const byCommitment = new Map(w.kept.map((k) => [k.commitment.toString('hex'), k]));
  assert.equal(byCommitment.size, w.kept.length);
  for (const s of w.seen) {
    const k = byCommitment.get(s.commitment.toString('hex'));
    assert.ok(k.commitment.equals(shareCommit(w.claimKey, k.s)));
    assert.ok(k.id.equals(headerId(s.header)));
  }
  assert.equal(w.miner.stats.refused, 0);
  assert.ok(w.events.some((e) => e.type === 'block'));
});

test('work on a tip the node has left is dropped, not sent', async () => {
  let moved = 0;
  let newTip = null;
  const w = await world({
    hook: async (wd, headers) => {
      // While the miner hashes its third batch, the node takes a block from elsewhere.
      if (wd.miner.stats.batches === 2 && moved === 0) {
        moved = wd.node.height;
        wd.other.mine();
        newTip = wd.node.tip.id;
        await until('the miner to be told', () => wd.miner.tipHeight === moved + 1, 2000);
        // A hit in this batch: a digest that meets any tier.
        return headers.map(() => Buffer.concat([Buffer.alloc(31), Buffer.from([1])]));
      }
      return undefined;
    },
  });
  try {
    w.miner.start();
    await until('a share on the new tip', () => newTip !== null && w.seen.some((s) => decodeHeader(s.header).prev.equals(newTip)));
  } finally {
    w.miner.stop();
    await w.close();
  }
  assert.equal(w.miner.stats.refused, 0, 'a stale share was sent');
  assert.ok(w.miner.stats.dropped >= 1);
  assert.ok(w.events.some((e) => e.type === 'dropped' && e.height === moved + 1));
});

test('a secret it cannot keep, or a failed hash, stops the miner and nothing is sent', async () => {
  for (const fault of ['keep', 'hash']) {
    const w = await world();
    const stopped = [];
    const miner = quillMiner({
      dial: () => dialNode({ host: '127.0.0.1', port: w.port, book: QR_REGTEST_BOOK }),
      worker: 'rig1',
      claimKey: w.claimKey,
      keep: () => {
        if (fault === 'keep') throw new Error('disk full');
        return true;
      },
      hashBatch: async (headers) => headers.map((h) => (fault === 'hash' ? Buffer.alloc(32) : devShareHash(h))),
      batch: 16,
      retryMs: 20,
      onEvent: (e) => e.type === 'stopped' && stopped.push(e.reason),
    });
    try {
      miner.start();
      await until(`the miner to stop on ${fault}`, () => stopped.length === 1);
    } finally {
      miner.stop();
      await w.close();
    }
    assert.equal(w.seen.length, 0, fault);
    assert.equal(miner.running, false);
    assert.match(stopped[0], fault === 'keep' ? /disk full/ : /hash/);
  }
});

test('when the node goes away the miner dials again and goes on', async () => {
  const w = await world();
  try {
    w.miner.start();
    await until('a share', () => w.miner.stats.shares >= 1);
    await w.restart();
    const before = w.miner.stats.shares;
    await until('a share after the node came back', () => w.miner.stats.shares > before);
    assert.ok(w.miner.stats.dials >= 2);
  } finally {
    w.miner.stop();
    await w.close();
  }
});

test('a worker name that is an address is refused before anything is dialled', () => {
  assert.throws(() => quillMiner({ dial: () => null, worker: 'she1abc', claimKey: Buffer.alloc(48, 1), keep: () => true, hashBatch: async () => [] }), /worker/);
  assert.throws(() => quillMiner({ dial: () => null, worker: 'rig1', claimKey: Buffer.alloc(47), keep: () => true, hashBatch: async () => [] }), /claim/);
});

test('a node it cannot reach is told each time, and dialled again', async () => {
  const events = [];
  let dials = 0;
  const miner = quillMiner({
    dial: async () => {
      dials += 1;
      throw new Error('ECONNREFUSED');
    },
    worker: 'rig1',
    claimKey: Buffer.alloc(48, 1),
    keep: () => true,
    hashBatch: async () => [],
    retryMs: 10,
    onEvent: (e) => events.push(e),
  });
  try {
    miner.start();
    await until('three dials', () => dials >= 3);
  } finally {
    miner.stop();
  }
  const told = events.filter((e) => e.type === 'unreached');
  assert.ok(told.length >= 2);
  assert.equal(told[0].reason, 'ECONNREFUSED');
  assert.ok(!events.some((e) => e.type === 'stopped'), 'a node away is no fault of the miner');
});

test('a link that cannot be made leaves no connection open', async () => {
  const net = await import('node:net');
  const open = new Set();
  const server = net.createServer((s) => {
    open.add(s);
    s.on('close', () => open.delete(s));
    s.on('error', () => {});
  });
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  try {
    // A book of the wrong size: the link refuses it before any byte is sent.
    await assert.rejects(dialNode({ host: '127.0.0.1', port: server.address().port, book: Buffer.alloc(3) }), /qr_link/);
    // A leaked socket would stay connected until the dial's own timer, 20 s on.
    await new Promise((r) => setTimeout(r, 500));
    assert.equal(open.size, 0, 'the connection was left open');
  } finally {
    for (const s of open) s.destroy();
    await new Promise((r) => server.close(r));
  }
});
