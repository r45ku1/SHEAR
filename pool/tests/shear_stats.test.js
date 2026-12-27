// The pool's read-only stats service (COS-81): what the pool counts for each worker name, and
// the HTTP answer that gives out its totals, GET /api/stats. What is proved: the counts follow
// what the pool said of each share; a name is matched exactly as written; the pool-wide answer
// names no worker, and GET /api/miner/<tag> says the name asked and no more
// (shear_own_figures.test.js has more of both); the service listens on this machine only, takes nothing in and reads no client address;
// and a rig that logs in and sends a share on the stratum port is counted under its name.
import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import net from 'node:net';
import { mkdtempSync, readdirSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { claimKeySecret, claimKeyTag } from '../../crypto/qr/dins.js';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { shareFloorTier, tierWork } from '../../crypto/qr/share_dag.js';
import { walletKeys } from '../../crypto/qr/tx_build.js';
import { countsWithFile, rowsOf } from './support/kept_names.js';
import { shareOnly } from './support/stratum_rig.js';

const HERE = dirname(fileURLToPath(import.meta.url));
const MIN = 60_000;

// One GET (or another method) on loopback: { status, headers, text, json }.
function ask(port, path, { method = 'GET', headers = {}, body = null } = {}) {
  return new Promise((resolve, reject) => {
    const req = http.request({ host: '127.0.0.1', port, path, method, headers, agent: false }, (res) => {
      let text = '';
      res.setEncoding('utf8');
      res.on('data', (d) => { text += d; });
      res.on('end', () => {
        let json = null;
        try {
          json = JSON.parse(text);
        } catch {
          json = null;
        }
        resolve({ status: res.statusCode, headers: res.headers, text, json });
      });
    });
    req.on('error', reject);
    req.setTimeout(8000, () => req.destroy(new Error('stats_timeout')));
    if (body !== null) req.write(body);
    req.end();
  });
}

function readLine(sock) {
  return new Promise((resolve, reject) => {
    let buf = '';
    const timer = setTimeout(() => reject(new Error('line_timeout')), 60_000);
    sock.on('data', function onData(chunk) {
      buf += chunk.toString('utf8');
      const nl = buf.indexOf('\n');
      if (nl < 0) return;
      clearTimeout(timer);
      sock.off('data', onData);
      resolve(buf.slice(0, nl));
    });
    sock.once('error', reject);
  });
}

async function until(what, check) {
  const end = Date.now() + 20_000;
  for (;;) {
    if (await check()) return;
    assert.ok(Date.now() < end, `timed out waiting for ${what}`);
    await new Promise((done) => setTimeout(done, 25));
  }
}

test('the pool counts for each worker name the shares it took, refused and found stale, and for them all a hashrate from the work it took', async () => {
  const { STATS_WINDOW_MS, STATS_MINUTE_MS } = await import('../src/shear_stats.js');
  // On a minute: the counts are written once a minute, as they stood when the minute began, so
  // each read below comes in the minute after what it reads.
  let at = 1_800_000_000_000;
  assert.equal(at % STATS_MINUTE_MS, 0);
  const { stats, kept, drop } = countsWithFile({ now: () => at });
  try {
    assert.deepEqual(stats.pool(), { ok: true, miners: 0, connections: 0, hashrate: 0, accepted: 0, stale: 0, refused: 0, blocks: 0, since: at, workerCount: 0, poolNow: at, uptimeMs: 0, lastFoundAt: null, recentBlocks: [] });

    const start = at;
    const a = stats.login('rig-a');
    // Five minutes on: 300 shares of 1,024 hashes each were taken, one of them a block.
    for (let i = 0; i < 300; i++) {
      at = start + Math.floor((i * 5 * MIN) / 300);
      a.share(i === 7 ? { ok: true, block: true } : { ok: true }, 1024n);
    }
    // The last of the five minutes: one stale and three refused.
    at = start + 5 * MIN - 1;
    a.share({ ok: false, reason: 'share_stale' });
    a.share({ ok: false, reason: 'share_work' });
    a.share({ ok: false, reason: 'malformed' });
    a.share(null);
    // Read in the minute after: the row as the sixth minute began holds all of them, and says
    // nothing of a rate or of the blocks found under the name (Owner ruling C-1244 card P4).
    at = start + 5 * MIN;
    assert.deepEqual([...kept().values()], [{ tag: 'rig-a', firstSeen: start, lastSeen: at, accepted: 300, stale: 1, refused: 3 }]);
    // 300 x 1,024 hashes in 300 seconds.
    assert.equal(stats.pool().hashrate, 1024);

    // A second rig under the same name is the same miner; another name is another.
    const a2 = stats.login('rig-a');
    const b = stats.login('rig-b');
    b.share({ ok: true }, 2048n);
    at += STATS_MINUTE_MS;
    let rows = kept();
    assert.deepEqual([...rows.values()].map((m) => [m.tag, m.accepted]), [['rig-a', 300], ['rig-b', 1]]);
    const pool = stats.pool();
    // (`miners` is the connections: two rigs under one name count as two, so the number of names is not told. Card B-1.)
    assert.deepEqual([pool.miners, pool.connections, pool.accepted, pool.stale, pool.refused, pool.blocks], [3, 3, 301, 1, 3, 1]);
    assert.equal(stats.connectedNamesHeld(), 2, 'control: two names');
    assert.doesNotMatch(JSON.stringify(pool), /rig-[ab]/);

    // A name is matched exactly as it was given.
    const upper = stats.login('Rig-a');
    upper.share({ ok: true }, 1024n);
    at += STATS_MINUTE_MS;
    assert.deepEqual([...kept().values()].map((m) => [m.tag, m.accepted]), [['rig-a', 300], ['rig-b', 1], ['Rig-a', 1]]);
    assert.equal(stats.connectedNamesHeld(), 3);
    assert.deepEqual([stats.pool().miners, stats.pool().connections], [4, 4], 'the connections, under both names');
    upper.close();

    // Gone: the counts stay. Closing twice counts once.
    a.close();
    a.close();
    at += STATS_MINUTE_MS;
    assert.deepEqual([stats.pool().miners, stats.pool().connections], [2, 2]);
    a2.close();
    const closedIn = at;
    // What a closed connection says is not counted.
    a.share({ ok: true }, 1024n);
    b.share({ ok: true }, 2048n);
    at += STATS_MINUTE_MS;
    rows = kept();
    // Last seen the minute it closed; one still connected, the minute it is written in.
    assert.deepEqual([rows.get('rig-a').accepted, rows.get('rig-a').lastSeen], [300, closedIn]);
    assert.deepEqual([rows.get('rig-b').accepted, rows.get('rig-b').lastSeen], [2, at]);
    assert.deepEqual([stats.pool().miners, stats.pool().connections], [1, 1]);

    // Work older than the window is not in the hashrate.
    assert.ok(stats.pool().hashrate > 0);
    at += 2 * STATS_WINDOW_MS;
    assert.equal(stats.pool().hashrate, 0);
    b.close();
  } finally {
    drop();
  }
});

test('of one name the pool holds its counts and times alone: no rate, no history and no answer', async () => {
  const { openShearStats } = await import('../src/shear_stats.js');
  // What the counts give the pool: totals, and the file. (keptRows: a name's counts as the pool
  // holds them in memory, read by the pool's own tests; `unnamed`: whether a file with names was
  // written again without them; connectedNamesHeld: how many names held are connected, read by
  // the pool's own tests alone, card B-1. No other file of the pool reads the rows or that
  // count, so nothing serves them.)
  assert.deepEqual(Object.keys(openShearStats()).sort(), ['connectedNamesHeld', 'fileFault', 'keptRows', 'login', 'pool', 'publicTotals', 'save', 'since', 'unnamed']);
  const others = readdirSync(join(HERE, '..', 'src')).filter((f) => f !== 'shear_stats.js');
  assert.ok(others.length >= 10, 'control: the pool\'s other files were found');
  for (const f of others) for (const name of ['keptRows', 'connectedNamesHeld']) assert.equal(readFileSync(join(HERE, '..', 'src', f), 'utf8').includes(name), false, `${f} ${name}`);
  const code = readFileSync(join(HERE, '..', 'src', 'shear_stats.js'), 'utf8').split('\n').filter((l) => !l.trim().startsWith('//')).join('\n');
  for (const gone of ['row.minutes', 'letGo', 'shownFrom', 'row.from', 'connected:']) assert.equal(code.includes(gone), false, gone);
});

// Which names are kept is seen by the rows the pool holds at a save (a name with a share
// taken) and by how many of the names kept are connected (`connectedNamesHeld`): both from
// the pool's memory, the file holds no name. The count tells how many, not which: which one
// gave way is seen where the one left closes, below.
test('the names kept are bounded: a name with no share gives way, one with no connection first, and a connected name with a share never does', async () => {
  const { openShearStats, STATS_MINERS_MAX, STATS_MINUTE_MS } = await import('../src/shear_stats.js');
  assert.ok(Number.isInteger(STATS_MINERS_MAX) && STATS_MINERS_MAX >= 1024);
  let at = 1_800_000_000_000;
  const { stats, kept, drop } = countsWithFile({ now: () => at, max: 3 });
  // (The names held, from the pool's memory: no answer tells them, card B-1.)
  const held = () => [stats.connectedNamesHeld(), stats.pool().connections];
  try {
    const one = stats.login('one');
    at += 1;
    const two = stats.login('two');
    at += 1;
    const three = stats.login('three');
    // Every name is connected and none has a share: the one seen longest ago gives way to a fourth.
    at += 1;
    const four = stats.login('four');
    four.share({ ok: true }, 8n);
    four.close();
    // The pool is read as it stood when the minute began.
    at += STATS_MINUTE_MS;
    assert.deepEqual([...kept().keys()], ['four']);
    assert.deepEqual(held(), [2, 3], 'two of the three connected names are kept: one gave way to the fourth');
    // One with no connection and no share gives way before any connected one.
    two.close();
    at += 1;
    const five = stats.login('five');
    at += STATS_MINUTE_MS;
    assert.deepEqual(held(), [2, 3], 'two connected names are kept still: the fifth took the place of the one with no connection');
    // The name let go while connected is counted again once a share of it is taken: the connected
    // name with no share seen longest ago gives way to it.
    one.share({ ok: true }, 8n);
    at += STATS_MINUTE_MS;
    assert.deepEqual([...kept().values()].map((m) => [m.tag, m.accepted]), [['four', 1], ['one', 1]]);
    assert.deepEqual(held(), [2, 3]);
    three.close();
    at += STATS_MINUTE_MS;
    assert.deepEqual(held(), [2, 2], 'three was the one that gave way, not five');
    // Now one and five are connected (one with a share) and four is not. Two names with shares
    // come: five (no share) gives way to the first, the unconnected four to the second, and with
    // only connected names with shares left a third is not counted.
    const six = stats.login('six');
    six.share({ ok: true }, 8n);
    at += STATS_MINUTE_MS;
    assert.deepEqual([...kept().keys()], ['four', 'one', 'six']);
    assert.deepEqual(held(), [2, 3], 'five gave way');
    const seven = stats.login('seven');
    seven.share({ ok: true }, 8n);
    at += 1;
    const eight = stats.login('eight');
    eight.share({ ok: true }, 8n);
    at += STATS_MINUTE_MS;
    assert.deepEqual([...kept().values()].map((m) => [m.tag, m.accepted]), [['one', 1], ['six', 1], ['seven', 1]]);
    assert.deepEqual(held(), [3, 5]);
    for (const s of [one, three, five, six, seven, eight]) s.close();
    assert.throws(() => openShearStats().login(''), /stats_tag/);
  } finally {
    drop();
  }
});

// Anything shaped as a network address (IPv4, IPv6, host:port) or as a wallet name or key.
const ADDRESS_LIKE = [/\b\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}\b/, /\b[0-9a-f]{1,4}(:[0-9a-f]{0,4}){2,7}\b/i, /::1\b/, /\b(shear1|she1|ssa1|shc1)[0-9a-z]/i, /\b[0-9a-f]{32,}\b/i, /localhost/i];

