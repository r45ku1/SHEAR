// Shear Sentinel, the dialling rule at its edges (src/discovery.js): peers of the book never
// take the seeds' places, a dial or a look that was not made is not written down as failed,
// a named peer or the node's own address written another way is still that address, and a
// node that finds its own address forgets it.
import test from 'node:test';
import assert from 'node:assert/strict';

import { sentinelConfig, SentinelConfigError, USAGE } from '../src/config.js';
import { openDiscovery } from '../src/discovery.js';

// (Addresses are put together here, so that no public address is written out in this file:
// tests/test_no_host_addresses.js.)
const ip = (...parts) => parts.join('.');
const V6 = ['2a01', '4f8'].join(':');
const at = { platform: 'linux', env: {}, home: '/home/user' };
const mainnet = (argv = []) => sentinelConfig(['--datadir', '/d', ...argv], at);
const tick = () => new Promise((done) => { setImmediate(done); });
function files() {
  const f = { text: new Map(), writes: 0 };
  f.read = (p) => {
    if (!f.text.has(p)) throw new Error('ENOENT');
    return f.text.get(p);
  };
  f.write = (p, t) => {
    f.writes += 1;
    f.text.set(p, t);
  };
  return f;
}
function fakePeers({ up = [], answers = () => null, full = false } = {}) {
  const p = { dialled: [], probed: [], up, full, self: [] };
  // (Handed over once, as the peer layer does.)
  p.selves = () => p.self.splice(0);
  p.places = () => p.up;
  p.mayDial = (host, port) => !p.full && !p.up.some((x) => x.key === `${host}:${port}`);
  p.connect = (host, port) => {
    p.dialled.push(`${host}:${port}`);
    return Promise.resolve(answers(host, port) ? `${host}:${port}` : null);
  };
  p.probe = (host, port) => {
    p.probed.push(`${host}:${port}`);
    return Promise.resolve(Boolean(answers(host, port)));
  };
  return p;
}
const peerUp = (key, outbound = true, listens = null, addr = null) => ({ key, outbound, host: key.slice(0, key.lastIndexOf(':')), listens, addr });
const open = (config, more = {}) => {
  const f = files();
  const time = { ms: 1_000_000 };
  const d = openDiscovery({ config, seeds: [], now: () => time.ms, random: () => 0.5, read: f.read, write: f.write, ...more });
  return { d, time, f };
};

test('peers of the book never take the seeds\' places: with eight of them up, a seed that is not up is dialled still', async () => {
  const seeds = [{ host: '192.0.2.1', port: 30303 }, { host: '192.0.2.2', port: 30303 }];
  const { d } = open(mainnet(), { seeds });
  for (let g = 0; g < 12; g++) d.book.good(`11.1.${g}.1`, 30303);
  const p = fakePeers({ up: Array.from({ length: 8 }, (_, g) => peerUp(`11.1.${g}.1:30303`)) });
  d.start(p, 30303);
  d.dial(8);
  await tick();
  assert.deepEqual(p.dialled, ['192.0.2.1:30303', '192.0.2.2:30303'], 'the seeds, and no more of the book');
  // With a seed up, the other is dialled; with both up, nothing is.
  p.up.push(peerUp('192.0.2.1:30303'));
  p.dialled = [];
  d.dial(8);
  await tick();
  assert.deepEqual(p.dialled, ['192.0.2.2:30303']);
  p.up.push(peerUp('192.0.2.2:30303'));
  p.dialled = [];
  d.dial(8);
  await tick();
  assert.deepEqual(p.dialled, []);
  // Eight peers the operator named are peers enough, as before: the seeds are let be.
  const named = Array.from({ length: 8 }, (_, g) => `11.2.${g}.1:30303`);
  const own = open(mainnet(named.flatMap((k) => ['--peer', k])), { seeds });
  const q = fakePeers({ up: named.map((k) => peerUp(k)) });
  own.d.start(q, 30303);
  own.d.dial(8);
  await tick();
  assert.deepEqual(q.dialled, []);
});

