// Who may take a node's places (crypto/qr/peer.js, C-853 item 10). A node keeps places for the
// peers it dials itself, lets one address group take only so many of the others, lets one
// address hold only so many sockets that have not greeted, and makes room for a newcomer by
// closing the oldest socket that has not greeted. (Every address of 127/8 is this machine:
// the sockets here come from several of them.)
import test from 'node:test';
import assert from 'node:assert/strict';

import { pause, settled, newClock, closePeers, peerNode, rogue, knock } from './qr_dev/peer_kit.js';

test.after(closePeers);

const gone = (k, what) => settled(() => k.closed, what, 5000);
// A peer that greets, once the node has taken its greeting.
async function comes(h, from) {
  const before = h.peers.list().length;
  const r = await rogue(h, { from });
  await settled(() => h.peers.list().length === before + 1, 'greeting taken');
  return r;
}
const refusals = (x) => x.events.filter((e) => e.type === 'refused').map((e) => e.reason);

test('one address group takes only so many of a node\'s places', async () => {
  const h = await peerNode(newClock(), { limits: { inboundPerGroup: 2 } });
  const first = await comes(h, '127.0.1.1');
  await comes(h, '127.0.1.2');
  // A third from the group, greeted or not, is turned away; one from another group is not.
  await gone(knock(h, '127.0.1.3'), 'turned away');
  const other = await comes(h, '127.0.2.3');
  assert.deepEqual([h.peers.list().length, refusals(h), other.closed], [3, ['group'], null]);
  // A socket that has not greeted counts for its group too.
  const quiet = knock(h, '127.0.2.4');
  await pause(50);
  await gone(knock(h, '127.0.2.5'), 'turned away');
  assert.deepEqual([quiet.closed, refusals(h)], [false, ['group', 'group']]);
  // A place given up is free again.
  first.socket.destroy();
  await settled(() => h.peers.list().length === 2, 'one left');
  const again = await comes(h, '127.0.1.3');
  assert.deepEqual([h.peers.list().length, again.closed, h.faults()], [3, null, []]);
  // The peers a node dials are its own choice, and are not counted: with two of a group
  // dialled, two of that group may still come.
  await rogue(h, { listen: true });
  await rogue(h, { listen: true });
  await comes(h, '127.0.0.2');
  await comes(h, '127.0.0.3');
  await gone(knock(h, '127.0.0.4'), 'turned away');
  assert.deepEqual([h.peers.list().length, refusals(h).length, h.faults()], [7, 3, []]);
});

test('one address holds only so many sockets that have not greeted', async () => {
  const h = await peerNode(newClock(), { limits: { unopenedPerHost: 2, inboundPerGroup: 6 } });
  const quiet = [knock(h, '127.0.3.1'), knock(h, '127.0.3.1')];
  await pause(50);
  await gone(knock(h, '127.0.3.1'), 'turned away');
  // Another address of the same group has its own count.
  const near = knock(h, '127.0.3.2');
  // A peer that greeted is not counted here.
  await comes(h, '127.0.3.2');
  const more = knock(h, '127.0.3.2');
  await pause(50);
  await gone(knock(h, '127.0.3.2'), 'turned away');
  assert.deepEqual([...quiet, near, more].map((k) => k.closed), [false, false, false, false]);
  assert.deepEqual([refusals(h), h.peers.list().length, h.faults()], [['unopened', 'unopened'], 1, []]);
});

test('places are kept for the peers a node dials, and the oldest socket that has not greeted makes room for a newcomer', async () => {
  // Six places, two of them kept for dials: four for peers that come.
  const h = await peerNode(newClock(), { limits: { maxPeers: 6, outboundReserve: 2 } });
  const greeted = [await comes(h, '127.0.5.1'), await comes(h, '127.0.6.1')];
  const quiet = [knock(h, '127.0.7.1'), knock(h, '127.0.8.1')];
  await pause(50);
  // A fifth: the oldest that has not greeted goes, the newcomer stays.
  quiet.push(knock(h, '127.0.9.1'));
  await gone(quiet[0], 'made room');
  await pause(50);
  assert.deepEqual([quiet.map((k) => k.closed), refusals(h)], [[true, false, false], []]);
  // Two that greet take the places of the two that did not.
  greeted.push(await comes(h, '127.0.10.1'), await comes(h, '127.0.11.1'));
  await gone(quiet[1], 'made room');
  await gone(quiet[2], 'made room');
  // All four have greeted: no one makes room, the newcomer is turned away.
  await gone(knock(h, '127.0.12.1'), 'turned away');
  assert.deepEqual([greeted.map((r) => r.closed), h.peers.list().length, refusals(h)], [[null, null, null, null], 4, ['full']]);
  // The node itself still dials: its two places, and no more.
  const dialled = [await rogue(h, { listen: true }), await rogue(h, { listen: true })];
  assert.equal(h.peers.list().filter((p) => p.outbound).length, 2);
  assert.equal(await h.peers.connect('127.0.0.1', dialled[0].port + 1), null);
  assert.deepEqual([h.peers.list().length, greeted.map((r) => r.closed), h.faults()], [6, [null, null, null, null], []]);
});
