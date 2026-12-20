// A dropped socket must not hold the node off. Only a node that served false
// data is held off. The wait in use for a socket that stops taking bytes is
// ten minutes (sendStallMs). Idle and the ping are shortened here, on the
// test clock, the same way the quiet-peer test shortens them.
import test, { after } from 'node:test';
import assert from 'node:assert/strict';
import { PEER_MSG as T } from './qr/peer.js';
import { newClock, closePeers, peerNode as node, rogue, settled, peerTime, timeTo } from './qr_dev/peer_kit.js';

after(closePeers);

test('a dropped socket does not hold the node off', async () => {
  const time = peerTime();
  const n = await node(newClock(), { time, limits: { idleMs: 600, pingMs: 200, sendStallMs: 600_000 } });
  const gone = await rogue(n);
  gone.socket.destroy();
  await settled(() => !n.peers.list().some((p) => p.key === gone.key), 'a destroyed socket frees the place');

  const r = await rogue(n);
  const mine = [...n.peers.peers].find((p) => p.key === r.key);
  assert.ok(mine, 'the peer is on the node');
  mine.socket.cork();
  r.socket.pause();
  r.send({ t: T.getHeaders, locator: [{ height: 0, id: n.node.genesis.id }] });
  await settled(() => mine.link.queued > 0, 'the node still has bytes for that socket');
  await timeTo(time, time.ms + 600 + 200 + 50);
  assert.equal(
    n.peers.list().some((p) => p.key === r.key),
    false,
    'a dropped socket still holds the node off',
  );
});

test('only a node that served false data is held off', async () => {
  const n = await node(newClock(), { limits: { maxFrame: 8192 } });
  const bad = await rogue(n);
  bad.hello();
  await settled(() => bad.closed !== null, 'hung up on');
  assert.deepEqual(n.faults(), ['hello_twice']);
  // greet stays off so the port of the node that just lied is the one named,
  // not the port of this new socket (rogue sends `hello` only when greet is on).
  const again = await rogue(n, { greet: false });
  again.hello({ port: bad.port });
  await settled(
    () => again.closed !== null || n.peers.list().some((p) => p.key === bad.key),
    'the next hello is judged',
  );
  assert.equal(
    n.peers.list().some((p) => p.key === bad.key),
    false,
    'false data holds that node off',
  );
  const other = await rogue(n);
  assert.equal(other.closed, null, 'another node is not held off');
});
