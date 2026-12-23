// The bounds of the book of peers (crypto/qr/peer_book.js) against one party: one site's IPv6
// addresses are one group, what one source told stays bounded when it answers, addresses only
// told of do not keep out one the node saw for itself, and what a node tells of its book is
// the same few addresses to every asker for a day.
import test from 'node:test';
import assert from 'node:assert/strict';

import { PeerBook, BOOK, plainHost } from './qr/peer_book.js';

// (Addresses are put together here, so that no public address is written out in this file:
// tests/test_no_host_addresses.js.)
const V6 = ['2a01', '4f8'].join(':');
const pub = (group, last = 1) => `11.${Math.floor(group / 250)}.${group % 250}.${last}`;
const seq = () => {
  let i = 0;
  return () => ((i += 0.37) % 1);
};
const clock = () => {
  const c = { ms: 1_000_000_000 };
  return { c, now: () => c.ms };
};

test('an IPv6 address is kept in one written form, and the addresses of one site are one group', () => {
  assert.equal(plainHost(`${V6}::1`), `${V6}:0:0:0:0:0:1`);
  assert.equal(plainHost(`${V6}:0:0:0:0:0:1`.toUpperCase()), `${V6}:0:0:0:0:0:1`);
  const book = new PeerBook({ random: seq() });
  assert.equal(book.group(`${V6}:aa:1::1`, 30303), book.group(`${V6}:aa:ffff::9`, 30303), 'one /48');
  assert.equal(book.group(`${V6}:aa:1::1`, 30303), book.group(`${V6}:bb:2::1`, 30303), 'and one /32');
  // One party with one /48: a thousand /64s, each answering when it is dialled.
  for (let i = 0; i < 1000; i++) {
    const a = `${V6}:aa:${i.toString(16)}::1`;
    book.heard(a, 30303, pub(2000));
    book.good(a, 30303);
  }
  assert.ok(book.size <= BOOK.perGroup, `${book.size} of one site in the book`);
  assert.equal(book.pick(8).length, 1, 'and one dial goes there');
  // The short and the long form are one entry.
  const one = new PeerBook({ random: seq() });
  assert.equal(one.good(`${V6}::1`, 30303), true);
  assert.equal(one.heard(`${V6}:0:0:0:0:0:1`, 30303, pub(1)), false);
  assert.equal(one.size, 1);
});

test('what one source told stays bounded when each address answers', () => {
  const book = new PeerBook({ random: seq() });
  // (A node dials what is in its book: an address that was not taken is never dialled.)
  for (let g = 0; g < 600; g++) if (book.heard(pub(g), 30303, pub(2000))) book.good(pub(g), 30303);
  assert.ok(book.size <= BOOK.perSource, `${book.size} from one source`);
  // Another source is taken still.
  assert.equal(book.heard(pub(700), 30303, pub(2001)), true);
});

test('addresses only told of do not keep out one of their group that the node dialled itself', () => {
  const book = new PeerBook({ random: seq() });
  for (let i = 1; i <= BOOK.perGroup; i++) assert.equal(book.heard(pub(7, i), 30303, pub(3000 + i)), true);
  assert.equal(book.good(pub(7, 200), 30303), true, 'the one seen is taken');
  assert.equal(book.size, BOOK.perGroup, 'in the place of one only told of');
  assert.deepEqual(book.give(), [{ host: pub(7, 200), port: 30303 }]);
  // A group of addresses the node saw for itself takes no more.
  const full = new PeerBook({ random: seq() });
  for (let i = 1; i <= BOOK.perGroup; i++) assert.equal(full.good(pub(7, i), 30303), true);
  assert.equal(full.good(pub(7, 200), 30303), false);
});

