// ShearK-Miner on a pool with a pickup key (quill/pickup.js, Owner ruling C-1174): each share's
// secret is kept in the shares file and also left at the pool, sealed so that only the wallet
// opens it. A receipt that cannot be left never stops the mining.
import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { randomBytes } from 'node:crypto';
import { encodeClaimTag } from '../../crypto/qr/claim_tag_text.js';
import { claimKeySecret, claimKeyTag, shareCommit } from '../../crypto/qr/dins.js';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { walletKeys } from '../../crypto/qr/tx_build.js';
import { pickupKeys, encodePickupKey, openPickupSession, openReceipt } from '../../crypto/qr/share_pickup.js';
import { minerConfig, MinerConfigError, USAGE } from '../quill/config.js';

const at = { platform: 'linux', env: {}, home: '/home/tester' };
const claim = encodeClaimTag(randomBytes(48));
const wallet = pickupKeys(randomBytes(32));
const pickup = encodePickupKey(wallet);

async function until(cond, ms = 60_000) {
  const from = Date.now();
  while (!cond()) {
    if (Date.now() - from > ms) throw new Error('waited_too_long');
    await new Promise((r) => setTimeout(r, 20));
  }
}
const noShearHash = async () => {
  throw new Error('shearhash_asked');
};

test('--pickup-key goes with --pool, and the receipts go to the pool\'s own host over https', () => {
  const base = ['--claim-key', claim, '--pool', 'pool.example:443'];
  const c = minerConfig([...base, '--pickup-key', pickup], at);
  assert.equal(c.pickupKey, pickup);
  assert.equal(c.pickupApi, 'https://pool.example');
  assert.equal(minerConfig(base, at).pickupKey, null);
  assert.equal(minerConfig(base, at).pickupApi, null);
  assert.equal(minerConfig([...base, '--pickup-key', pickup, '--pool-api', 'https://www.pool.example/'], at).pickupApi, 'https://www.pool.example');
  assert.equal(minerConfig([...base, '--pickup-key', pickup, '--pool-api', 'http://127.0.0.1:8088'], at).pickupApi, 'http://127.0.0.1:8088');
  const fromFile = minerConfig([...base, '--pickup-key-file', '/keys/pickup.txt'], { ...at, readFile: (p) => (p === '/keys/pickup.txt' ? `${pickup}\n` : null) });
  assert.equal(fromFile.pickupKey, pickup);
  const refused = (argv, why, more = {}) => assert.throws(() => minerConfig(argv, { ...at, ...more }), (e) => e instanceof MinerConfigError && why.test(e.message), argv.slice(4).join(' '));
  refused(['--claim-key', claim, '--pickup-key', pickup], /--pool/);
  refused([...base, '--pickup-key', pickup, '--pickup-key-file', '/keys/pickup.txt'], /give one/);
  refused([...base, '--pickup-key-file', '/none'], /cannot be read/, { readFile: () => { throw new Error('ENOENT'); } });
  refused([...base, '--pickup-key', claim], /pickup key/);
  refused([...base, '--pickup-key', 'shp1 with spaces'], /pickup key/);
  refused([...base, '--pool-api', 'https://pool.example'], /--pickup-key/);
  for (const api of ['http://pool.example', 'ftp://pool.example', 'https://user:pw@pool.example', 'https://pool.example/path', 'https://pool.example/?q=1', 'pool.example']) {
    refused([...base, '--pickup-key', pickup, '--pool-api', api], /pool api/);
  }
  assert.match(USAGE, /--pickup-key <shp1\.\.\.>/);
  // No error says the key back.
  assert.throws(() => minerConfig([...base, '--pickup-key', `${pickup} x`], at), (e) => !e.message.includes(pickup.slice(0, 40)));
});