test('the stats service answers GET /api/stats and GET /api/miner/<tag> and nothing else, names no worker, and reads no client address', async () => {
  const { openShearStats, STATS_BUCKET_MS } = await import('../src/shear_stats.js');
  const { startStatsHttp } = await import('../src/shear_http.js');
  // The counts' own clock, so the counts can be read in the quarter hour after the shares.
  let at = 1_800_000_000_000;
  const stats = openShearStats({ now: () => at });
  const node = { height: 7 };
  const live = await startStatsHttp({ stats, node, book: QR_REGTEST_NAME });
  try {
    assert.equal(live.host, '127.0.0.1');
    const rig = stats.login('Rig_One-01');
    // (Eight shares: the fewest that renew the public totals at a quarter hour.)
    for (let i = 0; i < 8; i++) rig.share({ ok: true }, 4096n);
    rig.share({ ok: false, reason: 'share_stale' });
    // (Text that is no worker name, as only a caller of the counts could give: it is counted.)
    const odd = stats.login('<script>x</script>');
    at += STATS_BUCKET_MS;

    const got = await ask(live.port, '/api/miner/Rig_One-01?_=123');
    assert.equal(got.status, 200);
    assert.match(got.headers['content-type'], /^application\/json/);
    assert.equal(got.headers['cache-control'], 'no-store');
    assert.equal(got.headers['x-content-type-options'], 'nosniff');
    assert.equal(got.text, '{"ok":true,"tag":"Rig_One-01"}');

    // A name the pool has not seen, in another case or not at all, gets that same answer.
    for (const path of ['/api/miner/rig_one-01', '/api/miner/RIG_ONE-01', '/api/miner/Rig_One-0', '/api/miner/nobody']) {
      const r = await ask(live.port, path);
      assert.equal(r.status, 200, path);
      assert.equal(r.text, `{"ok":true,"tag":"${path.slice('/api/miner/'.length)}"}`, path);
    }
    // Text that is no worker name names no one.
    for (const path of ['/api/miner/', '/api/miner/a%20b', '/api/miner/%zz', '/api/miner/she1abc', '/api/miner/0123456789abcdef0123456789abcdef', `/api/miner/${'x'.repeat(33)}`, '/api/miner/a/b', '/api/miner/..%2f..%2fetc']) {
      const r = await ask(live.port, path);
      assert.equal(r.status, 404, path);
      assert.deepEqual(r.json, { ok: false, reason: 'unknown_miner' }, path);
    }

    // The pool as a whole: totals, and no worker's name.
    const all = await ask(live.port, '/api/stats', { headers: { 'x-real-ip': '203.0.113.9', 'x-forwarded-for': '203.0.113.9' } });
    assert.equal(all.status, 200);
    assert.deepEqual(Object.keys(all.json).sort(), ['accepted', 'bits', 'bitsPacked', 'blockBits', 'blocks', 'book', 'connections', 'feeBps', 'hashrate', 'hashrateBlocks', 'hashrateWindowMs', 'height', 'lastFoundAt', 'liveMinBits', 'maxBits', 'miners', 'nodesOnline', 'ok', 'poolHashrate', 'poolNow', 'recentBlocks', 'refused', 'shareBits', 'since', 'stale', 'targetBlockIntervalMs', 'uptimeMs', 'workerCount']);
    assert.deepEqual([all.json.ok, all.json.miners, all.json.connections, all.json.accepted, all.json.stale, all.json.height, all.json.book], [true, 2, 2, 8, 1, 7, QR_REGTEST_NAME]);
    assert.equal(all.text.includes('Rig_One-01'), false);
    // Nothing of a request is in the answer.
    assert.equal(all.text.includes('<script'), false);
    assert.equal(all.text.includes('203.0.113.9'), false);
    for (const re of ADDRESS_LIKE) assert.doesNotMatch(all.text, re);

    // Nothing else is served, and nothing is taken in.
    for (const path of ['/', '/api', '/api/', '/api/miners/Rig_One-01', '/api/stats/', '/api/statsx', '/fingerprint', '/miner/Rig_One-01']) {
      const r = await ask(live.port, path);
      assert.equal(r.status, 404, path);
      assert.deepEqual(r.json, { ok: false, reason: 'not_found' }, path);
    }
    for (const method of ['POST', 'PUT', 'DELETE', 'HEAD', 'OPTIONS']) {
      const r = await ask(live.port, '/api/miner/Rig_One-01', { method, body: method === 'POST' ? '{"accepted":9}' : null });
      assert.equal(r.status, 405, method);
      assert.equal(r.headers.allow, 'GET');
    }
    assert.equal(stats.pool().accepted, 8);
    // A forwarded address changes nothing in the answer, and is in none of it.
    const fwd = await ask(live.port, '/api/miner/Rig_One-01', { headers: { 'x-real-ip': '203.0.113.9', 'x-forwarded-for': '203.0.113.9', cookie: 'a=b' } });
    assert.deepEqual([fwd.status, fwd.text], [got.status, got.text]);
    rig.close();
    odd.close();
  } finally {
    await live.close();
  }

  // On this machine only: any other address is refused before anything listens.
  for (const host of ['0.0.0.0', '::', 'localhost', '192.0.2.1', '']) {
    assert.throws(() => startStatsHttp({ stats, node, host }), (e) => e.code === 'stats_refused', host);
  }
  assert.throws(() => startStatsHttp({ stats, node, port: 70000 }), (e) => e.code === 'stats_refused');

  // The source keeps to it: no log line, no client address, no forwarded header, no wallet name.
  for (const file of ['shear_http.js', 'shear_stats.js']) {
    const code = readFileSync(join(HERE, '..', 'src', file), 'utf8').split('\n').filter((l) => !l.trim().startsWith('//')).join('\n');
    for (const word of ['console.', 'remoteAddress', 'remotePort', 'x-forwarded', 'x-real-ip', 'writeFileSync', 'appendFile', 'commitment', 'payCode']) {
      assert.equal(code.toLowerCase().includes(word.toLowerCase()), false, `${file}: ${word}`);
    }
  }
});

