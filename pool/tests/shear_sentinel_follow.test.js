// A pool sits in front of a validating node (whitepaper section 8): it is given its
// Sentinel node, follows that node's chain, and makes each job on the tip it has from it.
// The pool is not consensus: the node owns the tip.
// The developer book is used so that blocks cost nothing to mine. The upstream node is a
// real node with its own peer layer on loopback.
import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { SHARE_VALID_BLOCKS } from '../../crypto/qr/share_dag.js';
import { peerNode, closePeers, settled, newClock } from '../../crypto/qr_dev/peer_kit.js';

const pools = [];
test.afterEach(async () => {
  for (const live of pools.splice(0)) await live.close();
  await closePeers();
});

// The first line a worker gets after its login.
function login(port, worker = 'rig-a') {
  return new Promise((resolve, reject) => {
    const sock = net.connect({ host: '127.0.0.1', port });
    let buf = '';
    const end = (fn, v) => {
      sock.removeAllListeners();
      sock.on('error', () => {});
      sock.destroy();
      fn(v);
    };
    sock.setTimeout(8000);
    sock.on('timeout', () => end(reject, new Error('login_timeout')));
    sock.on('error', (e) => end(reject, e));
    sock.on('data', (chunk) => {
      buf += chunk.toString('utf8');
      const nl = buf.indexOf('\n');
      if (nl >= 0) end(resolve, JSON.parse(buf.slice(0, nl)));
    });
    sock.on('connect', () => sock.write(`${JSON.stringify({ worker })}\n`));
  });
}

async function poolOn(up, clock, more = {}) {
  const { startShearPool } = await import('../src/shear_boot.js');
  const live = await startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port: up.port }, clock, ...more });
  pools.push(live);
  return live;
}

test('a pool given its Sentinel node serves each job on that node\'s tip', async () => {
  const clock = newClock();
  const up = await peerNode(clock);
  // Past the blocks a share may build on: a job on genesis would be stale by now.
  for (let i = 0; i < SHARE_VALID_BLOCKS + 2; i++) up.mine();
  const live = await poolOn(up, clock);
  await settled(() => live.node.height === up.node.height, 'pool at its node\'s height');
  assert.equal(live.node.tip.id.equals(up.node.tip.id), true);
  const first = await login(live.port);
  assert.equal(first.ok, true, first.reason);
  assert.equal(first.job.prev, up.node.tip.id.toString('hex'));

  // The node's tip moves: the pool's next job is on the new tip.
  up.mine();
  await settled(() => live.node.height === up.node.height, 'pool at the new height');
  const second = await login(live.port, 'rig-b');
  assert.equal(second.ok, true, second.reason);
  assert.equal(second.job.prev, up.node.tip.id.toString('hex'));
  assert.notEqual(second.job.prev, first.job.prev);
});

test('a pool that has not caught up with its Sentinel node gives no job', async () => {
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 3; i++) up.mine();
  const live = await poolOn(up, clock);
  await settled(() => live.node.height === up.node.height, 'pool at its node\'s height');
  // The node goes away: the pool has no node to follow, and does not hand out work it
  // cannot stand behind.
  await up.peers.close();
  await settled(() => live.peers.list().length === 0, 'pool alone');
  const alone = await login(live.port);
  assert.equal(alone.ok, false);
  assert.equal(alone.reason, 'pool_syncing');
});

// The link to the Sentinel node can drop (the node restarts, or hangs up on a quiet peer).
// The pool gives no work while it has no node, dials again by itself, and follows on.
test('a pool whose Sentinel node hangs up dials again and follows on', async () => {
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 3; i++) up.mine();
  const live = await poolOn(up, clock, { redialMs: 50 });
  await settled(() => live.ready(), 'pool behind its node');
  const before = up.node.tip.id.toString('hex');

  // Dialling is held off while the link is down, so that the gap can be looked at.
  const { connect } = live.peers;
  let hold = true;
  live.peers.connect = (...args) => (hold ? Promise.resolve(null) : connect.apply(live.peers, args));
  for (const p of up.peers.list()) up.peers.disconnect(p.key);
  await settled(() => live.peers.list().length === 0, 'the link down');
  assert.equal(live.ready(), false);
  assert.deepEqual(await login(live.port), { ok: false, reason: 'pool_syncing' });
  // The node moves on while the pool is away.
  up.mine();
  up.mine();

  hold = false;
  await settled(() => live.peers.list().length === 1, 'the link up again');
  await settled(() => live.node.height === up.node.height, 'pool at its node\'s height again');
  assert.equal(live.ready(), true);
  const job = await login(live.port, 'rig-b');
  assert.equal(job.ok, true, job.reason);
  assert.equal(job.job.prev, up.node.tip.id.toString('hex'));
  assert.notEqual(job.job.prev, before);
});

// A branch of the pool's own height can hold more work than the pool's. Height alone would
// read that as caught up, and the pool would go on giving work on a tip its node has left.
test('a pool whose Sentinel node tells of more work at the same height gives no job', async () => {
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 3; i++) up.mine();
  const live = await poolOn(up, clock);
  await settled(() => live.ready(), 'pool behind its node');
  const list = live.peers.list.bind(live.peers);
  const told = (work, higher = 0) => { live.peers.list = () => list().map((p) => ({ ...p, height: live.node.height + higher, work })); };
  const { HOLD_BLOCKS } = await import('../src/shear_boot.js');
  assert.equal(HOLD_BLOCKS, 3);
  try {
    // A node far ahead: the pool is catching up, and a login is told so at once.
    told(live.node.work + 9n, HOLD_BLOCKS + 1);
    assert.equal(live.ready(), false);
    assert.deepEqual(await login(live.port), { ok: false, reason: 'pool_syncing' });
    // Just behind its linked node (more work at its own height, or a few blocks): no job, and
    // the login is held for the job that follows instead of being hung up on (shear_login.js).
    for (const higher of [0, HOLD_BLOCKS]) {
      told(live.node.work + 1n, higher);
      assert.equal(live.ready(), false);
      let answer = null;
      const waiting = login(live.port).then((a) => { answer = a; });
      await settled(() => live.held === 1, 'the login held');
      await new Promise((r) => setTimeout(r, 300));
      assert.equal(answer, null, 'no job while its node tells of more work');
      told(live.node.work);
      await waiting;
      assert.deepEqual([answer.ok, answer.job.prev, live.held], [true, live.node.tip.id.toString('hex'), 0]);
    }
    // The same work, or less, at that height: the pool is not behind.
    told(live.node.work);
    assert.equal(live.ready(), true);
    told(live.node.work - 1n);
    assert.equal(live.ready(), true);
    assert.equal((await login(live.port, 'rig-b')).ok, true);
  } finally {
    live.peers.list = list;
  }
});
