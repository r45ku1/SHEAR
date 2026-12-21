import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const html = fs.readFileSync(
  path.join(path.dirname(fileURLToPath(import.meta.url)), '../index.html'),
  'utf8',
);

describe('shear.digital client buttons', () => {
  it('home stays on the SaaS dark theme and pins Continuum 11.2.0', () => {
    assert.match(html, /data-theme="dark"/);
    assert.match(html, /Domain=\.shear\.digital/);
    assert.match(html, /css\/saas-dark\.css/);
    assert.match(html, /shared\/shear-chrome\.js/);
    assert.match(html, /data-active="MAIN"/);
    assert.match(html, /Shear mainnet/);
    assert.doesNotMatch(html, /Shear testnet/);
    assert.doesNotMatch(html, /She Is Private|onfidential/);
    assert.match(html, /ADMITv3/);
    assert.doesNotMatch(html, /ADMITv2/);
    assert.match(html, /Continuum 11\.2\.0/);
    assert.doesNotMatch(html, /Continuum 0\.71/);
    assert.match(html, /shear-mainnet-q1/);
    assert.doesNotMatch(html, /shear-testnet-v12/);
    assert.doesNotMatch(html, /shear-testnet-v11/);
    assert.doesNotMatch(html, /shear-testnet-v6/);
    assert.doesNotMatch(html, /testnet-v6/);
    assert.doesNotMatch(html, /Continuum 0\.55/);
    assert.match(html, /cui-ver">11\.2\.0</);
    assert.match(html, /ShearK-Miner/);
    assert.doesNotMatch(html, /ShearK(?:-Miner)? 3\.1/);
    assert.doesNotMatch(html, /ShearK 2\.8/);
    assert.match(html, /href="\/wallet\/"/);
    assert.doesNotMatch(html, /releases\/download\/0\.71\/shear-wallet-0\.71-macos\.dmg/);
    assert.doesNotMatch(html, /shear-wallet-0\.71-macos\.dmg/);
    assert.doesNotMatch(html, /releases\/tag\/0\.71/);
    assert.doesNotMatch(html, /shear-wallet-0\.71/);
    assert.doesNotMatch(html, /Git tag v16|tag 0\.66/);
    assert.doesNotMatch(html, /releases\/download\/v18\/shear-node-v18-macos/);
    assert.doesNotMatch(html, /releases\/download\/v17\//);
    assert.doesNotMatch(html, /releases\/download\/2\.7\//);
    assert.doesNotMatch(html, /0\.60\.1/);
    assert.doesNotMatch(html, /0\.55\.1\.1/);
    assert.doesNotMatch(html, /releases\/tag\/0\.55(?!\.)/);
    assert.doesNotMatch(html, /releases\/download\/0\.55\//);
    assert.match(html, /href="\/miner\/"/);
    assert.doesNotMatch(html, /--bg: #eef3f8/);
    assert.doesNotMatch(html, /Owed toward/);
    assert.doesNotMatch(html, /dag\.shear\.digital/);
    assert.doesNotMatch(html, />DAG</);
    assert.doesNotMatch(html, /SmartScreen/);
    assert.doesNotMatch(html, /unsigned build/);
    assert.doesNotMatch(html, /right-click the zip/);
    assert.doesNotMatch(html, /Downloads: Continuum/);
    assert.match(html, /Download Continuum 11\.2\.0 from the wallet page and Shear Sentinel 11\.2\.0 from the node page/);
    assert.doesNotMatch(html, /not published yet/);
    assert.match(html, /<code>ShearK-Miner-11\.2\.0-win-x64\.zip<\/code> at <a href="https:\/\/git\.shear\.digital\/russell\/SHEAR\/releases\/latest"/);
    assert.doesNotMatch(html, /from source\.[^<]{0,160}from source/);
    assert.doesNotMatch(html, /Authenticode/);
    assert.doesNotMatch(html, /Run anyway/);
    assert.doesNotMatch(html, /Unblock/);
    assert.doesNotMatch(html, /releases\/tag\/0\.48/);
    assert.doesNotMatch(html, /releases\/download\/0\.48/);
    assert.doesNotMatch(html, /releases\/tag\/0\.51/);
    assert.doesNotMatch(html, /Continuum 0\.51/);
    const wallet = fs.readFileSync(path.join(path.dirname(fileURLToPath(import.meta.url)), '../wallet/index.html'), 'utf8');
    assert.match(wallet, /css\/saas-dark\.css/);
    assert.match(wallet, /Continuum 11\.2\.0/);
    assert.match(wallet, /shear-mainnet-q1/);
    assert.doesNotMatch(wallet, /shear-testnet-v12/);
    assert.doesNotMatch(wallet, /shear-testnet-v11/);
    assert.doesNotMatch(wallet, /shear-wallet-0\.71/);
    assert.doesNotMatch(wallet, /shear-wallet-0\.51-/);
    assert.doesNotMatch(wallet, /shear-wallet-0\.48-/);
    assert.doesNotMatch(wallet, /releases\/tag\/0\.71/);
    assert.doesNotMatch(wallet, /Sentinel v18/);
    assert.doesNotMatch(wallet, /ShearK 2\.8/);
    assert.doesNotMatch(wallet, /ShearK-Miner is 2\.8/);
    assert.match(wallet, /The miner is ShearK-Miner\./);
    assert.doesNotMatch(wallet, /Git tag v16|tag 0\.66/);
    assert.match(wallet, /Download Continuum 11\.2\.0/);
    assert.doesNotMatch(wallet, /not published yet/);
    assert.match(wallet, /Continuum <a href="\/wallet\/">11\.2\.0<\/a>/);
    assert.doesNotMatch(wallet, /Download Continuum 0\.72/);
    assert.doesNotMatch(wallet, /release <a href="\/wallet\/">0\.72<\/a>/);
    assert.doesNotMatch(wallet, /archive\/refs\/tags\/0\.71/);
    assert.doesNotMatch(wallet, /releases\/download\/0\.71\/shear-wallet-0\.71-macos\.dmg/);
    assert.doesNotMatch(wallet, /shear-wallet-0\.71-macos\.dmg/);
    assert.doesNotMatch(wallet, /shear-wallet-0\.55\.1-macos\.dmg/);
    assert.doesNotMatch(wallet, /releases\/download\/0\.55\.1\//);
    assert.doesNotMatch(wallet, /shear-wallet-0\.55-/);
    assert.doesNotMatch(wallet, /releases\/download\/0\.55\//);
    assert.doesNotMatch(wallet, /releases\/tag\/0\.55(?!\.)/);
    assert.match(wallet, /data-theme="dark"/);
    assert.match(wallet, /Domain=\.shear\.digital/);
    assert.doesNotMatch(wallet, /--bg: #eef3f8/);
    assert.doesNotMatch(wallet, /shear-wallet-0\.52-/);
    assert.doesNotMatch(wallet, /releases\/download\/0\.52/);
    assert.doesNotMatch(wallet, /releases\/tag\/0\.52/);
    assert.doesNotMatch(html, /Continuum 0\.52/);
    assert.doesNotMatch(html, /releases\/tag\/0\.52/);
    assert.doesNotMatch(html, /releases\/download\/0\.52/);
    assert.doesNotMatch(html, /data-wallet-fallback="0\.52"/);
  });

  it('WALLET nav on MAIN MEMPOOL POOL EXPLORER refuses older tags', () => {
    const here = path.dirname(fileURLToPath(import.meta.url));
    const pages = {
      main: html,
      mempool: fs.readFileSync(path.join(here, '../../mempool/index.html'), 'utf8'),
      pool: fs.readFileSync(path.join(here, '../../pool/public/index.html'), 'utf8'),
      explorer: fs.readFileSync(path.join(here, '../../pool/public/explorer.html'), 'utf8'),
      miner: fs.readFileSync(path.join(here, '../../pool/public/miner.html'), 'utf8'),
      docs: fs.readFileSync(path.join(here, '../docs/index.html'), 'utf8'),
      whitepaper: fs.readFileSync(path.join(here, '../whitepaper/index.html'), 'utf8'),
    };
    const navPages = ['explorer', 'whitepaper'];
    const chromePages = ['mempool', 'pool', 'docs'];
    for (const name of navPages) {
      const nav = pages[name].match(/id="shear-nav"[\s\S]*?<\/nav>/);
      assert.ok(nav, `${name} navbar`);
      assert.match(nav[0], /href="https:\/\/shear\.digital\/wallet\/"/, `${name} WALLET stays on the site`);
      assert.match(nav[0], /href="https:\/\/shear\.digital\/node\/"/, `${name} NODE stays on the site`);
      assert.match(nav[0], /href="https:\/\/shear\.digital\/miner\/"/, `${name} MINER stays on the site`);
      assert.doesNotMatch(nav[0], /github\.com/, `${name} navbar must not leave the site`);
    }
    for (const name of chromePages) {
      assert.match(pages[name], /id="shear-chrome-root"/, `${name} mounts shared chrome`);
      assert.doesNotMatch(pages[name], /releases\/tag\/0\.\d+/, `${name} leaves the wallet pin off the chrome shell`);
    }
    const content = fs.readFileSync(path.join(here, '../docs/content.js'), 'utf8');
    assert.match(content, /https:\/\/shear\.digital\/wallet\//);
    assert.match(content, /https:\/\/shear\.digital\/miner\//);
    assert.match(content, /https:\/\/shear\.digital\/node\//);
    for (const [name, page] of Object.entries(pages)) {
      assert.doesNotMatch(page, /releases\/tag\/0\.55(?!\.)/, `${name} must not pin bare 0.55`);
      assert.doesNotMatch(page, /releases\/tag\/0\.52/, `${name} must not pin 0.52 as current`);
      assert.doesNotMatch(page, /releases\/download\/0\.52/, `${name} must not download 0.52`);
      assert.doesNotMatch(page, /shear-wallet-0\.52-/, `${name} must not offer 0.52 packs`);
      assert.doesNotMatch(page, /releases\/tag\/0\.51/, `${name} must not pin 0.51 as current`);
      assert.doesNotMatch(page, /releases\/tag\/0\.48/, `${name} must not pin 0.48 as current`);
      assert.doesNotMatch(page, /releases\/tag\/0\.41/, `${name} must not pin 0.41 as current`);
      assert.doesNotMatch(page, /releases\/download\/0\.41/, `${name} must not download from tag 0.41`);
      assert.doesNotMatch(page, /releases\/tag\/0\.40/, `${name} must not pin 0.40 as current`);
      assert.doesNotMatch(page, /releases\/tag\/0\.39/, `${name} must not pin 0.39 as current`);
      assert.doesNotMatch(page, /shear-wallet-0\.39-/, `${name} must not offer 0.39 packs`);
      assert.doesNotMatch(page, /releases\/tag\/0\.38/, `${name} must not pin 0.38 as current`);
      assert.doesNotMatch(page, /shear-wallet-0\.38-/, `${name} must not offer 0.38 packs`);
      assert.doesNotMatch(page, /releases\/download\/0\.38/, `${name} must not download from tag 0.38`);
      assert.doesNotMatch(page, /releases\/download\/0\.37/, `${name} must not download from tag 0.37`);
      assert.doesNotMatch(page, /releases\/tag\/0\.37/, `${name} must not pin 0.37 as current`);
      assert.doesNotMatch(page, /releases\/tag\/0\.36/, `${name} must not pin 0.36 as current`);
      assert.doesNotMatch(page, /releases\/download\/0\.36/, `${name} must not download from tag 0.36`);
      assert.doesNotMatch(page, /releases\/tag\/0\.29/, `${name} must not offer 0.29`);
      assert.doesNotMatch(page, /releases\/tag\/0\.26/, `${name} must not offer 0.26`);
      assert.doesNotMatch(page, /shear-wallet-0\.26-/);
      assert.doesNotMatch(page, /releases\/tag\/0\.24/, `${name} must not offer 0.24`);
      assert.doesNotMatch(page, /shear-wallet-0\.24-/);
      assert.doesNotMatch(page, /releases\/tag\/0\.23/, `${name} must not offer 0.23`);
      assert.doesNotMatch(page, /shear-wallet-0\.23-/);
      assert.doesNotMatch(page, /releases\/tag\/0\.22/, `${name} must not offer 0.22`);
      assert.doesNotMatch(page, /shear-wallet-0\.22-/);
      assert.doesNotMatch(page, /releases\/tag\/0\.21/, `${name} must not offer 0.21`);
      assert.doesNotMatch(page, /shear-wallet-0\.21-/);
      assert.doesNotMatch(page, /releases\/tag\/0\.20/, `${name} must not offer 0.20`);
      assert.doesNotMatch(page, /shear-wallet-0\.20-/);
      assert.doesNotMatch(page, /releases\/tag\/0\.19/, `${name} must not offer 0.19`);
      assert.doesNotMatch(page, /shear-wallet-0\.19-/);
      assert.doesNotMatch(page, /releases\/tag\/0\.18/, `${name} must not offer 0.18`);
      assert.doesNotMatch(page, /releases\/tag\/0\.17/, `${name} must not offer 0.17`);
      assert.doesNotMatch(page, /shear-wallet-0\.17-/);
      assert.doesNotMatch(page, /releases\/tag\/0\.16/, `${name} must not offer 0.16`);
      assert.doesNotMatch(page, /releases\/tag\/0\.15/, `${name} must not offer 0.15`);
      assert.doesNotMatch(page, /releases\/tag\/0\.13/, `${name} must not offer 0.13`);
      assert.doesNotMatch(page, /releases\/tag\/0\.12/, `${name} must not offer 0.12`);
      assert.doesNotMatch(page, /releases\/tag\/0\.11/, `${name} must not offer 0.11`);
      assert.doesNotMatch(page, /releases\/tag\/0\.9[^\d]/, `${name} must not offer 0.9`);
      assert.doesNotMatch(page, /shear-wallet-0\.13-/);
      assert.doesNotMatch(page, /shear-wallet-0\.12-/);
      assert.doesNotMatch(page, /shear-wallet-0\.11-/);
      assert.doesNotMatch(page, /ShearK\/releases\/tag\/1\.1/, `${name} must not offer miner 1.1`);
      assert.doesNotMatch(page, /ShearK\/releases\/tag\/1\.4/, `${name} must not offer miner 1.4`);
    }
  });

  it('home bento keeps issuance, governance, and vortex on the SaaS page', () => {
    assert.match(html, /How SHE is created/);
    assert.match(html, /No premine/);
    assert.match(html, /No ICO/);
    assert.match(html, /Governance/);
    assert.match(html, /Vortex/);
    assert.match(html, /Claim tag/);
    assert.match(html, /css\/saas-dark\.css/);
    assert.doesNotMatch(html, /class="guide-grid"/);
    assert.doesNotMatch(html, /id="wallet-start"/);
    assert.doesNotMatch(html, /1:1 claim of coins GNFP to SHEAR/);
    assert.doesNotMatch(html, /The Join/);
    assert.doesNotMatch(html, /join1\./);
    assert.doesNotMatch(html, /shewall\.json/);
    assert.doesNotMatch(html, /Private by default/);
    assert.doesNotMatch(html, /Proof of work only/);
    assert.doesNotMatch(html, /Owed toward/);
    assert.doesNotMatch(html, /guide-grid/);
    assert.doesNotMatch(html, /Bitcoin|Ethereum|feeless/);
    assert.doesNotMatch(html, /GNFP/);
  });

  it('the how-to admin page is gone', () => {
    const here = path.dirname(fileURLToPath(import.meta.url));
    assert.equal(fs.existsSync(path.join(here, '../admin/index.html')), false);
    assert.equal(fs.existsSync(path.join(here, '../../pool/admin/index.html')), false);
  });
});
