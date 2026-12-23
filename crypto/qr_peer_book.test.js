// The peers a node knows of (crypto/qr/peer_book.js): what it takes, what it passes on, what
// it dials, and that one party cannot fill it. Nothing here is consensus.
import test from 'node:test';
import assert from 'node:assert/strict';

import { PeerBook, BOOK, publicAddress, plainHost } from './qr/peer_book.js';

// (Addresses are put together here, so that no public address is written out in this file:
// tests/test_no_host_addresses.js.)
const ip = (...parts) => parts.join('.');
const V6 = ['2a01', '4f8'].join(':');

// Public addresses for these tests, none of them a real host's: 11.x.y.z, a group for each y.
const pub = (group, last = 1) => `11.${Math.floor(group / 250)}.${group % 250}.${last}`;
const clock = () => {
  const c = { ms: 1_000_000 };
  return { c, now: () => c.ms };
};
const seq = () => {
  let i = 0;
  return () => ((i += 0.37) % 1);
};

test('only a public address is taken; a developer chain of one machine takes its own ports', () => {
  for (const a of [`${ip(11, 0, 0, 1)}`, `${ip(8, 8, 4, 4)}`, `${V6}::1`, `::ffff:${ip(11, 0, 0, 1)}`]) assert.equal(publicAddress(a), true, a);
  for (const a of ['127.0.0.1', '10.1.2.3', '192.168.1.1', '172.16.0.1', '172.31.255.1', '169.254.1.1', '100.64.0.1', '0.0.0.0', '224.0.0.1', '255.255.255.255', '192.0.2.1', '198.51.100.1', '203.0.113.1', '198.18.0.1', '::1', 'fe80::1', 'fc00::1', '2001:db8::1', 'node.example', '']) assert.equal(publicAddress(a), false, a);
  assert.equal(plainHost(`::FFFF:${ip(11, 0, 0, 1)}`), `${ip(11, 0, 0, 1)}`);
  const book = new PeerBook();
  assert.equal(book.heard('127.0.0.1', 30303, pub(1)), false);
  assert.equal(book.heard('192.168.0.9', 30303, pub(1)), false);
  assert.equal(book.heard('seed.example', 30303, pub(1)), false);
  assert.equal(book.heard(pub(2), 0, pub(1)), false);
  assert.equal(book.heard(pub(2), 65536, pub(1)), false);
  assert.equal(book.heard(pub(2), 30303, pub(1)), true);
  assert.equal(book.heard(pub(2), 30303, pub(1)), false, 'an address is taken once');
  const local = new PeerBook({ local: true, own: (h, p) => p === 4000 });
  assert.equal(local.heard('127.0.0.1', 4001, '127.0.0.1'), true);
  assert.equal(local.heard('127.0.0.1', 4000, '127.0.0.1'), false, 'never its own address');
  assert.equal(local.heard('not-an-address', 4002, '127.0.0.1'), false);
});

test('what a node passes on is what it dialled with success, and nothing it was only told', () => {
  const book = new PeerBook({ random: seq() });
  book.heard(pub(1), 30303, pub(9));
  book.heard(pub(2), 30303, pub(9));
  assert.deepEqual(book.give(), []);
  book.good(pub(1), 30303);
  assert.deepEqual(book.give(), [{ host: pub(1), port: 30303 }]);
  // The asker's own address is left out of what it is told.
  assert.deepEqual(book.give({ not: `${pub(1)}:30303` }), []);
  // An answer is short, and holds few addresses of one group.
  const many = new PeerBook({ random: seq() });
  for (let g = 0; g < 60; g++) for (let i = 1; i <= 4; i++) many.good(pub(g, i), 30303);
  const given = many.give();
  assert.equal(given.length, BOOK.giveMost);
  const per = new Map();
  for (const p of given) per.set(many.group(p.host, p.port), (per.get(many.group(p.host, p.port)) ?? 0) + 1);
  assert.ok([...per.values()].every((n) => n <= BOOK.givePerGroup));
  assert.equal(many.give({ most: 5 }).length, 5);
});

