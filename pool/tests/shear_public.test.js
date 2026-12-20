// Public pool pages. They must not ask for an address or send a view key.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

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