test('a node with no place free dials and looks at nothing, and forgets nothing it was told of', async () => {
  const { d, time } = open(mainnet());
  d.hooks.heard([{ host: `${ip(11, 4, 4, 4)}`, port: 30303 }, { host: `${ip(11, 5, 5, 5)}`, port: 30303 }], `${ip(11, 9, 9, 9)}`);
  d.book.good(`${ip(11, 6, 6, 6)}`, 30303);
  const p = fakePeers({ full: true });
  d.start(p, 30303);
  for (let i = 0; i < 6; i++) {
    d.dial(8);
    await tick();
    time.ms += 10 * 60_000;
  }
  assert.deepEqual([p.dialled, p.probed], [[], []]);
  assert.equal(d.book.size, 3, 'all three are still in the book');
  // With room again they are looked at and dialled.
  p.full = false;
  d.dial(8);
  await tick();
  assert.ok(p.dialled.includes(`${ip(11, 6, 6, 6)}:30303`));
});

test('a named peer is never in the book and never told, however its address is written; nor is the node\'s own address', async () => {
  const short = `${V6}::1`;
  const long = `${V6}:0:0:0:0:0:1`;
  const { d } = open(mainnet(['--peer', `[${short}]:30303`, '--peer', 'node.example:30303']), { own: new Set([`${V6}::2`]) });
  const p = fakePeers({ answers: () => true });
  d.start(p, 30303);
  d.hooks.heard([{ host: long, port: 30303 }, { host: `${V6}:0:0:0:0:0:2`, port: 30303 }], `${ip(11, 9, 9, 9)}`);
  assert.equal(d.book.size, 0, 'neither the named peer nor the node itself');
  // Even put in the book by hand, it is not told.
  d.book.good(long, 30303);
  assert.deepEqual(d.hooks.give({ host: `${ip(11, 7, 7, 7)}`, port: 1 }), []);
  // A peer named by a name: while it is up the node knows its address, and that address is
  // the named peer's too.
  p.up = [peerUp(`${short}:30303`), peerUp('node.example:30303', true, null, `${ip(11, 8, 8, 8)}`)];
  d.dial(8);
  await tick();
  d.hooks.heard([{ host: `${ip(11, 8, 8, 8)}`, port: 30303 }], `${ip(11, 9, 9, 9)}`);
  assert.equal(d.book.size, 1, 'nothing new was taken');
  assert.equal(p.probed.length, 0);
  assert.deepEqual(d.hooks.give({ host: `${ip(11, 7, 7, 7)}`, port: 1 }), []);
});

test('the node\'s own addresses on a public network are neither dialled, looked at nor kept: a seed at one of them too', async () => {
  const mine = `${ip(11, 3, 3, 3)}`;
  const seeds = [{ host: mine, port: 30303 }, { host: `${ip(11, 3, 4, 4)}`, port: 30303 }];
  const { d } = open(mainnet(), { seeds, own: new Set([mine]) });
  const p = fakePeers({ answers: () => true });
  d.start(p, 30303);
  d.hooks.heard([{ host: mine, port: 30303 }, { host: mine, port: 40404 }], `${ip(11, 9, 9, 9)}`);
  d.dial(8);
  await tick();
  assert.deepEqual(p.dialled, [`${ip(11, 3, 4, 4)}:30303`]);
  assert.deepEqual(p.probed, []);
  assert.equal(d.book.give().some((x) => x.host === mine), false);
});

test('a node that dials an address and finds itself forgets it, and does not take it again at once', async () => {
  const me = `${ip(11, 2, 2, 2)}`;
  const { d, time } = open(mainnet());
  const p = fakePeers({ answers: (h) => h !== me });
  d.start(p, 30303);
  d.hooks.heard([{ host: me, port: 30303 }], `${ip(11, 9, 9, 9)}`);
  assert.equal(d.book.size, 1);
  d.dial(8);
  await tick();
  assert.equal(p.dialled.length + p.probed.length, 1);
  // The peer layer saw its own greeting come back from there.
  p.self = [`${me}:30303`];
  time.ms += 20_000;
  d.dial(8);
  await tick();
  assert.equal(d.book.size, 0, 'forgotten');
  d.hooks.heard([{ host: me, port: 30303 }], `${ip(11, 9, 9, 8)}`);
  assert.equal(d.book.size, 0, 'and not taken again while that is fresh');
  time.ms += 20_000;
  d.dial(8);
  await tick();
  assert.equal(p.dialled.length + p.probed.length, 1);
});

