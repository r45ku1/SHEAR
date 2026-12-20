// ShearK-Miner on Shear's Quantum-Immune Ledger Locks: its settings (quill/config.js) and the
// command's refusals (quill/main.js). Nothing here hashes or mines.
import test from 'node:test';
import assert from 'node:assert/strict';
import { join, resolve } from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { randomBytes } from 'node:crypto';
import { encodeClaimTag } from '../../crypto/qr/claim_tag_text.js';
import { NETWORKS } from '../../sentinel/src/config.js';
import { bookId, pinnedGenesis, QR_REGTEST_BOOK } from '../../crypto/qr/params.js';
import { minerConfig, minerBook, MinerConfigError, DEFAULT_WORKER, SHARES_FILE, USAGE } from '../quill/config.js';

const MAIN = fileURLToPath(new URL('../quill/main.js', import.meta.url));
const tagBytes = randomBytes(48);
const tag = encodeClaimTag(tagBytes);
const at = { platform: 'linux', env: {}, home: '/home/tester' };
const cfg = (argv) => minerConfig(argv, at);
const refused = (argv, text) => assert.throws(() => cfg(argv), (e) => e instanceof MinerConfigError && text.test(e.message), argv.join(' '));

test('the miner mines on this machine\'s node by default, under the claim key, as a worker name', () => {
  for (const [name, net] of Object.entries(NETWORKS)) {
    const c = cfg(['--network', name, '--claim-key', tag]);
    assert.deepEqual(c.node, { host: '127.0.0.1', port: net.minerPort });
    assert.ok(c.claimKey.equals(tagBytes));
    assert.equal(c.worker, DEFAULT_WORKER);
    assert.equal(c.shares, resolve(join('/home/tester/.local/share/shear', net.book, SHARES_FILE)));
  }
  // With no network named, it mines on mainnet, on this machine's mainnet node.
  const main = cfg(['--claim-key', tag]);
  assert.equal(main.network, 'mainnet');
  assert.equal(main.book, 'shear-mainnet-q1');
  assert.deepEqual(main.node, { host: '127.0.0.1', port: 30505 });
  assert.equal(main.shares, resolve(join('/home/tester/.local/share/shear', 'shear-mainnet-q1', SHARES_FILE)));
  const c = cfg([`--claim-key=${tag}`, '--node', '10.0.0.5:31405', '--worker', 'rig-7_b', '--shares', '/data/s.jsonl']);
  assert.deepEqual(c.node, { host: '10.0.0.5', port: 31405 });
  assert.equal(c.worker, 'rig-7_b');
  assert.equal(c.shares, resolve('/data/s.jsonl'));
  assert.match(USAGE, /--claim-key/);
});

test('no claim key, a mistyped one, an address or key for a worker name, or an odd option is refused', () => {
  refused([], /--claim-key is needed/);
  refused(['--claim-key', `${tag.slice(0, -1)}${tag.endsWith('q') ? 'p' : 'q'}`], /checksum/);
  refused(['--claim-key', tag, '--worker', 'she1qqqqqqqq'], /worker/);
  refused(['--claim-key', tag, '--worker', '0123456789abcdef0123456789abcdef'], /worker/);
  refused(['--claim-key', tag, '--worker', 'a b'], /worker/);
  refused(['--claim-key', tag, '--network', 'devnet'], /network/);
  refused(['--claim-key', tag, '--node', 'nowhere'], /node/);
  refused(['--claim-key', tag, '--node', '127.0.0.1:0'], /port/);
  refused(['--claim-key', tag, '--stratum', 'x'], /unknown option/);
  refused(['--claim-key', tag, '--claim-key', tag], /twice/);
  refused(['--claim-key'], /needs a value/);
  refused(['--claim-key', '--worker', 'a'], /needs a value/);
});

test('the book of a network: the pinned testnet, the pinned mainnet, and the developer chain', () => {
  assert.ok(minerBook('testnet').equals(pinnedGenesis('testnet').book));
  assert.ok(minerBook('testnet').equals(bookId('shear-testnet-q1', pinnedGenesis('testnet').id)));
  assert.ok(minerBook('mainnet').equals(pinnedGenesis('mainnet').book));
  assert.ok(minerBook('mainnet').equals(bookId('shear-mainnet-q1', pinnedGenesis('mainnet').id)));
  assert.ok(!minerBook('mainnet').equals(minerBook('testnet')));
  assert.ok(minerBook('regtest').equals(QR_REGTEST_BOOK));
  assert.throws(() => minerBook('devnet'), /qr_network/);
});

// No case here starts a miner with a claim key: it would dial this machine's node.
test('the command refuses settings it cannot take with 2, and its help names mainnet as the default', () => {
  const run = (args) => spawnSync(process.execPath, [MAIN, ...args], { encoding: 'utf8', timeout: 60_000 });
  const none = run([]);
  assert.equal(none.status, 2, none.stderr);
  assert.match(none.stderr, /--claim-key is needed/);
  const help = run(['--help']);
  assert.equal(help.status, 0, help.stderr);
  assert.match(help.stdout, /Shear's Quantum-Immune Ledger Locks/);
  // Mainnet, the default network, has no corner label: the help starts with the usage.
  assert.equal(help.stdout.split('\n')[0], "ShearK-Miner: mining Shear's Quantum-Immune Ledger Locks on your own node, or on a pool.");
  assert.doesNotMatch(help.stdout, /Public Testnet/);
  assert.match(help.stdout, /default: mainnet/);
});
