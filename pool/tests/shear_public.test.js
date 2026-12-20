// Public pool pages. They must not ask for an address or send a view key.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { SUPPLY_FIELDS, SUPPLY_STATUSES } from '../../crypto/qr/supply.js';
import { parseMinerLogin } from '../../crypto/qr/miner_login.js';

const repo = join(dirname(fileURLToPath(import.meta.url)), '../..');
const read = (rel) => readFileSync(join(repo, rel), 'utf8');

test('the miner page does not ask for an address or send a view key', () => {
  const miner = read('pool/public/miner.html');
  assert.equal(miner.includes('mining address'), false);
  assert.equal(miner.includes('x-shear-view'), false);
  assert.equal(miner.includes('#k='), false);
});

test('the explorer intro does not tell the reader to offer an address', () => {
  const explorer = read('pool/public/explorer.html');
  const intro = explorer.slice(explorer.indexOf('<h1>Shear explorer</h1>'), explorer.indexOf('id="live-pulse"'));
  assert.equal(intro.includes('she1'), false);
});

test('the start-mining panel does not offer a thread command or a prebuilt miner', () => {
  const home = read('pool/public/index.html');
  const panel = home.slice(home.indexOf('id="start-mining"'), home.indexOf('id="testnet-banner"'));
  assert.equal(panel.includes('threads'), false);
  assert.equal(panel.includes('ShearK 3.1'), false);
});

// Mainnet is the default network. As served, before any stats arrive, a pool page shows no
// testnet banner, pill or word and names shear-mainnet-q1. The testnet labels stay in the page
// and applyNetwork shows them only when the stats name shear-testnet-q1.
const POOL_PAGES = ['pool/public/index.html', 'pool/public/explorer.html', 'pool/public/miner.html'];
const TESTNET_BANNER = "Public Testnet: Shear v13 (Shear's Quantum-Immune Ledger Locks)";

function servedText(html) {
  let text = html.replace(/<script\b[^>]*>[\s\S]*?<\/script>/gi, '').replace(/<style\b[^>]*>[\s\S]*?<\/style>/gi, '');
  text = text.replace(/<(\w+)\b[^>]*\shidden\b[^>]*>[\s\S]*?<\/\1>/g, '');
  return text.replace(/<[^>]+>/g, ' ');
}

