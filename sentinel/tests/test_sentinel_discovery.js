// Shear Sentinel: how a node finds peers when the shipped seeds are not enough, or are gone.
// The settings (--seed, --addnode, --connect, --proxy, --no-peer-exchange, --no-announce), and
// the dialling rule with its saved book (src/discovery.js), on a peer layer that only records
// what it is asked to dial. The real thing, as processes, is test_sentinel_mesh.js.
import test from 'node:test';
import assert from 'node:assert/strict';

import { sentinelConfig, SentinelConfigError, USAGE } from '../src/config.js';
import { seedsFrom } from '../src/seeds.js';
import { openDiscovery, PEERS_FILE, SAVE_MS } from '../src/discovery.js';

// (Addresses are put together here, so that no public address is written out in this file:
// tests/test_no_host_addresses.js.)
const ip = (...parts) => parts.join('.');
const V6 = ['2a01', '4f8'].join(':');

const at = { platform: 'linux', env: {}, home: '/home/user' };
const cfg = (argv, file) => sentinelConfig(file === undefined ? argv : [...argv, '--config', 'c'], { ...at, readFile: () => JSON.stringify(file) });
const refused = (argv, why, file) => assert.throws(() => cfg(argv, file), (e) => e instanceof SentinelConfigError && why.test(e.message), argv.join(' '));
const REG = ['--network', 'regtest', '--regtest-genesis', '2026-12-16T00:00:00Z'];

test('the defaults: peer exchange on, the port told by a node that listens for all, no proxy, no seeds of its own', () => {
  const c = cfg([]);
  assert.deepEqual([c.seedNodes, c.connect, c.proxy, c.peerExchange, c.announce], [[], [], null, true, true]);
  // A node that listens on this machine only tells no port; a developer chain's node does.
  assert.equal(cfg(['--listen', '127.0.0.1:30303']).announce, false);
  assert.equal(cfg(REG).announce, true);
  assert.equal(cfg(['--no-announce']).announce, false);
  assert.equal(cfg([], { announce: false }).announce, false);
  const off = cfg(['--no-peer-exchange']);
  assert.deepEqual([off.peerExchange, off.announce], [false, false]);
  assert.equal(cfg([], { peerExchange: false }).peerExchange, false);
  for (const flag of ['--seed', '--addnode', '--connect', '--proxy', '--no-peer-exchange', '--no-announce']) assert.ok(USAGE.includes(flag), flag);
});

test('--seed, --addnode and --connect: host:port lists, on the command line or in the file', () => {
  const c = cfg(['--seed', 'seed.example:30303', '--seed', '192.0.2.7:1', '--seed', 'seed.example:30303', '--addnode', 'a.example:2', '--peer', 'b.example:3']);
  assert.deepEqual(c.seedNodes, [{ host: 'seed.example', port: 30303 }, { host: '192.0.2.7', port: 1 }]);
  assert.deepEqual(c.peers, [{ host: 'b.example', port: 3 }, { host: 'a.example', port: 2 }]);
  // An operator's own seed does not need the shipped ones, and works on a developer chain.
  assert.deepEqual(cfg(['--no-seeds', '--seed', 'seed.example:1']).seedNodes, [{ host: 'seed.example', port: 1 }]);
  assert.deepEqual(cfg([...REG, '--seed', '127.0.0.1:4000']).seedNodes, [{ host: '127.0.0.1', port: 4000 }]);
  const f = cfg([], { seedNodes: ['s.example:1'], connect: [], peers: ['p.example:2'] });
  assert.deepEqual([f.seedNodes, f.peers], [[{ host: 's.example', port: 1 }], [{ host: 'p.example', port: 2 }]]);
  // --addnode on the command line is in place of the file's peers, as --peer is.
  assert.deepEqual(cfg(['--addnode', 'a.example:2'], { peers: ['p.example:2'] }).peers, [{ host: 'a.example', port: 2 }]);
  // --connect: these and no others, so no exchange and nothing told.
  const only = cfg(['--connect', 'x.example:1', '--connect', '192.0.2.9:2']);
  assert.deepEqual(only.connect, [{ host: 'x.example', port: 1 }, { host: '192.0.2.9', port: 2 }]);
  assert.deepEqual([only.peerExchange, only.announce], [false, false]);
  assert.deepEqual(cfg([], { connect: ['x.example:1'] }).connect, [{ host: 'x.example', port: 1 }]);
  refused(['--connect', 'x.example:1', '--seed', 's.example:1'], /connect is set together with seed nodes/);
  refused(['--connect', 'x.example:1', '--peer', 'p.example:1'], /connect is set together with named peers/);
  refused(['--seed', 'nope'], /seed: "nope" is not host:port/);
  refused(['--seed', 's.example:0'], /seed: "s.example:0" has no port/);
  refused(['--connect', 'x.example:70000'], /out of range/);
  refused(Array.from({ length: 17 }, (_, i) => ['--seed', `s${i}.example:1`]).flat(), /seed: more than 16 named/);
  refused(Array.from({ length: 9 }, (_, i) => ['--connect', `s${i}.example:1`]).flat(), /connect: more than 8 named/);
  refused([], /seedNodes is not a list of host:port/, { seedNodes: 's.example:1' });
  refused([], /connect is not a list of host:port/, { connect: [1] });
  refused([], /peerExchange is not true or false/, { peerExchange: 'no' });
  refused([], /announce is not true or false/, { announce: 1 });
  refused([], /proxy is not text/, { proxy: 9050 });
});