test('every share the pool takes is in the shares file and is left sealed at the pool: the wallet opens the same secrets', async () => {
  const { poolMiner, dialPool, poolSharesFile } = await import('../quill/pool.js');
  const { pickupUploader } = await import('../quill/pickup.js');
  const { startShearPool } = await import('../../pool/src/shear_boot.js');
  const tag = claimKeyTag(claimKeySecret(walletKeys().sk, 0));
  // The pool's counts and boxes are read as the minute began: the test holds the pool's clock and reads in the minute after.
  const { STATS_MINUTE_MS } = await import('../../pool/src/shear_stats.js');
  let t = 1_800_000_000_000;
  const live = await startShearPool({ book: QR_REGTEST_NAME, stats: { host: '127.0.0.1', port: 0 }, statsNow: () => t });
  const api = `http://127.0.0.1:${live.statsPort}`;
  const dir = mkdtempSync(join(tmpdir(), 'sheark-pickup-'));
  const file = join(dir, 'shares.ndjson');
  const kept = poolSharesFile(file);
  const events = [];
  const uploader = pickupUploader({ to: wallet, api, worker: 'rig-a', onEvent: (e) => events.push(e) });
  const miner = poolMiner({
    dial: () => dialPool({ host: '127.0.0.1', port: live.port, worker: 'rig-a', book: live.book }),
    claimKey: tag,
    keep: kept.keep,
    hashBatch: noShearHash,
    onAccepted: (share) => uploader.accepted(share),
  });
  try {
    miner.start();
    await until(() => uploader.stats.left >= 3);
    await miner.stop();
    await until(() => uploader.stats.left + uploader.stats.failed === miner.stats.shares);
    assert.equal(uploader.stats.failed, 0);
    assert.deepEqual([...new Set(events.map((e) => JSON.stringify(e)))], ['{"type":"receipt"}']);
    t += STATS_MINUTE_MS;
    const page = await (await fetch(`${api}/api/miner/rig-a/receipts?after=0`)).json();
    assert.equal(page.receipts.length, miner.stats.shares);
    assert.equal(Object.keys(page.sessions).length, 1, 'one run is one session');
    const key = openPickupSession(wallet, Buffer.from(Object.values(page.sessions)[0], 'base64'));
    const opened = page.receipts.map((r) => openReceipt({ key, receipt: Buffer.from(r.receipt, 'base64') }));
    // Each receipt has its own counter, and opens to a share of this claim key.
    assert.equal(new Set(opened.map((o) => o.seq)).size, opened.length);
    for (const o of opened) assert.ok(shareCommit(tag, o.s).equals(o.commitment));
    // The same secrets as the shares file: what the wallet picks up is what it could have read.
    const lines = readFileSync(file, 'utf8').trimEnd().split('\n').map((l) => JSON.parse(l));
    assert.deepEqual(opened.map((o) => o.s.toString('hex')).sort(), lines.map((l) => l.s).sort());
    assert.deepEqual(opened.map((o) => o.commitment.toString('hex')).sort(), lines.map((l) => l.commitment).sort());
  } finally {
    miner.stop();
    kept.close();
    await live.close();
    rmSync(dir, { recursive: true, force: true });
  }
});

const ok = { status: 200, body: { ok: true, seq: 1 } };
const refusal = (status, reason) => ({ status, body: reason === null ? null : { ok: false, reason } });
const share = () => {
  const s = randomBytes(32);
  return { s, commitment: shareCommit(randomBytes(48), s), reply: { ok: true, receipt: randomBytes(16).toString('hex') } };
};
// A pool whose answers are given in order; 'down' is a pool that cannot be reached.
function fakePool(answers, onPost = () => {}) {
  const sent = [];
  const post = async (url, body) => {
    sent.push({ url, body });
    onPost();
    const next = answers.shift();
    if (next === undefined) throw new Error('no_answer_left');
    if (next === 'down') throw new Error('ECONNREFUSED');
    return next;
  };
  return { sent, post };
}

test('the session header is sent until the pool holds it, and again when the pool has lost it', async () => {
  const { pickupUploader } = await import('../quill/pickup.js');
  const pool = fakePool([ok, ok, refusal(400, 'receipt_session'), ok]);
  const events = [];
  const uploader = pickupUploader({ to: wallet, api: 'https://pool.example', worker: 'rig-7', post: pool.post, onEvent: (e) => events.push(e) });
  for (let i = 0; i < 3; i++) await uploader.accepted(share());
  const { sent } = pool;
  assert.equal(sent[0].url, 'https://pool.example/api/miner/rig-7/receipts');
  assert.deepEqual(sent.map((p) => 'session' in p.body), [true, false, false, true]);
  // The try after `receipt_session` is the same receipt with the same token, now with the header.
  assert.equal(sent[3].body.token, sent[2].body.token);
  assert.equal(sent[3].body.receipt, sent[2].body.receipt);
  assert.deepEqual(Object.keys(sent[0].body), ['token', 'receipt', 'session']);
  assert.equal(Buffer.from(sent[0].body.receipt, 'base64').length, 120);
  assert.equal(Buffer.from(sent[0].body.session, 'base64').length, 4873);
  assert.equal(new Set(sent.map((p) => p.body.receipt)).size, 3);
  assert.deepEqual(uploader.stats, { left: 3, failed: 0, retries: 0 });
  // A pool that keeps no boxes gives no token: nothing is sent.
  await uploader.accepted({ ...share(), reply: { ok: true } });
  await uploader.accepted({ ...share(), reply: { ok: true, receipt: 'not-a-token' } });
  assert.equal(sent.length, 4);
  // Nothing told holds a secret, a token or the key.
  const told = JSON.stringify(events);
  assert.ok(!told.includes(pickup.slice(4, 40)) && !sent.some((p) => told.includes(p.body.token)));
  assert.throws(() => pickupUploader({ to: wallet, api: 'http://pool.example', worker: 'rig-7' }), /sheark_pickup_api/);
});

