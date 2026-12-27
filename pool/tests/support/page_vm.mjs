// A pool page's own script, run as the page runs it, over a stand-in for the browser: its
// elements by id (with the text the page's markup gives them), a fetch that gives the answers
// a test sets for each path, and timers that the test runs when it chooses. Only what the
// pages use is here.
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

function element(id, text) {
  const classes = new Set();
  let shown = text;
  return {
    id,
    // (A table's body: the rows a page put in, each with its cells; setting the text takes them out.)
    rows: [],
    cells: [],
    children: [],
    get textContent() { return shown; },
    set textContent(v) { shown = String(v); this.rows.length = 0; this.children.length = 0; },
    insertRow() { const r = element('tr', ''); this.rows.push(r); return r; },
    insertCell() { const c = element('td', ''); this.cells.push(c); return c; },
    innerHTML: '',
    value: '',
    hidden: false,
    classList: { add: (c) => classes.add(c), remove: (c) => classes.delete(c), contains: (c) => classes.has(c) },
    attrs: {},
    setAttribute(k, v) { this.attrs[k] = String(v); },
    removeAttribute(k) { delete this.attrs[k]; },
    getAttribute(k) { return this.attrs[k] ?? null; },
    style: { setProperty() {} },
    appendChild(child) { this.children.push(child); },
    remove() {},
    listeners: {},
    addEventListener(type, fn) { this.listeners[type] = fn; },
  };
}

// An answer with its own status (a 400, a 503, ...) and body, for answers.
class Status {
  constructor(code, body) { this.code = code; this.body = body; }
}
export const status = (code, body = { ok: false }) => new Status(code, body);

// html: the page's file. pathname, search: the address it is opened at. answers: path -> the
// body of the answer, an Error to fail, status(code, body) for an answer of that status, a
// function of the query (URLSearchParams) giving any of these (or a promise of one), or
// undefined for a 404. base: a server's address (http://host:port)
// to send every request to as the page makes it, in place of answers. Nothing of a request is
// changed or dropped on its way: a test sees the query the page sent, and a server is asked it.
// kept: what the browser's store holds when the page opens.
export function pageVm(html, { pathname = '/', search = '', answers = {}, base = null, kept = {} } = {}) {
  const text = readFileSync(html, 'utf8');
  const scripts = [...text.matchAll(/<script>([\s\S]*?)<\/script>/g)].map((m) => m[1]);
  const els = new Map();
  for (const m of text.matchAll(/id="([^"]+)"[^>]*>([^<]*)/g)) els.set(m[1], element(m[1], m[2]));
  const bodies = new Map();
  const byId = (id) => els.get(id) ?? null;
  const timeouts = [];
  const intervals = [];
  const asked = [];
  const store = new Map(Object.entries(kept));
  const fetch = async (url, init) => {
    const [path, query = ''] = String(url).split('?');
    const q = new URLSearchParams(query);
    asked.push({ path, query });
    if (base !== null) {
      const r = await globalThis.fetch(base + String(url), { cache: init?.cache, headers: init?.headers });
      const text = await r.text();
      return { ok: r.ok, status: r.status, json: async () => JSON.parse(text) };
    }
    let body = answers[path];
    // A request the page aborts (its signal) fails as a browser's does, answered or not.
    const signal = init?.signal;
    if (typeof body === 'function') {
      const given = Promise.resolve(body(q));
      body = signal ? await Promise.race([given, new Promise((_, reject) => {
        const stop = () => reject(Object.assign(new Error('aborted'), { name: 'AbortError' }));
        if (signal.aborted) stop();
        else signal.addEventListener('abort', stop, { once: true });
      })]) : await given;
    }
    if (body instanceof Error) throw body;
    if (body instanceof Status) {
      const { code, body: given } = body;
      return { ok: code >= 200 && code < 300, status: code, json: async () => JSON.parse(JSON.stringify(given)) };
    }
    if (body === undefined) return { ok: false, status: 404, json: async () => ({ ok: false }) };
    return { ok: true, status: 200, json: async () => JSON.parse(JSON.stringify(body)) };
  };
  const ctx = {
    document: {
      title: '',
      getElementById: byId,
      querySelector(sel) {
        if (!bodies.has(sel)) bodies.set(sel, element(sel, ''));
        return bodies.get(sel);
      },
      addEventListener() {},
      documentElement: element('html', ''),
      cookie: '',
      createElement: (tag) => element(tag, ''),
    },
    navigator: { userAgent: '' },
    location: { pathname, search, protocol: 'http:', hostname: 'localhost' },
    localStorage: { getItem: (k) => store.get(k) ?? null, setItem: (k, v) => store.set(k, String(v)), removeItem: (k) => store.delete(k) },
    fetch,
    AbortController,
    URLSearchParams,
    setTimeout: (fn, ms) => { timeouts.push({ fn, ms }); return timeouts.length; },
    clearTimeout: () => {},
    setInterval: (fn, ms) => { intervals.push({ fn, ms }); return intervals.length; },
    clearInterval: () => {},
    console,
  };
  ctx.window = ctx;
  vm.createContext(ctx);
  for (const s of scripts) vm.runInContext(s, ctx);
  // Let what the script started run out (its fetches, and what they lead to).
  const settle = async () => {
    for (let i = 0; i < 20; i++) await new Promise((r) => setImmediate(r));
  };
  return { ctx, els, byId, body: (sel) => ctx.document.querySelector(sel), answers, asked, timeouts, intervals, store, settle };
}
