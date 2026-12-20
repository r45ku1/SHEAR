/**
 * Every site page that loads js/site.js runs it without a page error, and the home page's
 * Continuum scroll effect attaches its handlers (sweep C-605, pattern b: `ready` was called after
 * the closure that declares it had closed, so each page threw a ReferenceError at load).
 *
 * The repo has no headless-browser harness, so site.js runs in node:vm against a minimal DOM stub
 * built from each real page: an element exists for each id the page's HTML declares.
 */
import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { fileURLToPath } from 'node:url';

const siteDir = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', 'site');
const siteJs = fs.readFileSync(path.join(siteDir, 'js', 'site.js'), 'utf8');

function pagesWithSiteJs() {
  return fs.readdirSync(siteDir)
    .filter((name) => name.endsWith('.html'))
    .filter((name) => /<script\s+src="js\/site\.js"><\/script>/.test(fs.readFileSync(path.join(siteDir, name), 'utf8')))
    .sort();
}

function element(id) {
  return {
    id,
    style: {},
    textContent: '',
    classList: { contains: () => false, add() {}, remove() {} },
    getBoundingClientRect: () => ({ top: -120, height: 800 }),
    addEventListener() {},
    setAttribute() {},
    closest: () => null,
    querySelector: () => null,
    querySelectorAll: () => [],
  };
}

/** Load site.js the way `page` does; `readyState` 'loading' fires DOMContentLoaded after the script. */
function load(page, readyState) {
  const html = fs.readFileSync(path.join(siteDir, page), 'utf8');
  const ids = new Map([...html.matchAll(/\bid="([^"]+)"/g)].map((m) => [m[1], element(m[1])]));
  const docListeners = [];
  const winListeners = [];
  const document = {
    readyState,
    getElementById: (id) => ids.get(id) || null,
    querySelectorAll: () => [],
    addEventListener: (type, fn) => docListeners.push({ type, fn }),
  };
  const window = {
    matchMedia: () => ({ matches: false }),
    addEventListener: (type, fn, opts) => winListeners.push({ type, fn, opts }),
    requestAnimationFrame: (fn) => fn(),
  };
  const sandbox = {
    document,
    window,
    location: { hostname: 'shear.digital' },
    fetch: () => new Promise(() => {}),
    setInterval: () => 0,
    Date,
    Math,
    Number,
    String,
  };
  vm.createContext(sandbox);
  let error = null;
  try {
    vm.runInContext(siteJs, sandbox, { filename: 'js/site.js' });
    for (const l of docListeners) if (l.type === 'DOMContentLoaded') l.fn();
  } catch (err) {
    error = err;
  }
  return { error, winListeners, ids };
}

describe('js/site.js on the real site pages', () => {
  const pages = pagesWithSiteJs();

  it('is loaded by the home page and the other top-level pages', () => {
    assert.ok(pages.includes('index.html'), pages.join(','));
    assert.ok(pages.length >= 3, pages.join(','));
  });

  for (const readyState of ['complete', 'loading']) {
    it(`runs without a page error on every page that loads it (document ${readyState})`, () => {
      for (const page of pages) {
        const { error } = load(page, readyState);
        assert.equal(error, null, `${page}: ${error && error.stack}`);
      }
    });

    it(`attaches the home scroll effect and paints it once (document ${readyState})`, () => {
      const { error, winListeners, ids } = load('index.html', readyState);
      assert.equal(error, null, error && error.stack);
      const types = winListeners.map((l) => l.type).sort();
      assert.deepEqual(types, ['resize', 'scroll']);
      for (const l of winListeners) assert.equal(l.opts?.passive, true, `${l.type} listener is passive`);
      assert.match(String(ids.get('scroll-hero-visuals').style.filter || ''), /^blur\(/);
      const scroll = winListeners.find((l) => l.type === 'scroll').fn;
      scroll();
      assert.match(String(ids.get('scroll-hero-visuals').style.transform || ''), /^translate3d\(/);
    });
  }
});