test('a receipt the pool could not take now is tried again while its token lives; one refused for what it is, is not', async () => {
  const { pickupUploader } = await import('../quill/pickup.js');
  let now = 1_000_000;
  // Each try takes 40 ms of the pool's clock.
  const pool = fakePool(['down', refusal(502, null), refusal(429, 'receipt_full'), ok], () => { now += 40; });
  const events = [];
  const uploader = pickupUploader({ to: wallet, api: 'https://pool.example', worker: 'rig-7', post: pool.post, retryMs: 1, tokenMs: 100_000, clock: () => now, onEvent: (e) => events.push(e) });
  await uploader.accepted(share());
  // Not reached, a server fault, a full pool: each is tried again, the same receipt and token, and then it is left.
  assert.equal(pool.sent.length, 4);
  assert.equal(new Set(pool.sent.map((p) => `${p.body.token} ${p.body.receipt}`)).size, 1);
  assert.ok(pool.sent.every((p) => 'session' in p.body), 'the pool never took the header, so every try brings it');
  assert.deepEqual(uploader.stats, { left: 1, failed: 0, retries: 3 });
  assert.deepEqual(events.map((e) => e.reason ?? e.type), ['pool_unreached', 'http_502', 'receipt_full', 'receipt']);
  // A token the pool does not know, or a receipt it cannot read: once, and given up.
  for (const reason of ['receipt_token', 'receipt_form']) {
    events.length = 0;
    const once = fakePool([refusal(400, reason)]);
    const u = pickupUploader({ to: wallet, api: 'https://pool.example', worker: 'rig-7', post: once.post, retryMs: 1, clock: () => now, onEvent: (e) => events.push(e) });
    await u.accepted(share());
    assert.equal(once.sent.length, 1, reason);
    assert.deepEqual(u.stats, { left: 0, failed: 1, retries: 0 });
    assert.deepEqual(events, [{ type: 'receipt_failed', reason }]);
  }
  // The token's life is the end of it: a pool away for longer loses that receipt (the file has the secret).
  const gone = fakePool(['down', 'down', 'down', 'down', 'down'], () => { now += 40; });
  const late = pickupUploader({ to: wallet, api: 'https://pool.example', worker: 'rig-7', post: gone.post, retryMs: 1, tokenMs: 100, clock: () => now });
  await late.accepted(share());
  assert.equal(gone.sent.length, 3, 'tries at 40, 80 and 120 ms of a 100 ms life: no fourth');
  assert.deepEqual(late.stats, { left: 0, failed: 1, retries: 2 });
});

test('stopping gives every receipt on its way one last try and waits for it', async () => {
  const { pickupUploader } = await import('../quill/pickup.js');
  // The pool is away, then back by the time the miner is stopped. The waits are an hour: only the drain ends them.
  const pool = fakePool(['down', 'down', ok, 'down', 'down']);
  const events = [];
  const uploader = pickupUploader({ to: wallet, api: 'https://pool.example', worker: 'rig-7', post: pool.post, retryMs: 3_600_000, retryMaxMs: 3_600_000, tokenMs: 86_400_000, onEvent: (e) => events.push(e) });
  const a = uploader.accepted(share());
  const b = uploader.accepted(share());
  await new Promise((r) => setTimeout(r, 30));
  assert.equal(pool.sent.length, 2);
  assert.deepEqual(uploader.stats, { left: 0, failed: 0, retries: 2 });
  const from = Date.now();
  await uploader.drain(5_000);
  assert.ok(Date.now() - from < 2_000, 'the drain does not wait out the hour');
  await Promise.all([a, b]);
  // One was left on its last try; the other found the pool away again and is given up, with no further wait.
  assert.equal(pool.sent.length, 4);
  assert.deepEqual(uploader.stats, { left: 1, failed: 1, retries: 2 });
  // After the drain a new receipt gets its one try and no wait.
  await uploader.accepted(share());
  assert.equal(pool.sent.length, 5);
  assert.deepEqual(uploader.stats, { left: 1, failed: 2, retries: 2 });
  // A drain with nothing on its way ends at once, and one that is not answered ends at its limit.
  const hung = pickupUploader({ to: wallet, api: 'https://pool.example', worker: 'rig-7', post: () => new Promise(() => {}) });
  hung.accepted(share());
  const t = Date.now();
  await hung.drain(100);
  assert.ok(Date.now() - t >= 90 && Date.now() - t < 2_000);
});