test('a peer that stays up stays fresh in the book', async () => {
  const { d, time } = open(mainnet());
  const a = `${ip(11, 6, 6, 6)}`;
  d.book.good(a, 30303);
  const p = fakePeers({ up: [peerUp(`${a}:30303`)] });
  d.start(p, 30303);
  time.ms += 40 * 24 * 60 * 60_000;
  d.dial(8);
  await tick();
  assert.equal(JSON.parse(d.book.toText()).peers[0].lastOk, time.ms);
});

test('the settings: the config file\'s keys are all in the help, and a .onion name with a dot after it needs the proxy as well', () => {
  for (const key of ['seedNodes', 'connect', 'proxy', 'peerExchange', 'announce']) assert.match(USAGE, new RegExp(`--config <file>[^-]*\\b${key}\\b`), `${key} is named with --config`);
  assert.throws(() => mainnet(['--peer', 'shearexampleaddress.onion.:30303']), (e) => e instanceof SentinelConfigError && /is a \.onion address: it needs --proxy/.test(e.message));
});

test('a dial that came to nothing because the node filled up meanwhile is not a failed one', async () => {
  const { d } = open(mainnet());
  const a = `${ip(11, 6, 6, 6)}`;
  d.book.good(a, 30303);
  const p = fakePeers();
  // The places fill while the dial is on its way (through a proxy, say): it is given up.
  p.connect = () => {
    p.full = true;
    return Promise.resolve(null);
  };
  d.start(p, 30303);
  d.dial(8);
  await tick();
  assert.equal(JSON.parse(d.book.toText()).peers[0].fails, 0);
  // A dial that failed with room to spare, while the node has a peer from afar (so its own
  // line is up), is one.
  p.full = false;
  p.up = [peerUp(`${ip(11, 9, 0, 1)}:30303`)];
  p.connect = () => Promise.resolve(null);
  d.dial(8);
  await tick();
  assert.equal(JSON.parse(d.book.toText()).peers[0].fails, 1);
});

test('with every place taken a seed that dropped is dialled again: the book leaves places for the seeds that are not up', async () => {
  const seeds = [{ host: '192.0.2.1', port: 30303 }, { host: '192.0.2.2', port: 30303 }, { host: '192.0.2.3', port: 30303 }];
  const { d } = open(mainnet(), { seeds });
  for (let g = 0; g < 20; g++) d.book.good(`11.1.${g}.1`, 30303);
  // A peer layer with 32 places, 24 of them taken by peers that came, as the real one counts.
  const p = fakePeers({ up: Array.from({ length: 24 }, (_, i) => peerUp(`11.3.${i}.1:5${i}`, false)) });
  p.mayDial = (host, port) => p.up.length < 32 && !p.up.some((x) => x.key === `${host}:${port}`);
  p.connect = (host, port) => {
    p.dialled.push(`${host}:${port}`);
    // The seeds are down; nodes of the book answer and take a place.
    if (/^192\./.test(host) || p.up.length >= 32) return Promise.resolve(null);
    p.up.push(peerUp(`${host}:${port}`));
    return Promise.resolve(`${host}:${port}`);
  };
  d.start(p, 30303);
  for (let i = 0; i < 6; i++) {
    d.dial(8);
    await tick();
  }
  const ofBook = p.up.filter((x) => x.outbound).length;
  assert.ok(ofBook <= 6, `the book took ${ofBook} of the 8 places`);
  // So a seed that comes back finds a place.
  p.dialled = [];
  d.dial(8);
  await tick();
  assert.ok(p.dialled.some((k) => /^192\.0\.2\./.test(k)), 'a seed is dialled');
  // With no seed at all the book has all eight.
  const none = open(mainnet(['--no-seeds']));
  for (let g = 0; g < 20; g++) none.d.book.good(`11.1.${g}.1`, 30303);
  const q = fakePeers({ answers: () => true });
  q.connect = (host, port) => { q.up.push(peerUp(`${host}:${port}`)); return Promise.resolve(`${host}:${port}`); };
  none.d.start(q, 30303);
  none.d.dial(8);
  await tick();
  assert.equal(q.up.length, 8);
});

