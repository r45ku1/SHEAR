// Shear Sentinel: the settings a node is started with (src/config.js).
import test from 'node:test';
import assert from 'node:assert/strict';
import { join, resolve } from 'node:path';

import { encodeClaimTag } from '../../crypto/qr/claim_tag_text.js';
import { sentinelConfig, parseHostPort, parseClaimKey, defaultDatadir, configText, SentinelConfigError, NETWORKS, MAX_NAMED_PEERS, MAX_SYNC_THREADS, MIN_PLACES, MAX_PLACES, placesLimits, TESTNET_LABEL, networkLabel, USAGE } from '../src/config.js';
import { PEER } from '../../crypto/qr/peer.js';
import { settled, newClock, closePeers, peerNode, rogue, knock } from '../../crypto/qr_dev/peer_kit.js';

test.after(closePeers);

const TAG_BYTES = Buffer.alloc(48, 0xab);
const TAG = encodeClaimTag(TAG_BYTES);
const at = { platform: 'linux', env: {}, home: '/home/user' };
const cfg = (argv, more = {}) => sentinelConfig(argv, { ...at, ...more });
const refused = (argv, text, more) => assert.throws(() => cfg(argv, more), (e) => e instanceof SentinelConfigError && text.test(e.message), argv.join(' '));

test('the defaults: mainnet, its own folder named after the book, no peers, no mining', () => {
  const c = cfg([]);
  assert.equal(c.network, 'mainnet');
  assert.equal(c.book, 'shear-mainnet-q1');
  assert.equal(c.datadir, resolve('/home/user/.local/share/shear'));
  assert.equal(c.chainDir, join(c.datadir, 'shear-mainnet-q1'));
  assert.deepEqual(c.listen, { host: '0.0.0.0', port: NETWORKS.mainnet.port });
  assert.deepEqual(c.wallet, { host: '127.0.0.1', port: NETWORKS.mainnet.walletPort });
  assert.deepEqual(c.miner, { host: '127.0.0.1', port: NETWORKS.mainnet.minerPort });
  // The testnet, when named, has its own folder.
  const t = cfg(['--network', 'testnet']);
  assert.equal(t.book, 'shear-testnet-q1');
  assert.equal(t.chainDir, join(t.datadir, 'shear-testnet-q1'));
  assert.deepEqual(c.peers, []);
  assert.equal(c.solo, false);
  assert.equal(c.claimKey, null);
  assert.equal(c.verifier, null);
});

test('no chain folder carries a v12 name, and each network has its own folder and port', () => {
  const seen = new Set();
  for (const [name, net] of Object.entries(NETWORKS)) {
    assert.match(net.book, /^shear-(testnet|mainnet|regtest)-q1$/, name);
    assert.doesNotMatch(net.book, /v12/);
    seen.add(net.book).add(net.port);
  }
  assert.equal(seen.size, 6);
});

test('the corner label is the public testnet\'s only, in full (C-1048)', () => {
  assert.equal(TESTNET_LABEL, "Public Testnet: Shear v13 (Shear's Quantum-Immune Ledger Locks)");
  assert.equal(networkLabel('testnet'), TESTNET_LABEL);
  assert.equal(networkLabel('mainnet'), null);
  assert.equal(networkLabel('regtest'), null);
  assert.doesNotMatch(TESTNET_LABEL, /QUILL|v12/);
});

test('the data folder by platform', () => {
  assert.equal(defaultDatadir('linux', { XDG_DATA_HOME: '/x/data' }, '/home/user'), join('/x/data', 'shear'));
  assert.equal(defaultDatadir('linux', { XDG_DATA_HOME: 'relative' }, '/home/user'), join('/home/user', '.local', 'share', 'shear'));
  assert.equal(defaultDatadir('win32', { LOCALAPPDATA: 'C:\\Users\\user\\AppData\\Local' }, 'C:\\Users\\user'), join('C:\\Users\\user\\AppData\\Local', 'Shear'));
  assert.equal(defaultDatadir('darwin', {}, '/Users/user'), join('/Users/user', 'Library', 'Application Support', 'Shear'));
});

test('regtest needs the chain start time, and only regtest takes one', () => {
  refused(['--network', 'regtest'], /regtest needs --regtest-genesis/);
  refused(['--regtest-genesis', '2026-12-16T00:00:00Z'], /regtest network only/);
  const c = cfg(['--network=regtest', '--regtest-genesis=2026-12-16T00:00:00Z']);
  assert.equal(c.book, 'shear-regtest-q1');
  assert.equal(c.listen.host, '127.0.0.1');
  assert.equal(c.regtestGenesis, '2026-12-16T00:00:00Z');
});

