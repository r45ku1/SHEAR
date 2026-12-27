// A worker name's own figures are given to no one over the pool's HTTP service or its pages
// (Owner ruling FS-8): every public answer holds totals of the pool only, GET /api/miner/<tag>
// gives every name the one answer, the name asked and nothing else, and the pages list no name.
// The sealed receipts of a name (GET and POST /api/miner/<tag>/receipts) are read and left as
// before, and never answered 404 for a worker name. The pool goes on counting each name, and
// its counts file is the one it was, both ways.
import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import { randomBytes } from 'node:crypto';
import { mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseMinerLogin } from '../../crypto/qr/miner_login.js';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { PICKUP_RECEIPT_BYTES, PICKUP_SESSION_BYTES } from '../../crypto/qr/share_pickup.js';
import { startShearPool } from '../src/shear_boot.js';
import { BOX_NONE, openShearBox } from '../src/shear_box.js';
import { STATS_ROUTES, startStatsHttp } from '../src/shear_http.js';
import { openShearStats, STATS_BUCKET_MS, STATS_FILE, STATS_MINUTE_MS } from '../src/shear_stats.js';
import { rowsOf } from './support/kept_names.js';
import { pageVm } from './support/page_vm.mjs';

const repo = join(dirname(fileURLToPath(import.meta.url)), '../..');
const read = (rel) => readFileSync(join(repo, rel), 'utf8');
const T0 = 1_800_000_000_000;

// One request on a connection of its own: { status, headers (as sent, without the clock's), text }.
function ask(port, path, { method = 'GET', body = null } = {}) {
  return new Promise((resolve, reject) => {
    const req = http.request({ host: '127.0.0.1', port, path, method, agent: false }, (res) => {
      const parts = [];
      res.on('data', (d) => parts.push(d));
      res.on('end', () => {
        const headers = [];
        for (let i = 0; i < res.rawHeaders.length; i += 2) if (res.rawHeaders[i].toLowerCase() !== 'date') headers.push([res.rawHeaders[i], res.rawHeaders[i + 1]]);
        resolve({ status: res.statusCode, line: res.statusMessage, headers, text: Buffer.concat(parts).toString('latin1') });
      });
    });
    req.on('error', reject);
    req.setTimeout(8000, () => req.destroy(new Error('ask_timeout')));
    if (body !== null) req.write(body);
    req.end();
  });
}

// Three names with counts no other figure of a pool that has just begun has.
const NAMES = [
  { tag: 'Zeta_Rig-901', seats: 1, accepted: 1013, stale: 211, refused: 307, work: 4099n },
  { tag: 'Quokka-77', seats: 2, accepted: 2027, stale: 223, refused: 311, work: 8209n },
  { tag: 'mOrpho_x5', seats: 1, accepted: 4051, stale: 227, refused: 313, work: 16411n },
];
// Logs each name in, in a minute of its own, with its counts; gives its open connections.
function seed(stats, tick) {
  const open = [];
  for (const n of NAMES) {
    tick(STATS_MINUTE_MS);
    const seats = Array.from({ length: n.seats }, () => stats.login(n.tag));
    for (let i = 0; i < n.accepted; i++) seats[0].share({ ok: true }, n.work);
    for (let i = 0; i < n.stale; i++) seats[0].share({ ok: false, reason: 'share_stale' });
    for (let i = 0; i < n.refused; i++) seats[0].share({ ok: false, reason: 'share_work' });
    open.push(...seats);
  }
  return open;
}
const fakeSession = () => randomBytes(PICKUP_SESSION_BYTES);
const fakeReceipt = (session) => Buffer.concat([session.subarray(0, 16), randomBytes(PICKUP_RECEIPT_BYTES - 16)]);
// Every key and every plain value of an answer.
function parts(v, keys = new Set(), values = []) {
  if (Array.isArray(v)) for (const x of v) parts(x, keys, values);
  else if (v !== null && typeof v === 'object') {
    for (const [k, x] of Object.entries(v)) {
      keys.add(k);
      parts(x, keys, values);
    }
  } else values.push(v);
  return { keys, values };
}