test('a look that was not made leaves the address as it was; an address found to be the node\'s own is left out for an hour, that port only, and never a seed', async () => {
  const { d, time } = open(mainnet(), { seeds: [{ host: `${ip(11, 2, 2, 2)}`, port: 30303 }] });
  const p = fakePeers({ up: Array.from({ length: 8 }, (_, g) => peerUp(`11.1.${g}.1:30303`)) });
  p.probe = (host, port) => { p.probed.push(`${host}:${port}`); return Promise.resolve(null); };
  d.start(p, 30303);
  d.hooks.heard([{ host: `${ip(11, 4, 4, 4)}`, port: 30303 }], `${ip(11, 9, 9, 9)}`);
  for (let i = 0; i < 6; i++) {
    d.dial(8);
    await tick();
    time.ms += 10 * 60_000;
  }
  assert.ok(p.probed.length >= 3, `looked ${p.probed.length} times`);
  assert.equal(JSON.parse(d.book.toText()).peers.find((x) => x.host === ip(11, 4, 4, 4)).fails, 0);
  // The seed's address is said to be the node's own (as one on the path of a dial could have it
  // seem): the seed is dialled all the same.
  p.up = [];
  p.self = [`${ip(11, 2, 2, 2)}:30303`];
  p.dialled = [];
  d.dial(8);
  await tick();
  assert.ok(p.dialled.includes(`${ip(11, 2, 2, 2)}:30303`), 'a seed is never left out');
  // Another port of that address is taken; the same port is, an hour on.
  assert.equal(d.book.heard(`${ip(11, 2, 2, 2)}`, 30304, `${ip(11, 2, 2, 2)}`), true);
  d.book.forget(ip(11, 2, 2, 2), 30304);
  d.hooks.heard([{ host: `${ip(11, 2, 2, 2)}`, port: 30303 }], `${ip(11, 9, 9, 8)}`);
  assert.equal(JSON.parse(d.book.toText()).peers.some((x) => x.port === 30303 && x.host === `${ip(11, 2, 2, 2)}`), false);
  time.ms += 61 * 60_000;
  d.dial(8);
  await tick();
  d.hooks.heard([{ host: `${ip(11, 2, 2, 2)}`, port: 30303 }], `${ip(11, 9, 9, 8)}`);
  assert.equal(JSON.parse(d.book.toText()).peers.some((x) => x.port === 30303 && x.host === `${ip(11, 2, 2, 2)}`), true);
});

test('dials of the book that are still on their way count: two rounds do not dial more of the book than its places', async () => {
  const seeds = [{ host: '192.0.2.1', port: 30303 }, { host: '192.0.2.2', port: 30303 }, { host: '192.0.2.3', port: 30303 }];
  const { d } = open(mainnet(), { seeds });
  for (let g = 0; g < 20; g++) d.book.good(`11.1.${g}.1`, 30303);
  const p = fakePeers();
  // A dial that neither ends nor shows as a peer yet.
  p.connect = (host, port) => {
    p.dialled.push(`${host}:${port}`);
    return new Promise(() => {});
  };
  d.start(p, 30303);
  d.dial(8);
  await tick();
  d.dial(8);
  await tick();
  // (Counted as dials made, not as addresses: a second dial of the same six would be six more.)
  const ofBook = p.dialled.filter((k) => !k.startsWith('192.0.2.'));
  assert.equal(ofBook.length, 6, `the book was dialled ${ofBook.length} times`);
});

test('a dial of the book that failed gives its place back: the next round dials others', async () => {
  const { d } = open(mainnet(['--no-seeds']));
  for (let g = 0; g < 20; g++) d.book.good(`11.1.${g}.1`, 30303);
  const p = fakePeers();
  d.start(p, 30303);
  d.dial(8);
  await tick();
  assert.equal(p.dialled.length, 8);
  d.dial(8);
  await tick();
  assert.equal(p.dialled.length, 16, 'eight more, in the places the failed ones gave back');
});