test('peers: host:port, repeated, without doubles; a bad one is refused', () => {
  const c = cfg(['--peer', 'node-a.example:30403', '--peer', '[::1]:30404', '--peer', 'node-a.example:30403']);
  assert.deepEqual(c.peers, [{ host: 'node-a.example', port: 30403 }, { host: '::1', port: 30404 }]);
  refused(['--peer', 'node-a.example'], /not host:port/);
  refused(['--peer', 'node-a.example:70000'], /out of range/);
  refused(['--peer', 'node-a.example:0'], /has no port/);
  refused(['--peer', 'bad host:1'], /not host:port/);
  refused(Array.from({ length: MAX_NAMED_PEERS + 1 }, (_, i) => `--peer=h${i}.example:1`), /more than 32/);
  assert.deepEqual(parseHostPort('[2001:db8::1]:9'), { host: '2001:db8::1', port: 9 });
});

test('--solo needs the claim key tag in its shc1 form; a mistyped or hex tag is refused (R172)', () => {
  refused(['--solo'], /--solo needs --claim-key/);
  refused(['--claim-key', TAG], /without --solo/);
  const typo = TAG.slice(0, 30) + (TAG[30] === 'q' ? 'p' : 'q') + TAG.slice(31);
  refused(['--solo', '--claim-key', typo], /claim key: .*checksum/);
  refused(['--solo', '--claim-key', TAG_BYTES.toString('hex')], /claim key: .*shc1/);
  // A wallet name or address in its place is refused: only the tag is taken.
  for (const name of ['shear1qqqq', 'she1qqqq', 'ssa1qqqq']) refused(['--solo', '--claim-key', name], /claim key/);
  const c = cfg(['--solo', '--claim-key', TAG]);
  assert.equal(c.solo, true);
  assert.ok(c.claimKey.equals(TAG_BYTES));
  assert.deepEqual(parseClaimKey(TAG), TAG_BYTES);
  assert.deepEqual(parseClaimKey(TAG.toUpperCase()), TAG_BYTES);
});

test('an option that is not known, given twice or without its value is refused', () => {
  refused(['--fast-sync'], /unknown option "--fast-sync"/);
  refused(['--bootstrap', 'x'], /unknown option/);
  refused(['stray'], /unknown option "stray"/);
  refused(['--network', 'testnet', '--network', 'regtest'], /given twice/);
  refused(['--datadir'], /needs a value/);
  refused(['--solo=yes'], /takes no value/);
  refused(['--network', 'testnet-v12'], /is not one of testnet, mainnet, regtest/);
  refused(['--network', 'devnet'], /is not one of/);
});

test('the config file: its keys only, and the command line wins', () => {
  const readFile = (p) => {
    assert.equal(p, 'node.json');
    return JSON.stringify({ network: 'regtest', regtestGenesis: '2026-12-16T00:00:00Z', datadir: '/srv/shear', listen: '127.0.0.1:4000', peers: ['a.example:1'], solo: true, claimKey: TAG });
  };
  const c = cfg(['--config', 'node.json'], { readFile });
  assert.equal(c.network, 'regtest');
  assert.equal(c.datadir, resolve('/srv/shear'));
  assert.deepEqual(c.listen, { host: '127.0.0.1', port: 4000 });
  assert.deepEqual(c.peers, [{ host: 'a.example', port: 1 }]);
  assert.equal(c.solo, true);
  const d = cfg(['--config', 'node.json', '--datadir', '/other', '--peer', 'b.example:2', '--listen', '127.0.0.1:0'], { readFile });
  assert.equal(d.datadir, resolve('/other'));
  assert.deepEqual(d.peers, [{ host: 'b.example', port: 2 }]);
  assert.equal(d.listen.port, 0);
  refused(['--config', 'x'], /unknown key "bootstrap"/, { readFile: () => '{"bootstrap":true}' });
  refused(['--config', 'x'], /not JSON/, { readFile: () => '{' });
  refused(['--config', 'x'], /not an object/, { readFile: () => '[]' });
  refused(['--config', 'x'], /peers is not a list/, { readFile: () => '{"peers":"a:1"}' });
  refused(['--config', 'x'], /solo is not true or false/, { readFile: () => '{"solo":"yes"}' });
  refused(['--config', 'x'], /cannot read/, { readFile: () => { throw new Error('ENOENT'); } });
});