test('every asker is told the same few addresses for a day; on a public network only those on the network\'s port', () => {
  const { c, now } = clock();
  const book = new PeerBook({ now, random: seq() });
  for (let g = 0; g < 200; g++) book.good(pub(g), 30303);
  const first = book.give();
  assert.equal(first.length, BOOK.giveMost);
  for (let i = 0; i < 20; i++) assert.deepEqual(book.give(), first, 'asked again: the same');
  // An asker's own address is left out, and the rest is the same list.
  const own = `${first[3].host}:${first[3].port}`;
  const without = book.give({ not: own });
  assert.equal(without.some((p) => `${p.host}:${p.port}` === own), false);
  assert.ok(without.filter((p) => first.some((q) => q.host === p.host)).length >= BOOK.giveMost - 1);
  // A day on, it is another draw.
  c.ms += BOOK.giveMs + 1;
  assert.notDeepEqual(book.give(), first);
  // The network's own port.
  const net = new PeerBook({ now, random: seq(), tellPort: 30303 });
  net.good(pub(1), 30303);
  net.good(pub(2), 40000);
  assert.deepEqual(net.give(), [{ host: pub(1), port: 30303 }]);
  assert.equal(net.pick(8).length, 2, 'it is dialled all the same');
  // A developer chain of one machine has its nodes on many ports: all are told.
  const local = new PeerBook({ now, random: seq(), local: true, tellPort: 30303 });
  local.good('127.0.0.1', 40001);
  assert.equal(local.give().length, 1);
});

test('a peer that stays up is not forgotten for an outage of the node\'s own line; a time ahead of the clock is not kept', () => {
  const { c, now } = clock();
  const book = new PeerBook({ now, random: seq() });
  book.good(pub(1), 30303);
  // Up on one link for longer than a tried address is kept after its last answer.
  c.ms += BOOK.triedKeepMs + 1000;
  book.seen(pub(1), 30303);
  for (let i = 0; i < BOOK.triedFails + 2; i++) {
    c.ms += 60_000;
    book.failed(pub(1), 30303);
  }
  assert.equal(book.size, 1, 'kept');
  // A saved time that has not come yet is read as now.
  const text = JSON.stringify({ v: 1, peers: [{ host: pub(2), port: 30303, tried: true, lastOk: c.ms + 10 ** 12, fails: 0 }] });
  const read = new PeerBook({ now, random: seq() });
  assert.equal(read.load(text), 1);
  assert.equal(JSON.parse(read.toText()).peers[0].lastOk, c.ms);
});

test('one address, or one site, cannot hold a group shut: an address has one entry, a site two, and a node that names itself takes the place of one only told of', () => {
  // One address on eight ports is one entry; the rest of its /24 is taken still.
  const book = new PeerBook({ random: seq(), tellPort: 30303 });
  for (let port = 40001; port <= 40008; port++) book.good(pub(7, 1), port);
  assert.equal(book.size, 1);
  assert.equal(book.heard(pub(7, 2), 30303, pub(900)), true);
  assert.equal(book.good(pub(7, 3), 30303), true);
  // The network's own port is the entry kept for an address.
  assert.equal(book.good(pub(7, 1), 30303), true);
  assert.deepEqual(book.give().filter((p) => p.host === pub(7, 1)), [{ host: pub(7, 1), port: 30303 }]);
  assert.equal(book.good(pub(7, 1), 40009), false);
  // Eight addresses of one site (an IPv6 /48): two are kept, and another site of the /32 is taken.
  const six = new PeerBook({ random: seq() });
  for (let i = 1; i <= 8; i++) six.good(`${V6}:aa:${i}::1`, 30303);
  assert.equal(six.size, 2);
  assert.equal(six.good(`${V6}:bb:1::1`, 30303), true);
  assert.equal(six.heard(`${V6}:cc:1::1`, 30303, pub(901)), true);
  // A group full of addresses only told of: a node of it that names itself is taken in the
  // place of one of them, whatever its teller's source has put in already.
  const told = new PeerBook({ random: seq() });
  for (let i = 1; i <= BOOK.perGroup; i++) told.heard(pub(9, i), 30303, pub(3000 + i));
  assert.equal(told.heard(pub(9, 100), 30303, pub(3100)), false, 'one more that is only told of is not');
  assert.equal(told.heard(pub(9, 200), 30303, pub(9, 200)), true, 'one that names itself is');
  assert.equal(told.size, BOOK.perGroup);
});

test('the source of an entry is saved with it: a restart does not give one source its bound again', () => {
  const book = new PeerBook({ random: seq() });
  for (let g = 0; g < BOOK.perSource; g++) if (book.heard(pub(g), 30303, pub(2000))) book.good(pub(g), 30303);
  assert.equal(book.size, BOOK.perSource);
  const again = new PeerBook({ random: seq() });
  assert.equal(again.load(book.toText()), BOOK.perSource);
  assert.equal(again.heard(pub(700), 30303, pub(2000)), false, 'the same source is still full');
  assert.equal(again.heard(pub(701), 30303, pub(2001)), true);
});

