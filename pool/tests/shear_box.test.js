// The pool's pickup boxes (pool/src/shear_box.js, Owner ruling C-1174): a miner leaves one
// sealed receipt for each share the pool took, and its wallet reads them by the worker name.
// The pool keeps what it cannot open, and no more than its bounds.
import test from 'node:test';
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
import { claimKeySecret, claimKeyTag, shareCommit } from '../../crypto/qr/dins.js';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { walletKeys } from '../../crypto/qr/tx_build.js';
import {
  PICKUP_RECEIPT_BYTES, PICKUP_SESSION_BYTES, pickupKeys, pickupSession, openPickupSession, sealReceipt, openReceipt,
} from '../../crypto/qr/share_pickup.js';

const SID = 16;
// Bytes of the right lengths: a box never opens them, so a test of its bounds needs no seal.
const fakeSession = () => randomBytes(PICKUP_SESSION_BYTES);
const fakeReceipt = (session) => Buffer.concat([session.subarray(0, SID), randomBytes(PICKUP_RECEIPT_BYTES - SID)]);

async function until(cond, ms = 60_000) {
  const from = Date.now();
  while (!cond()) {
    if (Date.now() - from > ms) throw new Error('waited_too_long');
    await new Promise((r) => setTimeout(r, 20));
  }
}

test('one token, one receipt: only the miner whose share was taken writes, once, under its own name', async () => {
  const { openShearBox, BOX_NONE } = await import('../src/shear_box.js');
  const { STATS_MINUTE_MS } = await import('../src/shear_stats.js');
  let clock = 1_000;
  const box = openShearBox({ now: () => clock, tokenMs: 500 });
  const session = fakeSession();
  const receipt = fakeReceipt(session);
  assert.deepEqual(box.page('rig-a'), { ok: true, box: BOX_NONE, oldest: 1, next: 0, receipts: [], sessions: {} });
  const refused = (tag, body, reason) => assert.deepEqual(box.put(tag, body), { ok: false, reason });
  refused('rig-a', { token: 'ab'.repeat(16), receipt, session }, 'receipt_token');
  const token = box.token('rig-a');
  assert.match(token, /^[0-9a-f]{32}$/);
  refused('rig-b', { token, receipt, session }, 'receipt_token');
  refused('rig-a', { token, receipt: receipt.subarray(1), session }, 'receipt_form');
  refused('rig-a', { token, receipt, session: session.subarray(1) }, 'receipt_form');
  refused('rig-a', { token: token.toUpperCase(), receipt, session }, 'receipt_form');
  // A receipt of a session the box does not hold needs that session's header, and its own.
  refused('rig-a', { token, receipt }, 'receipt_session');
  refused('rig-a', { token, receipt, session: fakeSession() }, 'receipt_session');
  // None of those used the token up.
  assert.deepEqual(box.put('rig-a', { token, receipt, session }), { ok: true });
  refused('rig-a', { token, receipt, session }, 'receipt_token');
  // The header is kept: the next receipt of the session needs none.
  const second = fakeReceipt(session);
  assert.deepEqual(box.put('rig-a', { token: box.token('rig-a'), receipt: second }), { ok: true });
  const late = box.token('rig-a');
  clock += 501;
  refused('rig-a', { token: late, receipt: fakeReceipt(session) }, 'receipt_token');
  // A box is read as it stood when the minute began: the next minute's page holds them.
  clock = STATS_MINUTE_MS;
  const page = box.page('rig-a');
  assert.match(page.box, /^[0-9a-f]{16}$/);
  assert.notEqual(page.box, BOX_NONE);
  assert.equal(page.oldest, 1);
  assert.equal(page.next, 2);
  assert.deepEqual(page.receipts, [{ seq: 1, receipt: receipt.toString('base64') }, { seq: 2, receipt: second.toString('base64') }]);
  assert.deepEqual(page.sessions, { [session.subarray(0, SID).toString('hex')]: session.toString('base64') });
  assert.deepEqual(box.page('rig-a', 2).receipts, []);
  assert.equal(box.page('rig-a', 2).next, 2);
  assert.equal(box.page('rig-a', -1).ok, false);
  assert.equal(box.page('rig-b').box, BOX_NONE);
  assert.equal(box.bytes, PICKUP_SESSION_BYTES + 2 * PICKUP_RECEIPT_BYTES);
});

