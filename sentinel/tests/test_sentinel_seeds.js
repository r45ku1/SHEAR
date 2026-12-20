// Shear Sentinel: how a node finds its first peers (Owner ruling C-1039, PL-1 B): the peers
// its operator names, and a short list of seeds that ships with the node, read from the one
// public file (config/public_hosts.json). Seeds are dialled at start and whenever the node has
// too few peers it dialled. No node tells another of third nodes (that is C, a later job).
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

import { seedsFrom, toDial, ownAddresses, SEED_NETWORKS } from '../src/seeds.js';
import { NETWORKS, sentinelConfig } from '../src/config.js';

const HERE = dirname(fileURLToPath(import.meta.url));
const PUBLIC = readFileSync(join(HERE, '..', '..', 'config', 'public_hosts.json'), 'utf8');
const doc = (hosts) => JSON.stringify({ _comment: 'x', hosts });

test('the seeds are the public file\'s hosts, at the port the file names for the network, and nothing else', () => {
  const listed = JSON.parse(PUBLIC).hosts;
  const seeds = seedsFrom(PUBLIC, 'testnet');
  assert.equal(seeds.length, listed.length);
  assert.deepEqual(seeds.map((s) => s.host), listed.map((h) => h.address));
  // The public testnet's nodes listen for other nodes on one port, the port a node of your own
  // listens on by default too (Owner ruling C-1223 P11): the file names it, for every host,
  // and a node started with no option dials it.
  const ports = new Set(listed.map((h) => h.ports?.testnet));
  assert.equal(ports.size, 1);
  const [port] = ports;
  assert.ok(Number.isInteger(port), 'the file names the testnet port of its hosts');
  assert.equal(port, NETWORKS.testnet.port);
  for (const s of seeds) assert.equal(s.port, port);
});

test('a host with no port for a network is dialled at the network\'s own port; a port that is named is the one dialled', () => {
  const a = { address: '192.0.2.1' };
  const b = { address: '192.0.2.2', ports: { testnet: 40000 } };
  const c = { address: '192.0.2.3', ports: { testnet: 1, mainnet: 65535 } };
  assert.deepEqual(seedsFrom(doc([a, b, c]), 'testnet').map((s) => s.port), [NETWORKS.testnet.port, 40000, 1]);
  assert.deepEqual(seedsFrom(doc([a, b, c]), 'mainnet').map((s) => s.port), [NETWORKS.mainnet.port, NETWORKS.mainnet.port, 65535]);
  assert.deepEqual(seedsFrom(doc([{ address: '192.0.2.1', ports: {} }]), 'testnet'), [{ host: '192.0.2.1', port: NETWORKS.testnet.port }]);
  const bad = (ports, why) => assert.throws(() => seedsFrom(doc([{ address: '192.0.2.1', ports }]), 'testnet'), new RegExp(why), JSON.stringify(ports));
  bad(null, 'host 0: ports is not a port for each network');
  bad([30000], 'host 0: ports is not a port for each network');
  bad('30000', 'host 0: ports is not a port for each network');
  bad({ regtest: 30000 }, 'host 0: ports names "regtest", which has no seeds');
  bad({ devnet: 30000 }, 'host 0: ports names "devnet", which has no seeds');
  for (const port of [0, 65536, -1, 1.5, '30000', null, true]) {
    bad({ testnet: port }, 'host 0: the testnet port is not a port');
    // A port of the other network is checked too: a bad file is refused whole.
    bad({ mainnet: port }, 'host 0: the mainnet port is not a port');
  }
});

test('a developer chain has no seeds; only the networks of SEED_NETWORKS have them', () => {
  assert.deepEqual(seedsFrom(PUBLIC, 'regtest'), []);
  assert.deepEqual([...SEED_NETWORKS].sort(), ['mainnet', 'testnet']);
  // No mainnet port is named yet: a mainnet seed is dialled at mainnet's own port.
  assert.equal(seedsFrom(PUBLIC, 'mainnet')[0].port, NETWORKS.mainnet.port);
});