test('a node stopped while a dial is on its way: what the dial comes to then is nothing, and nothing is thrown', async () => {
  const { d } = open(mainnet(), { seeds: [{ host: '192.0.2.1', port: 30303 }] });
  d.book.good(`${ip(11, 6, 6, 7)}`, 30303);
  const p = fakePeers();
  const ends = [];
  p.connect = () => new Promise((done) => { ends.push(done); });
  let thrown = null;
  const seen = (e) => { thrown = e; };
  process.on('unhandledRejection', seen);
  d.start(p, 30303);
  d.dial(8);
  await tick();
  assert.ok(ends.length >= 2);
  d.stop();
  for (const done of ends) done(null);
  await tick();
  await tick();
  process.removeListener('unhandledRejection', seen);
  assert.equal(thrown, null);
});

test('a dial of the book on its way holds its address group: no second address of the group is dialled meanwhile', async () => {
  const { d } = open(mainnet(['--no-seeds']));
  for (let g = 0; g < 3; g++) for (const last of [1, 2]) d.book.good(`11.1.${g}.${last}`, 30303);
  const p = fakePeers();
  p.connect = (host, port) => {
    p.dialled.push(`${host}:${port}`);
    return new Promise(() => {});
  };
  d.start(p, 30303);
  d.dial(8);
  await tick();
  assert.equal(p.dialled.length, 3, 'one of each group');
  d.dial(8);
  await tick();
  assert.equal(p.dialled.length, 3, 'and none of a group that is being dialled');
});

test('an address a dial of the book is still at is not looked at as well', async () => {
  const { d, time } = open(mainnet(['--no-seeds']));
  const a = ip(11, 7, 7, 7);
  assert.equal(d.book.heard(a, 30303, ip(11, 9, 9, 9)), true);
  const p = fakePeers();
  p.connect = (host, port) => {
    p.dialled.push(`${host}:${port}`);
    return new Promise(() => {});
  };
  d.start(p, 30303);
  d.dial(8);
  await tick();
  assert.deepEqual(p.dialled, [`${a}:30303`]);
  for (let i = 0; i < 3; i++) {
    time.ms += 10 * 60_000;
    d.dial(8);
    await tick();
  }
  assert.deepEqual(p.probed, []);
});

test('an outage of the node\'s own line is not written down as a failure of every address: nothing is forgotten, and all are dialled when it is back', async () => {
  const { d, time } = open(mainnet(['--no-seeds']));
  for (let g = 0; g < 4; g++) d.book.good(ip(11, 1, g, 1), 30303);
  d.book.heard(ip(11, 2, 0, 1), 30303, ip(11, 3, 0, 1));
  // Nothing answers and no peer is up: the node cannot tell an address that is gone from a line that is down.
  const p = fakePeers();
  d.start(p, 30303);
  for (let i = 0; i < 6; i++) {
    d.dial(8);
    await tick();
    time.ms += 20_000;
  }
  assert.equal(d.book.size, 5, 'nothing was forgotten');
  // Each was dialled, and not at every round: a minute lies between two dials of one address,
  // so the places go round a book of any size.
  const times = (k) => p.dialled.filter((x) => x === k).length;
  assert.deepEqual([0, 1, 2, 3].map((g) => times(`${ip(11, 1, g, 1)}:30303`)), [2, 2, 2, 2]);
  // The line is back: no address waits longer than that minute.
  time.ms += 60_000;
  const before = p.dialled.length;
  d.dial(8);
  await tick();
  assert.equal(new Set(p.dialled.slice(before)).size, 5, 'every address is dialled within a minute of the line coming back');
  // With a peer from afar up, the line is not down: a dial that fails is the address\'s failure.
  p.up = [peerUp(`${ip(11, 9, 0, 1)}:30303`)];
  for (let i = 0; i < 12; i++) {
    d.dial(8);
    await tick();
    time.ms += 10 * 60_000;
  }
  assert.equal(d.book.size, 4, 'the address that was only told of and never answered is forgotten');
  // What says nothing of the line: a peer of this machine (a pool beside the node), a peer of
  // a private network (by address, or by a name that gave such an address), and a peer that came (it did not come by this node's own way out, which
  // may be a proxy that is down).
  for (const up of [[peerUp('127.0.0.1:40000')], [peerUp('192.168.1.9:30303')], [peerUp(`${ip(11, 9, 0, 1)}/50000`, false)], [peerUp('lan-node.example:30303', true, null, '192.168.1.9')]]) {
    const { d: d2, time: t2 } = open(mainnet(['--no-seeds']));
    d2.book.heard(ip(11, 2, 0, 1), 30303, ip(11, 3, 0, 1));
    const p2 = fakePeers({ up });
    d2.start(p2, 30303);
    for (let i = 0; i < 6; i++) {
      d2.dial(8);
      await tick();
      t2.ms += 10 * 60_000;
    }
    assert.equal(d2.book.size, 1, up[0].key);
  }
  // A peer this node dialled by a name (through its proxy) does.
  const { d: d3, time: t3 } = open(mainnet(['--no-seeds']));
  d3.book.heard(ip(11, 2, 0, 1), 30303, ip(11, 3, 0, 1));
  d3.start(fakePeers({ up: [peerUp('example-node.onion:30303')] }), 30303);
  for (let i = 0; i < 6; i++) {
    d3.dial(8);
    await tick();
    t3.ms += 10 * 60_000;
  }
  assert.equal(d3.book.size, 0);
});