test('as served, the pool pages show no testnet banner, pill or word and name shear-mainnet-q1', () => {
  for (const rel of POOL_PAGES) {
    const page = read(rel);
    assert.equal(page.includes('data-testnet-pill="1"'), false, `${rel} mounts the chrome without the pill`);
    assert.match(page, /<(div|p) id="testnet-banner"[^>]*\shidden>/, `${rel} serves the testnet banner hidden`);
    assert.doesNotMatch(servedText(page), /testnet/i, `${rel} served text names no testnet`);
    assert.equal(page.includes(TESTNET_BANNER), true, `${rel} keeps the testnet banner text for the testnet`);
    assert.doesNotMatch(page, /\|\| 'shear-testnet-q1'/, `${rel} has no testnet fallback name`);
  }
  const home = read('pool/public/index.html');
  assert.match(home, /id="network">shear-mainnet-q1</);
  assert.match(home, /const netName = s\.magic \|\| s\.network \|\| 'shear-mainnet-q1';/);
  assert.match(home, /applyNetwork\(netName\);/);
  assert.match(home, /#testnet-banner\[hidden\] \{ display:none !important; \}/);
  const explorer = read('pool/public/explorer.html');
  assert.match(explorer, /\(stats\.magic \|\| stats\.network \|\| 'shear-mainnet-q1'\)/);
  assert.match(explorer, /applyNetwork\(stats\.magic \|\| stats\.network \|\| 'shear-mainnet-q1'\);/);
  assert.match(read('pool/public/miner.html'), /applyNetwork\(s && \(s\.magic \|\| s\.network\)\);/);
});

function fakeElement(fields) {
  return { hidden: false, textContent: '', ...fields };
}

// A tiny document built from the served page: the elements applyNetwork touches, with the
// mounted chrome's banner-tools where the page mounts the shared chrome.
function fakeDocument(page) {
  const byId = {};
  for (const id of ['testnet-banner', 'testnet-word', 'live-pulse']) {
    const m = page.match(new RegExp(`<(\\w+) [^>]*id="${id}"[^>]*>([^<]*)<`));
    if (m) byId[id] = fakeElement({ hidden: /\shidden\b/.test(m[0]), textContent: m[2] });
  }
  const lockupMatch = page.match(/<span class="she-private-lockup">([^<]*)</);
  const lockup = lockupMatch ? fakeElement({ textContent: lockupMatch[1] }) : null;
  let pill = null;
  const tools = page.includes('id="shear-chrome-root"')
    ? {
        firstChild: null,
        insertBefore(node) {
          assert.equal(node.className, 'shear-chrome-pill');
          node.remove = () => { pill = null; };
          pill = node;
        },
      }
    : null;
  return {
    byId,
    lockup,
    pill: () => pill,
    getElementById: (id) => byId[id] || null,
    querySelector(sel) {
      if (sel === '.she-private-lockup') return lockup;
      if (sel === '#shear-chrome-root .banner-tools') return tools;
      if (sel === '#shear-chrome-root .shear-chrome-pill') return pill;
      throw new Error(`unexpected selector ${sel}`);
    },
    createElement: (tag) => fakeElement({ tag, className: '' }),
  };
}

test('applyNetwork shows the testnet labels for shear-testnet-q1 and hides them for shear-mainnet-q1', () => {
  for (const rel of POOL_PAGES) {
    const page = read(rel);
    const fn = page.match(/function applyNetwork\(name\) \{[\s\S]*?\n    \}/);
    assert.ok(fn, `${rel} must ship applyNetwork`);
    const doc = fakeDocument(page);
    const applyNetwork = new Function('document', `${fn[0]}; return applyNetwork;`)(doc);
    const chrome = page.includes('id="shear-chrome-root"');
    const home = rel === 'pool/public/index.html';
    assert.equal(doc.byId['testnet-banner'].hidden, true, `${rel} serves the banner hidden`);
    assert.equal(doc.byId['live-pulse'].textContent, 'live', `${rel} serves the pulse as live`);
    if (doc.lockup) assert.equal(doc.lockup.textContent, 'Shear', `${rel} serves the lockup as Shear`);
    if (home) assert.equal(doc.byId['testnet-word'].hidden, true);

    applyNetwork('shear-testnet-q1');
    assert.equal(doc.byId['testnet-banner'].hidden, false, `${rel} shows the testnet banner`);
    assert.equal(doc.byId['testnet-banner'].textContent, TESTNET_BANNER);
    assert.equal(doc.byId['live-pulse'].textContent, 'live · testnet', `${rel} pulse names the testnet`);
    if (doc.lockup) assert.equal(doc.lockup.textContent, 'Shear testnet');
    if (home) assert.equal(doc.byId['testnet-word'].hidden, false);
    if (home) assert.equal(doc.byId['testnet-word'].textContent, 'Testnet.');
    assert.equal(Boolean(doc.pill()), chrome, `${rel} pill follows the shared chrome`);
    if (chrome) assert.equal(doc.pill().textContent, 'Testnet');
    applyNetwork('shear-testnet-q1');
    assert.equal(doc.byId['live-pulse'].textContent, 'live · testnet', `${rel} a repeat call keeps the labels`);

    for (const name of ['shear-mainnet-q1', undefined]) {
      applyNetwork('shear-testnet-q1');
      applyNetwork(name);
      assert.equal(doc.byId['testnet-banner'].hidden, true, `${rel} ${name}: no testnet banner`);
      assert.equal(doc.byId['live-pulse'].textContent, 'live', `${rel} ${name}: pulse is live`);
      if (doc.lockup) assert.equal(doc.lockup.textContent, 'Shear');
      if (home) assert.equal(doc.byId['testnet-word'].hidden, true);
      assert.equal(doc.pill(), null, `${rel} ${name}: no testnet pill`);
    }

    doc.byId['live-pulse'].textContent = 'unknown miner';
    applyNetwork('shear-testnet-q1');
    assert.equal(doc.byId['live-pulse'].textContent, 'unknown miner', `${rel} leaves a status pulse alone`);
  }
});

// A page's own functions, as it ships them, by name (each at the script's indent).
function pageFunctions(page, names) {
  return names.map((name) => {
    const fn = page.match(new RegExp(`\\n    function ${name}\\([^)]*\\) \\{[\\s\\S]*?\\n    \\}`));
    assert.ok(fn, `the page must ship ${name}`);
    return fn[0];
  }).join('\n');
}

// The explorer's supply cards (the Public Supply Audit) are drawn from the pool's
// /api/explorer/circulation answer alone: pool/src/shear_supply.js read() gives the audit's
// figures in rho, as decimal text, under the names of SUPPLY_FIELDS, with the audit's status.
// read() itself says 'pending' or 'mismatch', or passes on the replay's own 'verified',
// 'unproven' or 'mismatch'; 'unverifiable' is the word of the audit tool, never of the pool.
const POOL_SUPPLY_WORDS = ['verified', 'unproven', 'mismatch', 'pending'];
const SUPPLY_CARD_IDS = ['ex-circ-she', 'ex-avg-reward', 'ex-reserve-vault', 'ex-circulating', 'ex-emitted', 'ex-note-count', 'ex-reserve-minted'];

// An answer of read()'s shape. The circulating figure is past what a double holds exactly.
function circulationBody(status, more = {}) {
  const fields = {
    circulating: '123456789012345678901',
    potEmitted: '150000000000000',
    hashBonusEmitted: '12100004829440',
    lockedShe: '5000000000000',
    lockedReturnAccrued: '30000000',
    lockedReturnMinted: '20000000',
    burned: '0',
  };
  assert.deepEqual(Object.keys(fields), [...SUPPLY_FIELDS], 'the sample carries the pool fields, in order');
  const checked = status === 'verified' || status === 'unproven';
  return {
    ok: true,
    network: 'shear-mainnet-q1',
    book: 'ab'.repeat(16),
    genesis: 'cd'.repeat(32),
    status,
    height: 14,
    tip: 'ef'.repeat(32),
    tipHeight: 14,
    ...fields,
    difference: checked ? '0' : null,
    proofsChecked: [[1, 14]],
    proofsUnchecked: status === 'unproven' ? [[1, 3]] : [],
    ...more,
  };
}

function explorerSupply() {
  const page = read('pool/public/explorer.html');
  const painted = {};
  const setText = (id, value) => { painted[id] = String(value); };
  const fns = new Function('setText', `${pageFunctions(page, ['rhoOf', 'rhoShe', 'supplyWord', 'supplyCards', 'paintSupply'])}; return { paintSupply };`)(setText);
  return {
    paint(body) {
      for (const id of Object.keys(painted)) delete painted[id];
      fns.paintSupply(body);
      return { ...painted };
    },
  };
}

test('the explorer supply word is the pool status word, and no other word is shown as one', () => {
  const page = read('pool/public/explorer.html');
  const supplyWord = new Function(`${pageFunctions(page, ['supplyWord'])}; return supplyWord;`)();
  for (const word of POOL_SUPPLY_WORDS) {
    assert.ok(SUPPLY_STATUSES.includes(word), `${word} is an audit status`);
    assert.equal(supplyWord(word), word, `${word} is shown as the pool sent it`);
  }
  for (const other of ['unverifiable', 'ok', 'MISMATCH', 'Verified', '', null, undefined, 0, {}]) {
    assert.equal(supplyWord(other), null, `${String(other)} is no word of the pool`);
  }
});

test('the explorer supply cards draw the pool circulation figures in SHE with integer arithmetic', () => {
  const supply = explorerSupply();
  const cards = (word) => ({
    'ex-circ-she': `1234567890.12345678 SHE · ${word}`,
    // (pot + hash bonus) / height in rho, rounded down: 162100004829440 / 14 = 11578571773531.
    'ex-avg-reward': `115.78571773 SHE · ${word}`,
    'ex-reserve-vault': `50.00000000 SHE · ${word}`,
    'ex-circulating': `1234567890.12345678 SHE · ${word}`,
    'ex-emitted': `1621.00004829 SHE · ${word}`,
    'ex-note-count': '—',
    'ex-reserve-minted': `0.00020000 SHE · ${word}`,
  });
  assert.deepEqual(supply.paint(circulationBody('verified')), cards('verified'));
  assert.deepEqual(supply.paint(circulationBody('unproven')), cards('unproven'));
  assert.deepEqual(supply.paint(circulationBody('mismatch', { at: 9 })), cards('mismatch'));

  // While the audit is behind the chain its figures are not today's: the cards say pending.
  const pending = Object.fromEntries(SUPPLY_CARD_IDS.map((id) => [id, id === 'ex-note-count' ? '—' : 'pending']));
  assert.deepEqual(supply.paint(circulationBody('pending', { reason: 'time_budget' })), pending);

  // A read that failed, an answer with no pool word, or a word the pool never sends: a dash
  // on every card, never an invented 0 and never mismatch.
  const dashes = Object.fromEntries(SUPPLY_CARD_IDS.map((id) => [id, '—']));
  for (const body of [null, undefined, {}, [], { ok: false, reason: 'not_found' }, circulationBody('unverifiable'), circulationBody(undefined)]) {
    assert.deepEqual(supply.paint(body), dashes, JSON.stringify(body));
  }

  // A figure that is no plain decimal text is no figure: that card alone shows a dash.
  for (const bad of [162100004829440, '-5', '01', '1.5', '1e11', '', null]) {
    const got = supply.paint(circulationBody('verified', { lockedShe: bad, potEmitted: bad }));
    assert.equal(got['ex-reserve-vault'], '—', `lockedShe ${String(bad)}`);
    assert.equal(got['ex-emitted'], '—', `potEmitted ${String(bad)}`);
    assert.equal(got['ex-avg-reward'], '—', `potEmitted ${String(bad)}`);
    assert.equal(got['ex-circulating'], '1234567890.12345678 SHE · verified');
  }
  // No average before the first block.
  assert.equal(supply.paint(circulationBody('verified', { height: 0 }))['ex-avg-reward'], '—');
});

test('the explorer reads its supply cards from /api/explorer/circulation, not from fields the pool does not serve', () => {
  const page = read('pool/public/explorer.html');
  assert.match(page, /const circ = await fetchJson\('\/explorer\/circulation'\)\.catch\(function \(\) \{ return null; \}\);/);
  assert.match(page, /paintSupply\(circ\);/);
  for (const stale of ['supplyStatus', 'circulatingNanos', 'reserveMintedNanos', 'potEmittedNanos', 'hashBonusEmittedNanos', 'reserveVaultNanos', 'noteCount', 'circ.emitted', 'paintHolders', 'supplyPaint']) {
    assert.equal(page.includes(stale), false, `the explorer no longer reads ${stale}`);
  }
  // Every supply card is on the page, once.
  for (const id of SUPPLY_CARD_IDS) assert.equal(page.split(`id="${id}"`).length, 2, id);
});

// The miner page takes the pool's worker-name rule (crypto/qr/miner_login.js, the rule the
// pool's /api/miner/ route takes) and reads the singular route the pool serves.
test('the miner page takes exactly the pool worker-name rule and reads /api/miner/NAME', () => {
  const page = read('pool/public/miner.html');
  const { minerTagOk, minerApi } = new Function(`${pageFunctions(page, ['minerTagOk', 'minerApi'])}; return { minerTagOk, minerApi };`)();
  const names = [
    'Rig_One-01', 'a', 'A_b-9', 'x'.repeat(32), 'x'.repeat(33), '', 'm0123abcd', 'MINER',
    'she1abc', 'SHEAR1x', 'ssa1q', 'shear', 'she', '0123456789abcdef0123456789ABCDEF',
    '0123456789abcdef0123456789abcde', 'rig.01', 'rig 01', 'rig/01', '../x', 'r%41', 'ri\u00e9', null, 123, undefined,
  ];
  for (const name of names) {
    const ok = parseMinerLogin({ worker: name }).ok;
    assert.equal(minerTagOk(name), ok, `${String(name)}: the page agrees with the pool`);
    assert.equal(minerApi(name), ok ? `/api/miner/${name}` : null, `${String(name)}: the route`);
  }
  assert.equal(page.includes('/api/miners/'), false, 'no plural route');
  assert.equal(page.includes('m[0-9a-f]{8}'), false, 'no old tag form');
  assert.match(page, /const path = minerApi\(tag\);/);
  assert.match(page, /fetch\(path \+ '\?_=' \+ Date\.now\(\), \{/);
});

test('the example nginx site serves the miner page for /miner/NAME', () => {
  const conf = read('pool/deploy/nginx-mypool.site.conf');
  const tls = conf.slice(conf.indexOf('listen 443 ssl;'));
  assert.ok(conf.indexOf('listen 443 ssl;') > 0);
  assert.match(tls, /\n    location \^~ \/miner\/ \{\n        try_files \/miner\.html =404;\n    \}\n/);
  assert.equal(conf.split('location ^~ /miner/').length, 2, 'one miner location');
});

test('the public site config serves the miner page for a worker name, after its refusal of wallet names', () => {
  const conf = read('deploy/nginx-pool.shear.digital.conf');
  const refuse = conf.indexOf('location ~* ^/miner/(she1|shear1) {');
  const serve = conf.indexOf('location ~ ^/miner/[A-Za-z0-9_-]+$ {\n        access_log off;\n        try_files /miner.html =404;\n    }');
  assert.ok(refuse > 0 && serve > refuse, 'the page location comes after the refusal (nginx takes the first regex that matches)');
  assert.equal(conf.includes('location ^~ /miner/'), false, 'a prefix location would win over the refusal');
});

test('the miner page reads a name with a broken escape as no name, and does not stop', () => {
  const page = read('pool/public/miner.html');
  assert.match(page, /const tag = \(\(\) => \{ try \{ return decodeURIComponent\(/);
  assert.equal(page.split('decodeURIComponent(').length, 2);
  const { minerTagOk } = new Function(`${pageFunctions(page, ['minerTagOk'])}; return { minerTagOk };`)();
  assert.equal(minerTagOk('%'), false);
});