test('a public file that is not what it should be gives no seeds, and says why', () => {
  const bad = (text, why) => assert.throws(() => seedsFrom(text, 'testnet'), new RegExp(why));
  bad('{', 'not JSON');
  bad('[]', 'no hosts list');
  bad(doc('x'), 'no hosts list');
  bad(doc([{ alias: 'a' }]), 'host 0 has no address');
  bad(doc([{ address: 'seed.example' }]), 'host 0: "seed.example" is not an IP address');
  bad(doc([{ address: '10.0.0.1:30403' }]), 'is not an IP address');
  bad(doc([{ address: '192.0.2.4' }, { address: '192.0.2.4' }]), 'listed twice');
  bad(doc(Array.from({ length: 17 }, (_, i) => ({ address: `192.0.2.${i}` }))), 'more than 16');
  assert.deepEqual(seedsFrom(doc([{ address: '2001:db8::1' }]), 'testnet'), [{ host: '2001:db8::1', port: NETWORKS.testnet.port }]);
});

test('what to dial: named peers always, seeds only while too few dialled peers are up, never this machine', () => {
  const named = [{ host: 'n.example', port: 1 }];
  const seeds = [{ host: '192.0.2.4', port: 30403 }, { host: '198.51.100.8', port: 30403 }, { host: '203.0.113.9', port: 30403 }];
  const own = new Set(['203.0.113.9']);
  // At start: nothing up, every named peer and every seed but this machine's own address.
  assert.deepEqual(toDial({ named, seeds, up: [], outbound: 0, want: 8, own }), [named[0], seeds[0], seeds[1]]);
  // What is up already is not dialled again.
  assert.deepEqual(toDial({ named, seeds, up: ['n.example:1', '192.0.2.4:30403'], outbound: 2, want: 8, own }), [seeds[1]]);
  // Enough dialled peers: the seeds are left alone, a named peer that is down is still dialled.
  assert.deepEqual(toDial({ named, seeds, up: [], outbound: 8, want: 8, own }), [named[0]]);
  // A named peer that is also a seed is dialled once.
  assert.deepEqual(toDial({ named: [seeds[0]], seeds, up: [], outbound: 0, want: 8, own }), [seeds[0], seeds[1]]);
  // A peer the operator names on this machine (a second node beside this one) is dialled: only
  // the seeds are kept from dialling this machine.
  const local = [{ host: '127.0.0.1', port: 30604 }, { host: '203.0.113.9', port: 30404 }];
  assert.deepEqual(toDial({ named: local, seeds: [], up: [], outbound: 0, want: 8, own: new Set(['127.0.0.1', '203.0.113.9']) }), local);
});

test('this machine\'s own addresses are found, so a seed never dials itself', () => {
  const own = ownAddresses(() => ({ lo: [{ address: '127.0.0.1' }], eth0: [{ address: '192.0.2.4' }, { address: 'fe80::1%eth0' }] }));
  assert.ok(own.has('192.0.2.4') && own.has('127.0.0.1') && own.has('fe80::1'));
});

test('a node whose interfaces cannot be read still starts: only loopback counts as its own', () => {
  // Under a service sandbox that does not allow netlink sockets, os.networkInterfaces() throws.
  const own = ownAddresses(() => { throw new Error('EAFNOSUPPORT'); });
  assert.deepEqual([...own].sort(), ['127.0.0.1', '::1']);
});

test('--no-seeds turns the seeds off; the config file can too', () => {
  const at = { platform: 'linux', env: {}, home: '/home/user' };
  assert.equal(sentinelConfig([], at).seeds, true);
  assert.equal(sentinelConfig(['--no-seeds'], at).seeds, false);
  assert.equal(sentinelConfig(['--config', 'c'], { ...at, readFile: () => '{"seeds":false}' }).seeds, false);
  assert.throws(() => sentinelConfig(['--config', 'c'], { ...at, readFile: () => '{"seeds":"no"}' }), /seeds is not true or false/);
  // A developer chain never has seeds, whatever is asked.
  assert.equal(sentinelConfig(['--network', 'regtest', '--regtest-genesis', '2026-12-16T00:00:00Z'], at).seeds, false);
});
