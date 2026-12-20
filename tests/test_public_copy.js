import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  ASERT_CURVE_WINDOW,
  ASERT_EASE_MAX,
  ASERT_EMERGENCY_EASE_MAX,
  ASERT_EMERGENCY_GAP_FACTOR,
  ASERT_HALFLIFE_MS,
  ASERT_HARDEN_MAX,
  ASERT_STEP_ID,
  ASERT_TAU_MS,
  BLOCK_SUBSIDY_NANOS,
  GENESIS_BITS,
  HASH_BONUS_NANOS,
  MAGIC_TESTNET,
  MAGIC_TESTNET_V10,
  MAGIC_TESTNET_V11,
  MAGIC_TESTNET_V12,
  MAGIC_TESTNET_V13,
  PRODUCT_VERSION,
  SHEARK_MINER_VERSION,
  consensusFingerprint,
} from '../crypto/asert.js';
import { pdfText } from './pdf_text.js';
import { hostAddressLines } from './host_addresses.js';

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), '..');

function read(rel) {
  return fs.readFileSync(path.join(root, rel), 'utf8');
}

const PUBLIC = [
  'site/index.html',
  'site/docs/content.js',
  'site/docs/index.html',
  'site/whitepaper/index.html',
  'site/whitepaper/build_pdf.py',
  'pool/public/index.html',
  'pool/public/explorer.html',
  'pool/public/miner.html',
  'mempool/index.html',
  'README.md',
  'wallet/README.md',
  'sheark-miner/README.md',
  'site/p2p/index.html',
  'site/r2r/index.html',
  'site/b2b/index.html',
];

// The four G38 surfaces state that a send uses a live ADMITv3 proof.
// No other surface may claim privacy beyond the published paper, and none may
// describe a group or bucket anonymity set.
const COPY_BANNED = [
  /\bshe is private\b/i,
  /\bis private\b/i,
  /\bprivate (cryptocurrency|ledger|notes?|dests?|<code>ssa1)/i,
  /confidential amounts?/i,
  /amounts are confidential/i,
  /\bbuckets?\b/i,
  /\bgroups? of 32\b/i,
  /\bgroup-of-32\b/i,
  /\b32[- ]anonymity\b/i,
  /\banonymity set of 32\b/i,
  /\b(one|1)[- ]of[- ]32\b/i,
];

const TEXT_EXT = new Set(['.html', '.js', '.mjs', '.md', '.py', '.txt', '.json']);

function walk(dir, skip = []) {
  const out = [];
  for (const ent of fs.readdirSync(path.join(root, dir), { withFileTypes: true })) {
    const rel = `${dir}/${ent.name}`;
    if (skip.includes(rel)) continue;
    if (ent.isDirectory()) out.push(...walk(rel, skip));
    else if (TEXT_EXT.has(path.extname(ent.name))) out.push(rel);
  }
  return out.sort();
}

const PDFS = ['site/whitepaper/shear-whitepaper.pdf'];

// Whitepaper 3.2 section 1 and section 4 are the published paper, not v11
// marketing copy. Those files keep the paper's own sentences.
const PUBLISHED_PAPER = new Set([
  'site/whitepaper/index.html',
  'site/whitepaper/whitepaper.md',
  'site/whitepaper/build_pdf.py',
  'site/whitepaper/shear-whitepaper.pdf',
]);

const CLAIM_SURFACES = [...new Set([
  ...PUBLIC,
  ...walk('site', ['site/tests']),
  'explorer/explorer.html',
  'wallet/lib/main.dart',
  'wallet/lib/shear_closure.dart',
  'wallet/lib/shear_public_confirm.dart',
  'wallet/lib/shear_cli.dart',
  'node/src/help.js',
])];

// Handoffs in docs/ describe the gated bucket proof itself, so the bare word is
// allowed there. The privacy and group anonymity bans still apply.
const DOCS_BANNED = COPY_BANNED.filter((re) => !/bucket/.test(re.source));

function copyText(rel) {
  return rel.endsWith('.pdf') ? pdfText(path.join(root, rel)) : read(rel);
}

// Published Whitepaper 3.2 states the privacy goal in these words, and it
// names buckets only to say the chain has none. The site-wide ban stays on
// every other surface.
function isPublishedPaper(rel) {
  return rel.startsWith('site/whitepaper/');
}

// Paper §4 names the whole admit set and denies rings, buckets, and decoy groups.
function banText(text) {
  return text.replace(/no rings, buckets or decoy groups/gi, '');
}

const G38_STALE = /sends off|until it ships|has not shipped|off until|ADMITv1|ADMITv2|bucketed/i;
const G38_LIVE = /A send uses a live ADMITv3 proof/;