test('a box is bounded: the oldest receipts and sessions go, and a pool that is full makes room from another name', async () => {
  const { openShearBox, BOX_NONE } = await import('../src/shear_box.js');
  const { STATS_MINUTE_MS } = await import('../src/shear_stats.js');
  // One clock for every box: a box is read as it stood when the minute began, so each read of
  // what was just left is made in the next minute.
  let clock = 0;
  const now = () => clock;
  const nextMinute = () => {
    clock += STATS_MINUTE_MS;
  };
  const put = (box, tag, session, withHeader) => box.put(tag, { token: box.token(tag), receipt: fakeReceipt(session), session: withHeader ? session : null });
  // A ring of 4 receipts, read 3 at a time.
  const ring = openShearBox({ now, receiptsMax: 4, page: 3 });
  const a = fakeSession();
  const b = fakeSession();
  for (let i = 0; i < 3; i++) assert.deepEqual(put(ring, 'rig', a, i === 0), { ok: true });
  for (let i = 0; i < 3; i++) assert.deepEqual(put(ring, 'rig', b, i === 0), { ok: true });
  nextMinute();
  let page = ring.page('rig', 0);
  assert.equal(page.oldest, 3);
  assert.deepEqual(page.receipts.map((r) => r.seq), [3, 4, 5]);
  assert.equal(Object.keys(page.sessions).length, 2);
  page = ring.page('rig', page.next);
  assert.deepEqual(page.receipts.map((r) => r.seq), [6]);
  assert.deepEqual(Object.keys(page.sessions), [b.subarray(0, SID).toString('hex')]);
  // The last receipt of a session takes its header with it.
  assert.deepEqual(put(ring, 'rig', b, false), { ok: true });
  nextMinute();
  assert.deepEqual(ring.page('rig', 6).receipts.map((r) => r.seq), [7]);
  assert.equal(ring.bytes, PICKUP_SESSION_BYTES + 4 * PICKUP_RECEIPT_BYTES);
  assert.deepEqual(put(ring, 'rig', a, false), { ok: false, reason: 'receipt_session' });
  // Two sessions a name: a third takes the oldest and every receipt of it.
  const few = openShearBox({ now, sessionsMax: 2 });
  const s = [fakeSession(), fakeSession(), fakeSession()];
  put(few, 'rig', s[0], true);
  put(few, 'rig', s[1], true);
  put(few, 'rig', s[0], false);
  put(few, 'rig', s[2], true);
  nextMinute();
  page = few.page('rig', 0);
  assert.deepEqual(page.receipts.map((r) => r.seq), [2, 4]);
  assert.equal(page.oldest, 2);
  assert.equal(few.bytes, 2 * (PICKUP_SESSION_BYTES + PICKUP_RECEIPT_BYTES));
  assert.deepEqual(few.page('rig', 2).receipts.map((r) => r.seq), [4]);
  // The bytes over all names, and the names. A name that fills the pool alone is refused, its token not used up;
  // another name's receipt takes the place of the box written to longest ago.
  const tight = openShearBox({ now, bytesMax: PICKUP_SESSION_BYTES + 2 * PICKUP_RECEIPT_BYTES });
  put(tight, 'rig', a, true);
  put(tight, 'rig', a, false);
  // (A minute on, the box of `rig` would be read if it were still there.)
  nextMinute();
  const token = tight.token('rig');
  assert.deepEqual(tight.put('rig', { token, receipt: fakeReceipt(a) }), { ok: false, reason: 'receipt_full' });
  assert.deepEqual(tight.put('other', { token: tight.token('other'), receipt: fakeReceipt(b), session: b }), { ok: true });
  // A box let go in a minute is no box from the next.
  nextMinute();
  assert.equal(tight.page('rig').box, BOX_NONE);
  assert.equal(tight.bytes, PICKUP_SESSION_BYTES + PICKUP_RECEIPT_BYTES);
  assert.deepEqual(tight.put('rig', { token, receipt: fakeReceipt(a), session: a }), { ok: true });
  const names = openShearBox({ now, namesMax: 1 });
  assert.equal(put(names, 'one', a, true).ok, true);
  assert.deepEqual(put(names, 'two', b, true), { ok: true });
  assert.deepEqual(put(names, 'one', a, false), { ok: false, reason: 'receipt_session' });
  // Tokens are bounded too: the oldest are forgotten.
  const tokens = openShearBox({ now, tokensMax: 2 });
  const first = tokens.token('rig');
  tokens.token('rig');
  tokens.token('rig');
  tokens.token('rig');
  assert.deepEqual(tokens.put('rig', { token: first, receipt: fakeReceipt(a), session: a }), { ok: false, reason: 'receipt_token' });
});

