// README.md for the live mainnet, Continuum 11.3.2, Shear Sentinel 11.3.1 and ShearK-Miner 11.2.0.
// Each figure the README gives is read from the code that sets it, each command it shows is parsed by the program it starts, and the words and
// forms public copy must not carry are refused.
import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

import { NETWORKS, DEFAULT_NETWORK, sentinelConfig } from '../sentinel/src/config.js';
import { minerConfig } from '../sheark-miner/quill/config.js';
import { encodeClaimTag } from '../crypto/qr/claim_tag_text.js';
import { QR_NETWORKS } from '../crypto/qr/params.js';
import { BLOCKS_PER_DAY, RESERVE_MAINNET, RESERVE_PERIODS } from '../crypto/qr/reserve.js';
import { BLOCK_INTERVAL_MS } from '../crypto/qr/difficulty.js';

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), '..');
const read = (rel) => fs.readFileSync(path.join(root, rel), 'utf8');
const readme = read('README.md');
const lines = readme.split('\n');

const WALLET = '11.3.0';
const SENTINEL = '11.3.1';
const MINER = '11.2.0';
const POOL = 'pool.shear.digital:3334';
const TAG = encodeClaimTag(Buffer.alloc(48, 0xab));
const at = { platform: 'linux', env: {}, home: '/home/user' };
const grouped = (n) => n.toLocaleString('en-US');