test('--proxy: a SOCKS5 proxy for every dial; a .onion address needs one; a node behind one tells no port', () => {
  const c = cfg(['--proxy', '127.0.0.1:9050', '--peer', 'shearexampleaddress.onion:30303']);
  assert.deepEqual(c.proxy, { host: '127.0.0.1', port: 9050 });
  assert.equal(c.announce, false);
  assert.equal(c.peerExchange, true);
  assert.deepEqual(cfg([], { proxy: '127.0.0.1:9050' }).proxy, { host: '127.0.0.1', port: 9050 });
  for (const flag of ['--peer', '--addnode', '--seed', '--connect']) refused([flag, 'shearexampleaddress.onion:30303'], /is a \.onion address: it needs --proxy/);
  refused(['--proxy', '127.0.0.1'], /proxy: "127.0.0.1" is not host:port/);
  refused(['--proxy', '127.0.0.1:0'], /has no port/);
  refused(['--proxy', 'x.onion:9050'], /give the address of the SOCKS5 proxy itself/);
  // A node behind a proxy listens on this machine only, unless its operator says where: a peer that
  // came to it from the open network would be told its payments from its own address.
  assert.deepEqual(cfg(['--proxy', '127.0.0.1:9050']).listen, { host: '127.0.0.1', port: 30303 });
  assert.deepEqual(cfg([], { proxy: '127.0.0.1:9050' }).listen, { host: '127.0.0.1', port: 30303 });
  assert.deepEqual(cfg(['--network', 'testnet', '--proxy', '127.0.0.1:9050']).listen, { host: '127.0.0.1', port: 2690 });
  assert.deepEqual(cfg(['--proxy', '127.0.0.1:9050', '--listen', '0.0.0.0:30303']).listen, { host: '0.0.0.0', port: 30303 });
  assert.deepEqual(cfg([], { proxy: '127.0.0.1:9050', listen: '192.0.2.9:4' }).listen, { host: '192.0.2.9', port: 4 });
  assert.deepEqual(cfg([]).listen, { host: '0.0.0.0', port: 30303 });
  assert.ok(USAGE.includes('with --proxy: 127.0.0.1'), 'the help says so');
});

test('a seed may have a name beside its address', () => {
  const doc = (hosts) => JSON.stringify({ hosts });
  assert.deepEqual(seedsFrom(doc([{ address: '192.0.2.1', name: 'seed.example' }, { address: '192.0.2.2' }]), 'mainnet'), [{ host: '192.0.2.1', port: 30303, name: 'seed.example' }, { host: '192.0.2.2', port: 30303 }]);
  for (const name of ['', 'seed', '192.0.2.9', 'seed.example:30303', 'a b.example', 7, null]) assert.throws(() => seedsFrom(doc([{ address: '192.0.2.1', name }]), 'mainnet'), /host 0: name is not a host name/, String(name));
});

