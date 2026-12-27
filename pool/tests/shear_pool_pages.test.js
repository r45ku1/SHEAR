// The pool's two pages (pool/public/index.html, miner.html) are the pages live since 24 December
// 2026, byte for byte, with one change on top (the Owner's ruling of 25 December 2026): until
// release 11.4 nobody looks up a worker tag. The tag box stays on the pool page, greyed and
// switched off, with the notice "Available in release 11.4" as text a screen reader and a phone
// read. The miner page, opened by a saved link or a typed address with any tag or none, shows
// the same notice: it asks the pool nothing of a tag (an old address with a tag in it is still sent to the web server, which logs no such path), and it shows no
// error and no figure. The pool's own answer for a tag is the same for every tag and holds no
// figure (shear_own_figures.test.js).
import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { pageVm } from './support/page_vm.mjs';

const PUBLIC = join(dirname(fileURLToPath(import.meta.url)), '..', 'public');
const page = (name) => readFileSync(join(PUBLIC, name), 'utf8');
const NOTICE = 'Available in release 11.4';
// The pages as they are live (sha256 of their bytes), and the places changed on top: [now, was].
const LIVE = { 'index.html': '2b3a4a6c4d3f', 'miner.html': 'b48da7b8942b' };
const sum = (text) => createHash('sha256').update(text, 'utf8').digest('hex').slice(0, 12);
// What a reader sees: the text of the page's own part, tags and scripts taken out.
const seen = (html) => html.slice(html.indexOf('<main'), html.indexOf('</main>')).replace(/<script[\s\S]*?<\/script>/g, ' ').replace(/<[^>]+>/g, ' ').replace(/\s+/g, ' ');
const tagOf = (html, id) => {
  const m = new RegExp(`<[a-z]+[^>]*\\bid="${id}"[^>]*>`).exec(html);
  assert.ok(m, `#${id}`);
  return m[0];
};

test('the pool page keeps its tag box, switched off, with the notice as readable text', () => {
  const html = page('index.html');
  const input = tagOf(html, 'tag');
  const button = tagOf(html, 'tag-go');
  assert.match(input, /\sdisabled(\s|\/|>)/, 'the box is switched off');
  assert.match(button, /\sdisabled(\s|\/|>)/, 'its button is switched off');
  // The notice is text in the page, not a picture, a title or a script's doing, is not hidden,
  // and is what the box is described by.
  const by = /aria-describedby="([^"]+)"/.exec(input);
  assert.ok(by, 'the box names what describes it');
  const notice = new RegExp(`<p[^>]*\\bid="${by[1].split(' ')[0]}"[^>]*>([^<]*)</p>`).exec(html);
  assert.ok(notice, 'the notice');
  assert.equal(notice[1], NOTICE);
  assert.doesNotMatch(notice[0], /\shidden\b|display:\s*none|aria-hidden/);
  assert.ok(seen(html).includes(NOTICE));
  // Greyed: a rule of the page's own for the box switched off.
  assert.match(html, /\.pp input\[disabled\]\{[^}]*opacity:/);
  // It still says what the pool as a whole does, and asks for no tag.
  assert.match(html, /fetch\('\/api\/stats'/);
  assert.doesNotMatch(seen(html), /Type the worker tag/);
});

test('the miner page shows the same notice for any tag and asks the pool nothing', () => {
  const html = page('miner.html');
  assert.ok(seen(html).includes(NOTICE));
  const head = /<p[^>]*\bid="mine-text"[^>]*>([^<]*)<\/p>/.exec(html);
  assert.ok(head);
  assert.equal(head[1], NOTICE, 'the notice is in the page as it arrives, with no script run');
  // Nothing of the page reads the address, asks the pool for a tag or paints a figure.
  for (const gone of ['/api/miner', 'location.hash', 'hashchange', 'fetch(', 'No miner found', 'not connected', 'Last seen', 'No answer from the pool', 'Asking the pool', 'm-rate', 'm-tag']) {
    assert.equal(html.includes(gone), false, gone);
  }
  // No error and no empty table of a miner's own: the one table is the rewards table to come.
  assert.equal((html.match(/<table/g) ?? []).length, 1);
  assert.match(seen(html), /Coming soon/);
  // It tells a miner what holds meanwhile, and promises nothing of privacy.
  assert.match(seen(html), /Your miner keeps mining and your rewards are in your wallet\./);
  for (const text of [seen(html), seen(page('index.html'))]) assert.doesNotMatch(text, /nobody can see|no one can see|cannot be seen|invisible/i);
});