test('an IPv6 peer that came and says where it listens is not dialled as well, however its address is written', async () => {
  const { d } = open(mainnet(['--no-seeds']));
  d.book.good(`${V6}:0:0:0:0:0:1`, 30303);
  const p = fakePeers({ up: [{ key: `${V6}::1/50000`, outbound: false, host: `${V6}::1`, listens: `${V6}::1:30303`, addr: null }] });
  d.start(p, 30303);
  d.dial(8);
  await tick();
  // (Not dialled. The one look is the node finding out whether its dials go out: its peers all came.)
  assert.deepEqual([p.dialled, p.probed], [[], [`${V6}:0:0:0:0:0:1:30303`]]);
});

test('the book is saved again after the clock was set back, and a save that failed is made again', async () => {
  const { d, time, f } = open(mainnet(['--no-seeds']));
  d.start(fakePeers(), 30303);
  time.ms += 60_000;
  d.book.good(ip(11, 1, 0, 1), 30303);
  d.dial(8);
  await tick();
  assert.equal(f.writes, 1);
  time.ms -= 3600_000;
  d.book.good(ip(11, 1, 1, 1), 30303);
  d.dial(8);
  await tick();
  assert.equal(f.writes, 2, 'saved, with the clock an hour behind the last save');
  // A write that fails is not the end of saving.
  const write = f.write;
  let failed = 0;
  f.write = () => {
    failed += 1;
    throw new Error('ENOSPC');
  };
  const { d: d2, time: t2, f: f2 } = open(mainnet(['--no-seeds']), { write: (p, t) => f.write(p, t) });
  d2.start(fakePeers(), 30303);
  t2.ms += 60_000;
  d2.book.good(ip(11, 1, 0, 1), 30303);
  d2.dial(8);
  await tick();
  assert.equal(failed, 1);
  f.write = write;
  const had = f.writes;
  t2.ms += 31_000;
  d2.dial(8);
  await tick();
  assert.equal(f.writes, had + 1, 'made again half a minute later');
  assert.equal(f2.writes, 0);
});

test('a named peer that is not up is dialled at every round, and not while it is up', async () => {
  const named = `${ip(11, 5, 0, 1)}:30303`;
  const { d } = open(mainnet(['--no-seeds', '--peer', named]));
  const p = fakePeers();
  d.start(p, 30303);
  for (let i = 0; i < 3; i++) {
    d.dial(8);
    await tick();
  }
  assert.equal(p.dialled.filter((k) => k === named).length, 3);
  p.up = [peerUp(named)];
  d.dial(8);
  await tick();
  assert.equal(p.dialled.filter((k) => k === named).length, 3);
  p.up = [];
  d.dial(8);
  await tick();
  assert.equal(p.dialled.filter((k) => k === named).length, 4, 'it dropped: dialled again');
});