test('no public answer holds a worker name or a figure of one name', async () => {
  let t = T0;
  const dir = mkdtempSync(join(tmpdir(), 'shear-own-figures-'));
  const live = await startShearPool({ book: QR_REGTEST_NAME, stats: { host: '127.0.0.1', port: 0 }, publicHost: 'pool.example', statsDir: dir, statsNow: () => t });
  try {
    seed(live.stats, (ms) => { t += ms; });
    const session = fakeSession();
    assert.equal(live.box.put(NAMES[0].tag, { token: live.box.token(NAMES[0].tag), receipt: fakeReceipt(session), session }).ok, true);
    // (The next quarter hour: the totals of shares are renewed there. Off the minute's mark, so
    // that the pool's clock is no name's time.)
    t += STATS_BUCKET_MS + 1_234;
    assert.equal(live.stats.save(), true);
    const own = NAMES.map((n) => rowsOf(live.stats).get(n.tag));
    own.forEach((o, i) => assert.deepEqual([o.accepted, o.stale, o.refused], [NAMES[i].accepted, NAMES[i].stale, NAMES[i].refused], 'the pool still counts the name'));
    const figures = new Set(own.flatMap((o) => [o.accepted, o.stale, o.refused, o.firstSeen]));
    assert.equal(figures.size, 12);

    const id = Buffer.from(live.node.genesis.id).toString('hex');
    const paths = [
      '/api/stats', '/api/stats?tag=Zeta_Rig-901', '/api/mempool', '/api/explorer/circulation', '/api/explorer/recent',
      '/api/explorer/search?height=0', '/api/explorer/search?from=0', '/api/explorer/search?to=9', `/api/explorer/search?id=${id}`, '/api/explorer/search?id=Zeta_Rig-901', '/api/explorer/search',
      `/api/explorer/block?id=${id}&height=0`, `/api/explorer/block?id=${id}`, '/api/explorer/block',
      '/api/miner/', '/api/miner', '/api/miners', '/api/mineview/challenge', '/', '/api', '/api/', '/api/workers', '/api/stats/',
      ...NAMES.flatMap(({ tag }) => [`/api/miner/${tag}`, `/api/miner/${tag}?after=0`, `/api/miner/${tag}/`, `/api/miner/${tag}/receipts`, `/api/miner/${tag}/receipts?after=0`, `/miner/${tag}`, `/api/miners/${tag}`]),
    ];
    // Every path the service says it answers, and every path its code names, is walked.
    for (const route of STATS_ROUTES) assert.ok(paths.some((p) => p.startsWith(route)), route);
    for (const m of read('pool/src/shear_http.js').matchAll(/path === '([^']+)'/g)) assert.ok(paths.includes(m[1]), m[1]);
    const oneName = ['tag', 'connected', 'connectedMiners', 'workers', 'worker', 'name', 'firstSeen', 'lastSeen'];
    for (const path of paths) {
      const r = await ask(live.statsPort, path);
      // (A name's own path says the name it was asked for, and nothing else.)
      const asked = NAMES.find(({ tag }) => path.split('?')[0] === `/api/miner/${tag}`);
      if (asked) {
        assert.equal(r.text, `{"ok":true,"tag":"${asked.tag}"}`, path);
        continue;
      }
      for (const { tag } of NAMES) assert.equal(`${r.text}${JSON.stringify(r.headers)}`.toLowerCase().includes(tag.toLowerCase()), false, `${path} holds ${tag}`);
      const { keys, values } = parts(JSON.parse(r.text));
      for (const v of values) assert.equal(figures.has(typeof v === 'string' && /^\d+$/.test(v) ? Number(v) : v), false, `${path} holds ${v}`);
      for (const k of oneName) assert.equal(keys.has(k), false, `${path} has ${k}`);
    }
    // The pool's totals are there as they were, but for `miners`: it is the connections (four),
    // not the three names (card B-1).
    const all = JSON.parse((await ask(live.statsPort, '/api/stats')).text);
    assert.deepEqual([all.miners, all.connections, all.workerCount, all.accepted, all.stale, all.refused], [4, 4, 4, 7091, 661, 931]);
    assert.ok(all.poolHashrate > 0);
    assert.deepEqual(Object.keys(all).filter((k) => Array.isArray(all[k])), ['recentBlocks'], 'one list: the blocks the pool found');
  } finally {
    await live.close();
    rmSync(dir, { recursive: true, force: true });
  }
});

