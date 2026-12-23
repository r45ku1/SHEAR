// Mainnet is the network a node is of when none is named (Owner ruling D4), on its pinned
// genesis (D1) with no opening note, on the ports the hosts keep open (D2): 30303 for nodes
// and 44044 for wallets. The testnet, kept beside it, has 2690 and 2974.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { networkOf } from '../src/sentinel.js';
import { sentinelConfig, NETWORKS, DEFAULT_NETWORK, USAGE, networkLabel } from '../src/config.js';
import { seedsFrom } from '../src/seeds.js';
import { QR_NETWORKS, pinnedGenesis } from '../../crypto/qr/params.js';
import { PROOF_PRUNE_DEPTH } from '../../crypto/qr/block.js';
import { blockWork } from '../../crypto/qr/share_dag.js';
import { RESERVE_MAINNET } from '../../crypto/qr/reserve.js';

// The ports the hosts' firewall lets through. It is not ours to change.
const OPEN_PORTS = [22, 53, 80, 443, 1111, 1466, 1474, 1690, 1974, 2690, 2974, 3000, 3334, 4000, 8014, 8080, 8100, 8332, 8545, 10000, 30303, 44044];
const opts = { platform: 'linux', env: {}, home: '/home/user' };

test('mainnet opens on its pinned genesis, with no start given and no opening note', () => {
  const pin = pinnedGenesis('mainnet');
  const opened = networkOf({ network: 'mainnet', book: 'shear-mainnet-q1' });
  assert.equal(opened.name, 'shear-mainnet-q1');
  assert.ok(opened.genesis.id.equals(pin.id));
  assert.equal(opened.genesis.bits, QR_NETWORKS.mainnet.genesisBits);
  assert.equal(opened.genesis.timeMs, 1797811200000n);
  assert.ok(opened.book.equals(pin.book));
  assert.equal(opened.genesisNote ?? null, null);
  assert.equal(opened.genesisPay ?? null, null);
  assert.equal(opened.reserve, RESERVE_MAINNET);
  assert.equal(opened.minPrunedWork, BigInt(PROOF_PRUNE_DEPTH + 1) * blockWork(0x00110000));
});

test('a node started with no option is a mainnet node on 30303, wallets on 44044', () => {
  assert.equal(DEFAULT_NETWORK, 'mainnet');
  const c = sentinelConfig([], opts);
  assert.equal(c.network, 'mainnet');
  assert.equal(c.book, 'shear-mainnet-q1');
  assert.deepEqual(c.listen, { host: '0.0.0.0', port: 30303 });
  assert.deepEqual(c.wallet, { host: '127.0.0.1', port: 44044 });
  assert.equal(c.seeds, true);
  assert.match(USAGE, /default: mainnet/);
  assert.doesNotMatch(USAGE, /default: testnet/);
  // Mainnet shows no testnet label.
  assert.equal(networkLabel('mainnet'), null);
});

test('the testnet, beside it, has 2690 for nodes and 2974 for wallets', () => {
  const c = sentinelConfig(['--network', 'testnet'], opts);
  assert.deepEqual(c.listen, { host: '0.0.0.0', port: 2690 });
  assert.deepEqual(c.wallet, { host: '127.0.0.1', port: 2974 });
});

test('mainnet takes no start of its own: its genesis is the pinned one', () => {
  assert.throws(() => sentinelConfig(['--network', 'mainnet', '--genesis', '2026-12-21T00:00:00Z', '--genesis-pay-file', 'x'], { ...opts, readFile: () => 'x' }), /testnet network only/);
});

test('every port a public network listens on or serves wallets on is one the hosts keep open', () => {
  for (const name of ['mainnet', 'testnet']) {
    const n = NETWORKS[name];
    assert.ok(OPEN_PORTS.includes(n.port), `${name} node port ${n.port}`);
    assert.ok(OPEN_PORTS.includes(n.walletPort), `${name} wallet port ${n.walletPort}`);
    for (const p of [n.port, n.walletPort, n.minerPort]) assert.ok(p !== 30503 && p !== 30504, `${name} uses closed port ${p}`);
  }
  const all = Object.values(NETWORKS).flatMap((n) => [n.port, n.walletPort, n.minerPort]);
  assert.equal(new Set(all).size, all.length, 'no two networks share a port');
});

test('the shipped seeds are dialled at 30303 on mainnet and 2690 on the testnet', () => {
  const text = readFileSync(fileURLToPath(new URL('../../config/public_hosts.json', import.meta.url)), 'utf8');
  const main = seedsFrom(text, 'mainnet');
  assert.equal(main.length, 1);
  assert.equal(main[0].name, 'pool.shear.digital', 'the seed is dialled by name when its address does not answer');
  for (const s of main) assert.equal(s.port, 30303);
  for (const s of seedsFrom(text, 'testnet')) assert.equal(s.port, 2690);
});