test('but for that change the two pages are the live pages, byte for byte', async () => {
  const { PAGE_CHANGES } = await import('./support/pool_page_changes.js');
  for (const name of Object.keys(LIVE)) {
    let html = page(name);
    const changes = PAGE_CHANGES[name];
    assert.ok(changes.length >= 1, name);
    for (const [now, was] of changes) {
      assert.equal(html.split(now).length, 2, `${name}: changed once: ${now.slice(0, 50)}`);
      html = html.replace(now, () => was);
    }
    assert.equal(sum(html), LIVE[name], `${name}: the live page when the changes are taken back`);
  }
});

// ---- the pool page as it runs (support/page_vm.mjs): the pool as a whole, from the pool's own answer ----

const HOME = join(PUBLIC, 'index.html');
const T = 1_797_811_300_000;
const ID = (n) => n.toString(16).padStart(2, '0').repeat(48);
const stats = (more = {}) => ({
  ok: true, book: 'shear-mainnet-q1', height: 4_120, hashrate: 5_000_000, poolHashrate: 12_000, miners: 7, connections: 9, feeBps: 150, blocks: 31, lastFoundAt: T - 5 * 60_000, poolNow: T,
  recentBlocks: [{ id: ID(9), height: 4_118, foundAt: T - 5 * 60_000, foundInMs: 60_000, status: 'settling' }, { id: ID(8), height: 4_001, foundAt: T - 3 * 3_600_000, foundInMs: 120_000, status: 'confirmed' }],
  ...more,
});
const FIGURES = ['s-rate', 's-miners', 's-blocks', 's-last', 's-fee'];

test('the pool page paints the pool\'s own totals, and asks the pool for its stats and nothing else', async () => {
  const page = pageVm(HOME, { answers: { '/api/stats': stats() } });
  await page.settle();
  assert.deepEqual(FIGURES.map((id) => page.byId(id).textContent), ['12.0 kRho/s', '7', '31', '5 min ago', '1.5%']);
  assert.equal(page.byId('s-state').hidden, true);
  assert.ok(page.asked.length >= 1);
  for (const a of page.asked) assert.deepEqual([a.path, a.query], ['/api/stats', '']);
  // Its list of the pool's blocks: height, when, and whether settled. Nothing of who found one.
  const rows = page.byId('b-rows').rows.map((r) => r.cells.map((c) => (c.children[0] ?? c).textContent));
  assert.deepEqual(rows, [['4,118', '5 min ago', 'Settling'], ['4,001', '3 hours ago', 'Confirmed']]);
  // The speed is the pool's own (poolHashrate), in Rho/s, never the chain's and never H/s.
  assert.doesNotMatch(readFileSync(HOME, 'utf8'), /\bk?H\/s\b/);
});

test('a figure the pool gave none of is a dash, and a pool that does not answer is said so with no figure made up', async () => {
  const page = pageVm(HOME, { answers: { '/api/stats': new Error('down') } });
  // (As the page arrives: the dash its markup writes.)
  for (const id of FIGURES) assert.equal(page.byId(id).textContent, '&ndash;', `${id} before any answer`);
  await page.settle();
  for (const id of FIGURES) assert.equal(page.byId(id).textContent, '&ndash;', `${id} after a read that failed`);
  assert.equal(page.byId('s-state').hidden, false);
  assert.match(page.byId('s-state').textContent, /No answer from the pool just now/);
  // An answer with figures left out (the pool's own speed is none from a start until a quarter
  // hour renews it). The chain's speed is in the answer all the same: it is never shown as the pool's.
  page.answers['/api/stats'] = stats({ poolHashrate: null, miners: null, feeBps: null, lastFoundAt: null, recentBlocks: [] });
  assert.equal(page.answers['/api/stats'].hashrate > 0, true, 'the chain\'s speed is there');
  for (const i of page.intervals) i.fn();
  await page.settle();
  assert.deepEqual(FIGURES.map((id) => page.byId(id).textContent), ['\u2013', '\u2013', '31', '\u2013', '\u2013']);
  assert.equal(page.byId('s-state').hidden, true);
  assert.deepEqual(page.byId('b-rows').rows.map((r) => r.cells.map((c) => c.textContent)), [['No blocks yet']]);
});

test('the pages name no test network and hold no worker name, pay code or key', () => {
  for (const name of ['index.html', 'miner.html']) {
    const text = seen(page(name));
    assert.doesNotMatch(text, /testnet|regtest/i, name);
    assert.doesNotMatch(text, /\b(she1|shear1|shp1|shv1)[0-9a-z]{8,}/i, name);
  }
});
