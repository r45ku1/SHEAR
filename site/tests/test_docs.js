import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const docs = fs.readFileSync(path.join(here, '../docs/index.html'), 'utf8');
const content = fs.readFileSync(path.join(here, '../docs/content.js'), 'utf8');
const app = fs.readFileSync(path.join(here, '../docs/app.js'), 'utf8');
const paper = fs.readFileSync(path.join(here, '../whitepaper/index.html'), 'utf8');
const pdf = fs.readFileSync(path.join(here, '../whitepaper/shear-whitepaper.pdf'));

function chromeProductLabels() {
  const chrome = fs.readFileSync(path.join(here, '../shared/shear-chrome.js'), 'utf8');
  const block = chrome.match(/if \(local\) \{\s*return \[([\s\S]*?)\];/);
  assert.ok(block, 'shared chrome must list product links');
  return [...block[1].matchAll(/label:\s*'([^']+)'/g)].map((m) => m[1]);
}

function navLabels(html) {
  const nav = html.match(/id="shear-nav"[\s\S]*?<\/nav>/);
  if (nav) {
    return [...nav[0].matchAll(/class="nav-btn[^"]*"[^>]*>([^<]+)</g)].map((m) => m[1].trim());
  }
  assert.match(html, /id="shear-chrome-root"/, 'missing shear-nav and shear-chrome-root');
  return chromeProductLabels();
}

const withDocs = ['MAIN', 'POOL', 'EXPLORER', 'MEMPOOL', 'MINER', 'NODE', 'WALLET', 'DOCS'];

describe('shear.digital/docs', () => {
  it('is a file-tree browser with wallet, mining, vortex, vort1, reserve', () => {
    assert.match(docs, /id="docs-tree"/);
    assert.match(docs, /id="docs-read"/);
    assert.match(docs, /id="tree-search"/);
    assert.match(docs, /File tree/);
    assert.match(content, /id: 'wallet'/);
    assert.match(content, /id: 'mine'/);
    assert.match(content, /id: 'vort1'/);
    assert.match(content, /id: 'creators'/);
    assert.match(content, /id: 'reserve'/);
    assert.match(content, /vort1\./);
    assert.match(content, /ShearK-Miner/);
    assert.doesNotMatch(content, /ShearK(?:-Miner)? 3\.1/);
    assert.match(content, /Copy dest/);
    assert.match(content, /paid once, in the block that first commits the share/);
    assert.match(content, /ShearHash-v3/);
    assert.match(content, /shewall\.bin/);
    assert.match(content, /Continuum/);
    assert.match(content, /0\.001 SHE/);
    assert.match(content, /The levy is paid to the miners of the block that includes the transaction/);
    assert.match(content, /split by work across the share DAG \(DINS\)/);
    assert.doesNotMatch(content, /finder-fee note/);
    assert.doesNotMatch(content, /reserve-fee/);
    assert.doesNotMatch(content, /vault fee bank/);
    assert.match(content, /not sent - try again/);
    assert.match(content, /https:\/\/shear\.digital\/whitepaper\//);
    assert.doesNotMatch(content, /href="https:\/\/whitepaper\.shear\.digital"/);
    const cardStart = content.indexOf('P.whitepaper = {');
    const cardEnd = content.indexOf('\n  P.names = {');
    const whitepaperCard = content.slice(cardStart, cardEnd);
    assert.match(whitepaperCard, /Version 3\.3\.7\./);
    assert.doesNotMatch(whitepaperCard, /20\d\d/);
    assert.doesNotMatch(whitepaperCard, /Version 2\.0/);
    assert.doesNotMatch(content, /The Join/);
    assert.doesNotMatch(content, /join1\./);
    assert.match(content, /not instant/);
    assert.match(content, /shown on its own Anchoring line for up to 7 blocks, not as Spendable/);
    assert.match(content, /a failed read shows as "syncing" or as the error itself, never as zero/);
    assert.doesNotMatch(content, /until soak is green/);
    assert.match(content, /Tx detail/);
    assert.match(content, /https:\/\/pool\.shear\.digital/);
    assert.match(content, /pool HUD is not spendable/);
    assert.match(content, /Your deposits/);
    assert.match(content, /Reserve rate/);
    assert.match(content, /locked return/);
    // docs texts (owner card 24 Nov, checked against crypto/reserve_vault.js:
    // applyRewardClaim mints a period's locked return with its claim; a
    // withdraw pays the principal plus the arrival stub, leafStubNanos, and no
    // period's locked return). Words per the 21 Nov ruling (PE-87).
    const minted = /The locked return is newly minted by the protocol: a period\\?'s locked return in the block that mines its stake claim, the part-period locked return in the block that mines the withdraw\. It doesn\\?'t come from any pool or pot of existing Shear, and nobody holds your coins\./;
    assert.match(content, minted);
    const gov = fs.readFileSync(path.join(here, '../governance.html'), 'utf8');
    assert.match(gov, minted);
    const withdrawn = /Withdraw after the lock\\?'s epoch ends returns the locked principal plus the part-period locked return from the lock block to the first period\. Each full period\\?'s locked return is claimed with its stake claim\./;
    assert.match(content, withdrawn);
    assert.match(content, /A lock is active from its block to the end of its epoch \(150 days\)\. The Reserve rate is fixed for the epoch\. Idle coin gets no locked return\./);
    for (const gone of [/The amount paid on withdraw is the Reserve reward/, /paid on withdraw after epoch end/, /in each block\\?'s coinbase at the lock issuance rate/, /An active lock earns the lock issuance rate/]) {
      assert.doesNotMatch(content, gone);
      assert.doesNotMatch(gov, gone);
    }
    assert.equal(fs.existsSync(path.join(here, '../admin/index.html')), false);
    assert.doesNotMatch(content, /central-bank/);
    assert.doesNotMatch(content, /base rate/);
    assert.doesNotMatch(content, /APR/);
    assert.doesNotMatch(content, /Bank of England/);
    assert.match(content, /two rows/);
    assert.doesNotMatch(content, /twenty rows/);
    assert.match(app, /hashchange/);
    assert.match(app, /SHEAR_DOCS/);
    assert.match(app, /tree-folder/);
    assert.match(app, /data-folder/);
    assert.match(app, /addEventListener\('toggle'/);
    assert.doesNotMatch(app, /<details open>/);
    assert.match(docs, /details\.tree-folder/);
    assert.match(docs, /summary::before/);
    const labels = navLabels(docs);
    assert.deepEqual(labels, chromeProductLabels());
    assert.equal(labels.includes('WHITEPAPER'), false);
    assert.equal(labels.includes('BLU'), true);
    assert.equal(labels.includes('VORTICES'), true);
    assert.match(docs, /id="shear-chrome-root" data-active="DOCS"/);
    assert.match(docs, /shared\/shear-chrome\.js/);
    assert.match(docs, /css\/saas-dark\.css/);
    assert.doesNotMatch(docs, /linear-gradient\(165deg, #ffffff 0%, #eef5fb 58%\)/);
    assert.match(docs, /content\.js\?v=37/);
    assert.doesNotMatch(docs, /shear-wallet-0\.71/);
    assert.doesNotMatch(content, /shear-wallet-0\.71/);
    assert.match(content, /Continuum 11\.3\.0/);
    assert.doesNotMatch(docs, /releases\/tag\/0\.\d+/);
    assert.doesNotMatch(content, /releases\/tag\/0\.71/);
    assert.doesNotMatch(docs, /releases\/download\/0\.71\/shear-wallet-0\.71-windows\.zip/);
    assert.doesNotMatch(content, /releases\/download\/0\.71\/shear-wallet-0\.71-windows\.zip/);
    assert.doesNotMatch(docs, /Git tag v16/);
    assert.doesNotMatch(content, /Git tag v16/);
    assert.doesNotMatch(content, /not published yet/);
    assert.match(content, /Continuum 11\.3\.0 for Windows, Linux, Arch Linux and Android/);
    assert.doesNotMatch(content, />Release 0\.72</);
    assert.doesNotMatch(content, /on release 0\.72/);
    assert.doesNotMatch(content, /testnet-v11/);
    assert.match(content, /node sentinel\/bin\/shear-sentinel\.js --solo --claim-key shc1/);
    assert.doesNotMatch(content, /node\/src\/node\.js|SHEAR_NETWORK|npm run solo/);
    assert.doesNotMatch(docs, /releases\/download\/0\.71\/shear-wallet-0\.71-macos\.dmg/);
    assert.doesNotMatch(content, /releases\/download\/0\.71\/shear-wallet-0\.71-macos\.dmg/);
    assert.doesNotMatch(docs, /shear-wallet-0\.71-macos\.dmg/);
    assert.doesNotMatch(content, /shear-wallet-0\.71-macos\.dmg/);
    assert.doesNotMatch(docs, /releases\/download\/v17\//);
    assert.doesNotMatch(content, /archive\/refs\/tags\/0\.71/);
    assert.doesNotMatch(docs, /0\.60\.1/);
    assert.doesNotMatch(docs, /0\.55\.1\.1/);
    assert.doesNotMatch(content, /0\.60\.1/);
    assert.doesNotMatch(content, /0\.55\.1\.1/);
    assert.match(content, /Remove vortice/);
    assert.match(content, /this wallet only/);
    assert.match(content, /vort1 origin/);
    assert.match(content, /Wallet<\/th><td>Continuum 11\.3\.0/);
    assert.doesNotMatch(content, /Wallet pin<\/th><td>0\.55</);
    assert.match(content, /Version <strong>11\.3\.0<\/strong>, for Windows, Linux, Arch Linux and Android\./);
    assert.doesNotMatch(content, /releases\/download\/0\.62\/shear-wallet-0\.62-macos\.dmg/);
    assert.doesNotMatch(docs, /releases\/download\/0\.62\/shear-wallet-0\.62-macos\.dmg/);
    assert.doesNotMatch(content, /shear-wallet-0\.55\.1-macos\.dmg/);
    assert.match(content, /https:\/\/shear\.digital\/wallet\//);
    assert.doesNotMatch(content, /releases\/tag\/0\.55(?!\.)/);
    assert.doesNotMatch(content, /Current pin is <strong>0\.33<\/strong>/);
    assert.doesNotMatch(content, /Wallet pin<\/th><td>0\.33/);
    const readme = fs.readFileSync(path.join(here, '../../README.md'), 'utf8');
    // The README gives the mainnet release (tests/test_readme_mainnet.js holds the rest).
    // The wallet's version is the wallet's own (kWalletRelease), as tests/test_readme_mainnet.js holds it.
    const walletRelease = /^const kWalletRelease = '(\d+\.\d+\.\d+)';$/m.exec(fs.readFileSync(path.join(here, '../../wallet/lib/main.dart'), 'utf8'))[1];
    assert.ok(readme.includes(`Continuum ${walletRelease}, Shear Sentinel 11.3.1 and ShearK-Miner 11.2.0 are on the latest release page`));
    assert.match(readme, /https:\/\/git\.shear\.digital\/russell\/SHEAR\/releases\/latest/);
    assert.doesNotMatch(readme, /Wallet pin|Shear Sentinel v19|product 19\.0|Git tag `v16`|The v19 prebuilt/);
    assert.doesNotMatch(readme, /releases\/tag\/0\.71/);
    assert.doesNotMatch(readme, /shear-node-v18/);
    assert.doesNotMatch(readme, /Sentinel v18/);
    assert.doesNotMatch(readme, /product 16\.0/);
    assert.doesNotMatch(readme, /releases\/tag\/v18/);
    assert.doesNotMatch(readme, /releases\/download\/0\.71\/shear-wallet-0\.71-macos\.dmg/);
    assert.doesNotMatch(readme, /pool\.shear\.digital:1111 --user/);
    assert.doesNotMatch(readme, /releases\/tag\/0\.55(?!\.)/);
    assert.doesNotMatch(readme, /Wallet \*\*0\.33\*\*/);
    assert.match(content, /127\.0\.0\.1:44044/);
    assert.doesNotMatch(content, /18332/);
    assert.match(content, /node-sync/);
    assert.match(content, /com\.shear\.shear_wallet/);
    assert.match(content, /Stem then fluff/);
    assert.match(content, /ADMITv3/);
    assert.doesNotMatch(content, /ADMITv2/);
    assert.ok(content.indexOf("id: 'dins'") > content.indexOf("id: 'admit'"));
    assert.match(content, /P\['dins'\] = \{/);
    // The old anchor still opens the page.
    assert.match(content, /P\['dins-dag'\] = P\['dins'\];/);
    assert.match(content, /Deterministic In-Node Shares/);
    assert.match(content, /credits every valid share in full/);
    assert.match(content, /Each block pays its whole total \(pot, hash bonus and levy/);
    assert.match(content, /a public or added node/);
    assert.doesNotMatch(content, /Connect Bare/i);
    assert.match(content, /Continuum 11\.3\.0 is this wallet\./);
    assert.match(content, /node is the book/);
    assert.match(content, /password-sealed <code>shewall\.bin<\/code>/);
    assert.match(content, /shear-mainnet-q1/);
    assert.doesNotMatch(content, /shear-testnet-v12/);
    assert.doesNotMatch(content, /shear-testnet-v11/);
    assert.doesNotMatch(content, /shear-testnet-v6/);
    assert.doesNotMatch(content, /testnet-v6/);
    assert.doesNotMatch(content, /127\.0\.0\.1:1111/);
    assert.doesNotMatch(content, /snapshot/i);
    assert.doesNotMatch(content, /a recorded tip resumes and does not pull/);
    assert.doesNotMatch(content, /Startup does not pull a bootstrap/);
    assert.doesNotMatch(content, /Extract the wallet zip/);
    assert.match(content, /Spendable equals exactly what a send can use/);
    assert.match(content, /An epoch is 150 days on mainnet, measured in blocks \(960 a day\)\./);
    assert.doesNotMatch(content, /explorer reports amounts, dests/);
    assert.match(content, /no amounts or private names/);
    assert.doesNotMatch(content, /boot\.shear\.digital/);
    assert.doesNotMatch(content, /Dandelion\+\+/);
    assert.doesNotMatch(content, /FCMP/);
    assert.doesNotMatch(content, /RING_SIZE/);
    assert.doesNotMatch(content, /Pedersen/);
    assert.doesNotMatch(content, /dag\.shear\.digital/);
    assert.doesNotMatch(content, /GHOSTDAG/);
  });

  it('nav/CTA hrefs are shear.digital/docs/, not docs.shear.digital', () => {
    const site = path.join(here, '..');
    const root = path.join(here, '../..');
    const navFiles = [
      path.join(site, 'index.html'),
      path.join(site, 'docs/index.html'),
      path.join(site, 'whitepaper/index.html'),
      path.join(root, 'pool/public/index.html'),
      path.join(root, 'pool/public/explorer.html'),
      path.join(root, 'pool/public/miner.html'),
      path.join(root, 'mempool/index.html'),
    ];
    const chrome = fs.readFileSync(path.join(here, '../shared/shear-chrome.js'), 'utf8');
    assert.match(chrome, /https:\/\/shear\.digital\/docs\//);
    for (const f of navFiles) {
      const html = fs.readFileSync(f, 'utf8');
      assert.doesNotMatch(html, /href="https:\/\/docs\.shear\.digital/);
      const direct = /shear\.digital\/docs\/|href="\/docs\/"|href="\/"/.test(html);
      const mounted = /shear-chrome\.js/.test(html);
      assert.equal(direct || mounted, true, `${f} must link docs or mount shared chrome`);
    }
    assert.doesNotMatch(docs, /href="https:\/\/docs\.shear\.digital/);
    assert.doesNotMatch(paper, /href="https:\/\/docs\.shear\.digital/);
  });
});

// Source for the docs privacy page: published Whitepaper 3.2, 21 November 2026.
// site/whitepaper is that paper.
describe('docs privacy page', () => {
  const PAPER_VERSION = '3.2';
  const PAPER_DATE = '21 November 2026';

  function privacyPage(src) {
    const start = src.indexOf('P.privacy = {');
    const end = src.indexOf('\n  P.wallet = {');
    assert.ok(start >= 0 && end > start, 'privacy page block');
    return src.slice(start, end).replace(/\\'/g, "'");
  }

  it('states the Whitepaper 3.2 privacy claims and not the Version 2.0 ones', () => {
    assert.equal(PAPER_VERSION, '3.2');
    assert.equal(PAPER_DATE, '21 November 2026');
    const page = privacyPage(content);
    assert.match(page, /title: 'What is public'/);
    const kept = [
      /ADMITv3/,
      /one of all the notes ever admitted to the chain, without revealing which one/,
      /anonymity set of each spend is the whole chain's note set/,
      /fewer than 10,000 notes/,
      /wallet warns that the crowd is still thin/,
      /using only a worker name/,
      /No wallet address is sent at login/,
      /blocks never record a miner by name/,
      /fixed-size encrypted memo, empty when unused/,
      /no one else can tell whether it holds anything/,
      /only the miner, and the pool that received the shares, knows which are its own/i,
      /solo block's announcing node/,
      /never linked to its claims or wallet/,
      /pool sees which shares arrive over each miner's connection/,
      /group the shares of one template/,
      /fixed amount per unit of share work/,
      /block that first commits the share/,
      /hash bonus is paid once, in the next block/,
      /private claims/,
      /cannot be linked to shares, blocks, each other or the miner/,
      /No reward sits on the chain under a miner's key/,
      /confirmed blocks, their validity and the audited supply/,
      /circulating supply with the audit's status/,
      /no amounts or private names/,
      /never leaves the wallet/,
      /no seed phrase/,
      /shewall\.bin/,
      /rebuilt for every block from that block's own contents/,
      /carries no miner identity/,
      /Stays private/,
      /Visible to everyone/,
    ];
    for (const re of kept) assert.match(page, re, String(re));
    const dropped = [
      /ADMITv2/,
      /bare <code>ssa1<\/code>/,
      /typed suffix/,
      /hasher dest/,
      /next sealed block/,
      /whether a memo is present/,
      /Optional memos/,
      /stays in Closure/,
      /view secret/,
      /cannot ask for a password/,
      /no telemetry/,
      /stealth shared secret/,
      /POST bodies/,
      /membership set is thin/,
      /height, time, status/,
      /kinds, and whether the proof is ok/,
      /no dest, no amount/,
      /Ciphertext and rest-frame strings stay off that page/,
      /continuity root/,
      /off stratum/,
    ];
    for (const re of dropped) assert.doesNotMatch(page, re, String(re));
  });
});

// Money-flow round 2 (5 Dec 2026): flow sends are live. The block rule funds a send only by an
// FS-1 (ADMITv3) spend, and the wallet posts one from the Send screen and the CLI, so no spec,
// help or status line may say sends are off.
describe('flow sends are live in every spec and status line', () => {
  const root = path.join(here, '../..');
  const read = (rel) => fs.readFileSync(path.join(root, rel), 'utf8');

  it('the wallet posts a send from the Send screen and the CLI', () => {
    assert.match(read('wallet/lib/shear_ledger.dart'), /Future<ContinuumSendResult> submitContinuumSend\(/);
    assert.match(read('wallet/lib/shear_cli.dart'), /case 'send':/);
  });

  it('law.md, the node help, the node status and the CLI version line do not say sends are off', () => {
    const OFF = /sends? (are |is )?off\b|sends off|off until (the )?ADMITv3|until (it|FS-1) ships/i;
    for (const rel of ['specs/law.md', 'specs/flow.md', 'wallet/lib/shear_cli.dart', 'wallet/lib/shear_closure.dart']) {
      if (!fs.existsSync(path.join(root, rel))) continue;
      for (const line of read(rel).split('\n')) assert.doesNotMatch(line, OFF, `${rel}: ${line.trim()}`);
    }
    assert.match(read('specs/law.md'), /Flow sends are live: a send is funded only by an ADMITv3 full-set \(FS-1\) spend/);
  });
});

describe('whitepaper (shear.digital/whitepaper/)', () => {
  const paperMdPath = path.join(here, '../whitepaper/whitepaper.md');
  const paperMd = fs.readFileSync(paperMdPath, 'utf8').replace(/\r\n/g, '\n');
  const paperSha = createHash('sha256').update(paperMd, 'utf8').digest('hex');
/**
 * The twelve numbered sections, the abstract and (round 16, owner ruling 21 Nov 2026: the FCMP++ comparison cites
 * its sources) the Sources section at the end, exactly: fourteen h2 headings.
 */
const PAPER_SECTIONS = [
  'Abstract',
  '1. Principles',
  '2. The blockchain',
  '3. Notes and Flow',
  '4. ADMITv3: full membership privacy',
  '5. DINS: Deterministic In-Node Shares',
  '6. Monetary policy and public circulating supply',
  '7. Network and nodes',
  '8. Mining and the pool',
  '9. Wallets',
  '10. The Reserve and community governance',
  '11. Privacy and security',
  '12. Conclusion',
  '13. The Shear Buidl (planned before public testnet)',
  'Sources',
];

/** Inline marks as build_pdf.py renders them, reduced to text: **bold**, `code`, 10^11. */
const plainInline = (s) => s.replace(/\*\*(.+?)\*\*/g, '$1').replace(/`(.+?)`/g, '$1').replace(/(\d)\^(\d+)/g, '$1$2');

/**
 * whitepaper.md as blocks, the same split build_pdf.py makes: h1-h3, fenced formula, pipe table
 * (separator rows dropped), "- " and "N. " lists, paragraphs. A line no block takes fails.
 */
function mdBlocks(md) {
  const lines = md.split('\n');
  const blocks = [];
  let i = 0;
  while (i < lines.length) {
    const line = lines[i];
    if (!line.trim()) { i += 1; continue; }
    if (line.startsWith('```')) {
      const body = [];
      i += 1;
      while (i < lines.length && !lines[i].startsWith('```')) { body.push(lines[i]); i += 1; }
      i += 1;
      blocks.push({ kind: 'formula', text: plainInline(body.join('\n').trim()) });
      continue;
    }
    const h = line.match(/^(#{1,3}) (.*)$/);
    if (h) { blocks.push({ kind: `h${h[1].length}`, text: plainInline(h[2].trim()) }); i += 1; continue; }
    if (line.startsWith('|')) {
      const rows = [];
      while (i < lines.length && lines[i].startsWith('|')) {
        const cells = lines[i].trim().replace(/^\|+/, '').replace(/\|+$/, '').split('|').map((c) => c.trim());
        if (!cells.every((c) => /^:?-{3,}:?$/.test(c))) rows.push(cells.map(plainInline));
        i += 1;
      }
      blocks.push({ kind: 'table', rows });
      continue;
    }
    const list = [['ul', /^- /], ['ol', /^\d+\. /]].find(([, re]) => re.test(line));
    if (list) {
      const [kind, re] = list;
      const items = [];
      while (i < lines.length && re.test(lines[i])) { items.push(plainInline(lines[i].replace(re, '').trim())); i += 1; }
      blocks.push({ kind, items });
      continue;
    }
    const para = [];
    while (i < lines.length && lines[i].trim() && !/^(#|\||- |\d+\. |```)/.test(lines[i])) { para.push(lines[i].trim()); i += 1; }
    if (para.length === 0) throw new Error(`whitepaper.md line ${i + 1}: no block takes ${JSON.stringify(line.slice(0, 40))}`);
    blocks.push({ kind: 'p', text: plainInline(para.join(' ')) });
  }
  return blocks;
}

/** The blocks the page and the PDF carry: no h1 (they set their own title), and the first paragraph (the version line) sits under the title. */
function bodyBlocks(md) {
  const blocks = mdBlocks(md).filter((b) => b.kind !== 'h1');
  const first = blocks.findIndex((b) => b.kind === 'p');
  return blocks.filter((_, k) => k !== first);
}

const unescape = (s) => s.replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&#x27;/g, "'").replace(/&amp;/g, '&');
const textOf = (s) => unescape(s.replace(/<[^>]+>/g, ''));
const slug = (s) => s.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '');

/** The page's paper, between its markers, one block per line, read back to the same shape. */
function pageBlocks(html) {
  const body = html.replace(/\r\n/g, '\n').split('<!-- paper:start -->\n')[1]?.split('\n      <!-- paper:end -->')[0];
  assert.ok(body != null, 'the paper markers');
  const blocks = [];
  for (const line of body.split('\n')) {
    if (/^<!--.*-->$/.test(line)) continue;
    let m;
    if ((m = line.match(/^<(h[23]) id="([^"]*)">(.*)<\/\1>$/))) {
      assert.equal(m[2], slug(textOf(m[3])), `heading id of ${m[3]}`);
      blocks.push({ kind: m[1], text: textOf(m[3]) });
    } else if ((m = line.match(/^<p class="formula" align="center"><i>(.*)<\/i><\/p>$/))) {
      blocks.push({ kind: 'formula', text: textOf(m[1]) });
    } else if ((m = line.match(/^<p>(.*)<\/p>$/))) {
      blocks.push({ kind: 'p', text: textOf(m[1]) });
    } else if ((m = line.match(/^<(ul|ol)>(.*)<\/\1>$/))) {
      blocks.push({ kind: m[1], items: [...m[2].matchAll(/<li>(.*?)<\/li>/g)].map((x) => textOf(x[1])) });
    } else if ((m = line.match(/^<div class="table-wrap"><table><thead><tr>(.*?)<\/tr><\/thead><tbody>(.*)<\/tbody><\/table><\/div>$/))) {
      const head = [...m[1].matchAll(/<th>(.*?)<\/th>/g)].map((x) => textOf(x[1]));
      const rows = [...m[2].matchAll(/<tr>(.*?)<\/tr>/g)].map((r) => [...r[1].matchAll(/<td>(.*?)<\/td>/g)].map((x) => textOf(x[1])));
      blocks.push({ kind: 'table', rows: [head, ...rows] });
    } else {
      assert.fail(`the page paper has a line no block reads: ${JSON.stringify(line.slice(0, 60))}`);
    }
  }
  return blocks;
}

const countOf = (blocks) => ({
  h2: blocks.filter((b) => b.kind === 'h2').length,
  h3: blocks.filter((b) => b.kind === 'h3').length,
  li: blocks.filter((b) => b.items).reduce((n, b) => n + b.items.length, 0),
  tr: blocks.filter((b) => b.kind === 'table').reduce((n, b) => n + b.rows.length, 0),
  formula: blocks.filter((b) => b.kind === 'formula').length,
  p: blocks.filter((b) => b.kind === 'p').length,
});

/** The PDF's outline titles (fpdf writes one per h2 and h3) and its Info keywords, read as plain text. */
const pdfText = pdf.toString('latin1');
const pdfUnescape = (s) => s.replace(/\\([()\\])/g, '$1');

  it('is one record with a PDF download and the full paper in HTML, built from whitepaper.md', () => {
    assert.match(paper, /id="zenodo-record"/);
    assert.match(paper, /<a class="dl" href="shear-whitepaper\.pdf" download>/);
    assert.match(paper, /<title>Shear Whitepaper<\/title>/);
    assert.match(paper, /Version 3\.3\.7/);
    assert.match(paper, /<!-- paper:start -->/);
    assert.match(paper, /<!-- paper:end -->/);
    const headings = [...paperMd.matchAll(/^## (.+)$/gm)].map((m) => m[1]);
    assert.deepEqual(headings, PAPER_SECTIONS, 'whitepaper.md has exactly its fifteen sections');
    for (const h of headings) {
      const esc = h.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
      assert.match(paper, new RegExp(`<h2 id="[a-z0-9-]+">${esc}</h2>`), `page carries section: ${h}`);
    }
    // Round 16: the Sources section is the last h2, in the md and on the page. C-1018: 3.3.2 adds section 13, so fifteen.
    assert.equal(PAPER_SECTIONS.length, 15);
    assert.equal(headings.length, 15, 'whitepaper.md has fifteen h2 headings');
    assert.equal([...paper.matchAll(/<h2 id=/g)].length, 15, 'the page has exactly the fifteen sections');
    assert.equal([...paper.matchAll(/<h2 id="([^"]+)">/g)].map((m) => m[1]).at(-1), 'sources', 'the Sources section is the last h2 on the page');
    assert.equal(pdf.subarray(0, 5).toString(), '%PDF-');
    assert.ok(pdf.length > 50_000);
    const src = fs.readFileSync(path.join(here, '../whitepaper/build_pdf.py'), 'utf8');
    assert.match(src, /whitepaper\.md/);
    assert.match(src, /paper:start/);
  });

  it('the page paper is whitepaper.md block by block: every heading, paragraph, list item, table row and the formula, with the same text', () => {
    const want = bodyBlocks(paperMd);
    const have = pageBlocks(paper);
    assert.deepEqual(countOf(have), countOf(want), 'block counts (h2, h3, li, tr, formula, p)');
    assert.equal(have.length, want.length, 'block count');
    want.forEach((b, k) => assert.deepEqual(have[k], b, `block ${k + 1} (${b.kind})`));
    assert.equal(countOf(want).formula, 1, 'the supply identity formula');
  });

  it('the page and the PDF are stamped with the sha256 of the committed whitepaper.md, so a stale build fails', () => {
    const pageStamp = paper.match(/<!-- paper:start -->\n<!-- built from whitepaper\.md sha256 ([0-9a-f]{64}) -->\n/)?.[1];
    assert.equal(pageStamp, paperSha, 'the page stamp (an HTML comment inside the paper markers)');
    const pdfStamp = pdfText.match(/\/Keywords \(whitepaper\.md sha256 ([0-9a-f]{64})\)/)?.[1];
    assert.equal(pdfStamp, paperSha, 'the PDF keywords stamp');
    const outline = [...pdfText.matchAll(/\/Title \(((?:\\.|[^\\)])*)\)/g)].map((m) => pdfUnescape(m[1])).filter((x) => x !== 'Shear Whitepaper');
    const heads = bodyBlocks(paperMd).filter((b) => b.kind === 'h2' || b.kind === 'h3').map((b) => b.text);
    assert.deepEqual(outline, heads, 'the PDF outline carries every h2 and h3 of whitepaper.md, in order');
  });

  it('the PDF running header carries the version from the md version line, as build_pdf.py derives it', () => {
    const line = paperMd.split('\n').find((l) => l.trim() && !l.startsWith('#'));
    const m = line.match(/^(Version \d+(?:\.\d+)+) · \d{1,2} [A-Z][a-z]+ \d{4} · shear\.digital$/);
    assert.ok(m, `the md version line: ${line}`);
    const src = fs.readFileSync(path.join(here, '../whitepaper/build_pdf.py'), 'utf8');
    assert.match(src, /pdf\.version = subtitle\.split\(" · "\)\[0\]\.strip\(\)/, 'build_pdf.py takes the version from the md version line');
    assert.match(src, /self\.cell\(0, 6, f"Shear Whitepaper {2}· {2}\{self\.version\}"/, 'the running header prints that version');
    assert.ok(paper.includes(m[1]), `the page shows ${m[1]}`);
    // site/whitepaper/test_build_pdf.py runs build_pdf() with fpdf stubbed and reads the header text itself.
  });

  it('is Version 3.3.7 of 18 December 2026 in whitepaper.md and on the page record', () => {
    const line = paperMd.split('\n').find((l) => l.trim() && !l.startsWith('#'));
    assert.equal(line.trim(), 'Version 3.3.7 · 18 December 2026 · shear.digital', 'the md version line, printed on the PDF cover and in its header');
    assert.match(paper, /<span class="chip">Version 3\.3\.7<\/span>/, 'the page record chip');
    assert.match(paper, /<p class="lede"><strong>SHE is private\.<\/strong> Shear project · 18 December 2026 · /, 'the page lede date');
    assert.match(paper, /<div class="k">Publication date<\/div><div class="v">18 December 2026<\/div>/, 'the page publication date');
    for (const doc of [paperMd, paper]) {
      assert.doesNotMatch(doc, /Version 3\.0/);
      assert.doesNotMatch(doc, /Version 3\.1/);
      assert.doesNotMatch(doc, /20 November 2026/);
      assert.doesNotMatch(doc, /21st December 2026/);
      assert.doesNotMatch(doc, /Version 3\.2 ·/);
      assert.doesNotMatch(doc, /Version 3\.3\.2/);
      assert.doesNotMatch(doc, /Version 3\.3\.3/);
      assert.doesNotMatch(doc, /Version 3\.3\.4/);
      assert.doesNotMatch(doc, /21 November 2026/);
    }
  });

  // WEB nit: only the published files go to the live /whitepaper/ folder; the build test stays in the repo.
  // Round 16 (owner rulings 21 Nov 2026): measured-sizes.json, the measured figures behind the paper's numbers and
  // its shares-per-round floor, names internal review packs, so it is a test fixture (site/tests/fixtures/) and is
  // never published: the list names the four published files.
  it('the whitepaper deploy list names the four published files and never a test file or the measured-sizes fixture', () => {
    const dir = path.join(here, '../whitepaper');
    const raw = fs.readFileSync(path.join(dir, 'DEPLOY_FILES'), 'utf8');
    // CA nit (round 4): no script reads the list, so the file itself says what a deploy does with it.
    assert.match(raw, /^# A deploy copies exactly the files listed here to shear\.digital\/whitepaper\/, and nothing else\.$/m);
    const listed = raw.split(/\r?\n/).map((l) => l.trim()).filter((l) => l && !l.startsWith('#'));
    assert.deepEqual([...listed].sort(), ['build_pdf.py', 'index.html', 'shear-whitepaper.pdf', 'whitepaper.md']);
    assert.equal(fs.existsSync(path.join(dir, 'measured-sizes.json')), false, 'measured-sizes.json is not in the published folder');
    assert.ok(fs.statSync(path.join(here, 'fixtures/measured-sizes.json')).isFile(), 'measured-sizes.json is a test fixture');
    for (const f of listed) {
      assert.ok(fs.statSync(path.join(dir, f)).isFile(), `${f} is a file in site/whitepaper`);
      assert.doesNotMatch(f, /(?:^|[_.-])tests?(?:[_.-]|$)|\.pyc$|__pycache__|[\/\\]/i, `${f} is not a test file or a path`);
    }
    for (const f of fs.readdirSync(dir)) {
      if (f === 'DEPLOY_FILES' || f === '__pycache__') continue;
      if (/^test_/.test(f)) assert.equal(listed.includes(f), false, `${f} is not deployed`);
      else assert.ok(listed.includes(f), `${f} is published, so it is on the deploy list`);
    }
    assert.equal(listed.includes('test_build_pdf.py'), false);
  });

  it('whitepaper.md uses only the blocks build_pdf.py reads: headings of level 1 to 3, no other # line', () => {
    assert.doesNotMatch(paperMd, /^#(?!#{0,2} )/m, 'only #, ## and ### headings');
    assert.doesNotThrow(() => mdBlocks(paperMd));
    assert.throws(() => mdBlocks('# T\n\n#### Note\n'), /no block takes/);
    assert.throws(() => mdBlocks('# T\n\n#3 rule\n'), /no block takes/);
    const src = fs.readFileSync(path.join(here, '../whitepaper/build_pdf.py'), 'utf8');
    assert.match(src, /no block takes/, 'build_pdf.py stops on a line no block takes, rather than looping');
    assert.match(src, /unknown block/, 'build_pdf.py refuses a block kind it cannot render');
  });
});

describe('deploy headers', () => {
  it('SSL vhosts send HSTS; the pool takes miners on this machine only, behind the stream edge', () => {
    const root = path.join(here, '../..');
    const boot = fs.readFileSync(path.join(root, 'deploy/nginx-boot.shear.digital.conf'), 'utf8');
    assert.match(boot, /Strict-Transport-Security/);
    assert.equal(fs.existsSync(path.join(root, 'deploy/nginx-admin.shear.digital.conf')), false);
    // The old stratum units and their reload script went with the C miner (v11.2.1). The pool
    // (deploy/shear-pool.service, pool/src/main.js) now holds the stratum, on loopback only.
    for (const gone of ['deploy/reload-stratum-units.sh', 'deploy/STRATUM_CHECKLIST.md']) {
      assert.equal(fs.existsSync(path.join(root, gone)), false, gone);
    }
    const unit = fs.readFileSync(path.join(root, 'deploy/shear-pool.service'), 'utf8');
    // (The unit starts the pool's pack by its launcher, which runs pool/src/main.js of the pack.)
    assert.match(unit, /^ExecStart=\/opt\/shear-pool\/shear-pool$/m);
    assert.match(unit, /^Environment=SHEAR_STRATUM=3333$/m);
    const main = fs.readFileSync(path.join(root, 'pool/src/main.js'), 'utf8');
    const at = main.indexOf('return startShearPool({');
    assert.ok(at >= 0, 'main.js starts the pool with startShearPool');
    const call = main.slice(at);
    assert.ok(call.indexOf('});') > 0, 'the startShearPool call closes');
    assert.doesNotMatch(call.slice(0, call.indexOf('});')), /^\s*host\b/m, 'main.js names no stratum host: the pool keeps its loopback default');
    const shearBoot = fs.readFileSync(path.join(root, 'pool/src/shear_boot.js'), 'utf8');
    assert.match(shearBoot, /export async function startShearPool\(\{ book, host = '127\.0\.0\.1',/);
    const login = fs.readFileSync(path.join(root, 'pool/src/shear_login.js'), 'utf8');
    assert.match(login, /export function startStratum\(\{[^}]*host = '127\.0\.0\.1',/);
    const edge = fs.readFileSync(path.join(root, 'deploy/nginx-stratum-edge.conf'), 'utf8');
    assert.match(edge, /proxy_pass 127\.0\.0\.1:3333;/);
  });
});

// PE-87 (owner ruling 21 Nov): in the Reserve, interest is the locked return,
// an interest claim is a stake claim, and a Reserve reward is the locked
// return. Mining keeps "reward". Public text never says how the Reserve rate
// is set or links it to banking rates; it says only that the protocol sets it
// inside every node before each epoch, that no operator, developer or vote
// can enter, set or change it, and that it is fixed for the epoch.
const RESERVE_RULED_OUT = [
  /\binterest\b/i,
  /\bearn(s|ed|ing|ings)?\b/i,
  /\byield\b/i,
  /\bAPR\b/i,
  /annual rate/i,
  /staking rate/i,
  /\bsavings\b/i,
  /\binvestment\b/i,
  /principal and earnings/i,
  /\bpays?\b[^.]*\bon locked SHE/i,
  /\brewards?\b/i,
  /issuance rate/i,
  /\bbanks?\b|base rate|policy rate|central/i,
];

/** Sentences of a page's prose (tags dropped). */
function sentences(raw) {
  const text = raw
    .replace(/\'/g, "'")
    .replace(/<[^>]+>/g, ' ')
    .replace(/&amp;/g, '&');
  return text.split(/(?<=[.!?])\s+|\n|'\s*\+\s*'/).map((s) => s.trim()).filter(Boolean);
}

/** A sentence about the Reserve: the Reserve, a lock, a stake claim, a withdraw or the rate. */
const RESERVE_TOPIC = /\bReserve\b|\block(s|ed)?\b|stake claim|\bwithdraw|\bthe rate\b|\bidle\b|\bportal\b/i;

function reserveHits(rel, raw) {
  const out = [];
  for (const s of sentences(raw)) {
    if (!RESERVE_TOPIC.test(s)) continue;
    for (const re of RESERVE_RULED_OUT) {
      if (re.test(s)) out.push(`${rel}: ${re} in: ${s.slice(0, 220)}`);
    }
  }
  return out;
}

function siteFiles(dir, acc = []) {
  for (const ent of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, ent.name);
    const rel = path.relative(path.join(here, '..'), full).split(path.sep).join('/');
    if (ent.isDirectory()) {
      if (rel === 'whitepaper' || rel === 'tests') continue;
      siteFiles(full, acc);
    } else if (/\.(html|js|mjs|json)$/.test(ent.name)) {
      acc.push({ rel, full });
    }
  }
  return acc;
}

describe('PE-87: Reserve wording on the public site', () => {
  it('the docs Reserve pages and governance use the ruled words', () => {
    const gov = fs.readFileSync(path.join(here, '../governance.html'), 'utf8');
    const hits = [...reserveHits('site/docs/content.js', content), ...reserveHits('site/governance.html', gov)];
    assert.deepEqual(hits, [], hits.join('\n'));
  });

  it('every public site page and the README use the ruled Reserve words', () => {
    const hits = [];
    for (const { rel, full } of siteFiles(path.join(here, '..'))) {
      hits.push(...reserveHits(`site/${rel}`, fs.readFileSync(full, 'utf8')));
    }
    for (const rel of ['README.md']) {
      hits.push(...reserveHits(rel, fs.readFileSync(path.join(here, '../..', rel), 'utf8')));
    }
    assert.deepEqual(hits, [], hits.join('\n'));
  });

  it('no public site file names APR figures or a bank roster for the Reserve rate', () => {
    const hits = [];
    for (const { rel, full } of siteFiles(path.join(here, '..'))) {
      const raw = fs.readFileSync(full, 'utf8');
      if (/\bapr\w*|of-banks|central bank|policy rate/i.test(raw)) hits.push(`site/${rel}`);
    }
    assert.deepEqual(hits, []);
  });

  it('the rate page and governance state the rate only as ruled', () => {
    const gov = fs.readFileSync(path.join(here, '../governance.html'), 'utf8');
    for (const [rel, raw] of [['site/docs/content.js', content], ['site/governance.html', gov]]) {
      assert.match(raw, /set automatically by the protocol inside every node before each epoch/, rel);
      assert.match(raw, /No operator, developer or vote can enter, set or change it/, rel);
      assert.match(raw, /fixed for the epoch/, rel);
    }
  });
});