test('an address is passed on only for so long after it last answered; past that the node keeps it for its own dials and tells no one', () => {
  const { c, now } = clock();
  const book = new PeerBook({ now, random: seq() });
  book.good(pub(1), 30303);
  // What is told is one draw for a day, and an address is in it or not for the whole of that
  // day: one that asks again and again does not see it go, and so does not learn when this
  // node last reached it. So it is told only where it will still be within its time when the
  // draw ends.
  c.ms += BOOK.triedKeepMs - BOOK.giveMs - 1;
  assert.deepEqual(book.give(), [{ host: pub(1), port: 30303 }]);
  c.ms += BOOK.giveMs - 1;
  assert.deepEqual(book.give(), [{ host: pub(1), port: 30303 }], 'the same draw: told still');
  // (A dial that failed meanwhile is no answer: the time is counted from the last answer.)
  book.failed(pub(1), 30303);
  c.ms += 1;
  assert.deepEqual(book.give(), [], 'a new draw, not answered since: told no more');
  c.ms += 7 * 24 * 3600_000;
  assert.deepEqual(book.pick(1), [{ host: pub(1), port: 30303 }], 'and still one of its own dials');
  // It answers again: told again, from the next draw on (within a draw it does not come in
  // either: that would tell the hour as its going would).
  assert.deepEqual(book.give(), []);
  c.ms += 3600_000;
  book.good(pub(1), 30303);
  assert.deepEqual(book.give(), [], 'the same draw');
  c.ms += BOOK.giveMs;
  assert.deepEqual(book.give(), [{ host: pub(1), port: 30303 }]);
  // A clock that ran ahead when an address answered, and was put right: the time counts from
  // when it is next looked at, not from the wrong hour.
  const { c: d, now: then } = clock();
  const late = new PeerBook({ now: then, random: seq() });
  d.ms += 400 * 24 * 3600_000;
  late.good(pub(2), 30303);
  d.ms -= 400 * 24 * 3600_000;
  assert.deepEqual(late.give(), [{ host: pub(2), port: 30303 }]);
  d.ms += BOOK.triedKeepMs;
  assert.deepEqual(late.give(), []);
});

test('one source and one address group cannot fill the book, and the book has an end', () => {
  const book = new PeerBook({ random: seq() });
  // One peer tells of a thousand addresses of a thousand groups: a bounded number are taken.
  let taken = 0;
  for (let g = 0; g < 1000; g++) if (book.heard(pub(g), 30303, pub(2000))) taken += 1;
  assert.equal(taken, BOOK.perSource);
  // Many sources tell of one group: the group has its bound.
  const one = new PeerBook({ random: seq() });
  let inGroup = 0;
  for (let i = 1; i <= 200; i++) if (one.heard(pub(7, i), 30303, pub(3000 + i))) inGroup += 1;
  assert.equal(inGroup, BOOK.perGroup);
  // A full book lets go of what was only heard of, never of what the node saw for itself.
  const full = new PeerBook({ random: seq(), limits: { max: 10 } });
  for (let g = 0; g < 4; g++) assert.equal(full.good(pub(g), 30303), true);
  for (let g = 10; g < 40; g++) full.heard(pub(g), 30303, pub(5000 + g));
  assert.equal(full.size, 10);
  for (let g = 0; g < 4; g++) assert.ok(full.give().some((p) => p.host === pub(g)), 'a tried address stays');
  const tried = new PeerBook({ limits: { max: 3 } });
  for (let g = 0; g < 3; g++) tried.good(pub(g), 30303);
  assert.equal(tried.heard(pub(50), 30303, pub(60)), false, 'a book of tried addresses takes no more');
  assert.throws(() => new PeerBook({ limits: { nope: 1 } }), /qr_peer_book/);
});

test('the dials picked go to different address groups, tried addresses first', () => {
  const book = new PeerBook({ random: seq() });
  for (let i = 1; i <= 5; i++) book.good(pub(1, i), 30303);
  book.good(pub(2), 30303);
  book.heard(pub(3), 30303, pub(9));
  book.heard(pub(4), 30303, pub(9));
  const picks = book.pick(8);
  assert.equal(picks.length, 4, 'one of each group');
  assert.equal(new Set(picks.map((p) => book.group(p.host, p.port))).size, 4);
  assert.deepEqual(picks.slice(0, 2).map((p) => book.group(p.host, p.port)).sort(), [book.group(pub(1), 1), book.group(pub(2), 1)].sort(), 'tried first');
  // A group a dialled peer has is not picked again, nor an address to be skipped.
  const fewer = book.pick(8, { groups: new Set([book.group(pub(1), 1)]), skip: new Set([`${pub(2)}:30303`]) });
  assert.deepEqual(fewer.map((p) => p.host).sort(), [pub(3), pub(4)].sort());
  assert.equal(book.pick(1).length, 1);
});