test('a node stopped while a look is on its way: what the look comes to then changes nothing', async () => {
  const { d } = open(mainnet(['--no-seeds']));
  d.book.heard(ip(11, 2, 0, 1), 30303, ip(11, 3, 0, 1));
  const p = fakePeers({ up: [peerUp(`${ip(11, 9, 0, 1)}:30303`)], full: false });
  let end = null;
  p.connect = () => new Promise(() => {});
  p.probe = (host, port) => {
    p.probed.push(`${host}:${port}`);
    return new Promise((done) => { end = done; });
  };
  d.start(p, 30303);
  d.dial(1);
  await tick();
  assert.equal(p.probed.length, 1);
  const text = d.book.toText();
  d.stop();
  end(false);
  await tick();
  assert.equal(d.book.toText(), text);
  assert.equal(JSON.parse(text).peers[0].fails, 0);
  // Nor a look that found a node there.
  const { d: d2 } = open(mainnet(['--no-seeds']));
  d2.book.heard(ip(11, 2, 0, 1), 30303, ip(11, 3, 0, 1));
  end = null;
  d2.start(p, 30303);
  d2.dial(1);
  await tick();
  d2.stop();
  end(true);
  await tick();
  assert.equal(JSON.parse(d2.book.toText()).peers[0].tried, false);
});

test('a look that fails while the line may be down is no failure of the address, and the next look is at another', async () => {
  const { d, time } = open(mainnet(['--no-seeds']));
  d.book.heard(ip(11, 2, 0, 1), 30303, ip(11, 3, 0, 1));
  d.book.heard(ip(11, 2, 1, 1), 30303, ip(11, 3, 0, 1));
  // No place to dial into (none is wanted), nothing answers, no peer is up: looks only.
  const p = fakePeers();
  d.start(p, 30303);
  for (let i = 0; i < 2; i++) {
    d.dial(0);
    await tick();
    time.ms += 20_000;
  }
  assert.deepEqual([...p.probed].sort(), [`${ip(11, 2, 0, 1)}:30303`, `${ip(11, 2, 1, 1)}:30303`], 'one, then the other');
  assert.deepEqual(JSON.parse(d.book.toText()).peers.map((x) => x.fails), [0, 0]);
  for (let i = 0; i < 12; i++) {
    d.dial(0);
    await tick();
    time.ms += 60_000;
  }
  assert.equal(d.book.size, 2, 'neither is forgotten');
  // With a peer from afar of this node's own dialling up, a look that fails is the address's failure.
  p.up = [peerUp(`${ip(11, 9, 0, 1)}:30303`)];
  for (let i = 0; i < 12; i++) {
    d.dial(1);
    await tick();
    time.ms += 10 * 60_000;
  }
  assert.equal(d.book.size, 0);
});

test('an IPv6 peer that came and says where it listens is looked at there, as an IPv4 one is: until then this node has only its word', async () => {
  const { d } = open(mainnet(['--no-seeds']));
  const long = `${V6}:0:0:0:0:0:1`;
  d.book.heard(long, 30303, long);
  const p = fakePeers({ up: [{ key: `${V6}::1/50000`, outbound: false, host: `${V6}::1`, listens: `${V6}::1:30303`, addr: null }], answers: () => true });
  d.start(p, 30303);
  d.dial(8);
  await tick();
  assert.deepEqual([p.dialled, p.probed], [[], [`${long}:30303`]]);
  assert.equal(JSON.parse(d.book.toText()).peers[0].tried, true);
});

test('on a developer chain of one machine every peer is of this machine: a failed dial counts while any peer is up', async () => {
  const reg = sentinelConfig(['--network', 'regtest', '--regtest-genesis', '2026-12-16T00:00:00Z', '--datadir', '/d'], at);
  const { d, time } = open(reg);
  d.book.heard('127.0.0.1', 40001, '127.0.0.2');
  const p = fakePeers({ up: [peerUp('127.0.0.1:40002')] });
  d.start(p, 40000);
  for (let i = 0; i < 6; i++) {
    d.dial(8);
    await tick();
    time.ms += 10 * 60_000;
  }
  assert.equal(d.book.size, 0);
});