function assertG38LiveWording() {
  for (const rel of ['node/src/help.js', 'wallet/lib/shear_cli.dart']) {
    const text = read(rel);
    assert.doesNotMatch(text, G38_STALE, rel);
    assert.match(text, G38_LIVE, rel);
  }
  const lead = sectionLine('specs/consensus.md', '## ADMITv3 membership');
  assert.doesNotMatch(lead, G38_STALE, 'specs/consensus.md membership lead-in');
  assert.match(lead, G38_LIVE, 'specs/consensus.md membership lead-in');
  assert.match(lead, /The rules below are the wire checks that stay in place/);
  const bullet = read('specs/law.md').split('\n').find((line) => line.includes('Revolving dests'));
  assert.ok(bullet, 'specs/law.md copy bullet');
  assert.doesNotMatch(bullet, G38_STALE, 'specs/law.md copy bullet');
  // specs/law.md on the v12 head states the same fact in its own words.
  assert.match(bullet, /Flow sends are live: a send is funded only by an ADMITv3 full-set \(FS-1\) spend/, 'specs/law.md copy bullet');
  for (const rel of ['node/src/help.js', 'wallet/lib/shear_cli.dart', 'specs/law.md', 'specs/consensus.md']) {
    for (const sentence of read(rel).split(/[.!?\n]/)) {
      if (!/ADMITv3/.test(sentence) || sentence.includes('A send uses a live ADMITv3 proof')) continue;
      assert.doesNotMatch(sentence, G38_STALE, `${rel}: ${sentence.trim()}`);
      assert.doesNotMatch(
        sentence,
        /\b(keeps?|membership over)\b/i,
        `${rel}: ${sentence.trim()}`,
      );
    }
  }
}

const ROUND1_PAGES = [
  'README.md',
  'docs/MAINNET.md',
  'node/src/rpc.js',
  'wallet/lib/shear_closure.dart',
  'site/index.html',
  'site/wallet/index.html',
  'site/network.html',
  'site/node/index.html',
  'site/boot/index.html',
  'site/js/site.js',
  'site/b2b/index.html',
  'site/p2p/index.html',
  'site/r2r/index.html',
  'site/docs/content.js',
  // site/whitepaper/ is the published Whitepaper 3.2; its own tests check it.
  'pool/public/index.html',
  'pool/public/explorer.html',
  'pool/README.md',
  'explorer/explorer.html',
  'team/index.html',
  'team/creative/privacy-auditor.html',
];