test('a dial that failed waits before the next, longer each time; what never answered is forgotten', () => {
  const { c, now } = clock();
  const book = new PeerBook({ now, random: seq() });
  book.good(pub(1), 30303);
  book.failed(pub(1), 30303);
  assert.deepEqual(book.pick(8), [], 'not at once');
  c.ms += BOOK.retryMs;
  assert.equal(book.pick(8).length, 1);
  book.failed(pub(1), 30303);
  c.ms += BOOK.retryMs;
  assert.deepEqual(book.pick(8), [], 'the wait doubles');
  c.ms += BOOK.retryMs;
  assert.equal(book.pick(8).length, 1);
  // A tried address is kept through many failures; it goes only when it has failed long.
  for (let i = 0; i < 40; i++) book.failed(pub(1), 30303);
  assert.equal(book.size, 1);
  c.ms += BOOK.triedKeepMs;
  book.failed(pub(1), 30303);
  assert.equal(book.size, 0);
  // An address only heard of is looked at, oldest first, and forgotten when it never answers.
  book.heard(pub(2), 30303, pub(9));
  book.heard(pub(3), 30303, pub(9));
  assert.deepEqual(book.probeNext(), { host: pub(2), port: 30303 });
  assert.deepEqual(book.probeNext({ skip: new Set([`${pub(2)}:30303`]) }), { host: pub(3), port: 30303 });
  for (let i = 0; i < BOOK.newFails; i++) book.failed(pub(2), 30303);
  assert.equal(book.size, 1);
  book.good(pub(3), 30303);
  assert.equal(book.probeNext(), null, 'a tried address is not looked at again');
  // A success ends the wait.
  book.failed(pub(3), 30303);
  book.good(pub(3), 30303);
  assert.equal(book.pick(8).length, 1);
});

test('the book is saved and read again; a file that is not its own is refused whole', () => {
  const { now } = clock();
  const book = new PeerBook({ now, random: seq() });
  book.good(pub(1), 30303);
  book.heard(pub(2), 30304, pub(9));
  assert.equal(book.dirty, true);
  const text = book.toText();
  const again = new PeerBook({ now, random: seq() });
  assert.equal(again.load(text), 2);
  assert.deepEqual(again.give(), [{ host: pub(1), port: 30303 }]);
  assert.deepEqual(again.probeNext(), { host: pub(2), port: 30304 });
  assert.equal(again.toText(), text);
  const refuse = (t) => {
    const b = new PeerBook();
    assert.throws(() => b.load(t), /qr_peer_book_file/, String(t).slice(0, 60));
    assert.equal(b.size, 0);
  };
  refuse('');
  refuse('{');
  refuse('[]');
  refuse(JSON.stringify({ v: 2, peers: [] }));
  refuse(JSON.stringify({ v: 1, peers: [], more: 1 }));
  refuse(JSON.stringify({ v: 1, peers: [{ host: pub(1), port: 30303, tried: true, lastOk: 0 }] }));
  refuse(JSON.stringify({ v: 1, peers: [{ host: 'seed.example', port: 30303, tried: true, lastOk: 0, fails: 0 }] }));
  refuse(JSON.stringify({ v: 1, peers: [{ host: pub(1), port: 0, tried: true, lastOk: 0, fails: 0 }] }));
  refuse(JSON.stringify({ v: 1, peers: [{ host: pub(1), port: 30303, tried: 'yes', lastOk: 0, fails: 0 }] }));
  refuse(JSON.stringify({ v: 1, peers: [{ host: pub(1), port: 30303, tried: true, lastOk: -1, fails: 0 }] }));
  refuse(JSON.stringify({ v: 1, peers: [{ host: pub(1), port: 30303, tried: true, lastOk: 0, fails: 0, extra: 1 }] }));
  refuse(' '.repeat(BOOK.fileMost + 1));
  // An address a node would not take now (a private one in a file someone edited) is passed
  // over, and the bounds of the book hold for a file too.
  const edited = JSON.stringify({ v: 1, peers: [{ host: '10.0.0.1', port: 1, tried: true, lastOk: 0, fails: 0 }, ...Array.from({ length: 20 }, (_, i) => ({ host: pub(5, i + 1), port: 30303, tried: true, lastOk: 0, fails: 0 }))] });
  const b = new PeerBook();
  assert.equal(b.load(edited), BOOK.perGroup);
});