test('over the pool: a share that is taken gives a token, the receipt is left, and only the wallet opens what it reads', async () => {
  const { poolMiner, dialPool } = await import('../../sheark-miner/quill/pool.js');
  const { startShearPool } = await import('../src/shear_boot.js');
  const tag = claimKeyTag(claimKeySecret(walletKeys().sk, 0));
  const wallet = pickupKeys(randomBytes(32));
  // The counts' own clock: the name's counts are read in the minute after its shares.
  const { STATS_MINUTE_MS } = await import('../src/shear_stats.js');
  let t = 1_800_000_000_000;
  const live = await startShearPool({ book: QR_REGTEST_NAME, stats: { host: '127.0.0.1', port: 0 }, statsNow: () => t });
  const url = `http://127.0.0.1:${live.statsPort}/api/miner/rig-a/receipts`;
  const post = async (body, at = url) => {
    const res = await fetch(at, { method: 'POST', headers: { 'content-type': 'application/json' }, body: typeof body === 'string' ? body : JSON.stringify(body) });
    return { status: res.status, body: await res.json() };
  };
  const taken = [];
  const miner = poolMiner({
    dial: () => dialPool({ host: '127.0.0.1', port: live.port, worker: 'rig-a', book: live.book }),
    claimKey: tag,
    keep: () => true,
    hashBatch: async () => {
      throw new Error('shearhash_asked');
    },
    onAccepted: (e) => taken.push(e),
  });
  try {
    miner.start();
    await until(() => taken.length >= 2);
    await miner.stop();
    for (const t of taken) assert.match(t.reply.receipt, /^[0-9a-f]{32}$/);
    assert.notEqual(taken[0].reply.receipt, taken[1].reply.receipt);
    const session = pickupSession(wallet);
    const seal = (i) => sealReceipt({ key: session.key, sid: session.sid, seq: i, s: taken[i].s, commitment: taken[i].commitment }).toString('base64');
    const header = session.header.toString('base64');
    // What is refused, and that a refusal does not use the token up.
    assert.deepEqual(await post({ token: taken[0].reply.receipt, receipt: seal(0) }), { status: 400, body: { ok: false, reason: 'receipt_session' } });
    assert.deepEqual(await post('{'), { status: 400, body: { ok: false, reason: 'receipt_form' } });
    assert.deepEqual(await post([1]), { status: 400, body: { ok: false, reason: 'receipt_form' } });
    assert.deepEqual(await post({ token: taken[0].reply.receipt, receipt: `${seal(0)}\n`, session: header }), { status: 400, body: { ok: false, reason: 'receipt_form' } });
    assert.deepEqual(await post({ token: taken[0].reply.receipt, receipt: seal(0), session: header.slice(4) }), { status: 400, body: { ok: false, reason: 'receipt_form' } });
    assert.deepEqual(await post({ token: taken[0].reply.receipt, receipt: seal(0), session: header, pad: 'x'.repeat(17_000) }), { status: 413, body: { ok: false, reason: 'receipt_size' } });
    assert.deepEqual(await post({ token: taken[0].reply.receipt, receipt: seal(0), session: header }, url.replace('rig-a', 'rig-b')), { status: 400, body: { ok: false, reason: 'receipt_token' } });
    assert.equal((await post({ token: taken[0].reply.receipt, receipt: seal(0), session: header }, url.replace('rig-a', 'she1notaname'))).status, 404);
    assert.equal((await fetch(url, { method: 'DELETE' })).status, 405);
    // The receipts are left: the first with the session's header, the second without.
    assert.deepEqual(await post({ token: taken[0].reply.receipt, receipt: seal(0), session: header }), { status: 200, body: { ok: true } });
    assert.deepEqual(await post({ token: taken[0].reply.receipt, receipt: seal(0), session: header }), { status: 400, body: { ok: false, reason: 'receipt_token' } });
    assert.deepEqual(await post({ token: taken[1].reply.receipt, receipt: seal(1) }), { status: 200, body: { ok: true } });
    // A box is read as it stood when the minute began, on the clock of the pool's counts: the
    // page is read once the next minute has begun.
    t += STATS_MINUTE_MS;
    // The wallet reads by the worker name and opens with its own keys.
    const res = await fetch(`${url}?after=0`);
    assert.equal(res.status, 200);
    assert.equal(res.headers.get('cache-control'), 'no-store');
    const page = await res.json();
    assert.deepEqual(Object.keys(page), ['ok', 'box', 'oldest', 'next', 'receipts', 'sessions']);
    assert.equal(page.next, 2);
    assert.equal(page.receipts.length, 2);
    const key = openPickupSession(wallet, Buffer.from(page.sessions[session.sid.toString('hex')], 'base64'));
    page.receipts.forEach((r, i) => {
      const o = openReceipt({ key, receipt: Buffer.from(r.receipt, 'base64') });
      assert.ok(o.s.equals(taken[i].s) && o.commitment.equals(taken[i].commitment));
      assert.ok(shareCommit(tag, o.s).equals(o.commitment));
    });
    // Another wallet, and the pool itself, open nothing; no secret or commitment is in what is read.
    assert.equal(openPickupSession(pickupKeys(randomBytes(32)), Buffer.from(page.sessions[session.sid.toString('hex')], 'base64')), null);
    const text = JSON.stringify(page);
    for (const t of taken) {
      for (const secret of [t.s, t.commitment]) {
        assert.ok(!text.includes(secret.toString('hex')) && !text.includes(secret.toString('base64')));
      }
    }
    assert.equal((await (await fetch(`${url}?after=2`)).json()).receipts.length, 0);
    assert.equal((await fetch(`${url}?after=x`)).status, 400);
    // The pool's own counts say nothing of a box.
    const stats = await (await fetch(`http://127.0.0.1:${live.statsPort}/api/stats`)).json();
    assert.ok(!JSON.stringify(stats).includes('receipt'));
    t += STATS_MINUTE_MS;
    assert.equal(live.stats.pool().accepted, miner.stats.shares);
  } finally {
    miner.stop();
    await live.close();
  }
});