// A peer layer that records what it is asked: every dial answers as `answers` says (a key, or
// null), at once.
function fakePeers({ up = [], answers = () => null } = {}) {
  const p = { dialled: [], probed: [], how: new Map(), up };
  p.places = () => p.up;
  p.connect = (host, port, how) => {
    p.dialled.push(`${host}:${port}`);
    p.how.set(`${host}:${port}`, how);
    return Promise.resolve(answers(host, port) ? `${host}:${port}` : null);
  };
  p.probe = (host, port) => {
    p.probed.push(`${host}:${port}`);
    return Promise.resolve(Boolean(answers(host, port)));
  };
  return p;
}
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
const mainnet = (argv = []) => sentinelConfig(['--datadir', '/d', ...argv], at);
const peerUp = (key, outbound = true, listens = null) => ({ key, outbound, host: key.slice(0, key.lastIndexOf(':')), listens, height: 0, work: 0n });

test('with every seed gone a node dials the peers it kept, each of another address group, and saves what answers', async () => {
  const f = files();
  const time = { ms: 1_000_000 };
  const config = mainnet();
  const seeds = [{ host: '192.0.2.1', port: 30303 }, { host: '192.0.2.2', port: 30303, name: 'seed.example' }];
  // A first run: both seeds answer, and the node is told of three more nodes, two of one group.
  let d = openDiscovery({ config, seeds, now: () => time.ms, random: () => 0.5, read: f.read, write: f.write });
  assert.equal(d.saved, 0);
  let p = fakePeers({ answers: (h) => h !== `${ip(11, 0, 3, 1)}` });
  d.start(p, 30303);
  d.dial(8);
  await tick();
  assert.deepEqual(p.dialled, ['192.0.2.1:30303', '192.0.2.2:30303']);
  d.hooks.heard([{ host: `${ip(11, 0, 1, 1)}`, port: 30303 }, { host: `${ip(11, 0, 1, 2)}`, port: 30303 }, { host: `${ip(11, 0, 2, 1)}`, port: 30303 }, { host: `${ip(11, 0, 3, 1)}`, port: 30303 }, { host: '10.0.0.1', port: 30303 }], '192.0.2.1');
  p.up = [peerUp('192.0.2.1:30303'), peerUp('192.0.2.2:30303')];
  p.dialled = [];
  d.dial(8);
  await tick();
  // One of each group is dialled (never the private address), and one more is looked at.
  assert.equal(p.dialled.length, 3);
  assert.equal(new Set(p.dialled.map((k) => k.split('.').slice(0, 3).join('.'))).size, 3);
  assert.equal(p.probed.length, 1);
  assert.equal(p.dialled.includes('10.0.0.1:30303'), false);
  d.stop();
  assert.equal(f.writes >= 1, true);
  assert.deepEqual([...f.text.keys()].map((k) => k.replace(/\\/g, '/').split('/').pop()), [PEERS_FILE]);
  const saved = JSON.parse([...f.text.values()][0]);
  assert.equal(saved.v, 1);
  assert.ok(saved.peers.filter((x) => x.tried).length >= 2, 'what answered is kept as tried');
  assert.equal(saved.peers.some((x) => x.host === '10.0.0.1'), false);

  // The next start: every seed is gone (nothing answers at them, by address or by name). The
  // node dials what it kept.
  d = openDiscovery({ config, seeds, now: () => time.ms, random: () => 0.5, read: f.read, write: f.write });
  assert.ok(d.saved >= 2);
  p = fakePeers({ answers: (h) => /^11\./.test(h) && h !== `${ip(11, 0, 3, 1)}` });
  d.start(p, 30303);
  d.dial(8);
  await tick();
  assert.ok(p.dialled.includes('192.0.2.1:30303') && p.dialled.includes('192.0.2.2:30303'), 'the seeds are still tried');
  const kept = p.dialled.filter((k) => /^11\./.test(k));
  assert.ok(kept.length >= 2, `kept peers are dialled: ${p.dialled.join(' ')}`);
  // A seed whose address did not answer is dialled by its name the next time, turn about.
  p.dialled = [];
  time.ms += 20_000;
  d.dial(8);
  await tick();
  assert.ok(p.dialled.includes('seed.example:30303'));
  assert.equal(p.dialled.includes('192.0.2.2:30303'), false);
  p.dialled = [];
  d.dial(8);
  await tick();
  assert.ok(p.dialled.includes('192.0.2.2:30303'));
  // With enough peers of its own dialling, no more kept peers are dialled: only the seeds,
  // whose places peers of the book never take (test_sentinel_discovery_edges.js).
  p.up = Array.from({ length: 8 }, (_, i) => peerUp(`11.1.${i}.1:30303`));
  p.dialled = [];
  d.dial(8);
  await tick();
  assert.ok(p.dialled.length >= 1 && p.dialled.every((k) => /^192\.0\.2\.|^seed\.example:/.test(k)), `the seeds only: ${p.dialled.join(' ')}`);
  d.stop();
});

