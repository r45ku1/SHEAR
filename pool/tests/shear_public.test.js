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
  const panel = home.slice(home.indexOf('id="start-mining"'), home.indexOf('id="freeze-banner"'));
  assert.ok(panel.length > 0 && panel.includes('Start mining'));
  assert.equal(panel.includes('threads'), false);
  assert.equal(panel.includes('ShearK 3.1'), false);
});

// The pool runs mainnet. A pool page carries no testnet banner, word or pill, and no switch that
// would show one: it names shear-mainnet-q1 before any stats arrive, and the network the stats
// name after.
const POOL_PAGES = ['pool/public/index.html', 'pool/public/explorer.html', 'pool/public/miner.html'];

function servedText(html) {
  let text = html.replace(/<script\b[^>]*>[\s\S]*?<\/script>/gi, '').replace(/<style\b[^>]*>[\s\S]*?<\/style>/gi, '');
  text = text.replace(/<(\w+)\b[^>]*\shidden\b[^>]*>[\s\S]*?<\/\1>/g, '');
  return text.replace(/<[^>]+>/g, ' ');
}

test('the pool pages carry no testnet banner, word, pill or switch, and name shear-mainnet-q1', () => {
  for (const rel of POOL_PAGES) {
    const page = read(rel);
    assert.equal(page.includes('data-testnet-pill'), false, `${rel} mounts the chrome without a pill`);
    assert.doesNotMatch(page, /testnet-banner|testnet-word|shear-chrome-pill|applyNetwork|Public Testnet/, `${rel} has no testnet label or switch`);
    assert.doesNotMatch(servedText(page), /testnet/i, `${rel} served text names no testnet`);
    assert.doesNotMatch(page, /'shear-testnet/, `${rel} has no testnet name in its script`);
  }
  for (const rel of ['pool/public/pool-theme.css', 'pool/public/shared/shear-chrome.css', 'pool/public/shared/shear-chrome.js']) {
    assert.doesNotMatch(read(rel), /testnet-banner|shear-chrome-pill|testnetPill/, `${rel} styles no testnet label`);
  }
  const home = read('pool/public/index.html');
  assert.match(home, /id="network">shear-mainnet-q1</);
  assert.match(home, /const netName = s\.magic \|\| s\.network \|\| 'shear-mainnet-q1';/);
  assert.match(home, /if \(net\) net\.textContent = netName;/);
  const explorer = read('pool/public/explorer.html');
  assert.match(explorer, /pulse\.textContent = 'live · ' \+ \(stats\.magic \|\| stats\.network \|\| 'shear-mainnet-q1'\) \+ ' · height '/);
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