test('a rig that logs in on the stratum port and sends a share is counted under its worker name, and is not connected once it has gone', async () => {
  const { mineShearShare } = await import('../../sheark-miner/shear_mine.mjs');
  const { startShearPool } = await import('../src/shear_boot.js');
  const tag = claimKeyTag(claimKeySecret(walletKeys().sk, 0));
  const { STATS_BUCKET_MS, STATS_FILE } = await import('../src/shear_stats.js');
  // The counts' own clock, on a quarter hour: the name's row is written in the minute after what
  // it holds, and the public totals of shares change only at a quarter hour.
  let t = 1_800_000_000_000;
  const dir = mkdtempSync(join(tmpdir(), 'shear-stats-'));
  const live = await startShearPool({ book: QR_REGTEST_NAME, stats: { host: '127.0.0.1', port: 0 }, statsDir: dir, statsNow: () => t });
  const kept = () => {
    assert.equal(live.stats.save(), true);
    return rowsOf(live.stats);
  };
  const socks = [];
  try {
    assert.ok(live.statsPort > 0 && live.statsPort !== live.port);
    const sock = net.connect({ host: '127.0.0.1', port: live.port });
    socks.push(sock);
    await new Promise((done, failed) => { sock.once('connect', done); sock.once('error', failed); });
    const loginWait = readLine(sock);
    sock.write('{"worker":"Rig-A1"}\n');
    const login = JSON.parse(await loginWait);
    assert.equal(login.ok, true, login.reason);

    const tier = shareFloorTier(login.job.bits);
    const replyWait = readLine(sock);
    shareOnly(() => mineShearShare({ job: login.job, tag, tier, feeBps: 0, poolCommitment: Buffer.alloc(48), dir, send: () => {} }), login.job.bits, (bytes) => sock.write(bytes));
    assert.equal(JSON.parse(await replyWait).ok, true);
    t += MIN;
    assert.deepEqual([...kept().values()], [{ tag: 'Rig-A1', firstSeen: t - MIN, lastSeen: t, accepted: 1, stale: 0, refused: 0 }]);
    // One share in the first minute, read as the next began: its work over a minute, and not
    // rounded to none.
    assert.equal(live.stats.pool().hashrate, (Number(tierWork(tier)) * 1000) / 60_000);
    // At the next quarter hour the public totals of shares are not told: one share is too few.
    t += STATS_BUCKET_MS - MIN;
    const all = (await ask(live.statsPort, '/api/stats'));
    assert.deepEqual([all.json.miners, all.json.connections, all.json.accepted, all.json.book, all.json.height], [1, 1, null, QR_REGTEST_NAME, live.node.height]);
    // Nothing of the rig is in it: not its worker name, not the address or port it came from,
    // nor its claim key's tag.
    assert.equal(all.text.includes('Rig-A1'), false);
    for (const re of ADDRESS_LIKE) assert.doesNotMatch(all.text, re);
    for (const no of [String(tag), Buffer.isBuffer(tag) ? tag.toString('hex') : String(tag), 'claim', 'address', 'port', 'socket', 'agent']) assert.equal(all.text.toLowerCase().includes(no.toLowerCase()), false, no);

    // A share the pool refuses is counted as refused, not as taken.
    const refusedWait = readLine(sock);
    sock.write(Buffer.alloc(227, 0xff));
    assert.equal(JSON.parse(await refusedWait).ok, false);
    t += MIN;
    assert.deepEqual([live.stats.pool().refused, live.stats.pool().accepted], [1, 1]);

    // Gone: once the pool has seen the connection close, the count of the next minute says so.
    // (The pool-wide answer is as it stood when the minute began: each look is the
    // next minute's.)
    sock.destroy();
    await until('the pool to see the rig gone', async () => {
      t += MIN;
      return (await ask(live.statsPort, '/api/stats')).json.connections === 0;
    });
    assert.deepEqual([live.stats.pool().miners, live.stats.pool().accepted], [0, 1]);
  } finally {
    for (const s of socks) s.destroy();
    await live.close();
    rmSync(dir, { recursive: true, force: true });
  }
  // With no stats address given a pool has no such service.
  const plain = await startShearPool({ book: QR_REGTEST_NAME });
  try {
    assert.equal(plain.statsPort, null);
  } finally {
    await plain.close();
  }
});