test('a node whose peers all came to it proves its own way out by a look at one of them where it listens: dead addresses are forgotten then, and not when that look fails', async () => {
  const far = ip(11, 7, 0, 1);
  const dead = ip(11, 2, 0, 1);
  const came = { key: `${far}/50000`, outbound: false, host: far, listens: `${far}:30303`, addr: null };
  const run = async (answers, rounds) => {
    const { d, time } = open(mainnet(['--no-seeds']));
    d.book.good(far, 30303);
    d.book.heard(dead, 30303, ip(11, 3, 0, 1));
    const p = fakePeers({ up: [came], answers });
    d.start(p, 30303);
    for (let i = 0; i < rounds; i++) {
      d.dial(8);
      await tick();
      time.ms += 60_000;
    }
    return { d, p };
  };
  // The peer that came answers where it says it listens: this node's dials go out.
  const ok = await run((host) => host === far, 8);
  assert.ok(ok.p.probed.includes(`${far}:30303`), 'looked at the peer that came');
  assert.equal(ok.p.probed.filter((k) => k === `${far}:30303`).length, 2, 'and again when five minutes had passed, not at every round');
  assert.equal(ok.d.book.size, 1, 'the dead address is forgotten');
  assert.equal(ok.p.dialled.includes(`${far}:30303`), false, 'a look, not a second link');
  // It does not answer there (this node\'s proxy or line is down, or the peer said what is not so): nothing is forgotten.
  const down = await run(() => false, 12);
  assert.equal(down.d.book.size, 2);
  assert.ok(down.p.probed.filter((k) => k === `${far}:30303`).length >= 6, 'asked again each minute');
  // A peer that came and whose word for where it listens this node never saw for itself is not what is looked at for this.
  const { d, time } = open(mainnet(['--no-seeds']));
  d.book.heard(dead, 30303, ip(11, 3, 0, 1));
  const p = fakePeers({ up: [{ ...came, listens: `${ip(11, 8, 0, 1)}:30303` }], answers: () => true });
  p.connect = (host, port) => {
    p.dialled.push(`${host}:${port}`);
    return Promise.resolve(null);
  };
  p.probe = (host, port) => {
    p.probed.push(`${host}:${port}`);
    return Promise.resolve(false);
  };
  d.start(p, 30303);
  for (let i = 0; i < 4; i++) {
    d.dial(8);
    await tick();
    time.ms += 60_000;
  }
  assert.equal(p.probed.includes(`${ip(11, 8, 0, 1)}:30303`), false);
});

test('the look to find out whether the dials go out is made once a minute, not at every round: the rounds between look at addresses only told of, and it changes nothing of the peer\'s own entry', async () => {
  const far = ip(11, 7, 0, 1);
  const told = [ip(11, 2, 0, 1), ip(11, 2, 1, 1)];
  const { d, time } = open(mainnet(['--no-seeds']));
  d.book.good(far, 30303);
  for (const a of told) d.book.heard(a, 30303, ip(11, 3, 0, 1));
  // Nothing answers; no place is wanted, so each round is its one look.
  const p = fakePeers({ up: [{ key: `${far}/50000`, outbound: false, host: far, listens: `${far}:30303`, addr: null }] });
  d.start(p, 30303);
  for (let i = 0; i < 6; i++) {
    d.dial(0);
    await tick();
    time.ms += 20_000;
  }
  assert.equal(p.probed.filter((k) => k === `${far}:30303`).length, 2, `two minutes begun, two looks at the peer that came: ${p.probed.join(' ')}`);
  for (const a of told) assert.equal(p.probed.filter((k) => k === `${a}:30303`).length, 2);
  const kept = JSON.parse(d.book.toText()).peers.find((x) => x.host === far);
  assert.deepEqual([kept.tried, kept.fails], [true, 0]);
  assert.equal(d.book.size, 3);
});

test('a seed of a private network that answers says nothing of the way out to the network at large; a seed at a public address does', async () => {
  const dead = ip(11, 2, 0, 1);
  const run = async (seed) => {
    const { d, time } = open(mainnet(['--no-seeds', '--seed', `${seed}:30303`]));
    d.book.heard(dead, 30303, ip(11, 3, 0, 1));
    // The seed answers each dial (and, in this stand-in, is never a peer that is up).
    const p = fakePeers({ answers: (host) => host === seed });
    d.start(p, 30303);
    for (let i = 0; i < 8; i++) {
      d.dial(8);
      await tick();
      time.ms += 60_000;
    }
    return JSON.parse(d.book.toText()).peers.some((x) => x.host === dead);
  };
  assert.equal(await run('192.168.1.9'), true, 'nothing is forgotten on the word of a peer of the local network');
  assert.equal(await run(ip(11, 6, 0, 1)), false, 'a dial that reached the network at large: the dead address is forgotten');
});