test('an address or a site that is only told of does not keep out the node that is there', () => {
  // A false port told for an address (on a network with no port of its own; where there is
  // one, no port but that is taken from another's telling): the node at the address names
  // itself and is taken; the false entry is gone.
  assert.equal(new PeerBook({ random: seq(), tellPort: 30303 }).heard(pub(5, 1), 40001, pub(800)), false);
  const book = new PeerBook({ random: seq() });
  assert.equal(book.heard(pub(5, 1), 40001, pub(800)), true);
  assert.equal(book.heard(pub(5, 1), 40002, pub(801)), false, 'one entry an address for what is only told');
  assert.equal(book.heard(pub(5, 1), 30303, pub(5, 1)), true, 'the node names itself');
  assert.equal(book.good(pub(5, 1), 30303), true);
  assert.deepEqual(JSON.parse(book.toText()).peers.map((p) => p.port), [30303]);
  // A node that moved to the network's port: books that hold its old port take the new one.
  const moved = new PeerBook({ random: seq(), tellPort: 30303 });
  moved.good(pub(6, 1), 40001);
  assert.equal(moved.heard(pub(6, 1), 30303, pub(6, 1)), true);
  assert.equal(moved.heard(pub(6, 1), 40002, pub(6, 1)), false, 'only on the network\'s port');
  assert.equal(moved.good(pub(6, 1), 30303), true);
  assert.deepEqual(JSON.parse(moved.toText()).peers.map((p) => p.port), [30303]);
  // A site (an IPv6 /48) with two told entries: a third told is not taken, a node of the site
  // that names itself takes the place of one.
  const six = new PeerBook({ random: seq() });
  assert.equal(six.heard(`${V6}:aa:1::1`, 30303, pub(810)), true);
  assert.equal(six.heard(`${V6}:aa:2::1`, 30303, pub(811)), true);
  assert.equal(six.heard(`${V6}:aa:3::1`, 30303, pub(812)), false);
  assert.equal(six.heard(`${V6}:aa:4::1`, 30303, `${V6}:aa:4::1`), true);
  assert.equal(six.size, 2);
  // What is loaded is held to the same: one entry an address, two a site.
  const entry = (host, port) => ({ host, port, tried: true, lastOk: 1, fails: 0, source: null });
  const text = JSON.stringify({ ...JSON.parse(six.toText()), peers: [entry(pub(8, 1), 40001), entry(pub(8, 1), 40002), entry(`${V6}:bb:1:0:0:0:1`, 30303), entry(`${V6}:bb:2:0:0:0:1`, 30303), entry(`${V6}:bb:3:0:0:0:1`, 30303)] });
  const loaded = new PeerBook({ random: seq() });
  assert.equal(loaded.load(text), 3);
});

test('a node that names itself: no source\'s bound is its bound, and it does not put out another that named itself', () => {
  const book = new PeerBook({ random: seq() });
  // One source has told its fill. Its own address, named by itself, is taken still.
  for (let g = 0; g < BOOK.perSource; g++) assert.equal(book.heard(pub(g), 30303, pub(2000)), true);
  assert.equal(book.heard(pub(600), 30303, pub(2000)), false);
  assert.equal(book.heard(pub(2000), 30303, pub(2000)), true);
  // A group full of nodes that named themselves: one more does not take the place of any.
  const selves = new PeerBook({ random: seq() });
  for (let i = 1; i <= BOOK.perGroup; i++) assert.equal(selves.heard(pub(9, i), 30303, pub(9, i)), true);
  assert.equal(selves.heard(pub(9, 100), 30303, pub(9, 100)), false);
  assert.equal(selves.size, BOOK.perGroup);
});

test('a node that names itself never puts out an address this node saw for itself', () => {
  // A group full of addresses this node dialled.
  const book = new PeerBook({ random: seq() });
  for (let i = 1; i <= BOOK.perGroup; i++) assert.equal(book.good(pub(4, i), 30303), true);
  assert.equal(book.heard(pub(4, 100), 30303, pub(4, 100)), false);
  assert.equal(JSON.parse(book.toText()).peers.filter((p) => p.tried).length, BOOK.perGroup);
  // A site with two it dialled; and a site with two that named themselves.
  const six = new PeerBook({ random: seq() });
  six.good(`${V6}:aa:1::1`, 30303);
  six.good(`${V6}:aa:2::1`, 30303);
  assert.equal(six.heard(`${V6}:aa:3::1`, 30303, `${V6}:aa:3::1`), false);
  assert.equal(six.heard(`${V6}:ab:1::1`, 30303, `${V6}:ab:1::1`), true);
  assert.equal(six.heard(`${V6}:ab:2::1`, 30303, `${V6}:ab:2::1`), true);
  assert.equal(six.heard(`${V6}:ab:3::1`, 30303, `${V6}:ab:3::1`), false);
  assert.equal(JSON.parse(six.toText()).peers.filter((p) => p.tried).length, 2);
  assert.equal(six.size, 4);
});