// (A skeptic's find: no test drove this line.)
test('counts that cannot be written to their folder are said so, and the pool stops all the same', async () => {
  const { startShearPool } = await import('../src/shear_boot.js');
  const { STATS_FILE } = await import('../src/shear_stats.js');
  const { mineShearShare } = await import('../../sheark-miner/shear_mine.mjs');
  const { existsSync, mkdirSync } = await import('node:fs');
  const tag = claimKeyTag(claimKeySecret(walletKeys().sk, 0));
  let t = 1_800_000_000_000;
  const dir = mkdtempSync(join(tmpdir(), 'shear-stats-'));
  const log = [];
  const live = await startShearPool({ book: QR_REGTEST_NAME, stats: { host: '127.0.0.1', port: 0 }, statsDir: dir, statsNow: () => t, log: (line) => log.push(line) });
  const sock = net.connect({ host: '127.0.0.1', port: live.port });
  let closed = false;
  try {
    await new Promise((done, failed) => { sock.once('connect', done); sock.once('error', failed); });
    const loginWait = readLine(sock);
    sock.write('{"worker":"Rig-A1"}\n');
    const login = JSON.parse(await loginWait);
    assert.equal(login.ok, true, login.reason);
    // A share taken marks the counts for writing: there is something to write.
    const replyWait = readLine(sock);
    shareOnly(() => mineShearShare({ job: login.job, tag, tier: shareFloorTier(login.job.bits), feeBps: 0, poolCommitment: Buffer.alloc(48), dir, send: () => {} }), login.job.bits, (bytes) => sock.write(bytes));
    assert.equal(JSON.parse(await replyWait).ok, true);
    t += MIN;
    assert.equal(live.stats.pool().accepted, 1);
    // (The file is written beside its place first: a folder there cannot be written, whoever asks.)
    mkdirSync(join(dir, `${STATS_FILE}.part`));
    assert.deepEqual(log.filter((l) => l.event === 'stats_unsaved'), []);
    closed = true;
    await live.close();
    assert.deepEqual(log.filter((l) => l.event === 'stats_unsaved'), [{ event: 'stats_unsaved' }], 'said');
    assert.equal(existsSync(join(dir, STATS_FILE)), false, 'no file of the counts was written');
  } finally {
    sock.destroy();
    if (!closed) await live.close();
    rmSync(dir, { recursive: true, force: true });
  }
});

test('the pool process takes its stats address from SHEAR_STATS, on this machine only', async () => {
  const { statsAddress } = await import('../src/main.js');
  assert.equal(statsAddress(''), null);
  assert.deepEqual(statsAddress('127.0.0.1:8088'), { host: '127.0.0.1', port: 8088 });
  assert.deepEqual(statsAddress('[::1]:8088'), { host: '::1', port: 8088 });
  for (const bad of ['0.0.0.0:8088', '[::]:8088', 'localhost:8088', '192.0.2.1:8088', '127.0.0.1', '127.0.0.1:0', ':8088', '8088']) {
    assert.throws(() => statsAddress(bad), (e) => e.code === 'stats_refused', bad);
  }
});
