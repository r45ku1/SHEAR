// The places a node keeps for its own peers (crypto/qr/peer.js). A node's settings may name
// addresses as its own peers: a pool that dials its Sentinel node has no peer port, so the
// node sees it as a connection that comes from an address and nothing more. For each name
// one place is kept that no other address can fill, so a crowd of strangers never shuts the
// node's own pool out. Nothing here is timed, and no address is ever held off.
// (Every address of 127/8 is this machine: the sockets here come from several of them.)
import test from 'node:test';
import assert from 'node:assert/strict';

import { QPeers } from './qr/peer.js';
import { pause, settled, newClock, closePeers, peerNode, rogue, knock } from './qr_dev/peer_kit.js';

test.after(closePeers);

const gone = (k, what) => settled(() => k.closed, what, 5000);
async function comes(h, from) {
  const before = h.peers.list().length;
  const r = await rogue(h, { from });
  await settled(() => h.peers.list().length === before + 1, 'greeting taken');
  return r;
}
const refusals = (x) => x.events.filter((e) => e.type === 'refused').map((e) => e.reason);
const OWN = '127.0.9.9';

test('strangers cannot fill the place kept for a named peer, and the named peer takes it', async () => {
  // Six places: two for dials, one kept for the named address, three for all others.
  const h = await peerNode(newClock(), { limits: { maxPeers: 6, outboundReserve: 2 }, ownPeers: [OWN] });
  const strangers = [await comes(h, '127.0.1.1'), await comes(h, '127.0.2.1'), await comes(h, '127.0.3.1')];
  await gone(knock(h, '127.0.4.1'), 'turned away');
  assert.deepEqual([h.peers.list().length, refusals(h)], [3, ['full']]);
  const mine = await comes(h, OWN);
  assert.deepEqual([h.peers.list().length, mine.closed, strangers.map((r) => r.closed)], [4, null, [null, null, null]]);
  // One name keeps one place: a second connection from that address is a stranger like any
  // other, and with the other places taken it is turned away.
  await gone(knock(h, OWN), 'turned away');
  assert.deepEqual([h.peers.list().length, refusals(h)], [4, ['full', 'full']]);
  // The node's own dials do not take the kept place either: with it free again, the node
  // dials its two and no more, and the named peer still comes in.
  mine.socket.destroy();
  await settled(() => h.peers.list().length === 3, 'the named peer has gone');
  const dialled = [await rogue(h, { listen: true }), await rogue(h, { listen: true })];
  assert.equal(await h.peers.connect('127.0.0.1', dialled[0].port + 1), null);
  const again = await comes(h, OWN);
  assert.deepEqual([h.peers.list().length, again.closed, h.faults()], [6, null, []]);
});

test('a named peer is not counted in its address group, and a socket of it that never greets gives the place up to one that comes after', async () => {
  const h = await peerNode(newClock(), { limits: { inboundPerGroup: 1 }, ownPeers: ['127.0.9.9'] });
  // The group of the named address is full of a stranger; the named peer comes all the same.
  await comes(h, '127.0.9.1');
  await gone(knock(h, '127.0.9.2'), 'turned away');
  const quiet = knock(h, OWN);
  await pause(50);
  assert.equal(quiet.closed, false);
  // The kept place is held by a socket that has not greeted: the next from that address
  // takes it over.
  const mine = await comes(h, OWN);
  await gone(quiet, 'made room');
  assert.deepEqual([h.peers.list().length, mine.closed, refusals(h), h.faults()], [2, null, ['group'], []]);
});

test('a node with no named peer keeps no place, and names that are not addresses are refused', async () => {
  const h = await peerNode(newClock(), { limits: { maxPeers: 6, outboundReserve: 2 } });
  for (const from of ['127.0.1.1', '127.0.2.1', '127.0.3.1', '127.0.4.1']) await comes(h, from);
  assert.equal(h.peers.list().length, 4);
  const node = h.node;
  for (const ownPeers of ['127.0.0.1', [''], ['pool.example'], ['127.0.0.1:30303'], [7], Array(25).fill('127.0.0.1')]) {
    assert.throws(() => new QPeers({ node, ownPeers }), /qr_peers/, JSON.stringify(ownPeers).slice(0, 40));
  }
});