function assertRound1Copy() {
  const off = /sends off|until it ships|has not shipped|off until/i;
  for (const rel of ROUND1_PAGES) {
    const text = read(rel);
    assert.doesNotMatch(text, /ADMITv2/, rel);
    assert.doesNotMatch(text, off, rel);
    assert.match(text, /ADMITv3/, rel);
  }
  assert.match(read('README.md'), /"version":"19\.0"/);
  assert.match(read('README.md'), /"admit":"ADMITv3"/);
  assert.match(read('node/src/rpc.js'), /admit: 'ADMITv3'/);
  assert.match(read('wallet/lib/shear_closure.dart'), G38_LIVE);
  assert.match(read('wallet/lib/shear_cli.dart'), /GUI\+CLI\\nA send uses a live ADMITv3 proof/);
  const explorer = read('explorer/explorer.html');
  assert.match(explorer, /Wallet pin Continuum 0\.72/);
  assert.match(explorer, /Node pin Shear Sentinel v19/);
  assert.match(explorer, /product 19\.0/);
  assert.match(explorer, /Miner pin ShearK 3\.1/);
  assert.match(explorer, /Book shear-testnet-v12/);
  assert.doesNotMatch(explorer, /Continuum 0\.71|Sentinel v18|ShearK 2\.8|shear-testnet-v11/);
  const boot = read('site/boot/index.html');
  assert.match(boot, /shear-testnet-v12/);
  assert.doesNotMatch(boot, /shear-testnet-v11/);
  assert.doesNotMatch(boot, /testnet-v11/);
  assert.match(boot, /\$HOME\/\.shear\/testnet-v12/);
  assert.match(boot, /verifies every later block, including each send's live ADMITv3 proof and DINS pot plus hash-bonus accounting, through the live tip/);
  assert.match(read('site/docs/content.js'), /live ADMITv3 proof\. Membership is the whole admit set, with no rings, buckets or decoy groups/);
  const auditor = read('team/creative/privacy-auditor.html');
  assert.match(auditor, /Pedersen commitments hide amounts/);
  assert.match(auditor, /ADMITv3 hides which note is spent/);
  assert.doesNotMatch(auditor, /Amounts behind ADMITv3 are properly misted/);
  for (const rel of ['wallet/lib/main.dart', 'wallet/lib/shear_public_confirm.dart', 'node/src/rpc.js', 'wallet/lib/shear_closure.dart']) {
    for (const sentence of read(rel).split(/[.!?\n]/)) {
      if (!/ADMITv3/.test(sentence)) continue;
      assert.doesNotMatch(sentence, off, `${rel}: ${sentence.trim()}`);
    }
  }
}

function sectionLine(rel, heading) {
  const lines = read(rel).split('\n');
  const at = lines.findIndex((line) => line.trim() === heading);
  assert.ok(at >= 0, `${rel} ${heading}`);
  for (let i = at + 1; i < lines.length; i++) {
    if (lines[i].trim() !== '') return lines[i];
  }
  assert.fail(`${rel} ${heading} has no lead-in`);
}

describe('public copy: dest privacy and per-hasher hash bonus', () => {
  it('round 4 names the live pack files and drops unpublished download wording', () => {
    const round4 = [];
    const expectPresent = (rel, re) => {
      if (!re.test(read(rel))) round4.push(`${rel} missing ${re}`);
    };
    const expectAbsent = (rel, re) => {
      if (re.test(read(rel))) round4.push(`${rel} still has ${re}`);
    };
    expectAbsent('site/wallet/index.html', /section-label">Downloads/);
    expectPresent('site/wallet/index.html', /section-label">Build/);
    expectAbsent('site/network.html', /Downloads and the page map/);
    expectPresent('site/network.html', /Pages and builds are at/);
    expectAbsent('site/docs/content.js', /Pages and downloads/);
    expectPresent('site/docs/content.js', /Pages and builds/);
    expectAbsent('site/docs/index.html', /Pages and downloads/);
    expectPresent('site/docs/index.html', /Pages and builds/);
    expectAbsent('site/get-started.html', /Pages and downloads/);
    expectPresent('site/get-started.html', /Pages and builds/);
    expectAbsent('wallet/README.md', /release pack/);
    expectPresent('wallet/README.md', /idle Continuum in a release build stays quiet/);
    expectAbsent('site/docs/content.js', /the released file/);
    expectPresent('site/docs/content.js', /INTERNET granted on the APK you built, not a split APK/);
    expectAbsent('vortices/index.html', /Build Continuum 0\.72 from https:\/\/shear\.digital\/wallet\//);
    expectPresent('vortices/index.html', /Build Continuum 0\.72 from <code>wallet\/<\/code> in <a href="https:\/\/git\.shear\.digital\/russell\/SHEAR" rel="noopener">russell\/SHEAR<\/a>/);
    expectAbsent('site/docs/content.js', /\.dmg<\/code> stays a MacBook cut/);
    expectPresent('site/docs/content.js', /Keep libssl-3-x64\.dll and libcrypto-3-x64\.dll beside the built exe/);
    assert.deepEqual(round4, []);
  });

  it('names mainnet as shear-mainnet-q1 with no countdown, no date and a 0 SHE genesis', () => {
    const pages = [
      'site/index.html', 'site/wallet/index.html', 'site/governance.html', 'site/get-started.html',
      'site/network.html', 'site/mine.html', 'site/docs/content.js', 'site/docs/index.html',
      'README.md', 'docs/MAINNET.md', 'wallet/README.md', 'specs/consensus.md', 'specs/law.md',
      'pool/README.md', 'sheark-miner/README.md', 'sentinel/pack/README.txt',
      'site/whitepaper/whitepaper.md', 'site/whitepaper/index.html',
    ];
    for (const rel of pages) {
      const text = read(rel);
      assert.doesNotMatch(text, /countdown|1400hrs|21st December|2026-12-21|SHEAR_MAINNET_EMIT|clock_wait|\bshear-v1\b/i, rel);
      assert.doesNotMatch(text, /mainnet (is )?not (live|open)/i, rel);
      assert.doesNotMatch(text, /\b3050[34]\b/, rel);
    }
    for (const rel of ['site/index.html', 'site/wallet/index.html', 'README.md', 'docs/MAINNET.md', 'wallet/README.md']) {
      assert.match(read(rel), /shear-mainnet-q1/, rel);
    }
    for (const rel of ['site/whitepaper/whitepaper.md', 'site/whitepaper/index.html']) {
      const paper = read(rel);
      assert.doesNotMatch(paper, /\b144 SHE\b|meagre|coding lead;|lead\.(<\/td>| \|)/, rel);
      assert.match(paper, /there is no developer sale and no premine: the mainnet genesis block holds nothing \(0 SHE\)\./, rel);
      assert.match(paper, /The mainnet genesis block holds nothing: 0 SHE, no premine\./, rel);
      assert.match(paper, /the genesis block holds only the genesis allocation: nothing \(0 SHE\) on mainnet;/, rel);
      assert.match(paper, /On testnet, the genesis block holds 144,000 SHE to the developer coding lead so people can use and test the network/, rel);
    }
  });

});