test('named peers are the operator\'s own: always dialled, never in the book, never told; --connect dials nothing else', async () => {
  const f = files();
  const config = mainnet(['--peer', `${ip(11, 5, 5, 5)}:30303`, '--seed', '192.0.2.50:30303']);
  const d = openDiscovery({ config, seeds: [], read: f.read, write: f.write });
  const p = fakePeers({ answers: () => true });
  d.start(p, 30303);
  d.dial(8);
  await tick();
  assert.deepEqual(p.dialled, [`${ip(11, 5, 5, 5)}:30303`, '192.0.2.50:30303']);
  d.hooks.heard([{ host: `${ip(11, 5, 5, 5)}`, port: 30303 }], `${ip(11, 9, 9, 9)}`);
  d.book.good(`${ip(11, 6, 6, 6)}`, 30303);
  assert.deepEqual(d.hooks.give({ host: `${ip(11, 7, 7, 7)}`, port: 1 }), [{ host: `${ip(11, 6, 6, 6)}`, port: 30303 }]);
  assert.deepEqual(d.hooks.give({ host: `${ip(11, 6, 6, 6)}`, port: 30303 }), [], 'an asker is not told its own address');
  assert.equal(d.hooks.port(), 30303);
  d.stop();
  assert.equal([...f.text.values()].join('').includes(`${ip(11, 5, 5, 5)}`), false);

  const only = openDiscovery({ config: mainnet(['--connect', `${ip(11, 5, 5, 5)}:30303`]), seeds: [{ host: '192.0.2.1', port: 30303 }], read: f.read, write: f.write });
  assert.deepEqual([only.hooks, only.book], [null, null]);
  const q = fakePeers();
  only.start(q, 30303);
  only.dial(8);
  await tick();
  assert.deepEqual([q.dialled, q.probed], [[`${ip(11, 5, 5, 5)}:30303`], []]);
  // A node behind a proxy, or told not to, names no port.
  const quiet = openDiscovery({ config: mainnet(['--no-announce']), read: f.read, write: f.write });
  quiet.start(fakePeers(), 30303);
  assert.equal(quiet.hooks.port(), 0);
  assert.equal(openDiscovery({ config: mainnet(['--no-peer-exchange']), read: f.read, write: f.write }).hooks, null);
});

test('a node found by peer exchange is dialled as one that is no first hop of a payment while a chosen node may come, and a seed is where the operator named a peer: the named peers alone are first hops there', async () => {
  const how = async (args) => {
    const f = files();
    const d = openDiscovery({ config: mainnet([...args, '--seed', '192.0.2.50:30303']), seeds: [{ host: '192.0.2.1', port: 30303 }], random: () => 0.5, read: f.read, write: f.write });
    const p = fakePeers({ answers: () => true });
    d.start(p, 30303);
    d.book.good(`${ip(11, 6, 6, 6)}`, 30303);
    d.dial(8);
    await tick();
    d.stop();
    return [...p.how].sort();
  };
  // No peer named: the seeds, the shipped one and the operator's, are the first hops.
  assert.deepEqual(await how([]), [
    [`${ip(11, 6, 6, 6)}:30303`, { found: true }],
    ['192.0.2.1:30303', undefined],
    ['192.0.2.50:30303', undefined],
  ].sort());
  // A peer named: that one alone. The seeds are dialled all the same, as nodes that were found.
  assert.deepEqual(await how(['--peer', `${ip(11, 5, 5, 5)}:30303`]), [
    [`${ip(11, 5, 5, 5)}:30303`, undefined],
    [`${ip(11, 6, 6, 6)}:30303`, { found: true }],
    ['192.0.2.1:30303', { found: true }],
    ['192.0.2.50:30303', { found: true }],
  ].sort());
});