// What GET /api/stats says of the shares taken moves only at the quarter hours of the clock, so a
// reader who asks each minute, or each second, never sees one share come in.
test('the public totals of shares are renewed at the quarter hours of the clock alone, the pool\'s rate to two digits', async () => {
  // Seven minutes into a quarter hour.
  let t = T0 + 7 * STATS_MINUTE_MS + 21_000;
  const dir = mkdtempSync(join(tmpdir(), 'shear-quarter-'));
  const live = await startShearPool({ book: QR_REGTEST_NAME, stats: { host: '127.0.0.1', port: 0 }, statsDir: dir, statsNow: () => t });
  const shown = async () => {
    const all = JSON.parse((await ask(live.statsPort, '/api/stats')).text);
    return [all.accepted, all.stale, all.refused, all.poolHashrate];
  };
  try {
    // (Until the first quarter hour after the start none is told.)
    const none = [null, null, null, null];
    assert.deepEqual(await shown(), none);
    const seat = live.stats.login('rig-a');
    // A share a minute, each of another work, with one stale and one refused beside it.
    let taken = 0;
    let work = 0n;
    const one = () => {
      taken += 1;
      seat.share({ ok: true }, 4096n << BigInt(taken % 5));
      work += 4096n << BigInt(taken % 5);
      seat.share({ ok: false, reason: 'share_stale' });
      seat.share({ ok: false, reason: 'share_coinbase' });
    };
    let want = none;
    let quarters = 0;
    for (let i = 0; i < 40; i++) {
      one();
      assert.deepEqual(await shown(), want, `right after share ${taken}`);
      const [at, was, wasWork] = [t, taken, work];
      t += STATS_MINUTE_MS;
      if (Math.floor(t / STATS_BUCKET_MS) !== Math.floor(at / STATS_BUCKET_MS)) {
        // The counts as the quarter hour began, and the rate reckoned to its start.
        const began = Math.floor(t / STATS_BUCKET_MS) * STATS_BUCKET_MS;
        const span = (began - (T0 + 7 * STATS_MINUTE_MS)) / 1000;
        want = [was, was, was, Number((Number(wasWork) / span).toPrecision(2))];
        quarters += 1;
        // Read first after a share of the new quarter hour: it is not in them.
        if (quarters === 2) one();
      }
      assert.deepEqual(await shown(), want, `after share ${taken}, a minute on`);
    }
    assert.equal(quarters, 3);
    // The pool's own counts go on by the minute, and its file with them.
    assert.equal(live.stats.pool().accepted, taken);
    assert.equal(live.stats.save(), true);
    assert.equal(JSON.parse(readFileSync(join(dir, STATS_FILE), 'utf8')).all.accepted, taken);
    // The rate is as rounded in the answer alone.
    assert.notEqual(live.stats.pool().hashrate, Number(live.stats.pool().hashrate.toPrecision(2)));
  } finally {
    await live.close();
    rmSync(dir, { recursive: true, force: true });
  }
});

test('the counts\' own pool-wide answer holds totals only, and no list of names', () => {
  let t = T0;
  const stats = openShearStats({ now: () => t });
  seed(stats, (ms) => { t += ms; });
  t += STATS_MINUTE_MS;
  const pool = stats.pool();
  assert.deepEqual(Object.keys(pool).sort(), ['accepted', 'blocks', 'connections', 'hashrate', 'lastFoundAt', 'miners', 'ok', 'poolNow', 'recentBlocks', 'refused', 'since', 'stale', 'uptimeMs', 'workerCount']);
  for (const { tag } of NAMES) assert.equal(JSON.stringify(pool).includes(tag), false, tag);
});

test('GET /api/miner/<tag> says ok and the name asked to every name alike, no figure, and looks nothing up', async () => {
  let t = T0;
  const stats = openShearStats({ now: () => t });
  // What of the counts a request reads.
  const touched = [];
  const watched = new Proxy(stats, { get(o, k) { touched.push(String(k)); return o[k]; } });
  const box = openShearBox({ now: () => t });
  const live = await startStatsHttp({ stats: watched, node: { height: 7 }, book: QR_REGTEST_NAME, box });
  try {
    const never = await ask(live.port, '/api/miner/never-seen');
    // The form of answer clients in the field know, with no figure in it.
    assert.equal(never.status, 200);
    assert.equal(never.text, '{"ok":true,"tag":"never-seen"}');
    assert.deepEqual(never.headers.map(([k, v]) => [k.toLowerCase(), v]).filter(([k]) => k !== 'connection' && k !== 'keep-alive'), [
      ['content-type', 'application/json; charset=utf-8'], ['content-length', '30'], ['cache-control', 'no-store'], ['x-content-type-options', 'nosniff'],
    ]);
    // Any other name's answer is that one, byte for byte, but for the name and its length.
    const same = async (tag, when) => {
      const name = tag.split('?')[0];
      const want = { ...never, text: never.text.replace('never-seen', name), headers: never.headers.map(([k, v]) => [k, k.toLowerCase() === 'content-length' ? String(20 + name.length) : v]) };
      assert.deepEqual(await ask(live.port, `/api/miner/${tag}`), want, `${tag} ${when}`);
    };
    const seat = stats.login('rig-a');
    await same('rig-a', 'in the minute of its login');
    t += STATS_MINUTE_MS;
    assert.deepEqual([stats.pool().miners, stats.pool().accepted], [1, 0]);
    await same('rig-a', 'known, before a share');
    seat.share({ ok: true }, 4096n);
    t += STATS_MINUTE_MS;
    assert.equal(stats.pool().accepted, 1);
    await same('rig-a', 'known, after a share');
    const session = fakeSession();
    assert.equal(box.put('rig-a', { token: box.token('rig-a'), receipt: fakeReceipt(session), session }).ok, true);
    t += STATS_MINUTE_MS;
    await same('rig-a', 'with a receipt');
    seat.close();
    t += STATS_MINUTE_MS;
    assert.equal(stats.pool().miners, 0);
    await same('rig-a', 'gone');
    // (A worker may be named `receipts`: its path is a name's, as any.)
    stats.login('receipts').share({ ok: true }, 4096n);
    t += STATS_MINUTE_MS;
    for (const tag of ['receipts', 'RIG-A', 'rig-a?_=1', 'x'.repeat(32), 'z']) await same(tag, 'any name');
    // Text that is no worker name names no one.
    for (const text of ['', 'a%20b', '%zz', 'she1abc', 'x'.repeat(33), 'ab'.repeat(16), 'a/b']) {
      const r = await ask(live.port, `/api/miner/${text}`);
      assert.deepEqual([r.status, r.text], [404, '{"ok":false,"reason":"unknown_miner"}'], text);
    }
    assert.deepEqual(touched, [], 'no request looked at the counts');
  } finally {
    await live.close();
  }
});