test('a peer dialled by a long name tells of addresses: the book it leaves is read again at the next start', () => {
  const name = `${'a'.repeat(60)}.${'b'.repeat(60)}.${'c'.repeat(60)}.example`;
  const book = new PeerBook({ random: seq() });
  for (let g = 0; g < BOOK.perSource; g++) assert.equal(book.heard(pub(g), 30303, name), true);
  assert.equal(book.heard(pub(900), 30303, name), false, 'a name is a source as an address is');
  const again = new PeerBook({ random: seq() });
  assert.equal(again.load(book.toText()), BOOK.perSource);
  assert.equal(again.heard(pub(901), 30303, name.toUpperCase()), false, 'and still full after a restart, however the name is written');
  // A source no name could be is not a file of this program.
  const text = JSON.stringify({ v: 1, peers: [{ host: pub(1), port: 30303, tried: true, lastOk: 0, fails: 0, source: 'x'.repeat(300) }] });
  assert.throws(() => new PeerBook({ random: seq() }).load(text), /qr_peer_book_file/);
});

test('a clock that was set back does not leave an address that failed waiting for the time to come round again', () => {
  const { c, now } = clock();
  const book = new PeerBook({ now, random: seq() });
  book.good(pub(1), 30303);
  book.failed(pub(1), 30303);
  assert.deepEqual(book.pick(1), [], 'its wait after a failure');
  c.ms -= 3600_000;
  assert.deepEqual(book.pick(1), [{ host: pub(1), port: 30303 }]);
  assert.deepEqual(book.probeNext(), null, 'a tried address is not looked at');
  book.heard(pub(2), 30303, pub(9));
  book.failed(pub(2), 30303);
  c.ms -= 3600_000;
  assert.deepEqual(book.probeNext(), { host: pub(2), port: 30303 });
});

test('on a public network an address another peer tells of is taken on the network\'s port only; a node that names itself, on the port it names', () => {
  const book = new PeerBook({ random: seq(), tellPort: 30303 });
  assert.equal(book.heard(pub(1), 22, pub(9)), false, 'no peer makes this node dial a port of its choosing');
  assert.equal(book.heard(pub(1), 30303, pub(9)), true);
  assert.equal(book.heard(pub(2), 40000, pub(2)), true, 'a node that names itself');
  // A developer chain of one machine: every node is another port.
  const local = new PeerBook({ random: seq(), local: true, tellPort: 30303 });
  assert.equal(local.heard('127.0.0.1', 40000, '127.0.0.2'), true);
  // A network with no port of its own: any.
  assert.equal(new PeerBook({ random: seq() }).heard(pub(1), 22, pub(9)), true);
});

test('a dial that came to nothing while the line may be down is a wait of a minute, whatever the address failed before; a failure or an answer after it is itself again', () => {
  const { c, now } = clock();
  const book = new PeerBook({ now, random: seq() });
  book.good(pub(1), 30303);
  for (let i = 0; i < 10; i++) {
    c.ms += BOOK.retryMaxMs;
    book.failed(pub(1), 30303);
  }
  c.ms += BOOK.retryMaxMs;
  assert.equal(book.pick(8).length, 1, 'due after its longest wait');
  book.missed(pub(1), 30303);
  assert.deepEqual(book.pick(8), [], 'not at once');
  c.ms += BOOK.retryMs;
  assert.equal(book.pick(8).length, 1, 'a minute on, not hours');
  // Counted again: its own wait again.
  book.failed(pub(1), 30303);
  c.ms += BOOK.retryMs;
  assert.deepEqual(book.pick(8), []);
  // An answer: due at once, with nothing left of the miss.
  book.missed(pub(1), 30303);
  book.good(pub(1), 30303);
  assert.equal(book.pick(8).length, 1);
  book.missed(pub(1), 30303);
  book.seen(pub(1), 30303);
  assert.equal(book.pick(8).length, 1);
  assert.equal(JSON.parse(book.toText()).peers[0].missed, undefined, 'a miss is not saved');
});