test('nothing is read from the environment', () => {
  const env = { SHEAR_NETWORK: 'regtest', SHEAR_DATA: '/env/data', SHEAR_SEEDS: 'x:1', SHEAR_P2P_PORT: '1' };
  const c = sentinelConfig([], { platform: 'linux', env, home: '/home/user' });
  assert.equal(c.network, 'mainnet');
  assert.equal(c.datadir, resolve('/home/user/.local/share/shear'));
  assert.deepEqual(c.peers, []);
  assert.equal(c.listen.port, NETWORKS.mainnet.port);
});

test('--print-config shows the settings as JSON, the claim key in its shc1 form', () => {
  const c = cfg(['--solo', '--claim-key', TAG, '--print-config']);
  assert.equal(c.printConfig, true);
  const shown = JSON.parse(configText(c));
  assert.equal(shown.claimKey, TAG);
  assert.equal(shown.network, 'mainnet');
  assert.equal(shown.book, 'shear-mainnet-q1');
  assert.equal(Object.hasOwn(shown, 'printConfig'), false);
});

test('the wallet service: on this machine only by default, on its own port per network; it can be moved or turned off', () => {
  for (const [name, net] of Object.entries(NETWORKS)) {
    const c = cfg(['--network', name, ...(name === 'regtest' ? ['--regtest-genesis', '2026-12-01T00:00:00Z'] : [])]);
    assert.deepEqual(c.wallet, { host: '127.0.0.1', port: net.walletPort }, name);
    assert.notEqual(net.walletPort, net.port);
  }
  const ports = Object.values(NETWORKS).flatMap((n) => [n.port, n.walletPort]);
  assert.equal(new Set(ports).size, ports.length, 'no two services of any network share a port');
  assert.deepEqual(cfg(['--wallet-listen', '0.0.0.0:31404']).wallet, { host: '0.0.0.0', port: 31404 });
  assert.equal(cfg(['--no-wallet-service']).wallet, null);
  refused(['--wallet-listen', 'nowhere'], /wallet-listen/);
  refused(['--no-wallet-service', '--wallet-listen', '127.0.0.1:1'], /--wallet-listen.*--no-wallet-service|--no-wallet-service.*--wallet-listen/);
  const file = (o) => ({ readFile: () => JSON.stringify(o) });
  assert.deepEqual(cfg(['--config', 'c.json'], file({ walletListen: '127.0.0.1:31999' })).wallet, { host: '127.0.0.1', port: 31999 });
  assert.equal(cfg(['--config', 'c.json'], file({ walletService: false })).wallet, null);
  refused(['--config', 'c.json'], /walletService/, file({ walletService: 'no' }));
  assert.match(JSON.parse(configText(cfg([]))).wallet.host, /^127\.0\.0\.1$/);
});

test('the miner service: on this machine only by default, on its own port per network; it can be moved or turned off', () => {
  for (const [name, net] of Object.entries(NETWORKS)) {
    const c = cfg(['--network', name, ...(name === 'regtest' ? ['--regtest-genesis', '2026-12-01T00:00:00Z'] : [])]);
    assert.deepEqual(c.miner, { host: '127.0.0.1', port: net.minerPort }, name);
  }
  const ports = Object.values(NETWORKS).flatMap((n) => [n.port, n.walletPort, n.minerPort]);
  assert.equal(new Set(ports).size, ports.length, 'no two services of any network share a port');
  assert.deepEqual(cfg(['--miner-listen', '0.0.0.0:31405']).miner, { host: '0.0.0.0', port: 31405 });
  assert.equal(cfg(['--no-miner-service']).miner, null);
  refused(['--miner-listen', 'nowhere'], /miner-listen/);
  refused(['--no-miner-service', '--miner-listen', '127.0.0.1:1'], /--miner-listen.*--no-miner-service|--no-miner-service.*--miner-listen/);
  const file = (o) => ({ readFile: () => JSON.stringify(o) });
  assert.deepEqual(cfg(['--config', 'c.json'], file({ minerListen: '127.0.0.1:31998' })).miner, { host: '127.0.0.1', port: 31998 });
  assert.equal(cfg(['--config', 'c.json'], file({ minerService: false })).miner, null);
  refused(['--config', 'c.json'], /minerService/, file({ minerService: 'no' }));
  assert.match(JSON.parse(configText(cfg([]))).miner.host, /^127\.0\.0\.1$/);
  assert.match(USAGE, /--miner-listen/);
});