test('receipts are never answered 404 for a worker name: one with receipts, a known one with none, and one never seen', async () => {
  let t = T0;
  const live = await startShearPool({ book: QR_REGTEST_NAME, stats: { host: '127.0.0.1', port: 0 }, statsNow: () => t });
  const at = (tag, q = '') => `/api/miner/${tag}/receipts${q}`;
  const json = (r) => ({ status: r.status, body: JSON.parse(r.text) });
  const post = async (tag, body) => json(await ask(live.statsPort, at(tag), { method: 'POST', body: typeof body === 'string' ? body : JSON.stringify(body) }));
  const none = { ok: true, box: BOX_NONE, oldest: 1, next: 0, receipts: [], sessions: {} };
  try {
    for (const tag of ['has-some', 'has-none']) live.stats.login(tag).share({ ok: true }, 4096n);
    const session = fakeSession();
    const receipt = fakeReceipt(session);
    const upload = (token, more = {}) => ({ token, receipt: receipt.toString('base64'), session: session.toString('base64'), ...more });
    assert.deepEqual(await post('has-some', upload(live.box.token('has-some'))), { status: 200, body: { ok: true } });
    t += STATS_MINUTE_MS;
    assert.equal(live.stats.pool().miners, 2);

    // GET: the receipts, and for a name with none (known or not) the one empty page.
    const got = json(await ask(live.statsPort, at('has-some', '?after=0')));
    assert.equal(got.status, 200);
    assert.deepEqual(Object.keys(got.body), ['ok', 'box', 'oldest', 'next', 'receipts', 'sessions']);
    assert.deepEqual(got.body.receipts, [{ seq: 1, receipt: receipt.toString('base64') }]);
    assert.deepEqual(got.body.sessions, { [session.subarray(0, 16).toString('hex')]: session.toString('base64') });
    for (const tag of ['has-none', 'never-seen']) assert.deepEqual(json(await ask(live.statsPort, at(tag))), { status: 200, body: none }, tag);
    for (const tag of ['has-some', 'has-none', 'never-seen']) assert.deepEqual(json(await ask(live.statsPort, at(tag, '?after=x'))), { status: 400, body: { ok: false, reason: 'receipt_form' } }, tag);

    // POST: what is wrong with an upload is said the same for the three, never as 404.
    for (const tag of ['has-some', 'has-none', 'never-seen']) {
      assert.deepEqual(await post(tag, upload('ab'.repeat(16))), { status: 400, body: { ok: false, reason: 'receipt_token' } }, tag);
      assert.deepEqual(await post(tag, upload(undefined)), { status: 400, body: { ok: false, reason: 'receipt_form' } }, tag);
      assert.deepEqual(await post(tag, '{'), { status: 400, body: { ok: false, reason: 'receipt_form' } }, tag);
      assert.deepEqual(await post(tag, upload('ab'.repeat(16), { pad: 'x'.repeat(17_000) })), { status: 413, body: { ok: false, reason: 'receipt_size' } }, tag);
    }
    // And a name's upload with the token of its share is kept, its first or not.
    for (const tag of ['has-some', 'has-none', 'never-seen']) assert.deepEqual(await post(tag, upload(live.box.token(tag))), { status: 200, body: { ok: true } }, tag);
    t += STATS_MINUTE_MS;
    assert.deepEqual(json(await ask(live.statsPort, at('has-some'))).body.receipts.map((r) => r.seq), [1, 2]);
    for (const tag of ['has-none', 'never-seen']) assert.deepEqual(json(await ask(live.statsPort, at(tag))).body.receipts.map((r) => r.seq), [1], tag);
  } finally {
    await live.close();
  }
});