test('a pool with no stats service keeps no boxes and gives no token', async () => {
  const { poolMiner, dialPool } = await import('../../sheark-miner/quill/pool.js');
  const { startShearPool } = await import('../src/shear_boot.js');
  const live = await startShearPool({ book: QR_REGTEST_NAME });
  const taken = [];
  const miner = poolMiner({
    dial: () => dialPool({ host: '127.0.0.1', port: live.port, worker: 'rig-a', book: live.book }),
    claimKey: randomBytes(48),
    keep: () => true,
    hashBatch: async () => [],
    onAccepted: (e) => taken.push(e),
  });
  try {
    assert.equal(live.box, null);
    miner.start();
    await until(() => taken.length >= 1);
    miner.stop();
    assert.deepEqual(taken[0].reply, { ok: true });
  } finally {
    miner.stop();
    await live.close();
  }
});

test('a full pool gives a new miner room: the box written to longest ago goes, whole, and a read does not keep a box', async () => {
  const { openShearBox, BOX_NONE } = await import('../src/shear_box.js');
  const { STATS_MINUTE_MS } = await import('../src/shear_stats.js');
  // A box is read as it stood when the minute began: each read of what was just left is made
  // in the next minute.
  let clock = 0;
  const box = openShearBox({ now: () => clock, namesMax: 3 });
  const s = { one: fakeSession(), two: fakeSession(), three: fakeSession(), four: fakeSession(), five: fakeSession() };
  const put = (tag, withHeader = true) => box.put(tag, { token: box.token(tag), receipt: fakeReceipt(s[tag]), session: withHeader ? s[tag] : null });
  for (const tag of ['one', 'two', 'three']) assert.deepEqual(put(tag), { ok: true });
  // `one` is written again, so it is no longer the one written to longest ago; reading `two` keeps nothing.
  assert.deepEqual(put('one', false), { ok: true });
  clock += STATS_MINUTE_MS;
  for (let i = 0; i < 5; i++) assert.equal(box.page('two').receipts.length, 1);
  assert.deepEqual(put('four'), { ok: true });
  // A box let go in a minute is read as it stood until the minute ends, and is none from the next.
  assert.equal(box.page('two').receipts.length, 1);
  clock += STATS_MINUTE_MS;
  assert.equal(box.page('two').box, BOX_NONE);
  assert.deepEqual(box.page('two').receipts, []);
  assert.equal(box.page('one').receipts.length, 2);
  assert.equal(box.page('three').receipts.length, 1);
  assert.equal(box.bytes, 3 * PICKUP_SESSION_BYTES + 4 * PICKUP_RECEIPT_BYTES);
  // The next to go is `three`; a miner whose box went starts a new one, with a new id, from 1.
  assert.deepEqual(put('five'), { ok: true });
  clock += STATS_MINUTE_MS;
  assert.equal(box.page('three').box, BOX_NONE);
  const before = box.page('one').box;
  assert.deepEqual(put('two'), { ok: true });
  clock += STATS_MINUTE_MS;
  assert.equal(box.page('one').box, BOX_NONE);
  assert.notEqual(box.page('two').box, BOX_NONE);
  assert.notEqual(box.page('two').box, before);
  assert.equal(box.bytes, 3 * (PICKUP_SESSION_BYTES + PICKUP_RECEIPT_BYTES));
});