// Owner rulings C-1223 P11 and D2: the default listen port of each public network is the port
// its public seeds listen on, one that is open at the hosts' firewalls, so a node started with
// its defaults can be reached by the others: 30303 on mainnet, 2690 on the testnet. Wallets are
// served on 44044 on mainnet and 2974 on the testnet.
test('the default listen port of each public network is the port its seeds are dialled at: mainnet 30303, testnet 2690', async () => {
  const { readFileSync } = await import('node:fs');
  const { seedsFrom } = await import('../src/seeds.js');
  assert.equal(NETWORKS.mainnet.port, 30303);
  assert.equal(NETWORKS.testnet.port, 2690);
  assert.equal(cfg([]).listen.port, 30303);
  assert.equal(cfg(['--network', 'testnet']).listen.port, 2690);
  const text = readFileSync(new URL('../../config/public_hosts.json', import.meta.url), 'utf8');
  for (const name of ['mainnet', 'testnet']) {
    const seeds = seedsFrom(text, name);
    assert.ok(seeds.length > 0, name);
    for (const s of seeds) assert.equal(s.port, NETWORKS[name].port, name);
  }
  assert.deepEqual([NETWORKS.mainnet.walletPort, NETWORKS.mainnet.minerPort], [44044, 30505]);
  assert.deepEqual([NETWORKS.testnet.walletPort, NETWORKS.testnet.minerPort], [2974, 30405]);
  assert.deepEqual(cfg([]).wallet, { host: '127.0.0.1', port: 44044 });
  assert.deepEqual(cfg(['--network', 'testnet']).wallet, { host: '127.0.0.1', port: 2974 });
  const ports = Object.values(NETWORKS).flatMap((n) => [n.port, n.walletPort, n.minerPort]);
  assert.equal(new Set(ports).size, ports.length, 'no two listeners share a default port');
});

test('own peers are addresses the node keeps a place for: none by default, named on the command line or in the file', () => {
  assert.deepEqual(sentinelConfig([], at).ownPeers, []);
  assert.deepEqual(sentinelConfig(['--own-peer', '127.0.0.1', '--own-peer', '::1', '--own-peer', '127.0.0.1'], at).ownPeers, ['127.0.0.1', '::1']);
  const file = { ...at, readFile: () => '{"ownPeers":["10.0.0.7"]}' };
  assert.deepEqual(sentinelConfig(['--config', 'node.json'], file).ownPeers, ['10.0.0.7']);
  assert.deepEqual(sentinelConfig(['--config', 'node.json', '--own-peer', '127.0.0.1'], file).ownPeers, ['127.0.0.1']);
  for (const bad of ['pool.example', '127.0.0.1:30303', '', '0.0.0.0', '::']) {
    assert.throws(() => sentinelConfig(['--own-peer', bad], at), /own-peer/, bad);
  }
  assert.throws(() => sentinelConfig(['--config', 'node.json'], { ...at, readFile: () => '{"ownPeers":"127.0.0.1"}' }), /ownPeers/);
  assert.throws(() => sentinelConfig(Array(9).fill(0).flatMap((_, i) => ['--own-peer', `10.0.0.${i + 1}`]), at), /own-peer: more than 8/);
  assert.match(USAGE, /--own-peer <address>/);
});

test('the threads of a sync: none named by default, 1 to 64 on the command line or in the file, and the command line wins', () => {
  assert.equal(MAX_SYNC_THREADS, 64);
  assert.equal(cfg([]).syncThreads, null);
  for (const n of [1, 2, 10, 64]) assert.equal(cfg(['--sync-threads', String(n)]).syncThreads, n);
  assert.equal(cfg(['--sync-threads=3']).syncThreads, 3);
  const file = (v) => ({ readFile: () => JSON.stringify({ syncThreads: v }) });
  for (const n of [1, 5, 64]) assert.equal(cfg(['--config', 'c.json'], file(n)).syncThreads, n);
  assert.equal(cfg(['--config', 'c.json', '--sync-threads', '2'], file(5)).syncThreads, 2);
  assert.equal(JSON.parse(configText(cfg(['--sync-threads', '2']))).syncThreads, 2);
  assert.equal(JSON.parse(configText(cfg([]))).syncThreads, null);
  assert.match(USAGE, /--sync-threads <1-64>/);
  assert.match(USAGE, /verifier, syncThreads,/, 'named among the keys of the config file');
});