// The command lines of the README's code blocks that start the given launcher, as argv.
function commands(launcher) {
  const out = [];
  let fenced = false;
  for (const line of lines) {
    if (/^```/.test(line)) {
      fenced = !fenced;
      continue;
    }
    if (!fenced) continue;
    const words = line.trim().split(/\s+/);
    if (words[0] !== `./${launcher}`) continue;
    out.push(words.slice(1).map((w) => (w === 'shc1...' ? TAG : w)));
  }
  return out;
}

describe('README.md: the live mainnet, each program at its version', () => {
  it('names the network every program joins with no option, and its ports', () => {
    const mainnet = NETWORKS[DEFAULT_NETWORK];
    assert.equal(DEFAULT_NETWORK, 'mainnet');
    assert.equal(mainnet.book, QR_NETWORKS.mainnet.name);
    assert.match(readme, new RegExp(`\`${QR_NETWORKS.mainnet.name}\``));
    for (const port of [mainnet.port, mainnet.walletPort, mainnet.minerPort]) {
      assert.match(readme, new RegExp(`\\b${port}\\b`), `README names port ${port}`);
    }
    assert.match(readme, /0 SHE, no premine/);
    assert.match(readme, /ADMITv3/);
    assert.match(readme, /Shear's Quantum-Immune Ledger Locks/);
  });

  it('gives the release the tree carries, from the latest release page in both homes', () => {
    assert.equal(JSON.parse(read('sentinel/package.json')).version, SENTINEL);
    assert.equal(JSON.parse(read('sheark-miner/quill/package.json')).version, MINER);
    assert.match(read('wallet/pubspec.yaml'), new RegExp(`^version: ${WALLET.replace(/\./g, '\\.')}\\+`, 'm'));
    // (The wallet's version in the sentence is not the pubspec's: that stayed at 11.3.0 for the
    // wallet that went out as 11.3.2. It is the figure the wallet itself shows, kWalletRelease in
    // wallet/lib/main.dart, and the one in the wallet's four file names below.)
    const said = readme.match(/^Continuum (\d+\.\d+\.\d+), Shear Sentinel 11\.3\.1 and ShearK-Miner 11\.2\.0 are on the latest release page/m);
    assert.ok(said, 'the sentence on the versions');
    const shown = read('wallet/lib/main.dart').match(/^const kWalletRelease = '(\d+\.\d+\.\d+)';\r?$/m);
    assert.ok(shown, 'the figure the wallet shows');
    assert.equal(said[1], shown[1], 'the sentence names the version the wallet shows');
    const walletFiles = [...readme.matchAll(/`shear-wallet-([^`]*?)-(windows\.zip|linux\.zip|archlinux\.zip|android\.apk)`/g)];
    assert.equal(walletFiles.length, 4, 'four wallet files');
    // (The 11.3.2 wallet's files went out with 11.3 in their names, and that release stays as it
    // is: the table gives the names a reader finds on the release page, and a sentence says so.)
    for (const [name, version] of walletFiles) assert.equal(version, '11.3', `${name} is named as the release page names it`);
    assert.equal(said[1], '11.3.2');
    assert.ok(readme.includes('The 11.3.2 wallet files carry 11.3 in their names.'), 'the sentence on the wallet files\' names');
    assert.ok(readme.includes('https://git.shear.digital/russell/SHEAR/releases/latest'), 'Forgejo latest release');
    assert.ok(readme.includes('https://github.com/r45ku1/SHEAR/releases/latest'), 'GitHub latest release');
    assert.doesNotMatch(readme, /releases\/download\//, 'no per-file links: file names carry the version');
    assert.match(readme, /SHA256SUMS\.txt/);
    assert.match(readme, /sha256sum -c/);
    for (const asset of ['shear-wallet-11.3-windows.zip', 'shear-wallet-11.3-linux.zip', 'shear-wallet-11.3-archlinux.zip', 'shear-wallet-11.3-android.apk', 'shear-sentinel_11.3.1_amd64.deb', 'ShearK-Miner-11.2.0-win-x64.zip']) {
      assert.ok(readme.includes(asset), `README names ${asset}`);
    }
    // (Every other file it names carries a full three-part version.)
    const others = readme.replace(/`shear-wallet-11\.3-(windows\.zip|linux\.zip|archlinux\.zip|android\.apk)`/g, '');
    assert.doesNotMatch(others, /`[A-Za-z][\w-]*[-_]\d+\.\d+[-_][^`]*`/, 'no other file name with a two-part version');
  });

  it('shows a pool command that the miner takes as TLS to the public pool', () => {
    const pool = commands('shear-k').filter((argv) => argv.includes('--pool'));
    assert.equal(pool.length, 1, 'one pool command');
    assert.ok(pool[0].includes(POOL), `the pool command names ${POOL}`);
    const cfg = minerConfig(pool[0], at);
    assert.equal(cfg.network, 'mainnet');
    assert.deepEqual({ host: cfg.pool.host, port: cfg.pool.port, tls: cfg.pool.tls }, { host: 'pool.shear.digital', port: 3334, tls: true });
    assert.match(readme, /--claim-key shc1\.\.\./);
  });

  it('shows own-node mining commands that the node and the miner take', () => {
    const own = commands('shear-k').filter((argv) => !argv.includes('--pool'));
    assert.equal(own.length, 1, 'one own-node miner command');
    const cfg = minerConfig(own[0], at);
    assert.deepEqual({ ...cfg.node }, { host: '127.0.0.1', port: NETWORKS.mainnet.minerPort });
    assert.equal(cfg.pool, null);
    const node = commands('shear-sentinel');
    assert.ok(node.some((argv) => argv.length === 0), 'a plain start');
    const solo = node.filter((argv) => argv.includes('--solo'));
    assert.equal(solo.length, 1, 'one solo command');
    const s = sentinelConfig(solo[0], at);
    assert.equal(s.solo, true);
    assert.equal(s.network, 'mainnet');
  });

  it('states the mainnet Reserve epoch and the block time the code sets, in the ruled words', () => {
    assert.equal(BLOCK_INTERVAL_MS, 90_000n);
    assert.match(readme, /\b90 s(econds)?\b/);
    const days = RESERVE_MAINNET.epochBlocks / BLOCKS_PER_DAY;
    const period = RESERVE_MAINNET.epochBlocks / RESERVE_PERIODS;
    assert.equal(days, 150);
    for (const want of [`${days} days`, `${grouped(RESERVE_MAINNET.epochBlocks)} blocks`, `${RESERVE_PERIODS} periods of ${grouped(period)} blocks`]) {
      assert.ok(readme.includes(want), `README says ${want}`);
    }
    assert.match(readme, /stake claim/);
    assert.match(readme, /locked return/);
    assert.doesNotMatch(readme, /\binterest\b|\bearn(s|ed|ing|ings)?\b|\byield\b|\bannual\b|\bAPR\b/i);
    for (const line of lines.filter((l) => /\bReserve\b|\block(s|ed)?\b|stake claim|withdraw/i.test(l))) {
      assert.doesNotMatch(line, /\brewards?\b|\bbanks?\b|policy rate|base rate/i, line);
    }
  });

  it('carries none of the stale v12 text', () => {
    for (const re of [/node\/src\/node\.js/, /shear-testnet-v1\d/, /\b18332\b/, /\b19\.0\b/, /Sentinel v19/, /\b0\.72\b/, /\b1111\b/, /stratum/i, /ShearK-Miner 3\.1/, /crypto\/randomx\/audits/]) {
      assert.doesNotMatch(readme, re);
    }
  });

  it('carries no banned name, date, address, path or figure', () => {
    const banned = [
      /\bQUILL\b/i, /\bDEX\b/i,
      /\b(19|20)\d{2}-\d{2}-\d{2}/, /\b20\d{2}\b/,
      /\b(January|February|March|April|May|June|July|August|September|October|November|December) \d/,
      /\b\d{1,2}(st|nd|rd|th)? (January|February|March|April|May|June|July|August|September|October|November|December)\b/,
      /\broadmap\b/i, /\bcoming soon\b/i,
      /\b\d{1,3}(\.\d{1,3}){3}\b/,
      /[\w.+-]+@[\w-]+\.[\w.-]+/,
      /\/root\/|\/home\/|\/Users\/|[A-Za-z]:\\/,
      /\$\s?\d|\bUSD\b|\bEUR\b|\b[kKMGT]?[HR]\/s\b|\bheight \d/,
      /Privacy ?VPN/i,
      /Generated with|Co-Authored-By|Claude/i,
    ];
    for (const re of banned) assert.doesNotMatch(readme, re);
  });

  it('names the testnet on one developer line only', () => {
    const testnet = lines.filter((l) => /testnet/i.test(l));
    assert.ok(testnet.length <= 1, testnet.join('\n'));
    for (const l of testnet) assert.match(l, /--network testnet/);
  });
});
