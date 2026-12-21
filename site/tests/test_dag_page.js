import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';
import { blueShareTotals, orbitSeats, shareUnit } from '../dag/blue_shares.js';

const here = path.dirname(fileURLToPath(import.meta.url));
const pagePaths = [
  path.join(here, '../dag/index.html'),
  path.join(here, '../../dag/index.html'),
];
const pages = pagePaths.map((p) => fs.readFileSync(p, 'utf8'));
const page = pages[0];

function navLabels(html) {
  return [...html.matchAll(/<a class="nav-btn(?: [^"]*)?"[^>]*>([^<]+)<\/a>/g)].map((m) => m[1]);
}

describe('BluNotes page (blunote.shear.digital)', () => {
  it('is SaaS dark, states the blue-set mint, and lists BLU in the navbar', () => {
    for (const html of pages) {
      assert.match(html, /<title>BluNotes<\/title>/);
      assert.match(html, /<meta name="description" content="BluNotes shows the share DAG\./);
      assert.match(html, /<h1>BluNotes<\/h1>/);
      assert.match(html, /aria-label="Live BluNotes share DAG/);
      assert.doesNotMatch(html, /DINS-DAG/);
      assert.doesNotMatch(html, /<h1>DINS<\/h1>/);
      assert.doesNotMatch(html, /aria-label="[^"]*DINS/);
      assert.doesNotMatch(html, /shear-testnet-v11/);
      assert.match(html, /shear-mainnet-q1/);
      assert.doesNotMatch(html, /shear-testnet-v12/);
      assert.match(html, /Continuum 11\.2\.0/);
      assert.doesNotMatch(html, /Continuum 0\.71/);
      assert.doesNotMatch(html, /dag\.shear\.digital/);
      // N5: the blue set is counted from totals; no miner is named.
      assert.match(html, /blue set, counted from the open round's totals; no miner is named/);
      const body = html.slice(html.indexOf('<body'));
      assert.match(body, /BluNotes shows the share DAG\./);
      assert.match(html, /Each round's share DAG and the credit that block pays/);
      assert.doesNotMatch(html, /This page is the open round/);
      assert.match(html, /plus the rho, once\. 1 SHE = 10\^11 rho/);
      assert.doesNotMatch(html, /sheath/);
      assert.doesNotMatch(html, /hash nanos/);
    }
    assert.match(page, /data-theme="dark"/);
    assert.match(page, /Domain=\.shear\.digital/);
    assert.match(page, /saas-dark\.css/);
    assert.match(page, /background:#07090c/);
    assert.doesNotMatch(page, /#eef3f8/);
    assert.doesNotMatch(page, /DINS-DAG/);
    // N5: the blue set is counted from totals; no miner is named.
    assert.match(page, /blue set, counted from the open round's totals/);
    assert.match(page, /not paid a second time/);
    assert.match(page, /Continuum 11\.2\.0/);
    assert.doesNotMatch(page, /Continuum 0\.71/);
    assert.match(page, /href="https:\/\/shear\.digital\/wallet\/">WALLET/);
    assert.match(page, /href="https:\/\/shear\.digital\/node\/">NODE/);
    assert.match(page, /href="https:\/\/shear\.digital\/miner\/">MINER/);
    assert.doesNotMatch(page, /github\.com/);
    assert.doesNotMatch(page, /Continuum 0\.55(?!\.2)/);
    assert.match(page, /ShearK-Miner/);
    assert.doesNotMatch(page, /ShearK 3\.1/);
    assert.doesNotMatch(page, /ShearK 2\.8/);
    assert.match(page, /shear-mainnet-q1/);
    assert.doesNotMatch(page, /shear-testnet-v12/);
    assert.doesNotMatch(page, /shear-testnet-v11/);
    assert.match(page, /Shear Sentinel 11\.2\.0/);
    assert.doesNotMatch(page, /Sentinel v18/);
    assert.doesNotMatch(page, /Wallet download:/);
    assert.doesNotMatch(page, /Node download:/);
    assert.match(page, /Every pack is on the latest release: https:\/\/git\.shear\.digital\/russell\/SHEAR\/releases\/latest\./);
    assert.doesNotMatch(page, /not published yet/);
    assert.doesNotMatch(page, /shear-testnet-v6/);
    assert.match(page, /BluNotes \(BLU\) is a link in the client navbar/);
    assert.match(page, /href="https:\/\/blunote\.shear\.digital\/">BLU</);
    assert.match(page, /href="https:\/\/vortices\.shear\.digital\/"/);
    assert.doesNotMatch(page, /not a button in the client navbar/);
    assert.match(page, /docs\/#\/dins"/);
    assert.match(page, /id="dag"/);
    assert.match(page, /https:\/\/explorer\.shear\.digital\/api\/stats/);
    assert.match(page, /Math\.log\(1 \+ n\)/);
    assert.match(page, /function headerTipMs\(hex\)/);
    assert.match(page, /nodesOnline/);
    assert.match(page, /r = ln\(1 \+ n\)/);
    assert.match(page, /from '\.\/blue_shares\.js'/);
    assert.match(page, /blueShareTotals\(stats\)/);
    assert.match(page, /orbitSeats\(stats\.gossipWorkerCount, stats\.gossipBlueCount\)/);
    assert.doesNotMatch(page, /stats\.gossipWorkers\b|stats\.workers/);
    assert.match(page, /id="f-blue"/);
    assert.match(page, /#3d7bff/);
    assert.match(page, /blue shares/);
    assert.match(page, /function diamond\(/);
    assert.match(page, /setInterval\(poll, 2000\)/);
    assert.doesNotMatch(page, /\/api\/mempool/);
    assert.doesNotMatch(page, /lastFoundAt/);
    assert.doesNotMatch(page, /demoData/);
    assert.doesNotMatch(page, /\b(?:\d{1,3}\.){3}\d{1,3}\b/);
    assert.doesNotMatch(page, /GHOSTDAG/);
    assert.doesNotMatch(page, /GH\/s|sol\/s|hashes per second/i);
    const labels = navLabels(page);
    assert.deepEqual(labels, ['MAIN', 'POOL', 'EXPLORER', 'MEMPOOL', 'BLU', 'MINER', 'NODE', 'WALLET', 'VORTICES', 'TEAM', 'DONATE', 'DOCS']);
    const nginx = fs.readFileSync(path.join(here, '../../deploy/nginx-dag.shear.digital.conf'), 'utf8');
    assert.match(nginx, /server_name dag\.shear\.digital;/);
    assert.match(nginx, /return 301 https:\/\/blunote\.shear\.digital\$request_uri;/);
    for (const rel of ['../../explorer/explorer.html', '../../pool/public/explorer.html', '../../site/docs/index.html']) {
      const text = fs.readFileSync(path.join(here, rel), 'utf8');
      assert.doesNotMatch(text, /dag\.shear\.digital/);
    }
  });
});

describe('open-round blue shares', () => {
  // N5: the pool sums the open round (pool/src/pool.js openRoundTotals, its
  // counting cases are in tests/test_public_per_miner_sweep_v12.js); the page
  // draws those totals and names no miner.
  it('draws the blue set and orbit from the stats totals, with no identity', () => {
    assert.equal(shareUnit(8), 256);
    assert.equal(shareUnit(0), 0);
    const live = blueShareTotals({ gossipShareTotal: 12, gossipBlueCount: 1, shareBits: 8 });
    assert.equal(live.total, 12);
    assert.equal(live.identities, 1);
    assert.equal(live.glyphs.length, 12);
    assert.equal(live.glyphs[11].ord, 11);
    assert.ok(live.glyphs.every((g) => g.identity === ''));
    assert.equal(blueShareTotals({ gossipShareTotal: 500 }).glyphs.length, 64);
    assert.equal(blueShareTotals({}).total, 0);
    assert.deepEqual(orbitSeats(2, 1), [
      { identity: '', blue: true },
      { identity: '', blue: false },
    ]);
    assert.equal(orbitSeats(0, 0).length, 0);
  });
});

const rounds = [
  {
    id: 'round-z',
    spinePot: 1000,
    pullBookHashNanos: 40,
    shares: [
      { id: 'm-b', parent: 'm-a', hashNanos: 30, arrived: 0 },
      { id: 'm-a', parent: '', hashNanos: 10, arrived: 1 },
      { id: 'm-b', parent: 'other', hashNanos: 99, arrived: 2 },
    ],
  },
  {
    id: 'round-a',
    spinePot: 50,
    pullBookHashNanos: 8,
    shares: [
      { id: 'q', parent: 'p', hashNanos: 8, arrived: 0 },
      { id: 'p', parent: '', hashNanos: 1, arrived: 1 },
    ],
  },
];

function roundSource(html) {
  const match = html.match(/<script id="round-dag">([\s\S]*?)<\/script>/);
  return match ? match[1] : '';
}

function loadRoundPage(html, missing) {
  const source = roundSource(html);
  assert.ok(source.includes('function shearRoundShareDags'), missing);
  assert.ok(source.includes('function shearBlockCredit'), missing);
  assert.ok(source.includes('function paintRoundReadout'), missing);
  const store = { text: '' };
  const element = {
    get textContent() { return store.text; },
    set textContent(value) { store.text = String(value); },
  };
  const sandbox = {
    document: {
      getElementById(id) {
        return id === 'round-dags' ? element : null;
      },
    },
  };
  sandbox.window = sandbox;
  const context = vm.createContext(sandbox);
  vm.runInContext(source, context, { filename: 'site/dag/index.html' });
  return { api: sandbox, store };
}

describe('each round share DAG and the credit that block pays', () => {
  it('builds one DAG per round, with members and parents in identity order', () => {
    for (const html of pages) {
    const { api, store } = loadRoundPage(html, 'missing per-round DAG');
    const dags = JSON.parse(JSON.stringify(api.shearRoundShareDags(rounds)));
    assert.equal(dags.length, rounds.length, 'missing per-round DAG');
    assert.deepEqual(dags.map((dag) => dag.round), ['round-z', 'round-a']);
    assert.deepEqual(dags[0].members, ['m-a', 'm-b']);
    assert.deepEqual(dags[0].links, [
      { id: 'm-a', parent: '' },
      { id: 'm-b', parent: 'm-a' },
    ]);
    assert.deepEqual(dags[1].members, ['p', 'q']);
    assert.deepEqual(dags[1].links, [
      { id: 'p', parent: '' },
      { id: 'q', parent: 'p' },
    ]);
    api.paintRoundReadout(rounds);
    assert.match(store.text, /round round-z/);
    assert.match(store.text, /round round-a/);
    assert.match(store.text, /m-a parent none/);
    assert.match(store.text, /m-b parent m-a/);
    assert.match(store.text, /p parent none/);
    assert.match(store.text, /q parent p/);
    }
  });

  it('pays the pot plus eligible work once and does not pay the hash leg again', () => {
    for (const html of pages) {
    const { api, store } = loadRoundPage(html, 'missing credit');
    const first = JSON.parse(JSON.stringify(api.shearBlockCredit(rounds[0])));
    const second = JSON.parse(JSON.stringify(api.shearBlockCredit(rounds[1])));
    assert.equal(first.potNanos, 1000);
    assert.equal(first.hashNanos, 30 + 10);
    assert.equal(first.pullBookHashNanos, 0);
    assert.equal(first.creditNanos, 1000 + 30 + 10);
    assert.notEqual(first.creditNanos, 1000 + 30 + 10 + 40);
    assert.notEqual(first.hashNanos, 30 + 10 + 99);
    assert.equal(second.potNanos, 50);
    assert.equal(second.hashNanos, 8 + 1);
    assert.equal(second.pullBookHashNanos, 0);
    assert.equal(second.creditNanos, 50 + 8 + 1);
    assert.notEqual(second.creditNanos, 50 + 8 + 1 + 8);
    api.paintRoundReadout(rounds);
    assert.match(store.text, /credit 1040/, 'missing credit');
    assert.match(store.text, /credit 59/, 'missing credit');
    }
  });

  it('paints rounds the feed names and does not invent a DAG from worker counts', () => {
    const countsOnly = {
      gossipWorkers: [{ miner: 'm-a', worker: 'm-a', connected: true, roundHashes: 4 }],
      recentTxs: [{ kind: 'block', height: 2 }],
    };
    for (const html of pages) {
      const { api, store } = loadRoundPage(html, 'missing per-round DAG');
      assert.equal(api.shearRoundsFromStats(countsOnly), null);
      assert.deepEqual(JSON.parse(JSON.stringify(api.shearRoundsFromStats({ rounds }))), JSON.parse(JSON.stringify(rounds)));
      api.paintRoundFeed(countsOnly);
      assert.doesNotMatch(store.text, /m-a parent/);
      assert.doesNotMatch(store.text, /credit \d/);
      assert.match(store.text, /Each round's share DAG and the credit that block pays/);
      api.paintRoundFeed({ rounds });
      assert.match(store.text, /round round-z/);
      assert.match(store.text, /round round-a/);
      assert.match(store.text, /credit 1040/, 'missing credit');
      assert.match(store.text, /credit 59/, 'missing credit');
    }
  });
});
