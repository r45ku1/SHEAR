// The public web templates on mainnet (shear-mainnet-q1): the site, the pool UI, the explorer and
// the mempool. No countdown, no testnet banner, pill or notice, no stale testnet book or port as
// the default, no QUILL or DEX word, no date in the copy, and every Sentinel or ShearK-Miner
// command written with options those programs have. The miner how-to is ShearK-Miner on the public
// pool (pool.shear.digital:3334, TLS) with the wallet's claim key; the boot/snapshot page is
// retired; the block pot's epoch is the code's; the wallet reads a local Sentinel or a public or
// added node. Every product version is the published 11.2.0 release, and the download pages point
// at its latest-release page in both homes.
import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';
import { USAGE as SENTINEL_USAGE, NETWORKS, DEFAULT_NETWORK } from '../sentinel/src/config.js';
import { USAGE as MINER_USAGE, minerConfig } from '../sheark-miner/quill/config.js';
import { encodeClaimTag } from '../crypto/qr/claim_tag_text.js';
import { reserveSettings, BLOCKS_PER_DAY, RESERVE_PERIODS } from '../crypto/qr/reserve.js';
import { potRho, POT_START_RHO, POT_STEP_RHO, POT_FLOOR_RHO } from '../crypto/qr/payout.js';

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), '..');
const read = (rel) => fs.readFileSync(path.join(root, rel), 'utf8');

const MAINNET = 'shear-mainnet-q1';

// The templates the public hosts serve. site/whitepaper is the published paper and has its own
// tests; dag/index.html is the BluNotes page as blunote.shear.digital serves it (the same file as
// site/dag/index.html).
const PAGES = [
  'site/index.html',
  'site/get-started.html',
  'site/mine.html',
  'site/network.html',
  'site/governance.html',
  'site/dag/index.html',
  'dag/index.html',
  'site/docs/index.html',
  'site/docs/content.js',
  'site/miner/index.html',
  'site/node/index.html',
  'site/p2p/index.html',
  'site/r2r/index.html',
  'site/b2b/index.html',
  'site/wallet/index.html',
  'site/js/site.js',
  'site/shared/site-identity.js',
  'pool/public/index.html',
  'pool/public/miner.html',
  'pool/public/explorer.html',
  'pool/public/pool-theme.css',
  'explorer/explorer.html',
  'mempool/index.html',
];
const CHROME = ['site', 'pool/public', 'explorer', 'mempool'].flatMap((dir) => [
  `${dir}/shared/shear-chrome.js`,
  `${dir}/shared/shear-chrome.css`,
]);
const ALL = [...PAGES, ...CHROME];

// The one labelled testnet section: the docs page "Testnet". Testnet names and ports may stand
// there and nowhere else.
function outsideTestnetSection(rel, text) {
  if (rel !== 'site/docs/content.js') return text;
  const start = text.indexOf('  P.testnet = {');
  assert.ok(start > 0, 'the docs keep a labelled Testnet page');
  const end = text.indexOf('\n  };', start);
  assert.ok(end > start);
  return text.slice(0, start) + text.slice(end);
}

function testnetSection() {
  const text = read('site/docs/content.js');
  const start = text.indexOf('  P.testnet = {');
  return text.slice(start, text.indexOf('\n  };', start));
}

function offending(re, { section = false } = {}) {
  const hits = [];
  for (const rel of ALL) {
    const text = section ? read(rel) : outsideTestnetSection(rel, read(rel));
    const g = new RegExp(re.source, re.flags.includes('g') ? re.flags : `${re.flags}g`);
    for (const m of text.matchAll(g)) {
      const line = text.slice(0, m.index).split('\n').length;
      hits.push(`${rel}:${line}: ${m[0]}`);
    }
  }
  return hits;
}