test('a seed is dialled as a seed at its address, also when that is in the book or the seed came to this node first; by its name it is a found node unless the name gives that address, and its address is dialled on', async () => {
  const f = files();
  const seeds = [{ host: '192.0.2.1', port: 30303, name: 'seed.example' }];
  const d = openDiscovery({ config: mainnet(), seeds, random: () => 0.5, read: f.read, write: f.write });
  // The address does not answer, the name does: the next round dials the name.
  const p = fakePeers({ answers: (host) => host !== '192.0.2.1' });
  d.start(p, 30303);
  d.book.good('192.0.2.1', 30303);
  d.book.good(ip(11, 6, 6, 6), 30303);
  for (let i = 0; i < 3; i++) {
    d.dial(8);
    await tick();
  }
  assert.ok(p.dialled.includes('seed.example:30303') && p.dialled.includes(`${ip(11, 6, 6, 6)}:30303`), p.dialled.join(' '));
  // (Whatever the name service names for the seed is not a node the release chose: it is the
  // first hop of this node's own payments only where the socket is joined to the shipped address.)
  assert.deepEqual([p.how.get('192.0.2.1:30303'), p.how.get('seed.example:30303'), p.how.get(`${ip(11, 6, 6, 6)}:30303`)], [undefined, { found: true, unless: '192.0.2.1' }, { found: true }]);
  d.stop();
  // While the name's link is up at another address, the seed's own address is dialled on: the
  // node that answers for the name does not keep this node from its seed. At the shipped
  // address the name's link is the seed's, and the address is not dialled beside it.
  for (const [addr, dialsOn] of [['198.51.100.7', true], ['192.0.2.1', false], [null, true]]) {
    const dn = openDiscovery({ config: mainnet(), seeds, random: () => 0.5, read: f.read, write: f.write });
    const pn = fakePeers({ answers: () => false, up: [{ ...peerUp('seed.example:30303'), addr }] });
    dn.start(pn, 30303);
    for (let i = 0; i < 3; i++) {
      dn.dial(8);
      await tick();
    }
    assert.deepEqual([pn.dialled.includes('192.0.2.1:30303'), pn.dialled.includes('seed.example:30303')], [dialsOn, false], `the name's link at ${addr}`);
    dn.stop();
  }
  // The seed came to this node and says where it listens: that link is no first hop, so the
  // seed is dialled all the same.
  const d2 = openDiscovery({ config: mainnet(), seeds: [{ host: '192.0.2.1', port: 30303 }], random: () => 0.5, read: f.read, write: f.write });
  const p2 = fakePeers({ answers: () => true, up: [peerUp('192.0.2.1:51000', false, '192.0.2.1:30303')] });
  d2.start(p2, 30303);
  d2.dial(8);
  await tick();
  assert.deepEqual([p2.dialled.includes('192.0.2.1:30303'), p2.how.get('192.0.2.1:30303')], [true, undefined]);
  // (Once it is up by this node's own dial it is not dialled again.)
  p2.up.push(peerUp('192.0.2.1:30303'));
  p2.dialled.length = 0;
  d2.dial(8);
  await tick();
  assert.equal(p2.dialled.includes('192.0.2.1:30303'), false);
  d2.stop();
});