// The counts file as the pool that ran before this change reads it, its checks written out here
// as they were then (version 2, these keys and no other): null for a file it leaves unread.
function readAsBefore(file, chain) {
  const count = (v) => Number.isSafeInteger(v) && v >= 0;
  const plain = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);
  const doc = JSON.parse(readFileSync(file, 'utf8'));
  if (!plain(doc) || doc.v !== 2 || doc.chain !== chain || !plain(doc.all) || !Array.isArray(doc.miners) || doc.miners.length > 4096) return null;
  const a = doc.all;
  if (![a.accepted, a.stale, a.refused, a.blocks].every(count) || !(a.lastBlockAt === null || count(a.lastBlockAt))) return null;
  if (!Array.isArray(a.found) || a.found.length > 10) return null;
  for (const b of a.found) if (!plain(b) || typeof b.id !== 'string' || !/^[0-9a-f]{96}$/.test(b.id) || !count(b.height) || b.height < 1 || !count(b.foundAt) || !(b.foundInMs === null || count(b.foundInMs))) return null;
  const rows = new Map();
  for (const m of doc.miners) {
    if (!plain(m) || Object.keys(m).sort().join() !== 'accepted,firstSeen,lastSeen,refused,stale,tag' || typeof m.tag !== 'string' || rows.has(m.tag) || !parseMinerLogin({ worker: m.tag }).ok) return null;
    if (![m.accepted, m.stale, m.refused].every(count) || ![m.firstSeen, m.lastSeen].every((v) => count(v) && v % 60_000 === 0)) return null;
    rows.set(m.tag, m);
  }
  return { doc, rows };
}

test('the counts file of the pool before this change is read for its totals, and the file written holds no name and is one that pool reads', () => {
  const dir = mkdtempSync(join(tmpdir(), 'shear-own-figures-'));
  try {
    const file = join(dir, STATS_FILE);
    const chain = 'ab'.repeat(48);
    const found = [{ id: '07'.repeat(48), height: 7, foundAt: T0 - 120_000, foundInMs: 60_000 }];
    const row = (tag, accepted, stale, refused) => ({ tag, firstSeen: T0 - 600_000, lastSeen: T0 - 60_000, accepted, stale, refused });
    // As that pool writes it: one line, these keys in this order.
    const was = { v: 2, chain, savedAt: T0 - 60_000, all: { accepted: 49, stale: 5, refused: 3, blocks: 2, lastBlockAt: T0 - 120_000, found }, miners: [row('Zeta_Rig-901', 7, 1, 0), row('Quokka-77', 42, 4, 3)] };
    writeFileSync(file, `${JSON.stringify(was)}\n`);
    assert.notEqual(readAsBefore(file, chain), null, 'the fixture is a file of that pool');

    let t = T0;
    const stats = openShearStats({ now: () => t, file, chain });
    assert.deepEqual([stats.pool().accepted, stats.pool().stale, stats.pool().refused, stats.pool().blocks], [49, 5, 3, 2]);
    // Written again as it was opened, without its names, and still a file that pool reads.
    assert.deepEqual(readAsBefore(file, chain).doc, { ...was, miners: [] });
    stats.login('Quokka-77').share({ ok: true }, 4096n);
    stats.login('mOrpho_x5').share({ ok: true }, 4096n);
    t += STATS_MINUTE_MS;
    assert.equal(stats.save(), true);

    const back = readAsBefore(file, chain);
    assert.notEqual(back, null, 'the pool before this change reads the file');
    assert.deepEqual(back.doc, {
      v: 2, chain, savedAt: t, all: { accepted: 51, stale: 5, refused: 3, blocks: 2, lastBlockAt: T0 - 120_000, found },
      miners: [],
    });
    assert.deepEqual(Object.keys(back.doc), Object.keys(was));
    for (const name of ['Zeta_Rig-901', 'Quokka-77', 'mOrpho_x5']) assert.equal(readFileSync(file, 'utf8').includes(name), false, name);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