test('a receipt is read no sooner than the minute after it was left, and a new box is no box until then', async () => {
  const { openShearBox, BOX_NONE } = await import('../src/shear_box.js');
  const T0 = 1_797_811_200_000;
  let clock = T0 + 30_000;
  const box = openShearBox({ now: () => clock });
  const session = fakeSession();
  const first = fakeReceipt(session);
  assert.deepEqual(box.put('rig-a', { token: box.token('rig-a'), receipt: first, session }), { ok: true });
  clock = T0 + 31_000;
  assert.deepEqual(box.page('rig-a'), { ok: true, box: BOX_NONE, oldest: 1, next: 0, receipts: [], sessions: {} });
  clock = T0 + 60_000;
  const seen = box.page('rig-a');
  assert.notEqual(seen.box, BOX_NONE);
  assert.deepEqual([seen.oldest, seen.next, seen.receipts.map((r) => r.seq)], [1, 1, [1]]);
  // A second receipt in this minute: the page is as it stood when the minute began.
  clock = T0 + 90_000;
  box.put('rig-a', { token: box.token('rig-a'), receipt: fakeReceipt(session) });
  clock = T0 + 91_000;
  assert.deepEqual(box.page('rig-a'), seen);
  assert.deepEqual(box.page('rig-a', 1).receipts, []);
  assert.equal(box.page('rig-a', 1).next, 1);
  clock = T0 + 120_000;
  assert.deepEqual(box.page('rig-a', 1).receipts.map((r) => r.seq), [2]);
});

test('a receipt upload tells no receipt left this minute: its answer is { ok: true } and no count', async () => {
  const { openShearBox } = await import('../src/shear_box.js');
  const T0 = 1_797_811_200_000;
  let clock = T0 + 60_000;
  const box = openShearBox({ now: () => clock });
  const victim = fakeSession();
  const attacker = fakeSession();
  // Both rigs log in under one public name, and each holds a token of a share taken.
  assert.deepEqual(box.put('rigA', { token: box.token('rigA'), receipt: fakeReceipt(attacker), session: attacker }), { ok: true });
  clock = T0 + 120_000;
  const seen = box.page('rigA');
  // Two receipts in one minute are not told apart until the next.
  const mine = box.token('rigA');
  clock = T0 + 143_000;
  assert.deepEqual(box.put('rigA', { token: box.token('rigA'), receipt: fakeReceipt(victim), session: victim }), { ok: true });
  clock = T0 + 144_000;
  const put = box.put('rigA', { token: mine, receipt: fakeReceipt(attacker) });
  assert.deepEqual(put, { ok: true }, 'the answer names no count that moves within the minute');
  // What is read is still the box as it stood when the minute began.
  assert.deepEqual(box.page('rigA'), seen);
  clock = T0 + 180_000;
  assert.deepEqual(box.page('rigA').receipts.map((r) => r.seq), [1, 2, 3]);
});