test('the places for nodes that come: none named by default, 24 to 120 on the command line or in the file, and the command line wins', () => {
  assert.deepEqual([MIN_PLACES, MAX_PLACES], [24, 120]);
  assert.equal(cfg([]).places, null);
  for (const n of [24, 25, 99, 120]) assert.equal(cfg(['--places', String(n)]).places, n);
  assert.equal(cfg(['--places=64']).places, 64);
  const file = (v) => ({ readFile: () => JSON.stringify({ places: v }) });
  for (const n of [24, 120]) assert.equal(cfg(['--config', 'c.json'], file(n)).places, n);
  assert.equal(cfg(['--config', 'c.json', '--places', '30'], file(100)).places, 30);
  assert.equal(JSON.parse(configText(cfg(['--places', '120']))).places, 120);
  assert.match(USAGE, /--places <24-120>/);
  assert.match(USAGE, /syncThreads, places,/, 'named among the keys of the config file');
  for (const text of ['0', '23', '121', '1000', 'x', '24.5', '-24', '+30', '030', ' 30', '1e2']) refused(['--places', text], /places: .*is not a number from 24 to 120/);
  refused(['--places'], /--places needs a value/);
  refused(['--places', '30', '--places', '40'], /--places is given twice/);
  for (const v of [23, 121, 30.5]) refused(['--config', 'c.json'], /places: .*is not a number from 24 to 120/, file(v));
  refused(['--config', 'c.json'], /config file: places is not a whole number/, file('30'));
});

test('the limits of a node with more places: a link\'s part of what the node holds for its peers is what it is by default, and none named changes nothing', () => {
  assert.deepEqual(placesLimits(null, PEER), {});
  assert.deepEqual(placesLimits(24, PEER), { maxPeers: PEER.maxPeers, joinBytes: PEER.joinBytes, serveBytes: PEER.serveBytes });
  const most = placesLimits(120, PEER);
  assert.deepEqual(most, { maxPeers: 128, joinBytes: 4 * PEER.joinBytes, serveBytes: 4 * PEER.serveBytes });
  for (const n of [25, 77, 120]) {
    const l = placesLimits(n, PEER);
    assert.equal(l.maxPeers - PEER.outboundReserve, n);
    assert.ok(Number.isSafeInteger(l.joinBytes) && Number.isSafeInteger(l.serveBytes));
    assert.ok(l.joinBytes / l.maxPeers >= PEER.joinBytes / PEER.maxPeers && l.serveBytes / l.maxPeers >= PEER.serveBytes / PEER.maxPeers, String(n));
  }
});

test('a node with 120 places takes 120 nodes that come, eight of an address group at most, turns the next away, and still dials its own eight', async () => {
  const h = await peerNode(newClock(), { limits: placesLimits(120, PEER) });
  const came = [];
  for (let g = 0; g < 15; g++) for (let i = 1; i <= 8; i++) came.push(await rogue(h, { from: `127.0.${g + 1}.${i}` }));
  await settled(() => h.peers.list().length === 120, 'all greeted');
  const refusals = () => h.events.filter((e) => e.type === 'refused').map((e) => e.reason);
  const ninth = knock(h, '127.0.1.9');
  await settled(() => ninth.closed, 'a ninth of one group is turned away', 5000);
  const next = knock(h, '127.0.16.1');
  await settled(() => next.closed, 'the 121st is turned away', 5000);
  assert.deepEqual([h.peers.list().length, refusals(), came.filter((r) => r.closed).length], [120, ['group', 'full'], 0]);
  for (let i = 0; i < PEER.outboundReserve; i++) await rogue(h, { listen: true });
  assert.equal(h.peers.list().length, 128);
});

test('a number of sync threads that is not a whole number from 1 to 64 is refused', () => {
  for (const text of ['0', '65', '100', 'x', '1.5', '-1', '+2', '02', ' 2', '1e1']) refused(['--sync-threads', text], /sync.threads: .*is not a number from 1 to 64/);
  refused(['--sync-threads'], /--sync-threads needs a value/);
  refused(['--sync-threads='], /--sync-threads needs a value/);
  refused(['--sync-threads', '2', '--sync-threads', '3'], /--sync-threads is given twice/);
  const file = (v) => ({ readFile: () => JSON.stringify({ syncThreads: v }) });
  for (const v of ['8', 1.5, true, null, [2]]) refused(['--config', 'c.json'], /syncThreads is not a whole number/, file(v));
  for (const v of [0, -1, 65]) refused(['--config', 'c.json'], /sync threads: -?\d+ is not a number from 1 to 64/, file(v));
});