test('was a node chosen for this one? A seed that is not itself, or a peer the operator named; none where it has no seed and names no peer, or is its only seed', async () => {
  const f = files();
  const open = (argv, seeds, own = []) => openDiscovery({ config: mainnet(argv), seeds, own, random: () => 0.5, read: f.read, write: f.write });
  const seed = [{ host: '192.0.2.1', port: 30303 }];
  assert.equal(open([], seed).chosen(), true, 'the shipped seed');
  assert.equal(open(['--no-seeds'], []).chosen(), false, 'no seed, no peer');
  assert.equal(open(['--no-seeds', '--peer', `${ip(11, 5, 5, 5)}:30303`], []).chosen(), true, 'a named peer');
  assert.equal(open(['--no-seeds', '--seed', `${ip(11, 5, 5, 5)}:30303`], []).chosen(), true, 'a seed of the operator\'s');
  assert.equal(open(['--connect', `${ip(11, 5, 5, 5)}:30303`], seed).chosen(), true, '--connect');
  assert.equal(open([], seed, ['192.0.2.1']).chosen(), false, 'the seed itself, by its machine\'s address');
  assert.equal(open(['--peer', `${ip(11, 5, 5, 5)}:30303`], seed, ['192.0.2.1']).chosen(), true, 'the seed itself, naming another');
  // The seed itself, where its machine does not know its public address: it dials it and finds itself.
  const d = open([], seed);
  const p = fakePeers();
  p.selves = () => ['192.0.2.1:30303'];
  d.start(p, 30303);
  d.dial(8);
  await tick();
  assert.equal(d.chosen(), false, 'found to be itself');
  d.stop();
});

test('a node that keeps no book leaves none on the disk: the file of an earlier run is taken away, with what was put aside, once the node is up and not before (the folder may be a running node\'s)', () => {
  for (const argv of [['--no-peer-exchange'], ['--connect', `${ip(11, 5, 5, 5)}:30303`]]) {
    const f = files();
    const gone = [];
    const config = mainnet(argv);
    const d = openDiscovery({ config, read: f.read, write: f.write, remove: (p) => gone.push(p.replace(/\\/g, '/').split('/').pop()) });
    assert.equal(d.book, null);
    // (Nothing yet: the chain folder is this node's own only once it has opened the chain in
    // it, and a start by mistake on the folder of a node that runs is refused before that.)
    assert.deepEqual(gone, [], argv[0]);
    d.start(fakePeers(), 30303);
    assert.deepEqual(gone.sort(), [PEERS_FILE, `${PEERS_FILE}.bad`, `${PEERS_FILE}.tmp`], argv[0]);
    d.stop();
  }
  // One that keeps a book takes nothing away.
  const gone = [];
  const f = files();
  const kept = openDiscovery({ config: mainnet(), read: f.read, write: f.write, remove: (p) => gone.push(p) });
  kept.start(fakePeers(), 30303);
  kept.stop();
  assert.deepEqual(gone, []);
});

test('a peer that came and says where it listens is looked at, not dialled a second time; a saved file that is not the program\'s is put aside', async () => {
  const f = files();
  const config = mainnet();
  const path = [`${config.chainDir}/${PEERS_FILE}`, `${config.chainDir}\\${PEERS_FILE}`];
  for (const k of path) f.text.set(k, '{"v":1,"peers":"all of them"}');
  const lines = [];
  const d = openDiscovery({ config, seeds: [], read: f.read, write: f.write, log: (l) => lines.push(l) });
  assert.equal(d.saved, 0);
  assert.deepEqual(lines, ['the saved peers file was not readable: starting with none']);
  const p = fakePeers({ answers: () => true, up: [peerUp(`${ip(11, 4, 4, 4)}/51000`, false, `${ip(11, 4, 4, 4)}:30303`)] });
  d.start(p, 30303);
  d.hooks.heard([{ host: `${ip(11, 4, 4, 4)}`, port: 30303 }], `${ip(11, 4, 4, 4)}`);
  d.dial(8);
  await tick();
  assert.deepEqual([p.dialled, p.probed], [[], [`${ip(11, 4, 4, 4)}:30303`]]);
  assert.deepEqual(d.hooks.give({ host: `${ip(11, 7, 7, 7)}`, port: 1 }), [{ host: `${ip(11, 4, 4, 4)}`, port: 30303 }], 'seen for itself, it is passed on');
  // The book is written no more often than SAVE_MS while it changes.
  const before = f.writes;
  d.book.good(`${ip(11, 8, 8, 8)}`, 30303);
  d.dial(8);
  assert.equal(f.writes, before);
  assert.ok(SAVE_MS >= 1000);
  d.stop();
  assert.equal(f.writes, before + 1);
});