describe('public web templates on mainnet', () => {
  it('carry no pre-launch countdown: no markup, script or style for one', () => {
    assert.deepEqual(offending(/countdown|launch-clock|time-to-launch/i, { section: true }), []);
  });

  it('carry no testnet banner, testnet word or testnet pill, and no hook for one', () => {
    assert.deepEqual(offending(/testnet-banner|testnet-word|data-testnet-pill|testnetPill|shear-chrome-pill|applyNetwork/, { section: true }), []);
  });

  it('carry no testnet or pre-launch notice', () => {
    const notice = /Testnet pages|Testnet only|Public Testnet|Testnet Continuum|Shear testnet|live on testnet|live · testnet|Start on testnet|This is testnet|this testnet|on testnet|testnet balances|not mainnet|before mainnet|planned for mainnet|practice run|pre-?launch|coming soon|no value|Testnet vs mainnet/i;
    assert.deepEqual(offending(notice), []);
  });

  it('never say QUILL or DEX, and name the ledger in full', () => {
    assert.deepEqual(offending(/\bquill\b(?!\/)|\bDEX\b/i, { section: true }), []);
    assert.deepEqual(offending(/(?<!Shear's )Quantum-Immune Ledger Locks|Quantum-Immune Ledger(?! Locks)/, { section: true }), []);
  });

  it('name no stale testnet book, no old node program and no testnet port outside the labelled testnet section', () => {
    assert.deepEqual(offending(/shear-testnet-v\d+|testnet-v\d+/, { section: true }), []);
    assert.deepEqual(offending(/\b3050[34]\b/, { section: true }), []);
    assert.deepEqual(offending(/\b(2690|2974|30405)\b/), []);
    assert.deepEqual(offending(/--network[ =]testnet|shear-testnet-q1/), []);
    assert.deepEqual(offending(/\b18332\b/, { section: true }), []);
    // The v12 node program is not in this tree: no page may tell anyone to run it.
    assert.equal(fs.existsSync(path.join(root, 'node/src/node.js')), false);
    assert.deepEqual(offending(/node\/src\/node\.js|SHEAR_NETWORK=|npm run solo/, { section: true }), []);
  });

  it('name mainnet as the default network wherever a page names one before live data arrives', () => {
    assert.equal(DEFAULT_NETWORK, 'mainnet');
    assert.equal(NETWORKS.mainnet.book, MAINNET);
    assert.equal(NETWORKS.mainnet.port, 30303);
    assert.equal(NETWORKS.mainnet.walletPort, 44044);
    const fallbacks = [];
    const painted = [];
    for (const rel of ALL) {
      const text = read(rel);
      for (const m of text.matchAll(/data-network-fallback="([^"]*)"/g)) fallbacks.push(`${rel} ${m[1]}`);
      for (const m of text.matchAll(/data-shear-network>([^<]*)</g)) painted.push(`${rel} ${m[1]}`);
      for (const m of text.matchAll(/(?:\|\||magic:|FALLBACK_NET =)\s*'(shear-[a-z0-9-]+)'/g)) painted.push(`${rel} ${m[1]}`);
    }
    assert.ok(fallbacks.length >= 8, fallbacks.join('\n'));
    assert.ok(painted.length >= 10, painted.join('\n'));
    assert.deepEqual([...fallbacks, ...painted].filter((s) => !s.endsWith(` ${MAINNET}`)), []);
    assert.match(read('site/shared/site-identity.js'), /var FALLBACK_NET = 'shear-mainnet-q1';/);
    assert.match(read('pool/public/index.html'), /id="network">shear-mainnet-q1</);
  });

  it('put no date in the copy', () => {
    const month = '(?:January|February|March|April|May|June|July|August|September|October|November|December)';
    const dates = new RegExp(`\\b\\d{1,2} ${month},? 20\\d\\d\\b|\\b${month} \\d{1,2},? 20\\d\\d\\b|\\b${month} 20\\d\\d\\b|\\bQ[1-4] 20\\d\\d\\b|\\b20\\d\\d-\\d\\d-\\d\\d\\b`);
    // Copy only: a code comment (/* */ or <!-- -->) is not served as text.
    const hits = [];
    for (const rel of ALL) {
      const text = read(rel).replace(/\/\*[\s\S]*?\*\//g, '').replace(/<!--[\s\S]*?-->/g, '');
      for (const m of text.matchAll(new RegExp(dates.source, 'g'))) hits.push(`${rel}: ${m[0]}`);
    }
    assert.deepEqual(hits, []);
  });

  it('write each Sentinel and ShearK-Miner command with options the program has', () => {
    const optionsOf = (usage) => new Set([...usage.matchAll(/--[a-z][a-z-]*/g)].map((m) => m[0]));
    const sentinel = optionsOf(SENTINEL_USAGE);
    const miner = optionsOf(MINER_USAGE);
    const bad = [];
    let commands = 0;
    for (const rel of ALL) {
      for (const line of read(rel).split(/\n|\\n/)) {
        const s = line.match(/(?:sentinel\/bin\/shear-sentinel\.js|\.\/shear-sentinel|shear-sentinel\.cmd)\b(.*)$/);
        const k = line.match(/(?:sheark-miner\/quill\/main\.js|\.\/shear-k|shear-k\.cmd)\b(.*)$/);
        for (const [hit, known] of [[s, sentinel], [k, miner]]) {
          if (!hit) continue;
          commands += 1;
          for (const opt of hit[1].replace(/<[^>]*>/g, ' ').matchAll(/--[a-z][a-z-]*/g)) {
            if (!known.has(opt[0])) bad.push(`${rel}: ${opt[0]} in ${line.trim()}`);
          }
        }
      }
    }
    assert.deepEqual(bad, []);
    assert.ok(commands >= 4, `the node how-to names the Sentinel (${commands} commands)`);
    assert.match(read('site/node/index.html'), /node sentinel\/bin\/shear-sentinel\.js --print-config/);
    assert.match(read('site/docs/content.js'), /node sentinel\/bin\/shear-sentinel\.js/);
  });

  it('keep the Reserve in the legal words: stake claim and locked return, never reward, interest or yield', () => {
    const banned = /\b(rewards?|interest|earns?|earned|earning|yield|annual|APR|APY)\b/i;
    const bad = [];
    for (const rel of ALL) {
      // A sentence, or a table cell: each tag ends one.
      for (const sentence of read(rel).replace(/<[^>]+>/g, '\n').split(/(?<=[.!?])\s+|\n/)) {
        if (/Reserve|locked return|stake claim/.test(sentence) && banned.test(sentence)) bad.push(`${rel}: ${sentence.trim().slice(0, 160)}`);
      }
    }
    assert.deepEqual(bad, []);
  });

  it('keep a labelled testnet section that names the testnet ports, as the Sentinel has them', () => {
    const section = testnetSection();
    assert.match(section, /title: 'Testnet'/);
    assert.match(section, /<code>--network testnet<\/code>/);
    assert.match(section, new RegExp(`port ${NETWORKS.testnet.port}\\b`));
    assert.match(section, new RegExp(`port ${NETWORKS.testnet.walletPort}\\b`));
    assert.match(section, /shear-mainnet-q1/);
  });
});

// Copy as a reader sees it: no code comment (/* */, <!-- --> or a // line comment).
function copyOf(rel) {
  return read(rel)
    .replace(/\/\*[\s\S]*?\*\//g, '')
    .replace(/<!--[\s\S]*?-->/g, '')
    .replace(/(^|[\s;{}])\/\/[^\n]*/g, '$1');
}

// One docs page of site/docs/content.js, by its id.
function docsPage(id) {
  const text = read('site/docs/content.js');
  const head = /^[a-z]+$/.test(id) ? `  P.${id} = {` : `  P['${id}'] = {`;
  const start = text.indexOf(head);
  assert.ok(start > 0, `the docs keep the page ${id}`);
  return text.slice(start, text.indexOf('\n  };', start));
}

// A Dart string constant, as the app shows it: its adjacent literals joined.
function dartString(rel, name) {
  const m = read(rel).match(new RegExp(`const String ${name} =\\s*((?:'(?:[^'\\\\]|\\\\.)*'\\s*)+);`));
  assert.ok(m, `${rel} defines ${name}`);
  return [...m[1].matchAll(/'((?:[^'\\]|\\.)*)'/g)].map((x) => x[1].replace(/\\'/g, "'")).join('');
}

const MINER_HOWTO = ['site/miner/index.html', 'site/mine.html', 'site/node/index.html', 'pool/public/index.html'];
const POOL_COMMAND = /(?:\.\/shear-k|shear-k\.cmd) --claim-key shc1(?:\.\.\.|…) --pool pool\.shear\.digital:3334 --tls --worker rig1/;

describe('the miner how-to on mainnet: ShearK-Miner on the public pool with the wallet claim key', () => {
  it('carries no stratum, ssa1 login, --user, --threads, --selftest or ShearK 3.1 instruction', () => {
    assert.deepEqual(offending(/stratum/i, { section: true }), []);
    assert.deepEqual(offending(/--user\b|--threads\b|--selftest\b|--backend\b|--tls-pin|--tls-insecure|YOUR_SSA1|ShearK(?:-Miner)? 3\.1|ShearK Miner 3\.1|Pin 3\.1|The 3\.1 prebuilt|Miner 3\.1|ShearK-Miner\.exe|\.\/ShearK-Miner\b|ssa1\.worker/, { section: true }), []);
    // No ssa1 dest, and no Copy dest, is a miner's login, a pool's or a mining destination.
    const bad = [];
    for (const rel of ALL) {
      const text = copyOf(rel).replace(/<[^>]+>/g, ' ');
      for (const sentence of text.split(/(?<=[.!?])\s+|\n|\\n|'\s*\+\s*'/)) {
        if (/ssa1|Copy dest/.test(sentence) && /\b(?:log ?in|miners?|mine|pool|ShearK|hasher)\b|mining (?:destination|mailbox|login)/i.test(sentence)) bad.push(`${rel}: ${sentence.trim().slice(0, 160)}`);
      }
    }
    assert.deepEqual(bad, []);
  });

  it('names pool.shear.digital:3334 with --tls and the shc1 claim key, as the miner takes them', () => {
    // The miner's own help: the claim key, the pool, TLS, the pickup key, the fee limit, the worker.
    for (const opt of ['--claim-key <shc1...>', '--pool <host:port>', '--tls', '--pickup-key <shp1...>', '--max-fee <percent>', '--worker <name>']) {
      assert.ok(MINER_USAGE.includes(opt), opt);
    }
    assert.match(MINER_USAGE, /Port 443 is always TLS/);
    for (const rel of MINER_HOWTO) assert.match(read(rel), POOL_COMMAND, rel);
    assert.match(docsPage('mine'), POOL_COMMAND);
    // Every command for the public pool carries --tls: its port is not 443.
    const plain = [];
    for (const rel of ALL) {
      for (const line of read(rel).split(/\n|\\n/)) {
        if (/--pool[ =]pool\.shear\.digital/.test(line) && !/--pool[ =]pool\.shear\.digital:3334 --tls\b/.test(line)) plain.push(`${rel}: ${line.trim()}`);
      }
    }
    assert.deepEqual(plain, []);
    // The command as a page writes it is one the miner takes: mainnet, the public pool, TLS on.
    const claim = encodeClaimTag(randomBytes(48));
    for (const rel of MINER_HOWTO) {
      const words = read(rel).match(POOL_COMMAND)[0].split(' ').slice(1).map((w) => (/^shc1/.test(w) ? claim : w));
      const c = minerConfig(words, { env: {}, home: root, platform: 'linux' });
      assert.equal(c.network, 'mainnet', rel);
      assert.deepEqual({ ...c.pool }, { host: 'pool.shear.digital', port: 3334, tls: true }, rel);
      assert.equal(c.worker, 'rig1', rel);
      // Without --tls the miner would connect in the clear.
      assert.equal(minerConfig(words.filter((w) => w !== '--tls'), { env: {}, home: root, platform: 'linux' }).pool.tls, false);
    }
    assert.match(docsPage('mine'), /<code>shp1/);
    assert.match(docsPage('mine'), /--max-fee/);
    assert.match(docsPage('mine'), /never an address/);
  });
});

describe('the boot/snapshot page is retired for mainnet', () => {
  it('has no page, no manifest or lock row, no link and no snapshot or bootstrap copy', () => {
    // No file under site/boot (deploy/install_fonts.sh still names the folder, so a fonts run may
    // leave it empty).
    const files = (dir) => (fs.existsSync(dir) ? fs.readdirSync(dir, { withFileTypes: true }).flatMap((e) => (e.isDirectory() ? files(path.join(dir, e.name)) : [path.join(dir, e.name)])) : []);
    assert.deepEqual(files(path.join(root, 'site/boot')), []);
    assert.equal(fs.existsSync(path.join(root, 'site/tests/test_boot_page.js')), false);
    const manifest = JSON.parse(read('site/snapshot-manifest.json'));
    assert.deepEqual(manifest.pages.filter((p) => /boot/.test(p.url) || /boot/.test(p.file)), []);
    const lock = JSON.parse(read('site/template-lock.json'));
    assert.deepEqual([lock.pages, lock.css, lock.chrome].flatMap((o) => Object.keys(o)).filter((k) => k.includes('/boot/')), []);
    const hits = [];
    for (const rel of ALL) {
      for (const m of copyOf(rel).matchAll(/boot\.shear\.digital|\/boot\/|--bootstrap|\bsnapshots?\b|\bbootstrap\b/gi)) hits.push(`${rel}: ${m[0]}`);
    }
    assert.deepEqual(hits, []);
  });
});

describe('the block pot epoch is the code epoch', () => {
  it('says 150 days (144,000 blocks) for mainnet, never 400 days', () => {
    // The code: the Reserve clock of mainnet, and the block pot that steps on it from genesis.
    const net = reserveSettings(MAINNET);
    assert.equal(net.epochBlocks, 144_000);
    assert.equal(net.epochBlocks / BLOCKS_PER_DAY, 150);
    assert.equal(net.epochBlocks / RESERVE_PERIODS, 9_000);
    assert.match(read('crypto/qr/payout.js'), /this\.epochBlocks = ledger\.reserve\.epochBlocks;/);
    assert.match(read('crypto/qr/payout.js'), /return potRho\(Math\.floor\(\(height - 1\) \/ this\.epochBlocks\)\);/);
    assert.equal(potRho(0), POT_START_RHO);
    assert.equal(potRho(1), POT_START_RHO - POT_STEP_RHO);
    assert.equal(potRho(1000), POT_FLOOR_RHO);
    assert.equal(POT_START_RHO / POT_STEP_RHO, 100n);
    assert.equal(POT_START_RHO / POT_FLOOR_RHO, 5n);
    assert.deepEqual(offending(/\b400 ?d(?:ays?)?\b|400-day/i, { section: true }), []);
    const rows = [...read('site/docs/content.js').matchAll(/<tr><th>Block pot<\/th><td>([^<]*)<\/td><\/tr>/g)].map((m) => m[1]);
    assert.equal(rows.length, 2);
    for (const row of rows) {
      assert.match(row, /^1\.00 SHE in epoch 0, then −0\.01 SHE each epoch to a 0\.20 SHE floor/);
      assert.match(row, /mainnet epoch: 150 days, 144,000 blocks/);
    }
  });
});

describe('the wallet reads a local Sentinel or a public or added node', () => {
  it('names 127.0.0.1:44044 and a public or added node, quotes the app, and drops the self-starting node', () => {
    assert.match(read('wallet/lib/qr/qr_networks.dart'), /'mainnet': \(name: 'shear-mainnet-q1', walletPort: 44044\)/);
    assert.match(read('wallet/lib/qr/qr_open_wallet.dart'), /if \(ownMachine\) add\(QrNodeAddress\('127\.0\.0\.1', network\.walletPort, ownMachine: true\)\);/);
    const warning = dartString('wallet/lib/shear_request_guard.dart', 'kRemoteNodeWarning');
    const addNode = read('wallet/lib/qr/qr_add_node.dart');
    assert.match(addNode, /const String kQrOwnNode = 'My own node';/);
    assert.match(addNode, /hint: const SheText\('Public node'\)/);
    assert.match(addNode, /labelText: 'Node \(host:port\)'/);
    for (const id of ['wallet', 'node-sync', 'closure']) {
      const page = docsPage(id).replace(/\\'/g, "'");
      assert.match(page, /127\.0\.0\.1:44044/, id);
      assert.match(page, /\b[Aa] public or added node\b/, id);
    }
    const closure = docsPage('closure').replace(/\\'/g, "'");
    assert.ok(closure.includes(warning), 'Closure quotes the remote-node warning as the app shows it');
    for (const label of ['My own node', 'Node (host:port)', 'Public node']) assert.ok(closure.includes(label), label);
    const wallet = read('site/wallet/index.html');
    assert.match(wallet, /127\.0\.0\.1:44044/);
    assert.match(wallet, /a public or added node/);
    assert.deepEqual(offending(/\b1111\b|applies the snapshot|start a local node|Runs the node beside Continuum|Local node \(|applies local node|[Ff]lyclient|Fallback sync|Send path|then <strong>Apply<\/strong>/, { section: true }), []);
  });
});

// Every page in scope for the release copy: the public templates above and the Vortices page.
const SCOPED = [...ALL, 'vortices/index.html'];

function hitsIn(files, re) {
  const hits = [];
  for (const rel of files) {
    const text = read(rel);
    const g = new RegExp(re.source, re.flags.includes('g') ? re.flags : `${re.flags}g`);
    for (const m of text.matchAll(g)) hits.push(`${rel}:${text.slice(0, m.index).split('\n').length}: ${m[0]}`);
  }
  return hits;
}

describe('the wallet connection is named as the app names it', () => {
  it('no page says Connect Bare: a wallet with no node on its device reads a public or added node', () => {
    assert.deepEqual(hitsIn(SCOPED, /connect bare/i), []);
    assert.match(docsPage('closure'), /<tr><th>A public or added node<\/th>/);
  });
});

const VERSION = '11.2.0';
const LATEST = 'https://git.shear.digital/russell/SHEAR/releases/latest';
const MIRROR = 'https://github.com/r45ku1/SHEAR/releases/latest';
const ASSETS = [
  'shear-wallet-11.2-windows.zip',
  'shear-wallet-11.2-linux.zip',
  'shear-wallet-11.2-archlinux.zip',
  'shear-wallet-11.2-android.apk',
  'shear-sentinel-11.2.0-linux-x64.tar.gz',
  'shear-sentinel_11.2.0_amd64.deb',
  'shear-sentinel-11.2.0-win-x64.zip',
  'ShearK-Miner-11.2.0-linux-x64.tar.gz',
  'ShearK-Miner-11.2.0-win-x64.zip',
];

describe('the public pages name the published 11.2.0 release', () => {
  it('the tree is version 11.2.0: Sentinel, wallet and miner', () => {
    assert.equal(JSON.parse(read('sentinel/package.json')).version, VERSION);
    assert.equal(JSON.parse(read('sheark-miner/quill/package.json')).version, VERSION);
    assert.match(read('wallet/pubspec.yaml'), /^version: 11\.2\.0\+\d+$/m);
  });

  it('name every product at 11.2.0, with no earlier pin, tag line or unpublished-pack line', () => {
    // A version written after a product name is the release's.
    const named = /(?:Continuum|Shear Sentinel|ShearK-Miner|ShearK)\s+(?:<[^>]+>\s*)*v?(\d+(?:\.\d+)+)/g;
    const wrong = [];
    for (const rel of SCOPED) {
      for (const m of read(rel).matchAll(named)) if (m[1] !== VERSION) wrong.push(`${rel}: ${m[0]}`);
    }
    assert.deepEqual(wrong, []);
    // The earlier wallet pin as a page wrote it, product words only (a CSS 0.72 is not a pin).
    assert.deepEqual(hitsIn(SCOPED, /(?:[Ww]allet|\bpin|cui-ver">|wallet page<\/a>)\s*(?:<[^>]+>\s*)*\(?0\.\d\d\b|\b0\.\d\d (?:prebuilt|is this|reads)|previous public pack pin|Debug-signed 0\.\d+/), []);
    // The earlier node and miner pins.
    assert.deepEqual(hitsIn(SCOPED, /Sentinel v\d+|\bproduct \d+\.\d+|[Nn]ode pin|[Mm]iner pin|\bv19\b|\b19\.0\b/), []);
    // Tag history and the pre-release lines.
    assert.deepEqual(hitsIn(SCOPED, /Git tag|\bv16\b|tag 0\.\d+|not published yet|prebuilt is not|[Pp]rebuilt node|The v\d+ prebuilt/), []);
  });

  it('claim no Fedora, rpm or macOS download: those systems appear only where a page explains building', () => {
    const bad = [];
    for (const rel of SCOPED) {
      const text = copyOf(rel).replace(/<[^>]+>/g, ' ');
      for (const sentence of text.split(/(?<=[.!?])\s+|\n|\\n/)) {
        if (/Fedora|\brpm\b|\.rpm\b|macOS|\.dmg\b|Darwin/.test(sentence) && /Continuum|download|latest release|release page|disk image|\bpacks?\b|prebuilt|11\.2/i.test(sentence)) bad.push(`${rel}: ${sentence.trim().slice(0, 160)}`);
      }
    }
    assert.deepEqual(bad, []);
    // A file a page names is a file of the release; no page links one file by its own URL.
    const named = new Set();
    for (const rel of SCOPED) {
      for (const m of read(rel).matchAll(/(?:shear-wallet-|shear-sentinel[-_]|ShearK-Miner-)\d[^\s<"'`,;)]*[a-z]/g)) named.add(m[0]);
    }
    assert.deepEqual([...named].filter((f) => !ASSETS.includes(f)), []);
    assert.deepEqual(hitsIn(SCOPED, /releases\/download\/|releases\/tag\//), []);
  });

  it('the wallet, node and miner pages offer the release in both homes, by file, with its sums', () => {
    const pages = {
      'site/wallet/index.html': ASSETS.filter((f) => f.startsWith('shear-wallet-')),
      'site/node/index.html': [...ASSETS.filter((f) => f.startsWith('shear-sentinel')), 'PKGBUILD'],
      'site/miner/index.html': ASSETS.filter((f) => f.startsWith('ShearK-Miner-')),
    };
    for (const [rel, files] of Object.entries(pages)) {
      const html = read(rel);
      assert.ok(html.includes(`href="${LATEST}"`), `${rel} links the Forgejo latest release`);
      assert.ok(html.includes(`href="${MIRROR}"`), `${rel} names the GitHub mirror`);
      assert.match(html, /SHA256SUMS\.txt/, rel);
      assert.match(html, /11\.2\.0/, rel);
      for (const f of files) assert.ok(html.includes(`<code>${f}</code>`), `${rel} names ${f}`);
      assert.match(html, /build (?:it )?from source|build it yourself|To build it yourself/i, `${rel} keeps building from source as the second path`);
    }
    for (const id of ['surfaces', 'install', 'node', 'sheark']) assert.ok(docsPage(id).includes(`href="${LATEST}"`), `docs ${id} links the latest release`);
    for (const f of ASSETS.filter((x) => x.startsWith('shear-wallet-'))) assert.ok(docsPage('install').includes(`<code>${f}</code>`), f);
    // The Privacy VPN is not a download of this release.
    assert.deepEqual(hitsIn(SCOPED, /PrivacyVPN|Privacy VPN/), []);
  });

  it('fall back to Continuum 11.2.0, and let only a later x.y.z release tag paint over it', async () => {
    const fallbacks = [];
    for (const rel of SCOPED) for (const m of read(rel).matchAll(/data-wallet-fallback="([^"]*)"/g)) fallbacks.push(`${rel} ${m[1]}`);
    assert.ok(fallbacks.length >= 8, fallbacks.join('\n'));
    assert.deepEqual(fallbacks.filter((s) => !s.endsWith(` ${VERSION}`)), []);
    assert.match(read('site/shared/site-identity.js'), /var FALLBACK_WALLET = '11\.2\.0';/);
    // The foot line as a page paints it, with the latest-release tag the page reads from Forgejo.
    const foot = async (tag) => {
      const el = { textContent: '', getAttribute: (n) => ({ 'data-wallet-fallback': VERSION, 'data-network-fallback': MAINNET })[n] ?? null };
      const asked = [];
      const fetch = async (url) => {
        asked.push(url);
        if (url === 'https://git.shear.digital/api/v1/repos/russell/SHEAR/releases/latest' && tag !== null) return { ok: true, status: 200, json: async () => ({ tag_name: tag }) };
        return { ok: false, status: 404, json: async () => ({}) };
      };
      const document = {
        readyState: 'complete',
        querySelector: (q) => (q === '[data-shear-foot]' ? el : null),
        querySelectorAll: (q) => (q === '[data-shear-foot]' ? [el] : []),
        getElementsByTagName: () => [],
        addEventListener() {},
      };
      const window = { document, fetch, location: { hostname: 'shear.digital' } };
      vm.runInNewContext(read('site/shared/site-identity.js'), { window, document, fetch, location: window.location });
      for (let i = 0; i < 20; i += 1) await new Promise((r) => setImmediate(r));
      assert.ok(asked.includes('https://git.shear.digital/api/v1/repos/russell/SHEAR/releases/latest'));
      return el.textContent.split(' · ').slice(2).join(' · ');
    };
    assert.equal(await foot(null), `Continuum ${VERSION} · ${MAINNET}`);
    assert.equal(await foot('v11.2.0'), `Continuum ${VERSION} · ${MAINNET}`);
    assert.equal(await foot('11.2.0'), `Continuum ${VERSION} · ${MAINNET}`);
    assert.equal(await foot('v11.3.0'), `Continuum 11.3.0 · ${MAINNET}`);
    // An earlier or a malformed tag never paints.
    for (const tag of ['0.72', 'v0.73', '11.1.0', '11.2', 'v19', 'shear-11.4.0']) assert.equal(await foot(tag), `Continuum ${VERSION} · ${MAINNET}`, tag);
  });
});

// The live chrome showed a "Mainnet" badge beside the theme toggle. It is the network badge: the
// mount root asks for it with data-network-pill="1", the one shared chrome script renders it (a
// page with a prerendered nav writes the same span), and no testnet name is left in its markup,
// code or style.
describe('the network badge', () => {
  const HOMES = ['site/shared', 'pool/public/shared', 'explorer/shared', 'mempool/shared'];
  const BADGE = '<span class="shear-network-badge">Mainnet</span>';
  const BADGE_PAGES = [
    'site/index.html', 'site/network.html', 'site/governance.html', 'site/mine.html',
    'site/miner/index.html', 'site/node/index.html', 'site/wallet/index.html',
    'pool/public/index.html', 'pool/public/miner.html', 'explorer/explorer.html', 'mempool/index.html',
  ];

  // Load the chrome script with a page still loading, then mount it on a root with these attributes.
  const chrome = () => {
    const listeners = [];
    const document = {
      readyState: 'loading',
      cookie: '',
      addEventListener: (ev, fn) => { if (ev === 'DOMContentLoaded') listeners.push(fn); },
      getElementById: () => null,
      querySelector: () => null,
      querySelectorAll: () => [],
      createElement: () => {
        const el = {};
        Object.defineProperty(el, 'innerHTML', { set(v) { el.firstChild = { html: v }; } });
        return el;
      },
      documentElement: { setAttribute() {}, getAttribute: () => null, classList: { add() {}, remove() {}, contains: () => false } },
    };
    const window = { document, location: { hostname: 'shear.digital', protocol: 'https:' } };
    vm.runInNewContext(read('site/shared/shear-chrome.js'), { window, document, location: window.location, console });
    const mountOn = (attrs) => {
      let appended = null;
      const root = {
        id: 'shear-chrome-root',
        getAttribute: (n) => (n in attrs ? attrs[n] : null),
        querySelector: () => null,
        classList: { contains: () => false },
        set innerHTML(v) {},
        appendChild: (h) => { appended = h; },
      };
      document.getElementById = (id) => (id === 'shear-chrome-root' ? root : null);
      try { listeners.forEach((fn) => fn()); } catch (e) { /* the fake page has no theme toggle to wire */ }
      return appended && appended.html;
    };
    return { api: window.ShearChrome, mountOn };
  };

  it('is one chrome, the same in all four homes, with no testnet name in its code or style', () => {
    for (const ext of ['js', 'css']) {
      const first = read(`site/shared/shear-chrome.${ext}`);
      for (const dir of HOMES) {
        const text = read(`${dir}/shear-chrome.${ext}`);
        assert.equal(text, first, `${dir}/shear-chrome.${ext} is the site copy`);
        assert.doesNotMatch(text, /testnet/i, `${dir}/shear-chrome.${ext}`);
      }
    }
    assert.match(read('site/shared/shear-chrome.css'), /(^|\n)\.shear-network-badge \{/);
  });

  it('renders the Mainnet badge when the mount root asks for it, and none otherwise', () => {
    const { api, mountOn } = chrome();
    assert.ok(api.buildMarkup({ active: 'MAIN', networkPill: true }).includes(BADGE));
    assert.ok(!api.buildMarkup({ active: 'MAIN' }).includes('shear-network-badge'));
    const asked = mountOn({ 'data-active': 'MAIN', 'data-network-pill': '1' });
    assert.ok(asked && asked.includes(BADGE), 'data-network-pill="1" shows the badge');
    const plain = chrome().mountOn({ 'data-active': 'MAIN' });
    assert.ok(plain && !plain.includes('shear-network-badge'), 'no attribute, no badge');
  });

  it('is asked for on the pages that showed it live, and a prerendered nav writes the same badge', () => {
    for (const rel of BADGE_PAGES) {
      const page = read(rel);
      const root = page.match(/<div id="shear-chrome-root"[^>]*>/)?.[0] ?? '';
      assert.match(root, / data-network-pill="1"/, `${rel} asks for the network badge`);
      if (page.includes('<header class="top-banner" id="shear-topbar">')) assert.ok(page.includes(BADGE), `${rel} prerendered nav shows it`);
      assert.doesNotMatch(page, /data-testnet-pill|shear-chrome-pill/, rel);
    }
  });
});

// Every public web home serves the same robots.txt as the live hosts: AI scrapers and trainers
// are refused, normal search crawlers may index.
describe('robots.txt on the public web homes', () => {
  it('is one file in the site, pool, explorer and mempool homes, refusing AI crawlers only', () => {
    const homes = ['site', 'pool/public', 'explorer', 'mempool'];
    const first = read('site/robots.txt');
    for (const home of homes) assert.equal(read(`${home}/robots.txt`), first, `${home}/robots.txt`);
    const groups = first.trim().split(/\n\s*\n/);
    assert.equal(groups.length, 2);
    for (const bot of ['GPTBot', 'ClaudeBot', 'CCBot', 'Google-Extended', 'PerplexityBot']) assert.match(groups[0], new RegExp(`^User-agent: ${bot}$`, 'm'));
    assert.match(groups[0], /^Disallow: \/$/m);
    assert.equal(groups[1], 'User-agent: *\nDisallow:');
  });
});
